import AppKit
import Carbon.HIToolbox
import SwiftUI

@main
struct OpenDexApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("OpenDex", id: "main") {
            MainView()
                .environment(appDelegate.session)
                .frame(minWidth: 420, minHeight: 520)
        }
        .defaultSize(width: 480, height: 640)

        Settings {
            SettingsView()
                .environment(appDelegate.session)
        }

        MenuBarExtra("OpenDex", systemImage: "waveform.circle") {
            MenuBarContent()
                .environment(appDelegate.session)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let session = AssistantSession()
    private var hotkeys: [GlobalHotkey] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // `swift run` launches a bare executable; make it a regular foreground app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        session.start()

        // ⌘⇧Space: push-to-talk (same as the Electron app). ⌘Esc: stop.
        if let talk = GlobalHotkey(keyCode: kVK_Space, modifiers: cmdKey | shiftKey, action: { [weak self] in
            self?.session.pushToTalk()
        }) { hotkeys.append(talk) }
        if let stop = GlobalHotkey(keyCode: kVK_Escape, modifiers: cmdKey, action: { [weak self] in
            self?.session.interrupt()
        }) { hotkeys.append(stop) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        session.shutdown()
    }

    /// Closing the window keeps the session alive in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

struct MenuBarContent: View {
    @Environment(AssistantSession.self) private var session
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text("Status: \(session.status.rawValue.capitalized)")
        Divider()
        Button("Talk  ⌘⇧Space") { session.pushToTalk() }
        Button("Stop  ⌘Esc") { session.interrupt() }
            .disabled(session.status != .thinking && session.status != .speaking)
        Divider()
        Button("Show OpenDex") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        SettingsLink { Text("Settings…") }
        Divider()
        Button("Quit OpenDex") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}
