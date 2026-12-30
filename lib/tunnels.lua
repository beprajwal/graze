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
local uv = vim.uv
local ffi = require('ffi')
ffi.cdef('int flock(int fd, int operation);')

local function socket(name)
  return S.home .. '/sockets/' .. vim.fn.sha256(name):sub(1, 12)
end

-- A schema refresh and a query can wake up together in separate workers.
-- Kernel locks are released even when a worker is cancelled or crashes.
local function locked(name, fn)
  local path = socket(name)
  local fd = assert(uv.fs_open(path .. '.lock', 'a', 384))
  local ok, value = pcall(function()
    assert(
      vim.wait(16000, function()
        return ffi.C.flock(fd, 2 + 4) == 0 -- LOCK_EX | LOCK_NB on macOS and Linux
      end, 50),
      'Forward is busy. Try again.'
    )
    return fn(path)
  end)
  uv.fs_close(fd)
  if not ok then
    error(value, 0)
  end
  return value
end

local function control(path, target, op)
  return vim.system({ 'ssh', '-S', path, '-O', op, target }, { env = { LC_ALL = 'C' } }):wait(3000)
end

-- A missing master can leave a socket behind. Never unlink live sockets,
-- symlinks, ordinary files, or anything on an ambiguous control failure.
local function master(path, target)
  local stat, err, code = uv.fs_lstat(path)
  if not stat and code == 'ENOENT' then
    return
  end
  assert(stat, err)
  assert(stat.type == 'socket' and stat.uid == uv.getuid(), 'Unexpected SSH control path')
  local result = control(path, target, 'check')
  if result.code == 0 then
    return result.stderr:match('pid=(%d+)') or tostring(stat.ino)
  end
  local now = uv.fs_lstat(path)
  if not now then
    return
  end
  if
    result.stderr:find('Connection refused', 1, true)
    and now.ino == stat.ino
    and now.dev == stat.dev
  then
    assert(uv.fs_unlink(path))
    return
  end
  error(result.code == 124 and 'SSH control check timed out' or vim.trim(result.stderr), 0)
end

local function stop(path, target)
  local result = control(path, target, 'exit')
  assert(result.code == 0, vim.trim(result.stderr))
  assert(
    vim.wait(2000, function()
      return not uv.fs_lstat(path)
    end, 25),
    'SSH is still stopping'
  )
end

local function start(path, f, automatic)
  local args = {
    'ssh',
    '-S',
    path,
    '-M',
    '-fNT',
    '-o',
    'BatchMode=yes',
    '-o',
    'ExitOnForwardFailure=yes',
    '-o',
    'ConnectTimeout=8',
    '-o',
    'ServerAliveInterval=15',
    '-o',
    'ServerAliveCountMax=2',
  }
  -- Let OpenSSH retire an on-demand master once all forwarded channels
  -- have been idle. Explicitly started forwards can serve other clients.
  if automatic then
    vim.list_extend(args, { '-o', 'ControlPersist=300' })
  end
  vim.list_extend(args, f.flags)
  table.insert(args, f.target)
  local opts = {}
  -- Long-lived agents may inherit an absolute path from an expired login.
  -- Respect working sockets and explicit opt-outs such as SSH_AUTH_SOCK=none.
  local inherited = vim.env.SSH_AUTH_SOCK
  local missing = not inherited
  if jit.os == 'OSX' and inherited and inherited:sub(1, 1) == '/' then
    local _, _, code = uv.fs_stat(inherited)
    missing = code == 'ENOENT'
  end
  if jit.os == 'OSX' and missing then
    local agent = vim.system({ '/bin/launchctl', 'getenv', 'SSH_AUTH_SOCK' }):wait(1500)
    local sock = vim.trim(agent.stdout or '')
    local stat = agent.code == 0 and sock ~= '' and uv.fs_stat(sock)
    if stat and stat.type == 'socket' and stat.uid == uv.getuid() then
      opts.env = { SSH_AUTH_SOCK = sock }
    end
  end
  local result = vim.system(args, opts):wait(15000)
  assert(
    result.code == 0,
    result.code == 124 and 'SSH connection timed out' or vim.trim(result.stderr)
  )
  return assert(master(path, f.target), 'SSH did not create a managed forward')
end

local function stopped(name, path)
  local saved = S.get('forwards', name, {})
  if saved.command then
    assert(not master(path, M.parse(saved.command).target), 'Stop the managed forward first')
  else
    assert(not uv.fs_lstat(path), 'Unexpected SSH control path')
  end
end

function M.forget(name)
  locked(name, function(path)
    stopped(name, path)
    assert(uv.fs_unlink(S.path('forwards', name)))
  end)
end

function M.save(name, command)
  local data = M.parse(command)
  locked(name, function(path)
    stopped(name, path)
    S.put('forwards', name, { command = command })
  end)
  return data
end

function M.tunnel(name, action, previous)
  return locked(name, function(path)
    local saved = S.get('forwards', name)
    local f = M.parse(saved.command)
    local pid = master(path, f.target)
    if action == 'check' then
      assert(pid, 'SSH forward is not running. Use graze up ' .. name)
    elseif action == 'down' then
      if pid then
        stop(path, f.target)
      end
      saved.paused = true
      S.put('forwards', name, saved)
    else
      assert(action == 'up' or action == 'reconnect' or action == 'ensure')
      if action == 'ensure' then
        assert(not saved.paused, 'Start the saved forward with graze up ' .. name)
      end
      -- Another worker may already have replaced the failed session.
      if pid and (action == 'reconnect' or pid == previous) then
        stop(path, f.target)
        pid = nil
      end
      if not pid then
        pid = start(path, f, action == 'ensure')
      end
      if saved.paused then
        saved.paused = nil
        S.put('forwards', name, saved)
      end
      if action == 'ensure' then
        return pid
      end
    end
    return { name = name, action = action, ports = f.ports }
  end)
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
              {
                cmd = cmd,
                pid = pid,
                host = addr == '*' and '127.0.0.1' or addr,
                port = tonumber(p),
              }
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
