import SwiftUI

/// The keyboard shortcuts already bound in the app menus and the spacebar transport.
struct ShortcutSheet: View {
    @Environment(\.dismiss) private var dismiss

    private struct Shortcut: Identifiable {
        let action: String
        let keys: String
        var id: String { action }
    }

    // Command menu in GosanApp: Edit (undo/redo + pasteboard), Transport, File (new item).
    // Play/Stop is the spacebar monitor in EditorView (Transport menu labels it "Space").
    private static let edit: [Shortcut] = [
        Shortcut(action: "Undo", keys: "⌘Z"),
        Shortcut(action: "Redo", keys: "⇧⌘Z"),
        Shortcut(action: "Delete Clip", keys: "⌘⌫"),
        Shortcut(action: "Duplicate Clip", keys: "⌘D"),
        Shortcut(action: "Split Clip at Playhead", keys: "⌘E"),
    ]

    private static let transport: [Shortcut] = [
        Shortcut(action: "Play / Stop", keys: "Space"),
        Shortcut(action: "Return to Start", keys: "Home"),
        Shortcut(action: "Go to End", keys: "End"),
        Shortcut(action: "Nudge Back 1s", keys: "⌥←"),
        Shortcut(action: "Nudge Forward 1s", keys: "⌥→"),
        Shortcut(action: "Loop", keys: "⌘L"),
        Shortcut(action: "Metronome", keys: "⌘K"),
        Shortcut(action: "Open Mixer", keys: "⇧⌘M"),
        Shortcut(action: "Musical Typing", keys: "⇧⌘K"),
    ]

    private static let file: [Shortcut] = [
        Shortcut(action: "New Project", keys: "⌘N"),
        Shortcut(action: "Open…", keys: "⌘O"),
        Shortcut(action: "Save…", keys: "⌘S"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Keyboard Shortcuts", systemImage: "keyboard").font(.headline)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
            Divider()

            Form {
                Section("Edit") { rows(Self.edit) }
                Section("Transport") { rows(Self.transport) }
                Section("File") { rows(Self.file) }
            }
            .formStyle(.grouped)
        }
        .frame(width: 440, height: 560)
    }

    @ViewBuilder
    private func rows(_ shortcuts: [Shortcut]) -> some View {
        ForEach(shortcuts) { shortcut in
            LabeledContent(shortcut.action) {
                Text(shortcut.keys)
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
    }
}
