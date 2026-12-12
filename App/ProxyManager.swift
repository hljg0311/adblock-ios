import Foundation
import NetworkExtension

final class ProxyManager: ObservableObject {
    @Published var isEnabled = false
    @Published var statusText = "未开启"

    private let manager = NEDNSProxyManager.shared()

    func refresh() {
        manager.loadFromPreferences { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isEnabled = self.manager.isEnabled
                self.statusText = self.manager.isEnabled ? "运行中" : "未开启"
            }
        }
    }

    func setEnabled(_ enabled: Bool, completion: (() -> Void)? = nil) {
        manager.loadFromPreferences { [weak self] _ in
            guard let self else { completion?(); return }
            let proto = NEDNSProxyProviderProtocol()
            proto.providerBundleIdentifier = "com.yang.adblock.DNSProxyExtension"
            proto.serverAddress = "AdBlock DNS"
            self.manager.providerProtocol = proto
            self.manager.localizedDescription = "通用去广告"
            self.manager.isEnabled = enabled
            self.manager.saveToPreferences { error in
                DispatchQueue.main.async {
                    if let error {
                        self.statusText = "出错：\(error.localizedDescription)"
                    }
                    self.refresh()
                    completion?()
                }
            }
        }
    }
}
