-- =============================================================================
-- overseer-cpp.lua
-- Overseer tasks for building & debugging multi-package C++ CMake projects
-- Supports: local, Docker containers, SSH remote
-- =============================================================================
--
-- Directory layout assumed:
--   <repo-root>/
--     .nvim/clangd/                -- out-of-source build dir (created automatically)
--     .nvim/dev/build_setup.sh      -- optional: extra env setup (e.g. source ROS2)
--     .nvim/dev/colcon_build.sh     -- optional: colcon build hook (see below)
--     pkg_a/CMakeLists.txt
--     pkg_b/CMakeLists.txt
--     ...
--
-- Usage:
--   :OverseerRun cpp_build          -- pick a package, configure + build
--   :OverseerRun cpp_debug          -- build then launch nvim-dap on chosen executable
--   :OverseerRun cpp_clean          -- wipe the build directory
--   :OverseerRun cpp_configure      -- cmake configure only (no build)
--
-- Colcon repos:
--   If the repo provides .nvim/dev/colcon_build.sh, builds are delegated to it
--   instead of plain cmake. The script takes ROS package names as arguments
--   (none = build all), builds an overlay workspace in .nvim/colcon/ with
--   persistent build dirs, and merges the per-package compile databases into
--   .nvim/colcon/compile_commands.json. Executables are taken from
--   .nvim/colcon/install/, and the overlay is sourced for debug sessions.
--
-- Install:
--   Drop this file in  ~/.config/nvim/lua/overseer/template/  (or wherever
--   you keep custom overseer templates) and make sure overseer is set up:
--
--     require("overseer").setup()
--
-- =============================================================================

local overseer = require("overseer")

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

--- Find the repo root (first parent with .git or a top-level CMakeLists.txt).
---@return string|nil
local function find_root()
	local dir = vim.fn.expand("%:p:h")
	return vim.fs.root(dir, ".git") or vim.fs.root(dir, "CMakeLists.txt")
end

--- Discover all CMakeLists.txt files under `root` (non-recursive into build dirs).
--- Returns a list of { name = "pkg_name", path = "/abs/path/to/pkg" }.
---@param root string
---@return table[]
local function discover_packages(root)
	-- Use `find` so it works over SSH / inside containers without Lua fs deps
	local cmd = string.format(
		"find %s -name CMakeLists.txt -not -path '*/.nvim/*' -not -path '*/build/*' -not -path '*/.git/*' 2>/dev/null",
		vim.fn.shellescape(root)
	)
	local output = vim.fn.systemlist(cmd)
	local pkgs = {}
	for _, cmake_path in ipairs(output) do
		if cmake_path ~= "" then
			local pkg_dir = vim.fn.fnamemodify(cmake_path, ":h")
			local name = vim.fn.fnamemodify(pkg_dir, ":t")
			-- If the CMakeLists.txt sits at the root, call it "root"
			if pkg_dir == root then
				name = "(root)"
			end
			table.insert(pkgs, { name = name, path = pkg_dir })
		end
	end
	-- Sort alphabetically for a stable menu
	table.sort(pkgs, function(a, b)
		return a.name < b.name
	end)
	return pkgs
end

--- Path to the repo's colcon build hook, if it provides one.
---@param root string
---@return string|nil
local function colcon_script(root)
	local s = root .. "/.nvim/dev/colcon_build.sh"
	return vim.fn.filereadable(s) == 1 and s or nil
end

--- A ROS package's name lives in package.xml, not the directory name.
---@param pkg_path string
---@return string|nil
local function ros_pkg_name(pkg_path)
	local xml = pkg_path .. "/package.xml"
	if vim.fn.filereadable(xml) == 0 then
		return nil
	end
	for _, line in ipairs(vim.fn.readfile(xml)) do
		local n = line:match("<name>%s*(.-)%s*</name>")
		if n then
			return n
		end
	end
end

--- Discover colcon packages: CMake packages that have a package.xml,
--- named by their ROS package name, plus an entry that builds everything.
---@param root string
---@return table[]
local function discover_colcon_packages(root)
	local pkgs = {}
	for _, pkg in ipairs(discover_packages(root)) do
		local name = ros_pkg_name(pkg.path)
		if name then
			table.insert(pkgs, { name = name, path = pkg.path })
		end
	end
	table.sort(pkgs, function(a, b)
		return a.name < b.name
	end)
	table.insert(pkgs, 1, { name = "(all packages)", path = root, all = true })
	return pkgs
end

--- Prompt user to pick a package. Calls `on_choice(pkg)` with the selection.
---@param pkgs table[]
---@param on_choice fun(pkg: table)
local function pick_package(pkgs, on_choice)
	if #pkgs == 0 then
		vim.notify("No CMakeLists.txt found in project.", vim.log.levels.ERROR)
		return
	end
	if #pkgs == 1 then
		on_choice(pkgs[1])
		return
	end
	vim.ui.select(pkgs, {
		prompt = "Select C++ package to build:",
		format_item = function(pkg)
			return pkg.name .. "  (" .. pkg.path .. ")"
		end,
	}, function(choice)
		if choice then
			on_choice(choice)
		end
	end)
end

--- Detect whether we are running inside a Docker container.
---@return boolean
local function is_in_docker()
	if vim.fn.filereadable("/.dockerenv") == 1 then
		return true
	end
	local cgroup = vim.fn.system("cat /proc/1/cgroup 2>/dev/null")
	return vim.fn.match(cgroup, "docker") >= 0
end

--- Build a sanitised env table for Docker containers.
---
--- IMPORTANT: We only set PATH and "safe" variables here. Library path
--- variables (LD_LIBRARY_PATH, LIBRARY_PATH, C_INCLUDE_PATH, etc.) are
--- deliberately NOT set in the process environment. Setting them here
--- would corrupt the dynamic linker for the shell process itself, causing
--- errors like:
---   zsh: error while loading shared libraries: __vdso_time: invalid mode
---       for dlopen(): Invalid argument
---
--- Instead, library paths are exported INSIDE the build script (via
--- lib_path_exports()) so only cmake/make/gcc see them.
---
--- We also explicitly set compiler/linker path variables to empty strings
--- to prevent Nix-injected values (from the nvim process) from leaking
--- into the build. Nix-built nvim inherits vars like C_INCLUDE_PATH
--- pointing into /nix/store, which breaks GCC's #include_next chain
--- for system headers (stdlib.h, etc.).
---@return table<string,string>
local function docker_build_env()
	local env = {}
	local cur = vim.fn.environ()

	-- Start with a sane base PATH, but append any nix-related paths from
	-- the current env so mounted /nix/store binaries remain accessible.
	local base_path = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
	if cur.PATH then
		local nix_paths = {}
		for segment in cur.PATH:gmatch("[^:]+") do
			if segment:match("^/nix/") or segment:match("^/home/.-/%.nix") then
				table.insert(nix_paths, segment)
			end
		end
		if #nix_paths > 0 then
			base_path = base_path .. ":" .. table.concat(nix_paths, ":")
		end
	end
	env.PATH = base_path

	local safe_vars = {
		"HOME",
		"USER",
		"TERM",
		"LANG",
		-- ROS2
		"AMENT_PREFIX_PATH",
		"COLCON_PREFIX_PATH",
		"ROS_DISTRO",
		"ROS_VERSION",
		"ROS_PACKAGE_PATH",
		"PYTHONPATH",
		-- Build
		"CMAKE_PREFIX_PATH",
		-- Nix
		"NIX_PROFILES",
		"NIX_SSL_CERT_FILE",
	}
	for _, var in ipairs(safe_vars) do
		if cur[var] ~= nil then
			env[var] = cur[var]
		end
	end

	-- Force SHELL to bash so overseer/vim.system doesn't pick up zsh or
	-- another shell from the container env that may behave differently.
	env.SHELL = "/bin/bash"

	-- Explicitly clear compiler/linker path variables that Nix may have
	-- injected into the nvim process. If left set, they pollute GCC's
	-- include search order and break #include_next for system headers.
	-- The build script will set correct values via lib_path_exports().
	env.C_INCLUDE_PATH = ""
	env.CPLUS_INCLUDE_PATH = ""
	env.LIBRARY_PATH = ""
	env.LD_LIBRARY_PATH = ""
	env.NIX_CFLAGS_COMPILE = ""
	env.NIX_LDFLAGS = ""
	env.NIX_CC_WRAPPER_TARGET_HOST = ""
	env.NIX_BINTOOLS_WRAPPER_TARGET_HOST = ""

	-- The nvim Nix wrapper exports CMake package hints pointing into /nix/store.
	-- In a container these make find_package() pick Nix's fmt/spdlog/OpenSSL
	-- instead of the distro's, causing "DSO missing from command line" errors.
	env.fmt_DIR = ""
	env.spdlog_DIR = ""
	env.OPENSSL_ROOT_DIR = ""

	return env
end

--- Detect the multiarch triplet for library paths.
--- Returns e.g. "x86_64-linux-gnu" or "aarch64-linux-gnu".
---@return string
local function detect_multiarch()
	local arch = vim.fn.trim(vim.fn.system("dpkg-architecture -qDEB_HOST_MULTIARCH 2>/dev/null"))
	if arch == "" then
		local uname = vim.fn.trim(vim.fn.system("uname -m 2>/dev/null"))
		if uname == "aarch64" then
			arch = "aarch64-linux-gnu"
		else
			arch = "x86_64-linux-gnu"
		end
	end
	return arch
end

--- Capture env vars after sourcing build_setup.sh, so the debug adapter
--- sees the same LD_LIBRARY_PATH/AMENT_PREFIX_PATH the build used.
---@param root string
---@return table<string,string>
local function docker_run_env(root)
	local setup_file = root .. "/.nvim/dev/build_setup.sh"
	local base_env = docker_build_env()
	local arch = detect_multiarch()

	local script
	if vim.fn.filereadable(setup_file) == 1 then
		script = string.format('source "%s" >/dev/null 2>&1; ', setup_file)
	else
		script = string.format('export LD_LIBRARY_PATH="/usr/lib/%s"; ', arch)
	end
	-- Source the colcon overlay so the debuggee loads freshly built libraries
	-- instead of the stale copies in the underlay.
	local overlay = root .. "/.nvim/colcon/install/local_setup.bash"
	if vim.fn.filereadable(overlay) == 1 then
		script = script .. string.format('source "%s" >/dev/null 2>&1; ', overlay)
	end
	script = script .. "env"

	local result = vim.system({ "/bin/bash", "-c", script }, { env = base_env, text = true }):wait()
	if result.code ~= 0 then
		vim.notify("Failed to capture run environment; falling back to build env.", vim.log.levels.WARN)
		return base_env
	end

	local env = vim.deepcopy(base_env)
	for line in result.stdout:gmatch("[^\r\n]+") do
		local k, v = line:match("^([%w_]+)=(.*)$")
		if k then
			env[k] = v
		end
	end
	return env
end

--- Generate shell export lines for library paths.
--- Called inside the build script so only cmake/make/gcc see these —
--- the parent shell/dynamic linker is unaffected.
---
--- IMPORTANT: We only set LD_LIBRARY_PATH and LIBRARY_PATH here.
--- We do NOT set C_INCLUDE_PATH or CPLUS_INCLUDE_PATH because GCC
--- already knows where its system headers are. Setting these variables
--- inserts paths into GCC's search order between the C++ standard library
--- headers and the C system headers, which breaks #include_next chains
--- (e.g. /usr/include/c++/13/cstdlib -> #include_next <stdlib.h> fails
--- because the injected path position causes the search to skip past
--- /usr/include/stdlib.h).
---
--- The Nix-contaminated values are already cleared to "" by
--- docker_build_env() in the process env — that's sufficient.
---@return string
local function lib_path_exports()
	local arch = detect_multiarch()
	return string.format(
		[[# Set clean library paths for the system linker.
# NOTE: C_INCLUDE_PATH and CPLUS_INCLUDE_PATH are intentionally left unset.
# GCC knows its own system include paths. Setting these variables breaks
# #include_next in the C++ standard library headers.
export LD_LIBRARY_PATH="/usr/lib/%s"
export LIBRARY_PATH="/usr/lib/%s"
# Unset Nix compiler wrapper variables in case they leaked through
unset NIX_CFLAGS_COMPILE NIX_LDFLAGS NIX_CC_WRAPPER_TARGET_HOST NIX_BINTOOLS_WRAPPER_TARGET_HOST 2>/dev/null || true
unset C_INCLUDE_PATH CPLUS_INCLUDE_PATH 2>/dev/null || true
# Nix-wrapper CMake hints must not override the container's system packages.
unset fmt_DIR spdlog_DIR OPENSSL_ROOT_DIR 2>/dev/null || true
]],
		arch,
		arch
	)
end

--- Build the shell command that configures + builds a single package.
---@param root string    repo root
---@param pkg_path string absolute path to the package directory
---@param in_docker boolean whether we're in a container
---@return string
local function cmake_build_cmd(root, pkg_path, in_docker)
	local build_dir = root .. "/.nvim/clangd"
	local setup_file = root .. "/.nvim/dev/build_setup.sh"
	local source_cmd = ""
	local lib_exports = ""

	if vim.fn.filereadable(setup_file) == 1 then
		source_cmd = string.format('source "%s" && ', setup_file)
	else
		vim.notify("No setup file found (<repo_root>/.nvim/dev/build_setup.sh)", vim.log.levels.INFO)
	end

	if in_docker then
		lib_exports = lib_path_exports()
	end

	return string.format(
		[[set -euo pipefail
echo "=== Build started ==="
echo "Build dir: %s"
echo "Package:   %s"
%s
echo "=== Compiler env ==="
echo "  C_INCLUDE_PATH=${C_INCLUDE_PATH:-<unset>}"
echo "  CPLUS_INCLUDE_PATH=${CPLUS_INCLUDE_PATH:-<unset>}"
echo "  LD_LIBRARY_PATH=${LD_LIBRARY_PATH:-<unset>}"
echo "  CC=$(which cc 2>/dev/null || echo '<not found>')"
echo "  CXX=$(which c++ 2>/dev/null || echo '<not found>')"

BUILD_DIR="%s"
PKG_DIR="%s"
ROOT_DIR="%s"

# Clean and recreate build dir
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"
cd "$BUILD_DIR"

echo "=== Running CMake configure ==="
%scmake -DCMAKE_EXPORT_COMPILE_COMMANDS=ON -DCMAKE_BUILD_TYPE=Debug "$PKG_DIR"

echo "=== Building ==="
cmake --build . -j "$(nproc 2>/dev/null || echo 4)"

# Symlink compile_commands.json to repo root for clangd
ln -sf "$BUILD_DIR/compile_commands.json" "$ROOT_DIR/compile_commands.json"
echo "=== Build finished successfully ==="]],
		build_dir,
		pkg_path,
		lib_exports,
		build_dir,
		pkg_path,
		root,
		source_cmd
	)
end

--- Build the shell command that runs the repo's colcon hook.
---@param root string    repo root
---@param script string  path to colcon_build.sh
---@param pkg table      picked package (pkg.all = build everything)
---@param in_docker boolean whether we're in a container
---@return string
local function colcon_build_cmd(root, script, pkg, in_docker)
	local pkg_arg = pkg.all and "" or (" " .. vim.fn.shellescape(pkg.name))
	-- clangd reads its database from .nvim/clangd (see nvim-lspconfig.lua),
	-- so point that at the merged colcon database.
	local clangd_dir = root .. "/.nvim/clangd"
	return string.format(
		[[set -euo pipefail
%s
bash %s%s
mkdir -p %s
ln -sf %s %s
echo "=== Build finished successfully ==="]],
		in_docker and lib_path_exports() or "",
		vim.fn.shellescape(script),
		pkg_arg,
		vim.fn.shellescape(clangd_dir),
		vim.fn.shellescape(root .. "/.nvim/colcon/compile_commands.json"),
		vim.fn.shellescape(clangd_dir .. "/compile_commands.json")
	)
end

--- Whether `path` is an ELF binary (filters out wrapper scripts).
---@param path string
---@return boolean
local function is_elf(path)
	local f = io.open(path, "rb")
	if not f then
		return false
	end
	local magic = f:read(4)
	f:close()
	return magic == "\127ELF"
end

--- Find executables produced by the build.
--- Colcon installs them to install/<pkg>/lib/<pkg>/; with --symlink-install
--- those are symlinks, hence `find -L`.
---@param root string
---@return string[]
local function find_executables(root)
	local search
	if colcon_script(root) then
		search = "-L "
			.. vim.fn.shellescape(root .. "/.nvim/colcon/install")
			.. " -mindepth 4 -maxdepth 4 -path '*/lib/*'"
	else
		search = vim.fn.shellescape(root .. "/.nvim/clangd") .. " -maxdepth 3"
	end
	local cmd = string.format(
		"find %s -type f -executable -not -name '*.so' -not -name '*.so.*' -not -name '*.a' "
			.. "-not -name 'CMake*' -not -name '*.cmake' -not -name 'Makefile' "
			.. "-not -name '*.sh' -not -name '*.py' 2>/dev/null",
		search
	)
	local output = vim.fn.systemlist(cmd)
	local exes = {}
	for _, line in ipairs(output) do
		if line ~= "" and is_elf(line) then
			table.insert(exes, line)
		end
	end
	table.sort(exes)
	return exes
end

--- Convert a flat env table into cppdbg's {name, value} array format.
---@param env table<string,string>|nil
---@return table[]|nil
local function to_cppdbg_environment(env)
	if not env then
		return nil
	end
	local list = {}
	for k, v in pairs(env) do
		table.insert(list, { name = k, value = v })
	end
	return list
end

--- Prompt the user to pick an executable and launch nvim-dap.
---@param root string
---@param run_env table<string,string>|nil
local function pick_and_debug(root, run_env)
	local exes = find_executables(root)
	if #exes == 0 then
		local dir = colcon_script(root) and ".nvim/colcon/install/" or ".nvim/clangd/"
		vim.notify("No executables found in " .. dir, vim.log.levels.WARN)
		return
	end

	vim.ui.select(exes, {
		prompt = "Select executable to debug:",
		format_item = function(exe)
			return vim.fn.fnamemodify(exe, ":t") .. "  (" .. exe .. ")"
		end,
	}, function(choice)
		if not choice then
			return
		end

		local dap = require("dap")

		local adapter_name = dap.adapters.codelldb and "codelldb"
			or dap.adapters.cppdbg and "cppdbg"
			or dap.adapters.lldb and "lldb"
			or dap.adapters.gdb and "gdb"
			or nil

		if not adapter_name then
			vim.notify(
				"No C++ DAP adapter found. Configure dap.adapters.codelldb, cppdbg, or gdb.",
				vim.log.levels.ERROR
			)
			return
		end

		local config = {
			name = "Debug: " .. vim.fn.fnamemodify(choice, ":t"),
			type = adapter_name,
			request = "launch",
			program = choice,
			cwd = root,
			stopOnEntry = false,
			args = {},
			setupCommands = {
				{ text = "-enable-pretty-printing", description = "enable pretty printing", ignoreFailures = false },
			},
		}

		if adapter_name == "cppdbg" then
			config.environment = to_cppdbg_environment(run_env)
		else
			config.env = run_env
		end

		dap.run(config)
	end)
end

-- ---------------------------------------------------------------------------
-- Task runner functions
-- ---------------------------------------------------------------------------

local function run_build(opts)
	opts = opts or {}
	local root = find_root()
	if not root then
		vim.notify("Cannot find project root.", vim.log.levels.ERROR)
		return
	end

	local in_docker = is_in_docker()
	local script = colcon_script(root)
	local pkgs = script and discover_colcon_packages(root) or discover_packages(root)

	pick_package(pkgs, function(pkg)
		local cmd = script and colcon_build_cmd(root, script, pkg, in_docker)
			or cmake_build_cmd(root, pkg.path, in_docker)
		local env = nil
		if in_docker then
			env = docker_build_env()
		end

		local task = overseer.new_task({
			name = "Build: " .. pkg.name,
			cmd = "/bin/bash",
			args = { "-c", cmd },
			env = env,
			cwd = root,
			components = {
				{ "on_output_quickfix", open_on_exit = "failure" },
				"on_result_diagnostics",
				"default",
			},
		})
		task:start()

		if opts.on_complete then
			task:subscribe("on_complete", function(_, status)
				if status == "SUCCESS" then
					opts.on_complete()
				else
					vim.notify("Build failed — not proceeding.", vim.log.levels.WARN)
				end
			end)
		end
	end)
end

local function run_debug()
	local root = find_root()
	if not root then
		vim.notify("Cannot find project root.", vim.log.levels.ERROR)
		return
	end

	run_build({
		on_complete = function()
			vim.schedule(function()
				-- Colcon builds need the overlay sourced even outside Docker,
				-- since ament packages find each other via LD_LIBRARY_PATH.
				local needs_env = is_in_docker() or colcon_script(root) ~= nil
				local run_env = needs_env and docker_run_env(root) or nil
				pick_and_debug(root, run_env)
			end)
		end,
	})
end

local function run_clean()
	local root = find_root()
	if not root then
		vim.notify("Cannot find project root.", vim.log.levels.ERROR)
		return
	end

	local build_dir = root .. (colcon_script(root) and "/.nvim/colcon" or "/.nvim/clangd")
	local task = overseer.new_task({
		name = "Clean build",
		cmd = "/bin/bash",
		args = {
			"-c",
			string.format('rm -rf "%s" && echo "Build directory cleaned." || echo "Nothing to clean."', build_dir),
		},
		cwd = root,
		components = { "default" },
	})
	task:start()
end

local function run_configure()
	local root = find_root()
	if not root then
		vim.notify("Cannot find project root.", vim.log.levels.ERROR)
		return
	end

	if colcon_script(root) then
		vim.notify("colcon configures incrementally; use cpp_build instead.", vim.log.levels.INFO)
		return
	end

	local in_docker = is_in_docker()
	local pkgs = discover_packages(root)

	pick_package(pkgs, function(pkg)
		local build_dir = root .. "/.nvim/clangd"
		local setup_file = root .. "/.nvim/dev/build_setup.sh"
		local source_cmd = ""
		local lib_exports = ""

		if vim.fn.filereadable(setup_file) == 1 then
			source_cmd = string.format('source "%s" && ', setup_file)
		else
			vim.notify("No setup file found (<repo_root>/.nvim/dev/build_setup.sh)", vim.log.levels.INFO)
		end
		if in_docker then
			lib_exports = lib_path_exports()
		end

		local cmd = string.format(
			[[set -euo pipefail
%s
BUILD_DIR="%s"
PKG_DIR="%s"
ROOT_DIR="%s"

mkdir -p "$BUILD_DIR" && cd "$BUILD_DIR"
echo "=== Configuring %s ==="
%scmake -DCMAKE_EXPORT_COMPILE_COMMANDS=ON -DCMAKE_BUILD_TYPE=Debug "$PKG_DIR"
ln -sf "$BUILD_DIR/compile_commands.json" "$ROOT_DIR/compile_commands.json"
echo "=== Configure done ==="]],
			lib_exports,
			build_dir,
			pkg.path,
			root,
			pkg.name,
			source_cmd
		)

		local env = nil
		if in_docker then
			env = docker_build_env()
		end

		local task = overseer.new_task({
			name = "Configure: " .. pkg.name,
			cmd = "/bin/bash",
			args = { "-c", cmd },
			env = env,
			cwd = root,
			components = {
				{ "on_output_quickfix", open_on_exit = "failure" },
				"default",
			},
		})
		task:start()
	end)
end

-- ---------------------------------------------------------------------------
-- Register as proper overseer templates (so :OverseerRun shows them)
-- ---------------------------------------------------------------------------
for _, tmpl in ipairs({
	{
		name = "cpp_build",
		desc = "CMake configure + build a C++ package",
		run = run_build,
	},
	{
		name = "cpp_debug",
		desc = "Build then debug a C++ executable with nvim-dap",
		run = run_debug,
	},
	{
		name = "cpp_clean",
		desc = "Remove the build directory (.nvim/clangd or .nvim/colcon)",
		run = run_clean,
	},
	{
		name = "cpp_configure",
		desc = "CMake configure only (no build)",
		run = run_configure,
	},
}) do
	overseer.register_template({
		name = tmpl.name,
		desc = tmpl.desc,
		builder = function()
			vim.schedule(tmpl.run)
			return nil
		end,
		condition = {
			callback = function()
				return find_root() ~= nil
			end,
		},
	})
end

-- ---------------------------------------------------------------------------
-- Keymaps
-- ---------------------------------------------------------------------------

vim.keymap.set("n", "<leader>c", "<nop>", { desc = "cpp" })
vim.keymap.set("n", "<leader>cb", run_build, { desc = "Build CMake package (overseer)" })
vim.keymap.set("n", "<leader>cd", run_debug, { desc = "Build + debug C++ (overseer + dap)" })
vim.keymap.set("n", "<leader>cc", run_configure, { desc = "CMake configure only" })
vim.keymap.set("n", "<leader>cx", run_clean, { desc = "Clean build directory" })
