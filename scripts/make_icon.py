"""Generate the Tremux app icon (original artwork, not Termux's logo).

Usage: python3 scripts/make_icon.py
Writes App/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png
"""
from PIL import Image, ImageDraw, ImageFont
import os

S = 1024
img = Image.new("RGB", (S, S))
d = ImageDraw.Draw(img)
# Vertical gradient: deep navy to near-black.
for y in range(S):
    t = y / S
    d.line([(0, y), (S, y)], fill=(int(16 + 10 * (1 - t)), int(28 + 24 * (1 - t)), int(40 + 40 * (1 - t))))
# Terminal window panel.
d.rounded_rectangle([110, 190, 914, 834], radius=70, fill=(8, 12, 16), outline=(60, 220, 120), width=14)
for i, c in enumerate([(255, 95, 86), (255, 189, 46), (39, 201, 63)]):
    d.ellipse([170 + i * 70, 240, 214 + i * 70, 284], fill=c)
font = ImageFont.truetype("/usr/share/fonts/truetype/dejavu/DejaVuSansMono-Bold.ttf", 300)
d.text((200, 360), ">_", font=font, fill=(70, 235, 130))
out = "App/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png"
img.save(out)
print("wrote", out)
