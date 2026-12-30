config.target = 'core'

local fs = dfhack.filesystem

function test.listdir_recursive_without_prefix()
    for _,dir in ipairs{'hack/lua', 'hack/lua/', './hack/lua', 'hack/../hack/lua'} do
        local prefixed = fs.listdir_recursive(dir)
        local unprefixed = fs.listdir_recursive(dir, nil, false)
        expect.lt(0, #prefixed)
        expect.eq(#prefixed, #unprefixed)
        local root = dir:endswith('/') and dir or dir .. '/'
        for i,entry in ipairs(prefixed) do
            expect.eq(entry.path, root .. unprefixed[i].path)
            expect.eq(entry.isdir, unprefixed[i].isdir)
            expect.eq(entry.isdir, fs.isdir(entry.path))
        end
    end
end
