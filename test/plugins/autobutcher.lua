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

function test.maxmarked()
    local opts = parse{'maxmarked', '5'}
    expect.eq('maxmarked', opts.command)
    expect.eq(5, opts.max_marked)
    expect.eq(0, parse{'maxmarked', '0'}.max_marked)
    expect.eq(0x7fffffff, parse{'maxmarked', '4294967296'}.max_marked)
    for _,args in ipairs{{'maxmarked'}, {'maxmarked', '-1'}, {'maxmarked', 'x'}} do
        expect.error_match('non%-negative integer', function() parse(args) end)
    end
end

function test.maxmarked_limits_marks()
    local race, active, run = 0, df.global.world.units.active, dfhack.run_command_silent
    local autowatch, watched = autobutcher.autobutcher_getSettings().enable_autowatch, autobutcher.autobutcher_getWatchList()
    local max_marked = run('autobutcher', 'list_export'):match('maxmarked (%d+)') or '0'
    local already, units = 0, {}
    for _,unit in ipairs(active) do
        if dfhack.units.isActive(unit) and dfhack.units.isOwnCiv(unit) and dfhack.units.isTame(unit) and
                dfhack.units.isMarkedForSlaughter(unit) then
            already = already + 1
        end
    end
    local function count_marked_after_scan()
        run('autobutcher', 'now')
        local count = 0
        for _,unit in ipairs(units) do
            if unit.flags2.slaughter then count = count + 1 end
        end
        return count
    end
    dfhack.with_finalize(function()
        for _,unit in ipairs(units) do
            active:erase(#active - 1)
            unit:delete()
        end
        run('autobutcher', 'maxmarked', max_marked)
        autobutcher.autobutcher_removeFromWatchList(race)
        for _,w in ipairs(watched) do
            autobutcher.autobutcher_setWatchListRace(w.id, w.fk, w.mk, w.fa, w.ma, w.watched)
        end
        run('autobutcher', autowatch and 'autowatch' or 'noautowatch')
    end, function()
        run('autobutcher', 'noautowatch')
        run('autobutcher', 'unwatch', 'all')
        autobutcher.autobutcher_setWatchListRace(race, 0, 0, 0, 0, true)
        for _=1,3 do
            local unit = df.unit:new()
            unit.race = race
            unit.civ_id = df.global.plotinfo.civ_id
            unit.flags1.tame = true
            unit.training_level = df.animal_training_level.Domesticated
            unit.pos = xyz2pos(0, 0, 0)
            active:insert('#', unit)
            table.insert(units, unit)
        end
        run('autobutcher', 'maxmarked', tostring(already + 2))
        expect.str_find('\nautobutcher maxmarked '..(already + 2)..'\n', run('autobutcher', 'list_export'))
        expect.eq(2, count_marked_after_scan())
        expect.eq(2, count_marked_after_scan(), 'animals marked in an earlier scan must count')
        run('autobutcher', 'maxmarked', '0')
        expect.eq(3, count_marked_after_scan())
    end)
end

function test.list_export_keeps_races_paused()
    local race, on_watchlist = 0, {}
    for _,w in ipairs(autobutcher.autobutcher_getWatchList()) do on_watchlist[w.id] = true end
    while on_watchlist[race] do race = race + 1 end
    dfhack.with_finalize(function() autobutcher.autobutcher_removeFromWatchList(race) end, function()
        autobutcher.autobutcher_setWatchListRace(race, 1, 1, 1, 1, false)
        expect.str_find('\nautobutcher unwatch '..df.creature_raw.find(race).creature_id..'\n',
            dfhack.run_command_silent('autobutcher', 'list_export'))
    end)
end

function test.list_export_enables_or_disables_last()
    -- enabling runs a scan, so an import must have applied all settings before
    local command = autobutcher.autobutcher_getSettings().enable_autobutcher and 'enable' or 'disable'
    expect.str_find('\n'..command..' autobutcher\n$', dfhack.run_command_silent('autobutcher', 'list_export'))
end

function test.unrecognized_command()
    expect.error_match('unrecognized command', function()
        parse{'bogus'} end)
end

-- the second text box when renaming an animal sets its custom profession (#5433)
function test.custom_profession_protects()
    local race, active = 0, df.global.world.units.active
    local function count_protected()
        for _, entry in ipairs(autobutcher.autobutcher_getWatchList()) do
            if entry.id == race then return entry.ma_protected end
        end
    end
    dfhack.with_temp_object(df.unit:new(), function(unit)
        unit.race = race
        unit.civ_id = df.global.plotinfo.civ_id
        unit.flags1.tame = true
        unit.training_level = df.animal_training_level.Domesticated
        unit.pos = xyz2pos(0, 0, 0)
        autobutcher.autobutcher_setWatchListRace(race, 0, 0, 0, 0, false)
        dfhack.with_finalize(function()
            active:erase(#active - 1)
            autobutcher.autobutcher_removeFromWatchList(race)
        end, function()
            active:insert('#', unit)
            local before = count_protected()
            unit.custom_profession = 'Rex'
            expect.eq(before + 1, count_protected())
        end)
    end)
end
