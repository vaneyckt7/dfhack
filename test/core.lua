config.target = 'core'

local function clean_path(p)
    return dfhack.filesystem.canonicalize(p)
end

local fs = dfhack.filesystem
local old_cwd = clean_path(fs.getcwd())
local function restore_cwd()
    fs.chdir(old_cwd)
end

function test.getDFPath()
    expect.eq(clean_path(dfhack.getDFPath()), old_cwd)
end

function test.get_initial_cwd()
    expect.eq(clean_path(dfhack.filesystem.get_initial_cwd()), clean_path(dfhack.getDFPath()))
end

function test.getDFPath_chdir()
    dfhack.with_finalize(restore_cwd, function()
        fs.chdir('data')
        expect.eq(clean_path(dfhack.getDFPath()), old_cwd)
        expect.ne(clean_path(dfhack.getDFPath()), clean_path(fs.getcwd()))
    end)
end

function test.getHackPath()
    expect.eq(clean_path(dfhack.getHackPath()), clean_path(dfhack.getDFPath() .. '/hack/'))
end

function test.getHackPath_chdir()
    dfhack.with_finalize(restore_cwd, function()
        fs.chdir('hack')
        expect.eq(clean_path(dfhack.getHackPath()), clean_path(old_cwd .. '/hack/'))
        expect.eq(clean_path(dfhack.getHackPath()), clean_path(fs.getcwd()))
    end)
end

-- validates that the size in df.globals.xml is correct
function test.global_table_size()
    local elem_size = df.global_table_entry:sizeof()
    local actual_arr_size = 0
    while df._displace(df.global.global_table[0], actual_arr_size, elem_size).address do
        actual_arr_size = actual_arr_size + 1
    end
    local declared_arr_size = df.global.global_table:sizeof() // elem_size
    expect.eq(declared_arr_size, actual_arr_size,
        ('global_table size mismatch: expected: %d, actual: %d'):format(declared_arr_size, actual_arr_size))
end

function test.script_file_bom()
    local path = dfhack.getConfigPath() .. '/tmp-script-file-test.txt'
    dfhack.with_finalize(
        function()
            os.remove(path)
            package.loaded.tmp_script_file_test = nil
        end,
        function()
            for _, prefix in ipairs{'', '\xEF\xBB\xBF'} do
                for _, first in ipairs{'', '# comment\r\n'} do
                    package.loaded.tmp_script_file_test = nil
                    local f = assert(io.open(path, 'wb'))
                    f:write(prefix .. first .. 'lua package.loaded.tmp_script_file_test=1\r\n')
                    f:close()
                    local output = dfhack.run_command_silent('script', path)
                    local msg = ('prefix %q, first line %q'):format(prefix, first)
                    expect.eq(1, package.loaded.tmp_script_file_test, msg)
                    expect.false_(output:find('not a recognized command', 1, true), msg)
                end
            end
        end)
end

function test.script_dir_option()
    local dir, name = dfhack.getConfigPath(), 'tmp-script-dir-test.txt'
    local path = dir .. '/' .. name
    dfhack.with_finalize(
        function()
            os.remove(path)
            package.loaded.tmp_script_dir_test = nil
        end,
        function()
            local f = assert(io.open(path, 'wb'))
            f:write('lua package.loaded.tmp_script_dir_test=1\n')
            f:close()
            for _, option in ipairs{'-d', '--dir'} do
                package.loaded.tmp_script_dir_test = nil
                local _, status = dfhack.run_command_silent('script', option, dir, name)
                expect.eq(CR_OK, status, option)
                expect.eq(1, package.loaded.tmp_script_dir_test, option)
            end
            local _, status = dfhack.run_command_silent('script', '-d', dir)
            expect.eq(CR_WRONG_USAGE, status, 'missing filename')
        end)
end
