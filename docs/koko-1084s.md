# koko-aio 15 kHz CRT presets (Metal, OpenGL, DirectX 11)

Build with the usual GTK3 VICE dependencies, Git, curl and unzip. Run from
the repository root. `configure` enables koko-aio / librashader support by
default whenever `librashader.h` is found (`--enable-koko` / `--disable-koko`).
The build scripts download librashader 0.12.0 (or compile it with Cargo on
Linux) and a pinned koko-aio checkout into `vice/out/koko`. Keep that
directory intact: the presets resolve artwork and shader includes relative
to it.

### macOS (Apple Silicon, Metal)

```sh
tools/build-koko-macos.sh
tools/run-koko-macos.sh
```

### Linux (OpenGL 3.3+ / 4.5+ DSA)

```sh
tools/build-koko-linux.sh
tools/run-koko-linux.sh
```

### Windows (MSYS2 / MinGW64, DirectX 11)

```sh
tools/build-koko-windows.sh
tools/run-koko-windows.sh
```

On this development Mac the working toolchain uses the following environment
before building, because the default SDK and linker are incompatible.

```sh
export DEVELOPER_DIR=/Library/Developer/CommandLineTools
export SDKROOT="$DEVELOPER_DIR/SDKs/MacOSX26.sdk"
export PATH="/opt/homebrew/opt/bison/bin:/opt/homebrew/opt/flex/bin:/opt/homebrew/opt/texinfo/bin:$PATH"
```

The launcher enables VIC-II filter 3 and native S-Video. Metal passes
both horizontal samples per pixel to koko-aio-ng. The preset disables
composite bleed and NTSC artifacts, and skips simulated loss of sync when
resizing or taking a capture. VICE composites the result into its normal
viewport. The monitor artwork is inside that viewport.

In GPU CRT shader controls, **Display** selects the renderer independently
of **S-Video signal** (`VICIICRTShaderDisplay`), and **Show monitor bezel
and ambient light** (`VICIICRTShaderBezel`, off by default) toggles the
cabinet bezel, ambient glow, and 1084S room backdrop.

- 0 selects Native CRT.
- 1 selects Commodore 1084S (default).
- 2 selects Balanced 15 kHz monitor.
- 3 selects Slot mask (TVL 410).
- 4 selects Slot mask (TVL 500, 1080p).
- 5 selects CRT Regale (slot mask).
- 6 selects Aperture grille (Trinitron / PVM).
- 7 selects Aperture grille TV.
- 8 selects Shadow mask (dot triad).
- 9 selects Shadow mask (Lottes).
- 10 selects Consumer PAL TV.
- 11 selects Consumer slot mask TV.

While a koko-aio preset is selected, the native CRT tube adjustments are
greyed out in the GUI. Signal controls (`VICE's CRT emulation underneath`,
**S-Video signal**, and its sliders) stay enabled and feed the selected
monitor preset. Turning off S-Video keeps the chosen display and uses the
ordinary VICE input at one sample per pixel. The launcher enables S-Video
on each start. Pass `+VICIIcrtshadersvideo` to start with it off.

The native shader controls have no effect on koko's display stage and are
greyed out while a koko preset is active. S-Video controls still apply.
Launch `vice/out/koko/x64sc` without `VICE_KOKO_PRESET` for the native
renderer only. Rotation follows the existing path. A preset load or
encoding error falls back to the native CRT for that preset.

To check the C64 startup screen, run the following in a graphical session.

```sh
k="$PWD/vice/out/koko"
printf 'step 20000\nscrsh "%s/1084s.png" 6\nquit\n' "$k" > "$k/check.mon"
tools/run-koko-macos.sh -sounddev dummy -initbreak ready -moncommands "$k/check.mon"
```

Look for a koko-aio load message with 768x272 input at standard PAL borders.
The 1440x1080 capture should show the BASIC prompt without a bezel by default.
