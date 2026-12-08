import CGTK

// MARK: - GTKModalDialog

/// A modal dialog of SwiftDuet's own, drawn inside a ``GTKWindow`` over its content, on ``GTKThread``, where it's
/// created and used only.
///
/// `GtkAlertDialog` has no text field, and `GtkMessageDialog` is deprecated, so the dialog is made of widgets of GTK's
/// own, as libadwaita's `AdwAlertDialog` is: a layer that covers the window's menu bar and content, slightly darkened,
/// and takes the clicks, with a panel in its centre, in the theme's colours: the title in bold and the message, centred,
/// the fields, each under its title, if it has one, and the buttons in a row, in the actions' order, so that the primary one is at the
/// trailing end, as GNOME puts it, with the style of a suggested action.
///
/// The dialog is drawn by the window, so showing it creates no surface of its own: with GTK's OpenGL renderer, creating
/// and destroying a surface can block GTK's thread in the graphics driver, for more than a second on some machines. It's
/// modal only for its window, as a sheet is on macOS: ``GTKWindow/showDialog(_:focus:defaultWidget:)`` keeps the user's
/// clicks and keys, and the menu bar's shortcuts, from the window's content while it's shown, and the application's
/// other windows go on. The primary button is the window's default, which the Return key chooses in the fields, and has
/// the keyboard when there's no field; otherwise, the first field has it. The dialog takes the Escape key and chooses the cancel action's button, or
/// nothing if there's none.
final class GTKModalDialog: @unchecked Sendable {
    /// The layer that covers the window's content, with the panel in its centre, to which the object keeps a reference.
    private let layer: UnsafeMutablePointer<GtkWidget>
    /// The fields in which the user types, in the request's order.
    private let entries: [UnsafeMutablePointer<GtkWidget>]
    /// The fields' titles, in their order; empty for a field without one, which shows none.
    let fieldTitles: [String]
    /// The buttons, in the actions' order: the last is the primary one.
    let buttons: [UnsafeMutablePointer<GtkWidget>]
    /// The index of the button that the Escape key chooses, or `nil` if it chooses none.
    private let cancelIndex: Int?
    /// Takes the Escape key, before the dialog's widgets.
    private let keys: OpaquePointer
    /// Receives GTK's signals.
    private lazy var signals = SignalReceiver(self)
    /// The window the dialog is shown over, while it's shown.
    private var parent: GTKWindow?
    /// What to call when the user chooses a button; `nil` before the dialog is shown and after it ended.
    private var completion: (@Sendable (ModalDialogAnswer) -> Void)?
    /// The texts of the fields when the dialog ended.
    private var finalTexts: [String] = []
    /// Whether the dialog ended, and was removed from its window. It can't be shown afterwards.
    private(set) var hasEnded = false

    /// The style class of the primary button, which GTK's themes give the colour of a suggested action.
    static let primaryClass = "suggested-action"
    /// The style class of the layer, which ``prepareStyle()`` defines.
    private static let layerClass = "swiftduet-dialog-layer"
    /// The style class of the panel, which ``prepareStyle()`` defines.
    private static let panelClass = "swiftduet-dialog"

    /// Creates the dialog of `request`, on GTK's thread, without showing it.
    init(_ request: ModalDialogRequest) {
        precondition(GTKThread.isCurrent, "SwiftDuet: a modal dialog must be created on GTK's thread")
        Self.prepareStyle()
        guard let layer = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0),
              let panel = gtk_box_new(GTK_ORIENTATION_VERTICAL, 12),
              let row = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 12),
              let title = gtk_label_new(request.title),
              let message = gtk_label_new(request.message),
              let keys = gtk_event_controller_key_new() else {
            preconditionFailure("SwiftDuet: could not create a modal dialog")
        }
        g_object_ref_sink(layer)
        self.layer = layer
        self.keys = keys
        cancelIndex = request.cancelIndex
        gtk_widget_add_css_class(layer, Self.layerClass)
        gtk_widget_set_hexpand(layer, 1)
        gtk_widget_set_vexpand(layer, 1)

        // The theme's colours of a window, in a panel in the layer's centre.
        gtk_widget_add_css_class(panel, "background")
        gtk_widget_add_css_class(panel, Self.panelClass)
        gtk_widget_set_halign(panel, GTK_ALIGN_CENTER)
        gtk_widget_set_valign(panel, GTK_ALIGN_CENTER)
        gtk_widget_set_vexpand(panel, 1)
        gtk_widget_set_size_request(panel, 300, -1)
        gtk_widget_set_margin_start(panel, 12)
        gtk_widget_set_margin_end(panel, 12)
        gtk_widget_set_margin_top(panel, 12)
        gtk_widget_set_margin_bottom(panel, 12)
        gtk_box_append(gObject(layer), panel)

        for label in [title, message] {
            let opaque = gOpaque(label)
            gtk_label_set_wrap(opaque, 1)
            gtk_label_set_wrap_mode(opaque, PANGO_WRAP_WORD_CHAR)
            gtk_label_set_justify(opaque, GTK_JUSTIFY_CENTER)
            gtk_label_set_max_width_chars(opaque, 50)
            gtk_widget_set_halign(label, GTK_ALIGN_CENTER)
            gtk_box_append(gObject(panel), label)
        }
        Self.emphasise(gOpaque(title))
        gtk_widget_set_visible(message, request.message.isEmpty ? 0 : 1)

        fieldTitles = request.fields.map(\.title)
        entries = request.fields.map { field in
            guard let column = gtk_box_new(GTK_ORIENTATION_VERTICAL, 4), let entry = gtk_entry_new() else {
                preconditionFailure("SwiftDuet: could not create a modal dialog")
            }
            gtk_widget_set_margin_top(column, 6)
            if !field.title.isEmpty, let title = gtk_label_new(field.title) {
                gtk_label_set_xalign(gOpaque(title), 0)
                gtk_label_set_wrap(gOpaque(title), 1)
                gtk_box_append(gObject(column), title)
            }
            gtk_editable_set_text(gOpaque(entry), field.initialValue)
            gtk_entry_set_activates_default(gObject(entry), 1)
            if field.hideCharacters {
                gtk_entry_set_visibility(gObject(entry), 0)
                gtk_entry_set_input_purpose(gObject(entry), GTK_INPUT_PURPOSE_PASSWORD)
            }
            gtk_box_append(gObject(column), entry)
            gtk_box_append(gObject(panel), column)
            return entry
        }

        gtk_box_set_homogeneous(gObject(row), 1)
        gtk_widget_set_margin_top(row, 12)
        buttons = request.buttons.map { title in
            guard let button = gtk_button_new_with_label(title) else {
                preconditionFailure("SwiftDuet: could not create a modal dialog")
            }
            gtk_widget_set_hexpand(button, 1)
            gtk_box_append(gObject(row), button)
            return button
        }
        if let primary = buttons.last {
            gtk_widget_add_css_class(primary, Self.primaryClass)
        }
        gtk_box_append(gObject(panel), row)

        gtk_event_controller_set_propagation_phase(keys, GTK_PHASE_CAPTURE)
        gtk_widget_add_controller(layer, keys)
        signals.connect(
            UnsafeMutableRawPointer(keys),
            "key-pressed",
            handleKeyPress as @convention(c) (gpointer?, guint, guint, GdkModifierType, gpointer?) -> gboolean
        )
        for button in buttons {
            signals.connect(button, "clicked", handleButtonClick as @convention(c) (gpointer?, gpointer?) -> Void)
        }
    }

    /// Releases the layer, on GTK's thread. A dialog that is shown is kept by its answer until it ends.
    deinit {
        let layer = Int(bitPattern: layer)
        GTKThread.post {
            if let layer = UnsafeMutableRawPointer(bitPattern: layer) {
                g_object_unref(layer)
            }
        }
    }

    /// Makes the title's text bold and larger, whatever the theme.
    private static func emphasise(_ label: OpaquePointer) {
        guard let attributes = pango_attr_list_new() else {
            return
        }
        pango_attr_list_insert(attributes, pango_attr_weight_new(PANGO_WEIGHT_BOLD))
        pango_attr_list_insert(attributes, pango_attr_scale_new(1.2))
        // The label keeps a reference of its own.
        gtk_label_set_attributes(label, attributes)
        pango_attr_list_unref(attributes)
    }

    /// Gives GTK the style of the dialogs' layer and panel, the first time it's called.
    private static func prepareStyle() {
        _ = isStylePrepared
    }

    /// Whether GTK has the style of the dialogs: the layer slightly darkens the window, and the panel has the rounded
    /// corners and the shadow of a floating panel.
    private static let isStylePrepared: Bool = {
        guard let display = gdk_display_get_default(), let provider = gtk_css_provider_new() else {
            return false
        }
        gtk_css_provider_load_from_string(provider, """
        .\(layerClass) { background-color: rgba(0, 0, 0, 0.25); }
        .\(panelClass) {
            padding: 24px;
            border-radius: 12px;
            box-shadow: 0 2px 14px rgba(0, 0, 0, 0.3), 0 0 0 1px rgba(0, 0, 0, 0.1);
        }
        """)
        gtk_style_context_add_provider_for_display(
            display,
            OpaquePointer(provider),
            guint(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION)
        )
        return true
    }()

    // MARK: What it shows

    /// The buttons' titles, in their order.
    var buttonTitles: [String] {
        buttons.map { button in
            gtk_button_get_label(gObject(button)).map { String(cString: $0) } ?? ""
        }
    }

    /// Whether the button at `index` has the primary button's style.
    func isPrimary(_ index: Int) -> Bool {
        gtk_widget_has_css_class(buttons[index], Self.primaryClass) != 0
    }

    /// The index of the button that the window's Return key activates, or `nil` if it's none or the dialog isn't
    /// shown.
    var defaultButton: Int? {
        guard let window = parent?.window, let widget = gtk_window_get_default_widget(window) else {
            return nil
        }
        return buttons.firstIndex { $0 == widget }
    }

    /// The index of the button that has the keyboard, or `nil` if none has.
    var focusedButton: Int? {
        buttons.firstIndex { gtk_widget_has_focus($0) != 0 }
    }

    /// The index of the field that has the keyboard, or `nil` if none has.
    var focusedField: Int? {
        guard let window = parent?.window, let focus = gtk_window_get_focus(window) else {
            return nil
        }
        return entries.firstIndex { focus == $0 || gtk_widget_is_ancestor(focus, $0) != 0 }
    }

    /// Whether each field shows a dot for each character instead of the character, in their order.
    var hidesCharacters: [Bool] {
        entries.map { gtk_entry_get_visibility(gObject($0)) == 0 }
    }

    /// The texts of the fields, in their order: what they held when the dialog ended, afterwards.
    var texts: [String] {
        get {
            guard !hasEnded else {
                return finalTexts
            }
            return entries.map { entry in
                gtk_editable_get_text(gOpaque(entry)).map { String(cString: $0) } ?? ""
            }
        }
        set {
            guard !hasEnded else {
                return
            }
            for (entry, text) in zip(entries, newValue) {
                gtk_editable_set_text(gOpaque(entry), text)
            }
        }
    }

    /// Whether the dialog is shown over its window.
    var isShown: Bool {
        parent != nil && gtk_widget_get_parent(layer) != nil
    }

    // MARK: Showing

    /// Shows the dialog over `parent`'s content, after restoring the window if it's minimised, and passes on the answer
    /// when the user chooses a button. If the window can't show it, because it was destroyed or already shows a
    /// dialog, the dialog ends at once, without choosing a button. It does nothing after the dialog ended.
    func show(over parent: GTKWindow, completion: @escaping @Sendable (ModalDialogAnswer) -> Void) {
        guard !hasEnded, self.completion == nil else {
            return
        }
        self.completion = completion
        guard parent.showDialog(layer, focus: entries.first ?? buttons.last, defaultWidget: buttons.last) else {
            choose(nil)
            return
        }
        self.parent = parent
    }

    /// Ends the dialog as if the user had chosen the button at `index`; `nil` chooses none.
    func choose(_ index: Int?) {
        guard let completion else {
            return
        }
        self.completion = nil
        end()
        completion(ModalDialogAnswer(button: index, texts: finalTexts))
    }

    /// Dismisses the dialog, without choosing a button and without its answer.
    ///
    /// - Returns: The texts of the fields, in their order.
    func dismiss() -> [String] {
        completion = nil
        end()
        return finalTexts
    }

    /// Takes the Escape key, without Control or Alt, and chooses the cancel action's button, if there's one.
    ///
    /// - Returns: Whether the key was taken.
    func pressed(key: guint, modifiers: GdkModifierType) -> Bool {
        let held = modifiers.rawValue & (GDK_CONTROL_MASK.rawValue | GDK_ALT_MASK.rawValue)
        guard key == guint(GDK_KEY_Escape), held == 0 else {
            return false
        }
        if let cancelIndex {
            choose(cancelIndex)
        }
        return true
    }

    /// The user clicked a button.
    fileprivate func clicked(_ button: gpointer?) {
        guard let index = buttons.firstIndex(where: { UnsafeMutableRawPointer($0) == button }) else {
            return
        }
        choose(index)
    }

    /// Keeps the fields' texts, and removes the dialog from its window, which gets the user's clicks and keys back. It
    /// does nothing afterwards.
    private func end() {
        guard !hasEnded else {
            return
        }
        finalTexts = texts
        hasEnded = true
        signals.disconnect(from: UnsafeMutableRawPointer(keys))
        for button in buttons {
            signals.disconnect(from: button)
        }
        parent?.removeDialog(layer)
        parent = nil
    }
}

// MARK: - Signal handlers

/// `GtkEventControllerKey::key-pressed`, before the dialog's widgets.
private func handleKeyPress(
    _ controller: gpointer?,
    _ key: guint,
    _ code: guint,
    _ modifiers: GdkModifierType,
    _ data: gpointer?
) -> gboolean {
    let isTaken = SignalReceiver.object(from: data, as: GTKModalDialog.self)?.pressed(key: key, modifiers: modifiers)
    return isTaken == true ? 1 : 0
}

/// `GtkButton::clicked` of a dialog's button.
private func handleButtonClick(_ button: gpointer?, _ data: gpointer?) {
    SignalReceiver.object(from: data, as: GTKModalDialog.self)?.clicked(button)
}
