// Objects that lie over the border of two parts of the memory. DFHack builds its C++
// tests only on Linux, so this does not run the Windows lookup.

#ifdef NDEBUG
#undef NDEBUG
#endif

#include "DataDefs.h"
#include "df/unit.h"

#include <cassert>
#include <cstdint>
#include <cstring>

#include <lua.h>
#include <lauxlib.h>
#include <sys/mman.h>
#include <unistd.h>

void forget_readable_memory();
int debugger_cast_problem(lua_State *state);

static bool can_cast(lua_State *state, void *address) {
    forget_readable_memory();
    lua_pushcfunction(state, debugger_cast_problem);
    lua_pushlightuserdata(state, (void *)&df::unit::_identity);
    lua_pushinteger(state, (intptr_t)address);
    lua_call(state, 2, 1);
    bool result = lua_isnil(state, -1);
    lua_pop(state, 1);
    return result;
}

int main() {
    lua_State *state = luaL_newstate();
    size_t size = getpagesize();
    // three parts: read and write, only read, no access
    auto memory = (char *)mmap(nullptr, 3 * size, PROT_READ | PROT_WRITE,
                               MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    assert(memory != MAP_FAILED);
    char *border = memory + size, *end = memory + 2 * size;

    memset(end - 2, 'x', 2);
    assert(mprotect(border, size, PROT_READ) == 0);
    assert(mprotect(end, size, PROT_NONE) == 0);

    // the vtable pointer of the object
    assert(can_cast(state, border - 4));    // null
    assert(!can_cast(state, end - 4));
    assert(!can_cast(state, end));

    // the name of its class: object -> vtable, after an offset and the class info -> name
    auto object = (void **)memory;
    object[0] = &object[3];
    object[2] = &object[4];
    object[5] = border - 1;
    border[-1] = 'x';                       // its zero byte is after the border
    assert(can_cast(state, object));
    object[5] = end - 2;                    // no zero byte
    assert(!can_cast(state, object));
    lua_close(state);
}
