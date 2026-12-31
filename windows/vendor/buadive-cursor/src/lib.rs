pub mod apps;
pub mod clipboard;
pub mod input;
pub mod screenshot;

/// Monster Dive draws its own character; the original's animated cursor is not used.
pub struct CursorAnimator;
impl CursorAnimator {
    pub fn follow(&self, _x: i32, _y: i32) {}
}

pub use apps::{AppCatalog, FileEntry, InstalledApp};
pub use clipboard::{
    clipboard_read, clipboard_write_files, clipboard_write_image_file, clipboard_write_image_rgba,
    clipboard_write_text, ClipboardContent,
};
pub use input::{
    catmull_rom_resample, compute_eased_relative_steps, compute_relative_drag_steps,
    confirm_dialog_hwnd, cursor_pos, emergency_release_all_inputs, ensure_foreground_pointer_allowed,
    ensure_not_confirm_dialog, focus_window_by_hwnd, foreground_window_rect, generate_arc_points,
    generate_ellipse_points, generate_star_points, held_inputs_count, hold_key, hover_point,
    is_confirm_dialog_protected, is_synthetic_escape_active, manage_window_hwnd, mouse_click,
    mouse_drag, mouse_drag_cancellable, mouse_drag_drop, mouse_drag_ext, mouse_draw_strokes,
    mouse_scroll, relative_move, send_hotkey, set_confirm_dialog_hwnd, subdivide_polyline,
    type_unicode_text, BatchCursorScope, DragOptions, EaseCurve, MouseButton, WindowAction,
};
pub use screenshot::{
    capture_raw_bgra_frame, capture_screenshot, capture_snippet,
    capture_snippet_sized, RawBgraFrame, ScreenResolution, ScreenshotResult, ScreenshotScope,
    SnippetResult,
};
