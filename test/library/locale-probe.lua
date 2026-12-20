-- CI probe only (fork branch json-locale-probe-head, the PR head 4b5298d26), never part of a PR:
-- records the locale DF set, then round-trips JSON numbers in every locale the system has
config.target = 'core'

local json = require('json')

local function hex(s) return (s:gsub('.', function(c) return ('%02X'):format(c:byte()) end)) end

function test.record_locale()
    local f = assert(io.open(dfhack.getDFPath() .. '/probe-locale.log', 'w'))
    local function log(...) f:write(table.concat({...}, '\t'), '\n') end
    log('os', dfhack.getOSType())
    log('LC_ALL', tostring(os.setlocale(nil)))
    log('LC_NUMERIC', tostring(os.setlocale(nil, 'numeric')))
    log('tostring(0.5)', tostring(0.5), hex(tostring(0.5)), 'tostring(10/2)', hex(tostring(10/2)))
    local text = json.encode({x=0.5, y=10/2, z=3}, {pretty=false})
    log('json.encode', text)
    local ok, d = pcall(json.decode, text)
    log('decode', tostring(ok), ok and json.encode(d, {pretty=false}) or tostring(d))
    log('tonumber("0.5")', tostring(tonumber('0.5')))
    f:close()
    expect.eq('{"x":0.5,"y":5.0,"z":3}', text)
    expect.true_(ok)
end

function test.sweep_locales()
    local xs = {0.5, 10/2, -2, 1e300, -1.25e-7, 0, 123456.789, 4.9406564584125e-324, 1.7976931348623e308}
    local saved = os.setlocale(nil, 'numeric')
    local f = assert(io.open(dfhack.getDFPath() .. '/probe-sweep.log', 'w'))
    local tried, set, fails, mbfails, dps = 0, 0, 0, 0, {}
    dfhack.with_finalize(
        function() os.setlocale(saved, 'numeric'); f:close() end,
        function()
            assert(os.setlocale('C', 'numeric'))
            local ref_text = json.encode(xs, {pretty=false})
            local ref = json.decode(ref_text)
            f:write('reference\t', ref_text, '\n')
            for line in io.lines(dfhack.getDFPath() .. '/probe-names.txt') do
                local name = line:gsub('%s+$', '')
                -- DF itself sets the UTF-8 code page on Windows; the bare name gets the ANSI one
                local variants = dfhack.getOSType() == 'windows' and {name .. '.utf8', name} or {name}
                for _, v in ipairs(variants) do
                    tried = tried + 1
                    if os.setlocale(v, 'numeric') then
                        set = set + 1
                        local dp = tostring(0.5):match('^0(.-)5$') or ('?' .. tostring(0.5))
                        dps[dp] = (dps[dp] or 0) + 1
                        local text = json.encode(xs, {pretty=false})
                        local ok, back = pcall(json.decode, text)
                        local good = ok and text == ref_text
                        if good then
                            for i = 1, #ref do if back[i] ~= ref[i] then good = false end end
                        end
                        if pcall(json.decode, '[0.5x]') then good = false end
                        -- the PR head can't read decimals back when the decimal point is more than one byte
                        if not good then
                            if #dp > 1 then mbfails = mbfails + 1 else fails = fails + 1 end
                        end
                        if not good or #dp ~= 1 then
                            f:write(('%s\t%s\t%s\t%s\n'):format(v, hex(dp), good and 'ok' or 'FAIL',
                                good and '' or (ok and text or tostring(back))))
                        end
                    end
                end
            end
            local keys = {}
            for k, c in pairs(dps) do keys[#keys + 1] = ('%s x%d'):format(hex(k), c) end
            table.sort(keys)
            f:write(('summary\ttried %d\tset %d\tfails %d\tfails with a multi-byte decimal point %d\n'):format(tried, set, fails, mbfails))
            f:write('decimal points (hex)\t', table.concat(keys, ', '), '\n')
        end)
    expect.lt(100, set, 'too few locales could be set')
    expect.eq(0, fails, 'see probe-sweep.log')
end

-- Linux only: under ps_AF (decimal point U+066B, two bytes) does Lua's own parser still read 0.5,
-- and do DFHack's gui.lua and json/internal.lua still compile?
function test.parser_in_ps_AF()
    if dfhack.getOSType() ~= 'linux' then return end
    local saved = os.setlocale(nil, 'numeric')
    local f = assert(io.open(dfhack.getDFPath() .. '/probe-parser.log', 'w'))
    local results = {}
    dfhack.with_finalize(
        function() os.setlocale(saved, 'numeric'); f:close() end,
        function()
            local name = os.setlocale('ps_AF', 'numeric') or os.setlocale('ps_AF.UTF-8', 'numeric')
            f:write('locale\t', tostring(name), '\ttostring(0.5)\t', hex(tostring(0.5)), '\n')
            local chunk, err = load('return 0.5')
            f:write('load("return 0.5")\t', chunk and 'ok' or tostring(err), '\n')
            for _, path in ipairs{'lua/gui.lua', 'lua/json/internal.lua'} do
                local fn, e = loadfile(dfhack.getHackPath() .. '/' .. path)
                results[path] = fn ~= nil
                f:write(path, '\t', fn and 'compiles' or tostring(e), '\n')
            end
        end)
    expect.true_(results['lua/json/internal.lua'], 'see probe-parser.log')
end
