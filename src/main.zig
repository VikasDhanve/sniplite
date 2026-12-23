//
// main.zig
//
// C ABI exported entrypoints connecting platform backends to the shared Zig core.
//

const std = @import("std");
const ini = @import("core/ini.zig");
pub const actions = @import("core/action.zig");
pub const types = @import("platform/platform.zig");
pub const cpu = @import("graphics/cpu.zig");
pub const pixel = @import("graphics/pixel.zig");
pub const pin = @import("capture/pin.zig");
pub const draw = @import("graphics/draw.zig");
pub const icons = @import("ui/icons.zig");
pub const annotation = @import("editor/annotation.zig");
pub const toolbar = @import("ui/views/capture_bar.zig");
pub const events = @import("core/events.zig");
pub const overlay = @import("capture/session.zig");
pub const stitcher = @import("capture/stitcher.zig");
pub const config = @import("core/config.zig");
pub const i18n = @import("core/i18n.zig");
pub const prefs_schema = @import("ui/preferences.zig");
pub const prefs_glyphs = @import("ui/controls/glyphs.zig");
pub const prefs_ui = @import("ui/views/preferences.zig");
const record = @import("record/session.zig");
const record_view = @import("ui/views/record_bar.zig");
const update = @import("core/update.zig");
pub const ocr_table = @import("capture/ocr_table.zig");
pub const rotation = @import("capture/rotation.zig");
pub const hdr_png = @import("graphics/hdr.zig");
pub const gif_enc = @import("record/gif.zig");

const NativeSettings = extern struct {
    show_tray: bool,
    autostart: bool,
    open_capture: bool,
    yield_fullscreen: bool,
    pin_top: bool,
    pin_text: bool,
    rec_border: bool,
    rec_cursor: bool,
    app_prefix: bool,
    app_title: bool,
    ocr_table: bool,
    capture_gdi: bool,
    fps: i32,
    rec_quality: i32,
    rec_kbps: i32,
    rec_countdown: i32,
    rec_format: i32,
    rec_audio: i32,
    detect_mode: i32,
    rec_click_fx: bool,
    rec_toolbar: bool,
    rec_include_toolbar: bool,
    hdr_output: bool,
    ocr_enabled: bool,
    save_jpeg: bool,
    pin_border: bool,
    pin_shadow: bool,
    hotkey_priority: bool,
};

const app = @import("core/app.zig");
const c_file = @import("platform/file.zig");
var core_state: ?app.CoreState = null;

pub export fn snip_core_config_valid(utf8: [*]const u8, size: usize) callconv(.c) bool {
    return app.valid(utf8, size);
}

const cli = @import("core/cli.zig");

pub export fn snip_core_parse_command(argc: c_int, argv: [*]const [*:0]const cli.Arg, out: *cli.Request) callconv(.c) bool {
    if (argc < 2) return false;
    return cli.parse(cli.Arg == u16, argv[0..@intCast(argc)], out);
}

comptime {
    if (@import("features").mcp) _ = @import("automation/mcp.zig");
}

pub export fn snip_core_cli_help() callconv(.c) [*:0]const u8 {
    return cli.help;
}

pub export fn snip_core_cli_edit(button: u32) callconv(.c) bool {
    const state = &(core_state orelse return false);
    return snip_core_invoke(state.session.stream.session, button);
}

pub export fn snip_core_cli_select(rect: types.Rect) callconv(.c) bool {
    const state = &(core_state orelse return false);
    return state.session.begin_region(rect);
}

pub export fn snip_core_cli_draw(d: *const cli.Draw) callconv(.c) bool {
    const state = &(core_state orelse return false);
    return @import("automation/draw.zig").append(&state.session, d);
}

pub export fn snip_core_cli_export(sink: overlay.CaptureSink, ctx: ?*anyopaque) callconv(.c) bool {
    const state = &(core_state orelse return false);
    const s = &state.session;
    if (!s.settled(s.stream.session)) return false;
    const image = s.build_output_image() orelse return false;
    defer s.allocator.free(image.pixels);
    return sink(ctx, -1, .{ .right = image.width, .bottom = image.height }, image.pixels.ptr, null, 0, .copy, false);
}

// Initialize the shared core, CPU SIMD dispatch table, INI config, and overlay controller.
pub export fn snip_core_init(platform: ?*const types.Platform) callconv(.c) bool {
    const plat = platform orelse return false;
    _ = cpu.init_dispatch();

    core_state = .{
        .platform = plat.*,
        .cfg = undefined,
        .prefs = undefined,
        .schema_builder = .{},
        .session = undefined,
    };

    const state = &core_state.?;
    app.init_defaults(&state.prefs);
    app.load_settings(state, false);
    state.session = overlay.OverlaySession.init(std.heap.c_allocator, &state.platform, &state.cfg);
    state.prefs.temporary = &state.session.temporary;
    return true;
}

// A new location starts with the current settings. The host uses exclusive
// creation so a pre-existing configuration can only be opened, never replaced.
pub export fn snip_core_config_snapshot(out: [*]u8, capacity: usize) callconv(.c) usize {
    const state = &(core_state orelse return 0);
    if (state.session.is_active()) return 0;
    var doc: app.Document = .{};
    if (!doc.read(&state.platform)) return 0;
    defer doc.deinit();
    const text = ini.merge(&state.cfg, &state.baseline, doc.bytes, out[0..@min(app.max_ini, capacity)]) catch return 0;
    return text.len;
}

pub export fn snip_core_reload_config() callconv(.c) void {
    const state = &(core_state orelse return);
    app.load_settings(state, true);
}

pub export fn snip_core_mcp_enabled() callconv(.c) bool {
    const state = &(core_state orelse return false);
    return @import("features").mcp and state.cfg.mcp_enabled;
}

pub export fn snip_core_history_mode() callconv(.c) u32 {
    const state = &(core_state orelse return 0);
    return if (!state.cfg.keep_history) 0 else if (state.cfg.save_history) 2 else 1;
}

// Release all resources held by the shared core.
pub export fn snip_core_shutdown() callconv(.c) void {
    if (core_state) |*state| {
        if (state.active_stitcher) |*st| {
            st.deinit();
            state.active_stitcher = null;
        }
        if (@import("features").record) if (state.active_gif) |*g| {
            g.deinit();
            state.active_gif = null;
        };
        state.session.cancel();
        _ = state.session.recall(.shutdown);
        state.session.deinit();
        core_state = null;
    }
}

// Dispatch a global hotkey or menu action into the core state machine.
pub export fn snip_core_on_action(action: actions.Action) callconv(.c) void {
    const state = &(core_state orelse return);
    app.dispatch(state, action);
}

pub export fn snip_core_capture_to(full: bool, rect: ?*const types.Rect, callback: ?overlay.CaptureSink, ctx: ?*anyopaque) callconv(.c) bool {
    const state = &(core_state orelse return false);
    return state.session.capture_to(full, rect, callback orelse return false, ctx);
}

// Forward a normalized pointer event to the active capture overlay.
pub export fn snip_core_on_pointer(event: ?*const types.PointerEvent) callconv(.c) void {
    const state = &(core_state orelse return);
    const ev = event orelse return;
    state.session.on_pointer(ev);
    if (!state.session.is_active() and state.cfg.tool_settings_changed(&state.baseline.tools())) state.store();
}

pub export fn snip_core_pointer_capture_lost() callconv(.c) void {
    const state = &(core_state orelse return);
    state.session.interrupt_pointer();
}

// Forward a normalized keyboard event to the active capture overlay.
pub export fn snip_core_on_key(event: ?*const types.KeyEvent) callconv(.c) void {
    const state = &(core_state orelse return);
    const ev = event orelse return;
    state.session.on_key(ev);
    if (!state.session.is_active() and state.cfg.tool_settings_changed(&state.baseline.tools())) state.store();
}

pub export fn snip_core_text_caret(display: i32, caret: *types.Rect) callconv(.c) bool {
    const state = &(core_state orelse return false);
    caret.* = state.session.text_caret(display) orelse return false;
    return true;
}

// Paste is a single undo step, independent of the preceding keystroke.
pub export fn snip_core_paste_text(text_utf8: ?[*]const u8, text_len: usize) callconv(.c) void {
    const state = &(core_state orelse return);
    const ptr = text_utf8 orelse return;
    state.session.paste_text(ptr[0..text_len]);
}

pub export fn snip_core_on_text_input(text_utf8: ?[*]const u8, text_len: usize) callconv(.c) void {
    const state = &(core_state orelse return);
    const ptr = text_utf8 orelse return;
    state.session.on_text_input(ptr[0..text_len]);
}

// Apply a preference change emitted by the unified OS settings window and persist INI.
pub export fn snip_core_on_pref_changed(
    item_id: u32,
    bool_value: bool,
    int_value: i32,
    text_value: ?[*:0]const u8,
) callconv(.c) void {
    _ = text_value;
    const state = &(core_state orelse return);
    state.session.stream.push(.{ .kind = .preference, .detail = item_id });
    prefs_schema.apply_change(&state.cfg, item_id, bool_value, int_value);
    state.store();

    // Refresh unified settings window immediately if language or theme changed.
    if (item_id == prefs_schema.PREF_ID_LANGUAGE or item_id == prefs_schema.PREF_ID_THEME) {
        if (state.platform.settings_show) |show_fn| show_fn(state.platform.context);
    }
}

// Return pointer to the live declarative Preferences schema for platform UI sync.
pub export fn snip_core_get_pref_schema() callconv(.c) ?*const types.PrefSchema {
    const state = &(core_state orelse return null);
    const StaticHolder = struct {
        var current: types.PrefSchema = undefined;
    };
    StaticHolder.current = state.schema_builder.build(&state.cfg);
    return &StaticHolder.current;
}

// Flush pending retained-layer updates for the current frame.
pub export fn snip_core_tick(now_ms: f64) callconv(.c) void {
    _ = now_ms;
    const state = &(core_state orelse return);
    if (state.session.intent == .picker) state.session.refresh_picker();
    state.session.flush_layers();
}

pub export fn snip_core_show_tooltip() callconv(.c) void {
    const state = &(core_state orelse return);
    state.session.show_tooltip();
}

pub export fn snip_core_direct_capture() callconv(.c) bool {
    const state = &(core_state orelse return false);
    return state.session.suppress_first_frame;
}

// Commands that open an editor at a fixed rectangle skip pointer snapping.
pub export fn snip_core_requested_selection(box: *types.Rect) callconv(.c) bool {
    const state = &(core_state orelse return false);
    box.* = state.session.requested_selection orelse return false;
    return true;
}

pub export fn snip_core_capture_requires(bounds: types.Rect) callconv(.c) bool {
    const state = &(core_state orelse return false);
    return state.session.requires_display(bounds);
}

pub export fn snip_core_picker_mode() callconv(.c) i32 {
    const state = &(core_state orelse return 0);
    if (state.session.sampling_color) return 3;
    if (state.session.intent != .picker) return 0;
    return if (state.cfg.picker_live) 2 else 1;
}

pub export fn snip_core_overlay_cursor(display: i32, x: i32, y: i32, marker_width: *i32) callconv(.c) types.Cursor {
    const state = &(core_state orelse return .arrow);
    const kind = state.session.cursor_at(display, .{ .x = x, .y = y });
    if (kind == .marker) marker_width.* = state.session.marker_width();
    return kind;
}

pub export fn snip_core_draw_cursor(kind: types.Cursor, pixels: [*]u32, side: i32) callconv(.c) void {
    if (side < 5 or side > 512) return;
    const n: usize = @intCast(side);
    const buf = pixels[0 .. n * n];
    switch (kind) {
        .rotate => icons.rotation_cursor(buf, n),
        .marker => icons.marker_cursor(buf, n),
        .picker => snip_core_picker_cursor(pixels, side),
        else => @memset(buf, 0),
    }
}

// A white keyline keeps the eyedropper legible on both dark and light pixels.
pub export fn snip_core_picker_cursor(pixels: [*]u32, side: i32) callconv(.c) void {
    if (side < 8 or side > 256) return;
    const surf = draw.Surface{ .pixels = pixels, .stride = side, .clip = .{ .right = side, .bottom = side } };
    @memset(pixels[0..@intCast(side * side)], 0);
    const size: f32 = @floatFromInt(side);
    const d = @max(1.0, size / 32);
    for ([_]f32{ -d, 0, d }) |x| {
        for ([_]f32{ -d, 0, d }) |y| icons.draw_icon(&surf, .sampler, x, y, size, 0xffffff, 255);
    }
    icons.draw_icon(&surf, .sampler, 0, 0, size, 0x151515, 255);
}

// Return true when an interactive capture overlay is active.
pub export fn snip_core_is_capturing() callconv(.c) bool {
    const state = &(core_state orelse return false);
    return state.session.is_active();
}

// Return the active CPU SIMD backend name string.
pub export fn snip_core_simd_name() callconv(.c) [*:0]const u8 {
    return cpu.kernels().name;
}

pub export fn snip_core_version() callconv(.c) [*:0]const u8 {
    return config.product;
}

// Share the same rotated corners and crop geometry with both compositors.
pub export fn snip_core_rotation(display: i32, points: *[4]types.Point) callconv(.c) bool {
    const state = &(core_state orelse return false);
    const s = &state.session;
    if (!s.is_active() or display != s.active_display or s.rotation.radians == 0) return false;
    points.* = s.rotation.corners(s.selection);
    return true;
}

pub export fn snip_core_rotation_band(points: *const [4]types.Point, band: types.Rect, dst: [*]u32, dst_pitch: usize, scale: f32, color: u32) callconv(.c) void {
    rotation.shade(points, band, dst, dst_pitch, @max(1.5, 1.5 * scale), color);
}

// Blend one clipped layer into the software backbuffer.
pub export fn snip_core_blend_layer(dst: [*]u32, pitch: usize, src: ?[*]const u32, stride: usize, w: usize, h: usize, color: u32, opacity: u8) callconv(.c) void {
    @import("graphics/composite.zig").layer(dst, pitch, src, stride, w, h, color, opacity);
}

// Darken one captured row via the active SIMD backend.
pub export fn snip_core_dim_row(dst: [*]u32, src: [*]const u32, count: usize) callconv(.c) void {
    pixel.dim_row(dst, src, count);
}

pub export fn snip_core_pin_transform(dst: ?[*]u32, src: ?[*]const u32, w: i32, h: i32, op: u32) callconv(.c) bool {
    if (w <= 0 or h <= 0 or op < 1 or op > 4 or dst == null or src == null or dst.? == src.?) return false;
    pin.transform(dst.?, src.?, @intCast(w), @intCast(h), @fromBackingInt(op));
    return true;
}

pub export fn snip_core_pin_zoom(current: f32, steps: i32, longest: i32, initial_fit: f32) callconv(.c) f32 {
    return pin.zoom(current, steps, longest, initial_fit);
}

// The two common pin actions reuse editor shortcuts, including disabled keys.
pub export fn snip_core_pin_key(key: u32, modifiers: u32) callconv(.c) u32 {
    const state = &(core_state orelse return 0);
    const action = state.cfg.editor_binding(&.{ .virtual_key = key, .modifiers = modifiers });
    return switch (action) {
        .copy => 1,
        .save => 2,
        else => 0,
    };
}

pub export fn snip_core_pin_label(command: u32, label: *[32]u8) callconv(.c) void {
    label[0] = 0;
    const state = &(core_state orelse return);
    const text = state.cfg.editor_label(if (command == 1) .copy else .save, label);
    label[text.len] = 0;
}

pub export fn snip_core_pin_default(top: bool) callconv(.c) void {
    const state = &(core_state orelse return);
    state.cfg.pin_always_on_top = top;
    state.store();
}

// Keep the current zoom and position whenever the whole pin fits. Only
// constrain the editor, never the floating window restored on exit.
pub export fn snip_core_pin_frame(view: types.Rect, width: i32, height: i32) callconv(.c) types.Rect {
    var w = view.width();
    var h = view.height();
    if (w <= 0 or h <= 0 or width <= 0 or height <= 0) return .{};
    if (w > width) {
        h = @max(1, @divTrunc(h * width, w));
        w = width;
    }
    if (h > height) {
        w = @max(1, @divTrunc(w * height, h));
        h = height;
    }
    const x = std.math.clamp(view.left + @divTrunc(view.width() - w, 2), 0, width - w);
    const y = std.math.clamp(view.top + @divTrunc(view.height() - h, 2), 0, height - h);
    return .{ .left = x, .top = y, .right = x + w, .bottom = y + h };
}

pub export fn snip_core_pin_edit(frame: types.Rect) callconv(.c) bool {
    const state = &(core_state orelse return false);
    return state.session.begin_pin_edit(frame);
}

// Resolve per-user preferences without exposing internal Config storage to C.
pub export fn snip_core_settings() callconv(.c) NativeSettings {
    const state = &(core_state orelse return comptime native_settings(&.{}, false));
    return native_settings(&state.cfg, state.session.has_ocr());
}

fn native_settings(cfg: *const config.Config, has_ocr: bool) NativeSettings {
    return .{
        .show_tray = cfg.show_tray_icon,
        .autostart = cfg.autostart,
        .open_capture = cfg.open_capture_on_launch,
        .yield_fullscreen = cfg.yield_hotkey_fullscreen,
        .pin_top = cfg.pin_always_on_top,
        .pin_text = cfg.pin_text_enabled,
        .pin_border = cfg.pin_border,
        .pin_shadow = cfg.pin_shadow,
        .hotkey_priority = cfg.hotkey_priority,
        .rec_border = cfg.rec_border,
        .rec_cursor = cfg.rec_cursor,
        .app_prefix = cfg.app_name_prefix,
        .app_title = cfg.app_title_mode != 0,
        .ocr_table = cfg.ocr_preserve_table,
        .capture_gdi = cfg.capture_gdi,
        .fps = config.RECORD_FPS[cfg.frame_rate_index()],
        .rec_quality = @backingInt(cfg.rec_quality),
        .rec_kbps = cfg.rec_kbps,
        .rec_countdown = cfg.rec_countdown,
        .rec_format = @backingInt(cfg.rec_format),
        .rec_audio = cfg.rec_audio,
        .detect_mode = @backingInt(cfg.detect_mode),
        .rec_click_fx = cfg.rec_click_fx,
        .rec_toolbar = cfg.rec_toolbar,
        .rec_include_toolbar = cfg.rec_toolbar and cfg.rec_include_toolbar,
        .hdr_output = cfg.hdr_output,
        .save_jpeg = cfg.default_format == .jpeg,
        .ocr_enabled = @import("features").ocr and cfg.ocr_enabled and has_ocr,
    };
}

pub export fn snip_core_language() callconv(.c) u32 {
    const state = &(core_state orelse return 1);
    return @intCast(@backingInt(state.cfg.active_language()));
}

pub export fn snip_core_translate_for(lang: u32, english: [*:0]const u8) callconv(.c) [*:0]const u8 {
    return i18n.native(i18n.language(lang), english);
}

pub export fn snip_core_translate(english: [*:0]const u8) callconv(.c) [*:0]const u8 {
    return snip_core_translate_for(snip_core_language(), english);
}

// Initial login status belongs to the host. Reading it must not write an INI.
pub export fn snip_core_sync_autostart(enabled: bool) callconv(.c) void {
    const state = &(core_state orelse return);
    state.cfg.autostart = enabled;
    state.baseline.autostart = enabled;
}

pub export fn snip_core_set_autostart(enabled: bool) callconv(.c) void {
    const state = &(core_state orelse return);
    state.cfg.autostart = enabled;
    state.store();
}

pub export fn snip_core_set_system(language: u32, dark: bool) callconv(.c) void {
    const state = &(core_state orelse return);
    state.cfg.system_language = if (language > 0 and language <= 8) i18n.language(language) else .en;
    state.cfg.system_dark = dark;
}

pub export fn snip_core_set_pictures(path: [*:0]const u8) callconv(.c) void {
    const state = &(core_state orelse return);
    const dir = std.mem.span(path);
    if (dir.len >= state.cfg.pictures.len) return;
    @memcpy(state.cfg.pictures[0..dir.len], dir);
    state.cfg.pictures[dir.len] = 0;
}

pub export fn snip_core_block_apps() callconv(.c) [*:0]const u8 {
    const state = &(core_state orelse return "");
    return @ptrCast(&state.cfg.block_apps);
}

pub export fn snip_core_set_block_apps(text: [*:0]const u8) callconv(.c) bool {
    const state = &(core_state orelse return false);
    const list = std.mem.trim(u8, std.mem.span(text), " \t|");
    const previous = state.cfg.block_apps;
    if (!config.Config.set_text(&state.cfg.block_apps, list)) return false;
    if (!app.save_config_file(state)) {
        state.cfg.block_apps = previous;
        return false;
    }
    state.baseline = state.cfg;
    state.session.stream.push(.{ .kind = .preference });
    return true;
}

// The confirmation checkbox controls only the gesture that opened it.
pub export fn snip_core_disable_exit_ask(source: types.ExitSource) callconv(.c) bool {
    const state = &(core_state orelse return false);
    const previous = state.cfg.exit_ask;
    state.cfg.exit_ask = switch (source) {
        .esc => if (previous == .both or previous == .right_only) .right_only else .never,
        .right => if (previous == .both or previous == .esc_only) .esc_only else .never,
        .close => return false,
    };
    if (!app.save_config_file(state)) {
        state.cfg.exit_ask = previous;
        return false;
    }
    state.baseline = state.cfg;
    state.session.stream.push(.{ .kind = .preference });
    return true;
}

pub export fn snip_core_model_label(slot: u32, name: [*:0]const u8) callconv(.c) void {
    const state = &(core_state orelse return);
    if (slot >= state.prefs.model_names.len) return;
    const target = &state.prefs.model_names[slot];
    const label = std.mem.span(name);
    const n = @min(label.len, target.len - 1);
    @memcpy(target[0..n], label[0..n]);
    target[n] = 0;
    state.prefs.model_slot = null;
    if (state.prefs.active_page == 11) state.prefs.blur();
}

pub export fn snip_core_model_slot() callconv(.c) u32 {
    const state = &(core_state orelse return 8);
    return @intCast(state.prefs.model_slot orelse 8);
}

pub export fn snip_core_model_popup() callconv(.c) bool {
    const state = &(core_state orelse return false);
    return state.prefs.open_combo_id == .model_provider;
}

pub export fn snip_core_model_provider() callconv(.c) u32 {
    const state = &(core_state orelse return 0);
    return @intCast(state.prefs.model_provider);
}

pub export fn snip_core_prefs_model_rect(index: u32) callconv(.c) types.Rect {
    const state = &(core_state orelse return .{});
    if (index >= state.prefs.model_fields.len) return .{};
    return state.prefs.model_fields[index];
}

pub export fn snip_core_prefs_field_rect() callconv(.c) types.Rect {
    const state = &(core_state orelse return .{});
    return state.prefs.native_field_rect();
}

pub export fn snip_core_prefs_field() callconv(.c) u32 {
    const state = &(core_state orelse return 0);
    return @backingInt(state.prefs.field);
}

pub export fn snip_core_prefs_field_text() callconv(.c) [*:0]const u8 {
    const state = &(core_state orelse return "");
    return switch (state.prefs.field) {
        .apply_field => snip_core_block_apps(),
        .choose_save_dir => snip_core_output_dir(false),
        // A new custom directory starts empty. The output itself can still
        // fall back to the screenshot folder until the first Apply.
        .choose_rec_dir => @ptrCast(&state.cfg.rec_dir),
        else => "",
    };
}

pub export fn snip_core_last_dir() callconv(.c) [*:0]const u8 {
    const state = &(core_state orelse return "");
    return @ptrCast(&state.cfg.last_dir);
}

pub export fn snip_core_set_last_dir(path: [*:0]const u8) callconv(.c) void {
    const state = &(core_state orelse return);
    const dir = std.mem.span(path);
    if (!std.mem.eql(u8, dir, std.mem.sliceTo(&state.cfg.last_dir, 0)) and config.Config.set_text(&state.cfg.last_dir, dir))
        state.store();
}

pub export fn snip_core_output_dir(recording: bool) callconv(.c) [*:0]const u8 {
    const state = &(core_state orelse return "");
    return state.cfg.output_dir(recording).ptr;
}

pub export fn snip_core_set_output_dir(recording: bool, path: [*:0]const u8) callconv(.c) bool {
    const state = &(core_state orelse return false);
    const previous = state.cfg;
    if (!state.cfg.set_dir(recording, std.mem.span(path))) return false;
    if (recording) state.cfg.rec_follow_save_dir = false;
    if (!app.save_config_file(state)) {
        state.cfg = previous;
        return false;
    }
    state.baseline = state.cfg;
    state.session.stream.push(.{ .kind = .preference });
    return true;
}

pub export fn snip_core_bgra_to_bgr24(dst: [*]u8, src: [*]const u32, count: usize) callconv(.c) void {
    pixel.bgra_to_rgb24(dst, src, count);
}

pub export fn snip_core_file_stem(date: *const [6]u16, out: [*]u8, capacity: usize) callconv(.c) bool {
    const state = &(core_state orelse return false);
    if (capacity == 0) return false;
    const name = state.cfg.file_stem(date, out[0 .. capacity - 1]) catch return false;
    out[name.len] = 0;
    return true;
}

// Append to the frozen stem. The native filesystem decides whether a
// failed exclusive create or move was a collision and can be retried.
pub export fn snip_core_file_suffix(index: u32, out: *[5]u8) callconv(.c) bool {
    if (index >= 1000) return false;
    if (index == 0) {
        out[0] = 0;
    } else {
        const text = std.fmt.bufPrint(out[0..4], "_{d}", .{index}) catch return false;
        out[text.len] = 0;
    }
    return true;
}

// Validate all overrides before changing any active binding. An empty slot
// keeps its current value. "None" clears an optional shortcut.
pub export fn snip_core_override_hotkeys(keys: *const config.TemporaryKeys) callconv(.c) bool {
    const state = &(core_state orelse return false);
    var pending = state.session.temporary;
    for (keys, &pending, 0..) |*raw, *dest, slot| {
        if (raw[0] == 0) continue;
        if (!config.global_available(slot)) return false;
        const text = std.mem.sliceTo(raw, 0);
        if (text.len == raw.len) return false;
        const key = config.Hotkey.parse(text) orelse return false;
        if (key.key == 0 and config.HotkeySlot.required(slot)) return false;
        const name = key.label(dest) orelse return false;
        if (key.key == 0) @memcpy(dest[0..name.len], name);
        dest[name.len] = 0;
    }
    // Never let a process override silently steal a required shortcut.
    for (0..config.HOTKEY_COUNT) |slot| {
        if (!config.HotkeySlot.required(slot)) continue;
        const key = state.cfg.effective_key(&pending, slot);
        for (0..config.HOTKEY_COUNT) |other| {
            if (slot != other and std.mem.eql(u8, key, state.cfg.effective_key(&pending, other))) return false;
        }
    }
    state.session.temporary = pending;
    return true;
}

// The editor still needs its pin shortcut when the OS registrations are suspended.
pub export fn snip_core_pin_shortcut() callconv(.c) config.Hotkey {
    return if (core_state) |*state| state.session.pin_shortcut() else .{};
}

// The native scroll panel uses the same save command as the editor.
pub export fn snip_core_save_shortcut() callconv(.c) config.Hotkey {
    const state = &(core_state orelse return .{});
    return state.cfg.editor_keys[@backingInt(config.EditorAction.save) - 1];
}

// Global bindings are suspended while recording or using local overlay shortcuts.
pub export fn snip_core_hotkey(slot: u32) callconv(.c) config.Hotkey {
    const state = &(core_state orelse return .{});
    if (!config.global_available(slot) or state.prefs.recording_hk_slot >= 0 or state.session.is_active()) return .{};
    if ((slot == 7 or slot == 8) and !state.session.has_ocr()) return .{};
    return config.Hotkey.parse(state.session.hotkey(slot)) orelse .{};
}

pub export fn snip_core_on_hotkey(slot: u32) callconv(.c) void {
    const state = &(core_state orelse return);
    app.hotkey(state, slot);
}

pub export fn snip_core_hotkey_label(slot: u32, out: *[32]u8) callconv(.c) void {
    out[0] = 0;
    const state = &(core_state orelse return);
    const value = state.session.hotkey(slot);
    if (value.len >= out.len or std.mem.eql(u8, value, "None")) return;
    @memcpy(out[0..value.len], value);
    out[value.len] = 0;
}

// Save through the normal naming rules without presenting the editor.
fn save_area(ctx: ?*anyopaque, _: i32, box: types.Rect, bgra: ?[*]const u32, png: ?[*]const u8, len: usize, _: actions.CaptureAction, _: bool) callconv(.c) bool {
    const state = &(core_state orelse return true);
    const ok: *bool = @ptrCast(ctx orelse return true);
    const host = state.platform.context;
    if (state.cfg.hdr_output) {
        if (state.platform.hdr_output) |send| {
            if (png != null) {
                ok.* = send(host, png, len, 0, null, box.width(), box.height());
                return true;
            }
            _ = send(host, null, 0, 3, null, 0, 0);
        }
    }
    const write = state.platform.image_save_file orelse return true;
    ok.* = write(host, "", state.cfg.default_format, bgra orelse return true, box.width(), box.height(), box.width());
    return true;
}

pub export fn snip_core_quick_save_area(area: types.Rect) callconv(.c) bool {
    var saved = false;
    return snip_core_capture_to(false, &area, save_area, &saved) and saved;
}

// AppKit screens need an explicit display ID. Retina and non-Retina
// coordinates do not share a physical desktop origin.
pub export fn snip_core_quick_save_display(display_id: i32, area: ?*const types.Rect) callconv(.c) bool {
    const state = &(core_state orelse return false);
    const session = &state.session;
    if (session.is_active()) return false;
    session.suppress_first_frame = true;
    const opened = session.begin(.edit);
    session.suppress_first_frame = false;
    if (!opened) return false;
    defer if (session.is_active()) session.cancel();
    for (session.displays.displays[0..@intCast(session.displays.count)], 0..) |d, i| {
        if (d.display_id != display_id) continue;
        const bounds = types.Rect{ .right = d.pixel_width, .bottom = d.pixel_height };
        session.selection = if (area) |box| bounds.intersect(box.*) else bounds;
        if (session.selection.is_empty()) return false;
        session.active_display = @intCast(i);
        return session.finish_quick_save();
    }
    return false;
}

pub export fn snip_core_hotkey_errors(unavailable: u32) callconv(.c) void {
    const state = &(core_state orelse return);
    state.prefs.unavailable_hotkeys = unavailable;
}

// A monitor change invalidates the textures and coordinates of an open session.
pub export fn snip_core_display_changed() callconv(.c) void {
    snip_core_cancel_capture();
}

pub export fn snip_core_cancel_capture() callconv(.c) void {
    const state = &(core_state orelse return);
    if (state.session.is_active()) state.session.cancel();
}

pub export fn snip_core_prefs_blur() callconv(.c) void {
    const state = &(core_state orelse return);
    if (state.prefs.editing_rate) {
        var changed = false;
        state.prefs.commit_rate(&state.cfg, &changed);
        if (changed) state.store();
    }
    state.prefs.blur();
}

// Return true when Dark Theme is currently configured.
pub export fn snip_core_is_dark_theme() callconv(.c) bool {
    const state = &(core_state orelse return false);
    return state.cfg.is_dark();
}

// Begin an incremental scrolling long-screenshot stitcher with the first frame.
pub export fn snip_core_stitch_begin(
    width: i32,
    height: i32,
    first_frame_bgra: ?[*]const u32,
    stride_pixels: i32,
) callconv(.c) bool {
    const state = &(core_state orelse return false);
    const frame = first_frame_bgra orelse return false;
    if (width < 16 or height < 16 or stride_pixels < width) return false;

    if (state.active_stitcher) |*old| {
        old.deinit();
        state.active_stitcher = null;
    }
    var st = stitcher.Stitcher.init(std.heap.c_allocator, @intCast(width), @intCast(height)) catch return false;
    if (!st.feed_frame(frame, @intCast(stride_pixels))) {
        st.deinit();
        return false;
    }
    state.active_stitcher = st;
    return true;
}

// Feed a new scrolled frame into the stitcher and return total stitched height.
pub export fn snip_core_stitch_feed(frame_bgra: ?[*]const u32, stride_pixels: i32) callconv(.c) i32 {
    const state = &(core_state orelse return 0);
    state.session.stream.push(.{ .kind = .long_frame });
    const st = &(state.active_stitcher orelse return 0);
    const frame = frame_bgra orelse return @intCast(st.total_rows());
    if (stride_pixels < @as(i32, @intCast(st.width))) return @intCast(st.total_rows());
    _ = st.feed_frame(frame, @intCast(stride_pixels));
    return @intCast(st.total_rows());
}

// A disconnected display cannot deliver the rest of a pending frame.
pub export fn snip_core_stitch_detach() callconv(.c) void {
    const state = &(core_state orelse return);
    if (state.active_stitcher) |*st| st.partial = false;
}

// Keep geometry and hit testing identical across native long capture panels.
pub export fn snip_core_stitch_bar(bar: *toolbar.LongBar, x: i32, y: i32, pixels: ?[*]u32) callconv(.c) i32 {
    const state = &(core_state orelse return 0);
    const st = &(state.active_stitcher orelse return 0);
    bar.rows = @intCast(st.total_rows());
    bar.position = st.last_pos - st.top_row;
    bar.lost = st.lost;
    bar.full = st.full;
    bar.paint_revision = st.paint_revision;
    bar.partial = st.partial;
    const ocr = state.session.has_ocr();
    return bar.layout(x, y, pixels, &state.platform, state.cfg.is_dark(), snip_core_language(), ocr, @intCast(st.width), @intCast(st.height));
}

// Keep room for the controls and scale just the preview. The original rows
// remain available for full-resolution copy, save and pin after annotation.
pub export fn snip_core_stitch_source(width: i32, height: i32, view: *types.Rect, size: *types.Size) callconv(.c) ?[*]const u32 {
    const state = &(core_state orelse return null);
    const st = &(state.active_stitcher orelse return null);
    if (width < 16 or height < 16 or st.total_rows() == 0) return null;
    size.* = .{ .width = @intCast(st.width), .height = @intCast(st.total_rows()) };
    const fit = snip_core_pin_frame(.{ .right = size.width, .bottom = size.height }, width - @divTrunc(width, 10), height - @divTrunc(height, 5));
    const x = @divTrunc(width - fit.width(), 2);
    const y = @divTrunc(height - fit.height(), 2);
    view.* = .{ .left = x, .top = y, .right = x + fit.width(), .bottom = y + fit.height() };
    return st.result_pixels().ptr;
}

// A native save dialog can dispatch events. Take ownership before calling it
// and return the canvas to the controller if the user cancels.
pub export fn snip_core_stitch_finish(output_mode: i32, display_index: i32, frame: types.Rect) callconv(.c) bool {
    const state = &(core_state orelse return false);
    var st = state.active_stitcher orelse return false;
    // Keep sampling instead of reporting an older, shorter image as saved.
    if (st.partial) return false;
    state.active_stitcher = null;
    const ok = if (output_mode == 0 and state.session.scroll_reply != null)
        state.session.send_scroll(st.result_pixels(), @intCast(st.width), @intCast(st.total_rows()))
    else if (output_mode == 5)
        state.session.begin_pin_edit(frame)
    else
        export_stitch(state, &st, output_mode, display_index, frame);
    // Preserve the desktop origin but report the size of the stitched
    // output, including after entering the scaled long-image editor.
    if (ok) {
        if (state.session.scroll_reply) |*reply| {
            reply.region.right = reply.region.left + @as(i32, @intCast(st.width));
            reply.region.bottom = reply.region.top + @as(i32, @intCast(st.total_rows()));
        }
    }
    if (ok and output_mode >= 0 and output_mode <= 2 and state.cfg.keep_history and state.session.scroll_reply == null) {
        if (state.platform.history) |store| _ = store(state.platform.context, 0, st.result_pixels().ptr, @intCast(st.width), @intCast(st.total_rows()));
    }
    if (ok and output_mode == 5) {
        // Move the allocation, including its leading rows, without a second
        // full-sized bitmap. The stitcher's matching tables can go now.
        state.session.stitch_canvas = st.take_canvas();
    }
    if (ok and output_mode >= 0 and output_mode <= 2) {
        state.session.finish_scroll(switch (output_mode) {
            0 => .copy,
            1 => .save,
            else => .pin,
        });
    }
    if (ok or state.active_stitcher != null) {
        st.deinit();
    } else {
        state.active_stitcher = st;
    }
    return ok;
}

fn export_stitch(state: *app.CoreState, st: *const stitcher.Stitcher, output_mode: i32, display_index: i32, frame: types.Rect) bool {
    const px = st.result_pixels();
    const w: i32 = @intCast(st.width);
    const h: i32 = @intCast(st.total_rows());
    if (px.len == 0 or w <= 0 or h <= 0) return false;

    switch (output_mode) {
        0 => {
            if (state.platform.clipboard_write_image) |f| {
                if (!f(state.platform.context, px.ptr, w, h, w)) return false;
                if (state.cfg.also_save_on_copy) {
                    if (state.platform.image_save_file) |save| _ = save(state.platform.context, "", state.cfg.default_format, px.ptr, w, h, w);
                }
                return true;
            }
        },
        1 => {
            if (state.cfg.quick_save_selection) {
                const save = state.platform.image_save_file orelse return false;
                return save(state.platform.context, "", state.cfg.default_format, px.ptr, w, h, w);
            }
            if (state.platform.image_save_dialog) |f| {
                return f(state.platform.context, "sniplite-long", px.ptr, w, h, w);
            }
        },
        2 => {
            if (state.platform.pin_create) |f| {
                const pin_h = @min(h, frame.height());
                const r = types.Rect{ .left = frame.left, .top = frame.top, .right = frame.left + w, .bottom = frame.top + pin_h };
                if (!f(state.platform.context, display_index, r, px.ptr, w, h, w)) return false;
                if (state.cfg.also_save_on_copy) {
                    if (state.platform.image_save_file) |save| _ = save(state.platform.context, "", state.cfg.default_format, px.ptr, w, h, w);
                }
                return true;
            }
        },
        3, 4 => {
            if (!state.session.has_ocr()) return false;
            return state.session.recognize_output(px.ptr, w, h, output_mode == 4, true);
        },
        else => {},
    }
    return false;
}

// A scrolling capture has no overlay, but uses the same exit policy.
pub export fn snip_core_stitch_can_leave(source: types.ExitSource) callconv(.c) bool {
    const state = &(core_state orelse return true);
    return state.active_stitcher == null or state.session.can_leave(source, false);
}

// Cancel and release active long-screenshot stitcher buffers.
pub export fn snip_core_stitch_cancel() callconv(.c) void {
    const state = &(core_state orelse return);
    if (state.session.stitch_canvas.len == 0) state.session.finish_scroll(.cancel);
    if (state.active_stitcher) |*st| {
        st.deinit();
        state.active_stitcher = null;
    }
}

// A model may need the base OCR runtime first. Keep the two stages
// distinct and never use the capacity of a network buffer as the total.
pub export fn snip_core_download_progress(kind: u32, received: u32, total: u32) callconv(.c) bool {
    const s = &(core_state orelse return false);
    const prefs = &s.prefs;
    if (kind == 2) {
        if (prefs.update.status != .downloading) return false;
        return prefs.update_progress.set(received, total, false) and prefs.active_page == 8;
    }
    if (kind > 1 or prefs.ocr_state != 2) return false;
    return prefs.ocr_progress.set(received, total, kind == 1) and prefs.active_page == 5;
}

// Switch active page in the shared custom-drawn Preferences UI.
pub export fn snip_core_prefs_set_page(page_index: u32) callconv(.c) void {
    const state = &(core_state orelse return);
    state.prefs.set_page(page_index);
}

// Render the shared Preferences canvas; returns true while a 320ms ink ripple is animating.
pub export fn snip_core_prefs_render(
    out_bgra: ?[*]u32,
    width: i32,
    height: i32,
    scale: f32,
    now_ms: f64,
    pulse: ?*types.Rect,
) callconv(.c) bool {
    const state = &(core_state orelse return false);
    const dst = out_bgra orelse return false;
    return state.prefs.render_frame(&state.cfg, &state.platform, dst, width, height, scale, now_ms, pulse);
}

pub export fn snip_core_prefs_cursor(x: i32, y: i32) callconv(.c) types.Cursor {
    const state = &(core_state orelse return .arrow);
    return state.prefs.cursor_at(x, y);
}

// Avoid redrawing an entire canvas for motion inside an unchanged hit target.
pub export fn snip_core_prefs_hover(x: i32, y: i32) callconv(.c) bool {
    const state = &(core_state orelse return false);
    const ui = &state.prefs;
    const id = ui.hovered_id;
    const help = ui.hovered_help_idx;
    const row = ui.hovered_combo_row;
    const scroll = ui.scroll_y;
    var changed = false;
    _ = ui.on_mouse(&state.cfg, .move, x, y, 0, 0, &changed);
    return id != ui.hovered_id or help != ui.hovered_help_idx or row != ui.hovered_combo_row or scroll != ui.scroll_y;
}

pub export fn snip_core_prefs_set_click_support(supported: bool) callconv(.c) void {
    const state = &(core_state orelse return);
    state.prefs.click_effects_available = supported;
}

pub export fn snip_core_prefs_recording_key() callconv(.c) bool {
    const state = &(core_state orelse return false);
    return state.prefs.recording_hk_slot >= 0;
}

// Route pointer move/down/up/wheel into the shared Preferences UI; returns host action code.
pub export fn snip_core_prefs_mouse(
    kind: types.PointerKind,
    x: i32,
    y: i32,
    wheel_y: f32,
    now_ms: f64,
) callconv(.c) u32 {
    const state = &(core_state orelse return 0);
    var changed = false;
    const history_mode = snip_core_history_mode();
    const act = state.prefs.on_mouse(&state.cfg, kind, x, y, wheel_y, now_ms, &changed);
    if (changed) state.session.stream.push(.{ .kind = .preference });
    if (changed) {
        state.store();
        if (history_mode != snip_core_history_mode()) _ = state.session.recall(.settings);
    } else if (act == .clear_history) {
        _ = state.session.recall(.clear);
        return 0;
    } else if (act == .open_ini_file and state.prefs.config_path[0] != 0) {
        // Validate through the host before handing a path to the editor.
        var doc: app.Document = .{};
        if (!doc.read(&state.platform)) return 0;
        defer doc.deinit();
        if (doc.bytes.len == 0 or std.mem.startsWith(u8, doc.bytes, "[sniplite-next]")) state.store();
    }
    return @backingInt(act);
}

// Route key press into the shared Preferences UI (hotkey recording / Esc).
pub export fn snip_core_prefs_key(key: u32, modifiers: u32) callconv(.c) bool {
    const state = &(core_state orelse return false);
    var changed = false;
    const handled = state.prefs.on_key(&state.cfg, key, modifiers, &changed);
    if (changed) {
        state.session.stream.push(.{ .kind = .preference });
        state.store();
    }
    return handled;
}

// Return the pixel rect reserved for the native macOS permissions pane.
pub export fn snip_core_prefs_permission_rect() callconv(.c) types.Rect {
    const state = &(core_state orelse return .{});
    return state.prefs.permission_rect;
}

// Capture the anchor before an asynchronous copy releases the selection.
pub export fn snip_core_selection_center(out: *types.Point) callconv(.c) bool {
    const state = &(core_state orelse return false);
    const s = &state.session;
    const r = s.selection;
    if (!s.is_active() or r.is_empty() or s.active_display < 0 or s.active_display >= s.displays.count) return false;
    const d = s.displays.displays[@intCast(s.active_display)].bounds;
    out.* = .{
        .x = d.left + r.left + @divTrunc(r.width(), 2),
        .y = d.top + r.top + @divTrunc(r.height(), 2),
    };
    return true;
}

// Render a scaled right-hand live stitched thumbnail strip (matching original demo-long.png).
pub export fn snip_core_stitch_preview(out_bgra: ?[*]u32, thumb_w: i32, thumb_h: i32) callconv(.c) bool {
    const state = &(core_state orelse return false);
    const st = &(state.active_stitcher orelse return false);
    const dst = out_bgra orelse return false;
    if (thumb_w <= 4 or thumb_h <= 4 or st.total_rows() == 0) return false;

    const tw_u: usize = @intCast(thumb_w);
    const th_u: usize = @intCast(thumb_h);
    const total_rows = st.total_rows();
    const px = st.result_pixels();

    // Fill dark backdrop (#2B2B2B matching demo-long.png).
    pixel.fill_solid_span(dst, tw_u * th_u, 0xFF2B2B2B);

    // Scale stitched width -> thumb_w while preserving aspect ratio (or fit to thumb_h).
    const scaled_h = @min(th_u, @max(@as(usize, 1), (total_rows * tw_u) / @max(st.width, 1)));
    const scale_y = if (total_rows > scaled_h)
        @as(f32, @floatFromInt(total_rows)) / @as(f32, @floatFromInt(scaled_h))
    else
        1.0;

    for (0..scaled_h) |ty| {
        const sy = @min(total_rows - 1, @as(usize, @intFromFloat(@as(f32, @floatFromInt(ty)) * scale_y)));
        const src_row = px[sy * st.width ..];
        const dst_row = dst + ty * tw_u;
        for (0..tw_u) |tx| {
            const sx = (tx * st.width) / tw_u;
            dst_row[tx] = src_row[sx] | 0xFF000000;
        }
    }

    // Highlight current active viewport band with crisp #1A8CFF border (exact demo-long.png look).
    const vp_top_rel: usize = @intCast(@max(0, st.last_pos - st.top_row));
    const vp_y0: i32 = @intCast(@min(scaled_h -| 1, @as(usize, @intFromFloat(@as(f32, @floatFromInt(vp_top_rel)) / scale_y))));
    const vp_y1: i32 = @intCast(@min(scaled_h, @as(usize, @intFromFloat(@as(f32, @floatFromInt(vp_top_rel + st.height)) / scale_y))));
    const surf = draw.Surface{ .pixels = dst, .stride = thumb_w, .clip = .{ .left = 0, .top = 0, .right = thumb_w, .bottom = thumb_h } };
    if (vp_y1 > vp_y0 + 2) {
        draw.draw_frame(&surf, .{ .left = 0, .top = vp_y0, .right = thumb_w, .bottom = vp_y1 }, 2, 0x1A8CFF, 255);
    }
    return true;
}

comptime {
    if (@import("features").update) _ = update_exports;
    if (@import("features").ocr) {
        _ = ocr_exports;
        _ = @import("capture/ocr_http.zig");
        _ = @import("capture/translation.zig");
    }
    if (@import("features").record) _ = record_exports;
    _ = @import("record/effects.zig");
    _ = @import("record/delta.zig");
    _ = @import("record/palette.zig");
    _ = events;
    _ = types;
    _ = cpu;
    _ = pixel;
    _ = pin;
    _ = draw;
    _ = annotation;
    _ = stitcher;
    _ = config;
    _ = prefs_ui;
    _ = ocr_table;
    _ = gif_enc;
    _ = rotation;
    _ = hdr_png;
}

// A host drains metadata on its own schedule. Images require a separate,
// session-bound request and are never queued with the input stream.
pub export fn snip_core_subscribe(version: u32, mask: u32) callconv(.c) bool {
    const state = &(core_state orelse return false);
    if (version != 1) return false;
    state.session.stream.subscribe(mask);
    return true;
}

pub export fn snip_core_poll(out: ?*events.Event) callconv(.c) bool {
    const state = &(core_state orelse return false);
    const dst = out orelse return false;
    dst.* = state.session.stream.poll() orelse return false;
    return true;
}

pub export fn snip_core_revision(session: u64) callconv(.c) u64 {
    const state = &(core_state orelse return 0);
    const s = &state.session;
    return if (s.settled(session)) s.revision else 0;
}

pub export fn snip_core_snapshot(session: u64, expected: types.Rect, pixels: ?[*]u32, capacity: usize) callconv(.c) bool {
    const state = &(core_state orelse return false);
    const dst = pixels orelse return false;
    const s = &state.session;
    if (!s.settled(session) or !expected.equals(s.selection)) return false;
    const needed = @as(usize, @intCast(expected.width())) * @as(usize, @intCast(expected.height()));
    if (needed == 0 or capacity < needed) return false;
    // A snapshot follows the requested display bounds, even on a zoomed pin.
    return s.compose(false, dst[0..needed]) != null;
}

// An asynchronous command must still refer to the image the worker saw.
pub export fn snip_core_invoke_at(session: u64, revision: u64, button: u32) callconv(.c) bool {
    if (revision == 0 or snip_core_revision(session) != revision) return false;
    return snip_core_invoke(session, button);
}

pub export fn snip_core_invoke(session: u64, button: u32) callconv(.c) bool {
    const state = &(core_state orelse return false);
    if (!state.session.settled(session) or button == 0 or button > @backingInt(toolbar.ToolbarButtonId.action_ok)) return false;
    const id: toolbar.ToolbarButtonId = @fromBackingInt(@intCast(button));
    if (!state.session.accepts(id)) return false;
    state.session.trigger_toolbar_button(id);
    if (state.session.is_active()) state.session.flush_layers() else if (state.cfg.tool_settings_changed(&state.baseline.tools())) state.store();
    return true;
}

const update_exports = struct {
    pub export fn snip_update_check(url: [*:0]const u8, tag: *[24]u8) callconv(.c) update.Status {
        return update.check_release(std.mem.span(url), tag);
    }

    pub export fn snip_update_auto() callconv(.c) bool {
        return if (core_state) |*s| s.cfg.auto_update else false;
    }

    // Borrow the validated tag until the next update request.
    pub export fn snip_update_available_tag() callconv(.c) ?[*:0]const u8 {
        const state = &(core_state orelse return null);
        const u = &state.prefs.update;
        return if (u.status == .available and u.ready()) @ptrCast(&u.tag) else null;
    }

    pub export fn snip_update_asset(json: [*]const u8, len: usize, tag: [*:0]const u8, name: [*:0]const u8, sha: *[32]u8) callconv(.c) u32 {
        return update.asset(json[0..len], std.mem.span(tag), std.mem.span(name), sha);
    }

    pub export fn snip_update_begin(install: bool, tag: *[24]u8) callconv(.c) bool {
        const s = &(core_state orelse return false);
        if (!s.prefs.update.begin(install, tag)) return false;
        s.prefs.update_progress = .{};
        return true;
    }

    pub export fn snip_update_end(result: update.Status, url: ?[*:0]const u8) callconv(.c) update.Status {
        const s = &(core_state orelse return .invalid);
        const u = &s.prefs.update;
        u.status = if (url) |location| u.checked(std.mem.span(location)) else result;
        return u.status;
    }
};

const ocr_exports = struct {
    pub export fn snip_core_ocr_options() callconv(.c) extern struct { engine: u8, language: u8, accurate: bool, reserved: u8 = 0, umi_ocr_address: config.UmiAddress = .{} } {
        const state = &(core_state orelse return .{ .engine = 0, .language = 0, .accurate = true });
        return .{ .engine = state.cfg.ocr_engine, .language = state.cfg.ocr_language, .accurate = state.cfg.ocr_accurate, .umi_ocr_address = state.cfg.umi_ocr_address };
    }

    // Format OCR bounding-box lines into column-preserving tab-separated text.
    pub export fn snip_core_format_ocr_table(
        rects: [*]const types.Rect,
        texts: [*]const [*]const u8,
        lens: [*]const usize,
        line_count: usize,
        out_buf: [*]u8,
        out_cap: usize,
    ) callconv(.c) usize {
        if (line_count == 0 or out_cap == 0) return 0;
        const alloc = std.heap.c_allocator;
        const lines = alloc.alloc(ocr_table.OcrLine, line_count) catch return 0;
        defer alloc.free(lines);

        for (0..line_count) |i| {
            lines[i] = .{ .rect = rects[i], .text = texts[i][0..lens[i]] };
        }
        const formatted = ocr_table.format_ocr_output(alloc, lines) catch return 0;
        defer alloc.free(formatted);

        const n = @min(formatted.len, out_cap - 1);
        @memcpy(out_buf[0..n], formatted[0..n]);
        out_buf[n] = 0;
        return n;
    }

    fn pin_ocr_result(text: [*]const u8, len: usize, ok: bool, _: ?*anyopaque) callconv(.c) void {
        const state = &(core_state orelse return);
        if (!ok or len == 0) return;
        const copy = state.platform.clipboard_write_text orelse return;
        _ = copy(state.platform.context, text, len);
    }

    pub export fn snip_core_pin_ocr(pixels: [*]const u32, w: i32, h: i32) callconv(.c) bool {
        const state = &(core_state orelse return false);
        const recognize = state.platform.ocr_recognize_async orelse return false;
        return state.session.has_ocr() and recognize(state.platform.context, pixels, w, h, w, pin_ocr_result, null);
    }

    pub export fn snip_core_ocr_state(status: c_int) callconv(.c) void {
        const state = &(core_state orelse return);
        if (status != 2) state.prefs.ocr_progress = .{};
        state.prefs.ocr_state = status;
        state.session.set_ocr_installed(status == 1 or status == 4);
    }

    pub export fn snip_core_ocr_dismiss() callconv(.c) void {
        const state = &(core_state orelse return);
        state.session.dismiss_ocr(false);
    }

    pub export fn snip_core_ocr_copied() callconv(.c) void {
        const state = &(core_state orelse return);
        state.session.ocr_copied();
    }

    pub export fn snip_core_ocr_pending() callconv(.c) bool {
        const state = &(core_state orelse return false);
        return state.session.ocr.busy;
    }

    // Convert tab-separated OCR output into a Markdown pipe table.
    pub export fn snip_core_ocr_to_markdown(
        tsv_utf8: ?[*]const u8,
        tsv_len: usize,
        out_buf: ?[*]u8,
        out_cap: usize,
    ) callconv(.c) usize {
        const src = tsv_utf8 orelse return 0;
        const dst = out_buf orelse return 0;
        if (tsv_len == 0 or out_cap < 2) return 0;

        const md = ocr_table.format_markdown_from_tsv(std.heap.c_allocator, src[0..tsv_len]) catch return 0;
        defer std.heap.c_allocator.free(md);
        if (md.len >= out_cap) return 0;
        const n = md.len;
        @memcpy(dst[0..n], md);
        dst[n] = 0;
        return n;
    }
};

const record_exports = struct {
    pub export fn snip_core_capture_gif() callconv(.c) void {
        const state = &(core_state orelse return);
        app.dispatch(state, .record_gif);
    }

    // Begin streaming animated GIF89a recording.
    pub export fn snip_core_rec_begin(width: i32, height: i32, fps: i32) callconv(.c) bool {
        const state = &(core_state orelse return false);
        if (width <= 0 or height <= 0 or width > 4096 or height > 4096) return false;
        if (state.active_gif) |*old| {
            old.deinit();
            state.active_gif = null;
        }
        state.active_gif = gif_enc.GifEncoder.init(std.heap.c_allocator, @intCast(width), @intCast(height), @intCast(@max(fps, 5))) catch return false;
        return true;
    }

    // Append one captured BGRA frame into the active GIF89a recording.
    pub export fn snip_core_rec_feed(frame_bgra: ?[*]const u32, stride_pixels: i32) callconv(.c) bool {
        return snip_core_rec_delta(frame_bgra, stride_pixels, null, 0);
    }

    pub export fn snip_core_rec_delta(frame_bgra: ?[*]const u32, stride_pixels: i32, previous: ?[*]const u32, previous_stride: i32) callconv(.c) bool {
        const state = &(core_state orelse return false);
        const enc = &(state.active_gif orelse return false);
        const frame = frame_bgra orelse return false;
        if (stride_pixels < enc.width or (previous != null and previous_stride < enc.width)) return false;
        const start = enc.out.items.len;
        const offset = enc.delay_offset;
        enc.add_delta(frame, @intCast(stride_pixels), previous, @intCast(@max(0, previous_stride))) catch {
            enc.out.shrinkRetainingCapacity(start);
            enc.delay_offset = offset;
            return false;
        };
        return true;
    }

    pub export fn snip_core_rec_flush_at(stream: ?*anyopaque, end_ms: f64, final: bool) callconv(.c) bool {
        const state = &(core_state orelse return false);
        const enc = &(state.active_gif orelse return false);
        enc.hold_until(end_ms) catch {
            snip_core_rec_cancel();
            return false;
        };
        return snip_core_rec_flush(stream, final);
    }

    // Write completed frames only after their on-screen duration is known. Reuse
    // the frame buffer so memory stays bounded even for long recordings.
    pub export fn snip_core_rec_flush(stream: ?*anyopaque, final: bool) callconv(.c) bool {
        const state = &(core_state orelse return false);
        const enc = &(state.active_gif orelse return false);
        defer if (final) snip_core_rec_cancel();
        const fp = stream orelse return false;
        const bytes = if (final) enc.finish() catch return false else enc.out.items;
        if (c_file.fwrite(bytes.ptr, 1, bytes.len, fp) != bytes.len) return false;
        enc.out.clearRetainingCapacity();
        enc.delay_offset = 0;
        return true;
    }

    // Finalize an in-memory GIF89a stream and write it to path_utf8.
    pub export fn snip_core_rec_finish_file(path_utf8: ?[*:0]const u8) callconv(.c) bool {
        const path = path_utf8 orelse return false;
        if (core_state == null or core_state.?.active_gif == null) return false;
        const fp = c_file.open(path, "wb") orelse {
            snip_core_rec_cancel();
            return false;
        };
        const ok = snip_core_rec_flush(fp, true);
        return c_file.fclose(fp) == 0 and ok;
    }

    // Discard active GIF89a recording buffers.
    pub export fn snip_core_rec_cancel() callconv(.c) void {
        const state = &(core_state orelse return);
        if (state.active_gif) |*enc| {
            enc.deinit();
            state.active_gif = null;
        }
    }

    // Share recording controls across native window hosts.
    // User bindings take precedence over the temporary recording shortcut.
    pub export fn snip_core_record_pause_available(bindings: *const [config.HOTKEY_COUNT]config.Hotkey) callconv(.c) bool {
        if (snip_core_prefs_recording_key()) return false;
        for (bindings) |key| {
            if (key.key == 'P' and key.modifiers == (types.MOD_CTRL | types.MOD_SHIFT)) return false;
        }
        return true;
    }

    const record_region = @import("record/region.zig");

    pub export fn snip_core_record_guide(bar: *const record.Bar, border: bool, panning: bool) callconv(.c) record_region.Guide {
        return record_region.guide(bar, border, panning);
    }

    pub export fn snip_core_record_drag(bar: *const record.Bar, initial: types.Rect, screen: types.Rect, edges: i32, dx: i32, dy: i32) callconv(.c) types.Rect {
        return record_region.drag(bar, initial, screen, edges, dx, dy);
    }

    pub export fn snip_core_record_dimensions(width: i32, height: i32, gif: bool) callconv(.c) types.Size {
        return record_region.dimensions(width, height, gif);
    }

    pub export fn snip_core_record_init(bar: *record.Bar, as_gif: bool) callconv(.c) void {
        const state = &(core_state orelse return);
        record.init(bar, &state.cfg, as_gif, state.prefs.click_effects_available);
    }

    pub export fn snip_core_record_size(bar: *const record.Bar, scale: f32) callconv(.c) types.Size {
        return .{ .width = snip_core_record_bar(bar, scale, -1, -1, null), .height = record_view.total_height(bar, scale) };
    }

    pub export fn snip_core_record_bar(bar: *const record.Bar, scale: f32, x: i32, y: i32, pixels: ?[*]u32) callconv(.c) i32 {
        const state = &(core_state orelse return 0);
        return record_view.layout(bar, scale, x, y, pixels, &state.platform, &state.cfg, state.prefs.click_effects_available, null);
    }

    pub export fn snip_core_record_pointer(bar: *record.Bar, kind: types.PointerKind, hit: i32) callconv(.c) record.PointerResult {
        const state = &(core_state orelse return .{});
        return record.pointer(bar, kind, hit, state.prefs.click_effects_available);
    }

    pub export fn snip_core_record_action(bar: *record.Bar, control: i32, now: u64) callconv(.c) record.Effect {
        const state = &(core_state orelse return .ignore);
        return record.dispatch(bar, control, now, state.prefs.click_effects_available, &state.session.stream);
    }

    pub export fn snip_core_record_audio(bar: *record.Bar, active: i32, interrupted: i32) callconv(.c) bool {
        return record.audio_changed(bar, active, interrupted);
    }

    pub export fn snip_core_record_ack(bar: *record.Bar, ok: bool, now: u64) callconv(.c) bool {
        const state = &(core_state orelse return false);
        return record.acknowledge(bar, ok, now, &state.session.stream);
    }

    pub export fn snip_core_record_notice(buf: *[256]u8, interrupted: bool, active: i32, missing: i32, lost: i32) callconv(.c) [*:0]const u8 {
        const state = &(core_state orelse return "");
        return record_view.saved(.{ .language = state.cfg.active_language() }, buf, interrupted, active, missing, lost).ptr;
    }

    pub export fn snip_core_record_extension(bar: *const record.Bar) callconv(.c) [*:0]const u8 {
        return @tagName(bar.format).ptr;
    }

    pub export fn snip_core_record_bitrate(bar: *const record.Bar) callconv(.c) u32 {
        return record.bitrate(bar);
    }

    pub export fn snip_core_record_recovering(bar: *record.Bar, lost: bool) callconv(.c) bool {
        return record.recovering(bar, lost);
    }

    pub export fn snip_core_record_started(bar: *record.Bar, now: u64) callconv(.c) bool {
        return record.started(bar, now);
    }

    pub export fn snip_core_record_finish(bar: *record.Bar) callconv(.c) bool {
        return record.finish(bar);
    }

    pub export fn snip_core_record_tick(bar: *record.Bar, now: u64) callconv(.c) record.Tick {
        return record.tick(bar, now);
    }

    pub export fn snip_core_record_status(bar: *const record.Bar) callconv(.c) i32 {
        return @backingInt(record.status(bar));
    }

    pub export fn snip_core_record_hint(bar: *const record.Bar, scale: f32, shortcut: bool, center: *i32) callconv(.c) ?[*:0]const u8 {
        const state = &(core_state orelse return null);
        var hint = record_view.Hint{ .shortcut = shortcut };
        _ = record_view.layout(bar, scale, -1, -1, null, &state.platform, &state.cfg, state.prefs.click_effects_available, &hint);
        center.* = hint.center;
        return hint.text;
    }

    pub export fn snip_core_record_remember(bar: *const record.Bar) callconv(.c) void {
        const state = &(core_state orelse return);
        if (record.remember(&state.cfg, bar, state.prefs.click_effects_available)) state.store();
    }
};
