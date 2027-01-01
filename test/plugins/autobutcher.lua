config.mode = 'fortress'
config.target = 'autobutcher'

local autobutcher = require('plugins.autobutcher')

local function parse(args)
    -- emulate the autobutcher_options struct passed by the C++ command handler
    local opts = {races={insert=function(self, pos, v) table.insert(self, v) end}}
    autobutcher.parse_commandline(opts, args)
    return opts
end

function test.help()
    expect.true_(parse{'help'}.help)
    expect.true_(parse{'-h'}.help)
    expect.true_(parse{'--help'}.help)
end

function test.simple_commands()
    for _,cmd in ipairs{'now', 'autowatch', 'noautowatch', 'list',
                        'list_export'} do
        expect.eq(cmd, parse{cmd}.command)
    end
end

function test.watch_races()
    local opts = parse{'watch', 'CAT', 'BIRD_CROW'}
    expect.eq('watch', opts.command)
    expect.eq(2, #opts.races)
    expect.eq('CAT', opts.races[1].value)
    expect.eq('BIRD_CROW', opts.races[2].value)
end

function test.watch_all_and_new()
    expect.true_(parse{'watch', 'all'}.races_all)
    expect.true_(parse{'unwatch', 'new'}.races_new)
    expect.true_(parse{'forget', 'all'}.races_all)
end

function test.watch_requires_races()
    expect.error_match('missing list of races', function()
        parse{'watch'} end)
end

function test.target()
    local opts = parse{'target', '1', '2', '3', '4', 'CAT'}
    expect.eq('target', opts.command)
    expect.eq(1, opts.fk)
    expect.eq(2, opts.mk)
    expect.eq(3, opts.fa)
    expect.eq(4, opts.ma)
    expect.eq(1, #opts.races)
    expect.eq('CAT', opts.races[1].value)
end

function test.target_zero_allowed()
    local opts = parse{'target', '0', '0', '0', '0', 'all'}
    expect.eq(0, opts.fk)
    expect.true_(opts.races_all)
end

function test.target_rejects_bad_numbers()
    expect.error_match('non%-negative integer', function()
        parse{'target', '-1', '0', '0', '0', 'all'} end)
    expect.error_match('non%-negative integer', function()
        parse{'target', '1.5', '0', '0', '0', 'all'} end)
    expect.error_match('non%-negative integer', function()
        parse{'target', 'x', '0', '0', '0', 'all'} end)
end

function test.target_requires_all_counts()
    expect.error(function() parse{'target', '1', '2', '3'} end)
end

function test.target_requires_races()
    expect.error_match('missing list of races', function()
        parse{'target', '1', '2', '3', '4'} end)
end

-- pauses every race on the watchlist, calls fn and then restores all settings
local function with_paused_watchlist(fn)
    local settings, watchlist = autobutcher.autobutcher_getSettings(), autobutcher.autobutcher_getWatchList()
    dfhack.with_finalize(function()
        autobutcher.autobutcher_setDefaultTargetNew(settings.fk, settings.mk, settings.fa, settings.ma)
        for _,w in ipairs(watchlist) do
            autobutcher.autobutcher_setWatchListRace(w.id, w.fk, w.mk, w.fa, w.ma, w.watched)
        end
        dfhack.run_command_silent('autobutcher', settings.enable_autowatch and 'autowatch' or 'noautowatch')
    end, function()
        dfhack.run_command_silent('autobutcher', 'noautowatch')
        dfhack.run_command_silent('autobutcher', 'unwatch', 'all')
        fn()
    end)
end

function test.target_all_sets_defaults()
    with_paused_watchlist(function()
        dfhack.run_command_silent('autobutcher', 'target', '11', '12', '13', '14', 'all')
        local settings = autobutcher.autobutcher_getSettings()
        expect.table_eq({11, 12, 13, 14}, {settings.fk, settings.mk, settings.fa, settings.ma})
    end)
end

function test.slaughter_order_is_the_same_in_each_scan()
    local active, units = df.global.world.units.active, {}
    -- use a race that the fort does not have, so that no real animal is marked
    local race, used_races = 0, {}
    for _,w in ipairs(autobutcher.autobutcher_getWatchList()) do used_races[w.id] = true end
    for _,unit in ipairs(active) do used_races[unit.race] = true end
    while used_races[race] do race = race + 1 end
    local function add_unit(sex, profession, age)
        local unit = df.unit:new()
        unit.race = race
        unit.sex = sex
        unit.profession = profession
        unit.birth_year = df.global.cur_year - age
        unit.civ_id = df.global.plotinfo.civ_id
        unit.flags1.tame = true
        unit.training_level = df.animal_training_level.Domesticated
        unit.pos = xyz2pos(0, 0, 0)
        active:insert('#', unit)
        table.insert(units, unit)
    end
    with_paused_watchlist(function()
        dfhack.with_finalize(function()
            for _,unit in ipairs(units) do
                active:erase(#active - 1)
                unit:delete()
            end
            autobutcher.autobutcher_removeFromWatchList(race)
        end, function()
            for _,sex in ipairs{df.pronoun_type.she, df.pronoun_type.he} do
                for _,profession in ipairs{df.profession.CHILD, df.profession.STANDARD} do
                    for age=1,3 do add_unit(sex, profession, age) end
                end
            end
            for target=2,1,-1 do
                autobutcher.autobutcher_setWatchListRace(race, target, target, target, target, true)
                dfhack.run_command_silent('autobutcher', 'now')
                for i,unit in ipairs(units) do
                    local age = (i - 1) % 3 + 1
                    local is_kid = unit.profession == df.profession.CHILD
                    -- the youngest kids and the oldest adults go first
                    local is_excess = is_kid and age <= 3 - target or not is_kid and age > target
                    expect.eq(is_excess, unit.flags2.slaughter,
                        ('target %d, sex %d, kid %s, age %d'):format(target, unit.sex, is_kid, age))
                end
            end
        end)
    end)
end

function test.unrecognized_command()
    expect.error_match('unrecognized command', function()
        parse{'bogus'} end)
end
