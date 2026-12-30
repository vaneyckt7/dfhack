stocks
======

.. dfhack-tool::
    :summary: Enhanced fortress stock management interface.
    :tags: unavailable

When the plugin is enabled, two new hotkeys become available:

* :kbd:`e` on the vanilla DF stocks screen (:kbd:`z` and then select Stocks)
  will launch the fortress-wide stock management screen.
* :kbd:`i` when a stockpile is selected in :kbd:`q` mode will launch the
  stockpile inventory management screen.

Usage
-----

::

    enable stocks
    stocks show

Running ``stocks show`` will bring you to the fortress-wide stock management
screen from wherever you are.

Overlay
-------

The ``stocks.overlay`` widget on the vanilla stocks page is managed by the
`overlay` framework and works without enabling this plugin. It has hotkeys for
collapsing or expanding all sections of the shown item list and for removing
empty categories from the category list. Turn on ``auto-collapse`` to have the
item list start out collapsed whenever you select a category. This setting is
saved in ``dfhack-config/stocks.json`` and applies to all forts.
