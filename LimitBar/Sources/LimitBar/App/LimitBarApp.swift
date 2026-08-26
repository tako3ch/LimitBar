import AppKit
import SwiftUI

@main
struct LimitBarApp: App {
    @StateObject private var model: AppModel

    init() {
        let model = AppModel()
        _model = StateObject(wrappedValue: model)
        Task { @MainActor in
            model.start()
        }
    }

    var body: some Scene {
        MenuBarExtra(isInserted: Binding(
            get: { model.settings.menuBarEnabled },
            // ユーザー操作は Settings 側の Toggle が唯一の真実（SettingsStore が更新）なので、
            // isInserted 側の set は使わない（SwiftUI の view 更新中の状態更新を避ける）。
            set: { _ in }
        )) {
            MenuBarDashboardView(settings: model.settings, usageStore: model.usageStore, showReport: { model.showReportWindow() })
        } label: {
            MenuBarLabelWrapper(
                usageStore: model.usageStore,
                settings: model.settings,
                iconImage: menuBarIconImage
            )
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView(
                settings: model.settings,
                usageStore: model.usageStore,
                onCheckForUpdates: { model.checkForUpdates() }
            )
        }
        .defaultSize(width: 540, height: 560)
    }

    private var menuBarIconImage: NSImage? {
        guard
            let url = Bundle.moduleResources.url(
                forResource: "menu-icon-18",
                withExtension: "png",
                subdirectory: "Assets.xcassets/MenuBarIcon.imageset"
            ),
            let image = NSImage(contentsOf: url)
        else {
            return nil
        }

        image.isTemplate = true
        image.size = NSSize(width: 18, height: 18)
        return image
    }
}
