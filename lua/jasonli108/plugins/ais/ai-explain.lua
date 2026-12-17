-- AI explainer: plain-English explanation of the current line / selection.
-- Local module at lua/ai_explain/init.lua (no external plugin to install).
-- Ollama local first (qwen2.5-coder:latest -> qwen3:4b-instruct,
-- localhost:11434, no key), then cloud keys from environment only:
--   NVIDIA_API_KEY -> GROQ_API_KEY -> OPENROUTER_API_KEY -> GEMINI_API_KEY
return {
	dir = vim.fn.stdpath("config"),
	name = "ai-explain",
	cmd = { "ExplainLine", "ExplainSelection", "ExplainToggleVirtual", "ExplainClear" },
	keys = {
		{ "<leader>ae", mode = "n", desc = "AI explain current line" },
		{ "<leader>ae", mode = "v", desc = "AI explain selection" },
		{ "<leader>av", mode = "n", desc = "AI explain toggle virtual text" },
	},
	config = function()
		require("ai_explain").setup({
			context_lines = 5,
			display = "float", -- "float" | "virtual" | "both"
			local_first = true, -- false = cloud before Ollama
			ollama_url = "http://localhost:11434/v1/chat/completions",
			ollama_models = { "qwen2.5-coder:latest", "qwen3:4b-instruct" },
		})
	end,
}
