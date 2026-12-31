config.target = 'core'

local gui = require('gui')
local widgets = require('gui.widgets')

-- returns the foreground colors (0-15) of the first character of each entry
local function get_drawn_colors(list, hover_idx)
    list:updateLayout(gui.ViewRect{rect=gui.mkdims_wh(0, 0, 20, 5)})
    local colors = {}
    mock.patch({
        {list, 'getIdxUnderMouse', mock.func(hover_idx)},
        {dfhack.screen, 'paintString', function(pen, x, y)
            if x == 0 then
                colors[y+1] = pen.fg + (pen.bold and 8 or 0)
            end
        end},
    }, function()
        list:onRenderBody(gui.Painter.new(gui.mkdims_wh(0, 0, 20, 5)))
    end)
    return colors
end

local function make_list(args)
    args.choices = {
        {text={{text='red', pen=COLOR_RED}}},
        {text={{text='light red', pen=COLOR_LIGHTRED}}},
        {text={{text='dark grey', pen=COLOR_DARKGREY}}},
        'plain',
        {text={{text='disabled', pen=COLOR_RED, disabled=true}}},
    }
    return widgets.List(args)
end

local function get_selected_colors(list, hover_idx)
    local colors = {}
    for idx = 1, #list:getChoices() do
        list:setSelected(idx)
        colors[idx] = get_drawn_colors(list, hover_idx)[idx]
    end
    return colors
end

function test.cursor_pen_keeps_token_pens()
    expect.table_eq({COLOR_RED, COLOR_LIGHTRED, COLOR_DARKGREY, COLOR_LIGHTCYAN, COLOR_RED},
        get_selected_colors(make_list{}))
end

function test.nil_cursor_pen_inverts_brightness()
    local list = make_list{cursor_pen=DEFAULT_NIL}
    expect.table_eq({COLOR_LIGHTRED, COLOR_RED, COLOR_WHITE, COLOR_LIGHTCYAN, COLOR_RED},
        get_selected_colors(list))

    list:setSelected(1)
    expect.table_eq({COLOR_LIGHTRED, COLOR_LIGHTRED, COLOR_DARKGREY, COLOR_CYAN, COLOR_RED},
        get_drawn_colors(list), 'only the selected entry changes')
    expect.eq(COLOR_BLACK, get_drawn_colors(list, 1)[1], 'hovering still swaps the foreground and background')
end

function test.inactive_pen_with_nil_cursor_pen()
    local list = make_list{cursor_pen=DEFAULT_NIL, inactive_pen=COLOR_GREEN, active=false}
    expect.table_eq({COLOR_RED, COLOR_LIGHTRED, COLOR_DARKGREY, COLOR_GREEN, COLOR_RED},
        get_selected_colors(list))
end

function test.nil_text_pen_draws_grey()
    expect.table_eq({COLOR_LIGHTRED, COLOR_LIGHTRED, COLOR_DARKGREY, COLOR_GREY, COLOR_RED},
        get_drawn_colors(make_list{text_pen=DEFAULT_NIL, cursor_pen=DEFAULT_NIL}))
end

function test.invert_brightness_stays_visible()
    for bg = 0, 15 do
        for fg = 0, 15 do
            local pen = widgets.Label.invert_brightness{fg=fg, bg=bg}
            expect.ne(bg, pen.fg + (pen.bold and 8 or 0))
            expect.eq(bg, pen.bg)
        end
    end
end

function test.key_brackets_ignore_hover()
    local list = widgets.List{choices={{text='plain', key='CUSTOM_B'}}}
    list:updateLayout(gui.ViewRect{rect=gui.mkdims_wh(0, 0, 20, 5)})
    local bracket_bg
    mock.patch({
        {list, 'getIdxUnderMouse', mock.func(1)},
        {dfhack.screen, 'paintString', function(pen, _, _, text)
            if text == '(' then bracket_bg = pen.bg end
        end},
    }, function()
        list:onRenderBody(gui.Painter.new(gui.mkdims_wh(0, 0, 20, 5)))
    end)
    expect.eq(COLOR_BLACK, bracket_bg)
end
