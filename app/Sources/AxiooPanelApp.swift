import SwiftUI

@main
struct AxiooPanelApp: App {
    @StateObject private var model = PanelModel()
    @StateObject private var camera = CameraController()

    var body: some Scene {
        MenuBarExtra {
            PopoverView()
                .environmentObject(model)
                .environmentObject(camera)
        } label: {
            Image(systemName: model.activeProfile?.symbol ?? "laptopcomputer")
        }
        .menuBarExtraStyle(.window)
    }
}
