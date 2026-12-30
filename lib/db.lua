-- Native database clients are loaded only in a query worker.
local ffi = require('ffi')
local store = require('store')
local M = { limit = 2000 }
ffi.cdef([[
typedef struct sqlite3 sqlite3;
typedef struct sqlite3_stmt sqlite3_stmt;
int sqlite3_open_v2(const char*,sqlite3**,int,const char*);
int sqlite3_close(sqlite3*);
const char* sqlite3_errmsg(sqlite3*);
int sqlite3_prepare_v2(sqlite3*,const char*,int,sqlite3_stmt**,const char**);
int sqlite3_stmt_readonly(sqlite3_stmt*);
int sqlite3_finalize(sqlite3_stmt*);
int sqlite3_step(sqlite3_stmt*);
int sqlite3_column_count(sqlite3_stmt*);
int sqlite3_column_type(sqlite3_stmt*,int);
const char* sqlite3_column_name(sqlite3_stmt*,int);
const char* sqlite3_column_decltype(sqlite3_stmt*,int);
const char* sqlite3_column_text(sqlite3_stmt*,int);
int sqlite3_column_bytes(sqlite3_stmt*,int);
double sqlite3_column_double(sqlite3_stmt*,int);
int sqlite3_exec(sqlite3*,const char*,void*,void*,void*);
typedef int (*authorizer)(void*,int,const char*,const char*,const char*,const char*);
int sqlite3_set_authorizer(sqlite3*,authorizer,void*);
typedef struct pg_conn PGconn;
typedef struct pg_result PGresult;
PGconn* PQconnectdbParams(const char*const*,const char*const*,int);
int PQstatus(PGconn*);
char* PQerrorMessage(PGconn*);
void PQfinish(PGconn*);
PGresult* PQexec(PGconn*,const char*);
int PQsendQueryParams(PGconn*,const char*,int,const unsigned*,const char*const*,const int*,const int*,int);
int PQsetSingleRowMode(PGconn*);
PGresult* PQgetResult(PGconn*);
int PQresultStatus(PGresult*);
char* PQresultErrorMessage(PGresult*);
int PQnfields(PGresult*);
char* PQfname(PGresult*,int);
unsigned int PQftype(PGresult*,int);
int PQgetisnull(PGresult*,int,int);
char* PQgetvalue(PGresult*,int,int);
void PQclear(PGresult*);
]])
local function library(names, err)
  for _, name in ipairs(names) do
    local ok, v = pcall(ffi.load, name)
    if ok then
      return v
    end
  end
  error(err, 0)
end
local function sqlite(config, sql, out, add)
  local s = library({ 'sqlite3', 'libsqlite3.so.0' }, 'Install SQLite 3')
  local dbp = ffi.new('sqlite3*[1]')
  local status = s.sqlite3_open_v2(config.path, dbp, 1, nil)
  local db = dbp[0]
  local stmt = ffi.new('sqlite3_stmt*[1]')
  local auth = ffi.cast('authorizer', function(_, op, _, b)
    if op == 20 or op == 21 or op == 33 then
      return 0
    end
    if op == 31 and b ~= nil then
      local name = ffi.string(b):lower()
      if name ~= 'load_extension' and name ~= 'readfile' and name ~= 'writefile' then
        return 0
      end
    end
    return 1
  end)
  local function check(ok)
    if not ok then
      error(ffi.string(s.sqlite3_errmsg(db)), 0)
    end
  end
  local ok, msg = pcall(function()
    check(status == 0)
    check(s.sqlite3_exec(db, 'PRAGMA query_only=ON; PRAGMA trusted_schema=OFF;', nil, nil, nil) == 0)
    check(s.sqlite3_set_authorizer(db, auth, nil) == 0)
    local tail = ffi.new('const char*[1]')
    check(s.sqlite3_prepare_v2(db, sql, #sql, stmt, tail) == 0)
    local st = stmt[0]
    assert(st ~= nil and ffi.string(tail[0]):match('^%s*$'), 'Run one statement at a time')
    assert(s.sqlite3_stmt_readonly(st) == 1, 'Read-only queries only')
    local count = s.sqlite3_column_count(st)
    for i = 0, count - 1 do
      local kind = s.sqlite3_column_decltype(st, i)
      out.columns[i + 1] = {
        name = ffi.string(s.sqlite3_column_name(st, i)),
        kind = kind ~= nil and ffi.string(kind):lower() or 'text',
      }
    end
    while true do
      local rc = s.sqlite3_step(st)
      if rc == 101 then
        break
      end
      check(rc == 100)
      local row = {}
      for i = 0, count - 1 do
        local kind = s.sqlite3_column_type(st, i)
        local v = vim.NIL
        if kind == 2 then
          v = s.sqlite3_column_double(st, i)
        elseif kind ~= 5 then
          local p = s.sqlite3_column_text(st, i)
          local len = s.sqlite3_column_bytes(st, i)
          if len > 8388608 then
            error('Cell exceeds 8 MiB', 0)
          end
          v = ffi.string(p, len)
          if kind == 4 then
            v = '0x'
              .. v:gsub('.', function(c)
                return ('%02x'):format(c:byte())
              end)
          end
        end
        if #out.rows == 0 and out.columns[i + 1].kind == 'text' and kind <= 2 then
          out.columns[i + 1].kind = kind == 1 and 'integer' or 'real'
        end
        row[i + 1] = v
      end
      if not add(row) then
        break
      end
    end
  end)
  if stmt[0] ~= nil then
    s.sqlite3_finalize(stmt[0])
  end
  s.sqlite3_close(db)
  auth:free()
  if not ok then
    error(msg, 0)
  end
end
local types = {
  [16] = 'bool',
  [20] = 'int8',
  [21] = 'int2',
  [23] = 'int4',
  [25] = 'text',
  [114] = 'json',
  [700] = 'float4',
  [701] = 'float8',
  [1043] = 'varchar',
  [1082] = 'date',
  [1114] = 'timestamp',
  [1184] = 'timestamptz',
  [1700] = 'numeric',
  [2950] = 'uuid',
  [3802] = 'jsonb',
}
local function lostTransport(message)
  message = message:lower()
  for _, detail in ipairs({
    'timeout expired',
    'connection timed out',
    'connection refused',
    'connection reset by peer',
    'server closed the connection unexpectedly',
    'ssl syscall error: eof detected',
  }) do
    if message:find(detail, 1, true) then
      return true
    end
  end
  return false
end
local function postgres(config, sql, out, add)
  local forward = config.aws and config.aws.forward or config.forward
  local password, session
  if config.aws then
    password, session = require('aws').password(config)
  elseif forward then
    store.forwardPort(config.uri, forward)
    session = require('tunnels').tunnel(forward, 'ensure')
  end
  local pg = library({
    'pq',
    'libpq.so.5',
    '/opt/homebrew/opt/libpq/lib/libpq.5.dylib',
    '/usr/local/opt/libpq/lib/libpq.5.dylib',
  }, 'Install libpq for PostgreSQL')
  local keys = ffi.new('const char*[6]', {
    'dbname', 'connect_timeout', 'application_name', 'client_encoding', password and 'password' or nil,
  })
  local vals = ffi.new('const char*[6]', { config.uri, '7', 'graze', 'UTF8', password })
  local c = pg.PQconnectdbParams(keys, vals, 1)
  -- An SSH master can still answer -O check after its network path dies.
  -- Retry only the initial handshake, before sending any SQL.
  if session and pg.PQstatus(c) ~= 0 and lostTransport(ffi.string(pg.PQerrorMessage(c))) then
    pg.PQfinish(c)
    require('tunnels').tunnel(forward, 'ensure', session)
    c = pg.PQconnectdbParams(keys, vals, 1)
  end
  -- Keep the Lua string alive until libpq has copied its contents.
  if password then
    vals[4] = nil
  end
  local res
  local function check(ok)
    if not ok then
      error(
        vim.trim(ffi.string(res ~= nil and pg.PQresultErrorMessage(res) or pg.PQerrorMessage(c))),
        0
      )
    end
  end
  local ok, msg = pcall(function()
    check(pg.PQstatus(c) == 0)
    res = pg.PQexec(
      c,
      "BEGIN READ ONLY; SET LOCAL statement_timeout='30s'; SET LOCAL standard_conforming_strings=on"
    )
    check(res ~= nil and pg.PQresultStatus(res) == 1)
    pg.PQclear(res)
    res = nil
    check(pg.PQsendQueryParams(c, sql, 0, nil, nil, nil, nil, 0) == 1)
    check(pg.PQsetSingleRowMode(c) == 1)
    while true do
      res = pg.PQgetResult(c)
      if res == nil then
        break
      end
      local rc = pg.PQresultStatus(res)
      if rc == 3 or rc == 4 or rc == 8 then
        error('COPY is unsupported', 0)
      end
      check(rc == 9 or rc == 2 or rc == 1)
      local row = {}
      for i = 0, pg.PQnfields(res) - 1 do
        if not out.columns[i + 1] then
          local oid = pg.PQftype(res, i)
          out.columns[i + 1] =
            { name = ffi.string(pg.PQfname(res, i)), kind = types[oid] or 'oid ' .. oid }
        end
        if rc == 9 then
          row[i + 1] = pg.PQgetisnull(res, 0, i) == 1 and vim.NIL
            or ffi.string(pg.PQgetvalue(res, 0, i))
        end
      end
      pg.PQclear(res)
      res = nil
      if rc == 9 and not add(row) then
        break
      end
    end
  end)
  if res ~= nil then
    pg.PQclear(res)
  end
  pg.PQfinish(c)
  if not ok then
    error(msg, 0)
  end
end
function M.query(name, sql)
  assert(sql and sql:match('%S') and not sql:find('%z'), 'Expected SQL')
  local config = store.get('connections', name)
  local start = vim.uv.hrtime()
  local out = { columns = {}, rows = {}, source = name, sql = sql, more = false }
  local bytes = 0
  local run = config.driver == 'SQLite' and sqlite or postgres
  run(config, sql, out, function(row)
    bytes = bytes + #vim.json.encode(row)
    if #out.rows >= M.limit or bytes > 8388608 then
      assert(#out.rows > 0, 'First row exceeds 8 MiB')
      out.more = true
      return false
    end
    out.rows[#out.rows + 1] = row
    return true
  end)
  out.ms = math.floor((vim.uv.hrtime() - start) / 1e6 + 0.5)
  return out
end
function M.quote(name)
  return '"' .. name:gsub('"', '""') .. '"'
end
function M.schema(name)
  local lite = store.get('connections', name).driver == 'SQLite'
  local rows = M.query(
    name,
    lite
        and "SELECT '', name FROM sqlite_schema WHERE type in ('table','view') AND name NOT LIKE 'sqlite_%' ORDER BY name"
      or "SELECT table_schema,table_name FROM information_schema.tables WHERE table_schema NOT IN ('pg_catalog','information_schema') ORDER BY 1,2"
  ).rows
  local result = {}
  for _, r in ipairs(rows) do
    local ns = r[1]
    table.insert(result, {
      name = ((ns == '' or ns == 'public') and '' or ns .. '.') .. r[2],
      ref = (ns == '' and '' or M.quote(ns) .. '.') .. M.quote(r[2]),
    })
  end
  return result
end
return M
