import SwiftUI
import UIKit

struct LogView: View {
    @ObservedObject var model: AppModel
    @State private var export: LogExport?
    @State private var showPrevious = false

    private struct LogExport: Identifiable {
        let id = UUID()
        let text: String
    }

    var body: some View {
        let lines = showPrevious ? model.previousLogLines : model.logLines
        List {
            if !model.previousLogLines.isEmpty {
                Picker("日志会话", selection: $showPrevious) {
                    Text("本次日志（\(model.logLines.count) 行）").tag(false)
                    Text("上次日志（\(model.previousLogLines.count) 行）").tag(true)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }
            if lines.isEmpty {
                Text(showPrevious ? "没有上次日志" : "还没有日志").foregroundStyle(.secondary)
            }
            ForEach(lines.indices, id: \.self) { index in
                Text(lines[index])
                    .font(.caption2.monospaced())
                    .textSelection(.enabled)
            }
        }
        .navigationTitle("运行日志")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button {
                        UIPasteboard.general.string = model.logTextForCopy(previous: showPrevious)
                    } label: {
                        Label("复制全部", systemImage: "doc.on.doc")
                    }
                    Button {
                        export = LogExport(text: model.logTextForCopy(previous: showPrevious))
                    } label: {
                        Label("导出 / 分享日志", systemImage: "square.and.arrow.up")
                    }
                    .disabled(lines.isEmpty)
                    Button(role: .destructive) {
                        if showPrevious {
                            showPrevious = false
                            model.clearPreviousLog()
                        } else {
                            model.clearLog()
                        }
                    } label: {
                        Label(showPrevious ? "清空上次日志" : "清空本次日志", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .sheet(item: $export) { snapshot in
            ActivityShareView(items: [snapshot.text])
        }
    }
}

/// 下载只准备本地文件。生成、对比或写入分别由对应页面处理。
struct FirmwarePrerequisiteButton: View {
    @ObservedObject var model: AppModel
    let entry: FirmwareEntry

    var body: some View {
        let state = model.firmwareState(entry)
        let downloading = model.firmwareDownloadID == entry.id
        let checking = state == "校验中…"
        Button {
            model.downloadFirmware(entry)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.displayName)
                    Text(entry.file).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if downloading || checking {
                    ProgressView()
                    Text(downloading ? "下载中" : "校验中").font(.caption)
                } else {
                    Label(state == "校验失败" ? "重新下载" : "下载", systemImage: "arrow.down.circle")
                        .font(.subheadline)
                }
            }
        }
        .disabled(!model.canManageFirmware || checking || state == "OK")
    }
}

struct FirmwareHashView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let entries = model.firmwareEntries
        List {
            Section {
                Text(entries.first { !$0.history && $0.writeKind == .disStock }?.file ?? "暂无原厂基线")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            } header: {
                Text("原厂 DIS 基线")
            } footer: {
                Text("目录列出预期大小和摘要。DIS 核对重新加密后的 BIN，TFT 核对原始 BIN。灯效底包仅供生成和校验。")
            }

            hashSection("当前版本", entries.filter { !$0.history })
            hashSection("历史版本", entries.filter { $0.history })
        }
        .navigationTitle("固件哈希")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func hashSection(_ title: String, _ entries: [FirmwareEntry]) -> some View {
        if !entries.isEmpty {
            Section {
                ForEach(entries) { entry in
                    let state = model.firmwareDownloadID == entry.id ? "下载中…" : (model.pendingUpdate(for: entry) == nil ? model.firmwareState(entry) : "有更新")
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.displayName).font(.subheadline.weight(.semibold))
                        Text(entry.file).font(.caption2.monospaced()).foregroundStyle(.secondary)
                        Text("\(entry.size) B · SHA-256").font(.caption2)
                        Text(verbatim: entry.sha256).font(.caption2.monospaced()).foregroundStyle(.secondary)
                        Text(state == "OK" ? "已校验" : state)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(state == "OK" ? Color.green : state == "校验失败" ? .red : .secondary)
                    }
                    .textSelection(.enabled)
                    .padding(.vertical, 2)
                }
            } header: {
                Text(title)
            }
        }
    }
}

struct FirmwareDiffView: View {
    @ObservedObject var model: AppModel
    @State private var comparisons: [FirmwareDiff.Comparison] = []
    @State private var loading = true

    private var latestDIS: [FirmwareEntry] {
        model.firmwareEntries.filter { !$0.history && !$0.isBase && !$0.isTFT }
    }

    var body: some View {
        let entries = latestDIS
        let base = entries.first { $0.writeKind == .disStock }
        let missing = entries.filter { model.firmwareState($0) != "OK" }
        let ready = entries.filter { model.firmwareState($0) == "OK" }
        List {
            Section {
                Text(base?.file ?? "暂无原厂基线")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            } header: {
                Text("原厂 DIS 基线")
            } footer: {
                Text("下载原厂 DIS 和想对比的版本后，可离线逐字节对比当前目录中的 DIS 固件。")
            }

            if base != nil && entries.count > 1 && !missing.isEmpty {
                Section("待下载或校验") {
                    ForEach(missing) { entry in
                        FirmwarePrerequisiteButton(model: model, entry: entry)
                    }
                }
            }

            if entries.count < 2 || base == nil {
                Text("当前方案没有可对比的 DIS 固件。").font(.footnote).foregroundStyle(.secondary)
            } else if loading {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("逐字节对比中…").font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                ForEach(comparisons) { item in
                    DisclosureGroup {
                        if item.samples.isEmpty {
                            Text(item.failed ? "无法对比" : "无差异样本")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(item.samples) { sample in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(String(format: "偏移 0x%05X", sample.offset))
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.orange)
                                    Text("基线  \(sample.baseHex)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                    Text("变体  \(sample.variantHex)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.green)
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title).font(.subheadline.weight(.semibold))
                            Text(item.variantName)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                            Text(item.summary)
                                .font(.caption2.monospaced())
                                .foregroundStyle(item.failed ? .red : .green)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .navigationTitle("固件对比")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: ready) {
            guard let base, ready.contains(where: { $0.id == base.id }), ready.count > 1 else {
                comparisons = []
                loading = false
                return
            }
            loading = true
            let variants = ready.filter { $0.id != base.id }.map(\.asset)
            let result = await Task.detached(priority: .userInitiated) {
                FirmwareDiff.compare(base: base.asset, variants: variants)
            }.value
            guard !Task.isCancelled else { return }
            comparisons = result
            loading = false
        }
    }
}

struct SavedKeysView: View {
    @ObservedObject var model: AppModel
    @State private var confirmClear = false

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    var body: some View {
        List {
            if model.savedKeys.isEmpty {
                Text("还没有保存的密钥。配对成功后会自动记录在这里。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(model.savedKeys) { key in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(key.name.isEmpty ? "未知车型" : VehicleModelCatalog.visibleDeviceName(key.name))
                            .font(.subheadline.weight(.semibold))
                        if key.legacy {
                            Text("旧格式")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                        Spacer()
                    }
                    Text(key.serial.isEmpty ? key.id.uuidString : VehicleModelCatalog.visibleDeviceName(key.serial))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                    if let saved = key.savedAt {
                        let used = key.lastUsedAt.map { " · 最近使用 \(Self.formatter.string(from: $0))" } ?? ""
                        Text("保存于 \(Self.formatter.string(from: saved))\(used)")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.vertical, 2)
            }
            .onDelete { indexSet in
                for index in indexSet {
                    model.deleteSavedKey(model.savedKeys[index])
                }
            }
        }
        .navigationTitle("已保存密钥")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("清空", role: .destructive) { confirmClear = true }
                    .disabled(model.savedKeys.isEmpty)
            }
        }
        .confirmationDialog("清空全部已保存的密钥？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清空全部", role: .destructive) { model.deleteAllSavedKeys() }
            Button("取消", role: .cancel) {}
        }
        .onAppear { model.refreshSavedKeys() }
    }
}
