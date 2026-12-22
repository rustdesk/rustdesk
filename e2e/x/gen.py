"""The files a real Linux controller copies in the W1 cross-machine test, generated the same way on both
sides: on the Linux side to create them, on the Windows host to check what Explorer pasted.

  python gen.py write DIR      create the tree under DIR
  python gen.py sums           print {relative path: sha256} as JSON ('\\' separators)
"""
import hashlib
import json
import os
import random
import sys

TOP = ["lx-note.txt", "lx-big.bin", "lxdir"]


def files():
    rnd = random.Random(17760)
    return [
        ("lx-note.txt", b"copied on a real Linux RustDesk controller\n" * 3),
        ("lx-big.bin", rnd.randbytes(6 * 1024 * 1024 + 777)),
        ("lxdir/a.txt", b"inside lxdir\n" * 64),
        ("lxdir/sub/b.bin", rnd.randbytes(400 * 1024 + 11)),
    ]


if __name__ == "__main__":
    if sys.argv[1] == "write":
        for rel, data in files():
            p = os.path.join(sys.argv[2], *rel.split("/"))
            os.makedirs(os.path.dirname(p), exist_ok=True)
            with open(p, "wb") as f:
                f.write(data)
    else:
        print(json.dumps({rel.replace("/", "\\"): hashlib.sha256(d).hexdigest() for rel, d in files()}))
