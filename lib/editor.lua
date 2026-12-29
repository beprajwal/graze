-- A clean Neovim instance owns the SQL buffer, undo tree, registers and modes.
local api = vim.api
local root = vim.env.GRAZE_ROOT
local send
local function init()
  vim.o.swapfile = false
  vim.o.showmode = false
  vim.o.modeline = false
  vim.o.expandtab = true
  vim.o.tabstop = 2
  vim.o.shiftwidth = 2
  vim.o.laststatus = 0
  vim.o.showtabline = 0
  vim.wo.wrap = false
  vim.wo.foldenable = false
  vim.o.mouse = 'a'
  vim.o.mousescroll = 'ver:1,hor:1'
  vim.o.completeopt = 'menuone,noinsert,noselect'
  vim.bo.buftype = 'nofile'
  vim.bo.filetype = 'sql'
  vim.treesitter.language.add('sql', { path = root .. '/.build/sql.so' })
end
init()
local parser = vim.treesitter.get_parser(0, 'sql')
-- Upstream's numeric predicates use Lua %d patterns, not Vim regular expressions.
local highlights = table.concat(vim.fn.readfile(root .. '/.build/highlights.scm'), '\n')
highlights = highlights:gsub('#match%?', '#lua-match?'):gsub('\\%.', '[.]')
local query = vim.treesitter.query.parse('sql', highlights)
local words = {}
local function complete()
  if vim.fn.pumvisible() == 1 then
    return
  end
  local pos = api.nvim_win_get_cursor(0)[2]
  local prefix = api.nvim_get_current_line():sub(1, pos):match('[%w_]+$') or ''
  if #prefix < 2 then
    return
  end
  local items = {}
  for _, word in ipairs(words) do
    if word:lower():sub(1, #prefix) == prefix:lower() and word ~= prefix then
      table.insert(items, word)
      if #items >= 8 then
        break
      end
    end
  end
  if #items > 0 then
    vim.fn.complete(pos - #prefix + 1, items)
  end
end
api.nvim_create_autocmd('TextChangedI', { callback = complete })
vim.keymap.set('i', '<Tab>', function()
  return vim.fn.pumvisible() == 1 and '<C-n><C-y>' or '<Tab>'
end, { expr = true })
local viewport = 5
vim.o.lines = viewport + 1
local buf, tick
local function render()
  -- Let Neovim finish scroll commands before sampling the window.
  vim.cmd('redraw')
  local view = vim.fn.winsaveview()
  local changed = api.nvim_buf_get_changedtick(0) ~= tick
  if changed then
    buf = api.nvim_buf_get_lines(0, 0, -1, false)
  end
  local pos = api.nvim_win_get_cursor(0)
  local first = view.topline - 1
  local spans = {}
  local tree = parser:parse()[1]
  if tree then
    for id, node in query:iter_captures(tree:root(), 0, first, first + viewport) do
      local r, c, er, ec = node:range()
      if query.captures[id] ~= 'spell' then
        for i = math.max(first, r), math.min(first + viewport - 1, er) do
          table.insert(
            spans,
            { i, i == r and c or 0, i == er and ec or #(buf[i + 1] or ''), query.captures[id] }
          )
        end
      end
    end
  end
  local info = vim.fn.complete_info({ 'items', 'selected' })
  local items = {}
  if vim.fn.pumvisible() == 1 then
    for i, item in ipairs(info.items) do
      table.insert(items, (info.selected == i - 1 and '› ' or '  ') .. item.word)
    end
  end
  local mode = api.nvim_get_mode().mode
  local selection = {}
  if mode == 'v' or mode == 'V' or mode == string.char(22) then
    local anchor = vim.fn.getpos('v')
    local r1, c1, r2, c2 = anchor[2], anchor[3] - 1, pos[1], pos[2]
    if r1 > r2 or (r1 == r2 and c1 > c2) then
      r1, c1, r2, c2 = r2, c2, r1, c1
    end
    for i = math.max(r1, first + 1), math.min(r2, first + viewport) do
      local left, right = 0, #buf[i]
      if mode == 'v' then
        if i == r1 then
          left = c1
        end
        if i == r2 then
          right = c2 + 1
        end
      elseif mode ~= 'V' then
        left, right = math.min(c1, c2), math.max(c1, c2) + 1
      end
      table.insert(selection, { i, left, right })
    end
  end
  send({
    buf = changed and buf or nil,
    row = pos[1],
    col = pos[2],
    first = first,
    left = view.leftcol,
    screenCol = vim.fn.virtcol('.') - 1,
    mode = mode,
    selection = selection,
    cmd = vim.fn.getcmdtype() .. vim.fn.getcmdline(),
    spans = spans,
    items = items,
  })
  tick = api.nvim_buf_get_changedtick(0)
end
local serial = 0
local function refresh()
  serial = serial + 1
  local ticket = serial
  vim.defer_fn(function()
    if ticket ~= serial then
      return
    end
    local good, msg = pcall(render)
    if not good then
      send({ error = tostring(msg) })
    end
  end, 2)
end
local function handle(data)
  if data.columns then
    vim.o.columns = data.columns
  end
  if data.viewport then
    viewport = data.viewport
    vim.o.lines = viewport + 1
  end
  if data.words then
    words = data.words
  end
  if data.sql then
    vim.cmd.stopinsert()
    if api.nvim_get_mode().mode:match('^[vV]') then
      api.nvim_input('<Esc>')
    end
    vim.bo.undolevels = -1
    api.nvim_buf_set_lines(0, 0, -1, false, vim.split(data.sql, '\n', { plain = true }))
    vim.bo.undolevels = 1000
    api.nvim_win_set_cursor(0, { 1, 0 })
  end
  if data.cursor then
    local row, col = unpack(data.cursor)
    local byte = vim.fn.virtcol2col(0, row, col + 1)
    api.nvim_win_set_cursor(0, { row, math.max(0, byte - 1) })
  end
  if data.scroll then
    local x, y = unpack(data.scroll)
    for _ = 1, math.abs(y) do
      api.nvim_input_mouse('wheel', y > 0 and 'down' or 'up', '', 0, 0, 0)
    end
    for _ = 1, math.abs(x) do
      api.nvim_input_mouse('wheel', x > 0 and 'right' or 'left', '', 0, 0, 0)
    end
  end
  if data.paste then
    api.nvim_paste(data.paste, true, -1)
  end
  refresh()
end
return {
  start = function(fn)
    send = fn
  end,
  update = handle,
  refresh = refresh,
}
