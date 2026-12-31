config.target = 'core'
config.mode = 'fortress'

function test.timeout_until_name()
    local ran = false
    local function callback() ran = true end
    local id = dfhack.timeout_until(df.global.world.frame_counter + 1, callback, 'test timer')
    expect.eq(callback, dfhack.timeout_active(id))
    mock.patch(df.global, 'pause_state', false, function()
        delay_until(function() return ran end)
    end)
    expect.ne(nil, (select(6, dfhack.internal.getPerfCounters()))['test timer'])
end
