"""Generate NovelaQC Windows .ico icon matching the macOS app icon."""
from PIL import Image, ImageDraw


def build_icon(out_ico: str) -> None:
    size = 512
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    draw = ImageDraw.Draw(img)

    # Rounded dark-indigo gradient-like badge
    pad = 24
    draw.rounded_rectangle([pad, pad, size - pad, size - pad], radius=108, fill=(24, 22, 46, 255), outline=(124, 92, 255, 255), width=10)

    # Subtle inner glow ring
    draw.ellipse([108, 108, size - 108, size - 108], fill=(38, 34, 72, 255), outline=(92, 198, 255, 220), width=10)

    # Bold checkmark + film frame accent
    draw.line([(178, 266), (236, 326), (346, 196)], fill=(66, 230, 149, 255), width=34, joint="curve")

    # Small red REC dot top-right
    draw.ellipse([364, 92, 408, 136], fill=(255, 78, 92, 255))

    img.save(out_ico, format="ICO", sizes=[(256, 256), (128, 128), (64, 64), (48, 48), (32, 32), (16, 16)])
    print(f"Saved {out_ico}")


if __name__ == "__main__":
    build_icon("novelaqc.ico")
