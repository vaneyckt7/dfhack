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

local function find_priority_event(block)
    for idx, event in ipairs(block.block_events) do
        if event:getType() == df.block_square_event_type.designation_priority then
            return event, idx
        end
    end
end

function test.new_priority_event_keeps_waiting_orders_at_default()
    -- hidden tiles at the bottom of the map: digcircle accepts any hidden tile
    local pos = xyz2pos(24, 24, 0)
    local block = dfhack.maps.getTileBlock(pos)
    local target, waiting = block.designation[8][8], block.designation[9][8]
    expect.true_(target.hidden)
    expect.nil_(find_priority_event(block))

    local cursor = copyall(df.global.cursor)
    local designated = block.flags.designated
    dfhack.with_finalize(
        function()
            df.global.cursor:assign(cursor)
            target.dig, waiting.dig = 0, 0
            block.flags.designated = designated
            local event, idx = find_priority_event(block)
            if event then
                block.block_events:erase(idx)
                event:delete()
            end
        end,
        function()
            waiting.dig = df.tile_dig_designation.Default
            df.global.cursor:assign(pos)
            dfhack.run_command_silent('digcircle', '1', 'filled', 'set', 'dig', '-p1')
            local event = find_priority_event(block)
            expect.eq(1000, event.priority[8][8])
            expect.eq(4000, event.priority[9][8])
        end)
end
