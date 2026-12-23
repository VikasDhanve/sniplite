#pragma once
#include "win_platform.h"

typedef struct translation translation_t;
void translation_refresh(void);
bool translation_delete(HWND h);
void translation_load_fields(HWND h);
bool translation_save_fields(HWND h);
translation_t *translation_start(HWND edit, bool google);
bool translation_ready(translation_t *job, HWND result, HWND copy_button);
void translation_release(translation_t *job);
static inline bool translation_zh(void) {
    unsigned lang = snip_core_language();
    return lang == 2 || lang == 3;
}
