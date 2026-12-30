config.mode = 'fortress'
config.target = 'filltraffic'

local dwarfmode = require('gui.dwarfmode')
local utils = require('utils')

local function find_floor_pos()
    for _, block in ipairs(df.global.world.map.map_blocks) do
        for x = 0, 15 do
            for y = 0, 15 do
                local tt = block.tiletype[x][y]
                local shape = df.tiletype.attrs[tt].shape
                local des = block.designation[x][y]
                local occ = block.occupancy[x][y]
                if shape == df.tiletype_shape.FLOOR and not des.hidden
                        and des.traffic == df.tile_traffic.Normal
                        and occ.building == 0 then
                    return block.map_pos.x + x, block.map_pos.y + y,
                           block.map_pos.z
                end
            end
        end
    end
end

local function traffic_at(x, y, z)
    return dfhack.maps.getTileBlock(x, y, z).designation[x % 16][y % 16].traffic
end

local function find_job(id)
    for _, job in utils.listpairs(df.global.world.jobs.list) do
        if job.id == id then return job end
    end
end

local function set_cursor(x, y, z)
    dwarfmode.setCursorPos(xyz2pos(x, y, z))
end

local function clear_cursor()
    dwarfmode.clearCursorPos()
end

function test.fill_high_then_restore()
    local x, y, z = find_floor_pos()
    expect.ne(nil, x, 'test needs a revealed floor tile')

    return dfhack.with_finalize(function()
        set_cursor(x, y, z)
        -- always leave the tile normal
        dfhack.run_command_silent('filltraffic', 'N')
        clear_cursor()
    end, function()
        set_cursor(x, y, z)
        local _, status = dfhack.run_command_silent('filltraffic', 'H')
        expect.eq(CR_OK, status)
        expect.eq(df.tile_traffic.High, traffic_at(x, y, z))

        local _, status2 = dfhack.run_command_silent('filltraffic', 'N')
        expect.eq(CR_OK, status2)
        expect.eq(df.tile_traffic.Normal, traffic_at(x, y, z))
    end)
end

function test.same_type_is_failure()
    local x, y, z = find_floor_pos()
    expect.ne(nil, x)

    return dfhack.with_finalize(clear_cursor, function()
        set_cursor(x, y, z)
        -- the tile is already Normal, so filling Normal is a no-op failure
        local output, status = dfhack.run_command_silent('filltraffic', 'N')
        expect.eq(CR_FAILURE, status)
        expect.str_find('already set to the target', output)
    end)
end

function test.no_cursor_is_failure()
    clear_cursor()
    -- the cursor_hotkey command guard rejects before the plugin runs
    local output, status = dfhack.run_command_silent('filltraffic', 'H')
    expect.eq(CR_WRONG_USAGE, status)
    expect.str_find('unsuitable UI state', output)
end

function test.wall_is_failure()
    -- find a revealed wall tile
    local wx, wy, wz
    for _, block in ipairs(df.global.world.map.map_blocks) do
        for x = 0, 15 do
            for y = 0, 15 do
                local tt = block.tiletype[x][y]
                if df.tiletype.attrs[tt].shape == df.tiletype_shape.WALL
                        and not block.designation[x][y].hidden then
                    wx, wy, wz = block.map_pos.x + x,
                                 block.map_pos.y + y, block.map_pos.z
                end
            end
        end
    end
    expect.ne(nil, wx, 'test needs a revealed wall tile')

    return dfhack.with_finalize(clear_cursor, function()
        set_cursor(wx, wy, wz)
        local output, status = dfhack.run_command_silent('filltraffic', 'H')
        expect.eq(CR_FAILURE, status)
        expect.str_find('wall', output)
    end)
end

function test.bad_option_is_wrong_usage()
    local _, status = dfhack.run_command_silent('filltraffic', 'Q')
    expect.eq(CR_WRONG_USAGE, status)
end

function test.multi_char_option_is_wrong_usage()
    local _, status = dfhack.run_command_silent('filltraffic', 'HH')
    expect.eq(CR_WRONG_USAGE, status)
end

function test.restrictice_and_restrictliquids()
    -- restrict traffic on ice/liquid tiles; safe full-map passes
    local _, status = dfhack.run_command_silent('restrictice')
    expect.eq(CR_OK, status)
    local _, status2 = dfhack.run_command_silent('restrictliquids')
    expect.eq(CR_OK, status2)
end

function test.restrict_bad_border_is_wrong_usage()
    for _, command in ipairs{'restrictice', 'restrictliquids'} do
        for _, args in ipairs{{'H'}, {'LL'}, {'L', 'R'}} do
            local _, status = dfhack.run_command_silent(command, table.unpack(args))
            expect.eq(CR_WRONG_USAGE, status)
        end
    end
end

-- Runs fn(levels, x, y) in the open sky at the top of the map, away from the fort's own liquid and ice, then puts back what
-- fn may change there. The 3x3 area around x, y is in one block.
local function with_border_area(fn)
    local levels, x, y = {}, 8, 8
    for i = 1, 3 do levels[i] = dfhack.maps.ensureTileBlock(x, y, df.global.world.map.z_count - 4 + i) end
    local tiletypes = {}
    for i, block in ipairs(levels) do tiletypes[i] = block.tiletype[x][y] end

    return dfhack.with_finalize(function()
        levels[1].designation[x][y].flow_size = 0
        levels[1].designation[x][y-1].hidden = false
        for i, block in ipairs(levels) do
            block.tiletype[x][y] = tiletypes[i]
            block.walkable[x][y] = 0
            for j = 0, 8 do
                block.designation[x - 1 + j % 3][y - 1 + j // 3].traffic = df.tile_traffic.Normal
            end
        end
    end, function() fn(levels, x, y) end)
end

function test.restrictliquids_border()
    local dig_job_id
    return dfhack.with_finalize(function()
        local dig_job = find_job(dig_job_id)
        if dig_job then dfhack.job.removeJob(dig_job) end
    end, function()
        with_border_area(function(levels, x, y)
            local block, above = levels[1], levels[2]
            block.designation[x][y].flow_size = 1
            block.designation[x-1][y].traffic = df.tile_traffic.Restricted
            block.designation[x][y-1].hidden = true
            above.tiletype[x][y] = df.tiletype.BrookTop1
            local job = dfhack.job.createLinked()
            job.job_type = df.job_type.Dig
            job.pos = xyz2pos(block.map_pos.x + x + 1, block.map_pos.y + y, block.map_pos.z)
            dig_job_id = job.id
            local _, status = dfhack.run_command_silent('restrictliquids', 'L')
            expect.eq(CR_OK, status)
            expect.eq(df.tile_traffic.Restricted, block.designation[x][y].traffic)
            expect.eq(df.tile_traffic.Restricted, block.designation[x-1][y].traffic, 'restricted neighbor')
            expect.eq(df.tile_traffic.Normal, block.designation[x][y-1].traffic, 'hidden neighbor')
            expect.eq(df.tile_traffic.Low, block.designation[x+1][y].traffic)
            expect.eq(df.tile_traffic.Low, block.designation[x+1][y+1].traffic, 'diagonal neighbor')
            expect.eq(df.tile_traffic.Normal, above.designation[x+1][y].traffic, 'above a covered liquid')
            expect.true_(find_job(dig_job_id), 'the dig job on a neighbor must survive')

            above.tiletype[x][y] = df.tiletype.OpenSpace
            above.walkable[x][y] = 1
            dfhack.run_command_silent('restrictliquids', 'L')
            expect.eq(df.tile_traffic.Normal, above.designation[x+1][y].traffic, 'beside a bridge over a liquid')

            above.walkable[x][y] = 0
            dfhack.run_command_silent('restrictliquids', 'L')
            expect.eq(df.tile_traffic.Low, above.designation[x+1][y].traffic, 'bank above an open liquid')
        end)
    end)
end

function test.restrictice_border()
    with_border_area(function(levels, x, y)
        -- water freezes into an ice wall with an ice floor on top
        levels[1].tiletype[x][y] = df.tiletype.FrozenWall
        levels[2].tiletype[x][y] = df.tiletype.FrozenFloor1
        local _, status = dfhack.run_command_silent('restrictice', 'L')
        expect.eq(CR_OK, status)
        expect.eq(df.tile_traffic.Restricted, levels[2].designation[x][y].traffic)
        expect.eq(df.tile_traffic.Low, levels[2].designation[x+1][y].traffic)
        expect.eq(df.tile_traffic.Normal, levels[3].designation[x+1][y].traffic, 'around the air above the ice floor')
    end)
end
