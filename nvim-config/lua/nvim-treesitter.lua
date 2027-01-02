-- Parsers are installed in the nix config; nvim-treesitter only supplies the
-- queries and indentation. Highlighting is built into Neovim, per buffer.
vim.api.nvim_create_autocmd("FileType", {
	group = vim.api.nvim_create_augroup("treesitter_start", {}),
	callback = function(args)
		-- Fails for filetypes without a parser, which keep their regex syntax
		if not pcall(vim.treesitter.start, args.buf) then
			return
		end
		local lang = vim.treesitter.language.get_lang(args.match)
		if lang and vim.treesitter.query.get(lang, "indents") then
			vim.bo[args.buf].indentexpr = "v:lua.require'nvim-treesitter'.indentexpr()"
		end
	end,
})
