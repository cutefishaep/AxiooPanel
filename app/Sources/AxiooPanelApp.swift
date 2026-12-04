import SwiftUI

@main
struct AxiooPanelApp: App {
    @StateObject private var model = PanelModel()

    var body: some Scene {
        MenuBarExtra {
            PopoverView()
                .environmentObject(model)
        } label: {
            Image(systemName: model.activeProfile?.symbol ?? "laptopcomputer")
        }
        .menuBarExtraStyle(.window)
    }
}
