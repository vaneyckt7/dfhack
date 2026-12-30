config.mode = 'fortress'
config.target = 'seedwatch'

local gui = require('gui')
local seedwatch = require('plugins.seedwatch')

local saved_targets = {}
do
    local watch_map = seedwatch.seedwatch_getData()
    for k, v in pairs(watch_map) do
        saved_targets[k] = v
    end
end

config.wrapper = function(test_fn)
    return dfhack.with_finalize(function()
        -- restore original targets and zero out any watch entries that the
        -- test created for previously unwatched plants (there is no API to
        -- remove a watch entry entirely)
        local watch_map = seedwatch.seedwatch_getData()
        for k in pairs(watch_map) do
            if saved_targets[k] == nil then saved_targets[k] = 0 end
        end
        for k, v in pairs(saved_targets) do
            local plant = df.global.world.raws.plants.all[k]
            if plant then
                seedwatch.seedwatch_setTarget(plant.id, v)
            end
        end
    end, test_fn)
end

-- finds a seed-bearing non-tree plant, matching the set of plant ids that
-- seedwatch manages (see plugin_load_world_data in seedwatch.cpp)
local function get_seed_plant()
    local plants = df.global.world.raws.plants.all
    for i = 0, #plants - 1 do
        local plant = plants[i]
        if plant.material_defs.type[df.plant_material_def.seed] ~= -1 and
                not plant.flags.TREE then
            return i, plant.id
        end
    end
end

local function all_targets()
    local watch_map = seedwatch.seedwatch_getData()
    return watch_map
end

function test.status()
    expect.true_(seedwatch.parse_commandline('status'))
    expect.true_(seedwatch.parse_commandline())
end

-- returns the seed count that status prints for the given plant id, or nil if it is not listed
local function get_status_count(id)
    local count
    mock.patch(seedwatch, 'print', function(line)
        local num, name = tostring(line or ''):match('^%s*(%d+)/%S+ (.+)$')
        if name == id then count = tonumber(num) end
    end, function() seedwatch.parse_commandline('status') end)
    return count
end

function test.status_lists_seedless_stock()
    seedwatch.parse_commandline('all', '17')
    -- find a watched type that status does not list, so there are no seeds, plants or growths of it
    local plant
    for idx in pairs(all_targets()) do
        plant = df.global.world.raws.plants.all[idx]
        if not get_status_count(plant.id) then break end
        plant = nil
    end
    if not plant then return end

    for _, other_id in ipairs{'PLANT', 'PLANT_GROWTH'} do
        local item = (other_id == 'PLANT' and df.item_plantst or df.item_plant_growthst):new()
        item.mat_type = plant.material_defs.type[df.plant_material_def.basic_mat]
        item.mat_index = plant.index
        local vec = df.global.world.items.other[other_id]
        vec:insert('#', item)
        dfhack.with_finalize(function()
            vec:erase(#vec - 1)
            item:delete()
        end, function()
            expect.eq(0, get_status_count(plant.id), other_id)
            for _, flag in ipairs{'trader', 'hostile', 'rotten', 'removed', 'garbage_collect'} do
                item.flags[flag] = true
                expect.nil_(get_status_count(plant.id), other_id .. ' with flag ' .. flag)
                item.flags[flag] = false
            end
            item.mat_type = 0
            expect.nil_(get_status_count(plant.id), other_id .. ' not made of plant material')
        end)
    end
end

function test.help()
    expect.false_(seedwatch.parse_commandline('help'))
    expect.false_(seedwatch.parse_commandline('-h'))
end

function test.set_all_targets()
    expect.true_(seedwatch.parse_commandline('all', '50'))
    local targets = all_targets()
    local count = 0
    for _ in pairs(targets) do count = count + 1 end
    expect.gt(count, 0)
    for _, v in pairs(targets) do
        expect.eq(50, v)
    end
end

function test.clear()
    expect.true_(seedwatch.parse_commandline('clear'))
    for _, v in pairs(all_targets()) do
        expect.eq(0, v)
    end
end

function test.set_single_plant()
    local idx, id = get_seed_plant()
    if not idx then return end
    expect.true_(seedwatch.parse_commandline(id, '17'))
    expect.eq(17, all_targets()[idx])
end

function test.target_floored()
    local idx, id = get_seed_plant()
    if not idx then return end
    expect.true_(seedwatch.parse_commandline(id, '9.9'))
    expect.eq(9, all_targets()[idx])
end

function test.unknown_plant()
    local idx = get_seed_plant()
    -- the C++ layer prints an error message but the command does not fail
    expect.true_(seedwatch.parse_commandline(
        'THIS_PLANT_DOES_NOT_EXIST', '5'))
    if idx then
        expect.ne(5, all_targets()[idx])
    end
end

function test.negative_target()
    local _, id = get_seed_plant()
    if not id then return end
    expect.error_match('non%-negative integer', function()
        seedwatch.parse_commandline(id, '-5') end)
end

function test.missing_target()
    expect.false_(seedwatch.parse_commandline('all'))
end

function test.manual_plant_ban_is_kept()
    local idx, id = get_seed_plant()
    local unit = dfhack.units.getCitizens(true)[1]
    if not idx or not unit then return end

    local defs = df.global.world.raws.plants.all[idx].material_defs
    local PLANT = {df.item_type.PLANT, -1, defs.type.basic_mat, defs.idx.basic_mat}
    local SEEDS = {df.item_type.SEEDS, -1, defs.type.seed, defs.idx.seed}
    local LOW_TARGET, HIGH_TARGET = 1, 1000000

    local function is_banned(item)
        return dfhack.kitchen.findExclusion({Cook=true}, table.unpack(item)) >= 0
    end
    local function set_ban(item, banned)
        local set = banned and dfhack.kitchen.addExclusion or dfhack.kitchen.removeExclusion
        set({Cook=true}, table.unpack(item))
    end
    local function expect_after_cycle(target, plant_banned, seeds_banned, comment)
        seedwatch.seedwatch_setTarget(id, target)
        -- enabling the plugin runs a cycle
        seedwatch.setEnabled(false)
        seedwatch.setEnabled(true)
        expect.eq(plant_banned, is_banned(PLANT), comment .. ': plant')
        expect.eq(seeds_banned, is_banned(SEEDS), comment .. ': seeds')
    end

    -- watch only the tested plant, so seedwatch bans no others; this also lifts seedwatch's own bans before they are saved below
    seedwatch.seedwatch_setTarget('all', 0)
    local was_enabled = seedwatch.isEnabled()
    local plant_was_banned, seeds_were_banned = is_banned(PLANT), is_banned(SEEDS)
    local created = {}
    dfhack.with_finalize(function()
        for _, item in ipairs(created) do dfhack.items.remove(item) end
        set_ban(PLANT, plant_was_banned)
        set_ban(SEEDS, seeds_were_banned)
        seedwatch.setEnabled(was_enabled)
    end, function()
        for _ = 1, 30 do
            for _, item in ipairs(dfhack.items.createItem(unit, table.unpack(SEEDS))) do
                table.insert(created, item)
            end
        end
        set_ban(PLANT, false)
        set_ban(SEEDS, false)

        expect_after_cycle(HIGH_TARGET, true, true, 'too few seeds')
        expect_after_cycle(LOW_TARGET, false, false, 'enough seeds again')

        set_ban(PLANT, true)
        expect_after_cycle(LOW_TARGET, true, false, 'plant banned by player after seedwatch allowed it')
        set_ban(PLANT, false)

        expect_after_cycle(HIGH_TARGET, true, true, 'too few seeds again')
        seedwatch.seedwatch_setTarget(id, 0)
        expect.false_(is_banned(PLANT), 'taken off the watch list: ban by seedwatch is lifted')

        set_ban(PLANT, true)
        expect_after_cycle(LOW_TARGET, true, false, 'plant banned by player')
        expect_after_cycle(HIGH_TARGET, true, true, 'plant banned by player, too few seeds')
        expect_after_cycle(LOW_TARGET, true, false, 'plant banned by player, enough seeds again')

        -- seedwatch did not ban a plant that was already banned when it was added to the watch list
        set_ban(SEEDS, true)
        seedwatch.seedwatch_setTarget(id, 0)
        expect_after_cycle(LOW_TARGET, true, false, 'both banned before being watched')
    end)
end

function test.kitchen_overlay_toggle()
    -- without targets, enabling seedwatch does not change the fort's cooking settings
    seedwatch.seedwatch_setTarget('all', 0)
    local was_enabled = seedwatch.isEnabled()
    dfhack.with_finalize(function() seedwatch.setEnabled(was_enabled) end, function()
        local kitchen_overlay = seedwatch.KitchenOverlay{}
        kitchen_overlay:updateLayout(gui.ViewRect{rect=gui.get_interface_rect()})
        for _, enabled in ipairs{true, false} do
            seedwatch.setEnabled(not enabled)
            kitchen_overlay:render(gui.Painter.new())
            expect.true_(kitchen_overlay:onInput{CUSTOM_CTRL_E=true})
            expect.eq(enabled, seedwatch.isEnabled())
        end
    end)
end

function test.only_ban_plants_that_can_leave_seeds()
    -- taro can only be cooked; leeks leave seeds when eaten raw, dimple cups when milled, cassava when brewed
    local plant_banned = {TARO=false, LEEK=true, MUSHROOM_CUP_DIMPLE=true, CASSAVA=true}
    local cook = {Cook=true}
    local plants = {}
    for _, plant in ipairs(df.global.world.raws.plants.all) do
        if plant_banned[plant.id] ~= nil then
            local defs = plant.material_defs
            plants[plant.id] = {
                {df.item_type.PLANT, -1, defs.type.basic_mat, defs.idx.basic_mat},
                {df.item_type.SEEDS, -1, defs.type.seed, defs.idx.seed},
            }
        end
    end
    local function is_banned(item)
        return dfhack.kitchen.findExclusion(cook, table.unpack(item)) >= 0
    end
    local function set_banned(item, banned)
        dfhack.kitchen[banned and 'addExclusion' or 'removeExclusion'](cook, table.unpack(item))
    end

    local was_enabled = seedwatch.isEnabled()
    local was_banned = {}
    for _, items in pairs(plants) do
        for _, item in ipairs(items) do was_banned[item] = is_banned(item) end
    end
    dfhack.with_finalize(function()
        seedwatch.setEnabled(was_enabled) -- can run a cycle, so restore the bans after it
        for item, banned in pairs(was_banned) do set_banned(item, banned) end
    end, function()
        seedwatch.setEnabled(false)
        seedwatch.parse_commandline('clear')
        for id, items in pairs(plants) do
            for _, item in ipairs(items) do set_banned(item, false) end
            seedwatch.parse_commandline(id, '1000000')
        end
        seedwatch.setEnabled(true) -- runs a cycle
        for id, items in pairs(plants) do
            expect.eq(plant_banned[id], is_banned(items[1]), id)
            expect.true_(is_banned(items[2]), id .. ' seeds')
        end
    end)
end
