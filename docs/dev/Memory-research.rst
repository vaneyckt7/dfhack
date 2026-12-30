.. _memory-research:

###############
Memory research
###############

There are a variety of tools that can be used to analyze DF memory - some are
listed here. Note that some of these may be old and unmaintained. If you aren't
sure what tool would be best for your purposes, feel free to ask for advice (on
IRC, Bay12, etc.).

.. contents:: Contents
  :local:


Cross-platform tools
====================

Ghidra
------

Ghidra is a cross-platform reverse-engineering framework (written in Java)
available at https://ghidra-sre.org. It supports analyzing both 32-bit and
64-bit executables for all supported DF platforms. There are some custom DFHack
Ghidra scripts available in the `df_misc`_ repo (in the ``ghidra`` folder).

To import the names and types that DFHack knows into Ghidra:

1. Get the DFHack source code (see `compile-how-to-get-the-code`), at a version
   that supports your DF version, and install the Perl modules listed in
   `build-dependencies`.
2. In the ``library/xml`` folder, run ``perl ./codegen.pl``. This writes
   ``codegen/codegen.out.xml``. Perl needs the ``./`` to find the other files of
   the script.
3. Copy ``ghidra/import_df_structures.java`` from `df_misc`_ to the
   ``ghidra_scripts`` folder in your home folder.
4. Import ``Dwarf Fortress.exe`` into a new Ghidra project and open it. (In the
   Linux executable, ``dwarfort``, the script adds the types and labels the
   globals with DF's own names, but it does not name the virtual methods or set
   the types of the globals yet.) Answer "No" when Ghidra asks to analyze it: the
   script needs an executable that has not been analyzed yet.
5. Open :menuselection:`Window --> Script Manager` and run
   ``import_df_structures.java`` from the ``DFHack`` category. Select
   ``codegen.out.xml`` from step 2 and then ``library/xml/symbols.xml`` when it
   asks for them. The comment at the top of the script explains how to skip these
   questions.
6. When the script is done, run :menuselection:`Analysis --> Auto Analyze`. This
   can take half an hour or more.


IDA Freeware 7.0
----------------

Supports analyzing both 32-bit and 64-bit executables for all supported DF platforms.
Hex-Rays now offers a newer version, `IDA Free <https://hex-rays.com/ida-free>`_.
The steps below were written for 7.0 and may need changes in newer versions.
Some ``.idc`` scripts for IDA are available in the `df_misc`_ repo.

To get the names of DF's global variables and classes, on 64-bit Windows:

1. Install Ruby, then run ``gem install metasm``.
2. In your copy of `df_misc`_, run
   ``ruby dump_df_globals.rb --idc "path/to/Dwarf Fortress.exe" > globals.txt``.
   This writes ``MakeName`` statements, mostly with DFHack's names, and skips
   globals that DFHack does not use. Add ``--raw`` to get all of them, with DF's
   own names.
3. Open ``Dwarf Fortress.exe`` in IDA and wait for the analysis to finish.
4. Select :menuselection:`File --> Script file...` and open ``ms_rtti64.idc``
   from `df_misc`_. This names the classes and their vtables. Wait for it to
   finish.
5. Select :menuselection:`File --> Script command...`, paste the contents of
   ``globals.txt`` and run it.

``codegen_c_hdr.pl`` in `df_misc`_, which makes a C header with DF's types for
IDA, does not work with current df-structures.

.. _df_misc: https://github.com/DFHack/df_misc


Hopper
------

Runs on macOS and some Linux distributions; available from https://www.hopperapp.com/.
`TWBT <https://github.com/mifki/df-twbt/blob/master/PATCHES.md>`_ uses this to produce some patches.


DFHack tools
------------

Plugins
~~~~~~~

There are a few development plugins useful for low-level memory research. They
are not built by default, but can be built by setting the ``BUILD_DEVEL``
`CMake option <build-options>`. These include:

- ``check-structures-sanity``, which performs sanity checks on the given DF
  object. Note that this will crash in several cases, some intentional, so using
  this with `GDB <linux-gdb>` is recommended.
- ``memview``, which produces a hex dump of a given memory range. It also
  highlights valid pointers, and can be configured to work with `sizecheck`
  to auto-detect object sizes.
- ``vectors``, which can identify instances of ``std::vector`` in a given memory range.

Scripts
~~~~~~~

Several `development tools <dev-tag-index>` can be useful for memory research.
These include (but are not limited to):

- `devel/dump-offsets`
- `devel/find-offsets`
- `devel/lsmem`
- `devel/sc` (requires `sizecheck`)
- `devel/visualize-structure`
- Generally, any script starting with ``devel/find``

.. _sizecheck:

Sizecheck
~~~~~~~~~

Sizecheck is a custom tool that hooks into the memory allocator and inserts a
header indicating the size of every object. The corresponding logic to check for
this header when freeing memory usually works, but is inherently not foolproof.
You should not count on DF being stable when using this.

DFHack's implementation of sizecheck is currently only tested on Linux, although
it probably also works on macOS. It can be built with the ``BUILD_SIZECHECK``
`CMake option <build-options>`, which produces a ``libsizecheck``
library installed in the ``hack`` folder. On Linux, passing ``--sc`` as the
first argument to the ``dfhack`` launcher script will load this library on
startup. On other platforms, or when passing a different argument to the
launcher (such as for `linux-gdb`), you will need to preload this library
manually, by setting ``PRELOAD_LIB`` on Linux (or ``LD_PRELOAD`` if editing the
``dfhack`` launcher script directly), or by editing the ``dfhack`` launcher
script and adding the library to ``DYLD_INSERT_LIBRARIES`` on macOS.

There is also an older sizecheck implementation by Mifki available on
`GitHub <https://github.com/mifki/df-sizecheck>`__ (``b.cpp`` is the main
sizecheck library, and ``win_patch.cpp`` is used for Windows support). To use
this with other DFHack tools, you will likely need to edit the header's
magic number to match what is used in `devel/sc` (search for a hexadecimal
constant starting with ``0x``).

Legacy tools
~~~~~~~~~~~~

Some very old DFHack tools are available in the `legacy branch on GitHub <https://github.com/dfhack/dfhack/tree/legacy/tools>`_.
No attempt is made to support these.


Linux-specific tools
====================

.. _linux-gdb:

GDB
---

`GDB <https://www.gnu.org/software/gdb/>`_ is technically cross-platform, but
tends to work best on Linux, and DFHack currently only offers support for using
GDB on 64-bit Linux. To start with GDB, pass ``-g`` to the DFHack launcher
script:

.. code-block:: shell

    ./dfhack -g

Some basic GDB commands:

- ``run``: starts DF from the GDB prompt. Any arguments will be passed as
  command-line arguments to DF (e.g. `load-save` may be useful).
- ``bt`` will produce a backtrace if DF crashes.

See the `official GDB documentation <https://www.gnu.org/software/gdb/documentation/>`_
for more details.

Other analysis tools
--------------------

The ``dfhack`` launcher script on Linux has support for launching several other
tools alongside DFHack, including Valgrind (as well as Callgrind and Helgrind)
and strace. See the script for the exact command-line option to specify. Note
that currently only one tool at a time is supported, and must be specified
with the first argument to the script.

df-structures GUI
-----------------

This is a tool written by Angavrilov and available on `GitHub <https://github.com/angavrilov/cl-linux-debug>`__.
It only supports 32-bit DF. Some assistance may be available on IRC.


EDB (Evan's debugger)
---------------------

Available on `GitHub <https://github.com/eteran/edb-debugger>`__.


Windows-specific tools
======================

Some people have used `Cheat Engine <https://www.cheatengine.org/>`__ for research in the past.
