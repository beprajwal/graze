local G = {}
G.__index = G
local min, max, floor = math.min, math.max, math.floor
local function clamp(n, lo, hi)
  return max(lo, min(hi, n))
end
local function raw(v)
  return v == vim.NIL and 'NULL' or tostring(v)
end
function G.clip(v, len)
  local s = raw(v):gsub('[\r\t\n]', ' ')
  if #s <= len then
    return s
  end
  if vim.fn.strdisplaywidth(s) <= len then
    return s
  end
  return vim.fn.strcharpart(s, 0, max(0, len - 1)) .. '…'
end
function G.delimited(data, fmt, header)
  assert(fmt == 'csv' or fmt == 'tsv', 'Expected csv or tsv')
  local sep, nl = fmt == 'csv' and ',' or '\t', fmt == 'csv' and '\r\n' or '\n'
  local lines = {}
  local function line(row)
    local fields = {}
    for i, value in ipairs(row) do
      local s = raw(value)
      if s:find('["\r\n' .. sep .. ']') then
        s = '"' .. s:gsub('"', '""') .. '"'
      end
      fields[i] = s
    end
    table.insert(lines, table.concat(fields, sep))
  end
  if header then
    local names = {}
    for i, c in ipairs(data.columns) do
      names[i] = c.name
    end
    line(names)
  end
  for _, row in ipairs(data.rows) do
    line(row)
  end
  return table.concat(lines, nl) .. (header and nl or '')
end
local function numeric(k)
  for _, prefix in ipairs({
    'int',
    'real',
    'float',
    'double',
    'numeric',
    'decimal',
    'bigint',
    'smallint',
    'money',
    'serial',
  }) do
    if vim.startswith(k, prefix) then
      return true
    end
  end
  return false
end
function G.new(data)
  data = data or { columns = {}, rows = {}, ms = 0 }
  local page = data.page or {}
  local g = setmetatable({
    data = data,
    cols = {},
    rows = data.rows,
    r = 1,
    c = page.sort or 1,
    top = 1,
    left = 1,
    shown = {},
    filter = page.filter or '',
    sort = page.sort,
    desc = page.desc,
  }, G)
  for i, c in ipairs(data.columns) do
    local width = max(#c.name + 2, #c.kind)
    local places = 0
    local num = numeric(c.kind)
    for j = 1, min(64, #data.rows) do
      local value = raw(data.rows[j][i])
      width = max(width, #value)
      if num then
        places = max(places, min(6, #(value:match('%.(%d+)$') or '')))
      end
    end
    g.cols[i] = {
      name = c.name,
      kind = c.kind,
      width = clamp(27 + 8 * width, 87, 320),
      numeric = num,
      places = places,
    }
  end
  return g
end
local function less(a, b)
  if a == b then
    return false
  end
  if a == vim.NIL then
    return false
  end
  if b == vim.NIL then
    return true
  end
  local x, y = tostring(a), tostring(b)
  if x:match('^%-?%d+$') and y:match('^%-?%d+$') then
    local neg = x:sub(1, 1) == '-'
    if neg ~= (y:sub(1, 1) == '-') then
      return neg
    end
    if neg then
      x, y = y:sub(2), x:sub(2)
    end
    x, y = x:gsub('^0+', ''), y:gsub('^0+', '')
    if #x ~= #y then
      return #x < #y
    end
    return x < y
  end
  if tonumber(x) and tonumber(y) then
    return tonumber(x) < tonumber(y)
  end
  return x < y
end
function G:apply(filter)
  self.filter, self.anchor, self.top, self.r = filter, nil, 1, 1
  self.rows = {}
  local q = filter:lower()
  for _, row in ipairs(self.data.rows) do
    for _, v in ipairs(row) do
      if q == '' or raw(v):lower():find(q, 1, true) then
        self.rows[#self.rows + 1] = row
        break
      end
    end
  end
  local i = self.sort
  if i then
    table.sort(self.rows, function(a, b)
      if self.desc then
        return less(b[i], a[i])
      end
      return less(a[i], b[i])
    end)
  end
end
function G:extend(visual)
  if #self.rows > 0 and not self.anchor then
    self.anchor = { r = self.r, c = self.c, visual = visual }
  end
end
function G:bounds()
  local a = self.anchor or self
  return min(a.r, self.r), min(a.c, self.c), max(a.r, self.r), max(a.c, self.c)
end
function G:selection(whole)
  local top, left, bottom, right = self:bounds()
  if whole then
    left, right = 1, #self.cols
  end
  local out = { row = top, column = left, columns = {}, rows = {} }
  for i = left, right do
    out.columns[#out.columns + 1] = self.data.columns[i]
  end
  for r = top, min(bottom, #self.rows) do
    local row = {}
    for c = left, right do
      row[#row + 1] = self.rows[r][c]
    end
    out.rows[#out.rows + 1] = row
  end
  return out
end
function G:column(x)
  local edge = 270
  if x < edge then
    return self.left - 1
  end
  for i, col in ipairs(self.shown) do
    edge = edge + col.width
    if x < edge then
      return self.left + i - 1
    end
  end
  return self.left + #self.shown
end
local marks = {
  paid = 'green',
  active = 'green',
  success = 'green',
  complete = 'green',
  completed = 'green',
  ready = 'green',
  ['true'] = 'green',
  t = 'green',
  failed = 'red',
  error = 'red',
  cancelled = 'red',
  refunded = 'red',
  ['false'] = 'red',
  f = 'red',
  pending = 'amber',
  queued = 'amber',
  running = 'amber',
}
local function cell(v, col, def, t, selected)
  local text = raw(v)
  local kind, name = col.kind, def.name:lower()
  local mark = (
    name == 'status'
    or name == 'state'
    or name == 'enabled'
    or name == 'active'
    or kind == 'bool'
  ) and marks[text:lower()]
  local tone = v == vim.NIL and t.dim
    or mark and t[mark]
    or col.numeric and t.blue
    or (kind:find('time') or kind:find('date')) and t.soft
    or kind:find('json') and t.dim
    or t.ink
  if def.places > 0 and text:match('^%-?%d+%.?%d*$') then
    local n, f = text:match('^(%-?%d+)%.?(%d*)$')
    text = n .. '.' .. f .. string.rep('0', max(0, def.places - #f))
  end
  return {
    text = G.clip(text, floor((col.width - 18) / 7.8) - (mark and 2 or 0)),
    tone = tone,
    marker = not not mark,
    selected = selected,
  }
end
-- Half/full pages carry the cursor with the viewport. Ctrl-E/Y move
-- only the viewport until the selected row would leave the screen.
function G:scroll(delta, count, lineOnly)
  self.top = clamp(self.top + delta, 1, #self.rows - count + 1)
  local row = lineOnly and self.r or self.r + delta
  self.r = clamp(row, self.top, min(#self.rows, self.top + count - 1))
end
function G:view(frame, w, count, t)
  local n = #self.rows
  self.r = clamp(self.r, 1, n)
  self.c = clamp(self.c, 1, #self.cols)
  self.top = clamp(self.top, max(1, self.r - count + 1), min(self.r, max(1, n - count + 1)))
  self.left = min(self.left, self.c)
  local space = w - 275
  for i = self.c, self.left, -1 do
    if self.cols[i] then
      space = space - self.cols[i].width
    end
    if space < 0 then
      self.left = i + 1
      break
    end
  end
  local columns = {}
  space = w - 275
  for i = self.left, #self.cols do
    local c = self.cols[i]
    if c.width > space and #columns > 0 then
      break
    end
    local label = G.clip(c.name, floor((c.width - 20) / 8))
    if i == self.sort then
      label = label .. (self.desc and ' ↓' or ' ↑')
    end
    columns[#columns + 1] = { name = label, kind = c.kind, width = c.width, numeric = c.numeric }
    space = space - c.width
  end
  for _, col in ipairs(columns) do
    col.width = col.width + min(112, floor(space / #columns))
  end
  self.shown = columns
  local r1, c1, r2, c2 = self:bounds()
  local rows = {}
  for r = self.top, min(n, self.top + count - 1) do
    local cells = {}
    for j, col in ipairs(columns) do
      local c = self.left + j - 1
      cells[j] = cell(
        self.rows[r][c],
        col,
        self.cols[c],
        t,
        self.anchor ~= nil and r >= r1 and r <= r2 and c >= c1 and c <= c2
      )
    end
    rows[#rows + 1] = { num = r, cells = cells }
  end
  frame.rows, frame.columns, frame.total, frame.top = rows, columns, n, self.top - 1
  frame.row, frame.col, frame.filter = self.r, self.c - self.left, G.clip(self.filter, 19)
  frame.position = self.anchor and ((r2 - r1 + 1) .. ' × ' .. (c2 - c1 + 1) .. ' selected')
    or n > 0 and ('R ' .. self.r .. '   C ' .. self.c .. '/' .. #self.cols)
    or ''
  frame.status = (self.data.page and ('Page ' .. self.data.page.number .. '   ·   ') or '')
    .. n
    .. (n ~= #self.data.rows and ' / ' .. #self.data.rows or '')
    .. (self.data.more and '+' or '')
    .. ' rows    ·    '
    .. self.data.ms
    .. ' ms'
end
return G
