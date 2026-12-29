local S = require('store')
local uv = vim.uv
local function path(pid)
  return S.home .. '/sockets/view-' .. pid
end
local M = {}
function M.share(snapshot)
  local server = uv.new_pipe(false)
  local ok, err = server:bind(path(uv.os_getpid()))
  if not ok then
    server:close()
    io.stderr:write(err)
    return
  end
  server:listen(8, function()
    local client = uv.new_pipe(false)
    server:accept(client)
    local timer = uv.new_timer()
    local function close()
      if not timer:is_closing() then
        timer:close()
        client:close()
      end
    end
    timer:start(4000, 0, close)
    client:read_start(function(_, data)
      if not data then
        return close()
      end
      client:read_stop()
      local result = snapshot(data:sub(1, 1) == '1')
      result.pid = uv.os_getpid()
      client:write(vim.json.encode(result), close)
    end)
  end)
  return server
end
local function request(pid, selection)
  assert(tostring(pid):match('^%d+$'), 'Invalid window PID')
  local sock = uv.new_pipe(false)
  local done, chunks = false, {}
  sock:connect(path(pid), function(e)
    if e then
      done = true
      return
    end
    sock:write(selection and '1' or '0')
    sock:read_start(function(_, chunk)
      if chunk then
        table.insert(chunks, chunk)
      else
        done = true
      end
    end)
  end)
  vim.wait(3500, function()
    return done
  end, 5)
  sock:close()
  if done and #chunks > 0 then
    return vim.json.decode(table.concat(chunks))
  end
end
function M.windows()
  local out = {}
  local scan = uv.fs_scandir(S.home .. '/sockets')
  while true do
    local file = uv.fs_scandir_next(scan)
    if not file then
      return out
    end
    local pid = file:match('^view%-(%d+)$')
    if pid then
      local v = request(pid)
      if v then
        table.insert(out, v)
      end
    end
  end
end
function M.selection(pid)
  if not pid then
    local all = M.windows()
    assert(#all == 1, 'Use graze windows to find an open window and specify its PID')
    pid = all[1].pid
  end
  return assert(request(pid, true), 'Window unavailable')
end
return M
