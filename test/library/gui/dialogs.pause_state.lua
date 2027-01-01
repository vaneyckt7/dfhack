config.target = 'core'

local dialogs = require('gui.dialogs')
local gui = require('gui')

local function press(key)
    gui.simulateInput(dfhack.gui.getCurViewscreen(true), key)
end

-- shows a dialog whose callback shows a second one, closes both, and checks the pause state of the game at each step
local function check_pause_state(first_key, show_first)
    for _, paused in ipairs{false, true} do
        mock.restore(df.global, 'pause_state', function()
            mock.patch(dfhack, 'isMapLoaded', mock.func(true), function()
                df.global.pause_state = paused
                local before_scr = dfhack.gui.getCurViewscreen(true)
                local second
                show_first(function() second = dialogs.showMessage('second', 'text') end)
                expect.true_(df.global.pause_state)
                press(first_key)
                delay_until(function() return second end) -- on_close is called a few frames later
                expect.true_(second:hasFocus())
                expect.true_(df.global.pause_state)
                press('LEAVESCREEN')
                expect.eq(before_scr, dfhack.gui.getCurViewscreen(true))
                expect.eq(paused, df.global.pause_state)
            end)
        end)
    end
end

function test.on_accept_shows_dialog()
    check_pause_state('SELECT', function(callback)
        dialogs.showYesNoPrompt('first', 'text', nil, callback)
    end)
end

function test.on_cancel_shows_dialog()
    check_pause_state('LEAVESCREEN', function(callback)
        dialogs.showYesNoPrompt('first', 'text', nil, nil, callback)
    end)
end

function test.on_close_shows_dialog()
    check_pause_state('SELECT', function(callback)
        dialogs.showMessage('first', 'text', nil, callback)
    end)
end

function test.on_close_is_called_last()
    for key, answer in pairs{SELECT='on_accept', LEAVESCREEN='on_cancel'} do
        local called = {}
        local function log(name)
            return function() table.insert(called, name) end
        end
        dialogs.DialogScreen{
            message_label_attrs={text='text'},
            on_accept=log('on_accept'),
            on_cancel=log('on_cancel'),
            on_close=log('on_close'),
        }:show()
        press(key)
        delay_until(function() return #called == 2 end)
        expect.table_eq({answer, 'on_close'}, called)
    end
end
