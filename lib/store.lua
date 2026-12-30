local uv = vim.uv
local base = uv.os_homedir()
local home = vim.env.GRAZE_HOME or base .. '/.graze'
home = vim.fn.fnamemodify(home, ':p'):gsub('/$', '')
local M = { home = home }
local kinds =
  { connections = 1, scripts = 1, runs = 1, forwards = 1, drafts = 1, settings = 1, sockets = 1 }
for k in pairs(kinds) do
  vim.fn.mkdir(home .. '/' .. k, 'p', 448)
end
local function ext(k)
  return k == 'scripts' and '.sql' or '.json'
end
function M.path(k, name)
  assert(kinds[k] and name and name:match('^[%w_-][%w_.-]*$') and #name <= 91, 'Invalid name')
  return home .. '/' .. k .. '/' .. name .. ext(k)
end
function M.list(k)
  assert(kinds[k])
  local scan = assert(uv.fs_scandir(home .. '/' .. k))
  local items = {}
  while true do
    local file = uv.fs_scandir_next(scan)
    if not file then
      break
    end
    if file:sub(-#ext(k)) == ext(k) and file:sub(1, 1) ~= '.' then
      table.insert(items, file:sub(1, -#ext(k) - 1))
    end
  end
  table.sort(items, function(a, b)
    if k == 'runs' or k == 'drafts' then
      return a > b
    end
    return a < b
  end)
  return items
end
function M.get(k, name, default)
  local f = io.open(M.path(k, name), 'rb')
  if not f then
    if default ~= nil then
      return default
    end
    error('Missing ' .. k .. ' entry ' .. name, 0)
  end
  local text = f:read('*a')
  f:close()
  if k == 'scripts' then
    return text
  end
  return vim.json.decode(text)
end
function M.write(path, text)
  local fd = assert(uv.fs_open(path, 'wx', 384))
  local n, err = uv.fs_write(fd, text, 0)
  uv.fs_close(fd)
  assert(n == #text, err or 'Incomplete file write')
end
function M.id()
  local sec, us = uv.gettimeofday()
  return ('%d-%s'):format(
    sec * 1000 + math.floor(us / 1000),
    vim.fn.sha256(tostring(uv.hrtime()) .. uv.os_getpid()):sub(1, 8)
  )
end
function M.put(k, name, data)
  local path = M.path(k, name)
  local tmp = path .. '.' .. M.id()
  M.write(tmp, k == 'scripts' and data or vim.json.encode(data))
  assert(uv.fs_rename(tmp, path))
end
function M.trim(k, count)
  local all = M.list(k)
  for i = count + 1, #all do
    uv.fs_unlink(M.path(k, all[i]))
  end
end
function M.publish(data)
  data.id = M.id()
  M.put('runs', data.id, data)
  M.trim('runs', 30)
  return data
end
function M.forwardPort(uri, name)
  local authority = uri:gsub('^postgresql://', 'postgres://'):match('^postgres://([^/?]+)')
  local host = authority and authority:gsub('^[^@]+@', '')
  local port = host and host:match('^127%.0%.0%.1:(%d+)$')
  assert(port, 'Use 127.0.0.1 and the saved local port')
  local forward = require('tunnels').parse(M.get('forwards', name).command)
  assert(vim.tbl_contains(forward.ports, tonumber(port)), 'Port does not match the saved forward')
end
function M.connection(name, uri, forward)
  if forward then
    M.forwardPort(uri, forward)
  end
  if uri:match('^postgresql?://') or uri:match('^postgres://') then
    assert(uri:match('://[^/?%s]+') and not uri:find('%s'), 'Invalid PostgreSQL URI')
    for k in uri:gmatch('[?&]([^=]+)=') do
      assert(k == 'sslmode' or k == 'application_name', 'Unsupported connection option')
    end
    M.put('connections', name, { driver = 'PostgreSQL', uri = uri, forward = forward })
  elseif uri:sub(1, 7) == 'sqlite:' then
    local file = uri:sub(8):gsub('^~/', base .. '/')
    assert(file ~= '', 'Missing SQLite path')
    M.put('connections', name, { driver = 'SQLite', path = vim.fn.fnamemodify(file, ':p') })
  else
    error('Expected postgres://user@host/db or sqlite:/path', 0)
  end
  return { source = name }
end
return M
