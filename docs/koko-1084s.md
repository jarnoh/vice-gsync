# Commodore 1084S on Apple Silicon

Build with the usual GTK3 VICE dependencies, Git, curl and unzip. Run from
the repository root. The build downloads librashader 0.12.0 and a pinned
koko-aio checkout into vice/out/koko. Keep that directory intact. The
preset resolves artwork and shader includes relative to it.

```sh
tools/build-koko-macos.sh
tools/run-koko-macos.sh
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
of **S-Video signal**. The C64 resource is `VICIICRTShaderDisplay`.

- 0 selects Native CRT.
- 1 selects 1084S screen only (default), with the tube filling the viewport.
- 2 selects 1084S monitor and wall, including the bezel and ambient light.

Turning off S-Video keeps the chosen display and uses the ordinary VICE
input at one sample per pixel. The launcher enables S-Video on each start.
Pass `+VICIIcrtshadersvideo` to start with it off.

The native shader controls have no effect on koko's display stage. S-Video
controls still apply. Launch vice/out/koko/x64sc without VICE_KOKO_PRESET
for the native renderer. Rotation and non-Metal
backends follow the existing paths. A preset load or encoding error falls
back to the native CRT for the rest of the renderer's lifetime.

To check the C64 startup screen, run the following in a graphical session.

```sh
k="$PWD/vice/out/koko"
printf 'step 20000\nscrsh "%s/1084s.png" 6\nquit\n' "$k" > "$k/check.mon"
tools/run-koko-macos.sh -sounddev dummy -initbreak ready -moncommands "$k/check.mon"
```

Look for a koko-aio load message with 768x272 input at standard PAL borders.
The 1440x1080 capture should show the BASIC prompt without a bezel by default.
