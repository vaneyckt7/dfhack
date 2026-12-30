config.target = 'core'

local widgets = require('gui.widgets')

local function make_list(on_change, on_select)
    local list = widgets.FilteredList{
        choices={'apple', 'banana', 'avocado'},
        edit_on_change=on_change,
        on_select=on_select,
    }
    list:setFilter('a')
    return list
end

local function get_visible_text(list)
    local texts = {}
    for _,choice in ipairs(list:getVisibleChoices()) do
        table.insert(texts, choice.text)
    end
    return texts
end

function test.setChoices_resets_filter()
    local on_change = mock.func()
    local list = make_list(on_change)

    list:setChoices({'cherry', 'apricot'}, list:getSelected())
    expect.eq('', list:getFilter())
    expect.table_eq({'cherry', 'apricot'}, get_visible_text(list))
    expect.eq(2, on_change.call_count)
    expect.eq('', on_change.call_args[2][1])
end

function test.setChoices_keep_filter()
    local on_change, on_select = mock.func(), mock.func()
    local list = make_list(on_change, on_select)
    local num_selects = on_select.call_count

    -- includes each way to give the text of a choice
    list:setChoices({'cherry', {caption='apricot'}, {'almond'}}, 3, true)
    expect.eq('a', list:getFilter())
    expect.eq(1, on_change.call_count, 'only the setFilter call in make_list changed the filter')
    expect.table_eq({'apricot', 'almond'}, get_visible_text(list))
    expect.eq(3, #list:getChoices())
    expect.eq(3, (list:getSelected()))
    expect.eq(num_selects + 1, on_select.call_count)
    expect.eq(3, on_select.call_args[num_selects + 1][1])

    list:setFilter('')
    expect.table_eq({'cherry', 'apricot', 'almond'}, get_visible_text(list))
end

function test.setChoices_keep_filter_no_match()
    local list = make_list()

    list:setChoices({'cherry'}, nil, true)
    expect.false_(list:canSubmit())
    expect.nil_(list:getSelected())

    list:setChoices(nil, nil, true)
    expect.eq(0, #list:getChoices())
    expect.false_(list:canSubmit())
end

function test.setChoices_keep_empty_filter()
    local list = widgets.FilteredList{}

    list:setChoices({'cherry', 'apricot'}, 2, true)
    expect.table_eq({'cherry', 'apricot'}, get_visible_text(list))
    expect.eq(2, (list:getSelected()))
    expect.true_(list:canSubmit())
end
