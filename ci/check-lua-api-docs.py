#!/usr/bin/env python3
import os
import re
import sys

LUA_API_CPP = 'library/LuaApi.cpp'
LUA_TOOLS_CPP = 'library/LuaTools.cpp'
DFHACK_LUA = 'library/lua/dfhack.lua'
BUILDINGS_LUA = 'library/lua/dfhack/buildings.lua'
DOCS = 'docs/dev/Lua API.rst'
IS_GITHUB_ACTIONS = bool(os.environ.get('GITHUB_ACTIONS'))

# the docs list object methods as e.g. ``rng:random()``
OBJECT_MODULES = {'info': 'matinfo', 'rng': 'random', 'penarray': 'penarray'}
# old name of dfhack.translation.translateName
UNDOCUMENTED = {'dfhack.TranslateName'}


def read(path):
    with open(path, encoding='utf-8') as f:
        return f.read()


def print_error(message, filename, line):
    print('Error: %s:%i: %s' % (filename, line, message))
    if IS_GITHUB_ACTIONS:
        print('::error file=%s,line=%i::%s' % (filename, line, message))


def get_cpp_functions():
    """Map the Lua name of each function in the tables of LuaApi.cpp to its line; count the lines that can't be read."""
    functions, errors, prefix = {}, 0, None
    # remove the comments and messages, but keep the names in quotes and the line breaks
    text = re.sub(r'("\w+")|"(?:\\.|[^"\\\n])*"|//.*|/\*[\s\S]*?\*/',
        lambda m: m[1] or '\n' * m[0].count('\n'), read(LUA_API_CPP))
    for i, line in enumerate(text.splitlines(), 1):
        table = re.search(r'\b(?:FunctionReg|luaL_Reg)\s+(\w+)\s*\[', line)
        if table:
            # dfhack_module and dfhack_funcs hold dfhack.*, dfhack_gui_module and dfhack_gui_funcs hold dfhack.gui.*
            name = re.fullmatch(r'dfhack_(?:(\w+)_)?(?:module|funcs)', table[1])
            if name:
                prefix = 'dfhack.%s.' % name[1] if name[1] else 'dfhack.'
            else:
                print_error('expected a table name like dfhack_<module>_funcs, got ' + table[1], LUA_API_CPP, i)
                errors += 1
        elif line.strip().startswith('};'):
            prefix = None
        elif prefix and not re.match(r'\s*(\{ *NULL|$)', line):
            # WRAPM(Module, name), WRAP(name), WRAPN(name, function) or { "name", function }
            names = re.findall(r'(?:^|[)}]\s*,)\s*(?:WRAPM(?:_D)?\(\w+, *|[A-Z_]+\(|\{ *")(\w+)', line)
            for name in names:
                functions[prefix + name] = i
            if not names:
                print_error('cannot read the function name: ' + line.strip(), LUA_API_CPP, i)
                errors += 1
    return functions, errors


def get_other_functions():
    """Get the Lua names of the functions that are not in the tables of LuaApi.cpp."""
    return ({'dfhack.' + name for name in re.findall(r'"(\w+)"', read(LUA_TOOLS_CPP))}
        | set(re.findall(r'^(?:function )?(dfhack(?:\.\w+)+)', read(DFHACK_LUA), re.M))
        | {'dfhack.' + name for name in re.findall(r'^function (buildings\.\w+)', read(BUILDINGS_LUA), re.M)}
        | {'dfhack.event.new'})


def get_documented_functions():
    """Map the Lua name of each function that has its own list item in the docs to its line."""
    functions = {}
    for i, line in enumerate(read(DOCS).splitlines(), 1):
        if not re.match(r'\s*\* ``', line):
            continue
        for name in re.findall(r'``(dfhack(?:\.\w+)+)[({]', line):
            functions[name] = i
        for obj, name in re.findall(r'\b(\w+):(\w+)\(', line):
            if obj in OBJECT_MODULES:
                functions['dfhack.%s.%s' % (OBJECT_MODULES[obj], name)] = i
    return functions


def main():
    """Check that the functions in LuaApi.cpp are in the Lua API docs, and that the functions in the docs exist"""
    cpp, errors = get_cpp_functions()
    documented = get_documented_functions()
    for name, line in cpp.items():
        # names with a leading underscore are internal
        if name not in documented and name not in UNDOCUMENTED and '._' not in name:
            print_error('%s is missing from %s' % (name, DOCS), LUA_API_CPP, line)
            errors += 1
    other = get_other_functions()
    for name, line in documented.items():
        if name not in cpp and name not in other:
            print_error('%s is documented but does not exist' % name, DOCS, line)
            errors += 1
    return errors


if __name__ == '__main__':
    sys.exit(min(100, main()))
