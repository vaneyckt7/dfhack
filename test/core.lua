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

-- validates that the size in df.dfhack.xml is correct
function test.global_table_size()
    local memscan = require('memscan')
    local elem_size = df.global_table_entry:sizeof()
    local names = {}
    local entry = df.global.global_table[0]
    while entry.address do
        table.insert(names, memscan.read_c_string(entry.name))
        entry = df._displace(entry, 1, elem_size)
    end
    local declared_arr_size = df.global.global_table:sizeof() // elem_size
    expect.eq(declared_arr_size, #names,
        ('global_table size mismatch: expected: %d, actual: %d, symbols:\n%s\n'):format(
            declared_arr_size, #names, table.concat(names, '\n')))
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
