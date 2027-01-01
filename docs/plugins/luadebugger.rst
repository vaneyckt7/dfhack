luadebugger
===========

.. dfhack-tool::
    :summary: Debug Adapter Protocol server for interactively debugging DFHack Lua code.
    :tags: dev

The ``luadebugger`` plugin hosts a `Debug Adapter Protocol
<https://microsoft.github.io/debug-adapter-protocol/>`__ (DAP) server inside
DFHack so that Lua code running in the game can be debugged interactively from
an external client -- breakpoints, stepping, stack traces, variable
inspection, expression evaluation, and variable assignment are all supported.

The plugin is needed because DFHack's normal UI interaction paths cannot be
used for debugging: they all rely on yielding control back to Dwarf Fortress
so it can render and process input, and that is impossible while Lua is
stopped at a breakpoint. Instead, the plugin listens on a TCP socket
(``127.0.0.1:43030`` by default) and speaks DAP directly, so any DAP-capable
client -- most notably Visual Studio Code -- can attach to a running game.

While stopped at a breakpoint, the simulation thread is blocked in the
debugger, so the game is frozen. This is normal; the game resumes when the
debugger continues execution.

Usage
-----

``luadebugger``
    Show whether the debug server is running, which port it is bound to, and
    whether a client is connected.
``luadebugger status``
    Same as above.
``luadebugger start [port]``
    Start the debug server, listening on ``127.0.0.1:<port>``
    (default ``43030``). The plugin starts the server automatically when it is
    enabled; use this to restart it or change the port.
``luadebugger stop``
    Stop the debug server and disconnect any attached client. If a script is
    paused at a breakpoint, it runs on. The DFHack console and ``dfhack-run``
    each run one command at a time, so the one that started the paused script is
    busy until that script ends. Use the other one: ``dfhack-run luadebugger stop``
    in a terminal, or ``luadebugger stop`` in the DFHack console.
    ``disable luadebugger`` always waits until the client continues or
    disconnects.

The server accepts a single client connection at a time. When a client
attaches, the Lua-side debuggee installs line hooks on the main Lua thread and
on subsequently created coroutines (including coroutines created by
``dfhack.run_script``, ``dfhack.enable_script``, and the Lua interpreter), so
breakpoints apply across the whole Lua environment.

Attaching from VSCode
---------------------

An extension scaffold is provided in ``devtools/vscode-dfhack-lua``. Install
or symlink it into your VSCode extensions directory, then add a launch
configuration::

    {
        "type": "dfhack-lua",
        "request": "attach",
        "name": "Attach to DFHack",
        "host": "127.0.0.1",
        "port": 43030,
        "stopOnEntry": false
    }

With ``stopOnEntry`` set to ``true``, execution pauses on the next Lua line
executed after ``configurationDone``, which is useful for catching script
startup.

Breakpoints set in VSCode are resolved against the chunk name the code was
loaded with (e.g. ``hack/scripts/foo.lua`` style paths used by
``dfhack.script_environment``); paths are normalized and matched by suffix, so
absolute client paths generally match DFHack-internal relative paths.

Attaching with the CLI client
-----------------------------

``devtools/luadebug-cli.py`` is a minimal standalone DAP client::

    python3 devtools/luadebug-cli.py [host] [port]

It accepts commands for breakpoints (``b path:line``), stepping (``n``, ``s``,
``o``), continuing (``c``), pausing, thread listing (``t``), stack traces
(``bt``), variable expansion (``v``), and expression evaluation (``p expr``).

Supported protocol features
---------------------------

- ``initialize``, ``attach``, ``configurationDone``, ``disconnect``,
  ``terminate``
- ``setBreakpoints``, ``setFunctionBreakpoints``,
  ``setExceptionBreakpoints`` (reported but not implemented; exceptions are
  not trapped)
- ``threads``, ``stackTrace``, ``scopes``, ``variables``, ``evaluate``,
  ``setVariable``, ``loadedSources``
- ``continue``, ``next`` (step over), ``stepIn``, ``stepOut``, ``pause``

Notes and limitations
---------------------

- Breakpoints last for one session. VSCode sends its breakpoints again each
  time it attaches.
- Game objects such as units can be expanded to see their fields, but only while
  a script is paused: the running game can free an object at any time. Editing a
  field changes the game.
- A script can keep a game object in a variable after the game deleted it, for
  example a finished job after a ``sleep``. The debugger checks the memory before
  it reads an object or a field, so this does not crash the game. What cannot be
  read is shown as "cannot be read, it may be deleted or not in use".
- Memory of a deleted object that can still be read can hold old or wrong values.
  Units, items, buildings, jobs and other objects that the game keeps in a list
  are shown as "not in the game's list: deleted, or never added" when they are
  not in it. You can expand them, but not edit their fields. An object that the
  script itself just made is also "never added": the debugger cannot tell it from
  a deleted one. An expression can use an object that it makes itself, until that
  object was passed to a function and ``df.delete()`` was used after that, or until
  it was put in another object and taken out again.
- A part of an object, such as ``unit.name``, has no such list. If a script keeps
  only the part, as in ``local name = unit.name``, and the unit is deleted, the
  part can show old or wrong values without a warning. So you can expand such a
  variable, but not edit it: open the part from the unit, or type ``unit.name``.
- Fields that share memory, such as the ``goal_...`` fields in the ``data`` of an
  army controller, can show wrong values too: only one of them is in use.
- Some lists, mostly in the user interface, can only be expanded from
  ``df.global``. Elsewhere they are shown as "cannot be checked".
- Expressions that you type are checked in the same way while they run, so
  ``#unit.name.words`` gives an error if the unit's memory cannot be read. A
  function of DFHack, such as ``dfhack.units.getReadableName(unit)``, refuses an
  object that is not in the game's list, or a part such as ``local name =
  unit.name``: open it from ``df.global`` instead. The same goes for a job that a
  function such as ``dfhack.job.removeJob(job)`` took out of the game's list earlier
  during this pause. An object that is refused here cannot be put in a field of
  another object either. The debugger cannot see everything that a function does: if
  one puts a new object in another object and a later one deletes it there, it still
  counts as safe during that pause. So does an object that a function deleted before
  the debugger ever saw it, if the game still has a pointer to it. Parts with only
  plain values, such as positions, may be passed to a function, but not put in a field
  or a list.
  Lua code that DFHack starts for an expression, such as
  ``dfhack.run_command('...')`` or showing a screen, is not checked.
- A typed expression runs in its own coroutine, so ``debug.traceback()`` does not
  show the paused script. If an expression never finishes, type ``luadebugger
  stop`` in the DFHack console.
- The listener binds to loopback only. Do not expose the port to the network;
  the protocol has no authentication and grants full code execution in the
  Lua environment.
- Only one debug client may be connected at a time. A second client is refused
  while one is connected.
- Lua output produced while a session is attached is mirrored to the client's
  debug console via DAP ``output`` events in addition to the DFHack console.
- ``stepOut`` may not produce a stop event if the stepped-out frame
  immediately returns and its thread finishes.
