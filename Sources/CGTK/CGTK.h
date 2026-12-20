// GTK 4 and WebKitGTK system header umbrella for SwiftDuet's Linux port.

#include <gtk/gtk.h>
#include <gtk/gtkunixprint.h>
#include <webkit/webkit.h>
#include <sys/epoll.h>
#include <sys/prctl.h>

// GLib flag constants whose Swift import representation varies across distributions (scoped enum members where headers
// mark the enum as flags, versus global constants where they do not).

/// `G_APPLICATION_NON_UNIQUE`, exposed under a consistent name across distributions.
static const GApplicationFlags CGTKApplicationNonUnique = G_APPLICATION_NON_UNIQUE;

/// `G_SIGNAL_MATCH_DATA`, exposed under a consistent name across distributions.
static const GSignalMatchType CGTKSignalMatchData = G_SIGNAL_MATCH_DATA;

/// Connection flags for SwiftDuet's private D-Bus session bus connection.
static const GDBusConnectionFlags CGTKDBusMessageBusClient =
    G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT | G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION;

/// `G_DBUS_CALL_FLAGS_NONE` and `G_DBUS_CALL_FLAGS_NO_AUTO_START`, exposed under consistent names across distributions.
static const GDBusCallFlags CGTKDBusCallNone = G_DBUS_CALL_FLAGS_NONE;
static const GDBusCallFlags CGTKDBusCallNoAutoStart = G_DBUS_CALL_FLAGS_NO_AUTO_START;

/// `G_DBUS_SIGNAL_FLAGS_NONE`, exposed under a consistent name across distributions.
static const GDBusSignalFlags CGTKDBusSignalNone = G_DBUS_SIGNAL_FLAGS_NONE;

/// `G_BUS_NAME_OWNER_FLAGS_NONE` and `G_BUS_NAME_WATCHER_FLAGS_NONE`, exposed under consistent names across
/// distributions.
static const GBusNameOwnerFlags CGTKBusNameOwnerNone = G_BUS_NAME_OWNER_FLAGS_NONE;
static const GBusNameWatcherFlags CGTKBusNameWatcherNone = G_BUS_NAME_WATCHER_FLAGS_NONE;

/// `G_OUTPUT_STREAM_SPLICE_CLOSE_SOURCE` and `G_OUTPUT_STREAM_SPLICE_CLOSE_TARGET`, exposed under a consistent name
/// across distributions.
static const GOutputStreamSpliceFlags CGTKSpliceCloseStreams =
    G_OUTPUT_STREAM_SPLICE_CLOSE_SOURCE | G_OUTPUT_STREAM_SPLICE_CLOSE_TARGET;

/// No drag action, with which `gdk_drop_finish` says that a drop failed, exposed under a consistent name across
/// distributions.
static const GdkDragAction CGTKDragActionNone = 0;

/// Disables transparent huge pages for the process and those it starts afterwards. Swift can't call `prctl`, which is
/// variadic. Returns 0, or -1 with the reason in `errno`.
static inline int CGTKDisableTransparentHugePages(void) {
    return prctl(PR_SET_THP_DISABLE, 1UL, 0UL, 0UL, 0UL);
}
