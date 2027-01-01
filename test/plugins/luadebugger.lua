config.target = {'luadebugger', 'luasocket'}

local debugger = require('plugins.luadebugger')
local json = require('json')
local luasocket = require('plugins.luasocket')

local port = 43030 -- each test uses the next one: a closed port can stay in use

local function stop_server()
    dfhack.run_command_silent('luadebugger', 'stop')
end

-- the server runs on its own threads, so wait by the clock: at a high frame rate
-- the 100 frames of delay_until can pass before the server has looked once
local function wait_until(predicate_fn)
    local deadline = dfhack.getTickCount() + 5000
    delay_until(function()
        return predicate_fn() or dfhack.getTickCount() > deadline
    end, math.huge)
    assert(predicate_fn(), 'timed out after 5 seconds')
end

local function connect()
    port = port + 1
    dfhack.run_command_silent('luadebugger', 'start', tostring(port))
    local client = luasocket.tcp:connect('127.0.0.1', port)
    wait_until(debugger.debugger_connected)
    return client
end

config.wrapper = function(test_fn)
    dfhack.with_finalize(stop_server, test_fn)
end

-- if stopping waits for the client, this test freezes the game
function test.stop_with_silent_client()
    local client = connect()
    stop_server()
    expect.false_(debugger.debugger_connected())
    client:close()
end

function test.http_request_is_refused()
    local client = connect()
    local body = '{"seq":1,"type":"request","command":"evaluate","arguments":' ..
        '{"expression":"rawset(dfhack, \'luadebugger_http_test\', true)"}}'
    client:send(('POST / HTTP/1.1\r\nContent-Length: %d\r\n\r\n%s'):format(#body, body))
    wait_until(function() return not debugger.debugger_connected() end)
    expect.nil_(rawget(dfhack, 'luadebugger_http_test'))
    client:close()
end

function test.read_problem()
    local read_problem = debugger.debugger_read_problem
    local world = df.global.world
    expect.nil_((read_problem(world)))
    expect.nil_((read_problem(world, 'units', true)))
    expect.nil_((read_problem(world.units.all)))

    dfhack.with_temp_object(df.unit:new(), function(unit)
        -- the unit can be in memory that the game got after the checks above
        debugger.forget_readable_memory()
        expect.nil_((read_problem(unit)))
        expect.nil_((read_problem(unit.name, 'first_name')))
    end)

    -- no memory is ever mapped at address 8
    local nowhere = df.reinterpret_cast(df.language_name, 8)
    expect.str_find('cannot be read', read_problem(nowhere) or '')
    expect.str_find('cannot be read', read_problem(nowhere, 'first_name') or '')
end

function test.field_names()
    -- the names must come without reading the object
    local nowhere = df.reinterpret_cast(df.coord, 8)
    expect.table_eq({'x', 'y', 'z'}, debugger.debugger_field_names(nowhere))
end

local function send(client, command, arguments)
    local body = json.encode({seq = 1, type = 'request', command = command,
                              arguments = arguments})
    client:send(('Content-Length: %d\r\n\r\n%s'):format(#body, body))
end

function test.pause_and_evaluate()
    -- made before the session, so it still has DFHack's own hook
    local old = coroutine.create(print)
    local client = connect()
    send(client, 'initialize', {adapterID = 'test'})
    send(client, 'attach', {})
    send(client, 'setBreakpoints', {source = {path = 'luadebugger_pause.lua'},
                                    breakpoints = {{line = 2}}})
    send(client, 'configurationDone', {})
    send(client, 'evaluate',
         {expression = 'rawset(dfhack, "luadebugger_test", {})'})
    wait_until(function() return rawget(dfhack, 'luadebugger_test') end)

    local values = rawget(dfhack, 'luadebugger_test')
    values.nowhere = df.reinterpret_cast(df.language_name, 8)
    values.unit = df.unit:new()
    values.old = old
    for name, expression in pairs{
            count = '#df.global.world.units.all',
            unreadable = '#dfhack.luadebugger_test.nowhere.words',
            status = 'coroutine.status(dfhack.luadebugger_test.old)',
            curried = 'dfhack.units.getReadableName(dfhack.curry(function() ' ..
                'return dfhack.luadebugger_test.unit end, 1)())',
            cast = 'df.reinterpret_cast(df.unit, 8)',
            refused = 'dfhack.units.getReadableName(dfhack.luadebugger_test.unit)'} do
        send(client, 'evaluate', {expression = ('rawset(dfhack.luadebugger_test, ' ..
            '"%s", select(2, pcall(function() return %s end)))'):format(name, expression)})
    end
    -- sent before the pause, which would otherwise never end
    send(client, 'disconnect', {})

    local script = load('local paused = true\nreturn paused\n', '@luadebugger_pause.lua')
    local finished = coroutine.wrap(script)()
    rawset(dfhack, 'luadebugger_test', nil)
    values.unit:delete()
    client:close()

    expect.true_(finished)
    -- there is no frame between the script and these lines, so it did pause
    expect.eq(#df.global.world.units.all, values.count)
    expect.str_find('cannot be read', values.unreadable or '')
    expect.str_find('cannot be read', values.cast or '')
    expect.eq('suspended', values.status)
    expect.str_find('may be deleted', values.curried or '')
    expect.str_find('may be deleted', values.refused or '')
end
