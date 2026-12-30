cleanowned
==========

.. dfhack-tool::
    :summary: Confiscates and dumps garbage owned by dwarves.
    :tags: fort productivity items

This tool gets dwarves to give up ownership of scattered items and items with
heavy wear and then marks those items for dumping. Now you can finally get your
dwarves to give up their rotten food and tattered loincloths and go get new
ones!

Usage
-----

::

    cleanowned [<types>] [dryrun]

When run without parameters, ``cleanowned`` will confiscate and dump rotten
items and owned food that is left behind on the floor. Specify the ``dryrun``
parameter to just print out what would be done, but don't actually confiscate
anything.

Items on the floor that are in use by a job, such as a meal that a dwarf is about
to pick up and eat, are left alone unless they are rotten.

You can confiscate additional types of items by adding them to the commandline:

``scattered``
    Confiscate/dump all items scattered on the floor.
``x``
    Confiscate/dump items with wear level 'x' (lightly worn) and more.
``X``
    Confiscate/dump items with wear level 'X' (heavily worn) and more.
``scattered-x``, ``scattered-X``
    Like ``scattered``, but keep items on the floor that are less worn than 'x'
    or 'X'. Food on the floor is included regardless of its wear level.
``stored-x``, ``stored-X``
    Confiscate/dump items with wear level 'x' or 'X' and more that are stored in
    a cabinet, chest, or other container. Items that a unit wears or carries are
    left alone.
``nodump``
    Cause dwarves to drop confiscated items, but don't mark them for dumping.

Or you can confiscate all owned items by specifying ``all``.

To dump worn clothes in stockpiles, which nobody owns, see the ``--stockpiled``
and ``--min-wear`` options of the `item` tool.

Examples
--------

``cleanowned scattered X``
    Confiscate and dump rotten and dropped food, garbage on the floors, and any
    worn items with 'X' damage and above.
``cleanowned x scattered-X``
    Confiscate and dump dropped food, items on the floor with 'X' damage and
    above, and any other items with 'x' damage and above.
