config.target = 'core'

local gui = require('gui')
local materials = require('gui.materials')

function test.MaterialDialog_esc()
    local before_scr = dfhack.gui.getCurViewscreen(true)
    local on_cancel = mock.func()
    local dialog = materials.MaterialDialog{on_cancel=on_cancel}
    dialog:show()
    dialog:initInorganicMode()

    gui.simulateInput(dfhack.gui.getCurViewscreen(true), 'LEAVESCREEN')
    expect.eq('Any material', dialog.context_str, 'Esc should go back one page')
    expect.true_(dialog:isActive())
    expect.eq(0, on_cancel.call_count)

    gui.simulateInput(dfhack.gui.getCurViewscreen(true), 'LEAVESCREEN')
    expect.eq(before_scr, dfhack.gui.getCurViewscreen(true), 'Esc on the first page should close the dialog')
    expect.eq(1, on_cancel.call_count)

    dialog:dismiss()
end
