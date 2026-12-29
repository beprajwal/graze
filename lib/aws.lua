-- Resolve one field in a short-lived query worker. Never forward the AWS
-- response (including errors) to the window, history or connection file.
local store = require('store')
local M = {}

local function validate(config, ref)
  assert(config.driver == 'PostgreSQL', 'AWS passwords require PostgreSQL')
  assert(
    ref.profile
      and ref.profile:match('^[%w_][%w_.@-]*$')
      and ref.region
      and ref.region:match('^%l[%l%d-]+%-%d+$')
      and ref.secret
      and ref.secret:match('^[%w_/][%w_./+=:@-]*$')
      and ref.field
      and ref.field:match('^[%w_][%w_.-]*$'),
    'Usage: graze aws NAME PROFILE REGION SECRET FIELD [FORWARD]'
  )
  local uri = config.uri:gsub('^postgresql://', 'postgres://')
  if ref.forward then
    local p = uri:match('^postgres://[%w_.-]+@127%.0%.0%.1:(%d+)/[%w_.-]+%?sslmode=require$')
    assert(p, 'Use postgres://user@127.0.0.1:port/database?sslmode=require')
    local forward = require('tunnels').parse(store.get('forwards', ref.forward).command)
    assert(vim.tbl_contains(forward.ports, tonumber(p)), 'Port does not match the saved forward')
  else
    assert(
      uri:match('^postgres://[%w_.-]+@[%w_.-]+:?%d*/[%w_.-]+%?sslmode=verify%-full$'),
      'Use a password-free URI with sslmode=verify-full or specify a managed forward'
    )
  end
end

function M.bind(name, profile, region, secret, field, forward)
  local config = store.get('connections', name)
  local ref =
    { profile = profile, region = region, secret = secret, field = field, forward = forward }
  validate(config, ref)
  config.aws = ref
  store.put('connections', name, config)
  return { source = name, auth = 'aws' }
end

function M.password(config)
  local ref = config.aws
  validate(config, ref)
  if ref.forward then
    local ok = pcall(require('tunnels').tunnel, ref.forward, 'check')
    assert(ok, 'Start the saved forward with graze up ' .. ref.forward)
  end
  local aws = vim.fn.exepath('aws')
  if aws == '' then
    for _, path in ipairs({ '/opt/homebrew/bin/aws', '/usr/local/bin/aws' }) do
      if vim.fn.executable(path) == 1 then
        aws = path
        break
      end
    end
  end
  assert(aws ~= '', 'Install the AWS CLI to use this connection')
  local result = vim
    .system({
      aws,
      'secretsmanager',
      'get-secret-value',
      '--profile',
      ref.profile,
      '--region',
      ref.region,
      '--secret-id',
      ref.secret,
      '--query',
      'SecretString',
      '--output',
      'text',
    }, { env = { AWS_PAGER = '', AWS_CLI_AUTO_PROMPT = 'off' }, stdin = false })
    :wait(12000)
  assert(result.code == 0, 'AWS secret lookup failed. Check your profile session and access.')
  local ok, data = pcall(vim.json.decode, result.stdout)
  local password = ok and type(data) == 'table' and data[ref.field]
  assert(
    type(password) == 'string' and password ~= '' and not password:find('%z'),
    'AWS secret must have a nonempty JSON password field'
  )
  return password
end
return M
