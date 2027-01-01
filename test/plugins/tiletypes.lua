config.mode = 'fortress'
config.target = 'tiletypes'

local tiletypes = require('plugins.tiletypes')

local function set_cursor(pos)
    df.global.cursor.x = pos.x
    df.global.cursor.y = pos.y
    df.global.cursor.z = pos.z
end

local function reset_cursor()
    df.global.cursor.x = -30000
    df.global.cursor.y = -30000
    df.global.cursor.z = -30000
end

-- options is a list of "<option> <value>" paint spec strings; each is emitted
-- as its own paint command since a paint command consumes a single
-- option/value pair
local function paint_at(pos, options)
    set_cursor(pos)
    local parts = {'tiletypes-command point', 'paint any'}
    for _, opt in ipairs(options) do
        table.insert(parts, 'paint ' .. opt)
    end
    table.insert(parts, 'run')
    return dfhack.run_command_silent(table.concat(parts, ' ; '))
end

local function tiletype_spec(tt)
    local attrs = df.tiletype.attrs[tt]
    return {
        'shape ' .. (df.tiletype_shape[attrs.shape] or 'ANY'),
        'material ' .. (df.tiletype_material[attrs.material] or 'ANY'),
        'special ' .. (df.tiletype_special[attrs.special] or 'ANY'),
        'variant ' .. (df.tiletype_variant[attrs.variant] or 'ANY'),
    }
end

local WALL_SPEC = {'shape WALL', 'material SOIL', 'special NORMAL'}

local function find_plant(want_tree)
    for _, plant in ipairs(df.global.world.plants.all) do
        if want_tree == (plant.tree_info ~= nil) and
                dfhack.maps.getTileType(plant.pos) then
            return plant
        end
    end
end

local function check_plant_survival(pos, expect_removed)
    local plant = dfhack.maps.getPlantAtTile(pos)
    if expect_removed then
        expect.nil_(plant)
    else
        expect.ne(nil, plant)
    end
end

function test.painting_away_tile_removes_plant()
    local plant = find_plant(false)
    if not plant then qerror('no shrub or sapling found on the map') end
    local pos = xyz2pos(plant.pos.x, plant.pos.y, plant.pos.z)
    local orig_tt = dfhack.maps.getTileType(pos)
    dfhack.with_finalize(function()
        paint_at(pos, tiletype_spec(orig_tt))
        reset_cursor()
    end, function()
        check_plant_survival(pos, false)
        local _, status = paint_at(pos, WALL_SPEC)
        expect.eq(CR_OK, status)
        check_plant_survival(pos, true)
    end)
end

function test.painting_compatible_tile_keeps_plant()
    local plant = find_plant(false)
    if not plant then qerror('no shrub or sapling found on the map') end
    local pos = xyz2pos(plant.pos.x, plant.pos.y, plant.pos.z)
    dfhack.with_finalize(function()
        reset_cursor()
    end, function()
        local orig_tt = dfhack.maps.getTileType(pos)
        local _, status = paint_at(pos, tiletype_spec(orig_tt))
        expect.eq(CR_OK, status)
        check_plant_survival(pos, false)
    end)
end

function test.painting_trunk_removes_tree()
    local plant = find_plant(true)
    if not plant then qerror('no grown tree found on the map') end
    local pos = xyz2pos(plant.pos.x, plant.pos.y, plant.pos.z)
    local orig_tt = dfhack.maps.getTileType(pos)
    dfhack.with_finalize(function()
        paint_at(pos, tiletype_spec(orig_tt))
        reset_cursor()
    end, function()
        check_plant_survival(pos, false)
        local _, status = paint_at(pos, WALL_SPEC)
        expect.eq(CR_OK, status)
        check_plant_survival(pos, true)
    end)
end

-- the middle of a block with nothing but open space around it
local function find_open_space()
    for _, block in ipairs(df.global.world.map.map_blocks) do
        local open = true
        for x = 6, 10 do
            for y = 6, 10 do
                open = open and block.tiletype[x][y] == df.tiletype.OpenSpace
            end
        end
        if open then return block, xyz2pos(block.map_pos.x + 8, block.map_pos.y + 8, block.map_pos.z) end
    end
end

function test.smooth_walls_connect()
    local block, pos = find_open_space()
    if not block then qerror('no open space found on the map') end
    local west, east, south = xyz2pos(pos.x-1, pos.y, pos.z), xyz2pos(pos.x+1, pos.y, pos.z), xyz2pos(pos.x, pos.y+1, pos.z)
    local SMOOTH = {shape=df.tiletype_shape.WALL, material=df.tiletype_material.STONE, special=df.tiletype_special.SMOOTH}
    local CONSTRUCTED = {shape=df.tiletype_shape.WALL, material=df.tiletype_material.CONSTRUCTION}
    local MICROCLINE = {material=df.tiletype_material.STONE, stone_material=dfhack.matinfo.find('MICROCLINE').index}
    local function check(p, expected)
        expect.eq(expected, df.tiletype[dfhack.maps.getTileType(p)])
    end
    dfhack.with_finalize(function()
        for _, p in ipairs{pos, west, east, south} do
            block.tiletype[p.x % 16][p.y % 16] = df.tiletype.OpenSpace
        end
        reset_cursor()
    end, function()
        -- the three walls are painted as one area
        set_cursor(west)
        dfhack.run_command_silent(
            'tiletypes-command filter any ; range 3 1 ; paint any ; paint all WALL STONE SMOOTH ; run ; point')
        check(west, 'StonePillar')
        check(pos, 'StoneWallSmoothLR')
        check(east, 'StonePillar')

        -- the direction of the track is not one that a smooth wall can have
        block.tiletype[south.x % 16][south.y % 16] = df.tiletype.StoneFloorTrackN
        expect.true_(tiletypes.tiletypes_setTile(south, SMOOTH))
        check(south, 'StonePillar')
        check(pos, 'StoneWallSmoothLRD')

        expect.true_(tiletypes.tiletypes_setTile(south, {shape=df.tiletype_shape.FLOOR, special=df.tiletype_special.NORMAL}))
        check(pos, 'StoneWallSmoothLR')

        -- walls can't have the direction of this brook either
        block.tiletype[south.x % 16][south.y % 16] = df.tiletype.BrookN
        expect.true_(tiletypes.tiletypes_setTile(south, CONSTRUCTED))
        check(south, 'ConstructedPillar')
        check(pos, 'StoneWallSmoothLRD')

        -- the wall stays connected to the fortification
        expect.true_(tiletypes.tiletypes_setTile(south, {shape=df.tiletype_shape.FORTIFICATION}))
        check(south, 'ConstructedFortification')
        check(pos, 'StoneWallSmoothLRD')

        -- repainting a constructed wall connects it
        block.tiletype[pos.x % 16][pos.y % 16] = df.tiletype.ConstructedPillar
        expect.true_(tiletypes.tiletypes_setTile(pos, CONSTRUCTED))
        check(pos, 'ConstructedWallLRD')

        -- buildings count once they are built
        expect.true_(tiletypes.tiletypes_setTile(east, {shape=df.tiletype_shape.FLOOR}))
        for _, btype in ipairs{'Door', 'Floodgate', 'WindowGlass', 'WindowGem'} do
            local bld = dfhack.buildings.constructBuilding{type=df.building_type[btype], pos=east}
            dfhack.with_finalize(function()
                bld.flags.exists = false -- so that it is removed at once
                dfhack.buildings.deconstruct(bld)
            end, function()
                expect.true_(tiletypes.tiletypes_setTile(pos, CONSTRUCTED))
                expect.eq('ConstructedWallLD', df.tiletype[dfhack.maps.getTileType(pos)], 'planned ' .. btype)
                bld.flags.exists = true
                expect.true_(tiletypes.tiletypes_setTile(pos, CONSTRUCTED))
                expect.eq('ConstructedWallLRD', df.tiletype[dfhack.maps.getTileType(pos)], 'built ' .. btype)
            end)
        end

        -- a fortification, new or repainted, and a changed material also connect walls that were not connected yet
        for _, p in ipairs{west, pos, east} do
            block.tiletype[p.x % 16][p.y % 16] = df.tiletype.StonePillar
        end
        expect.true_(tiletypes.tiletypes_setTile(south, {shape=df.tiletype_shape.FORTIFICATION, material=df.tiletype_material.STONE}))
        check(pos, 'StoneWallSmoothLRD')
        block.tiletype[pos.x % 16][pos.y % 16] = df.tiletype.StonePillar
        expect.true_(tiletypes.tiletypes_setTile(pos, MICROCLINE))
        check(pos, 'MineralWallSmoothLRD')
        block.tiletype[pos.x % 16][pos.y % 16] = df.tiletype.StonePillar
        expect.true_(tiletypes.tiletypes_setTile(south, {shape=df.tiletype_shape.FORTIFICATION}))
        check(pos, 'StoneWallSmoothLRD')

        -- a wall that the game curved into a hidden tile only changes if smooth walls are painted or removed
        block.tiletype[west.x % 16][west.y % 16] = df.tiletype.StoneWallSmoothRD
        expect.true_(tiletypes.tiletypes_setTile(west, {hidden=0}))
        check(west, 'StoneWallSmoothRD')
        tiletypes.tiletypes_setTile(west, {shape=df.tiletype_shape.SHRUB}) -- there are no smooth stone shrubs
        check(west, 'StoneWallSmoothRD')

        -- painting stone under ice, or under a wall that was built there, leaves the wall alone
        block.tiletype[west.x % 16][west.y % 16] = df.tiletype.FrozenWallSmoothRD
        expect.true_(tiletypes.tiletypes_setTile(west, MICROCLINE))
        check(west, 'FrozenWallSmoothRD')
        local construction = df.construction:new()
        construction.pos = west
        construction.original_tile = df.tiletype.StoneFloor1
        dfhack.constructions.insert(construction)
        dfhack.with_finalize(function()
            local constructions = df.global.world.event.constructions
            for i = #constructions-1, 0, -1 do
                if constructions[i] == construction then constructions:erase(i) end
            end
            construction:delete()
        end, function()
            block.tiletype[west.x % 16][west.y % 16] = df.tiletype.ConstructedWallRD
            expect.true_(tiletypes.tiletypes_setTile(west, MICROCLINE))
            check(west, 'ConstructedWallRD')
            expect.ne(df.tiletype.StoneFloor1, construction.original_tile)
        end)

        -- cap walls of giant mushrooms are SMOOTH too, but they stay as they are and walls don't connect to them
        block.tiletype[west.x % 16][west.y % 16] = df.tiletype.TreeCapWallThickSW
        expect.true_(tiletypes.tiletypes_setTile(pos, CONSTRUCTED))
        check(west, 'TreeCapWallThickSW')
        check(pos, 'ConstructedWallRD')
    end)
end

function test.tiletypes_needs_console()
    local _, status = dfhack.run_command_silent('tiletypes')
    expect.eq(CR_NEEDS_CONSOLE, status)
end

function test.command_help_runs()
    local _, status = dfhack.run_command_silent('tiletypes-command help')
    expect.eq(CR_OK, status)
end

function test.here_point_bad_option_is_failure()
    local _, status = dfhack.run_command_silent('tiletypes-here-point --bogus')
    expect.eq(CR_FAILURE, status)
end

local function parse(args)
    local opts = {cursor = xyz2pos(0, 0, 0)}
    tiletypes.parse_commandline(opts, args)
    return opts
end

function test.help_flag()
    expect.true_(parse({'--help'}).help)
    expect.true_(parse({'-h'}).help)
    expect.true_(parse({'help'}).help)
    expect.true_(parse({'?'}).help)
end

function test.quiet_flag()
    expect.true_(parse({'-q'}).quiet)
    expect.true_(parse({'--quiet'}).quiet)
end

function test.cursor_option()
    local opts = parse({'-c', '5,7,99'})
    expect.eq(5, opts.cursor.x)
    expect.eq(7, opts.cursor.y)
    expect.eq(99, opts.cursor.z)
end

function test.cursor_option_long_form()
    local opts = parse({'--cursor', '1,2,3'})
    expect.eq(1, opts.cursor.x)
    expect.eq(2, opts.cursor.y)
    expect.eq(3, opts.cursor.z)
end

function test.bad_cursor_errors()
    expect.error(function()
        tiletypes.parse_commandline({cursor = xyz2pos(0, 0, 0)},
            {'-c', 'not-a-coord'})
    end)
end

function test.positionals_do_not_set_flags()
    local opts = parse({'paint', 'stone', 'microcline'})
    expect.nil_(opts.help)
    expect.nil_(opts.quiet)
end

local function get_max_grass_amount(block, pos)
    local max_amount = 0
    for _, event in ipairs(block.block_events) do
        if df.block_square_event_grassst:is_instance(event) then
            max_amount = math.max(max_amount, event.amount[pos.x % 16][pos.y % 16])
        end
    end
    return max_amount
end

function test.painting_material_updates_grass_amounts()
    local plant = find_plant(false)
    if not plant then qerror('no shrub or sapling found on the map') end
    local pos = xyz2pos(plant.pos.x, plant.pos.y, plant.pos.z)
    local orig_tt = dfhack.maps.getTileType(pos)
    dfhack.with_finalize(function()
        paint_at(pos, tiletype_spec(orig_tt))
        reset_cursor()
    end, function()
        local block = dfhack.maps.getTileBlock(pos)
        local occupancy = block.occupancy[pos.x % 16][pos.y % 16]
        paint_at(pos, {'shape FLOOR', 'material SOIL', 'special NORMAL'})
        occupancy.no_grow = true
        -- gui/tiletypes paints with setTile
        tiletypes.tiletypes_setTile(pos, {material=df.tiletype_material.GRASS_LIGHT})
        expect.eq(100, get_max_grass_amount(block, pos))

        -- paints without a material leave the grass alone
        occupancy.no_grow = true
        paint_at(pos, {'hidden 0'})
        tiletypes.tiletypes_setTile(pos, {hidden=0})
        expect.true_(occupancy.no_grow)

        tiletypes.tiletypes_setTile(pos, {material=df.tiletype_material.GRASS_LIGHT})
        expect.false_(occupancy.no_grow)

        paint_at(pos, {'material SOIL'})
        expect.eq(0, get_max_grass_amount(block, pos))
    end)
end
