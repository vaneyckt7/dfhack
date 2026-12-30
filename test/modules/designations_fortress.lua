config.target = 'core'
config.mode = 'fortress'

local designations = dfhack.designations

function test.plant_priority()
    local plant
    for _, p in ipairs(df.global.world.plants.all) do
        if designations.canMarkPlant(p) then
            plant = p
            break
        end
    end
    expect.true_(plant)
    expect.eq(0, designations.getPlantPriority(plant))

    dfhack.with_finalize(function() designations.unmarkPlant(plant) end, function()
        expect.true_(designations.markPlant(plant))
        expect.eq(4, designations.getPlantPriority(plant))
        -- a plant that is already marked keeps its priority
        expect.false_(designations.markPlant(plant, 1))
        expect.eq(4, designations.getPlantPriority(plant))

        expect.true_(designations.unmarkPlant(plant))
        expect.eq(0, designations.getPlantPriority(plant))
        -- designate the tile by hand to see that its stored priority is gone too
        local tile_flags = dfhack.maps.getTileFlags(designations.getPlantDesignationTile(plant))
        tile_flags.dig = df.tile_dig_designation.Default
        expect.eq(0, designations.getPlantPriority(plant))
        tile_flags.dig = df.tile_dig_designation.No

        expect.true_(designations.markPlant(plant, 7))
        expect.eq(7, designations.getPlantPriority(plant))
    end)

    expect.error_match('priority must be between', function() designations.markPlant(plant, 0) end)
    expect.error_match('priority must be between', function() designations.markPlant(plant, 8) end)
    expect.error_match('plant expected', function() designations.markPlant(nil) end)
end

function test.remove_construction_priority()
    local constructions = dfhack.constructions
    local No, Default = df.tile_dig_designation.No, df.tile_dig_designation.Default

    -- the test fort has no constructions, so turn the floor under a unit into one
    local pos
    for _, unit in ipairs(df.global.world.units.active) do
        local tiletype = dfhack.maps.getTileType(unit.pos)
        if tiletype and df.tiletype.attrs[tiletype].shape == df.tiletype_shape.FLOOR and
            dfhack.maps.getTileFlags(unit.pos).dig == No and
            not dfhack.buildings.findAtTile(unit.pos) and not constructions.findAtTile(unit.pos)
        then
            pos = copyall(unit.pos)
            break
        end
    end
    local block, x, y = dfhack.maps.getTileBlock(pos), pos.x % 16, pos.y % 16
    local tile_flags = dfhack.maps.getTileFlags(pos)
    local old_tiletype = block.tiletype[x][y]
    local construction = df.construction:new()
    construction.pos:assign(pos)
    constructions.insert(construction)
    block.tiletype[x][y] = df.tiletype.ConstructedFloor
    local job, priorities

    dfhack.with_finalize(function()
        if job then dfhack.job.removeJob(job) end
        if priorities then priorities[y] = 0 end
        tile_flags.dig = No
        block.tiletype[x][y] = old_tiletype
        local all_constructions = df.global.world.event.constructions
        for i, c in ipairs(all_constructions) do
            if c == construction then
                all_constructions:erase(i)
                break
            end
        end
        construction:delete()
    end, function()
        expect.true_(constructions.designateRemove(pos))
        expect.eq(Default, tile_flags.dig)
        for _, event in ipairs(block.block_events) do
            if event:getType() == df.block_square_event_type.designation_priority then
                priorities = event.priority[x]
                break
            end
        end
        expect.eq(4000, priorities[y])

        -- a tile that is already designated keeps its priority
        priorities[y] = 2000
        expect.true_(constructions.designateRemove(pos))
        expect.eq(2000, priorities[y])

        -- a priority left over from an earlier job is replaced
        tile_flags.dig = No
        expect.true_(constructions.designateRemove(pos))
        expect.eq(4000, priorities[y])

        -- a tile with a waiting removal job is left alone
        priorities[y] = 2000
        tile_flags.dig = No
        job = df.job:new()
        job.job_type = df.job_type.RemoveConstruction
        job.pos:assign(pos)
        dfhack.job.linkIntoWorld(job, true)
        expect.true_(constructions.designateRemove(pos))
        expect.eq(No, tile_flags.dig)
        expect.eq(2000, priorities[y])
    end)
end
