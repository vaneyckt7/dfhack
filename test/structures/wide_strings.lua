config.target = 'core'

local utils = require('utils')

-- wchar_t is UTF-16 on Windows and UTF-32 elsewhere
local WCHAR = dfhack.getOSType() == 'windows' and 'uint16_t' or 'uint32_t'

-- calls fn with a ptr-wstring that points at the given code units
local function with_wide_buffer(units, fn)
    local buf = df.new(WCHAR, #units + 1)
    local holder = df.new('ptr-wstring')
    dfhack.with_finalize(function() df.delete(holder); df.delete(buf) end, function()
        for i, unit in ipairs(units) do
            buf[i - 1] = unit
        end
        buf[#units] = 0
        df.reinterpret_cast('uintptr_t', holder).value = utils.addressof(buf)
        fn(holder)
    end)
end

function test.wstring_starts_empty()
    dfhack.with_temp_object(df.new('wstring'), function(s)
        expect.eq(s.value, '')
    end)
end

function test.wstring_round_trip()
    dfhack.with_temp_object(df.new('wstring'), function(s)
        s.value = 'caf\130 \1'
        expect.eq(s.value, 'caf\130 \1')
    end)
end

function test.wstring_round_trip_all_bytes()
    local bytes = {}
    for i = 0, 255 do
        bytes[#bytes + 1] = string.char(i)
    end
    local all = table.concat(bytes)
    dfhack.with_temp_object(df.new('wstring'), function(s)
        s.value = all
        expect.eq(s.value, all)
    end)
end

function test.wstring_line_breaks()
    with_wide_buffer({0x61, 0x09, 0x62, 0x0D, 0x0A, 0x63}, function(p)
        expect.eq(p.value, 'a\tb\r\nc')
    end)
end

function test.wstring_no_arrays()
    expect.error_match('Cannot allocate arrays of', function() df.new('wstring', 2) end)
    expect.error_match('Cannot allocate arrays of', function() df.new('string', 2) end)
end

function test.wstring_write_rejects_non_string()
    dfhack.with_temp_object(df.new('wstring'), function(s)
        expect.error_match('string expected', function() s.value = {} end)
    end)
end

function test.ptr_wstring_null()
    dfhack.with_temp_object(df.new('ptr-wstring'), function(p)
        expect.nil_(p.value)
    end)
end

function test.ptr_wstring_read()
    -- e-acute is 130 and the smiley is 1 in CP437
    with_wide_buffer({0x63, 0x61, 0x66, 0xE9, 0x20, 0x263A}, function(p)
        expect.eq(p.value, 'caf\130 \1')
    end)
end

function test.ptr_wstring_empty()
    with_wide_buffer({}, function(p)
        expect.eq(p.value, '')
    end)
end

function test.ptr_wstring_unmapped_character()
    with_wide_buffer({0x4E2D, 0x41}, function(p)
        expect.eq(p.value, '?A')
    end)
end

function test.ptr_wstring_character_outside_bmp()
    -- U+1F600 is a surrogate pair in UTF-16 and must become one '?'
    local units = WCHAR == 'uint16_t' and {0xD83D, 0xDE00, 0x41} or {0x1F600, 0x41}
    with_wide_buffer(units, function(p)
        expect.eq(p.value, '?A')
    end)
end

function test.ptr_wstring_write_fails()
    with_wide_buffer({0x41}, function(p)
        expect.error_match('raw pointer string', function() p.value = 'B' end)
        expect.eq(p.value, 'A')
    end)
end
