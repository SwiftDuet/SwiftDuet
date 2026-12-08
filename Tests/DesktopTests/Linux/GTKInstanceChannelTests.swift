@testable import SwiftDuet
import CGTK
import Foundation
import Synchronization
import Testing

/// A connection of the tests' own to the session bus, apart from the one that GLib shares in the process, so that the
/// names and objects of a test go when it closes.
private final class BusConnection: @unchecked Sendable {
    /// The connection.
    let pointer: OpaquePointer

    /// Connects to the session bus, or returns `nil` if there's none.
    init?() {
        var error: UnsafeMutablePointer<GError>?
        guard let address = g_dbus_address_get_for_bus_sync(G_BUS_TYPE_SESSION, nil, &error) else {
            _ = takeMessage(of: error)
            return nil
        }
        defer { g_free(address) }
        guard let connection = g_dbus_connection_new_for_address_sync(
            address,
            CGTKDBusMessageBusClient,
            nil,
            nil,
            &error
        ) else {
            _ = takeMessage(of: error)
            return nil
        }
        g_dbus_connection_set_exit_on_close(connection, 0)
        pointer = connection
    }

    deinit {
        g_dbus_connection_close_sync(pointer, nil, nil)
        g_object_unref(UnsafeMutableRawPointer(pointer))
    }

    /// Asks for a bus name, and returns whether the connection owns it now.
    func own(_ name: String) -> Bool {
        guard let reply = DBus.callAndWait(
            pointer,
            destination: "org.freedesktop.DBus",
            path: "/org/freedesktop/DBus",
            interface: "org.freedesktop.DBus",
            method: "RequestName",
            parameters: DBusValue.tuple([DBusValue.string(name), DBusValue.uint32(4)])
        ) else {
            return false
        }
        defer { g_variant_unref(reply) }
        return DBusValue.uint32(in: reply, at: 0) == 1
    }

    /// Whether a bus name has an owner.
    func hasOwner(_ name: String) -> Bool {
        guard let reply = DBus.callAndWait(
            pointer,
            destination: "org.freedesktop.DBus",
            path: "/org/freedesktop/DBus",
            interface: "org.freedesktop.DBus",
            method: "NameHasOwner",
            parameters: DBusValue.tuple([DBusValue.string(name)])
        ) else {
            return false
        }
        defer { g_variant_unref(reply) }
        return DBusValue.child(of: reply, at: 0) { g_variant_get_boolean($0) } != 0
    }

    /// Calls `Open` on the instance that owns `name`, as a later instance does, and returns whether it answered.
    func open(_ uris: [String], activationToken: String, on name: String) -> Bool {
        guard let reply = DBus.callAndWait(
            pointer,
            destination: name,
            path: GTKInstanceChannel.path,
            interface: GTKInstanceChannel.interfaceName,
            method: "Open",
            parameters: DBusValue.tuple([DBusValue.strings(uris), DBusValue.string(activationToken)]),
            timeout: 5000
        ) else {
            return false
        }
        g_variant_unref(reply)
        return true
    }
}

/// A first instance of the tests' own, which owns a name on its connection and writes down the calls of `Open`.
///
/// Its object answers in a main context of its own, which the test iterates, because GTK's thread, which iterates
/// GLib's default one, waits for the answer while the channel forwards.
private final class FakeFirstInstance {
    /// What the instance's object was given, in order: the URIs and the token of each call.
    nonisolated static let calls = Mutex<[(uris: [String], token: String)]>([])

    /// The connection, which owns the name.
    let connection: BusConnection
    /// The context in which the object answers.
    let context: OpaquePointer
    /// The object's registration.
    private let registration: guint

    /// Exports the object on `connection`, in a context of its own, and owns `name`, or returns `nil` if it can't.
    init?(owning name: String, on connection: BusConnection) {
        self.connection = connection
        context = g_main_context_new()
        g_main_context_push_thread_default(context)
        var vtable = GDBusInterfaceVTable()
        vtable.method_call = handleFakeInstanceCall
        registration = g_dbus_connection_register_object(
            connection.pointer,
            GTKInstanceChannel.path,
            fakeInterfaceInfo,
            &vtable,
            nil,
            nil,
            nil
        )
        g_main_context_pop_thread_default(context)
        Self.calls.withLock { $0 = [] }
        guard registration != 0, connection.own(name) else {
            return nil
        }
    }

    deinit {
        if registration != 0 {
            g_dbus_connection_unregister_object(connection.pointer, registration)
        }
        g_main_context_unref(context)
    }
}

/// The interface that the channel exports, written again, so that the test also checks what the channel calls.
private nonisolated(unsafe) let fakeInterfaceInfo = DBus.interface("org.swiftduet.Instance", in: """
<node>
  <interface name="org.swiftduet.Instance">
    <method name="Open">
      <arg name="uris" type="as" direction="in"/>
      <arg name="activationToken" type="s" direction="in"/>
    </method>
  </interface>
</node>
""")

/// The `GDBusInterfaceMethodCallFunc` of the fake first instance: writes the call down, and answers it.
private func handleFakeInstanceCall(
    _ connection: OpaquePointer?,
    _ sender: UnsafePointer<gchar>?,
    _ path: UnsafePointer<gchar>?,
    _ interface: UnsafePointer<gchar>?,
    _ method: UnsafePointer<gchar>?,
    _ parameters: OpaquePointer?,
    _ invocation: OpaquePointer?,
    _ data: gpointer?
) {
    guard let invocation, let parameters else {
        return
    }
    let uris = DBusValue.strings(in: parameters, at: 0)
    let token = DBusValue.string(in: parameters, at: 1)
    FakeFirstInstance.calls.withLock { $0.append((uris, token)) }
    g_dbus_method_invocation_return_value(invocation, nil)
}

/// A value that closures on other threads change, behind a lock.
private final class Shared<Value: Sendable>: Sendable {
    /// The value.
    private let value: Mutex<Value>

    /// Starts with `value`.
    init(_ value: Value) {
        self.value = Mutex(value)
    }

    /// Reads or changes the value, holding the lock.
    func withLock<Result>(_ body: (inout Value) -> Result) -> Result {
        value.withLock { body(&$0) }
    }
}

/// What receives URLs in the claims whose instance mustn't, or needn't, receive any.
private let ignoreURLs: @Sendable ([URL]) -> Void = { _ in }

/// A bus name that no other test uses.
private func uniqueIdentifier() -> String {
    "org.swiftduet.InstanceChannelTests.U" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
}

extension ScreenTests {
    /// The instances of an application meeting on the session's D-Bus: the first one receives what later ones are
    /// launched to open, and a later one gives it to the first.
    @MainActor
    @Suite(.serialized)
    struct GTKInstanceChannelTests {
        @Test func theFirstInstanceReceivesWhatLaterOnesOpen() async throws {
            let identifier = uniqueIdentifier()
            let first = try #require(BusConnection())
            let later = try #require(BusConnection())
            let received = Shared<[[URL]]>([])
            let claim = GTKThread.sync {
                GTKInstanceChannel.claim(identifier, on: first.pointer, opening: [], activationToken: nil) { urls in
                    received.withLock { $0.append(urls) }
                }
            }
            #expect(claim == .first)
            #expect(later.hasOwner(identifier))

            let uris = ["duet://login?code=42", "file:///tmp/notes%20a.txt"]
            #expect(later.open(uris, activationToken: "token-1", on: identifier))
            #expect(await wait { received.withLock { !$0.isEmpty } })
            #expect(received.withLock { $0 } == [uris.compactMap { URL(string: $0) }])
            // The next window activated takes the token, once.
            #expect(GTKThread.sync { GTKInstanceChannel.takeActivationToken() } == "token-1")
            #expect(GTKThread.sync { GTKInstanceChannel.takeActivationToken() } == nil)

            // A later instance launched without a token, or to open nothing, asks the first to reopen.
            #expect(later.open([], activationToken: "", on: identifier))
            #expect(await wait { received.withLock { $0.count == 2 } })
            #expect(received.withLock { $0.last } == [])
            #expect(GTKThread.sync { GTKInstanceChannel.takeActivationToken() } == nil)
        }

        @Test func aLaterInstanceGivesTheFirstWhatItOpens() async throws {
            let identifier = uniqueIdentifier()
            let firstConnection = try #require(BusConnection())
            let fake = try #require(FakeFirstInstance(owning: identifier, on: firstConnection))
            let later = try #require(BusConnection())
            let claim = Shared<GTKInstanceChannel.Claim?>(nil)
            let uris = ["duet://login?code=42"]
            GTKThread.post {
                let result = GTKInstanceChannel.claim(
                    identifier,
                    on: later.pointer,
                    opening: uris,
                    activationToken: "token-2"
                ) { _ in
                    Issue.record("A later instance received URLs")
                }
                claim.withLock { $0 = result }
            }
            let context = fake.context
            #expect(await wait {
                g_main_context_iteration(context, 0)
                return claim.withLock { $0 } != nil
            })
            #expect(claim.withLock { $0 } == .forwarded)
            let calls = FakeFirstInstance.calls.withLock { $0 }
            #expect(calls.map(\.uris) == [uris])
            #expect(calls.map(\.token) == ["token-2"])
            // The later instance didn't keep the object that it exported while it claimed, so it can export it again.
            let again = GTKThread.sync {
                GTKInstanceChannel.claim(
                    uniqueIdentifier(),
                    on: later.pointer,
                    opening: [],
                    activationToken: nil,
                    receive: ignoreURLs
                )
            }
            #expect(again == .first)
        }

        @Test func aLaterInstanceRunsAloneIfTheFirstDoesntAnswer() throws {
            let identifier = uniqueIdentifier()
            // A program owns the name, but has no instance's object.
            let owner = try #require(BusConnection())
            #expect(owner.own(identifier))
            let later = try #require(BusConnection())
            let claim = GTKThread.sync {
                GTKInstanceChannel.claim(
                    identifier,
                    on: later.pointer,
                    opening: [],
                    activationToken: nil,
                    receive: ignoreURLs
                )
            }
            #expect(claim == .alone)
        }

        @Test func withoutASessionBusTheInstanceRunsAlone() {
            let claim = GTKThread.sync {
                GTKInstanceChannel.claim(
                    uniqueIdentifier(),
                    on: nil,
                    opening: [],
                    activationToken: nil,
                    receive: ignoreURLs
                )
            }
            #expect(claim == .alone)
        }
    }
}
