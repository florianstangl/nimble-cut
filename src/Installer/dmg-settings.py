# Einstellungen für dmgbuild (https://dmgbuild.readthedocs.io) – Aufruf in release-lokal.sh
app = defines.get("app", "build/Nimble Cut.app")     # noqa: F821
bg = defines.get("bg", "build/hintergrund.tiff")     # noqa: F821
extra = defines.get("extra", "Installer")            # noqa: F821

format = "UDZO"
filesystem = "HFS+"
size = None
files = [
    app,
    f"{extra}/Hilfe.txt",
]
symlinks = {"Programme": "/Applications"}
hide_extensions = ["Nimble Cut.app", "Hilfe.txt"]

background = bg
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
window_rect = ((200, 120), (640, 540))   # etwas höher als das Bild: Platz für Pfad-/Statusleiste
default_view = "icon-view"
show_icon_preview = False
arrange_by = None
icon_size = 72
text_size = 12
icon_locations = {
    "Nimble Cut.app": (170, 128),
    "Programme": (470, 128),
    "Hilfe.txt": (588, 34),
}
