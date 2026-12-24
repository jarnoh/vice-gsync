/** \file   koko_presets.h
 * \brief   Shared koko-aio preset resolution for librashader backends
 */

#ifndef VICE_KOKO_PRESETS_H
#define VICE_KOKO_PRESETS_H

#ifdef VICE_LIBRA

#include <stdbool.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>

static const char *const vice_koko_artwork_params[] = {
    "DO_GLOBAL_SHZO",
    "DO_BEZEL",
    "DO_AMBILIGHT",
    "DO_SPOT"
};

static const char *vice_koko_preset_filename(int display)
{
    static const char *const presets[] = {
        NULL,
        "1084.slangp",
        "balanced.slangp",
        "slotmask-tvl410.slangp",
        "slotmask-tvl500.slangp",
        "crt-regale.slangp",
        "aperturegrille.slangp",
        "tv-aperturegrille.slangp",
        "shadowmask.slangp",
        "shadowmask-lottes.slangp",
        "tv-pal.slangp",
        "tv-slotmask.slangp"
    };
    if (display <= 0 || display >= (int)(sizeof(presets) / sizeof(presets[0]))) {
        return NULL;
    }
    return presets[display];
}

/** \brief  Resolve the preset path for a display index relative to VICE_KOKO_PRESET
 *
 * Display 1 uses env_path directly so a custom VICE_KOKO_PRESET still works.
 * Displays 2..11 resolve sibling wrapper presets in the same directory.
 */
static bool vice_koko_resolve_preset_path(const char *env_path, int display,
                                          char *buf, size_t size)
{
    const char *filename;
    const char *slash;
    const char *bslash;
    const char *sep;
    size_t dir_len;
    int written;

    if (!env_path || !*env_path || !buf || size == 0) {
        return false;
    }
    filename = vice_koko_preset_filename(display);
    if (!filename) {
        return false;
    }
    if (display == 1) {
        written = snprintf(buf, size, "%s", env_path);
        return written > 0 && (size_t)written < size;
    }
    slash = strrchr(env_path, '/');
    bslash = strrchr(env_path, '\\');
    sep = (slash && bslash) ? (slash > bslash ? slash : bslash) : (slash ? slash : bslash);
    if (!sep) {
        written = snprintf(buf, size, "%s", filename);
    } else {
        dir_len = (size_t)(sep - env_path) + 1;
        written = snprintf(buf, size, "%.*s%s", (int)dir_len, env_path, filename);
    }
    return written > 0 && (size_t)written < size;
}

#endif /* VICE_LIBRA */
#endif /* VICE_KOKO_PRESETS_H */
