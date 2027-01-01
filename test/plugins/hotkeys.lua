config.target = 'hotkeys'

local hotkeys = require('plugins.hotkeys')

function test.menu_hides_focusNextZScreen()
    local bindings = {['Ctrl-Tab']=":lua require('gui').focusNextZScreen()"}
    mock.patch(hotkeys, 'getHotkeys', mock.func({'Ctrl-Tab'}, bindings), function()
        local menu = hotkeys.Menu{hotspot={frame={t=0, l=0}}}
        local choices = menu.subviews.list:getChoices()
        expect.eq(1, #choices)
        expect.eq('gui/launcher', choices[1].command)
    end)
end
