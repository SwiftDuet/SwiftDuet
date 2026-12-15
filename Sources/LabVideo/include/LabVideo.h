// A video player of Windows's, for the lab's window with native overlays: a control, as Win32's are, that plays a file
// with Media Foundation's engine. Media Foundation is made of COM objects, which Swift can't make, so it's in C.

#ifndef LABVIDEO_H
#define LABVIDEO_H

#include <stdbool.h>
#include <stdint.h>

#pragma clang assume_nonnull begin

/// The code with which a player tells its parent that the system can't play the file.
static const uint32_t LabVideoFailed = 1;

/// Creates the player as a child of a window, Win32's handle `parent`, on the thread of that window.
///
/// A click pauses the video or plays it again, and it starts again when it ends. The player is destroyed with its
/// parent, which receives a `WM_NOTIFY` whose code is ``LabVideoFailed`` if the system can't play a file.
///
/// - Returns: The player's handle, or `NULL` if it can't be created.
void *_Nullable LabVideoCreate(void *parent);

/// Plays a file, given its path. It can be called on any thread.
void LabVideoPlay(void *player, const uint16_t *path);

/// Pauses the video. It can be called on any thread.
void LabVideoPause(void *player);

#pragma clang assume_nonnull end

#endif
