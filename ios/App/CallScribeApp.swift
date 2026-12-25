import CallScribeKit
import SwiftUI

@main
struct CallScribeApp: App {
    init() {
        if SelfTest.requested {
            Task.detached { await SelfTest.run() }
            return
        }
        AppServices.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                // callscribe://session/start from the keyboard: AppServices starts the session,
                // then the user goes back with the system "< Back" link.
                .onOpenURL { url in AppServices.shared.handle(url: url) }
        }
    }
}
