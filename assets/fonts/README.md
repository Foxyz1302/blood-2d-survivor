# Game UI fonts

`LiberationSans-Regular.ttf` and `LiberationSans-Bold.ttf` are Liberation
Fonts (SIL Open Font License 1.1; copyright Google / Red Hat; license text in
`LiberationSans-OFL.txt`). Origin: system package
`/usr/share/fonts/liberation/` (Debian `fonts-liberation`). The game UI loads
them at runtime with the vendored Blood Browser `fonts` package
(`vendor/blood-browser/fonts`), sizes glyphs at physical DPI pixels, and stores
masks in a fixed 1024x1024 R8 atlas. The legacy debug overlay still uses its
own 8x8 canvas bitmap font and does not read these files.
