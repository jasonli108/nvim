-- =========================
-- Remember folds
-- =========================

vim.opt.foldmethod = "manual"
vim.opt.foldexpr = "v:lua.vim.treesitter.foldexpr()"
vim.opt.foldlevel = 99
vim.opt.foldlevelstart = 99
vim.opt.viewoptions = "folds,cursor,curdir"

local INITIAL_FOLD_LEVEL = 2
local MAX_AUTO_FOLD_LINES = 5000

---Collect { start_line, end_line, level } fold ranges from Treesitter foldexpr.
---@param buf integer
---@return table[]
local function collect_treesitter_folds(buf)
	local line_count = vim.api.nvim_buf_line_count(buf)
	if line_count < 2 or line_count > MAX_AUTO_FOLD_LINES then
		return {}
	end

	local ok, parser = pcall(vim.treesitter.get_parser, buf)
	if not ok or not parser then
		return {}
	end
	pcall(function()
		parser:parse()
	end)

	local starts = {}
	local folds = {}
	local seen = {}
	local prev_lvl = 0

	local function close_from(from_lvl, to_lvl, end_line)
		for lvl = from_lvl, to_lvl, -1 do
			local start_line = starts[lvl]
			if start_line and end_line > start_line then
				local key = start_line .. ":" .. end_line
				if not seen[key] then
					seen[key] = true
					table.insert(folds, { start_line, end_line, lvl })
				end
			end
			starts[lvl] = nil
		end
	end

	vim.api.nvim_buf_call(buf, function()
		for lnum = 1, line_count do
			local res = tostring(vim.treesitter.foldexpr(lnum))
			local start_lvl = res:match("^>(%d+)$")
			local end_lvl = res:match("^<(%d+)$")
			local num_lvl = tonumber(res)

			if start_lvl then
				local cur_lvl = tonumber(start_lvl)
				close_from(prev_lvl, cur_lvl, lnum - 1)
				for lvl = 1, cur_lvl do
					starts[lvl] = starts[lvl] or lnum
				end
				prev_lvl = cur_lvl
			elseif end_lvl then
				local cur_lvl = tonumber(end_lvl)
				close_from(prev_lvl, cur_lvl + 1, lnum - 1)
				close_from(cur_lvl, cur_lvl, lnum)
				prev_lvl = math.max(0, cur_lvl - 1)
			elseif num_lvl and num_lvl >= 0 then
				local cur_lvl = num_lvl
				close_from(prev_lvl, cur_lvl + 1, lnum - 1)
				for lvl = 1, cur_lvl do
					starts[lvl] = starts[lvl] or lnum
				end
				prev_lvl = cur_lvl
			end
		end
	end)

	close_from(prev_lvl, 1, line_count)

	table.sort(folds, function(a, b)
		if a[1] ~= b[1] then
			return a[1] < b[1]
		end
		return a[3] < b[3]
	end)

	return folds
end

---Populate manual folds from Treesitter once on initial open, closing deeper than open_level.
---@param buf integer
---@param open_level integer
local function apply_initial_treesitter_folds(buf, open_level)
	local folds = collect_treesitter_folds(buf)
	if #folds == 0 then
		return
	end

	vim.cmd("silent! normal! zE")
	for _, f in ipairs(folds) do
		vim.cmd(string.format("silent! %d,%dfold", f[1], f[2]))
		vim.cmd(string.format("silent! %dfoldopen", f[1]))
	end

	for i = #folds, 1, -1 do
		local f = folds[i]
		if f[3] > open_level then
			vim.cmd(string.format("silent! %dfoldclose", f[1]))
		end
	end

	if vim.api.nvim_win_get_cursor(0)[1] > 1 then
		vim.cmd("silent! normal! zv")
	end
end

local fold_group = vim.api.nvim_create_augroup("remember_folds", { clear = true })

vim.api.nvim_create_autocmd("BufWinLeave", {
	group = fold_group,
	pattern = "?*",
	callback = function(ev)
		if vim.bo[ev.buf].buftype == "" and vim.api.nvim_buf_get_name(ev.buf) ~= "" then
			vim.cmd("silent! mkview")
		end
	end,
})

vim.api.nvim_create_autocmd("BufWinEnter", {
	group = fold_group,
	pattern = "?*",
	callback = function(ev)
		local buf = ev.buf
		if vim.bo[buf].buftype ~= "" or vim.api.nvim_buf_get_name(buf) == "" then
			return
		end

		-- If this buffer is already shown in another split, keep its cloned window folds
		if #vim.fn.win_findbuf(buf) > 1 and vim.b[buf].initial_folds_applied then
			vim.opt_local.foldmethod = "manual"
			vim.opt_local.foldlevel = 99
			return
		end

		local has_view = pcall(vim.cmd, "loadview")
		local was_expr_view = vim.wo.foldmethod == "expr"

		vim.opt_local.foldmethod = "manual"
		vim.opt_local.foldlevel = 99

		if (not has_view or was_expr_view) and not vim.b[buf].initial_folds_applied then
			apply_initial_treesitter_folds(buf, INITIAL_FOLD_LEVEL)
		end
		vim.b[buf].initial_folds_applied = true
	end,
})

-- =========================
-- tmux status toggle
-- =========================
if vim.env.TMUX then
	vim.api.nvim_create_autocmd("VimEnter", {
		callback = function()
			vim.fn.system({ "tmux", "set", "status", "off" })
		end,
	})

	vim.api.nvim_create_autocmd("VimLeave", {
		callback = function()
			vim.fn.system({ "tmux", "set", "status", "on" })
		end,
	})
end

-- =========================
-- FZF paste fix
-- =========================
vim.api.nvim_create_autocmd("FileType", {
	pattern = "fzf",
	group = vim.api.nvim_create_augroup("fzf_paste_fix", { clear = true }),
	callback = function()
		vim.keymap.set("t", "<C-v>", function()
			vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(vim.fn.getreg("+"), true, true, true), "n", false)
		end, { buffer = true, silent = true, desc = "Paste into FZF" })
	end,
})

-- =========================
-- Auto-reload files safely
-- =========================
vim.o.autoread = true

vim.api.nvim_create_autocmd({ "FocusGained", "BufEnter" }, {
	callback = function()
		if not vim.bo.modified then
			vim.cmd("checktime")
		end
	end,
})

vim.api.nvim_create_autocmd("FileType", {
	pattern = "python",
	callback = function()
		vim.opt_local.shiftwidth = 4
		vim.opt_local.tabstop = 4
	end,
})

-- =========================
-- Auto-stop ollama model
-- =========================
--

vim.api.nvim_create_autocmd("VimLeave", {
	callback = function()
		-- 1. Count nvim processes
		local handle = io.popen("pgrep -x nvim | wc -l")
		local result = handle:read("*a")
		handle:close()

		local nvim_instances = tonumber(result:match("%d+")) or 0

		-- 2. If it's 2 or less, this is the last instance closing
		if nvim_instances <= 2 then
			local model = "qwen2.5-coder:latest"
			-- Use 'nohup' and 'prompt: ""' to ensure success
			local cmd = string.format(
				"nohup curl -s -X POST http://localhost:11434/api/generate "
					.. '-d \'{"model": "%s", "prompt": "", "keep_alive": 0}\' >/dev/null 2>&1 &',
				model
			)
			os.execute(cmd)
		end
	end,
})
