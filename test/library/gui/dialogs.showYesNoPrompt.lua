config.target = 'core'

local dialogs = require('gui.dialogs')
local gui = require('gui')

function test.showYesNoPrompt_go_back()
    local before_scr = dfhack.gui.getCurViewscreen(true)
    for _, key in ipairs{'LEAVESCREEN', '_MOUSE_R', 'click'} do
        local on_accept, on_cancel = mock.func(), mock.func()
        local dialog = dialogs.showYesNoPrompt('title', 'text', nil, on_accept, on_cancel, on_accept, on_accept)
        if key == 'click' then
            local rect = dialog.subviews.go_back.frame_body
            mock.patch(dfhack.screen, 'getMousePos', mock.func(rect.x1, rect.y1), function()
                gui.simulateInput(dfhack.gui.getCurViewscreen(true), '_MOUSE_L')
            end)
        else
            gui.simulateInput(dfhack.gui.getCurViewscreen(true), key)
        end
        expect.eq(0, on_accept.call_count, key)
        expect.eq(1, on_cancel.call_count, key)
        expect.eq(before_scr, dfhack.gui.getCurViewscreen(true), key)
    end
end

function test.showYesNoPrompt_long_key_names()
    mock.patch(dfhack.screen, 'getKeyDisplay', mock.func('Shift+Page Down'), function()
        local dialog = dialogs.showYesNoPrompt('title', 'text', nil, nil, nil, mock.func(), mock.func())
        local views = dialog.subviews
        expect.lt(views.accept.frame_body.x2, views.go_back.frame_body.x1)
        expect.lt(views.pause.frame_body.x2, views.settings.frame_body.x1)
        dialog:dismiss()
    end)
end
