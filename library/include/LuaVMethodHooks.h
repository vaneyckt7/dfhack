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

#pragma once

#include "DataFuncs.h"
#include "VTableInterpose.h"

#include <optional>
#include <tuple>
#include <utility>

/*
 * Lua handlers for virtual methods (dfhack.hook_vmethod).
 *
 * A vtable can only hold a pointer to compiled code, so every vmethod in the
 * data definitions gets one hook function at compile time (the METHOD macro
 * in DataStaticsFields.inc). The same hook function goes into the vtable of
 * every class that has a handler for that vmethod, so at run time it looks up
 * which hook the call belongs to from the object it was called on, and then
 * calls the Lua handler and the rest of the interpose chain.
 */

namespace DFHack {
    struct vmethod_hook_desc {
        const virtual_identity *cls;  // class that declares the vmethod
        int vmethod_idx;              // -1 if the method is not virtual
        void *hook_fn;                // code to put into vtables
    };

    namespace vmethod_hooks {
        struct hook_link;

        // The hook that this call of desc's hook function on self belongs to. Copies the
        // pointer to method of the next function in its chain to chain_out, so the call
        // keeps it if the hook is removed meanwhile.
        DFHACK_EXPORT hook_link *enter(const vmethod_hook_desc *desc, void *self, void *chain_out);
        // Updates chain, which enter gave, to where lk's chain leads now, if lk is applied
        DFHACK_EXPORT void next_chain(hook_link *lk, void *chain);

        // While alive on the thread that holds Core, removing lk's handler leaves lk
        // applied, and the last guard of lk removes it
        class DFHACK_EXPORT call_guard {
            hook_link *lk;
        public:
            explicit call_guard(hook_link *lk);
            ~call_guard();
            call_guard(const call_guard&) = delete;
            call_guard &operator=(const call_guard&) = delete;
        };

        // While alive, a call of the same hook function on self continues lk's chain
        class DFHACK_EXPORT next_guard {
            void *saved_self;
            hook_link *saved_link;
        public:
            next_guard(hook_link *lk, void *self);
            ~next_guard();
        };

        enum class lua_result { not_run, ok, failed };
        // Runs body (a closure with method-wrapper upvalues, see LuaWrapper.h) with
        // lk's Lua handler as its argument, if this thread may run Lua and lk has a
        // handler. Errors are printed.
        DFHACK_EXPORT lua_result call_lua(hook_link *lk, lua_CFunction body, void *frame);
        // In body or a closure it made: the frame, or a Lua error once call_lua returned
        DFHACK_EXPORT void *get_frame(lua_State *L);
        // In body: pushes a closure of fn with the same upvalues
        DFHACK_EXPORT void push_sibling(lua_State *L, lua_CFunction fn);

        // dfhack.internal.setVMethodHook(class, method name, function or nil)
        DFHACK_EXPORT int set_hook(lua_State *L);
        // Removes every hook; called by Core::Shutdown while it can still patch vtables
        DFHACK_EXPORT void remove_all();
    }

    template<typename T> struct vmethod_sig {
        static constexpr bool hookable = false;
    };

    template<typename RT, class CT, typename... AT> requires df::isPrimitive<RT>
    struct vmethod_sig<RT (CT::*)(AT...)> {
        static constexpr bool hookable = std::is_polymorphic_v<CT> &&
            std::is_convertible_v<decltype(&CT::_identity), const virtual_identity*>;
        using ret = RT;
        using cls = CT;
        using args = std::tuple<AT...>;
    };

    template<typename RT, class CT, typename... AT> requires df::isPrimitive<RT>
    struct vmethod_sig<RT (CT::*)(AT...) const> : vmethod_sig<RT (CT::*)(AT...)> {};

    template<auto MP, typename T = decltype(MP), typename Args = typename vmethod_sig<T>::args>
    struct vmethod_hook;

    // Deriving from the class gives hook() the calling convention of the vmethod
    template<auto MP, typename T, typename... AT>
    struct vmethod_hook<MP, T, std::tuple<AT...>> : vmethod_sig<T>::cls {
        using CT = typename vmethod_sig<T>::cls;
        using RT = typename vmethod_sig<T>::ret;
        using value_t = std::conditional_t<std::is_void_v<RT>, bool, RT>;

        static inline vmethod_hook_desc desc{};

        struct frame {
            CT *self;
            T chain;
            vmethod_hooks::hook_link *lk;
            std::tuple<AT&...> args;
            std::optional<value_t> result, next_result;
        };

        RT hook(AT... args) { return run(this, args...); }

        static RT call_next(frame &f, AT&... args) {
            T chain = f.chain;
            vmethod_hooks::next_chain(f.lk, &chain);
            vmethod_hooks::next_guard guard(f.lk, f.self);
            if constexpr (std::is_void_v<RT>) {
                (f.self->*chain)(args...);
                f.next_result = true;
            } else {
                RT rv = (f.self->*chain)(args...);
                f.next_result = rv;
                return rv;
            }
        }

        static RT run(CT *self, AT&... args) {
            T chain{};
            static_assert(sizeof(T) == METHOD_POINTER_SIZE);
            vmethod_hooks::hook_link *lk = vmethod_hooks::enter(&desc, self, &chain);
            vmethod_hooks::call_guard guard(lk);
            frame f{self, chain, lk, {args...}};
            auto res = vmethod_hooks::call_lua(lk, &body, &f);
            // after a Lua error, keep the result of the original if the handler got it
            if (res != vmethod_hooks::lua_result::ok && !f.next_result)
                return call_next(f, args...);
            auto &rv = res == vmethod_hooks::lua_result::ok ? f.result : f.next_result;
            if constexpr (!std::is_void_v<RT>)
                return *rv;
        }

        template<typename A>
        static void push_arg(lua_State *L, std::remove_reference_t<A> &arg) {
            if constexpr (std::is_reference_v<A>) {
                auto ptr = &arg;
                df::detail::marshal_to_lua(L, ptr);
            } else
                df::detail::marshal_to_lua(L, arg);
        }

        // Calls handler(next, self, args...) and keeps what it returns
        static int body(lua_State *L) {
            auto &f = *static_cast<frame*>(vmethod_hooks::get_frame(L));
            if (!lua_checkstack(L, 10 + sizeof...(AT)))
                DFHack::LuaWrapper::field_error(L, DFHack::LuaWrapper::UPVAL_METHOD_NAME, "stack overflow", "invoke");
            lua_pushvalue(L, 1);
            vmethod_hooks::push_sibling(L, &next);
            df::detail::marshal_to_lua(L, f.self);
            std::apply([L](auto&... a) { (push_arg<AT>(L, a), ...); }, f.args);
            lua_call(L, 2 + sizeof...(AT), 1);
            if constexpr (std::is_void_v<RT>)
                f.result = true;
            else
                f.result = df::get_from_lua_state<RT>(L, -1);
            return 0;
        }

        // next(args...) from the handler: the rest of the chain, ending in the original
        static int next(lua_State *L) {
            using DFHack::LuaWrapper::field_error;
            using DFHack::LuaWrapper::UPVAL_METHOD_NAME;
            auto &f = *static_cast<frame*>(vmethod_hooks::get_frame(L));
            if (lua_gettop(L) != int(sizeof...(AT)))
                field_error(L, UPVAL_METHOD_NAME, "invalid argument count", "invoke");
            try {
                df::call_and_push<RT, AT...>(L, 1, [&f](AT... a) -> RT { return call_next(f, a...); });
            }
            catch (Error::All &e) {
                field_error(L, UPVAL_METHOD_NAME, e.what(), "invoke");
            }
            catch (std::exception &e) {
                std::string tmp = fmt::format("C++ exception: {}", e.what());
                field_error(L, UPVAL_METHOD_NAME, tmp.c_str(), "invoke");
            }
            return 1;
        }
    };

    template<auto MP>
    class vmethod_identity : public df::function_identity<decltype(MP)> {
    public:
        vmethod_identity() : df::function_identity<decltype(MP)>(MP, {}, false) {
            using H = vmethod_hook<MP>;
            H::desc.cls = &H::CT::_identity;
            H::desc.vmethod_idx = is_vmethod_pointer(MP) ? vmethod_pointer_to_idx(MP) : -1;
            H::desc.hook_fn = method_pointer_to_addr(&H::hook);
        }
        const vmethod_hook_desc *getVMethodHook() const override { return &vmethod_hook<MP>::desc; }
    };

    template<auto MP>
    inline function_identity_base *wrap_method()
    {
        if constexpr (vmethod_sig<decltype(MP)>::hookable)
            return new vmethod_identity<MP>();
        else
            return df::wrap_function(MP);
    }
}
