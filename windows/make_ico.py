"""Generate NovelaQC Windows .ico icon and --onefile splash.png matching macOS NovelaQC."""
from PIL import Image, ImageDraw, ImageFont


def build_icon(out_ico: str) -> None:
    size = 512
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    draw = ImageDraw.Draw(img)

    pad = 24
    draw.rounded_rectangle(
        [pad, pad, size - pad, size - pad],
        radius=108,
        fill=(24, 22, 46, 255),
        outline=(124, 92, 255, 255),
        width=10,
    )
    draw.ellipse(
        [108, 108, size - 108, size - 108],
        fill=(38, 34, 72, 255),
        outline=(92, 198, 255, 220),
        width=10,
    )
    draw.line([(178, 266), (236, 326), (346, 196)], fill=(66, 230, 149, 255), width=34, joint="curve")
    draw.ellipse([364, 92, 408, 136], fill=(255, 78, 92, 255))

    img.save(
        out_ico,
        format="ICO",
        sizes=[(256, 256), (128, 128), (64, 64), (48, 48), (32, 32), (16, 16)],
    )
    print(f"Saved {out_ico}")


def build_splash(out_png: str) -> None:
    w, h = 520, 260
    img = Image.new("RGB", (w, h), (20, 21, 29))
    draw = ImageDraw.Draw(img)

    # Border
    draw.rounded_rectangle([4, 4, w - 5, h - 5], radius=18, fill=(24, 25, 38), outline=(124, 92, 255), width=3)

    # Mini badge on left
    bx, by, bs = 38, 66, 118
    draw.rounded_rectangle([bx, by, bx + bs, by + bs], radius=26, fill=(32, 28, 62), outline=(124, 92, 255), width=3)
    draw.ellipse([bx + 22, by + 22, bx + bs - 22, by + bs - 22], fill=(44, 40, 82), outline=(92, 198, 255), width=3)
    draw.line([(bx + 40, by + 62), (bx + 54, by + 76), (bx + 80, by + 44)], fill=(66, 230, 149), width=9, joint="curve")
    draw.ellipse([bx + 86, by + 16, bx + 98, by + 28], fill=(255, 78, 92))

    # Load TrueType font if available (Windows Segoe UI / DejaVu), fallback to default
    def _font(sz: int, bold: bool = False):
        candidates = (
            ["C:/Windows/Fonts/segoeuib.ttf", "C:/Windows/Fonts/arialbd.ttf"]
            if bold
            else ["C:/Windows/Fonts/segoeui.ttf", "C:/Windows/Fonts/arial.ttf"]
        )
        for path in candidates:
            try:
                return ImageFont.truetype(path, sz)
            except Exception:
                pass
        return ImageFont.load_default()

    draw.text((180, 68), "NovelaQC", fill=(255, 255, 255), font=_font(34, bold=True))
    draw.text((182, 114), "Controle de Qualidade para Novelas Verticais", fill=(168, 174, 198), font=_font(14))
    draw.text((182, 144), "Desenvolvido por Marcos Mondoni", fill=(124, 224, 176), font=_font(15, bold=True))
    draw.text((182, 186), "Carregando aplicativo...", fill=(130, 136, 160), font=_font(13))

    img.save(out_png, "PNG")
    print(f"Saved {out_png}")


if __name__ == "__main__":
    build_icon("novelaqc.ico")
    build_splash("splash.png")
