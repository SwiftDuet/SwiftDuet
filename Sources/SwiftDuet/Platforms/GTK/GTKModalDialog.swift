import CGTK

// MARK: - GTKModalDialog

/// A SwiftDuet modal dialog rendered inside a ``GTKWindow`` over its content on ``GTKThread``, where it must be created
/// and used exclusively.
///
/// Because `GtkAlertDialog` lacks text fields and `GtkMessageDialog` is deprecated, this dialog is built directly from
/// standard GTK widgets in the style of libadwaita's `AdwAlertDialog`: a slightly darkened backdrop overlay that blocks
/// pointer events across both the content and menu bar, containing a centred, theme-styled panel with a bold centred
/// title, message, labelled text fields, and an action button row ending with the primary button styled as a suggested
/// action.
///
/// Rendering directly inside the window avoids allocating a separate GTK surface; under GTK's OpenGL renderer, creating
/// and destroying surfaces can stall the GTK thread inside the graphics driver for over a second on some systems. Like
/// a macOS sheet, the dialog is window-modal only: ``GTKWindow/showDialog(_:focus:defaultWidget:)`` blocks pointer,
/// keyboard, and menu-bar shortcut input to the underlying window while leaving other windows interactive. The primary
/// button becomes the window default (activated by Return inside text fields) and receives initial keyboard focus when
/// there are no fields; otherwise the first field receives focus. Pressing Escape activates the cancel action button,
/// or does nothing if no cancel action exists.
final class GTKModalDialog: @unchecked Sendable {
    /// The retained backdrop overlay widget that covers the window content and hosts the centred panel.
    private let layer: UnsafeMutablePointer<GtkWidget>
    /// The text input fields in request order.
    private let entries: [UnsafeMutablePointer<GtkWidget>]
    /// Field labels in request order; empty for fields without a label, which hide their label widget.
    let fieldTitles: [String]
    /// The action buttons in action order, with the primary action placed last.
    let buttons: [UnsafeMutablePointer<GtkWidget>]
    /// The index of the button triggered by the Escape key, or `nil` if Escape does nothing.
    private let cancelIndex: Int?
    /// Key controller capturing the Escape key before child widgets handle it.
    private let keys: OpaquePointer
    /// Subscription store for connected GTK signals.
    private lazy var signals = SignalReceiver(self)
    /// The window currently displaying this dialog, while visible.
    private var parent: GTKWindow?
    /// Completion callback invoked when the user chooses a button; `nil` before presentation and after completion.
    private var completion: (@Sendable (ModalDialogAnswer) -> Void)?
    /// Captured field text values at the moment the dialog closed.
    private var finalTexts: [String] = []
    /// Whether the dialog has closed and been removed from its window; closed dialogs cannot be shown again.
    private(set) var hasEnded = false

    /// CSS style class applied to the primary button so GTK themes highlight it as a suggested action.
    static let primaryClass = "suggested-action"
    /// CSS style class applied to the backdrop overlay, registered by ``prepareStyle()``.
    private static let layerClass = "swiftduet-dialog-layer"
    /// CSS style class applied to the dialog panel, registered by ``prepareStyle()``.
    private static let panelClass = "swiftduet-dialog"

    /// Creates a dialog for `request` on the GTK thread without presenting it yet.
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

    /// Releases the retained overlay widget on the GTK thread. Shown dialogs stay alive via their completion handlers
    /// until dismissed.
    deinit {
        let layer = Int(bitPattern: layer)
        GTKThread.post {
            if let layer = UnsafeMutableRawPointer(bitPattern: layer) {
                g_object_unref(layer)
            }
        }
    }

    /// Enlarges and bolds the title label regardless of the active GTK theme.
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

    /// Registers the CSS styles for the dialog backdrop and panel with GTK on first call.
    private static func prepareStyle() {
        _ = isStylePrepared
    }

    /// Whether the dialog CSS provider (dimmed backdrop and rounded, shadowed floating panel) has been registered.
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

    /// The index of the button that the window's Return key activates, or `nil` if it's none or the dialog isn't shown.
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

    /// Current field text values in order, or the values captured when the dialog closed.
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

    /// Presents the dialog over `parent` (restoring the window first if minimised) and invokes `completion` when the
    /// user selects a button. If the window has been destroyed or is already showing a dialog, the dialog closes
    /// immediately with no button selected. Subsequent calls after dismissal are ignored.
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

    /// Ends the dialog as if the user clicked the button at `index`, or with no button chosen if `nil`.
    func choose(_ index: Int?) {
        guard let completion else {
            return
        }
        self.completion = nil
        end()
        completion(ModalDialogAnswer(button: index, texts: finalTexts))
    }

    /// Dismisses the dialog programmatically without selecting a button or invoking its completion handler.
    ///
    /// - Returns: The field text values in order.
    func dismiss() -> [String] {
        completion = nil
        end()
        return finalTexts
    }

    /// Intercepts an unmodified Escape key press and activates the cancel button if one exists.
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

    /// Handles a dialog button click.
    fileprivate func clicked(_ button: gpointer?) {
        guard let index = buttons.firstIndex(where: { UnsafeMutableRawPointer($0) == button }) else {
            return
        }
        choose(index)
    }

    /// Captures the final field values, removes the dialog from its parent window, and restores input handling. Safe to
    /// call multiple times.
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

/// `GtkEventControllerKey::key-pressed` handler attached in the capture phase before dialog child widgets.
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

/// `GtkButton::clicked` handler for dialog action buttons.
private func handleButtonClick(_ button: gpointer?, _ data: gpointer?) {
    SignalReceiver.object(from: data, as: GTKModalDialog.self)?.clicked(button)
}
