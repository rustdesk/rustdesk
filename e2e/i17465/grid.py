import sys
from PIL import Image, ImageDraw
out, cols, scale = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
fs = sys.argv[4:]
ims = [Image.open(f).convert('RGB') for f in fs]
w = 1300 // scale; h = 740 // scale
rows = (len(ims) + cols - 1) // cols
c = Image.new('RGB', (w * cols + 10 * (cols - 1), h * rows + 10 * (rows - 1)), 'white')
for i, (f, im) in enumerate(zip(fs, ims)):
    x = (i % cols) * (w + 10); y = (i // cols) * (h + 10)
    c.paste(im.resize((w, h)), (x, y))
    ImageDraw.Draw(c).text((x + 6, y + h - 14), f.split('/')[-1][:-4], fill='red')
c.save(out)
