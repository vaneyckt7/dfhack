config.mode = 'fortress'
config.target = 'seedwatch'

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
