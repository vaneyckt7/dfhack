config.target = 'core'

local json = require('json')

function test.decode_file_bom()
    local path = dfhack.getConfigPath() .. '/tmp-json-test.json'
    dfhack.with_finalize(
        function() os.remove(path) end,
        function()
            for _, prefix in ipairs{'', '\xEF\xBB\xBF'} do
                local f = assert(io.open(path, 'wb'))
                f:write(prefix .. '{"a": 1}')
                f:close()
                expect.table_eq({a=1}, json.decode_file(path), ('prefix %q'):format(prefix))
                expect.table_eq({a=1}, json.open(path, true).data, ('prefix %q'):format(prefix))
            end
        end)
end

-- names: the locale's name on Windows, then on Linux, where it exists only if installed
local function expect_round_trip_in_locale(names, decimal_point)
    local saved = os.setlocale(nil, 'numeric')
    if not (os.setlocale(names[1], 'numeric') or os.setlocale(names[2], 'numeric')) then
        expect.ne('windows', dfhack.getOSType(), 'locale not found: ' .. names[1])
        return
    end
    dfhack.with_finalize(
        function() os.setlocale(saved, 'numeric') end,
        function()
            expect.eq('0' .. decimal_point .. '5', tostring(0.5)) -- the locale is in effect
            local text = json.encode({0.5, 10/2, -2, 1e300}, {pretty=false})
            expect.eq('[0.5,5.0,-2,1e+300]', text)
            expect.table_eq({0.5, 5, -2, 1e300}, json.decode(text))
        end)
end

function test.encode_numbers_in_comma_locale()
    expect_round_trip_in_locale({'de-DE', 'de_DE.UTF-8'}, ',')
end

-- Persian's decimal point is two bytes, which Lua's own retry in tonumber cannot read
function test.decode_numbers_in_persian_locale()
    expect_round_trip_in_locale({'fa-IR.utf8', 'fa_IR.UTF-8'}, '\u{66B}')
end
