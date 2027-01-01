config.mode = 'fortress'
config.target = 'dig'

local gui = require('gui')
local overlay = require('plugins.overlay')

local TestScreen = defclass(TestScreen, gui.ZScreen)
TestScreen.ATTRS{focus_path='quickfort'}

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

function test.damp_autodig_smooths_aquifer_walls_beside_vein()
    local dig = require('plugins.dig')
    -- the vein tiles being dug are at 8,8 and 12,8 (damp) and 4,8 (only warm); {x, y, tiletype, aquifer, expected smooth, expected dig}
    local tiles = {
        {8,  8, df.tiletype.MineralWall, false, 0, 1},
        {12, 8, df.tiletype.MineralWall, false, 0, 1},
        {9,  9, df.tiletype.MineralWall, true,  0, 1}, -- starts designated for smoothing
        {8,  7, df.tiletype.StoneWall,   true,  1, 0},
        {7,  8, df.tiletype.LavaWall,    true,  1, 0},
        {9,  8, df.tiletype.StoneWall,   true,  1, 0}, -- already visible
        {8,  9, df.tiletype.SoilWall,    true,  0, 0},
        {7,  7, df.tiletype.StoneWall,   true,  0, 0}, -- diagonal, so it does not leak
        {12, 7, df.tiletype.StoneWall,   false, 0, 0},
        {11, 8, df.tiletype.MineralWall, true,  1, 0}, -- part of the vein, but visible, so it is not designated for digging
        {13, 8, df.tiletype.StoneWall,   true,  0, 0}, -- already has a smoothing job
        {12, 9, df.tiletype.StoneWall,   true,  0, 1}, -- already designated for digging
        {4,  8, df.tiletype.MineralWall, false, 0, 1},
        {4,  7, df.tiletype.StoneWall,   true,  0, 0}, -- beside the tile that is only marked for warm dig
    }

    local block
    for _, b in ipairs(df.global.world.map.map_blocks) do
        if #b.block_events == 0 and b.designation[8][8].hidden then
            block = b
            break
        end
    end
    assert(block, 'no hidden block without block events')

    local vein = df.block_square_event_mineralst:new()
    vein.inorganic_mat = 0
    vein.tile_bitmask.bits[8] = (1 << 4) | (1 << 8) | (1 << 11) | (1 << 12)
    vein.tile_bitmask.bits[9] = 1 << 9
    local function make_job(job_type, x)
        local job = df.job:new()
        job.job_type = job_type
        job.pos = xyz2pos(block.map_pos.x + x, block.map_pos.y + 8, block.map_pos.z)
        job.posting_index = -1 -- looks like a dwarf has taken the job
        return job
    end
    local jobs = {make_job(df.job_type.SmoothWall, 13), make_job(df.job_type.Dig, 8), make_job(df.job_type.Dig, 12),
        make_job(df.job_type.Dig, 4)}

    local saved = {}
    for i, t in ipairs(tiles) do
        local x, y = t[1], t[2]
        saved[i] = {block.tiletype[x][y], block.designation[x][y].whole, block.occupancy[x][y].whole}
    end
    local block_designated = block.flags.designated
    dfhack.with_finalize(
        function()
            for _, job in ipairs(jobs) do dfhack.job.removeJob(job) end
            -- the vein and the warm and damp dig masks that the plugin adds
            while #block.block_events > 0 do
                block.block_events[0]:delete()
                block.block_events:erase(0)
            end
            for i, t in ipairs(tiles) do
                local x, y = t[1], t[2]
                block.tiletype[x][y], block.designation[x][y].whole, block.occupancy[x][y].whole = table.unpack(saved[i])
            end
            block.flags.designated = block_designated
        end,
        function()
            block.block_events:insert('#', vein)
            for i, t in ipairs(tiles) do
                local x, y = t[1], t[2]
                local des = block.designation[x][y]
                block.tiletype[x][y] = t[3]
                des.water_table = t[4]
                des.smooth = i == 3 and 1 or 0
                des.hidden = i ~= 6 and i ~= 10
                des.dig = (i <= 2 or i == 12 or i == 13) and 1 or 0
            end
            for _, job in ipairs(jobs) do
                if job.job_type == df.job_type.Dig then
                    block.occupancy[job.pos.x % 16][8].dig_auto = true
                    local add_mark = job.pos.x % 16 == 4 and dig.addTileWarmDig or dig.addTileDampDig
                    add_mark(job.pos)
                end
                dfhack.job.linkIntoWorld(job, true)
            end
            delay(2)
            for _, t in ipairs(tiles) do
                local des = block.designation[t[1]][t[2]]
                local where = ('%s at %d,%d'):format(df.tiletype[t[3]], t[1], t[2])
                expect.eq(t[5], des.smooth, 'smooth: ' .. where)
                expect.eq(t[6], des.dig, 'dig: ' .. where)
            end
        end)
end
