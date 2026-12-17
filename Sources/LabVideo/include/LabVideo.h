// Windows video player control for the SwiftDuet Lab overlay demo, wrapping Media Foundation's media engine. Because
// Media Foundation uses COM objects that cannot be constructed directly from Swift, this control is implemented in C.

#ifndef LABVIDEO_H
#define LABVIDEO_H

#include <stdbool.h>
#include <stdint.h>

#pragma clang assume_nonnull begin

/// Notification code sent to the parent window when the player cannot play a file.
static const uint32_t LabVideoFailed = 1;

/// Creates a video player child window inside `parent` on the parent window's thread.
///
/// Clicking the control toggles between playing and pausing, and playback loops automatically at the end of the file.
/// The control is destroyed when its parent is destroyed. If a file cannot be played, the parent receives a `WM_NOTIFY`
/// message with code ``LabVideoFailed``.
///
/// - Returns: The child window handle (`HWND`), or `NULL` if creation failed.
void *_Nullable LabVideoCreate(void *parent);

/// Starts playing the media file at `path`. Safe to call from any thread.
void LabVideoPlay(void *player, const uint16_t *path);

/// Pauses playback. Safe to call from any thread.
void LabVideoPause(void *player);

#pragma clang assume_nonnull end

#endif
