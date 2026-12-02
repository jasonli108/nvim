local ls = require("luasnip")
-- some shorthands...
local s = ls.snippet
local t = ls.text_node
local i = ls.insert_node

local function count_triple_double_quotes(text)
	local count = 0
	local idx = 1
	while true do
		local found = text:find('"""', idx, true)
		if not found then
			break
		end
		count = count + 1
		idx = found + 3
	end
	return count
end

local function is_opening_triple_quote(line_to_cursor, matched_trigger)
	local prefix = line_to_cursor:sub(1, #line_to_cursor - #matched_trigger)
	if prefix:sub(-1) == '"' then
		return false
	end

	local row = vim.api.nvim_win_get_cursor(0)[1]
	local prev_lines = vim.api.nvim_buf_get_lines(0, 0, row - 1, false)
	local total = count_triple_double_quotes(prefix)
	for _, line in ipairs(prev_lines) do
		total = total + count_triple_double_quotes(line)
	end

	return total % 2 == 0
end

ls.add_snippets("python", {
	-- Your existing main snippet
	s({ trig = "main", name = "main header", desc = "check if __name__ is equal to __main__" }, {
		t('if __name__ == "__main__":'),
	}),

	s({ trig = "__i", name = "constructor", desc = "constructor header" }, {
		t({ "", "  " }),
		i(0, "def __init__(self): "),
	}),

	s({
		trig = "mainss",
		name = "LeetCode Solution Template",
		desc = "Template for a LeetCode solution",
	}, {
		t('if __name__ == "__main__":'),
		t({ "", "    ss = Solution()" }),
		t({ "", '    setattr(ss, "func", ss.isHappy)' }),
		t({ "", "    input_data = 0" }),
		t({ "", "    expect_result = 0" }), -- Placeholder for expect_result
		t({ "", "    actual_result = ss.func(input_data) # type: ignore" }),
		t({ "", "" }),
		t("    try:"),
		t({
			"",
			'        assert actual_result == expect_result, f"Test failed. Expected {expect_result}, got {actual_result}."',
		}),
		t({ "", "" }),
		t("    except AssertionError as e:"),
		t({ "", "        print(e)" }), -- Print exception message
	}),

	s("doc", {
		t({ '"""' }),
		t({ "", "Summary: " }),
		i(1, "Brief description of the function."),
		t({ "", "", "Args:" }),
		t({ "", "    " }),
		i(2, "arg_name: Description of the argument."),
		t({ "", "", "Returns:" }),
		t({ "", "    " }),
		i(3, "Description of the return value."),
		t({ "", '"""' }),
	}),

	s({
		trig = '"""',
		name = "Triple Quote",
		desc = "Python multi-line docstring",
		snippetType = "autosnippet",
		wordTrig = false,
		condition = is_opening_triple_quote,
	}, {
		t({ '"""', "" }),
		i(1, ""),
		t({ "", '"""' }),
	}),
})
