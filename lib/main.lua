package.path = vim.env.GRAZE_ROOT .. '/lib/?.lua'
package.cpath = ''
local function main()
  local S = require('store')
  if not arg or not arg[1] then
    return require('app').start()
  end
  local cmd, a, b = arg[1], arg[2], arg[3]
  local function input()
    if not b or b == '-' then
      return io.read('*a')
    end
    return table.concat(arg, ' ', 3)
  end
  if cmd == 'connect' then
    assert(not arg[5], 'Expected a URI and optional saved forward')
    return S.connection(a, vim.trim(b and b ~= '-' and b or io.read('*a')), arg[4])
  elseif cmd == 'aws' then
    assert(not arg[8], 'Unexpected argument after forward')
    return require('aws').bind(a, b, arg[4], arg[5], arg[6], arg[7])
  elseif cmd == 'list' then
    local connections = {}
    for _, name in ipairs(S.list('connections')) do
      table.insert(connections, { name = name, driver = S.get('connections', name).driver })
    end
    return { connections = connections, scripts = S.list('scripts'), forwards = S.list('forwards') }
  elseif cmd == 'schema' then
    return require('db').schema(a)
  elseif cmd == 'describe' then
    local db = require('db')
    for _, t in ipairs(db.schema(a)) do
      if t.name == b then
        return db.query(a, 'SELECT * FROM ' .. t.ref .. ' LIMIT 0').columns
      end
    end
    error('Unknown table', 0)
  elseif cmd == 'test' then
    return { source = a, ok = true, ms = require('db').query(a, 'SELECT 1').ms }
  elseif cmd == 'save' then
    S.put('scripts', a, input())
    return { script = a }
  elseif cmd == 'script' then
    return S.get('scripts', a)
  elseif cmd == 'query' or cmd == 'preview' or cmd == 'run' then
    local sql = cmd == 'run' and S.get('scripts', b) or input()
    local data = require('db').query(a, sql)
    if cmd == 'preview' then
      return data
    end
    data.title = cmd == 'run' and b or 'Agent query'
    return S.publish(data)
  elseif cmd == 'history' then
    return S.list('runs')
  elseif cmd == 'result' then
    return S.get('runs', a or S.list('runs')[1])
  elseif cmd == 'show' then
    return { id = S.publish(S.get('runs', a)).id }
  elseif cmd == 'windows' then
    return require('live').windows()
  elseif cmd == 'selection' then
    return require('live').selection(a)
  elseif cmd == 'export' then
    io.write(require('grid').delimited(S.get('runs', b or S.list('runs')[1]), a, true))
    return
  elseif cmd == 'theme' then
    if a then
      assert(require('palette').themes[a], 'Unknown theme')
      S.put('settings', 'theme', { name = a })
    end
    return {
      active = S.get('settings', 'theme', { name = 'mint' }).name,
      available = { 'mint', 'mocha', 'blood', 'latte' },
    }
  elseif cmd == 'discover' then
    return require('tunnels').discover()
  elseif cmd == 'forward' then
    return require('tunnels').save(a, vim.trim(input()))
  elseif cmd == 'up' or cmd == 'reconnect' or cmd == 'check' or cmd == 'down' then
    return require('tunnels').tunnel(a, cmd)
  elseif cmd == 'forget' then
    assert(
      vim.tbl_contains({ 'runs', 'scripts', 'forwards', 'connections', 'drafts' }, a),
      'Unknown collection'
    )
    if a == 'forwards' then
      require('tunnels').forget(b)
    else
      assert(vim.uv.fs_unlink(S.path(a, b)))
    end
    return { removed = b }
  elseif cmd == 'help' or cmd == '--help' or cmd == '-h' then
    io.write([[Graze • A lightweight, fast and native database client written in Blood.
  graze skill                            print the bundled agent skill
  graze skill install [codex|agents|claude]  install the skill
  graze [open]                          native window
  graze connect NAME URI|- [FORWARD]    PostgreSQL or sqlite:/path
  graze aws NAME PROFILE REGION SECRET FIELD [FORWARD]
  graze list | schema NAME | test NAME  inspect the workspace
  graze describe NAME TABLE             columns and types
  graze query NAME SQL|-                run and show a result
  graze preview NAME SQL|-              run without publishing
  graze save SCRIPT SQL|-               save SQL
  graze script SCRIPT                   read SQL
  graze run NAME SCRIPT                 run a saved script
  graze history | result [ID]           published results
  graze show ID                         redisplay a result
  graze windows | selection [PID]       inspect the live grid
  graze export csv|tsv [ID]             export a result with headers
  graze theme [mint|mocha|blood|latte]  read or change theme
  graze discover                        find local forwards
  graze forward NAME 'ssh -L … jump'    save an SSH forward
  graze up|check|reconnect|down NAME    manage the forward
  graze forget connections|scripts|forwards|runs|drafts NAME
]])
  else
    error('Unknown command. Run graze help', 0)
  end
end
local ok, out = pcall(main)
if not ok then
  io.stderr:write(vim.json.encode({ error = tostring(out):gsub('^.-%.lua:%d+: ', '') }) .. '\n')
  os.exit(1)
elseif out then
  io.write(vim.json.encode(out) .. '\n')
end
