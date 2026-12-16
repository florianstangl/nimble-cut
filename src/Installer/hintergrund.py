# Erzeugt das Hintergrundbild für das DMG-Fenster (1x und 2x), Bernstein auf Hell.
# Aufruf: python3 Installer/hintergrund.py   (braucht Pillow; nimmt die macOS-Systemschrift)
# Hell statt dunkel, weil der Finder die Namen unter den Symbolen dunkel schreibt.
from PIL import Image, ImageDraw, ImageFont
import os

W, H = 640, 480
HERE = os.path.dirname(os.path.abspath(__file__))
SF = '/System/Library/Fonts/SFNS.ttf'
SF_WEIGHT = {'b': 'Bold', 's': 'Semibold', 'r': 'Regular'}


def font(w, s):
    f = ImageFont.truetype(SF, s)
    f.set_variation_by_name(SF_WEIGHT[w])
    return f


AMBER = (245, 165, 36)      # #F5A524 – Flächen, Pfeil
AMBER_TEXT = (168, 98, 0)   # dunkler, damit Schrift auf Hell lesbar bleibt
BG = (255, 255, 255)        # weiß – geht nahtlos in das Finder-Fenster über
CARD = (250, 246, 238)
DARK = (28, 28, 30)
TEXT = (40, 40, 44)
GREY = (110, 110, 118)


def render(k):
    im = Image.new('RGB', (W * k, H * k), BG)
    d = ImageDraw.Draw(im)
    S = lambda v: int(v * k)
    d.text((S(W / 2), S(30)), "Nimble Cut installieren", font=font('b', S(21)), fill=DARK, anchor='mm')
    # Pfeil zwischen App (170,128) und Programme (470,128)
    y = S(128)
    d.line([(S(240), y), (S(385), y)], fill=AMBER, width=S(6))
    d.polygon([(S(400), y), (S(378), y - S(14)), (S(378), y + S(14))], fill=AMBER)
    d.text((S(320), S(104)), "1. hineinziehen", font=font('s', S(13)), fill=AMBER_TEXT, anchor='mm')
    # Karte mit den Schritten
    d.rounded_rectangle([S(20), S(214), S(W - 20), S(H - 16)], radius=S(14), fill=CARD)
    d.text((S(38), S(230)), "2. Beim ersten Start einmalig freischalten:", font=font('b', S(14)), fill=DARK)

    def bullet(n, y):
        cx, cy = S(50), S(y) + S(9)
        d.ellipse([cx - S(12), cy - S(12), cx + S(12), cy + S(12)], fill=AMBER)
        d.text((cx, cy), n, font=font('b', S(13)), fill=DARK, anchor='mm')

    def t(x, y, txt, f='r', size=13.5, col=TEXT):
        d.text((S(x), S(y)), txt, font=font(f, S(size)), fill=col)

    bullet("a", 264)
    t(74, 262, "Nimble Cut in „Programme“ öffnen. macOS meldet „nicht geöffnet“")
    t(74, 280, "– einfach auf „Fertig“ klicken.")
    bullet("b", 314)
    t(74, 312, "Systemeinstellungen → Datenschutz & Sicherheit → ganz unten")
    t(74, 330, "„Dennoch öffnen“ klicken und bestätigen.", f='s')
    bullet("c", 364)
    t(74, 362, "Fertig. Nimble Cut öffnet sich ab jetzt wie jede andere App.")
    t(74, 380, "Projekte und Einstellungen bleiben bei neuen Versionen erhalten.")
    t(38, 422, "Warum? Nimble Cut ist nicht bei Apple registriert – das ist alles.",
      size=12, col=GREY)
    t(38, 438, "Klappt es nicht, steht der Notfallweg in der Anleitung „?“ oben rechts.",
      size=12, col=GREY)
    return im


render(1).save(os.path.join(HERE, 'dmg-hintergrund.png'))
render(2).save(os.path.join(HERE, 'dmg-hintergrund@2x.png'))
