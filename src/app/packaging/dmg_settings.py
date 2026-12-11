# dmgbuild settings for the DMG window (rotation-app requirement 10.2). Used by package.sh:
#   uvx dmgbuild -s dmg_settings.py -D app=<app> -D background=<tiff> "<volume name>" <out.dmg>
# Icon centres must match make_dmg_background.swift (points from the window's top-left).
import os.path
import unicodedata

app = defines["app"]  # noqa: F821 - provided by dmgbuild
app_name = os.path.basename(app)
# HFS+ stores Hangul file names decomposed (NFD); give both forms so the icon position always matches.
app_names = {unicodedata.normalize("NFC", app_name), unicodedata.normalize("NFD", app_name)}

format = "UDZO"
filesystem = "HFS+"
files = [app]
symlinks = {"Applications": "/Applications"}
icon = os.path.join(app, "Contents", "Resources", "AppIcon.icns")  # volume icon

background = defines["background"]  # noqa: F821 - 1x+2x TIFF
window_rect = ((200, 120), (660, 468))  # 440 points of content + title bar
icon_size = 128
text_size = 13
icon_locations = {**{name: (165, 185) for name in app_names}, "Applications": (495, 185)}
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
arrange_by = None
