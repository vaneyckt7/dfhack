config.mode = 'fortress'
config.target = 'dig'

local gui = require('gui')
local overlay = require('plugins.overlay')
local utils = require('utils')

local TestScreen = defclass(TestScreen, gui.ZScreen)
TestScreen.ATTRS{focus_path='quickfort'}

-- a natural stone wall tile away from the map edge
local function find_wall_tile()
    local map = df.global.world.map
    for _, block in ipairs(map.map_blocks) do
        local pos = block.map_pos
        if pos.x > 0 and pos.y > 0 and pos.x < map.x_count - 16 and pos.y < map.y_count - 16 then
            local attrs = df.tiletype.attrs[block.tiletype[8][8]]
            if attrs.shape == df.tiletype_shape.WALL and attrs.material == df.tiletype_material.STONE then
                return xyz2pos(pos.x+8, pos.y+8, pos.z)
            end
        end
    end
end

function test.digcircle_marker_mode()
    local pos = find_wall_tile()
    expect.true_(pos, 'the test fort has no stone wall')
    if not pos then return end

    local designation, occupancy = dfhack.maps.getTileFlags(pos)
    local dig, dig_marked, cursor = designation.dig, occupancy.dig_marked, copyall(df.global.cursor)

    local function check(expected_dig, expected_marked, ...)
        local _, status = dfhack.run_command_silent('digcircle', 'filled', '1', 'dig', ...)
        expect.eq(CR_OK, status)
        expect.eq(expected_dig, designation.dig)
        expect.eq(expected_marked, occupancy.dig_marked)
    end

    dfhack.with_finalize(
        function()
            designation.dig = dig
            occupancy.dig_marked = dig_marked
            df.global.cursor:assign(cursor)
        end,
        function()
            designation.dig = df.tile_dig_designation.No
            occupancy.dig_marked = false
            df.global.cursor:assign(pos)
            check(df.tile_dig_designation.Default, true, 'set', '-m')
            check(df.tile_dig_designation.Default, true, 'set')
            check(df.tile_dig_designation.No, false, 'unset')
            check(df.tile_dig_designation.Default, false, 'set')
            check(df.tile_dig_designation.Default, true, 'set', '--marker')
            -- a marker left over on a tile without a designation
            designation.dig = df.tile_dig_designation.No
            occupancy.dig_marked = true
            check(df.tile_dig_designation.Default, false, 'set')
        end)
end

local function add_job(job_type, pos)
    local job = df.job:new()
    job.job_type = job_type
    job.pos = pos
    dfhack.job.linkIntoWorld(job, true)
    return job.id
end

local function find_job(id)
    for _, job in utils.listpairs(df.global.world.jobs.list) do
        if job.id == id then return job end
    end
end

function test.digexp_marks_tiles_and_removes_their_old_jobs()
    local wall = find_wall_tile()
    expect.true_(wall, 'the test fort has no stone wall')
    if not wall then return end

    local window_z = df.global.window_z
    dfhack.with_finalize(
        function()
            dfhack.run_command_silent('digexp', 'clear')
            df.global.window_z = window_z
        end,
        function()
            df.global.window_z = wall.z
            local _, status = dfhack.run_command_silent('digexp', 'ladder', 'all', '-m')
            expect.eq(CR_OK, status)

            -- one tile can have several jobs
            local block, ids = dfhack.maps.getTileBlock(wall), {}
            for x = 0, 15 do
                for y = 0, 15 do
                    if #ids < 2 and block.designation[x][y].dig ~= df.tile_dig_designation.No then
                        expect.true_(block.occupancy[x][y].dig_marked, 'the tile is not marked')
                        for _ = 1, 2 do
                            local pos = xyz2pos(block.map_pos.x + x, block.map_pos.y + y, wall.z)
                            table.insert(ids, add_job(df.job_type.Dig, pos))
                        end
                    end
                end
            end
            expect.eq(2, #ids)

            dfhack.run_command_silent('digexp', 'ladder', 'all')
            for _, id in ipairs(ids) do
                expect.nil_(find_job(id), 'the job is still there')
            end
        end)
end

function test.digexp_clear_removes_only_dig_jobs()
    local wall = find_wall_tile()
    expect.true_(wall, 'the test fort has no stone wall')
    if not wall then return end

    local window_z = df.global.window_z
    dfhack.with_finalize(
        function() df.global.window_z = window_z end,
        function()
            df.global.window_z = wall.z
            dfhack.run_command_silent('digexp', 'clear')
            -- a tile has no order anymore when its job exists; a dig order on a tree trunk becomes a FellTree job
            for job_type, is_kept in pairs{Dig=false, FellTree=false, SmoothWall=true, CarveFortification=true} do
                local id = add_job(df.job_type[job_type], wall)
                dfhack.run_command_silent('digexp', 'clear')
                local job = find_job(id)
                expect.eq(is_kept, job ~= nil, job_type)
                if job then dfhack.job.removeJob(job) end
            end
        end)
end

function test.digvx_and_diglx_pass_their_options_on()
    -- the commands refuse to run at all without a cursor; on the map border they never designate anything
    local cursor = copyall(df.global.cursor)
    dfhack.with_finalize(
        function() df.global.cursor:assign(cursor) end,
        function()
            df.global.cursor:assign(xyz2pos(0, 0, 0))
            for _, command in ipairs{'digvx', 'diglx'} do
                local _, status = dfhack.run_command_silent(command, 'bogus')
                expect.eq(CR_WRONG_USAGE, status)
            end
        end)
end

function test.ascii_designations_visible_in_quickfort()
    require('plugins.dig')
    overlay.rescan()
    local widget = overlay.get_state().db['dig.asciidesignated'].widget
    expect.eq('dwarfmode/dfhack/lua/quickfort',
              widget.viewscreens[#widget.viewscreens])

    local render = mock.func()
    local screen = TestScreen{}
    screen:show()
    dfhack.with_finalize(
        function() screen:dismiss() end,
        function()
            mock.patch(widget, 'render', render, function()
                overlay.render_viewscreen_widgets(
                    'viewscreen_dwarfmodest',
                    dfhack.gui.getViewscreenByType(df.viewscreen_dwarfmodest, 0))
            end)
        end)
    expect.eq(1, render.call_count)
end
