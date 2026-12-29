local S = require('store')
local M = {}
local function port(v)
  assert(v and v:match('^%d+$') and #v < 6 and tonumber(v) > 0 and tonumber(v) <= 65535, 'Invalid port')
  return tonumber(v)
end
function M.parse(text)
  local args = vim.split(vim.trim(text), '%s+')
  assert(table.remove(args, 1) == 'ssh', 'Expected ssh -L port:host:port destination')
  local flags, ports, target = {}, {}
  while #args > 0 do
    local a = table.remove(args, 1)
    local option, value = a:match('^%-[fNTn]*([LipJ])(.*)$')
    if a:match('^%-[fNTn4]+$') then
    elseif option then
      if value == '' then
        value = table.remove(args, 1) or ''
      end
      if option == 'L' then
        value = value:gsub('^127%.0%.0%.1:', ''):gsub('^localhost:', '')
        local l, h, r = value:match('^(%d+):([%w_.-]+):(%d+)$')
        if not l then
          l, h, r = value:match('^(%d+):(%[[%x:.]+%]):(%d+)$')
        end
        l, r = port(l), port(r)
        assert(not vim.tbl_contains(ports, l), 'Duplicate local port')
        table.insert(ports, l)
        value = '127.0.0.1:' .. l .. ':' .. h .. ':' .. r
      elseif option == 'p' then
        value = tostring(port(value))
      elseif option == 'i' and value:match('^[~./%w_][%w_./-]*$') then
        value = value:gsub('^~/', vim.uv.os_homedir() .. '/')
      elseif option ~= 'J' or not value:match('^[%w_][%w_%.@,:-]*$') then
        error('Unsupported SSH option', 0)
      end
      vim.list_extend(flags, { '-' .. option, value })
    elseif not target and a:match('^[%w_][%w_%.@-]*$') then
      target = a
    else
      error('Unsupported SSH command', 0)
    end
  end
  assert(target and #ports > 0, 'Expected an SSH destination and local forward')
  return { target = target, flags = flags, ports = ports }
end
local function socket(name)
  return S.home .. '/sockets/' .. vim.fn.sha256(name):sub(1, 12)
end
function M.stopped(name)
  assert(not vim.uv.fs_stat(socket(name)), 'Check or stop the managed forward first')
end
function M.save(name, command)
  M.stopped(name)
  local data = M.parse(command)
  S.put('forwards', name, { command = command })
  return data
end
function M.tunnel(name, action)
  local f = M.parse(S.get('forwards', name).command)
  local args = { 'ssh', '-S', socket(name) }
  if action == 'up' then
    M.stopped(name)
    vim.list_extend(
      args,
      {
        '-M',
        '-fNT',
        '-o',
        'BatchMode=yes',
        '-o',
        'ExitOnForwardFailure=yes',
        '-o',
        'ConnectTimeout=8',
      }
    )
    vim.list_extend(args, f.flags)
  else
    assert(action == 'down' or action == 'check')
    vim.list_extend(args, { '-O', action == 'down' and 'exit' or 'check' })
  end
  table.insert(args, f.target)
  local result = vim.system(args):wait(15000)
  assert(result.code == 0, vim.trim(result.stderr))
  return { name = name, action = action, ports = f.ports }
end
function M.discover()
  local result = vim
    .system({ 'lsof', '-nP', '-a', '-u', tostring(vim.uv.getuid()), '-iTCP', '-sTCP:LISTEN', '-Fpcn' })
    :wait(4000)
  local found, seen, cmd, pid = {}, {}, '', 0
  for line in result.stdout:gmatch('[^\n]+') do
    if line:sub(1, 1) == 'p' then
      pid = tonumber(line:sub(2))
    elseif line:sub(1, 1) == 'c' then
      cmd = line:sub(2)
    else
      local addr, p = line:match('^n(.+):(%d+)$')
      if p and (addr == '127.0.0.1' or addr == '[::1]' or addr == '*') and not seen[p] then
        for _, prefix in ipairs({
          'ssh',
          'autossh',
          'kubectl',
          'session-manager',
          'cloud-sql',
          'socat',
          'telepresence',
          'gcloud',
          'aws',
        }) do
          if vim.startswith(cmd, prefix) then
            table.insert(
              found,
              { cmd = cmd, pid = pid, host = addr == '*' and '127.0.0.1' or addr, port = tonumber(p) }
            )
            seen[p] = true
            break
          end
        end
      end
    end
  end
  return found
end
return M
