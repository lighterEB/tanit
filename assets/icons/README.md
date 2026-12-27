# Tanit Icons

The icon pairs a faceted moonstone profile with a crescent on an obsidian background. Both variants have transparent padding.

- `light/` is the default for light desktops, with subtle edge highlights.
- `dark/` uses brighter edges to separate the icon from dark desktops.

The variants do not switch automatically. Keep only the source images and platform icon files in version control. Generate smaller PNGs and icon sets under `.local/` or in the build directory.

## Files and checksums

| File | Format | SHA-256 |
| --- | --- | --- |
| `light/Tanit-original.png` | 1254×1254 transparent original | `769e4a22dc37baa65859c56f2d491491f63a371070cc20041325ee20986a7d65` |
| `light/Tanit-1024.png` | 1024×1024 transparent PNG | `0ea2608548a6fe73020c030fc60ea29036dfb8cf28afd55d4e93a1b2f8e84836` |
| `light/Tanit.icns` | macOS ICNS (`icp4`–`ic14`) | `36fa8f8a5cc047a0dc30705ddc45d322aa7727a66af5ffbcd8ec67a17e11b772` |
| `light/Tanit.ico` | Windows ICO (16/20/24/32/40/48/64/96/128/256) | `e57d438d476d443c2d5651419484faca87afd3aa4738a1812116c9421d7bd550` |
| `dark/Tanit-original.png` | 1254×1254 transparent original | `b43b444eee22043b1eba758fd5285ab2ca92a7e752c2c901954cf3ceb7aa78e5` |
| `dark/Tanit-1024.png` | 1024×1024 transparent PNG | `4836caa99edb7b8bed086d0c858fb2c6c145b638e534e145b23562a8fa9da4bd` |
| `dark/Tanit.icns` | macOS ICNS (`icp4`–`ic14`) | `d9720c4cfaf67f597a1fcb424bf83ec580b3f1fddd68930e93280e6d5cf7ce3e` |
| `dark/Tanit.ico` | Windows ICO (16/20/24/32/40/48/64/96/128/256) | `6c465cb1df2824b4231b18f5d1419786498bb1390c2bfeccb6a1df01fbde7042` |

## Generate additional sizes

Run these commands from the repository root. Set `VARIANT=dark` for the alternate artwork. Small icons are scaled from the master image, not individually redrawn.

### PNG files on macOS

```sh
VARIANT=light
OUT=".local/icons/$VARIANT/png"
mkdir -p "$OUT"
for s in 16 20 24 32 40 48 64 96 128 256 512 1024; do
  sips -z "$s" "$s" "assets/icons/$VARIANT/Tanit-1024.png" --out "$OUT/Tanit-$s.png"
done
```

### macOS ICNS

```sh
VARIANT=light
SET=".local/icons/$VARIANT/Tanit.iconset"
mkdir -p "$SET"
for s in 16 32 128 256 512; do
  sips -z "$s" "$s" "assets/icons/$VARIANT/Tanit-1024.png" --out "$SET/icon_${s}x${s}.png"
  s2=$((s * 2))
  sips -z "$s2" "$s2" "assets/icons/$VARIANT/Tanit-1024.png" --out "$SET/icon_${s}x${s}@2x.png"
done
iconutil -c icns "$SET" -o ".local/icons/$VARIANT/Tanit.icns"
```

### Windows ICO with ImageMagick

```sh
VARIANT=light
mkdir -p ".local/icons/$VARIANT"
magick "assets/icons/$VARIANT/Tanit-1024.png" \
  -define icon:auto-resize=16,20,24,32,40,48,64,96,128,256 \
  ".local/icons/$VARIANT/Tanit.ico"
```

File formats, alpha channels, dimensions, and checksums have been verified. See the [verification log](../../docs/progress.md) for native platform checks.
