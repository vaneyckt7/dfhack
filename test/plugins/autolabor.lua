local utils = require('utils')

config.mode = 'fortress'
config.target = 'autolabor'

-- autolabor enabled state and labor configs persist; leave it off and
-- restore the test labor's defaults
config.wrapper = function(test_fn)
    return dfhack.with_finalize(function()
        dfhack.run_command_silent('autolabor', 'MINE', 'reset')
        dfhack.run_command_silent('autolabor', 'disable')
    end, test_fn)
end

-- the game is paused during tests, so move its frame counter past the 61 ticks between two cycles
local function run_cycle()
    df.global.world.frame_counter = df.global.world.frame_counter + 61
    delay(10)
end

local function get_miners_detail()
    local _, detail = utils.linear_index(df.global.plotinfo.labor_info.work_details, df.work_detail_icon_type.MINERS, 'icon')
    return detail
end

-- labormanager skips units that sleep, eat, drink, meet somebody or have just arrived
local function get_idle_civilian()
    local miners = get_miners_detail()
    for _, unit in ipairs(dfhack.units.getCitizens(true)) do
        if dfhack.units.isAdult(unit) and #unit.burrows == 0 and unit.military.squad_id == -1 and
            not unit.job.current_job and #unit.specific_refs == 0 and
            not dfhack.units.getMiscTrait(unit, df.misc_trait_type.Migrant) and
            not utils.linear_index(miners.assigned_units, unit.id)
        then
            return unit
        end
    end
    qerror('no suitable civilian in this fort')
end

local function with_squad_membership(units, fn)
    dfhack.with_finalize(function()
        for _, unit in ipairs(units) do unit.military.squad_id = -1 end
    end, function()
        for _, unit in ipairs(units) do unit.military.squad_id = 0 end
        fn()
    end)
end

function test.no_args_shows_help()
    local output = dfhack.run_command_silent('autolabor')
    expect.ne('', output)
end

function test.labor_command_requires_enable()
    dfhack.run_command_silent('autolabor', 'disable')
    local output = dfhack.run_command_silent('autolabor', 'MINE', 'haulers')
    expect.str_find('not enabled', output)
end

function test.set_labor_mode()
    dfhack.run_command_silent('autolabor', 'enable')
    local output = dfhack.run_command_silent('autolabor', 'MINE', 'haulers')
    expect.str_find('MINE.-haulers', output)
    output = dfhack.run_command_silent('autolabor', 'MINE', 'reset')
    expect.str_find('MINE.-minimum', output)
end

function test.unknown_labor_errors()
    dfhack.run_command_silent('autolabor', 'enable')
    local output = dfhack.run_command_silent('autolabor', 'BOGUS_LABOR',
                                             'haulers')
    expect.str_find('Could not find labor', output)
end

function test.legacy_gives_no_tool_labor_to_squad_member()
    local unit = get_idle_civilian()
    dfhack.run_command_silent('autolabor', 'enable')
    with_squad_membership({unit}, function()
        for _, args in ipairs{{'200', '200'}, {'haulers'}} do
            unit.status.labors.MINE = true
            unit.uniform.pickup_flags.update = false
            dfhack.run_command_silent('autolabor', 'MINE', table.unpack(args))
            run_cycle()
            expect.false_(unit.status.labors.MINE, args[1])
            expect.true_(unit.uniform.pickup_flags.update, args[1])
        end
        -- a labor that autolabor does not manage is left alone
        dfhack.run_command_silent('autolabor', 'MINE', 'disable')
        unit.status.labors.MINE = true
        run_cycle()
        expect.true_(unit.status.labors.MINE)
    end)
end

function test.legacy_squad_members_do_not_turn_civilian_into_miner()
    local unit = get_idle_civilian()
    local others = {}
    for _, other in ipairs(dfhack.units.getCitizens(true)) do
        if other.id ~= unit.id and other.military.squad_id == -1 then table.insert(others, other) end
    end
    -- autolabor always picks a dwarf with mining experience, and a new migrant does not count as idle
    local _, skill = utils.linear_index(unit.status.current_soul.skills, df.job_skill.MINING, 'id')
    local old_experience = skill and skill.experience
    if skill then skill.experience = 0 end
    unit.status.misc_traits:insert('#', {new=true, id=df.misc_trait_type.Migrant, value=1000})
    dfhack.run_command_silent('autolabor', 'enable')
    dfhack.with_finalize(function()
        dfhack.run_command_silent('autolabor', 'HUNT', 'reset')
        if skill then skill.experience = old_experience end
        local idx = utils.linear_index(unit.status.misc_traits, df.misc_trait_type.Migrant, 'id')
        if idx then unit.status.misc_traits:erase(idx) end
    end, function()
        with_squad_membership(others, function()
            unit.status.labors.MINE = false
            -- a fort with a butcher's shop would make the unit its hunter, and a hunter never mines
            dfhack.run_command_silent('autolabor', 'HUNT', 'disable')
            dfhack.run_command_silent('autolabor', 'MINE', '0', '200')
            run_cycle()
            expect.false_(unit.status.labors.MINE)
        end)
    end)
end

function test.modern_releases_miner_who_joins_squad()
    local unit = get_idle_civilian()
    local miners = get_miners_detail()
    local old_rating = dfhack.units.getNominalSkill(unit, df.job_skill.MINING)
    local old_had_mood = unit.flags1.had_mood
    dfhack.run_command_silent('autolabor', 'enable')
    -- make the unit the best miner of a fort in which labormanager saw mining work lately, so that it picks the unit
    local _, skill = utils.insert_sorted(unit.status.current_soul.skills, {new=true, id=df.job_skill.MINING}, 'id')
    skill.rating = 100
    -- labormanager gives a dwarf with a craft skill only craft work until it has had its strange mood
    unit.flags1.had_mood = true
    dfhack.persistent.saveSiteDataString('autolabor/engine-state', ('usage:%d,100000|'):format(df.job_skill.MINING))
    dfhack.with_finalize(function()
        skill.rating = old_rating
        unit.flags1.had_mood = old_had_mood
        dfhack.run_command_silent('labormanager', 'labor', 'MINE', 'managed')
        -- back to the default mode while still enabled: a switch while disabled leaves the engine off
        dfhack.run_command_silent('autolabor', 'mode', 'legacy')
    end, function()
        dfhack.run_command_silent('autolabor', 'mode', 'modern')
        run_cycle()
        expect.true_(utils.linear_index(miners.assigned_units, unit.id))
        with_squad_membership({unit}, function()
            run_cycle()
            expect.nil_(utils.linear_index(miners.assigned_units, unit.id))
        end)
        -- labormanager picks the unit again, the player takes it out and later adds it again: now it stays
        run_cycle()
        dfhack.run_command_silent('labormanager', 'labor', 'MINE', 'unmanaged')
        utils.erase_sorted(miners.assigned_units, unit.id)
        with_squad_membership({unit}, function()
            run_cycle()
            expect.nil_(utils.linear_index(miners.assigned_units, unit.id))
            utils.insert_sorted(miners.assigned_units, unit.id)
            dfhack.run_command_silent('labormanager', 'labor', 'MINE', 'managed')
            run_cycle()
            expect.true_(utils.linear_index(miners.assigned_units, unit.id))
            utils.erase_sorted(miners.assigned_units, unit.id)
        end)
    end)
end
