local S = require('store')
local G = require('grid')
local V = require('view')
local P = require('palette')
local E = require('editor')
local T = require('tunnels')
local uv, api = vim.uv, vim.api
local min, max, floor = math.min, math.max, math.floor
local root = vim.env.GRAZE_ROOT
if jit.os == 'Linux' then
  for i, v in ipairs(P.help) do
    P.help[i] = v:gsub('⌘', 'Ctrl')
  end
end
local test = vim.env.GRAZE_TEST == '1'
local embedded = vim.env.GRAZE_EMBEDDED == '1'
local shot = vim.env.GRAZE_SHOT or ''
local s = {
  w = 1320,
  h = 838,
  linux = jit.os == 'Linux',
  focus = 'grid',
  title = 'Query',
  note = '',
  error = false,
  dirty = false,
  grid = G.new(),
  at = 1,
  offset = 1,
  rail = {},
  tables = {},
  driver = '',
  revision = 0,
  theme = S.get('settings', 'theme', { name = 'mint' }).name,
  preferred = S.get('settings', 'split', { divider = 186 }).divider,
}
local output, input = uv.new_pipe(false), uv.new_pipe(false)
local handles = {}
local closed, painting = false, false
local function show(msg, err)
  s.note = msg or ''
  s.error = err or false
end
local function render(copy)
  if closed or not s.ed or s.loading then
    return
  end
  if copy then
    output:write(vim.json.encode(V.frame(s, copy)) .. '\n')
    return
  end
  if painting then
    return
  end
  painting = true
  vim.schedule(function()
    painting = false
    if closed or not s.ed or s.loading then
      return
    end
    local ok, frame = pcall(function()
      return vim.json.encode(V.frame(s))
    end)
    if not ok then
      io.stderr:write(frame .. '\n')
      return
    end
    output:write(frame .. '\n')
  end)
end
local function guard(fn, ...)
  local ok, msg = pcall(fn, ...)
  if not ok then
    show(tostring(msg):gsub('^.-%.lua:%d+: ', ''), true)
  end
  render()
end
local function task(action, name, sql, done)
  local args = { root .. '/graze', action }
  if name then
    table.insert(args, name)
  end
  if sql then
    table.insert(args, '-')
  end
  return vim.system(
    args,
    { stdin = sql, timeout = 85000 },
    vim.schedule_wrap(function(res)
      if closed then
        return
      end
      local ok, value = pcall(vim.json.decode, res.code == 0 and res.stdout or res.stderr)
      if not ok then
        return guard(done, nil, 'Command failed or timed out')
      end
      if res.code ~= 0 then
        guard(done, nil, value.error or 'Command failed')
      else
        guard(done, value)
      end
    end)
  )
end
local function reflow()
  V.layout(s)
  E.update({ columns = s.columns, viewport = s.lines })
end
local function resize(delta)
  s.preferred = delta == 0 and 186 or s.divider + delta * 20
  reflow()
  s.preferred = s.divider
  if shot == '' then
    S.put('settings', 'split', { divider = s.divider })
  end
end
local draftTimer = uv.new_timer()
local function sql()
  return s.loading or (s.ed and table.concat(s.ed.buf, '\n')) or ''
end
local function saveDraft()
  draftTimer:stop()
  if shot ~= '' or not s.dirty or not sql():match('%S') then
    return
  end
  s.draft = s.draft or S.id()
  S.put('drafts', s.draft, { sql = sql(), source = s.source, updated = os.time() })
  S.trim('drafts', 20)
end
local function clearDraft()
  draftTimer:stop()
  if s.draft then
    uv.fs_unlink(S.path('drafts', s.draft))
  end
  s.dirty = false
  s.draft = nil
  s.original = sql()
end
local function load(text, dirty)
  saveDraft()
  s.draft = nil
  s.dirty = dirty or false
  s.original = dirty and '' or text
  s.loading = text
  s.revision = s.revision + 1
  E.update({ sql = text })
end
E.start(function(ed)
  if ed.error then
    show(ed.error, true)
    s.loading = nil
    render()
    return
  end
  local changed = ed.buf ~= nil
  ed.buf = ed.buf or s.ed.buf
  s.ed = ed
  if s.wantInsert then
    s.wantInsert = nil
    if ed.mode == 'n' then
      api.nvim_input('i')
      E.refresh()
    end
  end
  s.loading = nil
  if changed then
    s.dirty = sql() ~= s.original
  end
  if changed and s.dirty then
    draftTimer:start(
      300,
      0,
      vim.schedule_wrap(function()
        if not closed then
          guard(saveDraft)
        end
      end)
    )
  end
  render()
end)
local function words()
  local items = {}
  for _, v in ipairs(s.tables) do
    table.insert(items, v.name)
  end
  for _, v in ipairs(s.grid.cols) do
    table.insert(items, v.name)
  end
  for word in
    ('SELECT FROM WHERE GROUP BY ORDER LIMIT OFFSET WITH JOIN LEFT INNER RIGHT ON AND NOT OR AS ASC DESC HAVING DISTINCT COUNT SUM AVG MIN MAX IS NULL CASE WHEN THEN ELSE END BETWEEN LIKE IN UNION ALL TRUE FALSE'):gmatch(
      '%w+'
    )
  do
    table.insert(items, word)
  end
  E.update({ words = items })
end
local function rebuild()
  local rail = {}
  local function group(title, kind, entries)
    table.insert(rail, { label = title, count = tostring(#entries) })
    for _, k in ipairs(entries) do
      local label = type(k) == 'table' and k.name or k
      if kind == 'result' then
        label = os.date('%X', floor((tonumber(k:match('^%d+')) or 0) / 1000)) .. '   ' .. k:sub(-5)
      end
      table.insert(rail, { label = label, key = k, kind = kind })
    end
  end
  group('CONNECTIONS', 'source', S.list('connections'))
  if #rail == 1 then
    table.insert(rail, { label = 'Add connection', kind = 'connect' })
  end
  group('TABLES', 'table', s.tables)
  group('SCRIPTS', 'script', S.list('scripts'))
  local forwards = S.list('forwards')
  group('FORWARDS', 'forward', forwards)
  if #forwards == 0 then
    table.insert(rail, { label = 'Add SSH forward', kind = 'add' })
  end
  if #s.history > 0 then
    group('HISTORY', 'result', s.history)
  end
  s.rail = rail
  s.at = min(#rail, s.at)
end
local function refresh()
  local source = s.source
  s.driver = source and S.get('connections', source, {}).driver or ''
  s.tables = {}
  rebuild()
  if s.catalog then
    s.catalog:kill(15)
    s.catalog = nil
  end
  if not source or s.driver == '' then
    return
  end
  local job
  job = task('schema', source, nil, function(t, err)
    if job ~= s.catalog then
      return
    end
    s.catalog = nil
    if err then
      show(err, true)
      return
    end
    s.tables = t
    rebuild()
    words()
  end)
  s.catalog = job
end
local function cancel()
  if s.pending then
    s.pending:kill(15)
    s.pending = nil
    show('Cancelled')
  end
end
local function remember(source, id)
  if shot == '' then
    S.put('settings', 'active', { source = source, result = id, latest = s.history[1] })
  end
end
local function choose(name)
  cancel()
  load('')
  s.source = name
  remember(name)
  s.grid = G.new()
  s.title = 'Query'
  s.focus = 'grid'
  refresh()
  show('Choose a table or press e to edit SQL')
end
local function result(data, restoring)
  cancel()
  if not restoring then
    remember(data.source, data.id)
  end
  load(data.sql)
  if s.source ~= data.source then
    s.source = data.source
    refresh()
  end
  if data.page then
    data.page.number = data.page.number or floor(data.page.offset / 2000) + 1
  end
  s.title = data.title or 'Results'
  s.grid = G.new(data)
  s.focus = 'grid'
  s.prompt = nil
  s.panel = nil
  words()
  show()
end
local function run(text, page)
  if s.pending then
    return cancel()
  end
  assert(s.source, 'Connect a database first')
  text = text or sql()
  local revision = s.revision
  show('Running…')
  local job
  job = task('preview', s.source, text, function(data, err)
    if job ~= s.pending then
      return
    end
    s.pending = nil
    if err then
      show(err, true)
      return
    end
    data.title = page and page.name or 'Results'
    data.page = page
    S.publish(data)
    s.history = S.list('runs')
    s.grid = G.new(data)
    s.title = data.title
    rebuild()
    if revision == s.revision then
      if page then
        load(text)
      else
        clearDraft()
      end
      if s.ed.mode ~= 'n' then
        api.nvim_input('<Esc>')
      end
      s.focus = 'grid'
    end
    words()
    show()
  end)
  s.pending = job
end
-- Resolve identifiers from the current catalog. Filter strings are literal substrings.
local function browse(item, move, sort, filter)
  if s.pending then
    return
  end
  local g = s.grid
  local prev = g.data.page
  local page = { name = item.name, filter = '', offset = 0, number = 1, back = {} }
  if item == prev then
    page = vim.deepcopy(prev)
    page.back = page.back or {}
    page.filter = page.filter or ''
    if move == 1 then
      if not g.data.more then
        return
      end
      table.insert(page.back, page.offset)
      page.offset = page.offset + #g.data.rows
      page.number = page.number + 1
    elseif move == -1 then
      if page.offset == 0 then
        return
      end
      page.offset = table.remove(page.back) or max(0, page.offset - 2000)
      page.number = page.number - 1
    else
      page.offset = 0
      page.number = 1
      page.back = {}
      if sort then
        page.desc = page.sort == sort and not page.desc
        page.sort = sort
      end
      if filter then
        page.filter = filter
      end
    end
  end
  local ref
  for _, v in ipairs(s.tables) do
    if v.name == page.name then
      ref = v.ref
    end
  end
  assert(ref, 'Table is unavailable in the active connection')
  local query = 'SELECT *\nFROM ' .. ref
  if page.filter ~= '' then
    local parts = {}
    local fn = s.driver == 'SQLite' and 'instr' or 'strpos'
    local value = page.filter:gsub("'", "''")
    for _, c in ipairs(g.cols) do
      local col = '"' .. c.name:gsub('"', '""') .. '"'
      table.insert(parts, fn .. '(lower(CAST(' .. col .. " AS TEXT)), lower('" .. value .. "')) > 0")
    end
    query = query .. '\nWHERE ' .. table.concat(parts, '\n   OR ')
  end
  query = query
    .. ('\nORDER BY %d%s%s LIMIT 2001 OFFSET %d;'):format(
      page.sort or 1,
      page.desc and ' DESC' or '',
      page.sort and page.sort ~= 1 and ', 1' or '',
      page.offset
    )
  run(query, page)
end
local function sortColumn(i)
  local g = s.grid
  if not g.cols[i] then
    return
  end
  if g.data.page then
    return browse(g.data.page, 0, i)
  end
  g.desc = i == g.sort and not g.desc
  g.sort = i
  g.c = i
  g:apply(g.filter)
end
local function filterRows(value)
  if s.grid.data.page then
    browse(s.grid.data.page, 0, nil, value)
  else
    s.grid:apply(value)
  end
end
local function ask(label, options, done, value, filter)
  s.prompt = {
    label = label,
    options = options,
    done = done,
    value = value or '',
    original = value or '',
    filter = filter,
    index = 1,
  }
end
local function connect(value, forward)
  ask('Name + URI', nil, function(text)
    local name, uri = text:match('^(%S+)%s+(.+)$')
    assert(uri, 'Enter name and URI')
    S.connection(name, uri, forward)
    choose(name)
  end, value)
  show(forward and 'Use the saved 127.0.0.1 port and add the database name'
    or 'name postgres://user@localhost:5432/db   or   name sqlite:/path')
end
local function operate(name, action)
  show('SSH ' .. name .. '…')
  task(action, name, nil, function(data, err)
    if err then
      show(err, true)
      return
    end
    show(name .. (action == 'down' and ' stopped' or '   ·   ' .. table.concat(data.ports, ', ')))
    if action == 'check' then
      show(name .. ' SSH running   ·   Use Test connection to check the database')
    elseif action ~= 'down' and s.source then
      local current = S.get('connections', s.source, {})
      if current.forward == name or (current.aws and current.aws.forward == name) then
        refresh()
      end
    end
  end)
end
local command
local function open(item)
  if not item then
    return
  end
  local k = item.key
  if item.kind == 'source' then
    choose(k)
  elseif item.kind == 'connect' then
    connect()
  elseif item.kind == 'table' then
    browse(k)
  elseif item.kind == 'script' then
    load(S.get('scripts', k))
    s.focus = 'editor'
    show('⌘ Enter to run')
  elseif item.kind == 'result' then
    result(S.get('runs', k))
  elseif item.kind == 'add' then
    command('Save SSH forward')
  elseif item.kind == 'forward' then
    ask('SSH ' .. k, { 'Start', 'Reconnect', 'Stop', 'Check' }, function(op)
      operate(k, ({ Start = 'up', Reconnect = 'reconnect', Stop = 'down', Check = 'check' })[op])
    end)
  end
end
local function pick(label, kind)
  local items, labels = {}, {}
  for _, item in ipairs(s.rail) do
    if item.kind and (not kind or kind == item.kind) then
      local key = (kind and '' or item.kind .. '  ') .. item.label
      items[key] = item
      table.insert(labels, key)
    end
  end
  ask(label, labels, function(k)
    open(items[k])
  end)
end
local function savedForward(name, ssh)
  local info = T.save(name, ssh)
  rebuild()
  show('Saved ' .. name .. '   ·   ' .. table.concat(info.ports, ', ') .. '   ·   Use Start forward')
end
local function exportData()
  local g = s.grid
  assert(#g.cols > 0, 'No result to export')
  return g.anchor and g:selection() or { columns = g.data.columns, rows = g.rows }
end
local function copy(row, keep)
  local g = s.grid
  if #g.rows == 0 then
    return
  end
  local value
  if not s.panel and (row or g.anchor) then
    value = G.delimited(g:selection(row), 'tsv')
  else
    local v = g.rows[g.r][g.c]
    value = v == vim.NIL and 'NULL' or tostring(v)
  end
  show(g.anchor and 'Copied selection' or row and 'Copied row' or 'Copied value')
  if not keep then
    g.anchor = nil
  end
  render(value)
end
command = function(cmd)
  local picks = {
    ['Browse table'] = 'table',
    ['Recent results'] = 'result',
    ['Open script'] = 'script',
    ['Switch database'] = 'source',
  }
  if picks[cmd] then
    pick(cmd, picks[cmd])
  elseif cmd == 'Grow editor' then
    resize(1)
  elseif cmd == 'Shrink editor' then
    resize(-1)
  elseif cmd == 'Reset split' then
    resize(0)
  elseif cmd == 'Connect database' then
    connect()
  elseif cmd == 'Test connection' then
    local source = assert(s.source, 'Connect a database first')
    show('Testing ' .. source .. '…')
    task('test', source, nil, function(data, err)
      if err then
        show(err, true)
      else
        refresh()
        show(source .. ' connected   ·   ' .. data.ms .. ' ms')
      end
    end)
  elseif cmd == 'Connect via saved forward' then
    ask('Saved SSH forward', S.list('forwards'), function(name)
      local ports = T.parse(S.get('forwards', name).command).ports
      local function use(p)
        connect('db' .. p .. ' postgres://127.0.0.1:' .. p .. '/', name)
      end
      if #ports == 1 then
        use(ports[1])
      else
        ask('Local port', vim.tbl_map(tostring, ports), use)
      end
    end)
  elseif cmd == 'Save SSH forward' then
    ask('Name + ssh', nil, function(line)
      local name, ssh = line:match('^(%S+)%s+(ssh%s+.+)$')
      assert(ssh, 'Use name ssh -L local:host:port jump')
      savedForward(name, ssh)
    end)
  elseif cmd == 'Find local forwards' then
    task('discover', nil, nil, function(data, err)
      if err then
        show(err, true)
        return
      end
      if #data == 0 then
        show('No forwarding processes found')
        return
      end
      local list, items = {}, {}
      for _, t in ipairs(data) do
        local key = t.cmd .. '   ' .. t.host .. ':' .. t.port
        items[key] = t
        table.insert(list, key)
      end
      ask('Local forwards', list, function(name)
        local t = items[name]
        connect('db' .. t.port .. ' postgres://' .. t.host .. ':' .. t.port .. '/')
      end)
    end)
  elseif cmd == 'Start forward' or cmd == 'Stop forward' or cmd == 'Reconnect forward' then
    ask(cmd, S.list('forwards'), function(name)
      operate(
        name,
        cmd == 'Reconnect forward' and 'reconnect' or cmd == 'Start forward' and 'up' or 'down'
      )
    end)
  elseif cmd == 'Recover draft' then
    saveDraft()
    local labels, ids = {}, {}
    for i, id in ipairs(S.list('drafts')) do
      local d = S.get('drafts', id)
      local label = i
        .. '  '
        .. (d.source or 'SQL')
        .. '  '
        .. os.date('%X', d.updated)
        .. '  '
        .. G.clip(d.sql, 40)
      table.insert(labels, label)
      ids[label] = id
    end
    if #labels == 0 then
      show('No unsaved drafts')
      return
    end
    ask('Recover draft', labels, function(label)
      local id = ids[label]
      local d = S.get('drafts', id)
      if d.source and d.source ~= s.source then
        S.get('connections', d.source)
        choose(d.source)
      end
      load(d.sql, true)
      s.draft = id
      s.focus = 'editor'
      show('Recovered draft')
    end)
  elseif cmd == 'Save script' then
    ask('Save as', nil, function(name)
      S.put('scripts', name, sql())
      clearDraft()
      rebuild()
      show('Saved ' .. name .. '.sql')
    end)
  elseif cmd == 'New query' then
    load('')
    s.focus = 'editor'
    s.wantInsert = true
  elseif cmd == 'Run query' then
    run()
  elseif cmd == 'Change theme' then
    local labels, names, index = {}, {}, 1
    for i, name in ipairs({ 'mint', 'mocha', 'blood', 'latte' }) do
      labels[i] = P.themes[name].label
      names[labels[i]] = name
      if name == s.theme then
        index = i
      end
    end
    ask('Theme', labels, function(label)
      s.theme = names[label]
      S.put('settings', 'theme', { name = s.theme })
      show()
    end)
    s.prompt.index = index
  elseif cmd == 'Keyboard help' then
    s.panel = { title = 'Keyboard shortcuts', lines = P.help, top = 1 }
  elseif cmd == 'Export CSV' or cmd == 'Export TSV' then
    local fmt = cmd:sub(-3):lower()
    local data = exportData()
    ask('Export ' .. #data.rows .. ' rows to', nil, function(file)
      file = file:gsub('^~/', uv.os_homedir() .. '/')
      S.write(file, G.delimited(data, fmt, true))
      show('Exported ' .. #data.rows .. ' rows to ' .. file)
    end, '~/Downloads/graze-' .. os.time() .. '.' .. fmt)
  elseif cmd == 'Copy JSON' then
    local data = exportData()
    local unique = {}
    for _, c in ipairs(data.columns) do
      if unique[c.name] then
        render(vim.json.encode(data))
        show('Copied JSON')
        return
      end
      unique[c.name] = true
    end
    local rows = {}
    for _, row in ipairs(data.rows) do
      local item = {}
      for i, v in ipairs(row) do
        item[data.columns[i].name] = v
      end
      rows[#rows + 1] = item
    end
    show('Copied JSON')
    render(vim.json.encode(rows))
  end
end
local function promptKey(k, ctrl, paste)
  local p = s.prompt
  if k == 'Esc' then
    if p.filter and not s.grid.data.page then
      s.grid:apply(p.original)
    end
    s.prompt = nil
    show()
  elseif k == 'CR' then
    local v = vim.trim(p.value)
    if p.options then
      v = V.matches(p)[p.index]
    end
    if v then
      s.prompt = nil
      show()
      p.done(v)
    end
  elseif k == 'Down' or k == 'Tab' or (ctrl and k == 'n') then
    p.index = min(p.index + 1, max(1, #V.matches(p)))
  elseif k == 'Up' or (ctrl and k == 'p') then
    p.index = max(1, p.index - 1)
  else
    if k == 'BS' then
      p.value = p.value:gsub('[%z\1-\127\194-\244][\128-\191]*$', '')
    elseif ctrl and k == 'u' then
      p.value = ''
    elseif paste then
      p.value = p.value .. vim.trim(paste)
    elseif not ctrl and vim.fn.strchars(k) == 1 then
      p.value = p.value .. k
    end
    p.index = 1
    if p.filter and not s.grid.data.page then
      s.grid:apply(p.value)
    end
  end
end
local function step(dir)
  local n = s.at + dir
  while s.rail[n] and not s.rail[n].kind do
    n = n + dir
  end
  if s.rail[n] then
    s.at = n
  end
end
local function inspect()
  local g = s.grid
  if #g.rows == 0 then
    return
  end
  local v = g.rows[g.r][g.c]
  local text = v == vim.NIL and 'NULL' or tostring(v)
  if text:match('^%s*[%[{]') then
    local ok, data = pcall(vim.json.decode, text)
    if ok then
      local out, depth, str, escape = {}, 0, false, false
      for ch in vim.json.encode(data):gmatch('.') do
        local before, after = '', ''
        if not str then
          if ch == '[' or ch == '{' then
            depth = depth + 1
            after = '\n' .. string.rep('  ', depth)
          elseif ch == ']' or ch == '}' then
            depth = depth - 1
            before = '\n' .. string.rep('  ', depth)
          elseif ch == ',' then
            after = '\n' .. string.rep('  ', depth)
          elseif ch == ':' then
            after = ' '
          end
        end
        if ch == '"' and not escape then
          str = not str
        end
        escape = not escape and ch == '\\'
        out[#out + 1] = before .. ch .. after
      end
      text = table.concat(out)
    end
  end
  local lines = {}
  for line in (text .. '\n'):gmatch('(.-)\n') do
    local chunk, n = '', 0
    for ch in line:gmatch('[%z\1-\127\194-\244][\128-\191]*') do
      chunk = chunk .. ch
      n = n + 1
      if n == 53 then
        table.insert(lines, chunk)
        chunk = ''
        n = 0
      end
    end
    if chunk ~= '' or line == '' then
      table.insert(lines, chunk)
    end
  end
  local c = g.cols[g.c]
  s.panel =
    { title = c.name .. ' / ' .. c.kind .. '   ·   y copy   Esc close', lines = lines, top = 1 }
end
local keys = {
  [9] = 'Tab',
  [13] = 'CR',
  [27] = 'Esc',
  [127] = 'BS',
  [63232] = 'Up',
  [63233] = 'Down',
  [63234] = 'Left',
  [63235] = 'Right',
  [63272] = 'Del',
  [63273] = 'Home',
  [63275] = 'End',
  [63276] = 'PageUp',
  [63277] = 'PageDown',
}
local function char(code)
  if code < 128 then
    return string.char(code)
  end
  if code < 2048 then
    return string.char(192 + floor(code / 64), 128 + code % 64)
  end
  if code < 65536 then
    return string.char(224 + floor(code / 4096), 128 + floor(code / 64) % 64, 128 + code % 64)
  end
  return string.char(
    240 + floor(code / 262144),
    128 + floor(code / 4096) % 64,
    128 + floor(code / 64) % 64,
    128 + code % 64
  )
end
local function scrollDelta(k, ctrl, height)
  local half = max(1, floor(height / 2))
  local page = max(1, height - 2)
  if k == 'PageDown' or ctrl and k == 'f' then return page end
  if k == 'PageUp' or ctrl and k == 'b' then return -page end
  if not ctrl then return end
  if k == 'd' then return half end
  if k == 'u' then return -half end
  if k == 'e' then return 1 end
  if k == 'y' then return -1 end
end
local function key(code, mods, paste)
  local cmd, shift, ctrl = bit.band(mods, 1) ~= 0, bit.band(mods, 2) ~= 0, bit.band(mods, 8) ~= 0
  local k = keys[code] or char(code)
  if shift and not keys[code] then
    k = k:upper()
  end
  if s.linux and cmd and (k:match('^[dufbyepn]$') or (s.prompt and k == 'u')) then
    cmd, ctrl = false, true
  end
  local g = s.grid
  local prefix = s.prefix
  s.prefix = nil
  if s.prompt then
    if cmd and k == 'k' then
      k = 'Esc'
    elseif shift and k == 'Tab' then
      k = 'Up'
    end
    return promptKey(k, ctrl, paste)
  end
  if s.panel then
    local delta = scrollDelta(k, ctrl, max(1, floor((s.h - 138) / 20)))
    if delta then
      s.panel.top = s.panel.top + delta
    elseif k == 'G' then
      s.panel.top = #s.panel.lines
    elseif k == 'g' then
      if prefix == 'g' then s.panel.top = 1 else s.prefix = 'g' end
    elseif k == 'Esc' or k == 'CR' or k == '?' then
      s.panel = nil
    elseif s.panel.title ~= 'Keyboard shortcuts' and (k == 'y' or cmd and k == 'c') then
      copy(false, true)
    elseif k == 'j' or k == 'Down' then
      s.panel.top = s.panel.top + 1
    elseif k == 'k' or k == 'Up' then
      s.panel.top = s.panel.top - 1
    end
    return
  end
  if (cmd and k == 'k') or (s.focus ~= 'editor' and k == ':') then
    return ask('Commands', P.commands, command)
  end
  if cmd and k == 'Up' then
    return resize(-1)
  end
  if cmd and k == 'Down' then
    return resize(1)
  end
  if cmd and k == '0' then
    return resize(0)
  end
  if cmd and k == 'CR' then
    return run()
  end
  if cmd and k == 's' then
    return command('Save script')
  end
  if cmd and k == 'c' and s.focus == 'grid' then
    return copy(false, true)
  end
  if k == 'Tab' and (s.focus ~= 'editor' or s.ed.mode == 'n') then
    s.focus = ({ grid = 'rail', rail = 'editor', editor = 'grid' })[s.focus]
    return
  end
  if s.focus == 'editor' then
    if k == 'Esc' and s.ed.mode == 'n' then
      api.nvim_input('<Esc>')
      s.focus = 'grid'
      return
    end
    if cmd then
      return
    end
    s.revision = s.revision + 1
    if paste then
      E.update({ paste = paste })
    else
      api.nvim_input(
        ctrl and '<C-' .. k .. '>' or keys[code] and '<' .. k .. '>' or k == '<' and '<lt>' or k
      )
      E.refresh()
    end
    return
  end
  if paste then
    local text = vim.trim(paste)
    if text:match('^ssh%s') then
      ask('Forward name', nil, function(name)
        savedForward(name, text)
      end)
    elseif text:match('^postgres.*://') or text:match('^sqlite:') then
      ask('Connection name', nil, function(name)
        S.connection(name, text)
        choose(name)
      end)
    else
      load(paste, true)
      s.focus = 'editor'
    end
    return
  end
  if cmd then
    return
  end
  local rail = s.focus == 'rail'
  if not ctrl and not rail and prefix == 'z' and (k == 't' or k == 'z' or k == 'b') then
    local offset = k == 't' and 0 or k == 'z' and floor(s.capacity / 2) or s.capacity - 1
    g.top = g.r - offset
    return
  end
  if not ctrl and (k == 'g' or k == 'z' and not rail) then
    if k == 'g' and prefix == 'g' then
      if rail then
        s.at = 1
        step(1)
      else
        g.r, g.top = 1, 1
      end
    else
      s.prefix = k
    end
    return
  end
  local height = rail and max(1, #s.visible) or s.capacity
  local delta = scrollDelta(k, ctrl, height)
  if rail and (delta or k == 'G') then
    if k == 'G' then
      s.at = #s.rail
    else
      for _ = 1, math.abs(delta) do step(delta > 0 and 1 or -1) end
      s.offset = max(1, min(s.at, s.offset + delta))
    end
    return
  end
  if k == 't' then
    return command('Change theme')
  end
  if k == '?' then
    return command('Keyboard help')
  end
  if not ctrl and (k == 'e' or k == 'i') then
    s.focus = 'editor'
    if k == 'i' then
      api.nvim_input('i')
      E.refresh()
    end
    return
  end
  if s.focus == 'rail' then
    if k == 'j' or k == 'Down' then
      step(1)
    elseif k == 'k' or k == 'Up' then
      step(-1)
    elseif k == 'l' or k == 'CR' or k == 'Right' then
      open(s.rail[s.at])
    elseif k == 'Esc' or k == 'h' then
      s.focus = 'grid'
    elseif k == '/' then
      pick('Explorer')
    end
    return
  end
  if keys[code] and code >= 63232 then
    if shift then
      g:extend()
    elseif g.anchor and not g.anchor.visual then
      g.anchor = nil
    end
  end
  local page = g.data.page
  if delta then
    g:scroll(delta, s.capacity, k == 'e' or k == 'y')
  elseif k == 'j' or k == 'Down' then
    g.r = g.r + 1
  elseif k == 'k' or k == 'Up' then
    g.r = g.r - 1
  elseif k == 'h' or k == 'Left' then
    g.c = g.c - 1
  elseif k == 'l' or k == 'Right' then
    g.c = g.c + 1
  elseif k == 'G' or k == 'End' then
    g.r = #g.rows
  elseif k == '0' or k == 'Home' then
    g.c = 1
  elseif k == '$' then
    g.c = #g.cols
  elseif k == 'd' or k == 'u' then
    g:scroll(scrollDelta(k, true, s.capacity), s.capacity)
  elseif k == 'v' then
    if g.anchor then
      g.anchor = nil
    else
      g:extend(true)
    end
  elseif k == 'n' and page then
    browse(page, 1)
  elseif k == 'p' and page then
    browse(page, -1)
  elseif k == 's' then
    sortColumn(g.c)
  elseif k == '+' or k == '-' or k == '=' then
    local c = g.cols[g.c]
    if c then
      c.width = max(65, min(540, c.width + (k == '-' and -32 or 32)))
    end
  elseif k == '/' then
    ask(page and 'Table filter' or 'Filter', nil, filterRows, g.filter, true)
  elseif k == 'Esc' then
    show()
    if g.anchor then
      g.anchor = nil
    elseif g.filter ~= '' then
      filterRows('')
    end
  elseif k == 'CR' then
    inspect()
  elseif k == 'y' or k == 'Y' then
    copy(k == 'Y')
  elseif k == '[' or k == ']' then
    for i, id in ipairs(s.history) do
      if id == g.data.id then
        local target = s.history[i + (k == '[' and 1 or -1)]
        if target then
          result(S.get('runs', target))
        end
        break
      end
    end
  end
  g.r = max(1, min(#g.rows, g.r))
  g.c = max(1, min(#g.cols, g.c))
end
local function click(x, y, mods)
  if y < 34 then
    return
  end
  local g = s.grid
  if s.prompt then
    local p = s.prompt
    if p.options and math.abs(x - s.w / 2) < 310 and y >= 142 then
      local row = floor((y - 142) / 32)
      local index = max(1, p.index - 6) + row
      if row < 7 and V.matches(p)[index] then
        p.index = index
        return promptKey('CR')
      end
    end
    if p.filter and x > s.w - 236 and y >= s.divider and y < s.divider + 45 then
      return
    end
    if not p.filter and math.abs(x - s.w / 2) < 310 and y >= 82 and y < 142 then
      if x >= s.w / 2 + 246 and y < 124 then
        return promptKey('Esc')
      end
      return
    end
    if
      not p.options
      and not p.filter
      and y >= 142
      and y < 180
      and x >= s.w / 2 + 216
      and x <= s.w / 2 + 300
    then
      return promptKey('CR')
    end
    return promptKey('Esc')
  end
  if s.panel then
    if x < s.w - 470 or y < 90 and x >= s.w - 66 then
      s.panel = nil
    end
    return
  end
  if y >= s.h - 31 then
    if x >= s.w - 113 then
      command('Keyboard help')
    end
    return
  end
  if x < 222 then
    if y < 76 then
      if x >= 174 then
        connect()
      end
      return
    end
    if y >= s.h - 78 then
      return ask('Commands', P.commands, command)
    end
    if y >= s.h - 114 then
      return command('Change theme')
    end
    for i, item in ipairs(s.visible) do
      if y >= item.y and y < item.y + 28 and item.icon ~= '' then
        s.at = i + s.offset - 1
        s.focus = 'rail'
        return open(s.rail[s.at])
      end
    end
  elseif y < 76 then
    if x >= s.w - 115 then
      run()
    elseif x >= s.w - 192 then
      command('Save script')
    elseif x <= 435 then
      if s.source then
        pick('Switch database', 'source')
      else
        connect()
      end
    elseif x <= 565 then
      s.focus = 'editor'
    end
  elseif y < s.divider then
    s.focus = 'editor'
    local row = min(#s.ed.buf, s.ed.first + 1 + max(0, min(s.lines - 1, floor((y - 81) / 20))))
    E.update({ cursor = { row, s.ed.left + max(0, floor((x - 276) / 7.8)) } })
  elseif y < s.divider + 45 then
    if x >= s.w - 48 then
      if g.anchor then
        copy(false, true)
      else
        command('Copy JSON')
      end
    elseif x >= s.w - 236 then
      s.focus = 'grid'
      key(47, 0)
    end
  else
    s.focus = 'grid'
    local c = g:column(x)
    if c < g.left or c >= g.left + #g.shown then
      return
    end
    if y < s.divider + 89 then
      return sortColumn(c)
    end
    local r = g.top + floor((y - s.divider - 89) / 27)
    if r > min(#g.rows, g.top + s.capacity - 1) then
      return
    end
    if bit.band(mods, 2) ~= 0 then
      g:extend()
    else
      g.anchor = nil
    end
    g.r = r
    g.c = c
    s.selecting = g
  end
end
local edge = uv.new_timer()
local function drag(x, y, release)
  edge:stop()
  local g = s.grid
  if s.selecting ~= g or s.focus ~= 'grid' or s.prompt or s.panel then
    s.selecting = nil
    return
  end
  if release then
    s.selecting = nil
  end
  local extra = release and 0 or 1
  local r = max(
    1,
    g.top - extra,
    min(#g.rows, g.top + s.capacity - 1 + extra, g.top + floor((y - s.divider - 89) / 27))
  )
  local c = max(1, g.left - extra, min(#g.cols, g.left + #g.shown - 1 + extra, g:column(x)))
  if r == g.r and c == g.c then
    return
  end
  g:extend()
  g.r = r
  g.c = c
  if not release and (r < g.top or r >= g.top + s.capacity or c < g.left or c >= g.left + #g.shown) then
    edge:start(
      85,
      0,
      vim.schedule_wrap(function()
        if not closed then
          guard(drag, x, y, false)
        end
      end)
    )
  end
end
local function wheel(a, b, point)
  if s.grab then
    return
  end
  local x, y = point:match('^(%-?%d+),(%-?%d+)$')
  x, y = (tonumber(x) or 0) / 16, (tonumber(y) or 0) / 16
  local target = s.prompt and 'prompt'
    or s.panel and 'panel'
    or x < 222 and 'rail'
    or y >= 76 and y < s.divider and 'editor'
    or 'grid'
  if s.target ~= target then
    s.target = target
    s.dx = 0
    s.dy = 0
  end
  s.dx = s.dx - a
  s.dy = s.dy - b
  local dx = target == 'editor' and 125 or 640
  local dy = target == 'editor' and 320 or 432
  local h, v = math.modf(s.dx / dx), math.modf(s.dy / dy)
  s.dx = s.dx - h * dx
  s.dy = s.dy - v * dy
  if h == 0 and v == 0 then
    return
  end
  if target == 'editor' then
    E.update({ scroll = { h, v } })
  elseif s.prompt then
    if v ~= 0 and s.prompt.options then
      promptKey(v > 0 and 'Down' or 'Up')
    end
  elseif s.panel then
    s.panel.top = s.panel.top + v
  elseif target == 'rail' then
    if v ~= 0 then
      s.focus = 'rail'
      step(v > 0 and 1 or -1)
    end
  else
    s.grid.r = s.grid.r + v
    s.grid.c = s.grid.c + h
  end
end
local function event(e)
  local kind, a, b, mods, data = unpack(e)
  if not s.ed and kind ~= 'resize' then
    return
  end
  local x, y = a / 16, b / 16
  if kind == 'click' or kind == 'wheel' then s.prefix = nil end
  if kind == 'key' or kind == 'click' or kind == 'paste' then
    s.selecting = nil
    edge:stop()
  end
  if kind == 'key' or kind == 'paste' then
    key(a, mods, kind == 'paste' and data or nil)
  elseif kind == 'click' then
    click(x, y, mods)
  elseif kind == 'resize' then
    s.w = x
    s.h = y
    reflow()
  elseif kind == 'grab' and not s.panel and not s.prompt then
    s.grab = y - s.divider
  elseif (kind == 'drag' or kind == 'release') and s.grab then
    s.preferred = y - s.grab
    reflow()
    if kind == 'release' then
      s.grab = nil
      s.preferred = s.divider
      if shot == '' then
        S.put('settings', 'split', { divider = s.divider })
      end
    end
  elseif kind == 'select' or kind == 'selected' then
    drag(x, y, kind == 'selected')
  elseif kind == 'wheel' then
    wheel(a, b, data)
  elseif kind == 'invalid' then
    io.stderr:write('Invalid frame\n')
  end
end
local function stop(code)
  if closed then
    return
  end
  closed = true
  pcall(saveDraft)
  cancel()
  if s.catalog then
    s.catalog:kill(15)
  end
  for _, handle in ipairs(handles) do
    if not handle:is_closing() then
      handle:close()
    end
  end
  os.exit(code or 0)
end
local function sync()
  if closed then
    return
  end
  s.theme = S.get('settings', 'theme', { name = 'mint' }).name
  local prev = s.history[1]
  s.history = S.list('runs')
  rebuild()
  local id = s.history[1]
  if id and id ~= prev and id ~= s.grid.data.id then
    if
      not s.dirty
      and not s.pending
      and not s.panel
      and not s.prompt
      and not s.grid.anchor
      and not s.selecting
      and s.focus == 'grid'
    then
      result(S.get('runs', id))
    else
      show('New result • ⌘ K → Recent results')
    end
  end
end
local function listen()
  local pending = ''
  local queued = {}
  local function drain()
    local batch = queued
    queued = {}
    for _, eventData in ipairs(batch) do
      guard(event, eventData)
    end
  end
  input:read_start(function(_, data)
    if not data then
      api.nvim_input('<Esc>')
      if test or embedded then
        vim.schedule(function()
          stop(0)
        end)
      end
      return
    end
    pending = pending .. data
    while true do
      local i = pending:find('\n', 1, true)
      if not i then
        break
      end
      local eventData = vim.json.decode(pending:sub(1, i - 1))
      pending = pending:sub(i + 1)
      -- A count, operator or prefix can block scheduled Lua until another key arrives.
      if
        eventData[1] == 'key'
        and s.focus == 'editor'
        and not s.prompt
        and not s.panel
        and #queued == 0
        and (
          api.nvim_get_mode().blocking
          or (eventData[2] ~= 27 and eventData[2] ~= 9 and bit.band(eventData[4], 1) == 0)
        )
      then
        s.revision = s.revision + 1
        local code, mods = eventData[2], eventData[4]
        local k = keys[code] or char(code)
        if bit.band(mods, 2) ~= 0 and not keys[code] then
          k = k:upper()
        end
        api.nvim_input(
          bit.band(mods, s.linux and 1 or 8) ~= 0 and '<C-' .. k .. '>'
            or keys[code] and '<' .. k .. '>'
            or k == '<' and '<lt>'
            or k
        )
        vim.schedule(E.refresh)
      else
        queued[#queued + 1] = eventData
        if #queued == 1 then
          vim.schedule(drain)
        end
      end
    end
  end)
end
local function start()
  if test or embedded then
    input:open(0)
    output:open(1)
  else
    local args = {}
    if shot ~= '' then
      args[1] = vim.fn.fnamemodify(shot, ':p')
      if vim.env.GRAZE_SMOKE == '1' then
        args[2] = '--smoke'
      end
    end
    local proc = assert(
      uv.spawn(
        root .. '/.build/Graze',
        { cwd = root, args = args, stdio = { output, input, 2 } },
        function(code)
          api.nvim_input('<Esc>')
          vim.schedule(function()
            stop(code)
          end)
        end
      )
    )
    handles[#handles + 1] = proc
  end
  listen()
  s.history = S.list('runs')
  local sources = S.list('connections')
  -- Restore the last selection unless a newer result was published while
  -- closed. Loading a snapshot never executes its SQL.
  local active = S.get('settings', 'active', {})
  local source, id = sources[1], s.history[1]
  if active.source and vim.tbl_contains(sources, active.source) and active.latest == id then
    source = active.source
    id = active.result and vim.tbl_contains(s.history, active.result) and active.result or nil
  end
  local previous = id and S.get('runs', id)
  reflow()
  if previous and vim.tbl_contains(sources, previous.source) then
    result(previous, true)
  else
    s.source = source
    refresh()
    load(s.source and 'SELECT 1;' or '-- Paste a database URI or SSH command into the grid to connect.')
    words()
    show(
      s.source and 'Choose a table or press e to edit SQL'
        or '⌘ V  paste URI or SSH command     ⌘ K  commands'
    )
  end
  if shot == '' then
    local timer = uv.new_timer()
    handles[#handles + 1] = timer
    for _, k in ipairs({ 'runs', 'settings', 'connections', 'scripts', 'forwards' }) do
      local watcher = uv.new_fs_event()
      watcher:start(S.home .. '/' .. k, {}, function()
        if not closed then
          timer:start(
            20,
            0,
            vim.schedule_wrap(function()
              guard(sync)
            end)
          )
        end
      end)
      handles[#handles + 1] = watcher
    end
    local server = require('live').share(function(include)
      local g = s.grid
      local data = include and g:selection() or { row = g.r, column = g.c }
      data.title = s.title
      data.source = s.source
      data.focus = s.focus
      data.total = #g.rows
      data.result = g.data.id
      data.filter = g.filter
      data.more = g.data.more or false
      data.busy = s.pending ~= nil
      return data
    end)
    if server then
      handles[#handles + 1] = server
    end
  end
end
return { start = start }
