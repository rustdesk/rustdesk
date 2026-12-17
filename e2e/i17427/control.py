#!/usr/bin/env python3
# A plain GTK window that never asks for a shortcuts inhibitor: proves that
# Super+W from the virtual keyboard reaches sway's binding.
import gi

gi.require_version("Gtk", "3.0")
from gi.repository import Gtk

w = Gtk.Window(title="e2e-control")
w.add(Gtk.Label(label="e2e-control"))
w.connect("destroy", Gtk.main_quit)
w.show_all()
Gtk.main()
