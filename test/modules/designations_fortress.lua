config.target = 'core'
config.mode = 'fortress'

local function get_one_tile_wide_tree()
    for _, plant in ipairs(df.global.world.plants.all) do
        local info = plant.tree_info
        if info and info.dim_x >= 3 and info.dim_y >= 3 and
            same_xyz(plant.pos, xyz2pos(dfhack.designations.getPlantDesignationTile(plant))) and
            dfhack.maps.getTileFlags(plant.pos.x - 1, plant.pos.y, plant.pos.z) and
            (dfhack.maps.getPlantAtTile(plant.pos.x - 1, plant.pos.y, plant.pos.z) or plant) == plant and
            not dfhack.designations.isPlantMarked(plant)
        then
            return plant
        end
    end
end

-- widen the trunk by one tile to the west; getPlantDesignationTile still returns plant.pos
function test.marked_on_other_trunk_tile()
    local plant = get_one_tile_wide_tree()
    if not plant then return end

    local info = plant.tree_info
    local west = info.body[0]:_displace((info.dim_y // 2) * info.dim_x + info.dim_x // 2 - 1)
    local flags = dfhack.maps.getTileFlags(plant.pos.x - 1, plant.pos.y, plant.pos.z)
    local tiletypes = dfhack.maps.getTileBlock(plant.pos.x - 1, plant.pos.y, plant.pos.z).tiletype[(plant.pos.x - 1) % 16]
    local old_trunk, old_dig, old_tiletype = west.trunk, flags.dig, tiletypes[plant.pos.y % 16]

    dfhack.with_finalize(function()
        west.trunk, flags.dig, tiletypes[plant.pos.y % 16] = old_trunk, old_dig, old_tiletype
    end, function()
        flags.dig = df.tile_dig_designation.Default
        west.trunk = false
        expect.false_(dfhack.designations.isPlantMarked(plant), 'tile next to the trunk')

        west.trunk = true
        tiletypes[plant.pos.y % 16] = df.tiletype.TreeTrunkPillar
        expect.true_(dfhack.designations.isPlantMarked(plant))
        expect.false_(dfhack.designations.canMarkPlant(plant))
        expect.false_(dfhack.designations.markPlant(plant))

        expect.true_(dfhack.designations.unmarkPlant(plant))
        expect.eq(df.tile_dig_designation.No, flags.dig)
        expect.false_(dfhack.designations.isPlantMarked(plant))
    end)
end

local function is_trunk_tile(pos)
    local tiletype = dfhack.maps.getTileType(pos)
    local attrs = tiletype and df.tiletype.attrs[tiletype]
    return attrs and attrs.material == df.tiletype_material.TREE and attrs.shape == df.tiletype_shape.WALL
end

-- DF turns a mark into a job on the same tile
local function add_fell_job(pos)
    local job = df.job:new()
    job.job_type = df.job_type.FellTree
    job.pos:assign(pos)
    dfhack.job.linkIntoWorld(job, true)
end

-- the trunk tile on the level above the ground, in a tree that DF fells from that tile
local function get_tree_with_upper_trunk()
    for _, plant in ipairs(df.global.world.plants.all) do
        local pos = xyz2pos(plant.pos.x, plant.pos.y, plant.pos.z + 1)
        if plant.tree_info and is_trunk_tile(pos) and
            dfhack.maps.getPlantAtTile(pos) == plant and
            not dfhack.designations.isPlantMarked(plant)
        then
            return plant, pos
        end
    end
end

function test.marked_above_ground_level()
    local plant, pos = get_tree_with_upper_trunk()
    if not plant then return end

    local flags = dfhack.maps.getTileFlags(pos)
    local old_dig = flags.dig

    dfhack.with_finalize(function() flags.dig = old_dig end, function()
        flags.dig = df.tile_dig_designation.Default
        expect.true_(dfhack.designations.isPlantMarked(plant))
        expect.false_(dfhack.designations.markPlant(plant))
        expect.true_(dfhack.designations.unmarkPlant(plant))
        expect.eq(df.tile_dig_designation.No, flags.dig)
        expect.false_(dfhack.designations.isPlantMarked(plant))

        add_fell_job(pos)
        expect.true_(dfhack.designations.isPlantMarked(plant))
        expect.true_(dfhack.designations.unmarkPlant(plant))
        expect.false_(dfhack.designations.isPlantMarked(plant))
    end)
end

-- a trunk tile of `plant` where DF fells another tree, `owner`, that has grown into it
local function get_shared_trunk_tile()
    for _, plant in ipairs(df.global.world.plants.all) do
        local info = plant.tree_info
        if info and info.body_height > 1 then
            for i = 0, info.dim_x * info.dim_y - 1 do
                local pos = xyz2pos(plant.pos.x - info.dim_x // 2 + i % info.dim_x,
                    plant.pos.y - info.dim_y // 2 + i // info.dim_x, plant.pos.z + 1)
                local owner = info.body[1]:_displace(i).trunk and is_trunk_tile(pos) and dfhack.maps.getPlantAtTile(pos)
                if owner and owner ~= plant and
                    not dfhack.designations.isPlantMarked(plant) and not dfhack.designations.isPlantMarked(owner)
                then
                    return plant, owner, pos
                end
            end
        end
    end
end

function test.marked_on_shared_trunk_tile()
    local plant, owner, pos = get_shared_trunk_tile()
    if not plant then return end

    local flags = dfhack.maps.getTileFlags(pos)
    local old_dig = flags.dig

    local function expect_only_owner_marked()
        expect.false_(dfhack.designations.isPlantMarked(plant))
        expect.false_(dfhack.designations.unmarkPlant(plant))
        expect.true_(dfhack.designations.isPlantMarked(owner))
        expect.true_(dfhack.designations.unmarkPlant(owner))
        expect.false_(dfhack.designations.isPlantMarked(owner))
    end

    dfhack.with_finalize(function() flags.dig = old_dig end, function()
        flags.dig = df.tile_dig_designation.Default
        expect_only_owner_marked()
        expect.eq(df.tile_dig_designation.No, flags.dig)

        add_fell_job(pos)
        expect_only_owner_marked()
    end)
end

function test.marked_without_ground_level()
    local plant, pos = get_tree_with_upper_trunk()
    if not plant then return end

    local levels, flags = plant.tree_info.body, dfhack.maps.getTileFlags(pos)
    local old_level, old_dig = levels[0], flags.dig

    dfhack.with_finalize(function() levels[0], flags.dig = old_level, old_dig end, function()
        levels[0] = nil
        expect.false_(dfhack.designations.markPlant(plant))

        flags.dig = df.tile_dig_designation.Default
        expect.true_(dfhack.designations.unmarkPlant(plant))
        expect.eq(df.tile_dig_designation.No, flags.dig)
    end)
end

-- isPlantMarked calls getPlantAtTile, which also looks at the other trees around the tile
function test.getPlantAtTile_next_to_tree_without_levels()
    local plant = get_tree_with_upper_trunk()
    if not plant or plant.tree_info.roots_depth == 0 then return end

    local info = plant.tree_info
    local body, roots = info.body, info.roots
    local old_level, old_root_level = body[0], roots[0]

    local function expect_not_found()
        expect.ne(plant, dfhack.maps.getPlantAtTile(plant.pos.x + 1, plant.pos.y, plant.pos.z))
        expect.ne(plant, dfhack.maps.getPlantAtTile(plant.pos.x, plant.pos.y, plant.pos.z - 1))
    end

    dfhack.with_finalize(function()
        info.body, info.roots = body, roots
        body[0], roots[0] = old_level, old_root_level
    end, function()
        body[0], roots[0] = nil, nil
        expect_not_found()

        info.body, info.roots = nil, nil
        expect_not_found()
    end)
end
