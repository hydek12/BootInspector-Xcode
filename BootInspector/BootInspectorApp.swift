//
//  BootInspectorApp.swift
//  BootInspector
//
//  Created by Tim Sanvido on 11/20/26.
//

import Darwin
import SwiftUI

@main
struct BootInspectorApp: App {
    @NSApplicationDelegateAdaptor(InstanceDelegate.self) private var instanceDelegate
    var body: some Scene {
        Window("BootInspector", id: "inspector") {
            ContentView()
        }
        .commands {
            CommandGroup(replacing: .appTermination) {
                Button("Quit BootInspector") {
                    Task { @MainActor in
                        await MacInstallerExportSession.shared.finishBeforeQuit()
                        NSApp.terminate(nil)
                    }
                }
                .keyboardShortcut("q")
            }
        }
    }
}

@MainActor
private final class InstanceDelegate: NSObject, NSApplicationDelegate {
    // Keep the descriptor open for the life of the process. The OS releases the
    // lock even if the application exits before its normal termination callback.
    private var instanceLock: Int32 = -1

    func applicationWillFinishLaunching(_ notification: Notification) {
        let manager = FileManager.default
        do {
            let support = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                          appropriateFor: nil, create: true)
            let folder = support.appendingPathComponent("BootInspector", isDirectory: true)
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            let marker = folder.appendingPathComponent("instance.lock")
            let descriptor = open(marker.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
            guard descriptor >= 0 else {
                NSLog("BootInspector could not open its instance lock: %d", errno)
                return
            }
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
                instanceLock = descriptor
                MacInstallerMount.recoverInterruptedExport()
                return
            }
            let error = errno
            close(descriptor)
            guard error == EWOULDBLOCK else {
                NSLog("BootInspector could not lock its instance file: %d", error)
                return
            }
            if let bundleID = Bundle.main.bundleIdentifier,
               let existing = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .first(where: { $0.processIdentifier != getpid() && !$0.isTerminated }) {
                existing.activate(options: [])
            }
            NSApp.terminate(nil)
        } catch {
            NSLog("BootInspector could not prepare its instance lock: %@", error.localizedDescription)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard instanceLock >= 0,
              AnthologyMounts.shared.isMounting || MacInstallerExportSession.shared.task != nil else { return .terminateNow }
        Task {
            await MacInstallerExportSession.shared.finishBeforeQuit()
            await AnthologyMounts.shared.finishPendingMount()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        if instanceLock >= 0 { AnthologyMounts.shared.release() }
        if instanceLock >= 0 { close(instanceLock) }
        instanceLock = -1
    }
}
