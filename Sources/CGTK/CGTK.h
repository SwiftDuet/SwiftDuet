// GTK 4 and WebKitGTK, as SwiftDuet's Linux port uses them, with what it needs of the system's own headers.

#include <gtk/gtk.h>
#include <gtk/gtkunixprint.h>
#include <webkit/webkit.h>
#include <sys/epoll.h>

// GLib's flags that SwiftDuet uses, whose names in Swift differ from one installation to another: members of the
// flags' type where the headers mark the enumeration as flags, and global constants where they don't.

/// `G_APPLICATION_NON_UNIQUE`, under the same name everywhere.
static const GApplicationFlags CGTKApplicationNonUnique = G_APPLICATION_NON_UNIQUE;

/// `G_SIGNAL_MATCH_DATA`, under the same name everywhere.
static const GSignalMatchType CGTKSignalMatchData = G_SIGNAL_MATCH_DATA;

/// The flags of a connection of SwiftDuet's own to the session bus, under the same name everywhere.
static const GDBusConnectionFlags CGTKDBusMessageBusClient =
    G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT | G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION;

/// `G_DBUS_CALL_FLAGS_NONE` and `G_DBUS_CALL_FLAGS_NO_AUTO_START`, under the same names everywhere.
static const GDBusCallFlags CGTKDBusCallNone = G_DBUS_CALL_FLAGS_NONE;
static const GDBusCallFlags CGTKDBusCallNoAutoStart = G_DBUS_CALL_FLAGS_NO_AUTO_START;

/// `G_DBUS_SIGNAL_FLAGS_NONE`, under the same name everywhere.
static const GDBusSignalFlags CGTKDBusSignalNone = G_DBUS_SIGNAL_FLAGS_NONE;

/// `G_BUS_NAME_OWNER_FLAGS_NONE` and `G_BUS_NAME_WATCHER_FLAGS_NONE`, under the same names everywhere.
static const GBusNameOwnerFlags CGTKBusNameOwnerNone = G_BUS_NAME_OWNER_FLAGS_NONE;
static const GBusNameWatcherFlags CGTKBusNameWatcherNone = G_BUS_NAME_WATCHER_FLAGS_NONE;
