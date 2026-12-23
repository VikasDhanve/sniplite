/*
 * snip_core.h
 *
 * Entrypoints exported by the shared Zig core and called by platform backends.
 */

#ifndef SNIP_CORE_H
#define SNIP_CORE_H

#include "snip_platform.h"

#ifdef __cplusplus
extern "C" {
#endif

#define SNIP_HOTKEY_COUNT 13
unsigned snip_core_history_mode(void);
bool snip_core_mcp_enabled(void);

/* A parsed command borrows the host's argument vector. Zero means absent.
 * Keep wire layouts and native path validation in the platform adapters. */
enum {
    SNIP_CMD_START = 1, SNIP_CMD_STATUS, SNIP_CMD_QUIT, SNIP_CMD_SETTINGS,
    SNIP_CMD_CAPTURE, SNIP_CMD_PIN, SNIP_CMD_PICK, SNIP_CMD_OCR, SNIP_CMD_COPY_OCR, SNIP_CMD_UPDATE,
    SNIP_CMD_RECORD, SNIP_CMD_PINS, SNIP_CMD_EDIT, SNIP_CMD_LONG, SNIP_CMD_SAVE_WINDOW, SNIP_CMD_SAVE_SCREEN,
    SNIP_CMD_SELECT, SNIP_CMD_DRAW, SNIP_CMD_EXPORT
};
enum {
    SNIP_CLI_PIN_OCR = 4
};
enum {
    SNIP_ARG_FULL = 1, SNIP_ARG_REGION = 2, SNIP_ARG_CLIP = 4, SNIP_ARG_PIN = 8,
    SNIP_ARG_ONCE = 16, SNIP_ARG_WAIT = 32, SNIP_ARG_GDI = 128, SNIP_ARG_DXGI = 256, SNIP_ARG_GIF = 1024,
    SNIP_ARG_SELECTION = 2048, SNIP_ARG_NETWORK = 4096
};
typedef struct {
    snip_point_t start, end, bend;
    uint32_t color, size, tool, fill;
    char text[1024];
} snip_draw_t;
typedef struct {
    uint8_t verb, page;
    uint16_t flags;
    int32_t path;
    snip_rect_t rect;
    int32_t keys[SNIP_HOTKEY_COUNT];
    bool install;
    snip_draw_t draw;
} snip_command_t;
#ifdef _WIN32
bool snip_core_parse_command(int argc, const wchar_t *const *argv, snip_command_t *out);
#else
bool snip_core_parse_command(int argc, const char *const *argv, snip_command_t *out);
#endif

enum { SNIP_CLI_SELECT = 1, SNIP_CLI_START, SNIP_CLI_STOP, SNIP_CLI_PAUSE, SNIP_CLI_RESUME, SNIP_CLI_STATUS };
const char *snip_core_cli_help(void);
bool snip_core_cli_edit(uint32_t button);
bool snip_core_cli_select(snip_rect_t rect);
bool snip_core_cli_draw(const snip_draw_t *draw);

/* Initialize the shared core with the active platform vtable and CPU dispatch. */
bool snip_core_init(const snip_platform_t *platform);

/* Release all shared core buffers and state before process exit. */
void snip_core_shutdown(void);

/* The selection owns the live text panel. Detached results use the native host. */
void snip_core_ocr_dismiss(void);
void snip_core_ocr_copied(void);
bool snip_core_selection_center(snip_point_t *out);
bool snip_core_ocr_pending(void);

/* Optional in-process integrations, ABI v1. All calls run on the UI thread.
 * Pass mask=0 to clear the queue. Sequence gaps mean coalesced or dropped input.
 * The bounded stream carries metadata only, never keystroke text or pixels. */
enum {
    SNIP_EVENT_ACTION=1, SNIP_EVENT_BEGIN=2, SNIP_EVENT_MOTION=4, SNIP_EVENT_SELECTION=8,
    SNIP_EVENT_TOOL=16, SNIP_EVENT_EDIT=32, SNIP_EVENT_OUTPUT=64, SNIP_EVENT_END=128,
    SNIP_EVENT_PREFERENCE=256, SNIP_EVENT_POINTER=512, SNIP_EVENT_KEY=1024,
    SNIP_EVENT_TEXT=2048, SNIP_EVENT_LONG_FRAME=4096, SNIP_EVENT_RECORD=8192,
    SNIP_EVENT_PROPERTY=16384, SNIP_EVENT_HOTKEY=32768
};
typedef struct {
    uint64_t sequence, session;
    uint32_t kind, detail;
    int32_t display;
    snip_point_t point;
    snip_rect_t selection;
    uint32_t tool;
    float angle; /* selection rotation in radians */
    uint32_t modifiers;
    float wheel;
} snip_event_t;
enum {
    SNIP_RECT=1, SNIP_ELLIPSE, SNIP_LINE, SNIP_ARROW, SNIP_PEN, SNIP_MARKER,
    SNIP_MOSAIC, SNIP_TEXT, SNIP_NUMBER, SNIP_SPOT, SNIP_LENS, SNIP_STAR,
    SNIP_UNDO, SNIP_REDO, SNIP_LONG, SNIP_OCR, SNIP_OCR_COPY, SNIP_RECORD,
    SNIP_PIN, SNIP_SAVE, SNIP_CLOSE, SNIP_COPY
};
bool snip_core_subscribe(uint32_t version, uint32_t mask);
bool snip_core_poll(snip_event_t *event);
bool snip_core_invoke(uint64_t session, uint32_t button);
/* Read before taking a snapshot and again when consuming a worker result.
 * Zero or a changed revision invalidates that result, even at the same bounds. */
uint64_t snip_core_revision(uint64_t session);
bool snip_core_invoke_at(uint64_t session, uint64_t revision, uint32_t button);
/* Supply a separate writable buffer. No pointer is retained after return. */
bool snip_core_snapshot(uint64_t session, snip_rect_t expected, uint32_t *pixels, size_t capacity_pixels);

/* Dispatch a global hotkey or menu action into the core state machine. */
void snip_core_on_action(snip_action_t action);

/* Native hosts own the cursor handles. Only the marker uses a stroke width. */
typedef enum {
    SNIP_CURSOR_ARROW, SNIP_CURSOR_HAND, SNIP_CURSOR_TEXT, SNIP_CURSOR_HELP,
    SNIP_CURSOR_CROSS, SNIP_CURSOR_MOVE, SNIP_CURSOR_RESIZE_WE, SNIP_CURSOR_RESIZE_NWSE,
    SNIP_CURSOR_RESIZE_NS, SNIP_CURSOR_RESIZE_NESW, SNIP_CURSOR_ROTATE,
    SNIP_CURSOR_MARKER, SNIP_CURSOR_PICKER
} snip_cursor_t;

snip_cursor_t snip_core_overlay_cursor(int32_t display, int32_t x, int32_t y, int32_t *marker_width);
void snip_core_draw_cursor(snip_cursor_t kind, uint32_t *pixels, int32_t side);

/* Route a pointer move, button, or wheel event from an overlay window. */
void snip_core_on_pointer(const snip_pointer_event_t *event);
void snip_core_pointer_capture_lost(void);

/* Route a normalized keyboard event from an overlay window. */
void snip_core_on_key(const snip_key_event_t *event);

/* Current insertion point in display pixels, absent outside text entry. */
bool snip_core_text_caret(int32_t display, snip_rect_t *caret);

/* Commit composed UTF-8 text from the OS input method into an active text box. */
void snip_core_on_text_input(const char *text_utf8, size_t text_len);
void snip_core_paste_text(const char *text_utf8, size_t text_len);

/* Apply a preference item mutation triggered from the native settings window. */
void snip_core_on_pref_changed(uint32_t item_id,
                               bool bool_value,
                               int32_t int_value,
                               const char *text_value);

/* Flush pending dirty regions and commit retained layers to the compositor. */
void snip_core_tick(double now_ms);
void snip_core_show_tooltip(void);
/* A caller such as quick save needs the desktop without a selection window. */
bool snip_core_direct_capture(void);
bool snip_core_requested_selection(snip_rect_t *box);
/* During capture_begin, would dropping this physical display truncate the request? */
bool snip_core_capture_requires(snip_rect_t bounds);
/* 0 normal, 1 frozen picker, 2 live requested, 3 editor swatch sampler. */
int32_t snip_core_picker_mode(void);
void snip_core_picker_cursor(uint32_t *pixels, int32_t side);

/* Query whether an interactive capture session is currently open. */
bool snip_core_is_capturing(void);

/* In-process one-shot capture, on the UI thread. Pixel pointers expire on return.
 * COPY hands pixels to the caller. Other actions describe an already completed
 * operation and have no pixels. A negative index spans displays. Return false
 * on a rejected interactive copy to keep the editor available for a retry. */
enum { SNIP_CAPTURE_CANCEL, SNIP_CAPTURE_COPY, SNIP_CAPTURE_PIN, SNIP_CAPTURE_SAVE, SNIP_CAPTURE_TEXT, SNIP_CAPTURE_VIEW, SNIP_CAPTURE_FAILURE };
typedef bool (*snip_capture_sink_t)(void *context, int32_t display_index, snip_rect_t region,
                                     const uint32_t *bgra, const uint8_t *png, size_t png_len, uint32_t action, bool scrolling);
bool snip_core_cli_export(snip_capture_sink_t sink, void *ctx);
bool snip_core_capture_to(bool full, const snip_rect_t *rect, snip_capture_sink_t sink, void *context);

/* Return the current declarative preferences schema pointer. */
const snip_pref_schema_t *snip_core_get_pref_schema(void);

/* Format OCR text boxes into tab-separated table rows when columns are detected. */
size_t snip_core_format_ocr_table(const snip_rect_t *rects,
                                  const char *const *texts,
                                  const size_t *lens,
                                  size_t line_count,
                                  char *out_buf,
                                  size_t out_cap);

/* Query the human-readable active SIMD backend name (e.g. "AVX2", "NEON"). */
const char *snip_core_simd_name(void);
const char *snip_core_version(void);

/* Begin/end run on the main thread. Workers own copies of the validated tag. */
enum { SNIP_UPDATE_AVAILABLE = 2, SNIP_UPDATE_LATEST, SNIP_UPDATE_NETWORK = 5, SNIP_UPDATE_INVALID, SNIP_UPDATE_BUSY, SNIP_UPDATE_INSTALL_ERROR };
uint32_t snip_update_check(const char *url, char tag[24]);
bool snip_update_auto(void);
const char *snip_update_available_tag(void);
uint32_t snip_update_asset(const void *json, size_t len, const char *tag, const char *name, uint8_t sha[32]);
bool snip_update_begin(bool install, char tag[24]);
uint32_t snip_update_end(uint32_t result, const char *location);

/* Current selection and its rotated software mask. */
bool snip_core_rotation(int32_t display, snip_point_t points[4]);
void snip_core_rotation_band(const snip_point_t points[4], snip_rect_t band, uint32_t *dst,
                             size_t dst_pitch, float scale, uint32_t color);
void snip_core_dim_row(uint32_t *dst, const uint32_t *src, size_t count);
/* Pixel strides. A null source identifies a solid premultiplied BGRA layer. */
void snip_core_blend_layer(uint32_t *dst, size_t pitch, const uint32_t *src, size_t stride,
                          size_t w, size_t h, uint32_t color, uint8_t opacity);

enum { REC_FORMAT_MP4 = 0, REC_FORMAT_GIF = 1, REC_FORMAT_WMV = 2 };

/* The same measured recording controls drive hit-testing and painting. */
typedef struct {
    int32_t width, height, format, fps, audio, seconds, countdown, hover;
    bool cursor, clicks, live;
    uint8_t phase;
    bool muted, pending;
    bool dim_dot, audio_lost;
    int32_t pressed, missing_audio;
    uint64_t file_bytes;
    int32_t other_fps, saved_countdown;
    bool format_changed;
    int32_t quality, kbps;
    struct {
        uint64_t origin, paused_at, deadline;
        int32_t remaining;
        uint32_t next_ms;
    } clock;
} snip_record_bar_t;
enum {
    SNIP_REC_IDLE, SNIP_REC_COUNTDOWN, SNIP_REC_PREPARING, SNIP_REC_RECORDING,
    SNIP_REC_PAUSED, SNIP_REC_FINALIZING, SNIP_REC_RECOVERING
};
enum {
    SNIP_REC_FORMAT = 1, SNIP_REC_FPS, SNIP_REC_AUDIO, SNIP_REC_CURSOR,
    SNIP_REC_CLICK, SNIP_REC_TIMER, SNIP_REC_START, SNIP_REC_CANCEL,
    SNIP_REC_MUTE, SNIP_REC_PAUSE, SNIP_REC_DISCARD, SNIP_REC_STOP
};
enum {
    SNIP_GUIDE_HIDDEN, SNIP_GUIDE_EDITABLE, SNIP_GUIDE_WAITING, SNIP_GUIDE_RECORDING, SNIP_GUIDE_PAUSED
};
int32_t snip_core_record_guide(const snip_record_bar_t *bar, bool border, bool panning);
/* Top-left physical pixels. Edges L/T/R/B use bits 1/2/4/8, all four move. */
snip_rect_t snip_core_record_drag(const snip_record_bar_t *bar, snip_rect_t initial,
                                  snip_rect_t screen, int32_t edges, int32_t dx, int32_t dy);
snip_size_t snip_core_record_dimensions(int32_t width, int32_t height, bool gif);
void snip_core_record_init(snip_record_bar_t *bar, bool as_gif);
/* Control IDs are inputs. These are the only native effects to execute. */
enum {
    SNIP_FX_IGNORE, SNIP_FX_REDRAW, SNIP_FX_LAYOUT, SNIP_FX_CURSOR,
    SNIP_FX_MUTE, SNIP_FX_COUNTDOWN, SNIP_FX_START, SNIP_FX_START_COUNTED,
    SNIP_FX_PAUSE_STREAM, SNIP_FX_RESUME_STREAM, SNIP_FX_DISCARD, SNIP_FX_SAVE
};
enum { SNIP_TICK_IDLE, SNIP_TICK_REDRAW, SNIP_TICK_MEASURE, SNIP_TICK_BEGIN };
bool snip_core_record_audio(snip_record_bar_t *bar, int32_t active, int32_t interrupted);
/* A zero hit means background. Release on zero to cancel a press. */
typedef struct {
    int32_t action;
    bool hint, redraw;
} snip_record_pointer_t;
snip_record_pointer_t snip_core_record_pointer(snip_record_bar_t *bar, snip_pointer_kind_t kind, int32_t hit);
int32_t snip_core_record_action(snip_record_bar_t *bar, int32_t control, uint64_t now_ms);
/* Acknowledge pause/resume on the UI thread. Ignore stale replies after finish. */
bool snip_core_record_ack(snip_record_bar_t *bar, bool ok, uint64_t now_ms);
/* The UTF-8 title borrows the catalog or the caller's buffer. */
const char *snip_core_record_notice(char buf[256], bool interrupted, int32_t active, int32_t missing, int32_t lost);
const char *snip_core_record_extension(const snip_record_bar_t *bar);
uint32_t snip_core_record_bitrate(const snip_record_bar_t *bar);
bool snip_core_record_recovering(snip_record_bar_t *bar, bool lost);
bool snip_core_record_started(snip_record_bar_t *bar, uint64_t now_ms);
bool snip_core_record_finish(snip_record_bar_t *bar);
int32_t snip_core_record_tick(snip_record_bar_t *bar, uint64_t now_ms);
/* A positive status allows Stop. Zero is reserved for an absent session. */
enum { SNIP_REC_BUSY = -1, SNIP_REC_CAN_PAUSE = 1, SNIP_REC_CAN_RESUME, SNIP_REC_STOP_ONLY };
int32_t snip_core_record_status(const snip_record_bar_t *bar);
void snip_core_record_remember(const snip_record_bar_t *bar);
snip_size_t snip_core_record_size(const snip_record_bar_t *bar, float scale);
const char *snip_core_record_hint(const snip_record_bar_t *bar, float scale, bool shortcut, int32_t *center);
int32_t snip_core_record_bar(const snip_record_bar_t *bar, float scale,
                             int32_t x, int32_t y, uint32_t *pixels);

/* Floating pin transforms use separate source and destination BGRA buffers. */
enum { SNIP_PIN_CW = 1, SNIP_PIN_CCW, SNIP_PIN_FLIP_X, SNIP_PIN_FLIP_Y };
bool snip_core_pin_transform(uint32_t *dst, const uint32_t *src, int32_t width, int32_t height, uint32_t op);
float snip_core_pin_zoom(float current, int32_t steps, int32_t longest, float initial_fit);
snip_rect_t snip_core_pin_frame(snip_rect_t view, int32_t width, int32_t height);
bool snip_core_pin_edit(snip_rect_t frame);
uint32_t snip_core_pin_key(uint32_t key, uint32_t modifiers);
void snip_core_pin_label(uint32_t command, char label[32]);
void snip_core_pin_default(bool top);
bool snip_core_pin_ocr(const uint32_t *pixels, int32_t width, int32_t height);

/* Shared live settings for native OS integration. */
#define SNIP_HOTKEY_CAPTURE 0
#define SNIP_HOTKEY_QUICK 2
#define SNIP_HOTKEY_PIN 3
#define SNIP_HOTKEY_TOGGLE 4
#define SNIP_HOTKEY_PICKER 5
#define SNIP_HOTKEY_RECORD 6
#define SNIP_HOTKEY_OCR 7
#define SNIP_HOTKEY_OCR_COPY 8
#define SNIP_HOTKEY_LONG 9
#define SNIP_HOTKEY_WINDOW 10
#define SNIP_HOTKEY_SIZE 11
#define SNIP_HOTKEY_RESTORE 12
typedef struct {
    uint32_t key;
    uint32_t modifiers;
} snip_hotkey_t;
typedef struct {
    bool show_tray, autostart, open_capture, yield_fullscreen;
    bool pin_top, pin_text, rec_border, rec_cursor;
    bool app_prefix, app_title, ocr_table, capture_gdi;
    int32_t fps, rec_quality, rec_kbps, rec_countdown, rec_format, rec_audio, detect_mode;
    bool rec_click_fx, rec_toolbar, rec_include_toolbar, hdr_output, ocr_enabled, save_jpeg;
    bool pin_border, pin_shadow, hotkey_priority;
} snip_settings_t;

snip_settings_t snip_core_settings(void);
uint32_t snip_core_language(void);
/* Look up a native menu or dialog string in the active language. */
const char *snip_core_translate(const char *english);
const char *snip_core_translate_for(uint32_t language, const char *english);
bool snip_core_config_valid(const char *utf8, size_t size);
char *snip_config_read(const char *path, size_t *size);
bool snip_config_replace(const char *path, const char *utf8, size_t size);
void snip_core_set_autostart(bool enabled);
void snip_core_sync_autostart(bool enabled);
void snip_core_set_system(uint32_t language, bool dark);
void snip_core_set_pictures(const char *path);
size_t snip_core_config_snapshot(char *out, size_t capacity);
void snip_core_reload_config(void);
const char *snip_core_block_apps(void);
bool snip_core_set_block_apps(const char *text);
bool snip_core_disable_exit_ask(snip_exit_source_t source);
void snip_core_model_label(uint32_t slot, const char *name);
uint32_t snip_core_model_slot(void);
bool snip_core_model_popup(void);
uint32_t snip_core_model_provider(void);
snip_rect_t snip_core_prefs_model_rect(uint32_t index);
snip_rect_t snip_core_prefs_field_rect(void);
/* The visible native text field uses the host action for its setting. */
enum { SNIP_FIELD_SAVE = 9, SNIP_FIELD_RECORD = 10, SNIP_FIELD_APPS = 16, SNIP_FIELD_SPACE = 30, SNIP_FIELD_VISION = 31 };
uint32_t snip_core_prefs_field(void);
const char *snip_core_prefs_field_text(void);
const char *snip_core_last_dir(void);
void snip_core_set_last_dir(const char *path);
const char *snip_core_output_dir(bool recording);
bool snip_core_set_output_dir(bool recording, const char *path);
bool snip_core_file_suffix(uint32_t index, char out[5]);
bool snip_core_file_stem(const uint16_t date[6], char *out, size_t capacity);
void snip_core_bgra_to_bgr24(uint8_t *dst, const uint32_t *src, size_t count);
bool snip_core_override_hotkeys(const char keys[SNIP_HOTKEY_COUNT][32]);
snip_hotkey_t snip_core_hotkey(uint32_t slot);
bool snip_core_record_pause_available(const snip_hotkey_t bindings[SNIP_HOTKEY_COUNT]);
snip_hotkey_t snip_core_pin_shortcut(void);
snip_hotkey_t snip_core_save_shortcut(void);
void snip_core_on_hotkey(uint32_t slot);
void snip_core_capture_gif(void);
void snip_core_hotkey_label(uint32_t slot, char out[32]);
bool snip_core_quick_save_area(snip_rect_t area);
bool snip_core_quick_save_display(int32_t display_id, const snip_rect_t *area);
void snip_core_hotkey_errors(uint32_t unavailable);
void snip_core_prefs_blur(void);

/* Return true when Dark Theme is currently configured. */
bool snip_core_is_dark_theme(void);

/* Begin an incremental scrolling long-screenshot stitcher with the first frame. */
bool snip_core_stitch_begin(int32_t width,
                            int32_t height,
                            const uint32_t *first_frame_bgra,
                            int32_t stride_pixels);

/* Feed a new scrolled frame into the stitcher; returns total stitched height in rows. */
int32_t snip_core_stitch_feed(const uint32_t *frame_bgra, int32_t stride_pixels);

/* Allow export of the last complete image if no further frames can arrive. */
void snip_core_stitch_detach(void);

/* Floating long capture controls. Pass null pixels to measure and hit-test. */
typedef struct {
    float scale;
    int32_t width, height, hover, down, automatic;
    int32_t rows, position;
    bool lost, full;
    uint8_t paint_revision;
    bool partial;
} snip_long_bar_t;
enum {
    SNIP_LONG_COPY = 1, SNIP_LONG_SAVE, SNIP_LONG_PIN, SNIP_LONG_OCR,
    SNIP_LONG_TEXT, SNIP_LONG_EDIT, SNIP_LONG_CANCEL, SNIP_LONG_AUTO,
};
int32_t snip_core_stitch_bar(snip_long_bar_t *bar, int32_t x, int32_t y, uint32_t *pixels);

/* Borrow the original pixels until the next feed or cancel. Starting the
 * editor transfers their lifetime to its session. */
const uint32_t *snip_core_stitch_source(int32_t width, int32_t height, snip_rect_t *view, snip_size_t *size);

/* Finish long screenshot: 0 copy, 1 save, 2 pin, 3 recognize, 4 copy text, 5 edit.
 * A failed operation or cancelled save keeps the current canvas. */
bool snip_core_stitch_finish(int32_t output_mode, int32_t display_index, snip_rect_t frame);

/* Ask only on user dismissal, never on teardown or successful export. */
bool snip_core_stitch_can_leave(snip_exit_source_t source);
/* Cancel and release any active long-screenshot stitcher buffers. */
void snip_core_stitch_cancel(void);

/* Shared custom-drawn Preferences UI (exact original sniplite style + 320ms ink ripple). */
/* Optional OCR-2 resource: absent, installed, downloading, failed. */
enum { SNIP_OCR_TINY, SNIP_OCR_SMALL, SNIP_OCR_KOREAN, SNIP_OCR_SYSTEM, SNIP_OCR_UMI, SNIP_OCR_SPACE, SNIP_OCR_VISION };
typedef struct { char text[54]; uint16_t port; uint8_t host_len; bool remote; } snip_umi_address_t;
typedef struct { uint8_t engine, language; bool accurate; uint8_t reserved; snip_umi_address_t umi_ocr_address; } snip_ocr_options_t;
snip_ocr_options_t snip_core_ocr_options(void);
void snip_core_ocr_state(int state);
size_t snip_ocr_payload(uint8_t engine, uint8_t lang, bool accurate, const uint8_t *png, size_t size, uint8_t *out, size_t capacity);
size_t snip_ocr_reply(uint8_t engine, const uint8_t *json, size_t size, char *out, size_t capacity);
/* Report asset bytes on the UI thread. Zero total means unknown length.
 * Returns true only when the visible page needs to be repainted. */
enum { SNIP_DOWNLOAD_OCR, SNIP_DOWNLOAD_BASE, SNIP_DOWNLOAD_UPDATE };
bool snip_core_download_progress(unsigned kind, uint32_t received, uint32_t total);
void snip_core_prefs_set_page(uint32_t page_index);
void snip_core_display_changed(void);
void snip_core_cancel_capture(void);
/* Pass a dirty-rect output only on a timer tick with the previous frame retained. */
bool snip_core_prefs_render(uint32_t *out_bgra, int32_t width, int32_t height, float scale, double now_ms, snip_rect_t *pulse);
snip_cursor_t snip_core_prefs_cursor(int32_t x, int32_t y);
bool snip_core_prefs_hover(int32_t x, int32_t y);
bool snip_core_prefs_recording_key(void);
void snip_core_prefs_set_click_support(bool supported);
uint32_t snip_core_prefs_mouse(snip_pointer_kind_t kind, int32_t x, int32_t y, float wheel_y, double now_ms);
bool snip_core_prefs_key(uint32_t key, uint32_t modifiers);
/* Return the pixel rect reserved for the native macOS permissions pane. */
snip_rect_t snip_core_prefs_permission_rect(void);

/* Convert tab-separated OCR output into a Markdown pipe table. */
size_t snip_core_ocr_to_markdown(const char *tsv_utf8, size_t tsv_len, char *out_buf, size_t out_cap);

/* Render scaled right-hand live preview thumbnail strip of the active long screenshot. */
bool snip_core_stitch_preview(uint32_t *out_bgra, int32_t thumb_w, int32_t thumb_h);

/* Streaming GIF89a screen recording session controlled by the platform host. */
bool snip_core_rec_begin(int32_t width, int32_t height, int32_t fps);
void snip_core_click_ring(uint32_t *pixels, int32_t w, int32_t h, float x, float y, float age_ms, float scale, bool right);
enum { SNIP_GIF_MAP_SIZE = 32768 + 256 };
void snip_gif_palette(uint32_t colors[256], uint32_t samples, uint8_t *map);
void snip_gif_tile(const uint32_t colors[256], const uint8_t *map, const uint32_t *pixels, uint32_t stride,
                   uint32_t left, uint32_t top, uint32_t width, uint32_t height, uint8_t *dst);
bool snip_record_diff(const uint32_t *a, const uint32_t *b, uint32_t w, uint32_t h, snip_rect_t *dirty);
bool snip_core_rec_delta(const uint32_t *pixels, int32_t stride, const uint32_t *previous, int32_t previous_stride);
bool snip_core_rec_feed(const uint32_t *frame_bgra, int32_t stride_pixels);
/* Drain continuation frames with flush=false before emitting the last delay. */
uint16_t snip_gif_delay(uint64_t *written_cs, double end_ms, bool flush);
bool snip_core_rec_flush_at(void *stream, double end_ms, bool final);
/* Stream completed frames to a host-owned FILE. A final flush ends the session. */
bool snip_core_rec_flush(void *stream, bool final);
bool snip_core_rec_finish_file(const char *path_utf8);
void snip_core_rec_cancel(void);

#ifdef __cplusplus
}
#endif

#endif /* SNIP_CORE_H */
