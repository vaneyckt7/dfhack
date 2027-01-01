config.mode = 'fortress'
config.target = 'pathable'

local pathable = require('plugins.pathable')

local map_edge = df.global.plotinfo.map_edge

local function set_surface_edge(pos)
    for _, axis in ipairs{'x', 'y', 'z'} do
        map_edge['surface_' .. axis]:assign{pos[axis]}
    end
end

-- a walkable surface tile on the north edge
local function find_north_edge_tile()
    for i, y in ipairs(map_edge.surface_y) do
        local pos = xyz2pos(map_edge.surface_x[i], y, map_edge.surface_z[i])
        local group = dfhack.maps.getWalkableGroup(pos)
        if y == 0 and group > 0 then return pos, group end
    end
end

function test.wagon_access_ignores_map_edge_of_earlier_calls()
    local edge_pos, group = find_north_edge_tile()
    -- in the open air, so wagons can never reach it
    local corner_pos = xyz2pos(0, 0, select(3, dfhack.maps.getTileSize()) - 1)
    local corner_block = dfhack.maps.ensureTileBlock(corner_pos)
    local old_corner_group = corner_block.walkable[0][0]
    local old_map_edge = map_edge:new()
    local depots = df.global.world.buildings.other.TRADE_DEPOT
    local depot = df.building_tradedepotst:new()
    depot.centerx, depot.centery, depot.z = pos2xyz(edge_pos)

    dfhack.with_finalize(function()
        map_edge:assign(old_map_edge)
        old_map_edge:delete()
        corner_block.walkable[0][0] = old_corner_group
        depots:erase(#depots - 1)
        depot:delete()
    end, function()
        depots:insert('#', depot)
        corner_block.walkable[0][0] = group
        for _, for_painting in ipairs{false, true} do
            set_surface_edge(edge_pos)
            expect.true_(pathable.getDepotAccessibleByWagons(for_painting))
            set_surface_edge(corner_pos)
            expect.false_(pathable.getDepotAccessibleByWagons(false), 'the only map edge tile is out of reach')
        end
    end)
end
