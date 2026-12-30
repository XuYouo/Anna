"""Finder layout for the read-only distribution image, loaded by dmgbuild."""

import os

application = os.path.abspath(defines["app"])
files = [application]
symlinks = {"Applications": "/Applications"}
icon = os.path.join(application, "Contents", "Resources", "AppIcon.icns")
background = defines["background"]
format = "ULFO"
filesystem = "HFS+"
default_view = "icon-view"
window_rect = ((180, 150), (620, 344))
icon_locations = {os.path.basename(application): (150, 183), "Applications": (470, 183)}
icon_size = 104
text_size = 13
# Leave the signed bundle unchanged. Hiding its extension sets FinderInfo.
show_toolbar = False
show_status_bar = False
show_pathbar = False
show_tab_view = False
show_sidebar = False
arrange_by = None
