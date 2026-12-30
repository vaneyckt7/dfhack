config.target = 'core'

local gui = require('gui')
local widgets = require('gui.widgets')

local enabler = df.global.enabler

-- clicks tile x, y of a 10x5 panel without a frame, then renders it with the mouse button held and with it released
local function check_ends_on_mouse_release(attrs, x, y, on_end)
    attrs.frame = {t=0, l=0, w=10, h=5}
    local panel = widgets.Panel(attrs)
    panel:updateLayout(gui.ViewRect{rect=gui.mkdims_wh(0, 0, 20, 20)})

    mock.patch({
        {dfhack.screen, 'getMousePos', mock.func(x, y)},
        {enabler, 'mouse_lbut_down', 1},
    }, function()
        expect.true_(panel:onInput{_MOUSE_L=true})
        panel:onRenderFrame(gui.Painter.new(), panel.frame_rect)
        expect.eq(0, on_end.call_count)
        expect.true_(panel.drag_offset)

        enabler.mouse_lbut_down = 0
        panel:onRenderFrame(gui.Painter.new(), panel.frame_rect)
        expect.eq(1, on_end.call_count)
        expect.true_(on_end.call_args[1][1])
        expect.nil_(panel.drag_offset)
    end)
end

function test.resize_without_frame_ends_on_mouse_release()
    local on_end = mock.func()
    check_ends_on_mouse_release({resizable=true, on_resize_end=on_end}, 9, 4, on_end)
end

function test.drag_without_frame_ends_on_mouse_release()
    local on_end = mock.func()
    check_ends_on_mouse_release({draggable=true, on_drag_end=on_end}, 3, 2, on_end)
end
