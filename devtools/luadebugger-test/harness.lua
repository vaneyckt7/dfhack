-- Standalone test harness for devtools/luadebugger-test/dbg_instrumented.lua.
--
-- Runs the debuggee under a plain lua 5.3 interpreter (e.g. one built from
-- depends/lua) with the dfhack environment stubbed out:
--   * mkmodule / dfhack.BASE_G / dfhack.{run_script,enable_script,interpreter}
--   * the plugin-exported transport functions (debugger_recv/send/connected)
--   * require('json'), backed by the minimal implementation below
--
-- The transport is driven by a pre-enqueued inbound message queue. Messages
-- flagged 'stopped' are only delivered to the blocking recv used inside the
-- debug loop, mimicking the fact that a real client only sends stack/eval/
-- continue traffic while the debuggee is stopped.
--
-- Usage: lua53 harness.lua [--verbose]

local DIR = arg[0]:match('^(.*)[/\\][^/\\]*$') or '.'
local VERBOSE = arg[1] == '--verbose'

-- minimal JSON (encode/decode) for test purposes, API-compatible with
-- dfhack's json module
local json = dofile(DIR .. '/json_stub.lua')

------------------------------------------------------------------------
-- dfhack environment stubs
------------------------------------------------------------------------
local remove = table.remove
local inbound = {}      -- {msg=string, when='any'|'stopped'}
local outbound = {}     -- raw JSON strings sent by the debuggee
local conn = {connected = true}
local unloaded = false  -- true: the plugin's functions fail
local results = {}

local function note(s)
    results[#results + 1] = s
    if VERBOSE then io.write('  | ' .. s .. '\n') end
end

local function enqueue(when, tbl)
    tbl.seq = tbl.seq or 0
    tbl.type = 'request'
    inbound[#inbound + 1] = {msg = json.encode(tbl), when = when}
end

-- drop any unconsumed queued messages (e.g. a continue/disconnect whose
-- corresponding stop never happened) and end the session; scenarios are meant
-- to be independent
local mod
local function clear_inbound()
    conn.connected = false
    mod.poll()
    for k in pairs(inbound) do inbound[k] = nil end
end

local function dequeue_cmd(m)
    local ok, r = pcall(json.decode, m.msg)
    return ok and r.command or '?'
end
function debugger_recv(timeout_ms)
    if timeout_ms and timeout_ms < 0 then
        local m = remove(inbound, 1)
        if VERBOSE and m then
            io.write('  >> recv(-1): ', tostring(dequeue_cmd(m)), '\n')
        end
        return m and m.msg or ''
    end
    local m = inbound[1]
    if m and m.when ~= 'stopped' then
        remove(inbound, 1)
        if VERBOSE then
            io.write('  >> recv(0): ', tostring(dequeue_cmd(m)), '\n')
        end
        return m.msg
    end
    return ''
end
function debugger_send(msg)
    if unloaded then error('plugin has been unloaded') end
    outbound[#outbound + 1] = msg
    return true
end
function debugger_connected() return conn.connected end
function debugger_port() return 43030 end
local on_forget = function() end
function forget_readable_memory() on_forget() end

local dfhack = {
    BASE_G = _G,
    is_core_context = true,
    run_script = function(name) return ('ran %s'):format(name) end,
    enable_script = function(name, en) return en end,
    interpreter = function() return 'interp' end,
    -- the letter e with an accent, in CP437 and in UTF-8
    df2utf = function(s) return (s:gsub('\x82', '\u{e9}')) end,
    utf2df = function(s) return (s:gsub('\u{e9}', '\x82')) end,
}
_G.dfhack = dfhack
-- the name tells the debugger that this function deletes nothing
dfhack.units = {getName = string.len, hasName = string.reverse}
string.len, string.reverse = nil, nil

-- each game object gets its own address, with room for the values inside it
local addresses = setmetatable({}, {__mode = 'k'})    -- object -> address
local next_address = 1000
local function address_of(object)
    if not addresses[object] then
        addresses[object] = next_address
        next_address = next_address + 1000
    end
    return addresses[object]
end
local globals = {world = {jobs = {}, projectiles = {}}}
local projectile_type = {}
_G.df = {
    job = {}, job_list_link = {}, proj_list_link = {},
    projectile = {is_instance = function(_, v) return v._type == projectile_type end},
    global = setmetatable({}, {
        __index = function(_, k) return globals[k] end,
        __newindex = function(_, k, v) globals[k] = v end,
        __pairs = function() return next, globals end,
    }),
    new = function() return {} end,
    sizeof = function(v)
        if type(v) == 'userdata' and not df.isvalid(v) then error('Invalid object metatable') end
        return 100, address_of(v)
    end,
    isvalid = function(v) return type(v) == 'userdata' and debug.getmetatable(v)._kind and 'ref' or nil end,
}
-- some tests replace df.new() with a function that returns nil here
dfhack.with_temp_object = function(object, fn) return fn(object or {}) end
local compared = 0      -- the number of addresses that memscan() looked at
dfhack.internal = {memscan = function(list, count, _, address)
    for i = 0, count - 1 do
        compared = compared + 1
        if address_of(list[i]) == address.value then return i end
    end
end}
-- a list of the game: the first of these items has index 0
local function new_game_list(items)
    return setmetatable({_field = function(self, start)
        if start >= #self then error('index out of bounds') end
        return setmetatable({}, {__index = function(_, i) return self[start + i] end})
    end}, {
        __len = function() return #items end,
        __index = function(_, i) return items[i + 1] or error('index out of bounds') end,
    })
end

local function mkmodule(name)
    return setmetatable({}, {__index = _G})
end
_G.mkmodule = mkmodule

local real_require = require
local function require_stub(name)
    if name == 'json' then return json end
    return real_require(name)
end
_G.require = require_stub

-- stands for a function of DFHack that is written in C++: the debugger does not find
-- it in Lua's libraries. Given a game object, it fails with "number expected".
local api_function = os.difftime
os.difftime = nil
local api_get = table.remove    -- returns the last item of a table
table.remove = nil
local api_add = table.insert    -- writes its second argument into the first one
table.insert = nil
local make_new = table.unpack   -- make_new(giving(object)) returns the object
table.unpack = function(...) return make_new(...) end
local make_object = rawget      -- returns an object that it was not given itself
_G.rawget = nil
-- in the game, dfhack.safecall() and xpcall() are two functions
_G.safecall, dfhack.safecall, _G.xpcall = xpcall, xpcall, pcall
df.delete = os.clock
os.clock = nil
df.assign = coroutine.isyieldable       -- takes anything and does nothing
coroutine.isyieldable = nil
local ignore = math.type        -- takes anything and gives nil
math.type = nil
df.is_instance, df.isnull = ignore, ignore
local copy_object = debug.getuservalue  -- also takes anything
debug.getuservalue = nil
-- getmetatable(event) returns event_meta.__metatable: the object that the event gives
local event_meta = {__index = getmetatable}
event_meta.__pairs = function(event) return event_meta.__index, event end
_G.getmetatable = nil
dfhack.event = {new = function() return setmetatable({}, event_meta) end}

------------------------------------------------------------------------
-- load the debuggee
------------------------------------------------------------------------
local old_new = df.new
df.new = make_new       -- the debugger looks up once which functions delete nothing
mod = assert(loadfile(DIR .. '/../../plugins/lua/luadebugger.lua'))()
df.new = old_new
assert(type(mod) == 'table' and type(mod.poll) == 'function',
       'debuggee module did not load')
_G.rawget = make_object     -- the debugger needs it too

------------------------------------------------------------------------
-- assertions
------------------------------------------------------------------------
local n_pass, n_fail = 0, 0
local function check(cond, label)
    if cond then
        n_pass = n_pass + 1
        if VERBOSE then io.write('PASS ' .. label .. '\n') end
    else
        n_fail = n_fail + 1
        io.write('FAIL ' .. label .. '\n')
    end
end

local function drain_outbound()
    local msgs = {}
    for _, raw in ipairs(outbound) do
        msgs[#msgs + 1] = json.decode(raw)
    end
    outbound = {}
    return msgs
end

local function find(msgs, pred)
    for _, m in ipairs(msgs) do
        if pred(m) then return m end
    end
end

------------------------------------------------------------------------
-- scenario 1: attach, breakpoint, inspect, step, continue, disconnect
------------------------------------------------------------------------
io.write('--- scenario 1: breakpoint + inspect + step ---\n')

local target_path = DIR .. '/target.lua'
local dap_seq = 0
local function req(command, args, when)
    dap_seq = dap_seq + 1
    enqueue(when or 'any', {seq = dap_seq, command = command,
                            arguments = args})
    return dap_seq
end

req('initialize', {adapterID = 'harness'})
req('attach', {})
req('setBreakpoints', {source = {path = target_path},
                       breakpoints = {{line = 10}}})
req('configurationDone')
-- queued for consumption while stopped at the breakpoint. Thread ids are
-- assigned in registration order: 1 = main thread, 2 = the target coroutine.
req('stackTrace', {threadId = 2}, 'stopped')
req('scopes', {frameId = 1}, 'stopped')
req('variables', {variablesReference = 1}, 'stopped')   -- Locals scope ref
req('evaluate', {expression = 'acc', frameId = 1}, 'stopped')
req('evaluate', {expression = 'i', frameId = 1}, 'stopped')
req('next', {threadId = 2}, 'stopped')
-- after 'next' stops, frame ids were invalidated: re-fetch the stack before
-- evaluating in the new frame context. 'next' lands on the `for` line (9),
-- where the body-scoped `i` is not yet visible; `acc` is (==3 after iter 1).
req('stackTrace', {threadId = 2}, 'stopped')
req('evaluate', {expression = 'acc', frameId = 1}, 'stopped')
req('continue', {threadId = 2}, 'stopped')
req('disconnect')

mod.poll()

do
    local msgs = drain_outbound()
    check(find(msgs, function(m)
        return m.type == 'response' and m.command == 'initialize' and m.success
    end) ~= nil, 'initialize response')
    check(find(msgs, function(m)
        return m.type == 'event' and m.event == 'initialized'
    end) ~= nil, 'initialized event')
    check(find(msgs, function(m)
        return m.type == 'response' and m.command == 'setBreakpoints' and
               m.success and m.body.breakpoints[1].verified
    end) ~= nil, 'setBreakpoints verified')
end

-- run the target; it should hit the breakpoint at line 10 (first hit: i=1)
local target_fn = assert(loadfile(target_path))
local co = coroutine.create(target_fn)
local co_ok, co_res = coroutine.resume(co)

do
    local msgs = drain_outbound()
    for _, m in ipairs(msgs) do
        note(json.encode(m))
    end
    local stopped = find(msgs, function(m)
        return m.type == 'event' and m.event == 'stopped'
    end)
    check(stopped ~= nil, 'stopped event emitted')
    check(stopped and stopped.body.reason == 'breakpoint',
          'stopped reason == breakpoint')
    local trace = find(msgs, function(m)
        return m.command == 'stackTrace' and m.success
    end)
    check(trace ~= nil, 'stackTrace response')
    if trace then
        local f = trace.body.stackFrames[1]
        check(f.source and f.source.path and
              f.source.path:gsub('\\', '/'):find('target%.lua$') ~= nil,
              'top frame is target.lua')
        check(f.line == 10, 'top frame line == 10 (got ' ..
              tostring(f.line) .. ')')
    end
    local vars = find(msgs, function(m)
        return m.command == 'variables' and m.success
    end)
    check(vars ~= nil, 'variables response')
    if vars then
        local names = {}
        for _, v in ipairs(vars.body.variables) do names[v.name] = v end
        check(names.acc ~= nil, 'local acc visible')
        check(names.i ~= nil, 'local i visible')
        check(names.n ~= nil, 'upvalue/arg n visible')
    end
    local eval_acc = find(msgs, function(m)
        return m.command == 'evaluate' and m.success and
               m.body.result == '0'
    end)
    check(eval_acc ~= nil, 'evaluate acc == 0 on first hit')
    local eval_i = find(msgs, function(m)
        return m.command == 'evaluate' and m.success and
               m.body.result == '1'
    end)
    check(eval_i ~= nil, 'evaluate i == 1 on first hit')
    local eval_acc2 = find(msgs, function(m)
        return m.command == 'evaluate' and m.success and
               m.body.result == '3'
    end)
    check(eval_acc2 ~= nil, 'evaluate acc == 3 after next')
    check(co_ok == true and co_res ~= nil,
          'target coroutine completed after continue')
end
clear_inbound()

------------------------------------------------------------------------
-- scenario 2: breakpoint inside a coroutine + stepIn/stepOut
------------------------------------------------------------------------
io.write('--- scenario 2: coroutine coverage + stepIn/stepOut ---\n')

-- The debuggee deactivated on disconnect; start a fresh session.
conn.connected = true
dap_seq = 0
req('initialize', {adapterID = 'harness'})
req('attach', {})
-- breakpoint inside the coroutine body (line 17: return helper(10) + #mine)
req('setBreakpoints', {source = {path = target_path},
                       breakpoints = {{line = 17}}})
req('configurationDone')
req('threads', nil, 'stopped')
-- thread 3 = the coroutine spawned inside target.lua (1=main, 2=outer)
req('stackTrace', {threadId = 3}, 'stopped')
req('stepIn', {threadId = 3}, 'stopped')    -- into helper() at line 4
req('stackTrace', {threadId = 3}, 'stopped')
req('stepOut', {threadId = 3}, 'stopped')
-- helper() is called in a return position, so stepping out of it leaves no
-- further line events in the coroutine: the thread just ends. The queued
-- continue/disconnect below are therefore never consumed; clear_inbound()
-- after the scenario drops them.
req('continue', {threadId = 3}, 'stopped')
req('disconnect')

mod.poll()
drain_outbound()

co = coroutine.create(target_fn)
co_ok, co_res = coroutine.resume(co)

do
    local msgs = drain_outbound()
    for _, m in ipairs(msgs) do note(json.encode(m)) end
    local stops = {}
    for _, m in ipairs(msgs) do
        if m.type == 'event' and m.event == 'stopped' then
            stops[#stops + 1] = m
        end
    end
    check(#stops == 2, 'stopped at coroutine bp + stepIn (' ..
          tostring(#stops) .. ' stops)')
    local traces = {}
    for _, m in ipairs(msgs) do
        if m.command == 'stackTrace' and m.success then
            traces[#traces + 1] = m
        end
    end
    if traces[1] then
        local f = traces[1].body.stackFrames[1]
        check(f.line == 17, 'coroutine bp at line 17 (got ' ..
              tostring(f.line) .. ')')
    end
    if traces[2] then
        local f = traces[2].body.stackFrames[1]
        check(f.line == 4 or f.line == 5,
              'stepIn landed inside helper (line ' .. tostring(f.line) .. ')')
    end
    local threads_resp = find(msgs, function(m)
        return m.command == 'threads' and m.success
    end)
    check(threads_resp and #threads_resp.body.threads >= 2,
          'threads lists main + coroutine')
    check(co_ok == true, 'target coroutine completed')
end
clear_inbound()

------------------------------------------------------------------------
-- scenario 3: pause while running
------------------------------------------------------------------------
io.write('--- scenario 3: pause ---\n')

conn.connected = true
dap_seq = 0
req('initialize', {adapterID = 'harness'})
req('attach', {})
req('configurationDone')
req('pause')
req('continue', {threadId = 1}, 'stopped')
-- only read if the script stops again
req('disconnect', nil, 'stopped')

mod.poll()

co = coroutine.create(target_fn)
co_ok = coroutine.resume(co)

do
    local msgs = drain_outbound()
    for _, m in ipairs(msgs) do note(json.encode(m)) end
    check(not find(msgs, function(m)
        return m.event == 'stopped' and m.body.reason == 'breakpoint'
    end), 'breakpoints of the last session are gone')
    local stopped = find(msgs, function(m)
        return m.type == 'event' and m.event == 'stopped' and
               m.body.reason == 'pause'
    end)
    check(stopped ~= nil, 'stopped event with reason == pause')
end

clear_inbound()

------------------------------------------------------------------------
-- scenario 4: the server is stopped during a pause
------------------------------------------------------------------------
io.write('--- scenario 4: stop during a pause ---\n')

-- stands in for running `luadebugger stop` from the debug console
function _G.stop_server() conn.connected = false end

conn.connected = true
dap_seq = 0
req('initialize', {adapterID = 'harness'})
req('attach', {})
req('setBreakpoints', {source = {path = target_path},
                       breakpoints = {{line = 10}}})
req('configurationDone')
req('evaluate', {expression = 'stop_server()'}, 'stopped')

mod.poll()
local kept_print, kept_create = print, coroutine.create
co = coroutine.create(target_fn)
co_ok = coroutine.resume(co)

do
    check(co_ok == true and not conn.connected, 'server stopped during the pause')
    check(debug.gethook() == nil, 'no hook left on the main thread')
    check(print ~= kept_print and coroutine.create ~= kept_create,
          'original functions restored')

    -- a script may keep the wrappers and call them after the session
    check(pcall(kept_print, 'printed by a kept print'), 'kept print still works')
    local hook = 'not run'
    local ok = coroutine.resume(kept_create(function()
        local _ = 1
        _ = 2
        hook = debug.gethook()
    end))
    check(ok and hook == nil, 'kept coroutine.create leaves no hook')
end

clear_inbound()

-- the same, but handled by poll() instead of during a pause
conn.connected = true
req('initialize', {adapterID = 'harness'})
req('evaluate', {expression = 'stop_server()'})
local plain_print = print
mod.poll()
check(debug.gethook() == nil and print == plain_print,
      'stop outside a pause ends the session')

clear_inbound()

------------------------------------------------------------------------
-- scenario 5: read and edit variables
------------------------------------------------------------------------
io.write('--- scenario 5: read and edit variables ---\n')

conn.connected = true
dap_seq = 0
req('initialize', {adapterID = 'harness'})
req('attach', {})
req('setBreakpoints', {source = {path = target_path},
                       breakpoints = {{line = 10}, {line = 15}}})
req('configurationDone')
-- line 10, first time: edit a local (1 is the Locals scope)
req('stackTrace', {threadId = 2}, 'stopped')
req('scopes', {frameId = 1}, 'stopped')
req('setVariable', {variablesReference = 1, name = 'acc', value = '100'}, 'stopped')
req('setBreakpoints', {source = {path = target_path},
                       breakpoints = {{line = 15}}}, 'stopped')
req('continue', {threadId = 2}, 'stopped')
-- line 15: read and edit a global of the target (3 is the Globals scope)
req('stackTrace', {threadId = 2}, 'stopped')
req('scopes', {frameId = 1}, 'stopped')
req('variables', {variablesReference = 3}, 'stopped')
req('evaluate', {expression = 'target_global', frameId = 1}, 'stopped')
req('setVariable', {variablesReference = 3, name = 'target_global',
                    value = '"edited"'}, 'stopped')
req('disconnect', nil, 'stopped')

mod.poll()
drain_outbound()
local target_env = setmetatable({target_global = 'original'}, {__index = _G})
co = coroutine.create(assert(loadfile(target_path, 't', target_env)))
co_ok, co_res = coroutine.resume(co)

do
    local msgs = drain_outbound()
    local globals = find(msgs, function(m) return m.command == 'variables' end)
    check(globals and #globals.body.variables == 1 and
          globals.body.variables[1].name == 'target_global',
          "Globals lists the target's globals")
    local eval = find(msgs, function(m) return m.command == 'evaluate' end)
    check(eval and eval.body.result == '"original"', 'evaluate reads a global')
    check(target_env.target_global == 'edited', 'edited global has the new value')
    -- 46 without the edit
    check(co_ok and co_res == 146, 'edited local has the new value (got ' ..
          tostring(co_res) .. ')')
end

clear_inbound()

------------------------------------------------------------------------
-- scenario 6: names that are easy to mix up, and game objects
------------------------------------------------------------------------
io.write('--- scenario 6: names and game objects ---\n')

-- Stand-ins for the two functions of luadebugger_memory.cpp. Reading an object, or
-- a field of it, that has a problem is an error here and a crash in the game.
local problems = {}         -- object -> {key = problem}, SELF for the object itself
local field_names = setmetatable({}, {__mode = 'k'})  -- object -> its field names
local unsure = {}           -- unions without a tag
local crashes = 0           -- also counts those that a pcall() hides
local SELF = {}
local function problem_of(object, key, is_live)
    local of_object = problems[object] or {}
    local problem = of_object[SELF] or key ~= nil and of_object[key] or nil
    if problem == 'scattered' and is_live then problem = nil end
    return problem
end
function _G.debugger_read_problem(object, key, is_live)
    if object == df.global then error('not an object') end      -- a crash in the game
    return problem_of(object, key, is_live), (is_live and not unsure[object]) or false
end
function _G.debugger_cast_problem(type_identity, address)
    if type_identity == 'unit identity' and address == 8 then return 'bad address' end
end
function _G.debugger_field_names(object)
    if not field_names[object] then error('cannot list') end
    return field_names[object]
end

local function crash(what)
    crashes = crashes + 1
    error('CRASH: read ' .. tostring(what))
end

-- Makes a game object. meta: _kind, _type, _enum or _field; values: its fields or
-- items; is_list: the items start at 0.
local function new_object(values, meta, set_value)
    local o = io.tmpfile()
    meta = meta or {}
    local names = {}
    for k in pairs(values) do names[#names + 1] = k end
    table.sort(names, function(a, b) return tostring(a) < tostring(b) end)
    if meta._kind ~= 'container' then field_names[o] = names end
    local function read_self()
        if problem_of(o, nil, true) then crash('the object') end
    end
    -- like DFHack: reads the items of a list itself, but fields with __index
    local function next_item(_, k)
        read_self()
        if meta._kind ~= 'container' then
            local position = 0
            for i, name in ipairs(names) do if name == k then position = i end end
            local name = names[position + 1]
            if name then return name, o[name] end
            return
        end
        local enum = meta._enum or {}
        k = k and (enum[k] or k) + 1 or 0
        if problem_of(o, k, true) then crash(k) end
        if values[k] ~= nil then return enum[k] or k, values[k] end
    end
    debug.setmetatable(o, {
        __metatable = meta.name or 'some_type',
        _kind = meta._kind or 'struct',
        __pairs = function(object) return next_item, object, nil end,
        __ipairs = function(object) return next_item, object, nil end,
        __len = function()
            read_self()
            return meta.length or #names
        end,
        __tostring = function()
            read_self()
            return '<some_type>'
        end,
        __index = function(_, k)
            if meta[k] ~= nil then return meta[k] end
            if k == '_enum' or k == '_kind' or k == 'erase' or k == 'resize' or
               k == 'insert' then return nil end
            if k == '_type' then error('no field _type') end    -- reads no memory
            if meta._enum and type(k) == 'string' then k = meta._enum[k] end
            local problem = problem_of(o, k, true)
            if problem then crash(k) end
            if values[k] == nil then error('no field ' .. tostring(k)) end
            return values[k] or nil     -- false stands for an empty pointer
        end,
        __newindex = set_value,
    })
    return o
end

-- the game's list for one type of object
local kept = {}
local kept_type = {get_vector = function() return new_game_list(kept) end}

-- Acts like a game object: keeps only 16 bits of a number and refuses unknown
-- fields.
local fields = {name = 'Urist', age = 40, nickname = 'caf\x82'}
local unit = new_object(fields, {_type = kept_type}, function(_, k, v)
    if fields[k] == nil then error('no field ' .. tostring(k)) end
    fields[k] = k == 'age' and v % 65536 or v
end)
kept[1] = unit
local broken = new_object({})
field_names[broken] = nil

local names_env = setmetatable({unit = unit, broken = broken,
                                empty = 'global', no_limit = 'global'},
                               {__index = _G})
local names_fn = assert(load([[
local word, limit, no_limit = 'upvalue', 1, nil
local function f()
    local seen = word, unit, limit, no_limit   -- unit is a global
    local word, empty = 'local', nil
    local out
    for i = 1, 1 do
        for i = 5, 5 do
            out = i
        end
    end
    local t = {['7'] = 'text', [true] = 'bool', [8] = 'number', ['8'] = 'text'}
    local many = {}
    for n = 1, 1500 do many[n] = n end
    return out, t, limit
end
return f()
]], '@names.lua', 't', names_env))

local function run_names(line, requests)
    conn.connected = true
    dap_seq = 0
    req('initialize', {adapterID = 'harness'})
    req('attach', {})
    req('setBreakpoints', {source = {path = 'names.lua'},
                           breakpoints = {{line = line}}})
    req('configurationDone')
    req('stackTrace', {threadId = 2}, 'stopped')
    req('scopes', {frameId = 1}, 'stopped')     -- 1 is the Locals scope
    for _, r in ipairs(requests) do req(r[1], r[2], 'stopped') end
    req('disconnect', nil, 'stopped')
    mod.poll()
    drain_outbound()
    local res = table.pack(coroutine.resume(coroutine.create(names_fn)))
    local answers = {}
    for _, m in ipairs(drain_outbound()) do
        if m.type == 'response' then answers[#answers + 1] = m end
    end
    clear_inbound()
    return res, table.unpack(answers, 3)        -- skip stackTrace and scopes
end

local function evaluate(expression)
    return {'evaluate', {expression = expression, frameId = 1}}
end
local function set(ref, name, value)
    return {'setVariable', {variablesReference = ref, name = name, value = value}}
end

do
    local res, inner, missing = run_names(8, {
        set(1, 'i', '99'), set(1, 'no_such_local', '1')})
    check(res[2] == 99, 'edits the inner of two locals with the same name')
    check(missing.success == false, 'editing an unknown local fails')

    local rows, outer
    res, rows, outer = run_names(8, {
        {'variables', {variablesReference = 1}}, set(1, 'i (hidden)', '99')})
    local shown_as = {}
    for _, v in ipairs(rows.body.variables) do shown_as[v.name] = v.value end
    check(shown_as['i (hidden)'] == '1' and shown_as.i == '5',
          'the outer of two locals with the same name is marked')
    check(outer.success == false and res[2] == 5, 'and it cannot be edited')

    local no_limit
    res, _, no_limit = run_names(12, {
        set(2, 'limit', '7'), evaluate('no_limit')})   -- 2 is Upvalues
    check(res[4] == 7, 'edits an upvalue')
    check(no_limit.body.result == 'nil', 'a nil upvalue hides a global')

    local word, empty
    res, word, empty = run_names(12, {evaluate('word'), evaluate('empty')})
    check(word.body.result == '"local"', 'a local hides an upvalue')
    check(empty.body.result == 'nil', 'a nil local hides a global')

    -- 4 is the first reference after the three scopes
    local _, two_keys
    res, _, _, _, two_keys = run_names(13, {
        evaluate('t'), set(4, '7', '"new"'), set(4, 'true', '"new"'),
        set(4, '8', '"new"')})
    local t = res[3]
    check(t['7'] == 'new' and t[7] == nil, 'edits a text key that looks like a number')
    check(t[true] == 'new' and t['true'] == nil, 'edits a boolean key')
    check(two_keys.success == false and t[8] == 'number' and t['8'] == 'text',
          'refuses to guess between the keys 8 and "8"')

    local function page(args)
        args.variablesReference = 4
        return {'variables', args}
    end
    local all, first, last
    res, _, all, first, last = run_names(14, {
        evaluate('many'), page{}, page{start = 0, count = 100},
        page{start = 1400, count = 100}})
    check(#all.body.variables == 1001 and all.body.variables[1001].name == '...',
          'a long list is cut off')
    check(#first.body.variables == 100 and #last.body.variables == 100 and
          last.body.variables[100].name == '1500', 'a long list can be read in pages')

    local obj, list, age, unknown, bad, bad_list
    res, obj, list, age, unknown, bad, bad_list = run_names(12, {
        evaluate('unit'), {'variables', {variablesReference = 4}},
        set(4, 'age', '70000'), set(4, 'nothing', '1'),
        evaluate('broken'), {'variables', {variablesReference = 5}}})
    check(obj.body.variablesReference == 4, 'a game object can be expanded')
    local shown = {}
    for _, v in ipairs(list.body.variables or {}) do shown[v.name] = v.value end
    check(shown.name == '"Urist"' and shown.age == '40', 'its fields are listed')
    check(shown.nickname == '"caf\u{e9}"', 'text of the game arrives as UTF-8')
    res = run_names(12, {evaluate('unit'), set(4, 'nickname', '"\u{e9}t\u{e9}"')})
    check(fields.nickname == '\x82t\x82', 'edited text is stored in CP437')
    check(fields.age == 4464 and age.body and age.body.value == '4464',
          'an edited field shows the value the game kept')
    check(unknown.success == false, 'editing an unknown field fails')
    local entry = bad_list.body.variables[1]
    check(entry and entry.value:find('cannot list') ~= nil,
          'an object that cannot be listed shows why')

    do
        -- like a pen: a userdata with pairs() that is not a game object
        local pen_fields = {fg = 7}
        names_env.pen = debug.setmetatable(io.tmpfile(), {__index = pen_fields, __newindex = pen_fields,
                                                          __pairs = function() return next, pen_fields end})
        res, all, obj = run_names(12, {{'variables', {variablesReference = 3}}, evaluate('pen.fg')})
        check(all.body.variables[#all.body.variables].name ~= '...' and obj.body and obj.body.result == '7',
              'a pen does not hide the other variables')
        res, obj, list, age = run_names(12, {
            evaluate('pen'), {'variables', {variablesReference = 4}}, set(4, 'fg', '3')})
        check(#list.body.variables == 1 and list.body.variables[1].name == 'fg' and
              list.body.variables[1].value == '7' and pen_fields.fg == 3, 'a pen can be opened and edited')
        names_env.pen = nil
    end

    -- like df.global: a table that holds nothing itself
    names_env.global_table = setmetatable({}, {
        __pairs = function() return next, fields end})
    res, obj, list = run_names(12, {
        evaluate('global_table'), {'variables', {variablesReference = 4}}})
    check(obj.body.namedVariables == nil and #list.body.variables == 3,
          'lists a table that has its own pairs()')

    -- a list and a set of flags: both have a length, only the list has numbers
    local many = {}
    for i = 0, 4999 do many[i] = i end
    names_env.list = new_object(many, {_kind = 'container'})
    names_env.flags = new_object({flag0 = true}, {_kind = 'bitfield', length = 5000})
    names_env.short = new_object({[0] = 0, 1, 2}, {_kind = 'container'})
    local long, tail, flags, short
    res, long, tail, flags, short = run_names(12, {
        evaluate('list'), {'variables', {variablesReference = 4,
            filter = 'indexed', start = 4900, count = 100}},
        evaluate('flags'), evaluate('short')})
    check(long.body.indexedVariables == 5000 and #tail.body.variables == 100 and
          tail.body.variables[100].name == '4999', 'a long game list has pages')
    check(flags.body.indexedVariables == nil and flags.body.variablesReference > 0,
          'flags are not read as a list')
    check(short.body.indexedVariables == nil, 'a short list is read whole')

    -- references of an earlier pause are gone
    _G.unit = unit
    conn.connected = true
    dap_seq = 0
    req('initialize', {adapterID = 'harness'})
    req('attach', {})
    req('setBreakpoints', {source = {path = 'names.lua'},
                           breakpoints = {{line = 12}}})
    req('configurationDone')
    req('evaluate', {expression = 'unit', frameId = 1}, 'stopped')
    req('continue', {threadId = 2}, 'stopped')
    mod.poll()
    drain_outbound()
    coroutine.resume(coroutine.create(names_fn))
    local reference = find(drain_outbound(), function(m)
        return m.command == 'evaluate' end).body.variablesReference
    req('variables', {variablesReference = reference})
    mod.poll()
    list = find(drain_outbound(), function(m) return m.command == 'variables' end)
    check(reference > 0 and #list.body.variables == 0,
          'an object of an earlier pause can no longer be read')
    clear_inbound()

    -- top-level code of a module, and a coroutine that waits meanwhile
    local module_fn = assert(load([[
local _ENV = mkmodule('x')
word = 'module value'
local waiting = coroutine.create(function()
    local inside = 'waits'
    coroutine.yield()
    return inside
end)
coroutine.resume(waiting)
local done = 1
coroutine.resume(waiting)
return done
]], '@module.lua', 't', _G))
    conn.connected = true
    dap_seq = 0
    req('initialize', {adapterID = 'harness'})
    req('attach', {})
    req('setBreakpoints', {source = {path = 'module.lua'},
                           breakpoints = {{line = 9}}})
    req('configurationDone')
    req('stackTrace', {threadId = 2}, 'stopped')
    req('evaluate', {expression = 'word', frameId = 1}, 'stopped')
    -- frame 1 is the module, 2 is yield(), 3 is the waiting function
    req('stackTrace', {threadId = 3}, 'stopped')
    for frame = 2, 3 do
        req('evaluate', {expression = 'inside', frameId = frame}, 'stopped')
    end
    req('disconnect', nil, 'stopped')
    mod.poll()
    drain_outbound()
    coroutine.resume(coroutine.create(module_fn))
    local values = {}
    for _, m in ipairs(drain_outbound()) do
        if m.command == 'evaluate' then values[#values + 1] = m.body.result end
    end
    check(values[1] == '"module value"', "reads a module's globals")
    check(values[2] == 'nil' and values[3] == '"waits"',
          'reads a local of a waiting coroutine')
    clear_inbound()

    -- objects in and outside the list that the game keeps for their type
    local units = {}
    local unit_list = new_game_list(units)
    local unit_type = {get_vector = function() return unit_list end}
    local part_fields = {nickname = 'Urist', friend = false}
    local part = new_object(part_fields, nil, function(_, k, v) part_fields[k] = v end)
    names_env.dead = new_object({name = part, age = 40}, {_type = unit_type}, function() end)
    names_env.alive = new_object({name = part, friend = names_env.dead},
                                 {_type = unit_type})
    names_env.old_job = new_object({}, {_type = df.job})
    names_env.job = new_object({}, {_type = df.job})
    names_env.old_projectile_link = new_object({}, {_type = df.proj_list_link})
    names_env.old_projectile = new_object({}, {_type = projectile_type})
    names_env.projectile = new_object({}, {_type = projectile_type})
    names_env.part = part
    -- false stands for nil
    local function new_link(item, next_link, link_type)
        return new_object({item = item, next = next_link},
                          {name = 'link', _type = link_type or df.job_list_link})
    end
    df.global.world.projectiles.all = new_link(false, new_link(names_env.projectile, false,
        df.proj_list_link), df.proj_list_link)
    df.global.world.jobs.list = new_link(false, new_link(names_env.job, false))
    local function look(name)
        local _, answer = run_names(12, {evaluate(name)})
        return answer.body.variablesReference > 0,
               answer.body.result:find("not in the game's list", 1, true) ~= nil
    end
    -- the values inside an object, by name
    local function inside(...)
        local requests = {...}
        local answers = table.pack(run_names(12, requests))
        local found = {}
        -- the first value is what the script returned
        for _, v in ipairs(answers[#requests + 1].body.variables) do found[v.name] = v end
        return found
    end
    local can, warned = look('alive')
    check(can and warned, 'an empty list has no living objects')
    units[1] = names_env.alive
    can, warned = look('alive')
    check(can and not warned, 'an object in the list has no warning')
    can, warned = look('dead')
    check(can and warned, 'an object outside the list has a warning and can be expanded')
    can, warned = look('part')
    check(can and not warned, 'a part has no list to be in')
    for _, name in ipairs{'job', 'projectile'} do
        can, warned = look(name)
        check(can and not warned, 'a ' .. name .. ' in the list has no warning')
        can, warned = look('old_' .. name)
        check(can and warned, 'a ' .. name .. ' outside the list has a warning')
    end
    can, warned = look('old_projectile_link')
    check(can and warned, 'and so has a link')
    -- the Variables pane looks again in each pause, also if it finds all objects
    names_env.old_job, names_env.old_projectile, names_env.old_projectile_link = nil, nil, nil
    local function job_in_pane()
        local _, globals_scope = run_names(12, {{'variables', {variablesReference = 3}}})
        for _, v in ipairs(globals_scope.body.variables) do
            if v.name == 'job' then return v.value end
        end
    end
    local shown, job_list = job_in_pane(), df.global.world.jobs.list
    df.global.world.jobs.list = new_link(false, false)
    check(not shown:find('not in the') and job_in_pane():find('not in the'),
          'a job that the game deleted between two pauses gets a warning')
    df.global.world.jobs.list = job_list
    local in_alive = inside(evaluate('alive'), {'variables', {variablesReference = 4}})
    check(not in_alive.friend.value:find('not in the', 1, true),
          'an object read from a listed one is not looked up')

    -- writing to an object outside the list, or to a part of it, is refused
    local refused, refused_part
    res, _, refused, _, refused_part = run_names(12, {
        evaluate('dead'), set(4, 'age', '1'), {'variables', {variablesReference = 4}},
        set(5, 'nickname', '"x"')})
    check(not refused.success and refused.message:find('writing') ~= nil,
          'an object outside the list cannot be edited')
    check(not refused_part.success and refused_part.message:find('writing') ~= nil,
          'and neither can a part of it')

    -- a part can be edited only if it was reached from an object in the game
    names_env.game = df.global
    df.global.part = part
    for expression, can_edit in pairs{['alive.name'] = true, ['game.part'] = true,
                                      ['dead.name'] = false, part = false} do
        part_fields.nickname = 'Urist'
        local _, _, edit = run_names(12, {
            evaluate(expression), set(4, 'nickname', '"' .. expression .. '"')})
        check(edit.success == can_edit and
              (part_fields.nickname == expression) == can_edit,
              expression .. (can_edit and ' can' or ' cannot') .. ' be edited')
    end
    local in_game = inside(evaluate('game'), {'variables', {variablesReference = 4}})
    local _, _, _, part_edit = run_names(12, {
        evaluate('game'), {'variables', {variablesReference = 4}},
        set(in_game.part.variablesReference, 'nickname', '"expanded"')})
    check(part_edit.success and part_fields.nickname == 'expanded',
          'a part opened by expanding df.global can be edited')
    part_fields.nickname = 'Urist'

    -- memory that cannot be read
    names_env.fresh = new_object({age = 1})
    names_env.free_it = function() problems[names_env.fresh] = {[SELF] = 'gone'} end
    local after = inside(evaluate('fresh'), evaluate('free_it()'),
                         {'variables', {variablesReference = 4}})
    check(not after.age and after['...'].value:find('gone') ~= nil,
          'an object that was freed after it was shown is not read')
    names_env.gone = new_object({age = 1})
    problems[names_env.gone] = {[SELF] = 'gone'}
    local _, gone = run_names(12, {evaluate('gone')})
    check(gone.body.variablesReference == 0 and gone.body.result == '<some_type> (gone)',
          'an object that cannot be read shows why')
    names_env.half = new_object({age = 1, name = 'x', body = part}, {_type = kept_type})
    kept[2] = names_env.half
    problems[names_env.half] = {name = 'bad name'}
    local in_half = inside(evaluate('half'), {'variables', {variablesReference = 4}})
    check(in_half.name.value == '(bad name)' and in_half.age.value == '1' and
          in_half.body.variablesReference > 0, 'a bad field does not hide the others')
    local bad_edit
    res, _, bad_edit = run_names(12, {evaluate('half'), set(4, 'name', '"y"')})
    check(bad_edit.success == false and bad_edit.message:find('bad name') ~= nil,
          'a field that cannot be read cannot be edited')

    -- an editor evaluates the name under the mouse
    names_env.holder = {half = names_env.half, items = new_object(
        {[0] = names_env.half, part}, {_kind = 'container', _enum = {FIRST = 0, [0] = 'FIRST'}})}
    problems[names_env.holder.items] = {[1] = 'bad item'}
    names_env.one = 1
    for expression, message in pairs{
            ['half.name'] = 'bad name', ['holder.half.name'] = 'bad name',
            ['holder.items[1]'] = 'bad item', ['holder.items[1.0]'] = 'bad item',
            ['holder.items[one]'] = 'bad item',
            ['holder.items[1].x'] = 'bad item', ['holder.items.FIRST.name'] = 'bad name',
            [' gone.age '] = 'gone'} do
        local _, answer = run_names(12, {evaluate(expression)})
        check(answer.success == false and answer.message == message,
              expression .. ' is not read')
    end
    local _, fine = run_names(12, {evaluate('half.body.nickname')})
    check(fine.body and fine.body.result == '"Urist"', 'a good name is read')
    _, fine = run_names(12, {evaluate('half.age + 1')})
    check(fine.body and fine.body.result == '2', 'other expressions still run')

    -- any other expression is checked while it runs
    local many_items = {}
    for i = 0, 9 do many_items[i] = names_env.alive end
    df.global.units = new_object(many_items, {_kind = 'container'})
    names_env.api, names_env.api_get = api_function, api_get
    names_env.safecall = safecall
    names_env.words = new_object({[0] = 1, 2}, {_kind = 'container'})
    -- its metatable keeps the debugger from looking inside for arguments
    names_env.blocks = setmetatable({}, {__index = function() return names_env.words end,
                                         __len = function() return 1 end})
    names_env.position = new_object({x = 1, y = 2})
    names_env.with_pointer = new_object({x = 1, target = names_env.position})
    names_env.with_method = new_object({run = function() return 'ran' end}, {_type = kept_type})
    names_env.gone_field = function() return names_env.gone.age end
    names_env.paused_reader = coroutine.create(function()
        coroutine.yield()
        return names_env.gone.age
    end)
    coroutine.resume(names_env.paused_reader)
    names_env.wrapped_reader = coroutine.wrap(names_env.gone_field)
    names_env.wrapped_words = coroutine.wrap(function() return names_env.words end)
    names_env.event, event_meta.__metatable = dfhack.event.new(), names_env.words
    for _, case in ipairs{
            {'#gone', 'gone'}, {'tostring(gone)', 'gone'}, {'pairs(gone)(gone)', 'gone'},
            {'-(half.name)', 'bad name'}, {'half["na" .. "me"]', 'bad name'},
            {'({half})[1].name', 'bad name'}, {'gone_field()', 'gone'},
            {'(function() for _ in pairs(half) do end end)()', 'bad name'},
            {'(function() for _ in pairs(holder.items) do end end)()', 'bad item'},
            {'(function() for _ in ipairs(holder.items) do end end)()', 'bad item'},
            {'table.concat({}, half.name)', 'bad name'},
            {'coroutine.wrap(gone_field)()', 'gone'}, {'wrapped_reader()', 'gone'},
            {'select(2, coroutine.resume(paused_reader))', 'gone', true},
            {'select(2, coroutine.resume(coroutine.create(gone_field)))', 'gone', true},
            {'select(2, pcall(gone_field))', 'gone', true},
            {'half.age, coroutine.yield()', 'cannot yield here'},
            {'api(gone)', 'gone'}, {'api({gone})', 'gone'},
            {'api(dead)', 'deleted'}, {'api(dead.name)', 'deleted'},
            {'api(with_pointer)', 'deleted'}, {'api(1, dead)', 'deleted'},
            {'api(alive)', 'number expected'}, {'api(alive.friend)', 'number expected'},
            {'api(position)', 'number expected'}, {'api(words)', 'deleted'},
            {'api(api_get(blocks))', 'number expected'},
            {'api(safecall(function() return words end, print))', 'deleted'},
            {'api(wrapped_words())', 'deleted'},
            {'api(event.item)', 'deleted'},
            {'(function() for item in pairs(event) do api(item) end end)()', 'deleted'},
            {'api(({pcall(api_get, blocks)})[2])', 'number expected'},
            {'(function() df.delete(alive) end)()', 'nil', true},
            {'(function() df.delete(alive) api(alive) end)()', 'deleted'},
            {'(function() df.delete(alive) api(game.units[3]) end)()', 'deleted'},
            {'api(game.units[3])', 'number expected'},
            {'df.delete(position)', 'deleted'},
            {'dead.age', '40', true}, {'#game.units', '10', true},
            {'with_method.run', 'deleted'},
            {'(function() alive.name.friend = dead end)()', 'deleted'},
            {'(function() alive.name.friend = {dead} end)()', 'deleted'},
            {'(function() alive.name.friend = position end)()', 'deleted'},
            {'error(gone)', 'tostring failed'}, {'nil', 'nil', true}, {'false', 'false', true},
            {'df.isnull(dead)', 'nil', true},
            {'(function() part.nickname = "x" end)()', 'deleted'},
            {'(function() alive.name.nickname = "x" end)()', 'nil', true},
            {'(function() for _, o in ipairs{gone} do return 1 end end)()', '1', true},
            {'type(gone)', '"userdata"', true}, {'rawequal(gone, gone)', 'true', true}} do
        local expression, wanted, works = table.unpack(case)
        local _, answer = run_names(12, {evaluate(expression)})
        local text = answer.message or answer.body.result
        check(answer.success == (works or false) and text:find(wanted, 1, true) and
              not text:find('CRASH'), expression .. ' gives ' .. wanted ..
              ' (got ' .. text .. ')')
    end
    df.new = copy_object
    local _, copied = run_names(12, {evaluate(
        '(function() df.new(position) df.delete(position) end)()')})
    df.new = old_new
    check(copied.message and copied.message:find('deleted') ~= nil,
          'df.new(object) does not make the object itself one of the game')

    names_env.end_session = function() conn.connected = false end
    local _, endless = run_names(12, {evaluate(
        '(function() end_session() for i = 1, 1000000 do end end)()')})
    conn.connected = true
    check(endless.message == 'the debug session ended', 'a long expression ends with the session')

    -- DFHack's own hook, which is not a Lua function
    local get_hook = debug.gethook
    names_env.old = coroutine.create(print)
    debug.gethook = function(co)
        if co == names_env.old and not get_hook(co) then return 'external hook', '', 16384 end
        return get_hook(co)
    end
    local _, status = run_names(12, {evaluate('coroutine.status(old)')})
    debug.gethook = get_hook
    check(status.body and status.body.result == '"suspended"' and not get_hook(names_env.old),
          'a coroutine with a hook of DFHack can be used')

    local evaluated_in, line_hook
    names_env.new_coroutine = function()
        evaluated_in = coroutine.create(function() coroutine.yield() end)
        coroutine.resume(evaluated_in)
        names_env.checking = debug.gethook(evaluated_in)
    end
    on_forget = function() line_hook = debug.gethook(evaluated_in) end
    run_names(12, {evaluate('new_coroutine()')})
    on_forget = function() end
    check(names_env.checking and line_hook and line_hook ~= names_env.checking,
          'a coroutine that outlives the expression gets its line hook back')

    -- an expression can make an object after the readable memory was listed
    names_env.late = new_object({age = 3})
    problems[names_env.late] = {[SELF] = 'not listed yet'}
    on_forget = function() problems[names_env.late] = nil end
    local _, late = run_names(12, {evaluate('late.age + 0')})
    on_forget = function() end
    check(late.body and late.body.result == '3', 'the readable memory is listed again')
    -- an edit can make one too: {new=true} in a pointer field
    do
        local is_listed
        local read_problem = debugger_read_problem
        function _G.debugger_read_problem(...)
            is_listed = true
            return read_problem(...)
        end
        on_forget = function() is_listed, problems[names_env.late] = false, nil end
        local pointer = {friend = 0}
        names_env.with_pointer = new_object(pointer, {_type = kept_type}, function(_, k)
            pointer[k] = names_env.late
            problems[names_env.late] = is_listed and {[SELF] = 'not listed'} or nil
        end)
        kept[#kept + 1] = names_env.with_pointer
        local _, _, edited = run_names(12, {
            evaluate('with_pointer'), set(4, 'friend', '{new=true}')})
        _G.debugger_read_problem = read_problem
        on_forget = function() end
        check(edited.body and edited.body.variablesReference > 0,
              'an object that an edit made can be opened')
    end
    local forgets = 0
    on_forget = function() forgets = forgets + 1 end
    run_names(12, {evaluate('1 + 1')})
    on_forget = function() end
    check(forgets == 1, 'and also after each expression')
    on_forget = function() problems[names_env.alive] = {[SELF] = 'gone'} end
    local _, deleted = run_names(12, {evaluate('(function() df.delete(alive) return alive.age end)()')})
    on_forget = function() end
    problems[names_env.alive] = nil
    check(deleted.message == 'gone', 'and after df.delete')

    -- api_get() takes an object out of the game's list, as dfhack.job.removeJob() does
    names_env.units, names_env.get_part = units, copy_object
    debug.setuservalue(names_env.alive, new_object({words = names_env.words}))
    names_env.other = new_object({age = 1}, {_type = unit_type})
    -- api_get(removing(...)) takes the first unit out of the list. With true it raises
    -- an error after that, and with true or false it reads the unit before that.
    function names_env.removing(fails)
        return setmetatable({}, {
            __len = function() return 1 end,
            __index = function() return fails ~= nil and names_env.alive.name end,
            __newindex = function()
                local _ = fails ~= nil and names_env.alive.name
                units[1] = names_env.other
                if fails then api_function('failed') end    -- raises the error itself
            end,
        })
    end
    for expression, wanted in pairs{
            ['local name = alive.name api_get(units, 1) api(alive)'] = 'deleted',
            ['local _, problem = safecall(api_get, function() ' ..
                 'return select(2, pcall(api, alive)) end, removing(true)) error(problem)'] = 'deleted',
            ['api_get(units, 1) api(other)'] = 'number expected',
            ['local name = alive.name api_get(units, 1) api(name)'] = 'deleted',
            ['local name = alive.name api_get(units, 2) api(name)'] = 'number expected',
            ['api(get_part(alive))'] = 'number expected',
            ['local part = get_part(alive) api_get(units, 1) api(part)'] = 'deleted',
            ['pcall(api_get, removing(true)) api(alive)'] = 'deleted',
            ['safecall(api_get, type, removing(true)) api(alive)'] = 'deleted',
            ['load(function() api_get(removing(true)) end) api(alive)'] = 'deleted',
            ['coroutine.resume(coroutine.create(function() api_get(removing(true)) end)) ' ..
                 'api(alive)'] = 'deleted',
            ['setmetatable({}, {__gc = function() units[1] = other end}) local _ = alive.name ' ..
                 'collectgarbage() api(alive)'] = 'deleted',
            ['api_get(removing(false)) api(alive)'] = 'deleted',
            ['local first = game.units[0] api_get(removing()) api(first)'] = 'deleted',
            ['api_get(units, 1) return alive.age'] = 'gone'} do
        units[1], units[2] = names_env.alive, names_env.other
        on_forget = function()
            if wanted == 'gone' then problems[names_env.alive] = {[SELF] = 'gone'} end
        end
        local _, removed = run_names(12, {evaluate('(function() ' .. expression .. ' end)()')})
        on_forget = function() end
        problems[names_env.alive] = nil
        check(removed.message and removed.message:find(wanted) ~= nil,
              expression .. ' gives ' .. wanted .. ' (got ' .. tostring(removed.message) .. ')')
    end

    -- a loop over a long list must not search the whole list for each item, also not
    -- backwards or after df.delete()
    local forward, backward = {}, {}
    -- all types of items are in one list
    local other_type = {get_vector = unit_type.get_vector}
    for i = 1, 100 do
        units[i] = new_object({age = i}, {_type = i % 10 == 0 and other_type or unit_type})
        forward[i - 1], backward[100 - i] = units[i], units[i]
    end
    df.global.forward = new_object(forward, {_kind = 'container'})
    df.global.backward = new_object(backward, {_kind = 'container'})
    names_env.read_all = function(list)
        for _, u in ipairs(list) do pcall(api_function, u) end
        return 1
    end
    for _, expression in ipairs{'read_all(game.forward)', 'read_all(game.backward)',
            '(function() df.delete(game.forward[0]) return read_all(game.forward) end)()'} do
        compared = 0
        local _, loop = run_names(12, {evaluate(expression)})
        check(loop.success and compared > 100 and compared < 1000,
              expression .. ' does not search the whole list for each item: ' .. compared)
    end
    for i = 100, 1, -1 do units[i] = nil end
    units[1], df.global.forward, df.global.backward = names_env.alive, nil, nil

    names_env.giving = function(object)     -- api_get(giving(object)) returns the object
        return setmetatable({}, {__index = function() return object end,
                                 __len = function() return 1 end})
    end

    -- jobs are in a linked list, so looking for one walks all of it
    local walks = 0
    local old_jobs = df.global.world.jobs
    df.global.world.jobs = setmetatable({}, {__index = function(_, key)
        walks = walks + 1
        return old_jobs[key]
    end})
    names_env.get_name, names_env.has_name = dfhack.units.getName, dfhack.units.hasName
    names_env.first_link = old_jobs.list.next
    local function walks_of(expression)
        walks = 0
        local _, answer = run_names(12, {
            evaluate('(function() for _ = 1, 50 do ' .. expression .. ' end end)()')})
        check(answer.success, expression .. ' works (got ' .. tostring(answer.message) .. ')')
        return walks
    end
    check(walks_of('get_name(1) has_name(1) type(job) local _ = first_link.item') == 1,
          'a function that only looks, and type(), do not start a new search')
    df.new = make_new
    check(walks_of('df.new(giving(first_link))') == 0, 'a new object is not searched for')
    df.new = old_new
    -- links that are not in the list: each one shows that the next one is in the game
    for _ = 1, 20 do df.global.chain = new_link(false, df.global.chain or false) end
    local read_chain = 'local l = game.chain while l.next do l = l.next end '
    local more_walks = walks_of(read_chain .. 'api_get(blocks) local _ = l.item') -
                       walks_of(read_chain)
    check(more_walks <= 100, 'one search is enough to check a chain again: ' .. more_walks)
    df.global.chain = nil
    df.global.world.jobs = old_jobs

    -- links of the job list stay in the game when the link before them is removed
    local third = new_link(false, false)
    local second = new_link(false, third)
    local head_fields = {item = false, next = second}
    local old_list = old_jobs.list
    old_jobs.list = new_object(head_fields, {name = 'link', _type = df.job_list_link})
    names_env.remove_link = setmetatable({}, {
        __len = function() return 1 end, __index = function() end,
        __newindex = function() head_fields.next = third end})
    names_env.added = new_link(false, second)
    df.global.add_link = new_object({}, nil, function(_, _, _) head_fields.next = names_env.added end)
    for expression, wanted in pairs{
            ['local a = game.world.jobs.list.next local b = a.next api_get(remove_link) api(b)'] =
                'number expected',
            ['local a = game.world.jobs.list.next api_get(remove_link) api(a)'] = 'deleted',
            -- a write can add a link, and then looking for it needs a new search
            ['local _ = game.world.jobs.list.next.item game.add_link.n = 1 api(added)'] =
                'number expected'} do
        head_fields.next = second
        local _, link = run_names(12, {evaluate('(function() ' .. expression .. ' end)()')})
        check(link.message:find(wanted) ~= nil,
              expression .. ' gives ' .. wanted .. ' (got ' .. link.message .. ')')
    end
    old_jobs.list, df.global.add_link = old_list, nil

    -- a part can be deleted while the object that has it stays
    local refs = {}
    local ref_type = {is_instance = function(_, v) return refs[v] ~= nil end}
    df.general_ref = ref_type
    for i = 1, 3 do refs[i] = new_object({words = names_env.words}) refs[refs[i]] = i end
    local ref_items = {[0] = refs[1], refs[2], refs[3]}
    local ref_meta = {_kind = 'container', name = 'refs'}
    local ref_list = new_object(ref_items, ref_meta)
    local owner_fields = {general_refs = ref_list, words = names_env.words}
    names_env.owner = new_object(owner_fields, {_type = unit_type}, function(_, key, value)
        owner_fields[key] = value
    end)
    debug.setuservalue(names_env.owner, refs[2])
    units[2] = names_env.owner
    local function calling(f)       -- api_get(calling(f)) calls f
        return setmetatable({}, {__len = function() return 1 end, __index = function() end,
                                 __newindex = f})
    end
    local function add_refs()
        table.move(refs, 1, 3, 0, ref_items)
        problems[refs[2]] = nil
        ref_meta.length, problems[ref_list] = 3, nil
    end
    names_env.add_refs = calling(add_refs)
    names_env.break_refs = calling(function() problems[ref_list] = {[1] = 'gone'} end)
    names_env.new_ref = calling(function() end)
    debug.getmetatable(names_env.new_ref).__index = function() return refs[3] end
    ref_meta.insert = function(_, _, value) ref_items[2], ref_meta.length = value, 3 end
    names_env.scatter = calling(function() problems[refs[2]] = {[SELF] = 'scattered'} end)
    names_env.unset_ref = calling(function() owner_fields.ref = false end)
    names_env.remove_ref = function(index)
        return calling(function()
            table.move(ref_items, index + 1, 3, index)
            ref_meta.length = 2
        end)
    end
    for expression, wanted in pairs{
            ['local ref = owner.general_refs[1] api_get(remove_ref(1)) api(ref)'] = 'deleted',
            ['local ref = get_part(owner) api_get(remove_ref(1)) api(ref)'] = 'deleted',
            ['local ref = owner.general_refs[1] api_get(break_refs) api(ref)'] = 'deleted',
            -- found again at its place, which is live
            ['local ref = get_part(owner) api_get(remove_ref(1)) pcall(api, ref) ' ..
                 'api_get(add_refs) api_get(scatter) api(get_part(owner))'] = 'number expected',
            -- an object that a function gave, and that was put in another one after that
            ['local ref = api_get(new_ref) type(1) api(ref)'] = 'number expected',
            ['local ref = api_get(new_ref) rawequal(owner, "words", ref) api_get(blocks) api(ref)'] =
                'number expected',
            ['local ref = api_get(new_ref) owner.general_refs:insert("#", ref) api(ref)'] =
                'number expected',
            ['local ref = api_get(new_ref) owner.general_refs:insert("#", ref) ' ..
                 'api_get(remove_ref(2)) api(ref)'] = 'deleted',
            ['local ref = api_get(new_ref) owner.ref = ref api_get(unset_ref) api(ref)'] = 'deleted',
            ['local ref = api_get(new_ref) local _ = owner.general_refs[2] ' ..
                 'api_get(remove_ref(2)) api(ref)'] = 'deleted',
            ['local ref = get_part(owner) api_get(remove_ref(1)) pcall(api, ref) ' ..
                 'api_get(add_refs) api(get_part(owner))'] = 'number expected',
            ['local ref = owner.general_refs[1] api_get(remove_ref(0)) api(ref)'] = 'number expected',
            ['local ref = get_part(owner) api_get(remove_ref(0)) api(ref)'] = 'number expected'} do
        add_refs()
        local _, answer = run_names(12, {evaluate('(function() ' .. expression .. ' end)()')})
        check(answer.message:find(wanted) ~= nil,
              expression .. ' gives ' .. wanted .. ' (got ' .. answer.message .. ')')
    end
    df.general_ref, df.specific_ref = nil, ref_type
    owner_fields.general_refs, owner_fields.specific_refs = nil, ref_list
    add_refs()
    local _, specific = run_names(12, {evaluate(
        '(function() local ref = get_part(owner) api_get(remove_ref(1)) api(ref) end)()')})
    check(specific.message:find('deleted') ~= nil, 'a specific_ref has a place too')
    units[2], df.specific_ref = nil, nil

    -- the Variables pane knows what an expression removed, also in the same expression
    for _, requests in ipairs{
            {evaluate('alive.name'), evaluate('api_get(units, 1)')},
            {evaluate('(function() local name = alive.name api_get(units, 1) return name end)()'),
             evaluate('1')}} do
        units[1], units[2] = names_env.alive, names_env.other
        part_fields.nickname = 'Urist'
        requests[3] = set(4, 'nickname', '"x"')
        local _, _, _, edit = run_names(12, requests)
        check(not edit.success and edit.message:find('writing') ~= nil and
              part_fields.nickname == 'Urist', 'a part of a removed object cannot be edited')
    end
    units[1], units[2] = names_env.alive, nil

    -- text that looks like an index, and a new object where a deleted one was
    local _, text_index = run_names(12, {evaluate('game.units["0"]')})
    check(text_index.message:find('no field 0') ~= nil, 'the text "0" is not an index')
    names_env.reused = new_object({words = names_env.words})
    names_env.add_dead = calling(function() units[2] = names_env.dead end)
    names_env.erase = calling(function() units[1] = nil end)
    names_env.add = calling(function() units[1] = names_env.alive end)
    names_env.keeper = new_object({unit = names_env.alive, words = names_env.words})
    df.global.keeper = names_env.keeper
    for expression, wanted in pairs{
            ['local new = api_get(giving(reused)) df.delete(new) new = api_get(giving(reused)) api(new)'] =
                'number expected',
            ['local new = api_get(giving(reused)) df.delete(new) api(new)'] = 'deleted',
            ['df.delete(alive) api(api_get(giving(alive)))'] = 'deleted',
            ['df.delete(alive) api_get(erase) pcall(api, alive) api_get(add) pcall(api, alive) ' ..
             'api_get(erase) api(alive)'] = 'deleted',
            ['df.delete(alive.friend) api(alive.friend)'] = 'deleted',
            ['df.delete(alive.friend) api_get(add_dead) api(alive.friend)'] = 'number expected',
            -- a new unit at the address of the deleted one
            ['df.delete(alive) api_get(erase) pcall(api, alive) api_get(add) api(alive)'] =
                'number expected',
            -- the keeper still points to a unit that a function deleted
            ['api(game.keeper.unit)'] = 'number expected',
            ['pcall(api, alive) api_get(erase) api(game.keeper.unit)'] = 'deleted',
            ['pcall(api, alive) api_get(erase) local _ = game.keeper.unit api(alive)'] = 'deleted',
            ['pcall(api, alive) api_get(erase) pcall(api, alive) api_get(add) api(alive)'] =
                'number expected',
            ['local part = api_get(blocks) df.delete(alive) api(part)'] = 'deleted'} do
        units[1], units[2] = names_env.alive, nil
        local _, answer = run_names(12, {evaluate('(function() ' .. expression .. ' end)()')})
        check(answer.message:find(wanted) ~= nil,
              expression .. ' gives ' .. wanted .. ' (got ' .. answer.message .. ')')
    end
    units[1], units[2], df.global.keeper = names_env.alive, nil, nil
    problems[names_env.alive] = {[SELF] = 'scattered'}      -- only read from df.global
    local _, added = run_names(12, {evaluate('(function() pcall(api, alive) api_get(erase) ' ..
        'pcall(api, alive) api_get(add) return game.units[0].name ~= nil end)()')})
    problems[names_env.alive] = nil
    check(added.success, 'a new object can be read like any other (got ' ..
          tostring(added.message) .. ')')

    -- an edit can empty a list, which deletes its items
    local item_fields = {nickname = 'x', words = names_env.words}
    local item = new_object(item_fields, nil, function(_, k, v) item_fields[k] = v end)
    local items, items_meta = {[0] = item}, {_kind = 'container', length = 1}
    local box_fields = {items = new_object(items, items_meta)}
    df.global.box = new_object(box_fields, nil, function(_, k, value)
        df.assign(box_fields[k], value)     -- like DFHack
        items[0], items_meta.length = nil, 0
        if value[1] then error('bad item') end
    end)
    for _, new_items in ipairs{'{}', '{"bad"}'} do      -- the second one fails halfway
        items[0], items_meta.length = item, 1
        local _, _, _, emptied, late_edit = run_names(12, {
            evaluate('game.box'), evaluate('game.box.items[0]'),
            set(4, 'items', new_items), set(5, 'nickname', '"late"')})
        check(emptied.success == (new_items == '{}') and not late_edit.success and
              item_fields.nickname == 'x', 'an item of an emptied list cannot be edited')
    end
    df.global.box = nil

    do  -- objects without a list, which are only safe while they are at their place
        local places, held = {}, {}
        local function new_place(name)      -- its fields a, b and c hold an object, or false
            places[name] = {a = false, b = false, c = false, words = names_env.words}
            return new_object(places[name], {name = name}, function(_, key, value)
                places[name][key] = value or false
            end)
        end
        df.global.one, df.global.two, names_env.unknown = new_place('one'), new_place('two'),
            new_place('unknown')
        for _, name in ipairs{'x', 'y'} do
            held[name] = new_place(name)
            names_env['new_' .. name] = names_env.giving(held[name])
        end
        local plain = new_object({x = 1})
        local names = {CORAL = 0, GLASS = 1, [0] = 'CORAL', 'GLASS', _kind = 'enum-type'}
        local mats = {}
        df.global.mats = new_object(mats, {_kind = 'container', length = 2, _enum = names},
                                    function(_, key, value)
            local is_object = value == held.x or value == names_env.dead
            mats[names[key] or key] = is_object and value or held.x
            if not is_object then df.assign(held.x, value) end
        end)
        names_env.empty_a = calling(function() places.one.a = false end)
        names_env.taking_a = names_env.giving(held.x)
        debug.getmetatable(names_env.taking_a).__index = function()
            places.one.a = false
            return held.x
        end
        names_env.empty_c = calling(function() places.one.c = false end)
        names_env.empty_mats = calling(function() mats[1] = names_env.dead end)
        names_env.break_y = calling(function() problems[held.y] = {[SELF] = 'gone'} end)
        local function set_number(_, _, value)
            return value + 0    -- an error without a call, like that of DFHack
        end
        df.global.broken = new_object({n = 1, o = false}, nil, set_number)
        names_env.with_x = new_object({x = 1})
        debug.setuservalue(names_env.with_x, held.x)
        -- a unit that joins the game's list, and an object that stores a copy
        local unit_fields = {a = false, words = names_env.words}
        local new_unit = new_object(unit_fields, {_type = unit_type}, function(_, key, value)
            unit_fields[key] = value or false
        end)
        df.global.new_unit = new_unit
        names_env.add_unit = calling(function() units[2] = new_unit end)
        df.new = make_new
        -- lists that lose their only item, held.x, when a function writes to them
        local fill = {}
        for name, meta in pairs{erased = {erase = api_add}, resized = {resize = api_add},
                                structs = {erase = api_get},
                                bits = {erase = api_add, resize = api_add}} do
            local items = {[1] = plain}
            meta._kind = 'container'
            local item = name ~= 'bits' and {_kind = name == 'structs' and 'struct' or 'primitive'}
            meta._field = function()
                if meta.length == 0 then error('index out of bounds') end
                return item or nil
            end
            fill[#fill + 1] = function() items[0], meta.length = held.x, 1 end
            df.global[name] = new_object(items, meta, function(_, _, _)
                items[0], meta.length = nil, 0
            end)
        end
        names_env.api_add, names_env.names = api_add, {}
        names_env.gone_list = new_object({}, {_kind = 'container', erase = api_add,
                                              _field = function() return {_kind = 'primitive'} end})
        problems[names_env.gone_list] = {[SELF] = 'gone'}
        names_env.with_words = new_object({words = names_env.words})
        names_env.breaking = calling(function()
            problems[names_env.position] = {[SELF] = 'scattered'}
        end)
        for expression, wanted in pairs{
                ['local o = game.one.a df.delete(game.units[0]) api(o)'] = 'number expected',
                -- a function gives an object that was seen before
                ['tostring(with_words) api(api_get(giving(with_words)))'] = 'number expected',
                ['local x = get_part(with_x) api_get(erase) pcall(api, x) ' ..
                     'api(api_get(giving(x)))'] = 'number expected',
                -- but it may have deleted what it got
                ['api_add(breaking, position) api(position)'] = 'scattered',
                -- without a place now, although it was read from one
                ['game.one.a = position game.one.a = false api_get(blocks) api(position)'] =
                    'deleted',
                -- On a list of pointers, erase() and resize() keep the object. They are one
                -- function here, so game.bits:resize(0) makes it count as deleting again.
                ['game.bits:resize(0) local o = game.erased[0] game.erased:erase(0) ' ..
                     'api(o)'] = 'number expected',
                ['game.bits:resize(0) local o = game.resized[0] game.resized:resize(0) ' ..
                     'api(o)'] = 'number expected',
                ['game.bits:resize(0) local o = game.erased[0] game.erased:erase(0) ' ..
                     'api_get(blocks) api(o)'] = 'deleted',
                ['local o = game.structs[0] game.structs:erase() api(o)'] = 'deleted',
                ['game.bits:resize(0) error("done")'] = 'done',
                ['game.resized:resize(0) game.resized:resize(5) error("done")'] = 'done',
                ['game.erased.erase(gone_list, 0)'] = 'gone',
                -- a new object at the address of one that was copied before
                ['pcall(df.new, alive) api_get(erase) api(df.new(giving(alive)))'] =
                    'number expected',
                -- a new object is no part of another one, until a function gets it
                ['local x = df.new(new_x) df.delete(game.units[0]) ' ..
                     'pcall(api, x) api_get(blocks) api(x)'] = 'number expected',
                ['local x = df.new(new_x) pcall(api, x) df.delete(game.units[0]) api(x)'] =
                    'deleted',
                -- a unit in the list needs no other place, so x can move to it
                ['local x = game.one.b local u = x.a api_get(add_unit) u.a = x game.one.b = nil ' ..
                     'api_get(blocks) api(x)'] = 'number expected',
                ['api_get(add_unit) local x, u = game.one.b, game.new_unit x.a = u u.a = x ' ..
                     'game.one.b = nil api_get(blocks) api(x)'] = 'number expected',
                -- a new object can join the game's list
                ['local u = df.new(giving(game.new_unit)) api_get(add_unit) pcall(api, u) ' ..
                     'df.delete(game.units[0]) api(u)'] = 'number expected',
                -- it moved to another place
                ['local o = game.one.a game.two.b = o game.one.a = nil api_get(blocks) api(o)'] =
                    'number expected',
                ['local o = game.one.a game.two.b = o game.two.b = nil api_get(blocks) api(o)'] =
                    'deleted',
                -- two objects that point to each other cannot show that the other one is safe
                ['local x, y = api_get(new_x), api_get(new_y) x.a = y y.a = x ' ..
                     'df.delete(game.units[0]) api(x)'] = 'deleted',
                ['local x, y = api_get(new_x), api_get(new_y) x.a = y y.a = x game.two.b = x ' ..
                     'game.two.b = nil api_get(blocks) api(y)'] = 'deleted',
                ['local x = api_get(new_x) x.a = api_get(new_y) x.a.a = x local _ = x.a.a ' ..
                     'df.delete(game.units[0]) api(x)'] = 'deleted',
                ['local x = api_get(new_x) x.a = api_get(new_y) x.a.a = x local _ = x.a.a ' ..
                     'api_get(blocks) api(x)'] = 'number expected',
                -- a function gave it, and then it was read from its own place
                ['local x = get_part(with_x) local _ = game.one.a api_get(empty_a) api(x)'] =
                    'deleted',
                ['local x = api_get(new_x) local _ = unknown.a api(x)'] = 'number expected',
                ['local x = get_part(with_x) api_get(blocks) api(x)'] = 'number expected',
                -- another deletion does not make a deleted one unknown again
                ['local p = game.one.c api_get(empty_c) pcall(api, p) df.delete(game.units[0]) ' ..
                     'api(p)'] = 'deleted',
                -- a list with names for its indexes
                ['local x = api_get(new_x) game.mats.GLASS = x api_get(blocks) api(x)'] =
                    'number expected',
                ['local x = api_get(new_x) game.mats.GLASS = x api_get(empty_mats) api(x)'] =
                    'deleted',
                ['error(game.mats._kind)'] = 'container',   -- also a field of the enum
                ['for _ in pairs(game.mats) do end for _ in ipairs(game.mats) do end error("done")'] =
                    'done',
                ['game.mats.GLASS = {new=true} local x = api_get(new_x) api_get(blocks) api(x)'] =
                    'number expected',
                -- a variable, a name and a value are not a write
                ['local x = api_get(new_x) local y = game.one.b local k = "a" local v = x ' ..
                     'api_get(break_y) return error("done")'] = 'done',
                -- a write that failed stored nothing
                ['local x = api_get(new_x) pcall(function() game.broken.n = x end) ' ..
                     'api_get(blocks) api(x)'] = 'number expected',
                ['local x = api_get(new_x) pcall(function() game.broken.n = x end) ' ..
                     'game.broken.n = 1 api_get(blocks) api(x)'] = 'number expected',
                ['local x, assign = api_get(new_x), df.assign df.delete(x) ' ..
                     'pcall(function() game.broken.o = {} end) assign(x, {})'] = 'deleted',
                -- what the debugger knew about an object before a function gives it
                ['local x = game.one.a api(api_get(taking_a))'] = 'number expected',
                ['local x = game.one.a api_get(giving(x)) api_get(empty_a) api(x)'] = 'deleted',
                ['local o = game.one pcall(api, o) df.delete(game.units[0]) api(o)'] =
                    'number expected',
                -- a result can be a part of the first argument, but not of a later one
                ['local x = api_get(new_x, 1, alive) api_get(erase) api(x)'] = 'number expected',
                ['api_get(new_x, 1, position) df.delete(position) error("done")'] = 'deleted',
                -- a function can also give a deleted object
                ['pcall(api, alive) api_get(erase) pcall(api, alive) api(api_get(giving(alive)))'] =
                    'deleted',
                ['local u = api_get(giving(alive)) api_get(erase) api(u)'] = 'deleted',
                ['pcall(api, alive) api_get(erase) pcall(api, alive) api(df.new(giving(alive)))'] =
                    'number expected'} do
            units[1], units[2] = names_env.alive, nil
            unit_fields.a = false
            for _, f in ipairs(fill) do f() end
            places.one.a, places.one.b, places.one.c = held.x, held.y, plain
            places.two.b, places.x.a, places.y.a, places.unknown.a = false, false, new_unit, held.x
            mats[0], mats[1] = names_env.dead, names_env.dead
            local _, answer = run_names(12, {evaluate('(function() ' .. expression .. ' end)()')})
            problems[held.y], problems[names_env.position] = nil, nil
            check(answer.message:find(wanted) ~= nil,
                  expression .. ' gives ' .. wanted .. ' (got ' .. answer.message .. ')')
        end

        -- storing an object must not look at all objects before it in a long chain
        local function count_lookups(length)
            local links = {}
            for i = 1, length do
                local fields = {a = false}
                links[i] = new_object(fields, nil, function(_, key, value) fields[key] = value end)
            end
            names_env.links = links
            local old_sizeof, lookups = df.sizeof, 0
            df.sizeof = function(...) lookups = lookups + 1 return old_sizeof(...) end
            local _, answer = run_names(12, {evaluate('(function() local last = ' ..
                'df.new(giving(links[1])) for i = 2, #links do last.a = df.new(giving(links[i])) ' ..
                'last = last.a end return #links end)()')})
            df.sizeof = old_sizeof
            check(answer.success and answer.body.result == tostring(length),
                  'a chain of ' .. length .. ' new objects (got ' .. tostring(answer.message) .. ')')
            return lookups
        end
        local short, long = count_lookups(50), count_lookups(100)
        check(long < 2.5 * short, ('a chain of twice the length takes %d lookups, not %d'):format(
              long, short))
        df.new, units[1], units[2] = old_new, names_env.alive, nil

        for between, wanted in pairs{['1'] = 'number expected', ['error("no")'] = 'deleted'} do
            for _, f in ipairs(fill) do f() end
            local _, _, _, answer = run_names(12, {
                evaluate('(function() names.x = game.erased[0] game.erased:erase(0) end)()'),
                evaluate(between), evaluate('api(names.x)')})
            check(answer.message:find(wanted) ~= nil, 'after ' .. between .. ' it gives ' .. wanted ..
                  ' (got ' .. answer.message .. ')')
        end

        -- an edit can make a new object, such as {new=true} for an empty pointer
        local made_fields = {made = false}
        df.global.maker = new_object(made_fields, nil, function(_, _, value)
            if value and not made_fields.made then made_fields.made = held.x end
            if value then df.assign(made_fields.made, value) else made_fields.made = false end
        end)
        do
            local _, _, made, edit_made = run_names(12, {
                evaluate('game.maker'), set(4, 'made', '{new=true}'), set(5, 'a', '1')})
            check(made.success and edit_made.success and places.x.a == 1,
                  'an object made by an edit can be edited')
        end
        do  -- a typed write makes objects too, also at the address of a deleted one
            local made_items, made_meta = {}, {_kind = 'container', length = 0}
            made_meta.insert = function(_, _, value)
                df.assign(held.y, value)
                held.y.a = 1    -- DFHack fills the object before it is in the list
                made_items[0], made_meta.length = held.y, 1
            end
            df.global.made_items = new_object(made_items, made_meta)
            local delete = 'df.delete(game.maker.made) game.maker.made = nil '
            for _, case in ipairs{
                    {delete .. 'game.maker.made = {new=true} api(game.maker.made)', 'number expected'},
                    {'df.delete(game.maker.made) game.maker.made = {a=1}', 'deleted'},
                    {'game.made_items:insert("#", position)', 'storing it'},
                    {'pcall(api, new_y) local y = api_get(new_y) df.delete(y) ' ..
                         'game.made_items:insert("#", {new=true}) api(game.made_items[0])',
                     'number expected'}} do
                made_fields.made = held.x
                local _, answer = run_names(12, {evaluate('(function() ' .. case[1] .. ' end)()')})
                check(answer.message:find(case[2]) ~= nil,
                      case[1] .. ' gives ' .. case[2] .. ' (got ' .. answer.message .. ')')
            end
            made_fields.made = held.x
            local _, _, _, _, made_again, edit_again = run_names(12, {
                evaluate('game.maker'), evaluate('game.maker.made'),
                evaluate('(function() ' .. delete .. 'end)()'),
                set(4, 'made', '{new=true}'), set(6, 'a', '2')})
            check(made_again.success and edit_again.success and places.x.a == 2,
                  'an edit can make an object at the address of a deleted one')
        end
        for _, name in ipairs{'one', 'two', 'mats', 'maker', 'made_items', 'new_unit', 'broken', 'erased',
                               'resized', 'structs', 'bits'} do
            df.global[name] = nil
        end
    end
    check(crashes == 0, 'no test read memory that a problem forbids: ' .. crashes)

    -- while no script is paused, the game runs between two expressions
    for _, name in ipairs{'alive', 'api', 'api_get', 'blocks'} do _G[name] = names_env[name] end
    conn.connected = true
    req('initialize', {adapterID = 'harness'})
    req('attach', {})
    -- the game has no list for a block, so only the debugger knows that a function gave it
    req('evaluate', {expression = '(function() _G.kept = api_get(blocks) return api(kept) end)()'})
    mod.poll()
    req('evaluate', {expression = 'api(kept)'})
    mod.poll()
    req('evaluate', {expression = 'df.delete(alive)'})
    mod.poll()
    local answers = {}
    for _, m in ipairs(drain_outbound()) do
        if m.command == 'evaluate' then answers[#answers + 1] = m end
    end
    check(answers[1].message:find('number expected') and answers[2].message:find('deleted'),
          'forgets what was in the game while it runs')
    for _, name in ipairs{'alive', 'api', 'api_get', 'blocks', 'kept'} do _G[name] = nil end
    req('disconnect')
    mod.poll()
    drain_outbound()
    local _, at_pause = run_names(12, {evaluate('api(alive)')})
    check(at_pause.message:find('number expected') ~= nil,
          'a pause forgets it too (got ' .. at_pause.message .. ')')

    -- the debugger keeps no object after the pause
    local shown = setmetatable({}, {__mode = 'k'})
    names_env.show_new = function()
        local object = new_object({words = names_env.words})
        shown[object] = true
        return object
    end
    run_names(12, {evaluate('api_get(giving(show_new())).words')})
    collectgarbage()    -- closes the files that stand for the objects
    collectgarbage()    -- and this one frees them
    check(next(shown) == nil, 'keeps no object after the pause')

    -- another object at the same address: the first field of a structure
    names_env.first = new_object({items = names_env.words}, {name = 'other_type'})
    addresses[names_env.first] = address_of(names_env.alive)
    local _, first = run_names(12, {evaluate('alive.name and api(first)')})
    check(first.message and first.message:find('deleted') ~= nil,
          'marks belong to one type of object (got ' .. tostring(first.message) .. ')')

    -- these make an object from any address, so it may not be in the game
    names_env.made = {object = names_env.words}
    setmetatable(names_env.made, {})
    names_env.make_object = make_object
    names_env.unit_type = {_identity = 'unit identity'}
    df.reinterpret_cast = make_object
    local address_of_alive = addresses[names_env.alive]
    addresses[names_env.alive] = 8
    for expression, wanted in pairs{['unit_type, 8'] = 'bad address', ['unit_type, 16'] = 'nil',
                                    ['unit_type, alive'] = 'bad address'} do
        local _, cast = run_names(12, {evaluate('make_object(' .. expression .. ')')})
        check((cast.message or cast.body.result) == wanted,
              'a cast of ' .. expression .. ' gives ' .. wanted)
    end
    addresses[names_env.alive] = address_of_alive
    df.reinterpret_cast = nil
    for _, name in ipairs{'none', '_displace', 'reinterpret_cast'} do
        df[name] = make_object
        local _, answer = run_names(12, {evaluate('api(make_object(made, "object"))')})
        df[name] = nil
        local wanted = name == 'none' and 'number expected' or 'deleted'
        check(answer.message:find(wanted) ~= nil, 'df.' .. name .. ' gives ' .. wanted)
    end

    -- the names of an index enum, and the page of a list
    local in_items = inside(evaluate('holder.items'),
                            {'variables', {variablesReference = 4}})
    check(in_items.FIRST and in_items['1'].value == '(bad item)',
          'items are shown with the names of their indexes')

    -- lists that can only be read when the game still has them
    local scattered = new_object({[0] = 7}, {_kind = 'container'}, function() end)
    problems[scattered] = {[SELF] = 'scattered'}
    local union = new_object({list = scattered}, nil,
                             function(_, _, value) df.assign(scattered, value) end)
    unsure[union] = true
    names_env.owner = new_object({list = scattered})
    df.global.owner, df.global.union = names_env.owner, union
    -- insert() fills the lists of the new object too
    local filled_owner = names_env.owner
    df.global.owners = new_object({}, {_kind = 'container', insert = function(_, _, value)
        df.assign(filled_owner, value)
        filled_owner.list[0] = nil
    end})
    check(inside(evaluate('owner'), {'variables', {variablesReference = 4}})
          .list.variablesReference == 0, 'a scattered list is not read')
    -- a write to a list that the game still has
    local kept_part = new_object({list = scattered})
    df.global.keeper = new_object({part = kept_part}, nil, function(_, _, value)
        df.assign(kept_part, value)
        scattered[0] = value.list and kept_part.list
    end)
    df.global.named = new_object({[0] = names_env.half},
        {_kind = 'container', _enum = {FIRST = 0, [0] = 'FIRST'}}, function() end)
    problems[df.global.named] = {[0] = 'bad first'}
    local bad_part = new_object({x = 1})
    problems[bad_part] = {[SELF] = 'bad part'}
    df.global.bad_part = bad_part
    for expression, wanted in pairs{
            ['#game.owner.list'] = '1', ['#owner.list'] = 'scattered',
            ['#game.union.list'] = 'scattered', ['api(game.bad_part)'] = 'bad part',
            ['(function() game.union.list = {} end)()'] = 'scattered',
            ['(function() game.owners:insert(0, {list={}}) return 1 end)()'] = '1',
            ['(function() game.keeper.part = {list={}} return 1 end)()'] = '1',
            ['(function() game.named.FIRST = {} end)()'] = 'bad first',
            ['(function() game.named.FIRST = 1 end)()'] = 'bad first',
            ['#holder.items.FIRST'] = 'bad first'} do
        problems[names_env.holder.items][0] = 'bad first'
        local _, answer = run_names(12, {evaluate(expression)})
        local text = answer.message or answer.body.result
        check(text == wanted, expression .. ' gives ' .. wanted .. ' (got ' .. text .. ')')
    end
    df.global.bad_part, problems[names_env.holder.items][0] = nil, nil
    local in_game = inside(evaluate('game'), {'variables', {variablesReference = 4}})
    local function in_global(name)
        return inside(evaluate('game'), {'variables', {variablesReference = 4}},
                      {'variables', {variablesReference = in_game[name].variablesReference}})
    end
    check(in_global('owner').list.variablesReference > 0,
          'a scattered list under df.global is read')
    local in_list = inside(evaluate('game'), {'variables', {variablesReference = 4}},
        {'variables', {variablesReference = in_game.owner.variablesReference}},
        {'variables', {variablesReference =
            in_global('owner').list.variablesReference}})
    check(in_list['0'].value == '7', 'and so are its items')
    names_env.script_table = {scattered = scattered, dead = names_env.dead}
    local in_table = inside(evaluate('script_table'),
                            {'variables', {variablesReference = 4}})
    check(in_table.scattered.variablesReference == 0 and
          in_table.dead.value:find('not in the', 1, true) ~= nil,
          'a table of the script can hold deleted objects')
    check(in_global('union').list.variablesReference == 0,
          'but not inside a union that may use another field')

    -- the way out of a pause is printed once in a session
    local printed = 0
    local real_print = _G.print
    _G.print = function(s) if s:find('dfhack%-run') then printed = printed + 1 end end
    conn.connected = true
    req('initialize', {adapterID = 'harness'})
    req('attach', {})
    req('setBreakpoints', {source = {path = 'names.lua'},
                           breakpoints = {{line = 12}, {line = 13}}})
    req('configurationDone')
    req('continue', {threadId = 2}, 'stopped')
    req('disconnect', nil, 'stopped')
    mod.poll()
    coroutine.resume(coroutine.create(names_fn))
    check(printed == 1, 'how to end a pause is printed once')
    clear_inbound()
    drain_outbound()
    _G.print = real_print

    conn.connected = true
    req('initialize', {adapterID = 'harness'})
    req('attach', {})
    mod.poll()
    unloaded = true
    check(pcall(_G.print, 'printed after an unload'),
          'print still works when the plugin was unloaded during a session')
    unloaded = false
    clear_inbound()

    -- while the game runs, it may free an object before its fields are read
    conn.connected = true
    req('initialize', {adapterID = 'harness'})
    _G.unit = unit
    req('evaluate', {expression = 'unit'})
    mod.poll()
    local running = find(drain_outbound(), function(m)
        return m.command == 'evaluate' end)
    check(running.body.variablesReference == 0,
          'a game object cannot be expanded while the game runs')
end

io.write(('=== %d passed, %d failed ===\n'):format(n_pass, n_fail))
os.exit(n_fail > 0 and 1 or 0)
