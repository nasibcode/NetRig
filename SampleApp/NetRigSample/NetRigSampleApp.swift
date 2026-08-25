import SwiftUI

@main
struct NetRigSampleApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            DashboardView()
                .environment(model)
        }
    }
}
