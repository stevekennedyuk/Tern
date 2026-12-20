import cairocffi as cairo, math
S=1024

def tern(c, cx, cy, s, col):
    """A tern in flight: long swept wings, slim body, forked tail. Centred at (cx,cy), span ~ 2*s."""
    c.save(); c.translate(cx, cy); c.scale(s/300, s/300)
    c.set_source_rgba(*col)
    # wings + body as one silhouette
    c.move_to(-300, -40)                                # left wing tip
    c.curve_to(-200, -66, -90, -50, -28, 0)             # left leading edge to shoulder
    c.curve_to(-14, -20, 14, -30, 42, -22)              # crown
    c.curve_to(56, -18, 68, -14, 84, -8)                # beak (pointed)
    c.curve_to(64, -4, 48, 0, 38, 6)                    # chin
    c.curve_to(96, -40, 196, -92, 300, -86)             # right leading edge
    c.curve_to(206, -44, 118, 14, 58, 44)               # right trailing edge
    c.curve_to(40, 54, 22, 60, 8, 64)                   # flank
    c.line_to(44, 150)                                  # right tail streamer
    c.line_to(-2, 86)
    c.line_to(-44, 146)                                 # left tail streamer
    c.line_to(-16, 60)
    c.curve_to(-40, 52, -62, 40, -84, 24)
    c.curve_to(-146, -12, -222, -36, -300, -40)         # left trailing edge
    c.close_path(); c.fill()
    c.restore()

def draw(path, mode):
    surf=cairo.ImageSurface(cairo.FORMAT_RGB24,S,S); c=cairo.Context(surf)
    if mode=="light":
        g=cairo.LinearGradient(0,0,S,S); g.add_color_stop_rgb(0,0.10,0.16,0.27); g.add_color_stop_rgb(1,0.03,0.05,0.10)
        bird=(1,1,1,1); chev=(0.48,0.70,1.0); cur=(0.55,0.86,0.42); glow=0.10
    elif mode=="dark":
        g=cairo.LinearGradient(0,0,S,S); g.add_color_stop_rgb(0,0.05,0.07,0.11); g.add_color_stop_rgb(1,0.0,0.0,0.0)
        bird=(0.92,0.95,1,1); chev=(0.48,0.70,1.0); cur=(0.55,0.86,0.42); glow=0.07
    else:  # tinted: grayscale on black; iOS applies the user's tint
        g=cairo.SolidPattern(0,0,0)
        bird=(1,1,1,1); chev=(0.62,0.62,0.62); cur=(0.80,0.80,0.80); glow=0.0
    c.set_source(g); c.paint()
    # soft horizon glow behind the bird
    if glow:
        rg=cairo.RadialGradient(560,380,40,560,380,520); rg.add_color_stop_rgba(0,0.48,0.70,1,glow*2.2); rg.add_color_stop_rgba(1,0.48,0.70,1,0)
        c.set_source(rg); c.paint()
    tern(c, 548, 372, 360, bird)
    # terminal prompt: chevron and cursor block, lower left
    c.set_line_width(64); c.set_line_cap(cairo.LINE_CAP_ROUND); c.set_line_join(cairo.LINE_JOIN_ROUND)
    c.set_source_rgb(*chev)
    c.move_to(230,640); c.line_to(370,735); c.line_to(230,830); c.stroke()
    c.set_source_rgb(*cur)
    c.rectangle(440,790,230,62); c.fill()
    surf.write_to_png(path)

for m in ("light","dark","tinted"):
    draw(f"./tern-{m}.png", m)
