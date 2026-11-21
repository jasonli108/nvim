-- Compatibility shim for Neovim 0.12+
-- In Neovim 0.12, opts.all = false was removed from vim.treesitter.query.add_directive/add_predicate.
-- Query match captures are now always passed as TSNode[] (a table of nodes).
-- Plugins written for Neovim <=0.11 (such as nvim-treesitter master branch) expect a single TSNode
-- when opts.all = false (or when opts.all is not true), causing runtime errors like
-- "attempt to call method 'range' (a nil value)" when methods are called on the table.

local ok, ts_query = pcall(require, "vim.treesitter.query")
if ok and ts_query then
  local orig_add_directive = ts_query.add_directive
  ts_query.add_directive = function(name, handler, opts)
    local needs_unwrap = not opts or (type(opts) == "table" and opts.all ~= true) or type(opts) == "boolean"
    if needs_unwrap then
      local wrapped_handler = function(match, pattern, source, directive, metadata)
        local unwrapped_match = {}
        for k, v in pairs(match) do
          unwrapped_match[k] = type(v) == "table" and v[1] or v
        end
        return handler(unwrapped_match, pattern, source, directive, metadata)
      end
      return orig_add_directive(name, wrapped_handler, opts)
    end
    return orig_add_directive(name, handler, opts)
  end

  local orig_add_predicate = ts_query.add_predicate
  ts_query.add_predicate = function(name, handler, opts)
    local needs_unwrap = not opts or (type(opts) == "table" and opts.all ~= true) or type(opts) == "boolean"
    if needs_unwrap then
      local wrapped_handler = function(match, pattern, source, predicate, metadata)
        local unwrapped_match = {}
        for k, v in pairs(match) do
          unwrapped_match[k] = type(v) == "table" and v[1] or v
        end
        return handler(unwrapped_match, pattern, source, predicate, metadata)
      end
      return orig_add_predicate(name, wrapped_handler, opts)
    end
    return orig_add_predicate(name, handler, opts)
  end
end
