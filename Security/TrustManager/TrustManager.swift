import Foundation
import CryptoKit

// MARK: - Trust Manager

/// Проверяет наличие структурно корректной встроенной code signature в Mach-O 64
/// и ведёт список явно доверенных компонентов.
/// Раньше verifySignature возвращала `true` для любых байт — это исправлено.
final class TrustManager {
    static let shared = TrustManager()

    private let lock = NSLock()
    private var trustedIdentities: [String] = []
    private var trustedComponents: [String: Bool] = [:]

    private init() {}

    // Позволяет создавать независимые экземпляры в тестах.
    convenience init(unshared: Bool) {
        self.init()
    }

    func addTrustedComponent(_ identity: String) {
        guard !identity.isEmpty else { return }
        lock.lock()
        if !trustedIdentities.contains(identity) {
            trustedIdentities.append(identity)
        }
        trustedComponents[identity] = true
        lock.unlock()
    }

    func removeTrustedComponent(_ identity: String) {
        lock.lock()
        trustedIdentities.removeAll { $0 == identity }
        trustedComponents.removeValue(forKey: identity)
        lock.unlock()
    }

    func isComponentTrusted(_ identity: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return trustedComponents[identity] ?? false
    }

    func getTrustedIdentities() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return trustedIdentities
    }

    /// Проверяет, что data — Mach-O 64 и в load commands есть LC_CODE_SIGNATURE,
    /// чей superblob начинается с CSMAGIC_EMBEDDED_SIGNATURE (0xfade0cc0).
    /// Полная криптографическая проверка CMS у Apple отсутствует на не-jailbroken SDK
    /// без приватных фреймворков, но наличие и границы подписи проверяются честно.
    func verifySignature(_ data: Data, identity: String = "") -> Bool {
        return Self.hasValidEmbeddedSignature(data)
    }

    /// Проверяет подпись Mach-O главного исполняемого файла .app-бандла через
    /// hasValidEmbeddedSignature. Возвращает результат и точную причину.
    static func verifyBundleExecutable(atBundlePath bundlePath: String) -> (ok: Bool, message: String) {
        let fm = FileManager.default
        let bundleURL = URL(fileURLWithPath: bundlePath, isDirectory: true)
        let infoURL = bundleURL.appendingPathComponent("Info.plist")
        guard let info = NSDictionary(contentsOf: infoURL),
              let executable = info["CFBundleExecutable"] as? String,
              !executable.isEmpty else {
            return (false, "В \(bundlePath)/Info.plist не найден CFBundleExecutable")
        }
        let executableURL = bundleURL.appendingPathComponent(executable)
        guard fm.fileExists(atPath: executableURL.path) else {
            return (false, "Исполняемый файл не найден: \(executableURL.path)")
        }
        guard let data = try? Data(contentsOf: executableURL, options: .mappedIfSafe) else {
            return (false, "Не удалось прочитать исполняемый файл: \(executableURL.path)")
        }
        if TrustManager.hasValidEmbeddedSignature(data) {
            return (true, "Mach-O \(executable) содержит корректную встроенную подпись (LC_CODE_SIGNATURE / CSMAGIC_EMBEDDED_SIGNATURE)")
        }
        return (false, "Mach-O \(executable) не содержит корректной встроенной подписи (нужны LC_CODE_SIGNATURE и CSMAGIC_EMBEDDED_SIGNATURE)")
    }

    static func hasValidEmbeddedSignature(_ data: Data) -> Bool {
        guard data.count >= 32 else { return false }

        func u32(_ offset: Int) -> UInt32? {
            guard offset >= 0, offset + 4 <= data.count else { return nil }
            let base = data.startIndex + offset
            return UInt32(data[base])
                | (UInt32(data[base + 1]) << 8)
                | (UInt32(data[base + 2]) << 16)
                | (UInt32(data[base + 3]) << 24)
        }

        // MH_MAGIC_64 (0xfeedfacf little-endian)
        guard u32(0) == 0xfeedfacf else { return false }
        guard let ncmds = u32(16), let sizeofcmds = u32(20) else { return false }
        guard UInt64(sizeofcmds) <= UInt64(data.count - 32) else { return false }

        let endCommands = 32 + Int(sizeofcmds)
        var offset = 32
        let lcCodeSignature: UInt32 = 0x1d

        for _ in 0..<ncmds {
            guard offset + 8 <= endCommands else { return false }
            guard let cmd = u32(offset), let cmdsize = u32(offset + 4), cmdsize >= 8 else { return false }
            guard UInt64(cmdsize) <= UInt64(endCommands - offset) else { return false }

            if cmd == lcCodeSignature {
                guard cmdsize >= 16,
                      let dataoff = u32(offset + 8),
                      let datasize = u32(offset + 12) else { return false }

                let start = Int(dataoff)
                let size = Int(datasize)
                guard start >= 32, size >= 12, start + size <= data.count else { return false }
                let sig = data.startIndex + start
                // CSMAGIC_EMBEDDED_SIGNATURE = 0xfade0cc0 (big-endian magic on disk)
                return data[sig] == 0xfa
                    && data[sig + 1] == 0xde
                    && data[sig + 2] == 0x0c
                    && data[sig + 3] == 0xc0
            }

            offset += Int(cmdsize)
        }
        return false
    }
}



// MARK: - Binary code signature (cdhash для trust cache)

/// Разбор встроенной подписи Mach-O: LC_CODE_SIGNATURE → CS_SuperBlob →
/// CodeDirectory и вычисление cdhash бинарника (20 байт — как в trust cache
/// версии 1, и полный SHA-256 CodeDirectory). Нужен для добавления подписанных
/// Sileo, dpkg и tweak-dylib в trust cache ядра через kernel R/W.
enum BinaryCodeSignature {
    struct Info {
        let identifier: String
        let hashType: UInt8
        let cdhash20: Data
        let cdhash32: Data
    }

    /// Возвращает Info или текст ошибки (не Mach-O, нет подписи, битая CodeDirectory).
    /// Работает с mapped Data без копирования всего файла в [UInt8]: на больших
    /// dylib Sileo это заметно снижает пиковую память и не даёт jetsam-краша.
    static func inspect(binaryAt path: String) -> (info: Info?, error: String?) {
        guard let fileData = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else {
            return (nil, "файл не читается: \(path)")
        }
        guard let slice = machOSliceRange(in: fileData) else {
            return (nil, "не Mach-O 64 (arm64/arm64e): \(path)")
        }
        guard let range = codeSignatureRange(in: fileData, slice: slice) else {
            return (nil, "нет LC_CODE_SIGNATURE: \(path)")
        }
        return cdhash(in: fileData, signatureRange: range)
    }

    private static func machOSliceRange(in data: Data) -> Range<Int>? {
        guard data.count >= 32 else { return nil }
        let magicLE = le32(data, 0) ?? 0
        if magicLE == 0xFEEDFACF {
            let cpu = le32(data, 4) ?? 0
            guard cpu == 0x0100000C else { return nil }
            return 0..<data.count
        }
        let magicBE = be32(data, 0) ?? 0
        let isFat32 = magicBE == 0xCAFEBABE
        let isFat64 = magicBE == 0xCAFEBABF
        guard isFat32 || isFat64 else { return nil }
        guard let countBE = be32(data, 4) else { return nil }
        let count = Int(countBE)
        guard count > 0, count <= 16 else { return nil }
        let entrySize = isFat64 ? 32 : 20
        var best: Range<Int>?
        for index in 0..<count {
            let base = 8 + index * entrySize
            guard base + entrySize <= data.count else { break }
            guard let cpu = be32(data, base), cpu == 0x0100000C else { continue }
            let offset: UInt64
            let size: UInt64
            if isFat64 {
                offset = be64(data, base + 8) ?? 0
                size = be64(data, base + 16) ?? 0
            } else {
                offset = UInt64(be32(data, base + 8) ?? 0)
                size = UInt64(be32(data, base + 12) ?? 0)
            }
            guard offset <= UInt64(Int.max), size >= 32, size <= UInt64(Int.max),
                  offset <= UInt64(data.count),
                  size <= UInt64(data.count) - offset else { continue }
            let start = Int(offset)
            let end = start + Int(size)
            guard end <= data.count else { continue }
            let slice = start..<end
            let subtype = (be32(data, base + 4) ?? 0) & 0x00FFFFFF
            if best == nil || subtype == 2 { best = slice }
            if subtype == 2 { break }
        }
        return best
    }

    private static func codeSignatureRange(in data: Data, slice: Range<Int>) -> Range<Int>? {
        let base = slice.lowerBound
        let sliceCount = slice.count
        guard sliceCount >= 32 else { return nil }
        guard le32(data, base) == 0xFEEDFACF,
              let ncmds = le32(data, base + 16),
              let sizeofcmds = le32(data, base + 20) else { return nil }
        guard UInt64(32) + UInt64(sizeofcmds) <= UInt64(sliceCount) else { return nil }
        let end = 32 + Int(sizeofcmds)
        var offset = 32
        for _ in 0..<ncmds {
            guard offset + 8 <= end,
                  let cmd = le32(data, base + offset),
                  let cmdsize = le32(data, base + offset + 4),
                  cmdsize >= 8, offset + Int(cmdsize) <= end else { return nil }
            if cmd == 0x1D, cmdsize >= 16,
               let dataoff = le32(data, base + offset + 8),
               let datasize = le32(data, base + offset + 12) {
                let start = Int(dataoff)
                let size = Int(datasize)
                guard start >= 32, size >= 12, start + size <= sliceCount else { return nil }
                return (base + start)..<(base + start + size)
            }
            offset += Int(cmdsize)
        }
        return nil
    }

    private static func cdhash(in data: Data, signatureRange: Range<Int>) -> (Info?, String?) {
        let sigStart = signatureRange.lowerBound
        let sigLength = signatureRange.count
        guard let magic = be32(data, sigStart), magic == 0xFADE0CC0 else {
            return (nil, "SuperBlob подписи не CSMAGIC_EMBEDDED_SIGNATURE")
        }
        guard let length = be32(data, sigStart + 4),
              let count = be32(data, sigStart + 8) else {
            return (nil, "SuperBlob подписи обрезан")
        }
        guard Int(length) >= 12, Int(length) <= sigLength, count >= 1, count <= 64 else {
            return (nil, "SuperBlob подписи некорректен")
        }
        var primaryOffset: Int?
        var alternateOffset: Int?
        for index in 0..<Int(count) {
            let entry = sigStart + 12 + index * 8
            guard entry + 8 <= sigStart + sigLength else { break }
            guard let slotType = be32(data, entry),
                  let slotOffset = be32(data, entry + 4) else { continue }
            guard Int(slotOffset) + 8 <= Int(length) else { continue }
            let cd = sigStart + Int(slotOffset)
            guard cd >= sigStart, cd + 8 <= data.count,
                  let cdMagic = be32(data, cd), cdMagic == 0xFADE0C02 else { continue }
            if slotType == 0 { primaryOffset = Int(slotOffset) }
            if slotType >= 0x1000, slotType <= 0x1005, alternateOffset == nil {
                alternateOffset = Int(slotOffset)
            }
        }
        guard let cdOffset = primaryOffset ?? alternateOffset else {
            return (nil, "в подписи нет CodeDirectory")
        }
        let cdStart = sigStart + cdOffset
        guard cdStart >= sigStart, cdStart + 40 <= data.count,
              let cdLength = be32(data, cdStart + 4),
              let identOffset = be32(data, cdStart + 20) else {
            return (nil, "CodeDirectory обрезана")
        }
        guard Int(cdLength) >= 44, cdOffset + Int(cdLength) <= sigLength,
              cdStart + Int(cdLength) <= data.count else {
            return (nil, "размер CodeDirectory вне подписи")
        }
        guard cdStart + 38 <= data.count else {
            return (nil, "CodeDirectory обрезана")
        }
        let hashType = data[data.startIndex + cdStart + 37]
        let hashSize = data[data.startIndex + cdStart + 36]
        guard hashSize >= 20, hashSize <= 64 else {
            return (nil, "некорректный hashSize CodeDirectory")
        }
        let blob = data.subdata(in: cdStart..<(cdStart + Int(cdLength)))
        let digest: [UInt8]
        switch hashType {
        case 1:
            digest = Array(Insecure.SHA1.hash(data: blob))
        case 2, 3:
            digest = Array(SHA256.hash(data: blob))
        case 4:
            digest = Array(SHA384.hash(data: blob))
        case 5:
            digest = Array(SHA512.hash(data: blob))
        default:
            return (nil, "неизвестный hashType CodeDirectory: \(hashType)")
        }
        guard digest.count >= 20 else { return (nil, "digest короче cdhash") }
        var identifier = ""
        let identStart = cdStart + Int(identOffset)
        let identEnd = min(cdStart + Int(cdLength), data.count)
        if identStart >= cdStart, identStart < identEnd {
            var cursor = identStart
            var identBytes: [UInt8] = []
            while cursor < identEnd, data[data.startIndex + cursor] != 0, identBytes.count < 256 {
                identBytes.append(data[data.startIndex + cursor])
                cursor += 1
            }
            identifier = String(decoding: identBytes, as: UTF8.self)
        }
        let info = Info(identifier: identifier, hashType: hashType,
                        cdhash20: Data(digest.prefix(20)),
                        cdhash32: Data(digest.prefix(32)))
        return (info, nil)
    }

    private static func le32(_ data: Data, _ offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let base = data.startIndex + offset
        return UInt32(data[base])
            | (UInt32(data[base + 1]) << 8)
            | (UInt32(data[base + 2]) << 16)
            | (UInt32(data[base + 3]) << 24)
    }

    private static func be32(_ data: Data, _ offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let base = data.startIndex + offset
        return (UInt32(data[base]) << 24)
            | (UInt32(data[base + 1]) << 16)
            | (UInt32(data[base + 2]) << 8)
            | UInt32(data[base + 3])
    }

    private static func be64(_ data: Data, _ offset: Int) -> UInt64? {
        guard offset >= 0, offset + 8 <= data.count else { return nil }
        let base = data.startIndex + offset
        var value: UInt64 = 0
        for index in 0..<8 {
            value = (value << 8) | UInt64(data[base + index])
        }
        return value
    }
}
