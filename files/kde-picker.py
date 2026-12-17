#!/usr/bin/env python3
# kde-picker.py dump|focus|share: drive xdg-desktop-portal-kde's screen picker through AT-SPI.
import sys, gi
gi.require_version('Atspi', '2.0')
from gi.repository import Atspi
def walk(a, d=0, acc=None):
    acc = [] if acc is None else acc
    try:
        acc.append((d, a, a.get_role_name(), a.get_name() or ''))
        for i in range(a.get_child_count()):
            c = a.get_child_at_index(i)
            if c is not None:
                walk(c, d + 1, acc)
    except Exception as ex:
        print('walk error', ex)
    return acc
desk = Atspi.get_desktop(0)
nodes = []
for i in range(desk.get_child_count()):
    app = desk.get_child_at_index(i)
    if app is not None and 'portal' in (app.get_name() or '').lower():
        nodes += walk(app)
mode = sys.argv[1]
if mode == 'dump' or not nodes:
    for d, a, r, n in nodes:
        print('  ' * d + f'[{r}] {n!r}')
    print('nodes', len(nodes))
if mode == 'focus':
    cards = [x for x in nodes if 'Virtual-1' in x[3] or ('Virtual' in x[3] and x[2] != 'label')]
    print('cards', [(r, n) for _, _, r, n in cards])
    if cards:
        print('focus', cards[-1][2], cards[-1][3], cards[-1][1].get_component_iface().grab_focus())
if mode == 'share':
    btn = [x for x in nodes if x[2] == 'button' and (x[3].strip('&') in ('Share', 'OK', 'Allow') or '(Virtual-1)' in x[3])]
    print('buttons', [(r, n) for _, _, r, n in nodes if r == 'button'])
    if btn:
        print('press', btn[0][3], btn[0][1].get_action_iface().do_action(0))
