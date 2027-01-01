config.target = 'core'

local repeatUtil = require('repeat-util')

local NAME = 'test-repeat-util'

config.wrapper = function(test_fn)
    dfhack.with_finalize(function() repeatUtil.cancel(NAME) end, test_fn)
end

function test.world_unload_cancels_timers()
    local func = mock.func()
    -- keep the repeats of the running game out of this
    mock.patch(repeatUtil, 'repeating', {}, function()
        repeatUtil.scheduleEvery(NAME, 1, 'frames', func)
        dfhack.onStateChange.repeatUtilStateChange(SC_WORLD_UNLOADED)
        expect.false_(repeatUtil.isScheduled(NAME))
    end)
    delay(3)
    expect.eq(1, func.call_count)
end

function test.repeats_until_canceled()
    local func = mock.func()
    repeatUtil.scheduleEvery(NAME, 1, 'frames', func)
    delay_until(function() return func.call_count >= 3 end)
    expect.true_(repeatUtil.cancel(NAME))
    local call_count = func.call_count
    delay(3)
    expect.eq(call_count, func.call_count)
end

function test.func_cancels_itself()
    local func = mock.observe_func(function() repeatUtil.cancel(NAME) end)
    repeatUtil.scheduleEvery(NAME, 1, 'frames', func)
    expect.false_(repeatUtil.isScheduled(NAME))
    delay(3)
    expect.eq(1, func.call_count)
end

function test.func_replaces_itself()
    local new_func = mock.func()
    repeatUtil.scheduleEvery(NAME, 1, 'frames', function()
        repeatUtil.scheduleEvery(NAME, 1, 'frames', new_func)
    end)
    repeatUtil.cancel(NAME)
    delay(3)
    expect.eq(1, new_func.call_count)
end

function test.refused_timer()
    local func = mock.func()
    expect.error_match('Invalid timeout', function() repeatUtil.scheduleEvery(NAME, 0, 'frames', func) end)
    expect.error_match('invalid option', function() repeatUtil.scheduleEvery(NAME, 1, 'weeks', func) end)
    expect.false_(repeatUtil.isScheduled(NAME))
    expect.eq(0, func.call_count)
end

function test.func_error_stops_repeating()
    local func = mock.observe_func(function() error('oops') end)
    expect.error_match('oops', function() repeatUtil.scheduleEvery(NAME, 1, 'frames', func) end)
    expect.false_(repeatUtil.isScheduled(NAME))
    delay(3)
    expect.eq(1, func.call_count)
end

function test.func_replaces_itself_then_raises()
    expect.error_match('oops', function()
        repeatUtil.scheduleEvery(NAME, 1, 'frames', function()
            repeatUtil.scheduleEvery(NAME, 1, 'frames', function() end)
            error('oops')
        end)
    end)
    expect.true_(repeatUtil.isScheduled(NAME))
end

function test.func_runs_once_without_world()
    local func
    func = mock.observe_func(function() repeatUtil.scheduleUnlessAlreadyScheduled(NAME, 1, 'days', func) end)
    mock.patch(dfhack, 'timeout', function() end, function() repeatUtil.scheduleEvery(NAME, 1, 'days', func) end)
    expect.eq(1, func.call_count)
    expect.false_(repeatUtil.isScheduled(NAME))
end

function test.refused_name()
    local timeout = mock.func(1)
    mock.patch(dfhack, 'timeout', timeout, function()
        expect.error_match('invalid name', function() repeatUtil.scheduleEvery(nil, 1, 'frames', function() end) end)
        expect.error_match('invalid name', function() repeatUtil.scheduleEvery({}, 1, 'frames', function() end) end)
        expect.error_match('invalid name', function() repeatUtil.scheduleEvery(0/0, 1, 'frames', function() end) end)
    end)
    expect.eq(0, timeout.call_count)
end
