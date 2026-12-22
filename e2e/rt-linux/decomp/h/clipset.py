"""Own the X CLIPBOARD like a desktop app copying: serve each MIME type given as <mime>=<file>
(text/plain;charset=utf-8 also gives UTF8_STRING/STRING/TEXT through GTK). Runs until killed."""
import sys

import gi

gi.require_version("Gtk", "4.0")
gi.require_version("Gdk", "4.0")
from gi.repository import Gdk, Gio, GLib, Gtk  # noqa: E402

items = [a.rsplit("=", 1) for a in sys.argv[1:]]
data = [(mime, open(path, "rb").read()) for mime, path in items]


def activate(app):
    win = Gtk.ApplicationWindow(application=app, title="clipset")
    win.present()
    provider = Gdk.ContentProvider.new_union(
        [Gdk.ContentProvider.new_for_bytes(mime, GLib.Bytes.new(b)) for mime, b in data])
    win.get_display().get_clipboard().set_content(provider)
    print("clipboard set:", [m for m, _ in data], flush=True)


app = Gtk.Application(application_id=None, flags=Gio.ApplicationFlags.NON_UNIQUE)
app.connect("activate", activate)
app.run([])
