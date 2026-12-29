local clip = require('grid').clip
local palette = require('palette')
local min, max, floor = math.min, math.max, math.floor
local V = {}
function V.layout(s)
  s.divider = max(106, min(s.h - 201, math.floor(s.preferred + 0.5)))
  s.lines = floor((s.divider - 86) / 20)
  s.columns = max(20, floor((s.w - 300) / 7.8))
  s.capacity = max(1, floor((s.h - s.divider - 120) / 27))
end
local function highlight(s, f, t)
  local ed = s.ed
  local colors = {
    keyword = t.purple,
    type = t.teal,
    ['function'] = t.blue,
    field = t.ink,
    number = t.peach,
    float = t.peach,
    string = t.green,
    comment = t.dim,
    operator = t.red,
    punctuation = t.dim,
    conditional = t.purple,
  }
  f.lines = {}
  for row = ed.first + 1, min(ed.first + s.lines, #ed.buf) do
    local line = ed.buf[row]
    local start = math.max(0, vim.fn.virtcol2col(0, row, ed.left + 1) - 1)
    local finish = math.min(#line, start + s.columns * 4)
    local tones, tokens = {}, {}
    for _, span in ipairs(ed.spans) do
      if span[1] == row - 1 then
        local tone = colors[span[4]:match('^[^.]+')]
        if tone then
          for i = max(start, span[2]) + 1, min(finish, span[3]) do
            tones[i] = tone
          end
        end
      end
    end
    local col = ed.left
    local last
    if start > 0 then
      col = vim.fn.strdisplaywidth(line:sub(1, start))
    end
    for i, ch in line:sub(start + 1, finish):gmatch('()([%z\1-\127\194-\244][\128-\191]*)') do
      if col >= ed.left + s.columns then
        break
      end
      local tone = tones[i + start] or t.ink
      if ch == '\t' then
        col = col + 2 - col % 2
        last = nil
      else
        if col >= ed.left then
          if not last or last.tone ~= tone then
            last = { text = '', col = col - ed.left, tone = tone }
            tokens[#tokens + 1] = last
          end
          last.text = last.text .. ch
        end
        col = col + (#ch == 1 and 1 or vim.fn.strdisplaywidth(ch))
      end
    end
    local a, b = 0, 0
    for _, sel in ipairs(ed.selection) do
      if sel[1] == row then
        a = max(0, vim.fn.strdisplaywidth(line:sub(1, sel[2])) - ed.left)
        b = min(s.columns, vim.fn.strdisplaywidth(line:sub(1, sel[3])) - ed.left)
      end
    end
    f.lines[#f.lines + 1] = { num = row, tokens = tokens, fromCol = a, span = max(0, b - a) }
  end
  f.cursor = max(0, min(s.columns - 1, ed.screenCol - ed.left))
  f.line, f.editorTotal, f.editorFirst, f.editorLines = ed.row, #ed.buf, ed.first, s.lines
end
function V.matches(p)
  local list = {}
  for _, v in ipairs(p.options or {}) do
    if v:lower():find(p.value:lower(), 1, true) then
      list[#list + 1] = v
    end
  end
  return list
end
local function rail(s, f)
  local room = s.h - 114
  local function size(i)
    return s.rail[i].kind and 28 or 35
  end
  local offset = min(s.at, s.offset)
  local y = 76
  for i = offset, s.at do
    y = y + size(i)
  end
  while y > room and offset < s.at do
    y = y - size(offset)
    offset = offset + 1
  end
  while offset > 1 and y + size(offset - 1) <= room do
    offset = offset - 1
    y = y + size(offset)
  end
  s.offset = offset
  y = 76
  f.sidebar = {}
  for i = offset, #s.rail do
    local item = s.rail[i]
    y = y + size(i)
    if y > room then
      break
    end
    local k = item.kind
    f.sidebar[#f.sidebar + 1] = {
      y = y - 28,
      label = clip(item.label, k == 'source' and 18 or 21),
      icon = k or '',
      count = item.count or '',
      active = not not (
          (k == 'source' and item.key == s.source)
          or (k == 'table' and s.title == item.key)
          or (k == 'result' and item.key == s.grid.data.id)
        ),
      focused = s.focus == 'rail' and s.at == i,
    }
  end
  s.visible = f.sidebar
end
function V.frame(s, copy)
  local p, ed = s.prompt, s.ed
  local editing = s.focus == 'editor'
  local t = palette.themes[s.theme] or palette.themes.mint
  local note = s.note
  local f = {
    linux = s.linux,
    theme = t,
    source = clip(s.source or 'Connect', 12),
    driver = s.driver,
    title = clip(s.title, 17),
    focus = s.focus,
    mode = 'GRID',
    error = s.error,
    busy = s.pending ~= nil,
    editing = editing,
    caption = '',
    choice = 0,
    filtering = not not (p and p.filter),
    dirty = s.dirty,
    divider = s.divider,
    dragging = s.grab ~= nil,
    copy = copy or '',
    prompt = '',
    choices = {},
    panel = '',
    detail = {},
  }
  if p and not p.filter then
    f.caption = p.label
    local hint = p.value:gsub('(:%/%/[^:/@ ]+:)[^@ ]*', '%1••••')
    f.prompt = #hint > 68 and '…' .. vim.fn.strcharpart(hint, max(0, vim.fn.strchars(hint) - 67))
      or hint
    local options = V.matches(p)
    local start = max(1, p.index - 6)
    f.choice = p.index - start
    for i = start, min(start + 6, #options) do
      table.insert(f.choices, clip(options[i], 65))
    end
    if p.options and #options == 0 then
      f.choice = 99
      f.choices = { 'No matches' }
    end
    if p.label == 'Theme' then
      for _, theme in pairs(palette.themes) do
        if theme.label == options[p.index] then
          t = theme
          f.theme = t
        end
      end
    end
  end
  if s.panel then
    local panel = s.panel
    f.panel = panel.title
    local count = floor((s.h - 138) / 20)
    panel.top = max(1, min(panel.top, #panel.lines - count + 1))
    for i = panel.top, min(panel.top + count - 1, #panel.lines) do
      table.insert(f.detail, panel.lines[i])
    end
  end
  rail(s, f)
  s.grid:view(f, s.w, s.capacity, t)
  if p and p.filter then
    f.filter = clip(p.value, 18)
  end
  if editing then
    local m = ed.mode:sub(1, 1)
    f.mode = m == 'i' and 'INSERT'
      or m == 'c' and 'CMD'
      or (m == 'v' or m == 'V' or m == string.char(22)) and 'VISUAL'
      or 'NORMAL'
    f.position = 'Ln ' .. ed.row .. '/' .. #ed.buf
    if note == '' then
      note = 'Esc  grid     ⌘ ↵  run     ⌘ S  save'
    end
    if ed.cmd ~= '' then
      note = ed.cmd
    end
    if #ed.items > 0 and not p then
      note = 'Tab  ' .. table.concat(ed.items, '  ')
    end
  elseif s.focus == 'rail' then
    f.mode = 'BROWSE'
    if note == '' then
      note = 'j k  navigate     /  find     ↵  open     Esc  grid'
    end
  elseif s.grid.anchor then
    f.mode = 'VISUAL'
  end
  if s.linux then
    note = note:gsub('⌘', 'Ctrl')
  end
  f.note = clip(note, floor((s.w - 390) / 8))
  if ed ~= s.lastEd or s.lastTheme ~= t or s.lastWidth ~= s.w or s.lastDivider ~= s.divider then
    local result = {}
    highlight(s, result, t)
    s.highlight, s.lastEd, s.lastTheme, s.lastWidth, s.lastDivider = result, ed, t, s.w, s.divider
  end
  for k, v in pairs(s.highlight) do
    f[k] = v
  end
  return f
end
return V
