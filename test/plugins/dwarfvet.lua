config.mode = 'fortress'
config.target = 'dwarfvet'

local function status_output()
    local output, status = dfhack.run_command_silent('dwarfvet', 'status')
    expect.eq(CR_OK, status)
    return output
end

function test.status_reports_state_and_patients()
    dfhack.run_command_silent('disable', 'dwarfvet')
    local output = status_output()
    expect.str_find('dwarfvet is not running', output)
    expect.str_find('The following animals are receiving treatment:', output)

    dfhack.run_command_silent('enable', 'dwarfvet')
    output = status_output()
    expect.str_find('dwarfvet is running', output)
    dfhack.run_command_silent('disable', 'dwarfvet')
end

function test.bare_command_is_status()
    local output, status = dfhack.run_command_silent('dwarfvet')
    expect.eq(CR_OK, status)
    expect.str_find('dwarfvet is ', output)
end

function test.unknown_command_is_wrong_usage()
    local _, status = dfhack.run_command_silent('dwarfvet', 'bogus')
    expect.eq(CR_WRONG_USAGE, status)
end

function test.now_runs_checkup()
    -- checkup scans hospital zones and animal patients; safe on any fort
    dfhack.run_command_silent('enable', 'dwarfvet')
    return dfhack.with_finalize(function()
        dfhack.run_command_silent('disable', 'dwarfvet')
    end, function()
        local _, status = dfhack.run_command_silent('dwarfvet', 'now')
        expect.eq(CR_OK, status)
    end)
end

function test.stays_off_in_adventure_mode()
    dfhack.run_command_silent('enable', 'dwarfvet')
    -- an adventurer standing in this fort; reloading a plugin loads its site data again
    mock.patch({
        {df.global, 'gametype', df.game_type.ADVENTURE_MAIN},
        {df.global, 'gamemode', df.game_mode.ADVENTURE},
        {df.global.world.units, 'adv_unit', df.global.world.units.active[0]},
    }, function()
        expect.true_(dfhack.isSiteLoaded())
        dfhack.run_command_silent('reload', 'dwarfvet')
        expect.str_find('dwarfvet:%s+off', dfhack.run_command_silent('enable'))
    end)
    -- the fort keeps its own setting
    dfhack.run_command_silent('reload', 'dwarfvet')
    expect.str_find('dwarfvet is running', status_output())
    dfhack.run_command_silent('disable', 'dwarfvet')
end
