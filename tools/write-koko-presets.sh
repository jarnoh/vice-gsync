#!/bin/bash
# Generate the 11 VICE 15 kHz koko-aio wrapper presets into the target directory.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
deps=${1:?usage: write-koko-presets.sh <deps-dir>}

write_koko_preset() {
    cat > "$deps/$1" <<EOF
#reference "koko/$2"
DO_CVBS_BLEED = "0.0"
DO_NTSC_ARTIFACTS = "0.0"
DO_RF_NOISE = "0.0"
DOT_C = "0.0"
RESSWITCH_SYNC_SPEED = "1.0"
EOF
}

cp "$root/tools/vice-1084s.slangp" "$deps/1084.slangp"
write_koko_preset balanced.slangp          Presets-ng/Monitor-Balanced.slangp
write_koko_preset slotmask-tvl410.slangp   Presets-ng/Monitor-slotmask-TVL410.slangp
write_koko_preset slotmask-tvl500.slangp   Presets-ng/Monitor-slotmask-TVL500-for_1080p.slangp
write_koko_preset crt-regale.slangp        Presets-ng/Monitor-crt-regale.slangp
write_koko_preset aperturegrille.slangp    Presets-ng/Monitor-Screen_Hmask-Aperturegrille.slangp
write_koko_preset tv-aperturegrille.slangp Presets-4.1/tv-aperturegrille-bloom.slangp
write_koko_preset shadowmask.slangp        Presets-ng/Monitor-ShadowMask.slangp
write_koko_preset shadowmask-lottes.slangp Presets-ng/Monitor-Lottes-ShadowMask.slangp
write_koko_preset tv-pal.slangp            Presets-4.1/tv-PAL-my-old.slangp
write_koko_preset tv-slotmask.slangp       Presets-4.1/tv-slotmask-bloom.slangp
