-- ai_explain: explain current line / selection in plain English with AI.
-- Providers: Ollama local first by default (no key), then free cloud
-- endpoints (keys from environment only, never in code):
--   ollama (qwen2.5-coder:latest -> qwen3:4b-instruct, localhost:11434)
--   -> NVIDIA_API_KEY -> GROQ_API_KEY -> OPENROUTER_API_KEY -> GEMINI_API_KEY
-- Set local_first = false in setup() to try cloud before Ollama.
local M = {}

local defaults = {
  context_lines = 5,          -- lines above/below sent as context
  display = "float",          -- "float" | "virtual" | "both"
  timeout_ms = 30000,
  max_tokens = 400,
  keymaps = true,             -- <leader>ae explain, <leader>av toggle virtual text
  local_first = true,         -- false = cloud providers before Ollama
  ollama_url = "http://localhost:11434/v1/chat/completions",
  ollama_timeout_ms = 120000, -- local model load can be slow first call
  providers = { "ollama", "nvidia", "groq", "openrouter", "gemini" },
  models = {
    ollama = "qwen2.5-coder:latest",
    nvidia = "nvidia/nemotron-3.5-super-vl-120b-a12b",
    groq = "openai/gpt-oss-120b",
    openrouter = "openrouter/free",
    gemini = "gemini-3.8-flash",
  },
  -- Ollama models tried in order (first = models.ollama default above)
  ollama_models = { "qwen2.5-coder:latest", "qwen3:4b-instruct" },
}

local PROVIDERS = {
  ollama = {
    env = nil, -- local, no key
    url = nil, -- from config.ollama_url
  },
  nvidia = {
    env = "NVIDIA_API_KEY",
    url = "https://integrate.api.nvidia.com/v1/chat/completions",
  },
  groq = {
    env = "GROQ_API_KEY",
    url = "https://api.groq.com/openai/v1/chat/completions",
  },
  openrouter = {
    env = "OPENROUTER_API_KEY",
    url = "https://openrouter.ai/api/v1/chat/completions",
  },
  gemini = {
    env = "GEMINI_API_KEY",
    url = "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions",
  },
}

M.config = vim.deepcopy(defaults)
local ns = vim.api.nvim_create_namespace("ai_explain")
local cache = {}
local virtual_on = false
local float_win = nil

local function notify(msg, level)
  vim.notify("[ai-explain] " .. msg, level or vim.log.levels.INFO)
end

function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", vim.deepcopy(defaults), opts or {})
  if M.config.local_first == false then
    local reordered = {}
    for _, n in ipairs(M.config.providers) do
      if n ~= "ollama" then reordered[#reordered + 1] = n end
    end
    reordered[#reordered + 1] = "ollama"
    M.config.providers = reordered
  end
  virtual_on = (M.config.display == "virtual" or M.config.display == "both")

  vim.api.nvim_create_user_command("ExplainLine", function()
    M.explain_line()
  end, { desc = "Explain current line in plain English (AI)" })

  vim.api.nvim_create_user_command("ExplainSelection", function(cmd)
    M.explain_range(cmd.line1, cmd.line2)
  end, { range = true, desc = "Explain selected lines in plain English (AI)" })

  vim.api.nvim_create_user_command("ExplainToggleVirtual", function()
    M.toggle_virtual()
  end, { desc = "Toggle AI explanation virtual text" })

  vim.api.nvim_create_user_command("ExplainClear", function()
    M.clear()
  end, { desc = "Clear AI explanation virtual text / float" })

  if M.config.keymaps then
    vim.keymap.set("n", "<leader>ae", M.explain_line,
      { desc = "AI explain current line" })
    vim.keymap.set("v", "<leader>ae", function()
      local s = vim.fn.line("v")
      local e = vim.fn.line(".")
      if s > e then s, e = e, s end
      vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "n", false)
      M.explain_range(s, e)
    end, { desc = "AI explain selection" })
    vim.keymap.set("n", "<leader>av", M.toggle_virtual,
      { desc = "AI explain toggle virtual text" })
  end
end

function M.toggle_virtual()
  virtual_on = not virtual_on
  if not virtual_on then
    vim.api.nvim_buf_clear_namespace(0, ns, 0, -1)
  end
  notify("virtual text " .. (virtual_on and "on" or "off"))
end

function M.clear()
  vim.api.nvim_buf_clear_namespace(0, ns, 0, -1)
  if float_win and vim.api.nvim_win_is_valid(float_win) then
    vim.api.nvim_win_close(float_win, true)
  end
  float_win = nil
end

local function build_prompt(buf, first, last)
  local ctx = M.config.context_lines
  local total = vim.api.nvim_buf_line_count(buf)
  local from = math.max(1, first - ctx)
  local to = math.min(total, last + ctx)
  local lines = vim.api.nvim_buf_get_lines(buf, from - 1, to, false)
  local numbered = {}
  for i, l in ipairs(lines) do
    local n = from + i - 1
    local mark = (n >= first and n <= last) and ">>>" or "   "
    numbered[#numbered + 1] = string.format("%s %d: %s", mark, n, l)
  end
  local target = table.concat(
    vim.api.nvim_buf_get_lines(buf, first - 1, last, false), "\n")
  local ft = vim.bo[buf].filetype
  if ft == "" then ft = "text" end
  local name = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ":t")

  local system = "You explain code in plain, simple English for a programmer "
    .. "reading unfamiliar code. Be concrete: what it does, why, inputs/outputs, "
    .. "and side effects. 3-5 short sentences or bullets. No code rewrite, "
    .. "no preamble like 'This line...'. If the line is blank/comment, say so briefly."
  local user = string.format(
    "File: %s (filetype: %s)\nContext (>>> marks the target):\n%s\n\nExplain the marked line(s):\n%s",
    name, ft, table.concat(numbered, "\n"), target)
  return system, user
end

-- One provider attempt via curl. Key goes in a 0600 temp config file,
-- never in argv (visible in ps) and never in code.
local function try_provider_model(name, model, system, user, cb)
  local p = PROVIDERS[name]
  local key = nil
  if p and p.env then
    key = os.getenv(p.env)
    if not key or key == "" then
      cb(nil, name .. ": " .. p.env .. " not set")
      return
    end
  end
  local url = (name == "ollama") and M.config.ollama_url or (p and p.url)
  local timeout_ms = (name == "ollama") and M.config.ollama_timeout_ms
    or M.config.timeout_ms
  local payload = vim.json.encode({
    model = model,
    messages = {
      { role = "system", content = system },
      { role = "user", content = user },
    },
    max_tokens = M.config.max_tokens,
    temperature = 0.2,
  })

  local cfg = vim.fn.tempname()
  local body = vim.fn.tempname()
  local cfg_lines = { 'header = "Content-Type: application/json"' }
  if key then
    table.insert(cfg_lines, 1,
      'header = "Authorization: Bearer ' .. key .. '"')
  end
  vim.fn.writefile(cfg_lines, cfg)
  vim.fn.writefile({ payload }, body)
  vim.fn.setfperm(cfg, "rw-------")
  vim.fn.setfperm(body, "rw-------")

  local cmd = {
    "curl", "-sS", "--max-time", tostring(math.floor(timeout_ms / 1000)),
    "-K", cfg, "--data-binary", "@" .. body, url,
  }
  local function done(code, stdout, stderr)
    vim.fn.delete(cfg)
    vim.fn.delete(body)
    if code ~= 0 then
      cb(nil, name .. ": curl exit " .. code .. " " .. vim.trim(stderr or ""))
      return
    end
    local ok, decoded = pcall(vim.json.decode, stdout or "")
    if not ok or type(decoded) ~= "table" then
      cb(nil, name .. ": bad JSON response")
      return
    end
    if decoded.error then
      local msg = type(decoded.error) == "table" and decoded.error.message or decoded.error
      cb(nil, name .. ": " .. tostring(msg))
      return
    end
    local choice = decoded.choices and decoded.choices[1]
    local content = choice and choice.message and choice.message.content
    if not content or vim.trim(content) == "" then
      cb(nil, name .. ": empty response")
      return
    end
    content = content:gsub("<think>.-</think>", "")
    cb(vim.trim(content), nil, name == "ollama" and ("ollama/" .. model) or name)
  end

  if vim.system then
    vim.system(cmd, { text = true }, function(res)
      vim.schedule(function() done(res.code, res.stdout, res.stderr) end)
    end)
  else
    -- Neovim < 0.10 fallback
    local out, err = {}, {}
    vim.fn.jobstart(cmd, {
      stdout_buffered = true,
      stderr_buffered = true,
      on_stdout = function(_, d) out = d end,
      on_stderr = function(_, d) err = d end,
      on_exit = function(_, code)
        done(code, table.concat(out, "\n"), table.concat(err, "\n"))
      end,
    })
  end
end

-- Ollama tries each local model in order; cloud providers one model.
local function try_provider(name, system, user, cb)
  if name ~= "ollama" then
    try_provider_model(name, M.config.models[name], system, user, cb)
    return
  end
  local models = M.config.ollama_models or { M.config.models.ollama }
  local idx, errs = 0, {}
  local function next_model()
    idx = idx + 1
    if not models[idx] then
      cb(nil, table.concat(errs, "; "))
      return
    end
    try_provider_model(name, models[idx], system, user,
      function(text, err, used)
        if text then cb(text, nil, used)
        else errs[#errs + 1] = err; next_model() end
      end)
  end
  next_model()
end

local function ask(system, user, cb)
  local idx = 0
  local errors = {}
  local function next_provider()
    idx = idx + 1
    local name = M.config.providers[idx]
    if not name then
      cb(nil, table.concat(errors, "; "))
      return
    end
    try_provider(name, system, user, function(text, err, used)
      if text then
        cb(text, nil, used)
      else
        errors[#errors + 1] = err
        next_provider()
      end
    end)
  end
  next_provider()
end

local function show_float(text, provider)
  M.clear()
  local lines = vim.split(text, "\n", { plain = true })
  local width = 20
  for _, l in ipairs(lines) do width = math.max(width, #l) end
  width = math.min(width + 2, math.floor(vim.o.columns * 0.8), 90)
  local height = math.min(#lines + 1, math.floor(vim.o.lines * 0.6))
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].filetype = "markdown"
  vim.bo[buf].modifiable = false
  float_win = vim.api.nvim_open_win(buf, true, {
    relative = "cursor",
    row = 1,
    col = 0,
    width = width,
    height = height,
    style = "minimal",
    border = "rounded",
    title = " Explain (" .. (provider or "ai") .. ") ",
    title_pos = "center",
  })
  vim.wo[float_win].wrap = true
  vim.wo[float_win].linebreak = true
  for _, k in ipairs({ "q", "<Esc>" }) do
    vim.keymap.set("n", k, function() M.clear() end,
      { buffer = buf, nowait = true, desc = "Close explanation" })
  end
end

local function show_virtual(buf, line, text)
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  local short = text:gsub("%s+", " ")
  if #short > 110 then short = short:sub(1, 107) .. "..." end
  vim.api.nvim_buf_set_extmark(buf, ns, line - 1, 0, {
    virt_text = { { "  -- " .. short, "Comment" } },
    virt_text_pos = "eol",
  })
end

function M.explain_range(first, last)
  local buf = vim.api.nvim_get_current_buf()
  local system, user = build_prompt(buf, first, last)
  local cache_key = buf .. ":" .. first .. ":" .. last .. ":" .. user
  local function render(text, provider)
    if virtual_on then show_virtual(buf, last, text) end
    if M.config.display ~= "virtual" or not virtual_on then
      show_float(text, provider)
    end
  end
  if cache[cache_key] then
    render(cache[cache_key].text, cache[cache_key].provider)
    return
  end
  notify("explaining...")
  ask(system, user, function(text, err, provider)
    if not text then
      notify("all providers failed: " .. tostring(err), vim.log.levels.ERROR)
      return
    end
    cache[cache_key] = { text = text, provider = provider }
    render(text, provider)
  end)
end

function M.explain_line()
  local line = vim.api.nvim_win_get_cursor(0)[1]
  M.explain_range(line, line)
end

-- exposed for tests
M._providers = PROVIDERS
M._build_prompt = build_prompt
M._ask = ask

return M
