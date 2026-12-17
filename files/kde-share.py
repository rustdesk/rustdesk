#!/usr/bin/env python3
# kde-share.py [screen]: select one screen in xdg-desktop-portal-kde's picker and press Share (AT-SPI).
import sys, time, gi
gi.require_version('Atspi', '2.0')
from gi.repository import Atspi
want = sys.argv[1] if len(sys.argv) > 1 else 'Virtual-2'

def walk(a, parent=None, acc=None):
    acc = [] if acc is None else acc
    try:
        acc.append((a, parent, a.get_role_name(), a.get_name() or ''))
        for i in range(a.get_child_count()):
            c = a.get_child_at_index(i)
            if c is not None:
                walk(c, a, acc)
    except Exception as ex:
        print('walk error', ex)
    return acc

def nodes():
    desk = Atspi.get_desktop(0)
    out = []
    for i in range(desk.get_child_count()):
        app = desk.get_child_at_index(i)
        if app is not None and 'portal' in (app.get_name() or '').lower():
            out += walk(app)
    return out

def sensitive(a):
    s = a.get_state_set()
    return s.contains(Atspi.StateType.SENSITIVE) and s.contains(Atspi.StateType.ENABLED)

def checked(a):
    return a.get_state_set().contains(Atspi.StateType.CHECKED)

def share_button(ns):
    b = [x for x in ns if x[2] == 'button' and x[3].strip('&') == 'Share']
    return b[0][0] if b else None

ns = nodes()
btn = share_button(ns)
if btn is None:
    print('no picker'); sys.exit(1)
print('share sensitive', sensitive(btn))
if not sensitive(btn):
    # The screen card is a check box named after the screen, or holds one.
    named = [x for x in ns if want in x[3] and 'region' not in x[3].lower()]
    print('named', [(r, n) for _, _, r, n in named])
    cands = []
    for a, parent, r, n in named:
        if r == 'check box':
            cands.append(a)
        for b, p2, r2, n2 in walk(a):
            if r2 == 'check box' and b is not a:
                cands.append(b)
        if parent is not None:
            for b, p2, r2, n2 in walk(parent):
                if r2 == 'check box' and want in (n2 or want) and 'region' not in n2.lower() and 'virtual screen' not in n2.lower() and 'workspace' not in n2.lower():
                    cands.append(b)
    for c in cands:
        try:
            ok = c.get_action_iface().do_action(0)
        except Exception as ex:
            ok = f'error {ex}'
        time.sleep(0.5)
        btn = share_button(nodes())
        print('toggle', c.get_role_name(), repr(c.get_name()), ok, 'checked', checked(c), 'share sensitive', btn is not None and sensitive(btn))
        if btn is not None and sensitive(btn):
            break
btn = share_button(nodes())
if btn is not None and sensitive(btn):
    print('press', btn.get_action_iface().do_action(0))
else:
    print('share stays disabled')
    for a, p, r, n in nodes():
        if r in ('check box', 'button', 'heading', 'list item', 'toggle button'):
            print('  ', r, repr(n), 'checked' if checked(a) else '')
    sys.exit(1)
