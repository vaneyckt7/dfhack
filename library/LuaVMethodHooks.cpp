/*
https://github.com/peterix/dfhack
Copyright (c) 2009-2012 Petr Mrázek (peterix@gmail.com)

This software is provided 'as-is', without any express or implied
warranty. In no event will the authors be held liable for any
damages arising from the use of this software.

Permission is granted to anyone to use this software for any
purpose, including commercial applications, and to alter it and
redistribute it freely, subject to the following restrictions:

1. The origin of this software must not be misrepresented; you must
not claim that you wrote the original software. If you use this
software in a product, an acknowledgment in the product documentation
would be appreciated but is not required.

2. Altered source versions must be plainly marked as such, and
must not be misrepresented as being the original software.

3. This notice may not be removed or altered from any source
distribution.
*/

#include "LuaVMethodHooks.h"

#include "Core.h"
#include "LuaTools.h"
#include "LuaWrapper.h"

#include <cstring>
#include <map>
#include <memory>
#include <mutex>
#include <shared_mutex>

using namespace DFHack;
using namespace DFHack::vmethod_hooks;

/*
 * One link per (class, vmethod) that has had a Lua handler. Links live until
 * the library unloads, so a call that read the vtable on another thread just
 * before its handler was removed still finds its link and last chain.
 *
 * Removing a handler while a call through its link runs on the thread that
 * holds Core leaves the link applied until that call returns, so the handler's
 * next() can read the link's chain, which VTableInterpose keeps up to date.
 */
struct DFHack::vmethod_hooks::hook_link {
    const vmethod_hook_desc *desc;
    const virtual_identity *host;
    std::string name;
    alignas(void*) char chain[METHOD_POINTER_SIZE] = {};
    // the chain when the link was last removed: removing it clears chain
    alignas(void*) char last_chain[METHOD_POINTER_SIZE] = {};
    bool was_removed = false;
    // calls through the link in progress on the thread that holds Core
    int core_calls = 0;
    VMethodInterposeLinkBase interpose;
    std::atomic<bool> has_handler{false};
    // a handler's error is printed once, not on every call, until the handlers change
    bool error_shown = false;

    hook_link(const vmethod_hook_desc *desc, const virtual_identity *host, std::string name)
        : desc(desc), host(host), name(std::move(name)),
          interpose(host, desc->vmethod_idx, desc->hook_fn, chain, 0, this->name.c_str())
    {}
};

static std::shared_mutex links_mutex;
// remove_all removes the interposes before Core goes away, so destroying the links patches nothing
static std::map<std::pair<const struct_identity*, const vmethod_hook_desc*>, std::unique_ptr<hook_link>> links;

/*
 * Every link of a vmethod has the same hook function, so a call that comes
 * from one link's chain (a subclass hook) into a superclass hook reaches the
 * hook function again with the same object. next_guard marks that, and the
 * next call then belongs to the nearest superclass with a link. Any other call
 * belongs to the nearest link from the object's own class up.
 */
static thread_local struct { void *self; hook_link *lk; } pending = {nullptr, nullptr};

// The nearest applied link from id up, else, if removed_ok, the nearest removed
// one, for a call that read the vtable just before the removal
static hook_link *find_link(const struct_identity *id, const vmethod_hook_desc *desc, void *chain_out, bool removed_ok)
{
    std::shared_lock lock(links_mutex);
    hook_link *removed = nullptr;
    for (; id; id = id->getParent()) {
        auto it = links.find({id, desc});
        if (it == links.end())
            continue;
        hook_link *lk = it->second.get();
        if (lk->interpose.is_applied()) {
            memcpy(chain_out, lk->chain, METHOD_POINTER_SIZE);
            return lk;
        }
        if (!removed && removed_ok && lk->was_removed)
            removed = lk;
    }
    if (removed)
        memcpy(chain_out, removed->last_chain, METHOD_POINTER_SIZE);
    return removed;
}

hook_link *vmethod_hooks::enter(const vmethod_hook_desc *desc, void *self, void *chain_out)
{
    const struct_identity *parent = nullptr;
    if (pending.lk && pending.self == self && pending.lk->desc == desc) {
        parent = pending.lk->host->getParent();
        pending = {nullptr, nullptr};
    }
    auto own = virtual_identity::get((virtual_ptr)self);
    hook_link *lk = nullptr;
    // A call from the chain reaches an applied link above. A call on self made
    // while next() runs that is not from the chain may find none there.
    if (parent)
        lk = find_link(parent, desc, chain_out, false);
    if (!lk)
        lk = find_link(own, desc, chain_out, false);
    // a call that read the vtable on another thread just before a removal
    if (!lk && parent)
        lk = find_link(parent, desc, chain_out, true);
    if (!lk)
        lk = find_link(own, desc, chain_out, true);
    if (lk)
        return lk;

    // the hook function only gets into vtables through a link
    fmt::print(stderr, "vmethod hook: no link for a call on {}\n", fmt::ptr(self));
    fflush(stderr);
    abort();
}

void vmethod_hooks::next_chain(hook_link *lk, void *chain)
{
    std::shared_lock lock(links_mutex);
    // links removed or added below lk since the call started change lk's chain
    if (lk->interpose.is_applied())
        memcpy(chain, lk->chain, METHOD_POINTER_SIZE);
    else if (lk->was_removed) // calls on other threads do not keep lk applied
        memcpy(chain, lk->last_chain, METHOD_POINTER_SIZE);
}

// The caller holds links_mutex exclusively
static void remove_link(hook_link *lk)
{
    if (lk->interpose.is_applied()) {
        memcpy(lk->last_chain, lk->chain, METHOD_POINTER_SIZE);
        lk->was_removed = true;
    }
    lk->interpose.remove();
}

call_guard::call_guard(hook_link *lk)
    : lk(Core::noInstance() || !Core::getInstance().isSuspended() ? nullptr : lk)
{
    if (this->lk)
        this->lk->core_calls++;
}

call_guard::~call_guard()
{
    if (!lk || --lk->core_calls > 0 || lk->has_handler)
        return;
    // the handler was removed during the call
    std::unique_lock lock(links_mutex);
    remove_link(lk);
}

next_guard::next_guard(hook_link *lk, void *self)
    : saved_self(pending.self), saved_link(pending.lk)
{
    pending = {self, lk};
}

next_guard::~next_guard()
{
    pending = {saved_self, saved_link};
}

static int hooks_token = 0;

// The registry table of handlers, keyed by link
static void push_hooks_table(lua_State *L)
{
    if (lua_rawgetp(L, LUA_REGISTRYINDEX, &hooks_token) != LUA_TNIL)
        return;
    lua_pop(L, 1);
    lua_newtable(L);
    lua_pushvalue(L, -1);
    lua_rawsetp(L, LUA_REGISTRYINDEX, &hooks_token);
}

lua_result vmethod_hooks::call_lua(hook_link *lk, lua_CFunction body, void *frame)
{
    // a call that started before remove_all may still be running
    if (!lk->has_handler || Core::noInstance())
        return lua_result::not_run;
    auto &core = Core::getInstance();
    if (!core.isSuspended())
        return lua_result::not_run;

    lua_State *L = core.getLuaState();
    // a C++ caller may come from a Lua function that used its stack up
    if (!lua_checkstack(L, 10))
        return lua_result::not_run;
    int top = lua_gettop(L);

    // stays on the stack until it is cleared, so no closure can see a dead frame
    auto cell = static_cast<void**>(lua_newuserdata(L, sizeof(void*)));
    *cell = frame;

    lua_rawgetp(L, LUA_REGISTRYINDEX, &LuaWrapper::DFHACK_TYPETABLE_TOKEN);
    lua_pushlightuserdata(L, nullptr);
    lua_pushfstring(L, "%s()", lk->name.c_str());
    lua_pushvalue(L, top + 1);
    lua_pushcclosure(L, body, 4);

    push_hooks_table(L);
    lua_rawgetp(L, -1, lk);
    lua_remove(L, -2);

    // calls the handler makes are not from the chain of a next() that is running
    next_guard no_pending(nullptr, nullptr);
    bool ok = Lua::SafeCall(core.getConsole(), L, 1, 0, !lk->error_shown);
    lk->error_shown |= !ok;
    *cell = nullptr;
    lua_settop(L, top);
    return ok ? lua_result::ok : lua_result::failed;
}

void *vmethod_hooks::get_frame(lua_State *L)
{
    void *frame = *static_cast<void**>(lua_touserdata(L, LuaWrapper::UPVAL_CONTAINER_ID));
    if (!frame)
        luaL_error(L, "%s: next called after the handler returned",
                   lua_tostring(L, LuaWrapper::UPVAL_METHOD_NAME));
    return frame;
}

void vmethod_hooks::push_sibling(lua_State *L, lua_CFunction fn)
{
    for (int i = 1; i <= 4; i++)
        lua_pushvalue(L, lua_upvalueindex(i));
    lua_pushcclosure(L, fn, 4);
}

static const vmethod_hook_desc *find_method(lua_State *L, const virtual_identity *id, const char *name)
{
    for (const struct_identity *cls = id; cls; cls = cls->getParent()) {
        for (auto f = cls->getFields(); f && f->mode != struct_field_info::END; ++f) {
            if (f->mode != struct_field_info::OBJ_METHOD || strcmp(f->name, name) != 0)
                continue;
            auto fn = static_cast<const function_identity_base*>(f->type);
            auto desc = fn ? fn->getVMethodHook() : nullptr;
            if (!desc || desc->vmethod_idx < 0)
                luaL_error(L, "%s.%s is not a virtual method that Lua can handle", id->getName(), name);
            return desc;
        }
    }
    luaL_error(L, "%s has no method %s", id->getName(), name);
    return nullptr;
}

int vmethod_hooks::set_hook(lua_State *L)
{
    if (!Lua::IsCoreContext(L))
        luaL_error(L, "vmethod hooks can only be set from the core context");
    auto id = dynamic_cast<const virtual_identity*>(
        LuaWrapper::get_object_identity(L, 1, "dfhack.internal.setVMethodHook()", true));
    if (!id)
        luaL_argerror(L, 1, "class type expected");
    const char *name = luaL_checkstring(L, 2);
    bool enable = !lua_isnil(L, 3);
    if (enable)
        luaL_checktype(L, 3, LUA_TFUNCTION);
    lua_settop(L, 3);

    auto desc = find_method(L, id, name);

    hook_link *lk;
    {
        std::unique_lock lock(links_mutex);
        auto it = links.find({id, desc});
        if (it == links.end()) {
            if (!enable)
                return 0;
            it = links.emplace(std::make_pair(id, desc),
                std::make_unique<hook_link>(desc, id, fmt::format("{}.{}", id->getName(), name))).first;
        }
        lk = it->second.get();
    }

    push_hooks_table(L);
    lua_pushvalue(L, 3);
    lua_rawsetp(L, -2, lk);
    lk->has_handler = enable;
    lk->error_shown = false;

    bool ok = true;
    {
        // patching takes the exclusive lock so no call looks up links meanwhile
        std::unique_lock lock(links_mutex);
        if (enable)
            ok = lk->interpose.apply();
        else if (lk->core_calls == 0)
            remove_link(lk);
    }
    if (!ok) {
        lk->has_handler = false;
        lua_pushnil(L);
        lua_rawsetp(L, -2, lk);
        luaL_error(L, "could not hook %s", lk->name.c_str());
    }
    return 0;
}

void vmethod_hooks::remove_all()
{
    std::unique_lock lock(links_mutex);
    for (auto &[_, lk] : links) {
        lk->has_handler = false;
        remove_link(lk.get());
    }
}
