config.target = 'core'

local gui = require('gui')
local widgets = require('gui.widgets')

local function hidden_width(label)
    return mock.patch(gui, 'HIDE_HOTKEYS', true, function() return label:getTextWidth() end)
end

function test.hides_key_of_clickable_labels()
    local hotkey = widgets.HotkeyLabel{key='CUSTOM_A', label='Go', on_activate=function() end}
    expect.eq(#'a: Go', hotkey:getTextWidth())
    expect.eq(#'Go', hidden_width(hotkey))

    local toggle = widgets.ToggleHotkeyLabel{key='CUSTOM_A', label='Go:'}
    expect.eq(#'a: Go: On', toggle:getTextWidth())
    expect.eq(#'Go: On', hidden_width(toggle))

    local only_options = widgets.CycleHotkeyLabel{key='CUSTOM_A', option_gap=0, options={'Go'}}
    expect.eq(#'a: Go', only_options:getTextWidth())
    expect.eq(#'Go', hidden_width(only_options))
end

function test.keeps_needed_keys()
    local noop = function() end
    for _,label in ipairs{
        widgets.Label{text={{key='CUSTOM_A', key_sep=': ', text='Go', on_activate=noop}}},
        widgets.HotkeyLabel{key='CUSTOM_A', label='Go'},
        widgets.HotkeyLabel{key='CUSTOM_A', key_sep='', on_activate=noop},
        widgets.HotkeyLabel{key='CUSTOM_A', label=function() return '' end, on_activate=noop},
        widgets.HotkeyLabel{key='CUSTOM_A', key_sep=' or drag to ', label='Go', on_activate=noop},
        widgets.HotkeyLabel{key='CUSTOM_A', label='Go', on_activate=noop, can_hide_key=false},
        widgets.TextButton{key='CUSTOM_A', label='Go', on_activate=noop, can_hide_key=false}.label,
        widgets.ToggleHotkeyLabel{key='CUSTOM_A', key_sep=':  ', label='Go:'},
        widgets.ToggleHotkeyLabel{key='CUSTOM_A', key_back='CUSTOM_B', label='Go:'},
        widgets.ToggleHotkeyLabel{key='CUSTOM_A', option_gap=-1},
        widgets.ToggleHotkeyLabel{key='CUSTOM_A', label='Go:', can_hide_key=false},
        widgets.CycleHotkeyLabel{key='CUSTOM_A', options={''}},
        widgets.CycleHotkeyLabel{key='CUSTOM_A', label_below=true, option_gap=-2, options={'On'}},
    } do
        expect.eq(label:getTextWidth(), hidden_width(label))
    end
end

function test.hides_key_of_list_items()
    local list = widgets.List{choices={{text='Go', key='CUSTOM_A'}}}
    expect.eq(#'Go' + 4, list:getContentWidth())
    expect.eq(#'Go', mock.patch(gui, 'HIDE_HOTKEYS', true, function() return list:getContentWidth() end))
end

function test.edit_field_text_follows_label()
    local edit = widgets.EditField{key='CUSTOM_A', label_text='Name: '}
    local body = gui.ViewRect{rect=gui.mkdims_wh(0, 0, 40, 1)}
    edit:updateLayout(body)
    expect.eq(#'a: Name: ', edit.text_area.frame_body.x1)
    mock.patch(gui, 'HIDE_HOTKEYS', true, function() edit:updateLayout(body) end)
    expect.eq(#'Name: ', edit.text_area.frame_body.x1)
end
