-- CI probe only (fork branch json-locale-probe): records the locale DF itself set from the environment
config.target = 'core'

local json = require('json')

function test.record_locale()
    local f = assert(io.open(dfhack.getDFPath() .. '/probe-locale.log', 'w'))
    local function log(...) f:write(table.concat({...}, '\t'), '\n') end
    log('os', dfhack.getOSType())
    log('LC_ALL', tostring(os.setlocale(nil)))
    log('LC_NUMERIC', tostring(os.setlocale(nil, 'numeric')))
    log('tostring(0.5)', tostring(0.5), 'tostring(10/2)', tostring(10/2), 'tostring(3)', tostring(3))
    log('%.3f', ('%.3f'):format(0.5))
    log('stock encoder (tostring) would write', '{"x":' .. tostring(0.5) .. ',"y":' .. tostring(10/2) .. ',"z":3}')
    local text = json.encode({x=0.5, y=10/2, z=3}, {pretty=false})
    log('json.encode on this branch', text)
    local ok, d = pcall(json.decode, text)
    log('decode', tostring(ok), ok and json.encode(d, {pretty=false}) or tostring(d))
    local ok2, err2 = pcall(json.decode, '{"x":' .. tostring(0.5) .. '}')
    log('decode of stock output', tostring(ok2), tostring(err2))
    log('tonumber("0.5")', tostring(tonumber('0.5')), 'tonumber("0,5")', tostring(tonumber('0,5')))
    f:close()
    expect.eq('0,5', tostring(0.5), 'DF took a comma locale from the environment')
    expect.eq('{"x":0.5,"y":5.0,"z":3}', text)
end
