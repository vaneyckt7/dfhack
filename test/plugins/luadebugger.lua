config.target = {'luadebugger', 'luasocket'}

local debugger = require('plugins.luadebugger')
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
