import Foundation
import NetworkExtension

final class ProxyManager: ObservableObject {
    @Published var isEnabled = false
    @Published var statusText = "未开启"
    @Published var lastError = ""

    private var manager: NETunnelProviderManager?
    private let providerBundleID = "com.yang.adblock.DNSProxyExtension"

    private func pickManager(_ managers: [NETunnelProviderManager]?) -> NETunnelProviderManager? {
        managers?.first { ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == providerBundleID }
    }

    func refresh() {
        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    self.lastError = "读取配置失败：\(error.localizedDescription)"
                    return
                }
                self.manager = self.pickManager(managers)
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
        // Optimistic UI so the switch visibly responds to the tap.
        isEnabled = enabled
        statusText = enabled ? "正在开启…" : "正在关闭…"
        lastError = ""
        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, error in
            guard let self else { completion?(); return }
            if let error {
                DispatchQueue.main.async {
                    self.lastError = "读取配置失败：\(error.localizedDescription)"
                    self.isEnabled = false
                    self.statusText = "未开启"
                    completion?()
                }
                return
            }
            let manager = self.pickManager(managers) ?? NETunnelProviderManager()
            self.manager = manager
            let proto = NETunnelProviderProtocol()
            proto.providerBundleIdentifier = self.providerBundleID
            proto.serverAddress = "AdBlock DNS"
            manager.protocolConfiguration = proto
            manager.localizedDescription = "通用去广告"
            manager.isEnabled = true
            manager.saveToPreferences { error in
                if let error {
                    DispatchQueue.main.async {
                        self.lastError = "保存配置失败：\(error.localizedDescription)"
                        self.isEnabled = false
                        self.statusText = "未开启"
                        completion?()
                    }
                    return
                }
                manager.loadFromPreferences { error in
                    DispatchQueue.main.async {
                        if let error {
                            self.lastError = "加载配置失败：\(error.localizedDescription)"
                            self.isEnabled = false
                            self.statusText = "未开启"
                            completion?()
                            return
                        }
                        if enabled {
                            do {
                                try manager.connection.startVPNTunnel()
                            } catch {
                                self.lastError = "启动失败：\(error.localizedDescription)"
                                self.isEnabled = false
                                self.statusText = "未开启"
                            }
                        } else {
                            manager.connection.stopVPNTunnel()
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                            self.refresh()
                            completion?()
                        }
                    }
                }
            }
        }
    }
}
