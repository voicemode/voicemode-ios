#!/usr/bin/env bash
# VoiceMode's chat grounds, dark and light, into scripts/fm/. The welcome logo is not drawn
# here: welcome-logo-{1,2,3}x.png are copies of the dc_icon files (the seal on
# clear corners). The app icons (appicon-any, -dark, -tinted) are not drawn here:
# they are the first VoiceMode app's AppIcon set, committed as it shipped (the
# seal red to the edges, no black, ink corners in dark).
# fm-variant.py copies all of them into the asset catalog. On a Mac:
#   scripts/fm/make-icons.sh
set -euo pipefail
cd "$(dirname "$0")"
# the chat grounds, plain: ink for dark; for light, upstream's own base colour without its pattern of logos
uv run --no-project --with pillow python -c \
  'from PIL import Image; Image.new("RGB", (860, 1345), "#0d1117").save("background-ink.jpg", quality=95)  # JPEG reads it back as 0d1017: one step, unseen
Image.new("RGB", (860, 1345), "#e6dcd3").save("background-paper.jpg", quality=95)'
echo "wrote background-ink.jpg, background-paper.jpg"
