import CGTK

// MARK: - GTKStyle

/// SwiftDuet's own CSS rules, such as those of transparent windows and modal dialogs. Used on ``GTKThread``.
enum GTKStyle {
    /// Adds `css` to the default display, at the priority of an application's style.
    ///
    /// - Returns: `false` if there's no display to add it to.
    static func add(_ css: String) -> Bool {
        guard let display = gdk_display_get_default(), let provider = gtk_css_provider_new() else {
            return false
        }
        gtk_css_provider_load_from_string(provider, css)
        gtk_style_context_add_provider_for_display(
            display,
            OpaquePointer(provider),
            guint(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION)
        )
        return true
    }
}
