-- Server defaults (filetypes, root markers) come from nvim-lspconfig's lsp/*.lua
vim.lsp.config("*", { capabilities = require("cmp_nvim_lsp").default_capabilities() })

vim.lsp.config("rust_analyzer", {
	settings = {
		["rust-analyzer"] = {
			cargo = {
				noDefaultFeatures = true,
			},
			checkOnSave = {
				command = "clippy",
			},
			inlayHints = {
				parameterHints = true,
			},
		},
	},
})

local clangd_on_attach = vim.lsp.config.clangd.on_attach
vim.lsp.config("clangd", {
	cmd = {
		"clangd",
		"--background-index",
		"--clang-tidy",
		"--header-insertion=iwyu",
		"--completion-style=detailed",
		"--function-arg-placeholders=1",
	},
	init_options = {
		compilationDatabasePath = ".nvim/clangd",
	},
	on_attach = function(client, bufnr)
		client.server_capabilities.signatureHelpProvider = false
		clangd_on_attach(client, bufnr) -- keeps :LspClangdSwitchSourceHeader
	end,
})

vim.lsp.config("gopls", {
	settings = {
		gopls = {
			analyses = {
				unusedparams = true,
				shadow = true,
			},
			staticcheck = true,
			gofumpt = true,
		},
	},
})

vim.lsp.config("pyright", {
	before_init = function(_, config)
		local venv_python = (config.root_dir or vim.fn.getcwd()) .. "/.venv/bin/python"
		if vim.fn.executable(venv_python) == 1 then
			config.settings.python.pythonPath = venv_python
		end
	end,
})

vim.lsp.enable({
	"rust_analyzer",
	"clangd",
	"gopls",
	"lua_ls",
	"pyright",
	"svelte",
	"ts_ls",
	"taplo",
})

vim.fn.sign_define("DapBreakpoint", { text = "", texthl = "DapBreakpoint" })
vim.fn.sign_define(
	"DapStopped",
	{ text = "", texthl = "DapStopped", numhl = "DapStopped", linehl = "DapStoppedLine" }
)
vim.fn.sign_define("DapBreakpointRejected", {
	text = "",
	texthl = "DapBreakpointRejected",
	linehl = "DapBreakpointRejected",
	numhl = "DapBreakpointRejected",
})
vim.fn.sign_define("DapLogPoint", { text = "", texthl = "DapLogPoint" })

vim.api.nvim_set_hl(0, "DapBreakpoint", { fg = "#ea6962" })
vim.api.nvim_set_hl(0, "DapLogPoint", { fg = "#7daea3" })
vim.api.nvim_set_hl(0, "DapStopped", { fg = "#a9b665" })
vim.api.nvim_set_hl(0, "DapStoppedLine", { bg = "#282828" })
vim.api.nvim_set_hl(0, "DapBreakpointRejected", { fg = "#d3869b" })
