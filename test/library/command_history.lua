config.target = 'core'

local HISTORY_FILE = 'dfhack-config/test_command_history.tmp'

local function with_history_file(contents, fn)
    dfhack.with_finalize(function() os.remove(HISTORY_FILE) end, function()
        local f = assert(io.open(HISTORY_FILE, 'w'))
        f:write(contents)
        f:close()
        fn()
    end)
end

-- each run of a test needs a new history id, since a history is only loaded from its file once
function test.die_is_not_loaded()
    with_history_file('die\nls\n die now\n:die\ndie-hard\nhelp die\n', function()
        local id = 'test_die_load' .. dfhack.getTickCount()
        expect.table_eq({'ls', 'die-hard', 'help die'}, dfhack.getCommandHistory(id, HISTORY_FILE))
    end)
end

function test.die_is_not_added()
    with_history_file('ls\n', function()
        local id = 'test_die_add' .. dfhack.getTickCount()
        dfhack.addCommandToHistory(id, HISTORY_FILE, 'die')
        expect.table_eq({'ls'}, dfhack.getCommandHistory(id, HISTORY_FILE))
        dfhack.addCommandToHistory(id, HISTORY_FILE, 'help die')
        expect.table_eq({'help die', 'ls'}, dfhack.getCommandHistory(id, HISTORY_FILE))
        local lines = {}
        for line in io.lines(HISTORY_FILE) do table.insert(lines, line) end
        expect.table_eq({'help die', 'ls'}, lines)
    end)
end
