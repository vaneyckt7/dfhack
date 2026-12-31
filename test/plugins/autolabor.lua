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

local function with_star(unit, fn)
    local nickname = dfhack.units.getVisibleName(unit).nickname
    dfhack.with_finalize(function() dfhack.units.setNickname(unit, nickname) end, function()
        dfhack.units.setNickname(unit, 'test*')
        fn()
    end)
end

local function get_idle_adult_civilian()
    for _, unit in ipairs(dfhack.units.getCitizens(true)) do
        if dfhack.units.isAdult(unit) and #unit.burrows == 0 and not unit.job.current_job and
            #unit.specific_refs == 0 and not df.profession.attrs[unit.profession].military and
            not dfhack.units.getMiscTrait(unit, df.misc_trait_type.Migrant)
        then
            return unit
        end
    end
    qerror('no idle adult civilian in this fort')
end

local function with_modern_mode(fn)
    -- back to the default mode while still enabled: a switch while disabled leaves the engine off
    dfhack.with_finalize(function() dfhack.run_command_silent('autolabor', 'mode', 'legacy') end, function()
        dfhack.run_command_silent('autolabor', 'mode', 'modern')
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

function test.legacy_keeps_and_counts_labors_of_starred_unit()
    local unit = get_idle_adult_civilian()
    with_star(unit, function()
        for labor in ipairs(unit.status.labors) do
            unit.status.labors[labor] = labor == df.unit_labor.MINE
        end
        dfhack.run_command_silent('autolabor', 'enable')
        dfhack.run_command_silent('autolabor', 'MINE', '1', '1')
        run_cycle()
        for labor, enabled in ipairs(unit.status.labors) do
            expect.eq(labor == df.unit_labor.MINE, enabled, df.unit_labor[labor])
        end
        for _, other in ipairs(dfhack.units.getCitizens(true)) do
            if other ~= unit and #other.burrows == 0 then
                expect.false_(other.status.labors.MINE, 'unit ' .. other.id .. ' also mines')
            end
        end
    end)
end

function test.modern_releases_starred_unit()
    dfhack.run_command_silent('autolabor', 'enable')
    with_modern_mode(function()
        run_cycle()
        local _, laborers = utils.linear_index(df.global.plotinfo.labor_info.work_details, 'auto:Laborers', 'name')
        local unit = df.unit.find(laborers.assigned_units[0])
        expect.true_(unit.flags4.only_do_assigned_jobs)
        with_star(unit, function()
            run_cycle()
            for _, detail in ipairs(df.global.plotinfo.labor_info.work_details) do
                if detail.name:startswith('auto:') then
                    expect.nil_(utils.linear_index(detail.assigned_units, unit.id), detail.name)
                end
            end
            expect.false_(unit.flags4.only_do_assigned_jobs)
        end)
    end)
end

function test.modern_releases_starred_only_miner()
    local unit = get_idle_adult_civilian()
    local icon = df.work_detail_icon_type.MINERS
    local _, miners = utils.linear_index(df.global.plotinfo.labor_info.work_details, icon, 'icon')
    dfhack.run_command_silent('autolabor', 'enable')
    local was_miner = utils.linear_index(miners.assigned_units, unit.id)
    -- the state of a save in which labormanager made the unit a miner: icon and unit id, in the format of set_int28
    utils.insert_sorted(miners.assigned_units, unit.id)
    local borrowed = ''
    for _, n in ipairs{icon, unit.id} do
        borrowed = borrowed .. string.char(n << 1 & 255 | 1, n >> 6 & 255 | 1, n >> 13 & 255 | 1, n >> 20 & 255 | 1)
    end
    dfhack.persistent.saveSiteDataString('autolabor/borrowed', borrowed)
    with_modern_mode(function()
        run_cycle()
        expect.ne(nil, utils.linear_index(miners.assigned_units, unit.id), 'no longer a miner before the star')
        with_star(unit, function()
            run_cycle()
            expect.nil_(utils.linear_index(miners.assigned_units, unit.id))
        end)
    end)
    -- labormanager released the unit; give the player's own miner back
    if was_miner then utils.insert_sorted(miners.assigned_units, unit.id) end
end
