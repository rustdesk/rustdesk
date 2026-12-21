#!/usr/bin/env python3
"""Probe build only: log the ImageReader plane layout (format, size, row stride, buffer capacity)
each time it changes. Passive; the frame still goes to FFI.onVideoFrameUpdate unchanged."""
import sys

p = sys.argv[1]
s = open(p).read()
a = 'const val MAX_SCREEN_SIZE = 1200\n'
b = ('                                val buffer = planes[0].buffer\n')
assert s.count(a) == 1 and s.count(b) == 1
s = s.replace(a, a + 'var fixshotLast = ""\n')
s = s.replace(b, b + (
    '                                val fixshotInfo = "fmt=${image.format} ${image.width}x${image.height} '
    'rowStride=${planes[0].rowStride} pixelStride=${planes[0].pixelStride} capacity=${buffer.capacity()}"\n'
    '                                if (fixshotInfo != fixshotLast) { fixshotLast = fixshotInfo; '
    'Log.d(logTag, "fixshot plane: $fixshotInfo") }\n'))
open(p, 'w').write(s)
print('instrumented', p)
