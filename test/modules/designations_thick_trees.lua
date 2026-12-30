config.target = 'core'
config.mode = 'fortress'

local function get_one_tile_wide_tree()
    for _, plant in ipairs(df.global.world.plants.all) do
        local info = plant.tree_info
        if info and info.dim_x >= 3 and info.dim_y >= 3 and
            same_xyz(plant.pos, xyz2pos(dfhack.designations.getPlantDesignationTile(plant))) and
            dfhack.maps.getTileFlags(plant.pos.x - 1, plant.pos.y, plant.pos.z) and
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
    local old_trunk, old_dig = west.trunk, flags.dig

    dfhack.with_finalize(function() west.trunk, flags.dig = old_trunk, old_dig end, function()
        flags.dig = df.tile_dig_designation.Default
        west.trunk = false
        expect.false_(dfhack.designations.isPlantMarked(plant), 'tile next to the trunk')

        west.trunk = true
        expect.true_(dfhack.designations.isPlantMarked(plant))
        expect.false_(dfhack.designations.canMarkPlant(plant))
        expect.false_(dfhack.designations.markPlant(plant))

        expect.true_(dfhack.designations.unmarkPlant(plant))
        expect.eq(df.tile_dig_designation.No, flags.dig)
        expect.false_(dfhack.designations.isPlantMarked(plant))
    end)
end
