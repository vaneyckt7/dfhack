config.target = 'core'

local CMD = 'keybinding-test-command'

local function run(...)
    return (dfhack.run_command_silent('keybinding', ...))
end

local function get_specs(cmdline)
    local specs = {}
    for _, bind in ipairs(dfhack.hotkey.listAllKeybinds()) do
        if bind.command == cmdline then
            table.insert(specs, bind.spec)
        end
    end
    table.sort(specs)
    return specs
end

function test.clear_command()
    local with_arg = CMD .. ' arg'
    dfhack.with_finalize(function()
        run('clear-command', CMD, with_arg)
    end, function()
        run('add', 'Ctrl-Alt-Shift-F11', CMD, with_arg)
        run('add', 'Ctrl-Alt-Shift-F12@title|dwarfmode', CMD)
        expect.eq(2, #get_specs(CMD))

        -- a command line without bindings does not keep the next one from being cleared
        expect.str_find('No keybinds to remove', run('clear-command', CMD .. '-unbound', CMD))
        expect.table_eq({}, get_specs(CMD))
        expect.table_eq({'Ctrl-Alt-Shift-F11'}, get_specs(with_arg), 'only exact matches are cleared')
    end)
end

function test.clear_unknown_key()
    expect.str_find("Unknown key 'nosuchkey'", run('clear', 'nosuchkey'))
end
