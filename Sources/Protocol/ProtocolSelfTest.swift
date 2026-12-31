import Foundation

/// 连接车辆前用固定样本与已知帧自检，首次启动时无需网络或固件缓存。
/// 任何一项失败都应该停止使用写入功能。
enum ProtocolSelfTest {
    struct Result {
        let passed: Bool
        let lines: [String]
    }

    static func run() -> Result {
        var lines: [String] = []
        var passed = true

        // 1. 固定样本跨越 1024 字节的密钥更新边界，同时校验密文摘要和容器往返。
        do {
            let plain = Data((0..<1028).map { UInt8(truncatingIfNeeded: $0) })
            let tea = NinebotTEA()
            let encrypted = tea.encrypt(plain)
            let digest = "a7c9232b2fead633192dec17c01987d8c62c9697ab97b6a6df64363fb3bf3255"
            let decoded = try tea.decrypt(encrypted)
            let ok = encrypted.count == 1032 && sha256Hex(encrypted) == digest && decoded == plain
            lines.append("TEA 固定样本：\(plain.count) → \(encrypted.count) 字节，密文摘要与往返校验\(ok ? "通过" : "失败")")
            passed = passed && ok
        } catch {
            lines.append("TEA 自检失败：\(error.localizedDescription)")
            passed = false
        }

        // 2. Encryption2：初帧往返
        do {
            let crypto = try NinebotEncryption2(bluetoothName: "0WDAB2422J3513")
            let frame = Hex.data("5AA5003E045B00")
            let wire = try crypto.encryptInitial(frame)
            let back = try crypto.decryptInitial(wire)
            let ok = back == frame && wire.count == frame.count + 6
            lines.append("Encryption2 初帧：\(wire.count) 字节，往返 \(ok ? "一致" : "不一致")")
            passed = passed && ok

            // 3. 会话帧 + MAC
            let password = [UInt8](repeating: 0x11, count: 16)
            let auth = [UInt8](repeating: 0x22, count: 16)
            try crypto.establish(password: password, auth: auth)
            let payload = Hex.data("5AA50E3E045D00") + Data(repeating: 0x30, count: 14)
            let encrypted = try crypto.encryptFrame(counter: 2, plain: payload)
            let decoded = try crypto.decryptFrame(encrypted)
            let okSession = decoded.valid && decoded.counter == 2 && decoded.plain == payload
            lines.append("Encryption2 会话帧：\(encrypted.count) 字节，MAC \(decoded.valid ? "有效" : "无效")，明文 \(okSession ? "一致" : "不一致")")
            passed = passed && okSession
        } catch {
            lines.append("Encryption2 自检失败：\(error.localizedDescription)")
            passed = false
        }

        return Result(passed: passed, lines: lines)
    }
}
