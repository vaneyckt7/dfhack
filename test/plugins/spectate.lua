config.mode = 'fortress'
config.target = 'spectate'

require('plugins.spectate')

function test.status_shows_settings()
    local output = dfhack.run_command_silent('spectate')
    expect.true_(output:find('auto%-unpause') ~= nil
                 or output:find('follow%-seconds') ~= nil)
end

function test.set_boolean()
    dfhack.run_command_silent('spectate', 'set', 'auto-unpause', 'true')
    local output = dfhack.run_command_silent('spectate')
    expect.str_find('auto%-unpause.-true', output)
    dfhack.run_command_silent('spectate', 'set', 'auto-unpause', 'false')
    output = dfhack.run_command_silent('spectate')
    expect.str_find('auto%-unpause.-false', output)
end

function test.set_number()
    dfhack.run_command_silent('spectate', 'set', 'follow-seconds', '42')
    local output = dfhack.run_command_silent('spectate')
    expect.str_find('follow%-seconds.-42', output)
    dfhack.run_command_silent('spectate', 'set', 'follow-seconds', '10')
end

function test.set_toggle_value()
    dfhack.run_command_silent('spectate', 'set', 'auto-unpause', 'false')
    dfhack.run_command_silent('spectate', 'set', 'auto-unpause', 'toggle')
    local output = dfhack.run_command_silent('spectate')
    expect.str_find('auto%-unpause.-true', output)
end

function test.set_unknown_option()
    local output, status = dfhack.run_command_silent('spectate', 'set',
                                                   'bogus-key', '1')
    expect.true_(output:find('unknown option', 1, true) ~= nil)
end

function test.set_missing_key()
    local output, status = dfhack.run_command_silent('spectate', 'set')
    expect.true_(output:find('missing key', 1, true) ~= nil)
end

function test.unknown_command_shows_usage()
    local output, status = dfhack.run_command_silent('spectate', 'boguscmd')
    expect.true_(output:find('status', 1, true) ~= nil
                 or output:find('Usage', 1, true) ~= nil
                 or output:find('usage', 1, true) ~= nil)
end

function test.auto_unpause_keeps_announcement_settings()
    local function run(...) dfhack.run_command_silent(...) end
    local flags = df.global.d_init.announcements.flags
    local function get_flags()
        local wholes = {}
        for i, flag in ipairs(flags) do wholes[i] = flag.whole end
        return wholes
    end

    run('disable', 'spectate')
    run('spectate', 'set', 'auto-unpause', 'false')
    local original = get_flags()
    dfhack.with_finalize(
        function()
            run('disable', 'spectate')
            run('spectate', 'set', 'auto-unpause', 'false')
            for i, whole in pairs(original) do flags[i].whole = whole end
        end,
        function()
            flags[0].PAUSE = true
            local expected = get_flags()
            run('spectate', 'set', 'auto-unpause', 'true')
            expect.table_eq(expected, get_flags(), 'changed while disabled')
            run('enable', 'spectate')
            for _, flag in ipairs(flags) do
                expect.false_(flag.DO_MEGA or flag.PAUSE or flag.RECENTER)
            end
            run('disable', 'spectate')
            expect.table_eq(expected, get_flags(), 'not restored by disabling')

            run('enable', 'spectate')
            run('spectate', 'set', 'auto-unpause', 'false')
            expect.table_eq(expected, get_flags(), 'not restored by turning off auto-unpause')
            flags[0].PAUSE = false -- a change by the player
            expected = get_flags()
            run('disable', 'spectate')
            expect.table_eq(expected, get_flags(), 'change by the player reverted')
        end)
end
