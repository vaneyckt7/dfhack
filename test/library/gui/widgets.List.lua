config.target = 'core'

local gui = require('gui')
local widgets = require('gui.widgets')

local function make_choices(num_choices)
    local choices = {}
    for i=1,num_choices do
        choices[i] = 'choice ' .. i
    end
    return choices
end

-- 10 rows are visible, row 2 is selected, and the view is scrolled to row 30
local function make_scrolled_list(on_select)
    local list = widgets.List{choices=make_choices(50), selected=2, on_select=on_select}
    list:updateLayout(gui.ViewRect{rect=gui.mkdims_wh(0, 0, 20, 10)})
    list:on_scrollbar(30)
    return list
end

function test.setChoices_keeps_scroll_position()
    local on_select = mock.func()
    local list = make_scrolled_list(on_select)
    local num_selects = on_select.call_count

    list:setChoices(make_choices(60))
    expect.eq(30, list.page_top)
    expect.eq(30, list.scrollbar.top_elem)
    expect.eq(60, list.scrollbar.num_elems)
    expect.eq(2, (list:getSelected()))
    expect.eq(num_selects + 1, on_select.call_count)
    expect.eq(2, on_select.call_args[num_selects + 1][1])
end

function test.setChoices_shorter_list()
    local list = make_scrolled_list()

    list:setChoices(make_choices(35))
    expect.eq(26, list.page_top)
    expect.eq(26, list.scrollbar.top_elem)

    list:setChoices(make_choices(5))
    expect.eq(1, list.page_top)
    expect.eq(2, (list:getSelected()))

    -- the selected index is gone, so the last choice is selected and in view
    list:setChoices(make_choices(50), 50)
    list:setChoices(make_choices(49))
    expect.eq(49, (list:getSelected()))
    expect.eq(40, list.page_top)

    list:setChoices()
    expect.eq(1, list.page_top)
    expect.nil_(list:getSelected())
end

function test.setChoices_selected_scrolls_to_it()
    local list = make_scrolled_list()

    list:setChoices(make_choices(50), 2)
    expect.eq(1, list.page_top)
end

function test.first_layout_shows_selected()
    local list = widgets.List{choices=make_choices(50), selected=5}
    list:updateLayout(gui.ViewRect{rect=gui.mkdims_wh(0, 0, 20, 10)})
    expect.eq(3, list.page_top) -- 2 rows above the selected choice are in view too

    -- a later layout keeps the scroll position
    list:on_scrollbar(30)
    list:updateLayout(gui.ViewRect{rect=gui.mkdims_wh(0, 0, 20, 8)})
    expect.eq(30, list.page_top)
end

function test.one_row_page()
    local list = make_scrolled_list()

    -- e.g. when the window is minimized and restored
    list:updateLayout(gui.ViewRect{rect=gui.mkdims_wh(0, 0, 20, 1)})
    expect.eq(30, list.page_top)
    list:moveCursor(1)
    expect.eq(3, (list:getSelected()))
    expect.eq(3, list.page_top)
    list:on_scrollbar(30)
    list:updateLayout(gui.ViewRect{rect=gui.mkdims_wh(0, 0, 20, 10)})
    expect.eq(30, list.page_top)
end

function test.two_row_page()
    local list = make_scrolled_list()
    list:updateLayout(gui.ViewRect{rect=gui.mkdims_wh(0, 0, 20, 2)})

    -- both rows are in view, so moving between them does not move the view
    list:setSelected(30)
    for _,delta in ipairs{1, -1} do
        list:moveCursor(delta)
        expect.eq(30, list.page_top)
    end
end

function test.setSelected_scrolls_if_not_in_view()
    local list = make_scrolled_list()
    for _,selected in ipairs{30, 39} do
        list:setSelected(selected)
        expect.eq(30, list.page_top)
    end
    list:setSelected(40)
    expect.eq(33, list.page_top) -- 2 rows below the selected choice are in view too
    list:setChoices(make_choices(5)) -- shorter than the view
    list:setSelected(6) -- there is no such choice, so this wraps around
    expect.eq(1, (list:getSelected()))
end

function test.click_does_not_scroll()
    local on_select, on_double_click = mock.func(), mock.func()
    local list = make_scrolled_list(on_select)
    list.on_double_click = on_double_click
    local function click(y)
        mock.patch(dfhack.screen, 'getMousePos', mock.func(list.frame_body.x1, list.frame_body.y1 + y),
            function() list:onInput{_MOUSE_L=true} end)
    end

    for i,y in ipairs{0, 9} do
        click(y)
        click(y)
        expect.eq(30, list.page_top)
        expect.eq(i, on_double_click.call_count)
        expect.eq(30 + y, on_double_click.call_args[i][1])
        expect.eq(30 + y, on_select.call_args[on_select.call_count][1])
    end

    -- with 3 tiles per row, the 10th tile is empty, so a click there selects nothing
    list.row_height = 3
    list:updateLayout(gui.ViewRect{rect=gui.mkdims_wh(0, 0, 20, 10)})
    click(8)
    local selected = list:getSelected()
    expect.eq(list.page_top + 2, selected)
    click(9)
    expect.eq(selected, (list:getSelected()))
end

function test.shorter_page_keeps_selected_in_view()
    local list = widgets.List{choices=make_choices(12)}
    list:updateLayout(gui.ViewRect{rect=gui.mkdims_wh(0, 0, 20, 10)})
    list:setSelected(8)
    expect.eq(1, list.page_top)

    list:updateLayout(gui.ViewRect{rect=gui.mkdims_wh(0, 0, 20, 4)})
    expect.eq(6, list.page_top)

    -- a layout with the same height keeps the scroll position
    list:on_scrollbar(8)
    list:updateLayout(gui.ViewRect{rect=gui.mkdims_wh(0, 0, 20, 4)})
    expect.eq(8, list.page_top)
end

function test.FilteredList_scroll_position()
    local flist = widgets.FilteredList{choices=make_choices(50), selected=2}
    flist:updateLayout(gui.ViewRect{rect=gui.mkdims_wh(0, 0, 20, 12)})
    local list = flist.list

    list:on_scrollbar(30)
    flist:setChoices(make_choices(50))
    flist:setFilter('')
    expect.eq(30, list.page_top)

    -- typing a filter scrolls to the selected choice
    flist.edit:setText('choice')
    expect.eq(1, list.page_top)

    list:on_scrollbar(30)
    flist:setFilter('choice')
    expect.eq(30, list.page_top)

    flist:setFilter('')
    expect.eq(1, list.page_top)
end
