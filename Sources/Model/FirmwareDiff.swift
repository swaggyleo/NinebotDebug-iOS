import Foundation

/// 只对比大小和明文摘要均符合目录的 DIS 文件。
enum FirmwareDiff {

    struct Sample: Identifiable {
        let id = UUID()
        let offset: Int
        let baseHex: String
        let variantHex: String
    }

    struct Comparison: Identifiable {
        let id = UUID()
        let title: String
        let baseName: String
        let variantName: String
        let summary: String
        let runs: [ClosedRange<Int>]
        let samples: [Sample]
        let failed: Bool
    }

    static func compareAll(profile: FirmwareProfile) -> [Comparison] {
        let entries = FirmwareIndex.local().entries(for: profile).filter { !$0.history && !$0.isBase }
        guard let stock = entries.first(where: { $0.writeKind == .disStock }) else {
            return [Comparison(title: "无法对比固件", baseName: "", variantName: "",
                               summary: "此方案暂无原厂包", runs: [], samples: [], failed: true)]
        }
        return compare(base: stock.asset, variants: entries.filter { $0.id != stock.id }.map(\.asset))
    }

    private static func verifiedPlaintext(_ asset: FirmwareAsset) -> Data? {
        guard case .plainDIS = asset.storage, let data = FirmwareFiles.read(asset),
              (try? FirmwareCatalog.verifiedBIN(asset, data: data)) != nil else { return nil }
        return data
    }

    static func compare(base baseAsset: FirmwareAsset, variants: [FirmwareAsset]) -> [Comparison] {
        guard let base = verifiedPlaintext(baseAsset) else {
            return [Comparison(title: "无法读取基线", baseName: baseAsset.fileName, variantName: "",
                               summary: "请下载并校验原厂 DIS 后再对比。", runs: [], samples: [], failed: true)]
        }

        var results: [Comparison] = []
        for asset in variants {
            let title = asset.label
            guard case .plainDIS = asset.storage else {
                let message = asset.storage == .encryptedTFT
                    ? "TFT 和 DIS 属于不同板卡，无法逐字节比较。"
                    : "此固件仅供核对哈希。"
                results.append(Comparison(title: title, baseName: baseAsset.fileName, variantName: asset.fileName,
                                          summary: message, runs: [], samples: [], failed: false))
                continue
            }
            guard let variant = verifiedPlaintext(asset) else {
                results.append(Comparison(title: title, baseName: baseAsset.fileName, variantName: asset.fileName,
                                          summary: "请下载并校验此固件后再对比。", runs: [], samples: [], failed: true))
                continue
            }
            results.append(diff(title: title, baseName: baseAsset.fileName, variantName: asset.fileName,
                                base: base, variant: variant))
        }
        return results
    }

    private static func diff(title: String, baseName: String, variantName: String,
                             base: Data, variant: Data) -> Comparison {
        let a = [UInt8](base)
        let b = [UInt8](variant)
        guard a.count == b.count else {
            return Comparison(
                title: title, baseName: baseName, variantName: variantName,
                summary: "尺寸不同：\(a.count) B vs \(b.count) B（不同板型或容器，不能逐字节比较）",
                runs: [], samples: [], failed: false
            )
        }

        var runs: [ClosedRange<Int>] = []
        var start = -1
        var last = -1
        var count = 0
        for i in 0..<a.count where a[i] != b[i] {
            count += 1
            if start < 0 {
                start = i
            } else if i - last > 16 {
                runs.append(start...last)
                start = i
            }
            last = i
        }
        if start >= 0 { runs.append(start...last) }

        let samples = runs.prefix(3).map { range -> Sample in
            let from = max(0, range.lowerBound - 6)
            let to = min(a.count - 1, range.upperBound + 6, from + 63)
            let baseHex = a[from...to].map { String(format: "%02X", $0) }.joined(separator: " ")
            let variantHex = b[from...to].map { String(format: "%02X", $0) }.joined(separator: " ")
            return Sample(offset: from, baseHex: baseHex, variantHex: variantHex)
        }

        let summary = count == 0
            ? "与基线完全一致"
            : "\(count) 字节不同，\(runs.count) 段" + (runs.isEmpty ? "" : "：" + runs.prefix(4).map { String(format: "0x%05X–0x%05X", $0.lowerBound, $0.upperBound) }.joined(separator: "、"))

        return Comparison(title: title, baseName: baseName, variantName: variantName,
                          summary: summary, runs: runs, samples: Array(samples), failed: false)
    }
}
