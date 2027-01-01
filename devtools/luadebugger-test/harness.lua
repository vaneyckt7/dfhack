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
    local msg = json.encode(tbl)    -- first: the debugger may empty the list in here
    inbound[#inbound + 1] = {msg = msg, when = when}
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
    if unloaded then error('plugin has been unloaded') end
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
function debugger_connected()
    if unloaded then error('plugin has been unloaded') end
    return conn.connected
end
function debugger_port() return 43030 end
-- This function stands in for DFHack's own hook. That one is written in C++, and Lua
-- shows such a hook as the text 'external hook'.
local function kill_hook() end
do
    local gethook = debug.gethook
    function debug.gethook(co)
        local hook, mask, count = gethook(co or coroutine.running())
        return hook == kill_hook and 'external hook' or hook, mask, count
    end
end
function debugger_restore_hook(co)
    if unloaded then error('plugin has been unloaded') end
    debug.sethook(co, kill_hook, '', 16384)
end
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

-- each game object gets its own address, with room for the values inside it
local addresses = {}        -- object -> address
local next_address = 1000
local function address_of(object)
    if not addresses[object] then
        addresses[object] = next_address
        next_address = next_address + 1000
    end
    return addresses[object]
end
local globals = {world = {jobs = {list = {}}}}
_G.df = {
    job = {},
    global = setmetatable({}, {
        __index = function(_, k) return globals[k] end,
        __newindex = function(_, k, v) globals[k] = v end,
        __pairs = function() return next, globals end,
    }),
    new = function() return {} end,
    sizeof = function(v) return 100, address_of(v) end,
}
dfhack.with_temp_object = function(object, fn) return fn(object) end
dfhack.internal = {memscan = function(list, count, _, address)
    for i = 1, count do
        if list[i] and address_of(list[i]) == address.value then return i end
    end
end}

local function mkmodule(name)
    return setmetatable({}, {__index = _G})
end
_G.mkmodule = mkmodule

local real_require = require
local function require_stub(name)
    if name == 'json' then return json end
    if name == 'utils' then return {listpairs = ipairs} end
    return real_require(name)
end
_G.require = require_stub

-- stands for a function of DFHack that is written in C++: the debugger does not find
-- it in Lua's libraries. Given a game object, it fails with "number expected".
local api_function = os.difftime
os.difftime = nil
local api_get = table.remove    -- returns the last item of a table
table.remove = nil
local make_object = rawget      -- returns an object that it was not given itself
_G.rawget = nil
local safecall = xpcall         -- calls a Lua function, like dfhack.safecall
_G.xpcall = nil
df.delete = os.clock
os.clock = nil
local ignore = math.type        -- takes anything and gives nil
math.type = nil
df.is_instance, df.isnull, df.isvalid = ignore, ignore, ignore
local copy_object = debug.getuservalue  -- also takes anything
debug.getuservalue = nil

------------------------------------------------------------------------
-- load the debuggee
------------------------------------------------------------------------
-- in a game, a script in its own thread can be the first to load the module
mod = coroutine.wrap(assert(loadfile(DIR .. '/../../plugins/lua/luadebugger.lua')))()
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
    check(debug.gethook() == 'external hook', 'the main thread has the hook of DFHack again')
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
    check(ok and hook == 'external hook', 'kept coroutine.create gives the hook of DFHack back')
end

clear_inbound()

-- the same, but handled by poll() instead of during a pause
conn.connected = true
req('initialize', {adapterID = 'harness'})
req('evaluate', {expression = 'stop_server()'})
local plain_print = print
mod.poll()
check(debug.gethook() == 'external hook' and print == plain_print,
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
local field_names = {}      -- object -> its field names
local unsure = {}           -- unions without a tag
local SELF = {}
local function problem_of(object, key, is_live)
    local of_object = problems[object] or {}
    local problem = of_object[SELF] or key ~= nil and of_object[key] or nil
    if problem == 'scattered' and is_live then problem = nil end
    return problem
end
function _G.debugger_read_problem(object, key, is_live)
    return problem_of(object, key, is_live), (is_live and not unsure[object]) or false
end
function _G.debugger_cast_problem(type_identity, address)
    if type_identity == 'unit identity' and address == 8 then return 'bad address' end
end
function _G.debugger_field_names(object)
    if not field_names[object] then error('cannot list') end
    return field_names[object]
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
        if problem_of(o, nil, true) then error('CRASH: read the object') end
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
        k = k and k + 1 or 0
        if problem_of(o, k, true) then error('CRASH: read ' .. k) end
        if values[k] ~= nil then return k, values[k] end
    end
    debug.setmetatable(o, {
        __metatable = meta.name or 'some_type',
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
            if k == '_enum' or k == '_kind' then return nil end
            if meta._enum and type(k) == 'string' then k = meta._enum[k] end
            local problem = problem_of(o, k, true)
            if problem then error('CRASH: read ' .. tostring(k)) end
            if values[k] == nil then error('no field ' .. tostring(k)) end
            return values[k]
        end,
        __newindex = set_value,
    })
    return o
end

-- the game's list for one type of object
local kept_list = {_field = function(self) return self end}
local kept_type = {get_vector = function() return kept_list end}

-- Acts like a game object: keeps only 16 bits of a number and refuses unknown
-- fields.
local fields = {name = 'Urist', age = 40, nickname = 'caf\x82'}
local unit = new_object(fields, {_type = kept_type}, function(_, k, v)
    if fields[k] == nil then error('no field ' .. tostring(k)) end
    fields[k] = k == 'age' and v % 65536 or v
end)
kept_list[1] = unit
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
    local unit_list = {_field = function(self) return self end}
    local unit_type = {get_vector = function() return unit_list end}
    local part_fields = {nickname = 'Urist'}
    local part = new_object(part_fields, nil, function(_, k, v) part_fields[k] = v end)
    names_env.dead = new_object({name = part, age = 40}, {_type = unit_type})
    names_env.alive = new_object({name = part, friend = names_env.dead},
                                 {_type = unit_type})
    names_env.old_job = new_object({}, {_type = df.job})
    names_env.job = new_object({}, {_type = df.job})
    names_env.part = part
    df.global.world.jobs.list[1] = names_env.job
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
    unit_list[1] = names_env.alive
    can, warned = look('alive')
    check(can and not warned, 'an object in the list has no warning')
    can, warned = look('dead')
    check(can and warned, 'an object outside the list has a warning and can be expanded')
    can, warned = look('part')
    check(can and not warned, 'a part has no list to be in')
    can, warned = look('job')
    check(can and not warned, 'a job in the list has no warning')
    can, warned = look('old_job')
    check(can and warned, 'a job outside the list has a warning')
    local in_alive = inside(evaluate('alive'), {'variables', {variablesReference = 4}})
    check(not in_alive.friend.value:find('not in the', 1, true),
          'an object read from a listed one is not looked up')

    -- writing to an object outside the list, or to a part of it, is refused
    local refused, refused_part
    res, _, refused, _, refused_part = run_names(12, {
        evaluate('dead'), set(4, 'age', '1'), {'variables', {variablesReference = 4}},
        set(5, 'nickname', '"x"')})
    check(not refused.success and refused.message:find('damage') ~= nil,
          'an object outside the list cannot be edited')
    check(not refused_part.success and refused_part.message:find('damage') ~= nil,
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
    kept_list[2] = names_env.half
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
            {'api(({pcall(api_get, blocks)})[2])', 'number expected'},
            {'(function() df.delete(alive) end)()', 'nil', true},
            {'(function() df.delete(alive) api(alive) end)()', 'deleted'},
            {'api(game.units[3])', 'number expected'},
            {'df.delete(position)', 'deleted'},
            {'dead.age', '40', true}, {'#game.units', '10', true},
            {'with_method.run', 'deleted'},
            {'(function() alive.name.friend = dead end)()', 'deleted'},
            {'(function() alive.name.friend = {dead} end)()', 'deleted'},
            {'(function() alive.name.friend = position end)()', 'nil', true},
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
    local old_new = df.new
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
    check(status.body and status.body.result == '"suspended"' and get_hook(names_env.old) == 'external hook',
          'a coroutine keeps the hook of DFHack')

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

    -- another object at the same address: the first field of a structure
    names_env.first = new_object({items = names_env.words}, {name = 'other_type'})
    addresses[names_env.first] = address_of(names_env.alive)
    local _, first = run_names(12, {evaluate('pcall(api, alive) and 1 or api(first)')})
    check(first.message and first.message:find('deleted') ~= nil,
          'marks belong to one type of object')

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
    local scattered = new_object({[0] = 7}, {_kind = 'container'})
    problems[scattered] = {[SELF] = 'scattered'}
    local union = new_object({list = scattered})
    unsure[union] = true
    names_env.owner = new_object({list = scattered})
    df.global.owner, df.global.union = names_env.owner, union
    check(inside(evaluate('owner'), {'variables', {variablesReference = 4}})
          .list.variablesReference == 0, 'a scattered list is not read')
    local bad_part = new_object({x = 1})
    problems[bad_part] = {[SELF] = 'bad part'}
    df.global.bad_part = bad_part
    for expression, wanted in pairs{
            ['#game.owner.list'] = '1', ['#owner.list'] = 'scattered',
            ['#game.union.list'] = 'scattered', ['api(game.bad_part)'] = 'bad part',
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
    local function run_lines()     -- enough for the debugger to look at its client
        for _ = 1, 200 do
            local _ = 1
        end
    end
    run_lines()
    check(debug.gethook() == nil and _G.print == real_print,
          'no hook and no replaced function is left after an unload')
    unloaded = false
    clear_inbound()

    conn.connected = true
    req('initialize', {adapterID = 'harness'})
    mod.poll()
    conn.connected = false
    local main_thread, hook, main_hook = coroutine.running(), nil, nil
    coroutine.resume(coroutine.create(function()
        run_lines()
        hook, main_hook = debug.gethook(), debug.gethook(main_thread)
    end))
    check(hook == 'external hook' and main_hook == 'external hook',
          'the session ends when the client leaves while a script keeps running')
    clear_inbound()

    conn.connected = true
    req('initialize', {adapterID = 'harness'})
    mod.poll()
    local line_hook, main = debug.gethook(), coroutine.running()
    local function hooks_after_force(count)
        debug.sethook(main, kill_hook, '', count)
        local script_hook
        coroutine.resume(coroutine.create(function()
            run_lines()
            script_hook = debug.gethook()
        end))
        return script_hook, debug.gethook(main)
    end
    local script_hook, main_hook = hooks_after_force(1)
    check(script_hook == 'external hook' and main_hook == 'external hook',
          'kill-lua force reaches a script in its own thread')
    script_hook, main_hook = hooks_after_force(16384)
    check(script_hook == line_hook and main_hook == 'external hook',
          'a kill that is done takes no hook away')
    mod.poll()
    check(debug.gethook() == line_hook, 'breakpoints work again after kill-lua force')

    -- a script that starts short coroutines: the kill has to reach the script itself
    local outer_hook
    local waiting = coroutine.create(function() coroutine.yield() end)
    coroutine.resume(waiting)
    coroutine.resume(coroutine.create(function()
        local _ = 1
        debug.sethook(main, kill_hook, '', 1)
        coroutine.wrap(run_lines)()
        outer_hook = debug.gethook()
    end))
    check(outer_hook == 'external hook', 'kill-lua force reaches a script that waits for its coroutine')
    check(debug.gethook(waiting) == line_hook, 'a coroutine that does not run keeps its breakpoints')
    mod.poll()
    mod.poll()
    coroutine.resume(coroutine.create(function()
        local _ = 1
        debug.sethook(main, kill_hook, '', 1)
        run_lines()
        dfhack.run_script('other')
        outer_hook = debug.gethook()
    end))
    check(outer_hook == 'external hook', 'a script that runs other scripts does not lose the kill')
    mod.poll()
    mod.poll()
    local _, count
    coroutine.resume(coroutine.create(function()
        debug.sethook(main, kill_hook, '', 1)
        debug.sethook(kill_hook, '', 16384)    -- what the hook does once it has run here
        coroutine.wrap(run_lines)()
        _, _, count = debug.gethook()
    end))
    check(count == 16384, 'a script that has the kill hook keeps its count')
    mod.poll()
    mod.poll()
    check(debug.gethook() == line_hook, 'breakpoints work again after a kill in another thread')

    local function profiler_hook() end
    debug.sethook(profiler_hook, 'cr', 1)    -- the count of kill-lua force
    mod.poll()
    check(debug.gethook() == profiler_hook, 'a hook of the profiler is kept')
    coroutine.resume(coroutine.create(function()
        script_hook = debug.gethook()
    end))
    check(script_hook == line_hook, 'breakpoints work in a script while the profiler runs')
    debug.sethook()
    mod.poll()
    check(debug.gethook() == line_hook, 'breakpoints work again after the profiler stops')

    -- kill-lua force while a typed expression runs: the main thread gets the error
    _G.force = function()
        debug.sethook(main, function()
            debug.sethook(main, kill_hook, '', 16384)
            error('interrupted!', 0)
        end, 'crl', 1)
    end
    drain_outbound()
    req('evaluate', {expression = 'force()'})
    mod.poll()
    local killed = find(drain_outbound(), function(m) return m.command == 'evaluate' end)
    check(killed and not killed.success and killed.message == 'interrupted!',
          'kill-lua force during an expression is its answer')
    mod.poll()
    check(debug.gethook() == line_hook, 'breakpoints work after a kill during an expression')

    -- a kill waits for the expression, whose checks must go on
    local check_hook, hook_after
    for what, f in pairs{
            ['starts a coroutine'] = function() coroutine.wrap(type)(1) end,
            ['looks at the main thread'] = function() coroutine.status(main) end,
            ['runs a script on the main thread'] = function()
                local running = coroutine.running
                coroutine.running = function() return main end
                dfhack.run_script('other')
                coroutine.running = running
            end} do
        for _, is_killed in ipairs{false, true} do
            _G.force = coroutine.wrap(function()
                check_hook = debug.gethook()
                if is_killed then debug.sethook(main, kill_hook, '', 1) end
                f()
                hook_after = debug.gethook()
            end)
            req('evaluate', {expression = 'force()'})
            mod.poll()
            local answer = find(drain_outbound(), function(m) return m.command == 'evaluate' end)
            local case = ' if the expression ' .. what .. (is_killed and ' after a kill' or '')
            check(answer and answer.success, 'there is an answer' .. case)
            check((debug.gethook(main) == 'external hook') == is_killed, 'a kill is kept' .. case)
            check(check_hook and hook_after == check_hook, 'the checks go on' .. case)
            mod.poll()
        end
    end
    conn.connected = false
    mod.poll()
    clear_inbound()

    -- __tostring can run a coroutine, which has its own hook
    conn.connected = true
    req('initialize', {adapterID = 'harness'})
    mod.poll()
    drain_outbound()
    _G.with_coroutine = setmetatable({}, {__tostring = function()
        coroutine.wrap(run_lines)()
        return 'with coroutine'
    end})
    debug.sethook()     -- the script below must answer all of these, not this thread
    req('evaluate', {expression = 'with_coroutine'})
    req('evaluate', {expression = '12'})
    req('disconnect')
    coroutine.resume(coroutine.create(run_lines))
    local results = {}
    for _, m in ipairs(drain_outbound()) do
        if m.command == 'evaluate' then results[#results + 1] = m.body.result end
    end
    check(results[1] == 'with coroutine' and results[2] == '12',
          'requests are answered in order if __tostring runs a coroutine')
    conn.connected = false
    mod.poll()
    clear_inbound()

    -- the size of the frames decides at which line of the hook the stack is full
    local sessions_left = 0
    for locals = 120, 160 do
        conn.connected = true
        req('initialize', {adapterID = 'harness'})
        mod.poll()
        coroutine.resume(coroutine.create(assert(load(
            'local function f()' .. (' local _ = 1'):rep(locals) ..
            '\n return 1 + f() end return f()'))))
        conn.connected = false
        mod.poll()
        if _G.print ~= real_print then sessions_left = sessions_left + 1 end
        clear_inbound()
    end
    check(sessions_left == 0, 'a session can end after a script with endless recursion')
    drain_outbound()

    -- endless recursion through C functions has its own, much lower limit
    conn.connected = true
    req('initialize', {adapterID = 'harness'})
    mod.poll()
    coroutine.resume(coroutine.create(function()
        local t = setmetatable({}, {__index = function(t, k)
            return t[k]
        end})
        return t.x
    end))
    check(type(debug.gethook()) == 'function', 'breakpoints work after an endless __index')

    -- a pause can run out of C calls too. The script yields, so a pause that is left still has frames
    req('setBreakpoints', {source = {path = '/x/deep.lua'}, breakpoints = {{line = 2}}})
    mod.poll()
    local deep = assert(load('local function f(n) if n == 0 then\n' ..
                             'coroutine.yield() end\n pcall(f, n - 1) end f(...)', '@/x/deep.lua'))
    local still_paused, ended = {}, {}
    for depth = 150, 205 do
        coroutine.resume(coroutine.create(deep), depth)
        if _G.print == real_print then ended[#ended + 1] = depth end
        drain_outbound()
        req('stackTrace', {})
        mod.poll()
        local trace = find(drain_outbound(), function(m) return m.command == 'stackTrace' end)
        if #trace.body.stackFrames > 0 then still_paused[#still_paused + 1] = depth end
    end
    check(#ended == 0, 'a pause that runs out of stack does not end the session: ' .. table.concat(ended, ' '))
    check(#still_paused == 0, 'no pause is left after it ran out of stack: ' .. table.concat(still_paused, ' '))
    conn.connected = false
    mod.poll()
    check(_G.print == real_print, 'a session can end after an endless __index')
    clear_inbound()

    -- kill-lua can stop poll() at any step; the session must still be able to end
    local stuck, lost, broken = {}, {}, {}
    for step = 1, 2500 do
        _G.script = coroutine.create(function()
            coroutine.yield()
            return debug.gethook()
        end)
        debug.sethook(_G.script, kill_hook, '', 16384)    -- as each script in DFHack has
        coroutine.resume(_G.script)
        conn.connected = true
        req('initialize', {adapterID = 'harness'})
        mod.poll()
        local line_hook, mask = debug.gethook()
        if _G.print == real_print or mask ~= 'l' then stuck[#stuck + 1] = 'no start ' .. step end
        req('evaluate', {expression = 'coroutine.status(script)'})
        req('disconnect')    -- the kill can also stop the end of the session
        pcall(function()
            debug.sethook(function()
                debug.sethook(kill_hook, '', 16384)
                error('interrupted!', 0)
            end, '', step)
            mod.poll()
            debug.sethook(kill_hook, '', 16384)
        end)
        mod.poll()
        local ran, hook = coroutine.resume(_G.script)
        if not ran or hook ~= 'external hook' and hook ~= line_hook then broken[#broken + 1] = step end
        if not find(drain_outbound(), function(m)
            return m.command == 'evaluate' or m.event == 'output' and m.body.output:find('poll error')
        end) then lost[#lost + 1] = step end
        conn.connected = false
        mod.poll()
        if _G.print ~= real_print then stuck[#stuck + 1] = step end
        clear_inbound()
    end
    check(#stuck == 0, 'a session can end after a kill at any step of poll: ' .. #stuck .. ' ' .. tostring(stuck[1]))
    check(#broken == 0, 'a script runs on after a kill in poll: ' .. #broken .. ' ' .. tostring(broken[1]))
    check(#lost == 0, 'a kill in poll never loses a request silently: ' .. #lost .. ' ' .. tostring(lost[1]))

    -- `luadebugger stop` while `kill-lua force` stops its Lua code once or twice. The plugin calls
    -- poll() up to three times, until no error leaves it.
    for _, gap in ipairs{math.huge, 1, 7, 20} do
        local not_ended, bare, landed, step = {}, {}, true, 0
        while landed do
            step, landed = step + 1, false
            local events, tries = 0, {}
            for i = 1, 3 do
                tries[i] = coroutine.create(function()
                    conn.connected = false    -- not earlier: the line hook of this thread would see it
                    debug.sethook(function()
                        events = events + 1
                        if events ~= step and events ~= step + gap then return end
                        landed = true
                        error('interrupted!', 0)
                    end, '', 1)
                    mod.poll(i > 1)
                end)
            end
            conn.connected = true
            req('initialize', {adapterID = 'harness'})
            mod.poll()
            local waiting = {}
            for i = 1, 3 do
                waiting[i] = coroutine.create(function() coroutine.yield() end)
                coroutine.resume(waiting[i])
            end
            for i = 1, 3 do
                if coroutine.resume(tries[i]) then break end
            end
            if _G.print ~= real_print then not_ended[#not_ended + 1] = step end
            for _, co in ipairs(waiting) do
                if debug.gethook(co) ~= 'external hook' then bare[#bare + 1] = step end
            end
            debug.sethook(kill_hook, '', 16384)
            clear_inbound()
            -- what is left of this session must not reach the next one
            conn.connected = true
            req('initialize', {adapterID = 'harness'})
            req('threads')
            mod.poll()
            local threads = find(drain_outbound(), function(m) return m.command == 'threads' end)
            if _G.print == real_print or #threads.body.threads ~= 1 then
                not_ended[#not_ended + 1] = 'next ' .. step
            end
            conn.connected = false
            mod.poll()
            clear_inbound()
        end
        local kills = (' (kills %s steps apart, %d steps): '):format(gap, step)
        check(step > 200 and #not_ended == 0, 'stop ends the session after kill-lua' .. kills ..
              table.concat(not_ended, ' '))
        check(#bare == 0, 'a waiting coroutine gets the hook of DFHack back' .. kills .. table.concat(bare, ' '))
    end

    -- a console catches the error of a killed script and runs on
    conn.connected = true
    req('initialize', {adapterID = 'harness'})
    mod.poll()
    local console = coroutine.create(function()
        coroutine.yield()
        debug.sethook(kill_hook, '', 16384)
        coroutine.yield()
    end)
    coroutine.resume(console)
    coroutine.resume(console)
    local profiled, profiler = coroutine.create(function() coroutine.yield() end), function() end
    coroutine.resume(profiled)
    debug.sethook(profiled, profiler, 'c')
    debug.sethook(kill_hook, '', 16384)
    mod.poll()
    check(debug.gethook(profiled) == profiler, 'a profiler keeps its hook after a kill')
    check(type(debug.gethook(console)) == 'function', 'breakpoints work in a console that runs on after a kill')
    conn.connected = false
    mod.poll()
    clear_inbound()
    drain_outbound()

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
