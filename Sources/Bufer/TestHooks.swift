#if BUFER_TEST
import AppKit
import BuferCore

/// Remote control for the test copy only (built by scripts/test-copy.sh with -DBUFER_TEST, never in a
/// release): lets checks open sections and windows without touching anybody's keyboard.
/// Send with: scripts/test-copy.sh cmd <command>
@MainActor
enum TestHooks {
    static func install(_ app: AppDelegate) {
        DistributedNotificationCenter.default().addObserver(
            forName: .init("com.slava.bufer.test.cmd"), object: nil, queue: .main
        ) { note in
            let cmd = (note.object as? String) ?? ""
            MainActor.assumeIsolated { app.runTestCommand(cmd) }
        }
    }
}
#endif
