import Foundation
import NetworkExtension

final class ProxyManager: ObservableObject {
    @Published var isEnabled = false
    @Published var statusText = "未开启"

    private var manager: NETunnelProviderManager?

    func refresh() {
        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.manager = managers?.first
                let status = self.manager?.connection.status ?? .invalid
                self.isEnabled = (status == .connected || status == .connecting)
                switch status {
                case .connected:
                    self.statusText = "运行中"
                case .connecting:
                    self.statusText = "正在开启…"
                case .disconnecting:
                    self.statusText = "正在关闭…"
                default:
                    self.statusText = "未开启"
                }
            }
        }
    }

    func setEnabled(_ enabled: Bool, completion: (() -> Void)? = nil) {
        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, _ in
            guard let self else { completion?(); return }
            let manager = managers?.first ?? NETunnelProviderManager()
            self.manager = manager
            let proto = NETunnelProviderProtocol()
            proto.providerBundleIdentifier = "com.yang.adblock.DNSProxyExtension"
            proto.serverAddress = "AdBlock DNS"
            manager.protocolConfiguration = proto
            manager.localizedDescription = "通用去广告"
            manager.isEnabled = true
            manager.saveToPreferences { error in
                if let error {
                    DispatchQueue.main.async {
                        self.statusText = "出错：\(error.localizedDescription)"
                        self.refresh()
                        completion?()
                    }
                    return
                }
                manager.loadFromPreferences { _ in
                    DispatchQueue.main.async {
                        if enabled {
                            do {
                                try manager.connection.startVPNTunnel()
                            } catch {
                                self.statusText = "出错：\(error.localizedDescription)"
                            }
                        } else {
                            manager.connection.stopVPNTunnel()
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                            self.refresh()
                            completion?()
                        }
                    }
                }
            }
        }
    }
}
