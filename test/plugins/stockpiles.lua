config.target = 'stockpiles'

local stockpiles = require('plugins.stockpiles')

function test.get_matching_settings_files()
    local files = {
        {path='Seeds.dfstock'},
        {path='cat_food.dfstock'},
        {path='my-seeds.dfstock'},
        {path='seeds.txt'},
        {path='seeds', isdir=true},
    }
    mock.patch(dfhack.filesystem, 'listdir_recursive', mock.func(files), function()
        expect.table_eq({'Seeds', 'library/Seeds'}, stockpiles.get_matching_settings_files('seeds'))
        expect.table_eq({'cat_food', 'library/cat_food'}, stockpiles.get_matching_settings_files('Cat food'))
        expect.table_eq({}, stockpiles.get_matching_settings_files('seed'))
        -- names that import_settings would reject are not offered
        expect.table_eq({}, stockpiles.get_matching_settings_files('my seeds'))
        expect.table_eq({}, stockpiles.get_matching_settings_files(''))
        expect.table_eq({}, stockpiles.get_matching_settings_files(' - '))
    end)
end

function test.offers_import_once_after_a_rename()
    local main_interface = df.global.game.main_interface
    local prompt = mock.func()
    mock.patch({
        {dfhack.filesystem, 'listdir_recursive', mock.func({{path='seeds.dfstock'}})},
        {require('gui.dialogs'), 'showListPrompt', prompt},
        {main_interface, 'entering_building_name', false}, -- restores DF's own value afterwards
    }, function()
        local overlay = stockpiles.StockpilesOverlay{}
        local sp = {id=1}
        local function render_frame(is_typing, name)
            main_interface.entering_building_name, sp.name = is_typing, name
            overlay:checkRename(sp)
        end
        render_frame(true, 'Old')
        render_frame(true, 'Seeds')
        expect.eq(0, prompt.call_count, 'still typing')
        render_frame(false, 'Seeds')
        expect.eq(1, prompt.call_count, 'finished typing')
        render_frame(false, 'Seeds')
        expect.eq(1, prompt.call_count, 'next frame')
        render_frame(true, 'Seeds')
        render_frame(false, 'Seeds')
        expect.eq(1, prompt.call_count, 'name not changed')
    end)
end
