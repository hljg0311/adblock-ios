import SwiftUI

struct ContentView: View {
    @StateObject private var proxy = ProxyManager()
    @State private var todayBlocked = 0
    @State private var ruleCount = 0
    @State private var rulesUpdatedAt: Date?
    @State private var updating = false
    @State private var updateMessage = ""

    var body: some View {
        NavigationView {
            Form {
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("通用去广告")
                                .font(.headline)
                            Text(proxy.statusText)
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { proxy.isEnabled },
                            set: { proxy.setEnabled($0) }
                        ))
                        .labelsHidden()
                    }
                    if !proxy.lastError.isEmpty {
                        Text(proxy.lastError)
                            .font(.footnote)
                            .foregroundColor(.red)
                    }
                }

                Section(header: Text("拦截统计")) {
                    HStack {
                        Text("今日拦截")
                        Spacer()
                        Text("\(todayBlocked) 次")
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Text("规则总数")
                        Spacer()
                        Text("\(ruleCount) 条")
                            .foregroundColor(.secondary)
                    }
                    if let date = rulesUpdatedAt {
                        HStack {
                            Text("规则更新")
                            Spacer()
                            Text(date, style: .date)
                                .foregroundColor(.secondary)
                        }
                    }
                }

                Section {
                    Button(action: updateRules) {
                        HStack {
                            Text(updating ? "正在更新规则…" : "更新拦截规则")
                            if updating {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(updating)
                    if !updateMessage.isEmpty {
                        Text(updateMessage)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }

                Section(header: Text("说明")) {
                    Text("开启后，手机所有 App 的广告域名会被拦掉（穿山甲、优量汇、快手联盟、百度联盟等）。第一次开启时系统会问是否允许添加 DNS 配置，点允许。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    Text("拦的是广告域名。App 自己服务器直发的广告、开屏视频广告跳过，这类做不到。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("通用去广告")
            .onAppear {
                proxy.refresh()
                reloadStats()
            }
        }
    }

    private func reloadStats() {
        todayBlocked = SharedStats.todayCount()
        let blocklist = Blocklist()
        blocklist.load()
        ruleCount = blocklist.count
        if let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Blocklist.appGroupID) {
            let file = container.appendingPathComponent("blocklist.txt")
            if let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
               let date = attrs[.modificationDate] as? Date {
                rulesUpdatedAt = date
            }
        }
    }

    private func updateRules() {
        updating = true
        updateMessage = ""
        let task = URLSession.shared.dataTask(with: Blocklist.updateURL) { data, _, error in
            DispatchQueue.main.async {
                updating = false
                guard let data, error == nil,
                      let text = String(data: data, encoding: .utf8) else {
                    updateMessage = "更新失败，检查网络后再试。"
                    return
                }
                let lines = text.split(separator: "\n").filter {
                    let line = $0.trimmingCharacters(in: .whitespaces)
                    return !line.isEmpty && !line.hasPrefix("#")
                }
                guard lines.count > 10000 else {
                    updateMessage = "下载到的规则不对劲（只有 \(lines.count) 条），没敢用。"
                    return
                }
                guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Blocklist.appGroupID) else {
                    updateMessage = "找不到共享目录，更新失败。"
                    return
                }
                let file = container.appendingPathComponent("blocklist.txt")
                do {
                    try text.write(to: file, atomically: true, encoding: .utf8)
                } catch {
                    updateMessage = "保存规则失败：\(error.localizedDescription)"
                    return
                }
                reloadStats()
                if proxy.isEnabled {
                    updateMessage = "规则已更新（\(lines.count) 条），正在重启拦截让它生效…"
                    proxy.setEnabled(false) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                            proxy.setEnabled(true) {
                                updateMessage = "规则已更新（\(lines.count) 条），已生效。"
                            }
                        }
                    }
                } else {
                    updateMessage = "规则已更新（\(lines.count) 条），开启后生效。"
                }
            }
        }
        task.resume()
    }
}
