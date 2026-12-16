# WoWify logos

The WoWify mark and wordmark. The "o" and the dot on the "i" are arcane orbs.

| File | What it is |
|---|---|
| `wordmark.svg`, `wordmark-day.svg` | The name, for dark and for light backgrounds |
| `wordmark-small.svg`, `wordmark-small-day.svg` | The name with less detail, for 60 px high and under |
| `wordmark-mono.svg` | One flat colour (`currentColor`) |
| `icon.svg` | The W in its orb, for 40 px and up |
| `icon-small.svg` | The same, drawn for 16 to 32 px |
| `icon-square.svg` | The icon filling a square with no rounded corners, for sites that round or frame the picture themselves (`png/icon-square-400.png`, `png/icon-square-512.png`) |
| `icon-mono.svg` | One flat colour (`currentColor`) |
| `lockup.svg`, `lockup-day.svg` | Icon and name together, for dark and for light backgrounds |
| `wowify.ico` | Windows icon: 16, 20, 24, 32, 40, 48, 64 and 256 px |
| `png/` | The same pictures as PNG with a transparent background: icons from 16 to 512 px, the wordmarks and lockups 960 px wide |

The versions without `-day` have light letters and only read on a dark background; the `-day`
versions have dark letters for a light one. In a README that has to look right in both GitHub
themes, use a `<picture>` element:

```html
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="logos/png/wordmark.png">
  <img src="logos/png/wordmark-day.png" alt="WoWify" width="480">
</picture>
```

## How they were made

Drawn by hand as vector shapes. No image generator was used. Every file is plain SVG with no
embedded bitmap, font, script or filter; the PNG and ICO files are straight renders of the SVGs.

The letters "i", "f" and "y" are outlines of Cormorant Garamond Bold by Christian Thalmann
(Cormorant Project Authors), used under the SIL Open Font License 1.1, which allows commercial
use and conversion to outlines. No font file is included or needed. The Ws and the orbs are
original drawings.

WoWify is not affiliated with Blizzard Entertainment or Spotify, and these marks imitate neither
company's logos.
