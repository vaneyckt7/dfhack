/*
 * Tells the debugger whether DFHack can read a game object without crashing.
 *
 * A script can hold an object that the game has deleted, and a C++ union has
 * fields that are not in use. Their pointers can point anywhere, and DFHack
 * crashes when it follows one to memory that does not exist. This file looks at
 * each pointer that DFHack would follow, and never follows one without checking
 * it first.
 */

#include "DataDefs.h"
#include "DataIdentity.h"
#include "LuaWrapper.h"
#include "MemAccess.h"

#include <cstdint>
#include <cstring>
#include <filesystem>
#include <iterator>
#include <map>
#include <string>
#include <vector>

#include <lua.h>
#include <lauxlib.h>

#ifdef WIN32
#include <windows.h>
#endif

using namespace DFHack;

static const char *const unreadable = "cannot be read, it may be deleted or not in use";

// The parts of memory that can be read, as far as they were looked up: start address ->
// end address. Two parts can overlap or touch.
static std::map<uintptr_t, uintptr_t> readable_memory;

// Call this when the game may have run since the last check.
void forget_readable_memory() {
    readable_memory.clear();
}

static void look_up_memory(uintptr_t address) {
#ifdef WIN32
    // only the part with this address: all memory of the game takes up to 200 ms
    const DWORD unreadable = PAGE_NOACCESS | PAGE_EXECUTE | PAGE_GUARD;
    MEMORY_BASIC_INFORMATION info;
    if (VirtualQuery((void *)address, &info, sizeof(info)) &&
            info.State == MEM_COMMIT && !(info.Protect & unreadable))
        readable_memory[(uintptr_t)info.BaseAddress] =
            (uintptr_t)info.BaseAddress + info.RegionSize;
#else
    if (!readable_memory.empty())
        return; // it has all parts already
    std::vector<t_memrange> ranges;
    Process::getMemRanges(ranges);
    for (auto &range : ranges)
        if (range.valid && range.read)
            readable_memory[(uintptr_t)range.start] = (uintptr_t)range.end;
#endif
}

// How many bytes can be read from this address on. There can be more after them, in the
// next part of the memory.
static size_t readable_bytes(uintptr_t address) {
    auto known_bytes = [&]() -> size_t {
        auto after = readable_memory.upper_bound(address);
        if (after == readable_memory.begin())
            return 0;
        uintptr_t end = std::prev(after)->second;
        return end > address ? end - address : 0;
    };
    if (size_t bytes = known_bytes())
        return bytes;
    look_up_memory(address);
    return known_bytes();
}

static bool can_read(const void *address, size_t size) {
    auto start = (uintptr_t)address;
    for (size_t done = 0; done < size;) {
        size_t bytes = readable_bytes(start + done);
        if (!bytes)
            return false;
        done += bytes;
    }
    return true;
}

// For std::string, and for the string inside a path.
template<class T>
static bool can_read_string(const T &text) {
    return text.size() <= SIZE_MAX / sizeof(text.data()[0]) &&
        can_read(text.data(), text.size() * sizeof(text.data()[0]));
}

// For text that ends at the first zero byte.
static bool can_read_c_string(const char *text) {
    while (size_t bytes = readable_bytes((uintptr_t)text)) {
        if (memchr(text, 0, bytes))
            return true;
        text += bytes;
    }
    return false;
}

// DFHack finds the class of an object by following its vtable pointer to the
// name that the compiler stored for the class. See Process::doReadClassName.
static bool can_read_class(const void *object) {
    if (!can_read(object, sizeof(void *)))
        return false;
    auto vtable = *(char *const *)object;
    if (!vtable)
        return true;
    // DFHack aborts on a second vtable for a class that it knows. A class has
    // one for each parent class after the first, with an offset that is not 0.
#ifdef WIN32
    if (!can_read(vtable - sizeof(void *), 2 * sizeof(void *)))
        return false;
    auto class_info = *(char **)(vtable - sizeof(void *));
    void *module;
    if (!RtlPcToFileHeader(class_info, &module))
        return true; // DFHack stops here too
    if (!can_read(class_info, 0x10) || *(uint32_t *)(class_info + 4) != 0)
        return false;
    return can_read_c_string((char *)module + *(uint32_t *)(class_info + 0xC) + 0x10);
#else
    if (!can_read(vtable - 2 * sizeof(void *), 3 * sizeof(void *)))
        return false;
    if (*(intptr_t *)(vtable - 2 * sizeof(void *)) != 0)
        return false;
    auto class_info = *(char **)(vtable - sizeof(void *));
    return can_read(class_info, 2 * sizeof(void *)) &&
        can_read_c_string(*(char **)(class_info + sizeof(void *)));
#endif
}

// DFHack only follows a pointer to find the class of the object.
static bool can_read_pointer(const type_identity *target, const void *pointer) {
    return !pointer || !target || target->type() != IDTYPE_CLASS || can_read_class(pointer);
}

static bool can_read_value(const type_identity *type, const void *value) {
    if (!can_read(value, type->byte_size()))
        return false;
    if (type == df::identity_traits<std::string>::get())
        return can_read_string(*(const std::string *)value);
    if (type == df::identity_traits<std::filesystem::path>::get())
        return can_read_string(((const std::filesystem::path *)value)->native());
    if (type == df::identity_traits<char *>::get() ||
            type == df::identity_traits<const char *>::get()) {
        auto text = *(const char *const *)value;
        return !text || can_read_c_string(text);
    }
    // the name of this class differs between DFHack versions
    using pointer_type = decltype(df::identity_traits<int *>::get());
    if (type->type() == IDTYPE_POINTER)
        return can_read_pointer(((pointer_type)type)->getTarget(), *(void *const *)value);
    return type->type() != IDTYPE_CLASS || can_read_class(value);
}

// Follows the naming in IndexFields: a field that has the same name as a field
// of the parent type is called type.field.
static const struct_field_info *find_field(const struct_identity *type, const std::string &name) {
    const std::string prefix = type->getName() + std::string(".");
    const std::string own_name = name.starts_with(prefix) ? name.substr(prefix.size()) : name;
    if (type->getParent())
        if (auto field = find_field(type->getParent(), name))
            return field;
    auto field = type->getFields();
    for (; field && field->mode != struct_field_info::END; field++)
        if (name == field->name || own_name == field->name)
            return field;
    return nullptr;
}

static bool can_read_field(const struct_field_info *field, const uint8_t *object) {
    auto value = object + field->offset;
    switch (field->mode) {
    case struct_field_info::STATIC_STRING:
        return can_read(value, field->count);
    case struct_field_info::PRIMITIVE:
    case struct_field_info::SUBSTRUCT:
        return can_read_value(field->type, value);
    case struct_field_info::POINTER:
        return can_read(value, sizeof(void *)) &&
            can_read_pointer(field->type, *(void *const *)value);
    default:
        return true; // DFHack only computes the address of a list
    }
}

static bool is_list(const type_identity *type) {
    switch (type->type()) {
    case IDTYPE_CONTAINER:
    case IDTYPE_PTR_CONTAINER:
    case IDTYPE_BIT_CONTAINER:
    case IDTYPE_BUFFER:
    case IDTYPE_STL_PTR_VECTOR:
        return true;
    default:
        return false;
    }
}

// True for lists that spread their items over the memory. Finding an item then
// means following pointers that only the standard library knows.
static bool has_scattered_items(const df::container_identity *list) {
    std::string name = list->getFullName();
    for (const char *start : {"deque<", "set<", "map<", "unordered_"})
        if (name.starts_with(start))
            return true;
    return false;
}

// Gives access to the protected item_pointer.
struct list_access : df::container_identity {
    static void *item_address(const df::container_identity *list, const type_identity *item_type,
                              void *object, int index) {
        return (list->*&list_access::item_pointer)(item_type, object, index);
    }
};

static bool holds_pointers(const type_identity *list) {
    return list->type() == IDTYPE_PTR_CONTAINER || list->type() == IDTYPE_STL_PTR_VECTOR;
}

// The items of a deleted list can be gone, and its length can be any number.
static bool can_read_all_items(const df::container_identity *list, const type_identity *item_type,
                               void *object, int length) {
    if (length <= 0)
        return length == 0;
    if (list->type() == IDTYPE_BIT_CONTAINER) // it starts with a pointer to its bits
        return can_read(*(uint8_t **)object, (size_t(length) + 7) / 8);
    if (holds_pointers(list))
        item_type = df::identity_traits<void *>::get();
    return can_read(list_access::item_address(list, item_type, object, 0),
                    length * item_type->byte_size());
}

static bool can_read_item(const df::container_identity *list, const type_identity *item_type,
                          void *object, int index) {
    if (list->type() == IDTYPE_BIT_CONTAINER)
        return can_read(*(uint8_t **)object + index / 8, 1);
    if (holds_pointers(list)) {
        auto item = (void **)list_access::item_address(
            list, df::identity_traits<void *>::get(), object, index);
        return can_read(item, sizeof(void *)) && can_read_pointer(item_type, *item);
    }
    return can_read_value(item_type, list_access::item_address(list, item_type, object, index));
}

// Runs with DFHack's table of types as its first upvalue, which
// get_object_identity needs.
static int push_object_type(lua_State *state) {
    auto type = LuaWrapper::get_object_identity(state, 1, "luadebugger");
    lua_pushlightuserdata(state, const_cast<type_identity *>(type));
    return 1;
}

// The type of the game object at index 1.
static const type_identity *get_object_type(lua_State *state) {
    int top = lua_gettop(state);
    // the functions of a game object have the table of types as first upvalue
    if (!luaL_getmetafield(state, 1, "__index") || !lua_getupvalue(state, -1, 1) ||
            !lua_istable(state, -1))
        luaL_error(state, "game object expected");
    lua_pushcclosure(state, push_object_type, 1);
    lua_pushvalue(state, 1);
    lua_call(state, 1, 1);
    auto type = (const type_identity *)lua_touserdata(state, -1);
    lua_settop(state, top);
    return type;
}

// Lua: debugger_read_problem(object, key, is_live)
// Returns why DFHack cannot safely read object[key], or nil if it can. Without a
// key it is about the object itself. A key is a field name or the index of an
// item. is_live means that the object was reached from df.global. The second result
// is is_live for the values inside the object.
int debugger_read_problem(lua_State *state) {
    auto type = get_object_type(state);
    auto header = LuaWrapper::get_object_ref_header(state, 1);
    auto object = (uint8_t *)header->ptr;
    const char *problem = nullptr;

    // the tag tells which field of a union is in use. DFHack reads 8 bytes of it
    if (header->tag_ptr && !can_read(header->tag_ptr, 8))
        problem = unreadable;
    // the type of a fixed array does not know its size, and its length needs no reading
    else if (type->type() != IDTYPE_BUFFER && !can_read(object, type->byte_size()))
        problem = unreadable;
    else if (is_list(type)) {
        auto list = (const df::container_identity *)type;
        if (has_scattered_items(list)) {
            if (!lua_toboolean(state, 3))
                problem = "cannot be checked, expand it from df.global";
        } else {
            luaL_getmetafield(state, 1, "_field_identity");
            auto item_type = (const type_identity *)lua_touserdata(state, -1);
            if (lua_type(state, 2) == LUA_TNUMBER ? // DFHack also reads list[1.0]
                    !can_read_item(list, item_type, object, lua_tointeger(state, 2)) :
                    !can_read_all_items(list, item_type, object, luaL_len(state, 1)))
                problem = unreadable;
        }
    } else if (type->type() == IDTYPE_STRUCT || type->type() == IDTYPE_CLASS ||
               type->type() == IDTYPE_UNION) {
        if (lua_type(state, 2) == LUA_TSTRING) {
            auto field = find_field((const struct_identity *)type, lua_tostring(state, 2));
            if (field && !can_read_field(field, object))
                problem = unreadable;
        }
    } else if (!lua_isnoneornil(state, 2)) {
        // a reference to a single value: object.value, or object[1] for the next one
        int index = lua_type(state, 2) == LUA_TNUMBER ? lua_tointeger(state, 2) : 0;
        if (!can_read_value(type, object + index * int(type->byte_size())))
            problem = unreadable;
    }
    lua_pushstring(state, problem); // nil if there is none
    // without a tag, nothing tells which field of a union is in use
    bool is_unsure = type->type() == IDTYPE_UNION && !header->tag_ptr;
    lua_pushboolean(state, lua_toboolean(state, 3) && !is_unsure);
    return 2;
}

// Lua: debugger_cast_problem(df.unit._identity, address)
// Returns why df.reinterpret_cast(df.unit, address) can crash, or nil if it cannot: the
// cast already reads the memory at the address to find the class of the object.
int debugger_cast_problem(lua_State *state) {
    auto type = (const type_identity *)lua_touserdata(state, 1);
    auto address = (void *)lua_tointeger(state, 2);
    lua_pushstring(state, can_read_pointer(type, address) ? nullptr : unreadable);
    return 1;
}

// Lua: debugger_field_names(object)
// Returns the names that pairs(object) gives, without reading the object. pairs()
// also reads each value, so this runs it on a stand-in filled with zeros.
int debugger_field_names(lua_State *state) {
    lua_settop(state, 1);
    auto type = get_object_type(state);
    auto header = LuaWrapper::get_object_ref_header(state, 1);
    void *zeros = lua_newuserdata(state, type->byte_size());
    memset(zeros, 0, type->byte_size());
    auto stand_in = (LuaWrapper::DFRefHeader *)lua_newuserdata(state, sizeof(LuaWrapper::DFRefHeader));
    *stand_in = *header;
    stand_in->ptr = zeros;
    lua_getmetatable(state, 1);
    lua_setmetatable(state, 3);

    lua_newtable(state);
    luaL_getmetafield(state, 3, "__pairs");
    lua_pushvalue(state, 3);
    lua_call(state, 1, 3); // 5: next, 6: the stand-in, 7: the last name
    for (int count = 1;; count++) {
        lua_pushvalue(state, 5);
        lua_pushvalue(state, 6);
        lua_pushvalue(state, 7);
        lua_call(state, 2, 1);
        if (lua_isnil(state, -1))
            break;
        lua_pushvalue(state, -1);
        lua_rawseti(state, 4, count);
        lua_replace(state, 7);
    }
    lua_settop(state, 4);
    return 1;
}
