-- reads real script files from disk (test/library/helpdb.lua mocks the filesystem)
config.target = 'core'

local helpdb = require('helpdb')
local run_script = dfhack.run_script -- the test runner replaces it while a test runs

local BOM = '\xEF\xBB\xBF'
local DOC = '--[====[\n%s\n====\n\nTags: dev\n\nShort help from doc block.\n]====]\n'

-- script name -> {file contents, expected short help}
local SCRIPTS = {
    ['tmp-helpdb-bom'] = {BOM .. '-- Short help from first line\n' .. DOC, 'Short help from first line.'},
    ['tmp-helpdb-doc'] = {DOC, 'Short help from doc block.'},
    ['tmp-helpdb-bom-doc'] = {BOM .. DOC, 'Short help from doc block.'},
    ['tmp-helpdb-annot'] = {'--@ module = true\n' .. DOC, 'Short help from doc block.'},
    ['tmp-helpdb-bom-annot'] = {BOM .. '--@ module = true\n' .. DOC, 'Short help from doc block.'},
    ['tmp-helpdb-luals'] = {'---@diagnostic disable: missing-fields\n' .. DOC, 'Short help from doc block.'},
    -- '-- @' with a space is a description, not an annotation
    ['tmp-helpdb-at-desc'] = {"-- @user's tool for things\n" .. DOC, "@user's tool for things."},
    ['tmp-helpdb-annot-desc'] = {BOM .. '--@ module = true\n---@diagnostic disable: x\n-- Short help from first line\n' .. DOC, 'Short help from first line.'},
    -- io.lines keeps the CR of a CRLF line outside Windows
    ['tmp-helpdb-crlf-doc'] = {(DOC:gsub('\n', '\r\n')), 'Short help from doc block.'},
    ['tmp-helpdb-crlf'] = {(('-- Short help from first line\n' .. DOC):gsub('\n', '\r\n')), 'Short help from first line.'},
}

-- calls fn with a function that writes a script to a temporary script folder
local function with_script_dir(fn)
    local dir = dfhack.getConfigPath() .. '/tmp-helpdb-test'
    local paths = {}
    local function write_script(name, text)
        local path = ('%s/%s.lua'):format(dir, name)
        local f = assert(io.open(path, 'wb'))
        f:write(text)
        f:close()
        paths[path] = true
    end
    dfhack.filesystem.mkdir_recursive(dir .. '/internal')
    dfhack.filesystem.mkdir(dir .. '/gui')
    dfhack.with_finalize(
        function()
            dfhack.internal.removeScriptPath(dir)
            helpdb.refresh()
            -- Windows cannot delete a file that helpdb left open
            for path in pairs(paths) do expect.true_(os.remove(path)) end
            dfhack.filesystem.rmdir(dir .. '/internal')
            dfhack.filesystem.rmdir(dir .. '/gui')
            dfhack.filesystem.rmdir(dir)
        end,
        function()
            dfhack.internal.addScriptPath(dir)
            fn(write_script)
        end)
end

function test.script_short_help()
    with_script_dir(function(write_script)
        for name, data in pairs(SCRIPTS) do write_script(name, data[1]:format(name)) end
        helpdb.refresh()
        for name, data in pairs(SCRIPTS) do
            expect.true_(helpdb.is_entry(name), name)
            if helpdb.is_entry(name) then
                expect.eq(data[2], helpdb.get_entry_short_help(name), name)
                expect.true_(helpdb.get_entry_tags(name).dev, name)
                expect.true_(helpdb.get_entry_long_help(name):find('Short help from doc block.', 1, true), name)
            end
        end
    end)
end

function test.new_script_gets_entry()
    -- DFHack remembers the scripts it has loaded, so each run needs new names
    local suffix = ('%d-%d'):format(os.time(), dfhack.getTickCount())
    local module = 'gui/tmp-helpdb-module-' .. suffix
    local unavailable = 'tmp-helpdb-unavailable-' .. suffix
    local internal = 'internal/tmp-helpdb-' .. suffix
    local scan = mock.observe_func(dfhack.filesystem.listdir_recursive)
    with_script_dir(function(write_script)
        expect.false_(helpdb.is_entry(module))
        mock.patch(dfhack.filesystem, 'listdir_recursive', scan, function()
            write_script(module, '-- Module help\n--@ module = true\n')
            reqscript(module)
            expect.true_(helpdb.is_entry(module))
            expect.eq('Module help.', helpdb.get_entry_short_help(module))

            -- the tags of a new script count on its first run
            write_script(unavailable, '--[====[\nx\n=\n\nTags: unavailable, armok\n\nHelp.\n]====]\n')
            local set_armok_tools = mock.func()
            mock.patch({
                {dfhack, 'printerr', mock.func()},
                {dfhack.internal, 'setArmokTools', set_armok_tools},
            }, function()
                expect.error_match('run the command again', function() run_script(unavailable) end)
            end)
            expect.eq(1, set_armok_tools.call_count)
            for _, tag in ipairs{'unavailable', 'armok'} do
                local tagged = 0
                for _, name in ipairs(helpdb.get_tag_data(tag)) do
                    if name == unavailable then tagged = tagged + 1 end
                end
                expect.eq(1, tagged, tag)
            end

            write_script(internal, '--@ module = true\n')
            reqscript(internal)
            expect.false_(helpdb.is_entry(internal))

            -- Windows finds these files too, but they are not the names of the scripts
            for _, name in ipairs{module:upper(), './' .. module, 'internal/../' .. module, 'internal\\..\\' .. module} do
                helpdb.add_if_missing(name)
                expect.false_(helpdb.is_entry(name), name)
            end
        end)
        expect.eq(0, scan.call_count, 'a new script does not cause a scan of all scripts')

        -- a script that was loaded before and comes back gets its entry back
        os.remove(dfhack.findScript(module))
        helpdb.refresh()
        expect.false_(helpdb.is_entry(module))
        write_script(module, '-- Restored help\n')
        run_script(module)
        expect.eq('Restored help.', helpdb.get_entry_short_help(module))
    end)
end
