import SwiftUI

@main
struct iRelocApp: App {
    @ObservedObject private var viewModel = iRelocViewModel.shared

    init() {
        if #available(iOS 16.0, *) { iRelocAppShortcuts.updateAppShortcutParameters() }
        iRelocViewModel.applyLayoutDirection(isRTL: iRelocViewModel.shared.appLanguage.isRTL)
    }

    var body: some Scene {
        let isRTL = viewModel.appLanguage.isRTL
        WindowGroup {
            ContentView(viewModel: viewModel)
                .id(isRTL)
                .tint(iRelocTheme.accent)
                .preferredColorScheme(viewModel.appearanceMode.colorScheme)
                .environment(\.locale, viewModel.appLanguage.locale)
                .environment(\.layoutDirection, isRTL ? .rightToLeft : .leftToRight)
                .onAppear {
                    iRelocViewModel.applyLayoutDirection(isRTL: isRTL)
                }
                .onOpenURL { url in
                    viewModel.handleIncomingURL(url)
                }
        }
    }
}

struct ContentView: View {
    @ObservedObject var viewModel: iRelocViewModel
    @ObservedObject private var updateChecker = AppUpdateChecker.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    var body: some View {
        MapPickerView(viewModel: viewModel)
            .onAppear {
                viewModel.processPendingInboxFiles()
            }
            .task {
                await updateChecker.checkOnLaunchIfNeeded()
                try? await Task.sleep(nanoseconds: 4_500_000_000)
                viewModel.refreshIntegrityState(requireLaunchHooks: true)
            }
        .irelocOnChange(of: scenePhase) { phase in
            if phase == .active {
                viewModel.processPendingInboxFiles()
            }
        }
        .sheet(item: $updateChecker.mandatoryRelease) { release in
            ReleaseUpdateSheet(
                currentVersion: AppUpdateChecker.currentAppVersion,
                release: release,
                onDownload: { url in
                    openURL(url)
                }
            )
        }
        .alert(L10n.tr("common.alert.title"), isPresented: Binding(
            get: { viewModel.alertMessage != nil },
            set: { if !$0 { viewModel.alertMessage = nil } }
        )) {
            Button(L10n.tr("common.ok"), role: .cancel) {
                viewModel.alertMessage = nil
            }
        } message: {
            Text(viewModel.alertMessage ?? "")
        }
    }
}
