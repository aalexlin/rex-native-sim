import AppKit

enum InputEvent: Equatable {
    case quit, pickDevice
    case focus(Bool)
    case pixelMouse
    case paletteChanged
    case background(NSColor), foreground(NSColor)
    case graphicsReply(id: Int, success: Bool)
    case size(height: Int, width: Int)
    case mouse(button: Int, x: Int, y: Int, up: Bool)
    case key(UInt32)
    case ascii(UInt8)
    case paste(Data)
    case invalidText
    case toolbar(ToolbarAction)
}

// Terminal reads can split any UTF-8 scalar, mouse report or bracketed paste marker.
struct InputDecoder {
    private var pending: [UInt8] = []
    private var paste: Data?
    private var apc: [UInt8]?
    private var apcEscape = false
    private var osc: [UInt8]?
    private var oscEscape = false
    private static let endPaste = Array("\u{1b}[201~".utf8)

    mutating func consume(_ bytes: ArraySlice<UInt8>, emit: (InputEvent) -> Void) {
        pending.append(contentsOf: bytes)
        var i = 0
        defer {
            pending.removeFirst(i)
            if pending.count > 1024 { pending.removeAll() }
        }
        while i < pending.count {
            let b = pending[i]
            if osc != nil {
                i += 1
                if b == 3 || b == 17 {
                    osc = nil
                    emit(.quit)
                    return
                }
                if b == 7 || (oscEscape && b == 92) {
                    if let event = Self.colorReply(osc!) { emit(event) }
                    osc = nil
                } else if b != 27, osc!.count < 128 {
                    osc!.append(b)
                }
                oscEscape = b == 27
                continue
            }
            if apc != nil {
                i += 1
                if b == 3 || b == 17 {
                    apc = nil
                    emit(.quit)
                    return
                }
                if apcEscape && b == 92 {
                    if let event = Self.graphicsReply(apc!) { emit(event) }
                    apc = nil
                } else if b != 27, apc!.count < 256 {
                    apc!.append(b)
                }
                apcEscape = b == 27
                continue
            }
            if paste != nil {
                if b == 27 {
                    let tail = pending[i...].prefix(Self.endPaste.count)
                    if Self.endPaste.starts(with: tail) {
                        guard tail.count == Self.endPaste.count else { break }
                        if let value = paste, !value.isEmpty { emit(.paste(value)) }
                        paste = nil
                        i += tail.count
                        continue
                    }
                }
                let end = pending[(i + 1)...].firstIndex(of: 27) ?? pending.endIndex
                paste!.append(contentsOf: pending[i..<end])
                i = end
                continue
            }
            if b >= 128 {
                let start = i
                while i < pending.count, pending[i] >= 128 {
                    let lead = pending[i]
                    let n =
                        (240...244).contains(lead)
                        ? 4 : (224...239).contains(lead) ? 3 : (194...223).contains(lead) ? 2 : 1
                    guard pending.count - i >= n else { break }
                    i += n
                }
                if start == i { break }
                let data = Data(pending[start..<i])
                emit(String(data: data, encoding: .utf8) == nil ? .invalidText : .paste(data))
                continue
            }
            if b == 27 {
                guard i + 1 < pending.count else { break }
                if pending[i + 1] == 93 { // OSC, including terminal background replies
                    osc = []
                    oscEscape = false
                    i += 2
                    continue
                }
                if pending[i + 1] == 95 {
                    guard i + 2 < pending.count else { break }
                    if pending[i + 2] == 71 { // Kitty graphics reply, ESC _ G ... ESC \
                        apc = []
                        apcEscape = false
                        i += 3
                        continue
                    }
                }
                guard [79, 91].contains(pending[i + 1]) else {
                    i += 1
                    continue
                }
                guard let end = pending[(i + 2)...].firstIndex(where: { (64...126).contains($0) }) else { break }
                let seq = String(decoding: pending[(i + 2)...end], as: UTF8.self)
                let csi = pending[i + 1] == 91
                i = end + 1
                if csi && seq == "200~" {
                    paste = Data()
                    continue
                }
                if let event = Self.sequence(seq, csi: csi) { emit(event) }
                continue
            }
            i += 1
            switch b {
            case 3, 17:
                emit(.quit)
                return
            case 7: emit(.toolbar(.home))
            case 12: emit(.toolbar(.lock))
            case 16: emit(.pickDevice)
            case 19: emit(.toolbar(.screenshot))
            case 32..<127: emit(.ascii(b))
            case 8, 127: emit(.key(42))
            case 10, 13: emit(.key(40))
            case 9: emit(.key(43))
            default: break
            }
        }
    }
    private static func colorReply(_ bytes: [UInt8]) -> InputEvent? {
        let reply = String(decoding: bytes, as: UTF8.self)
        guard reply.hasPrefix("10;rgb:") || reply.hasPrefix("11;rgb:") else { return nil }
        let fields = reply.dropFirst(7).split(separator: "/", omittingEmptySubsequences: false)
        guard fields.count == 3 else { return nil }
        let rgb = fields.compactMap { field -> Double? in
            guard (1...4).contains(field.count), field.allSatisfy(\.isHexDigit),
                  let value = UInt16(field, radix: 16) else { return nil }
            return Double(value) / Double((1 << (4 * field.count)) - 1)
        }
        guard rgb.count == 3 else { return nil }
        let color = NSColor(srgbRed: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1)
        return reply.hasPrefix("10;") ? .foreground(color) : .background(color)
    }
    private static func graphicsReply(_ bytes: [UInt8]) -> InputEvent? {
        guard let separator = bytes.firstIndex(of: 59) else { return nil }
        let fields = String(decoding: bytes[..<separator], as: UTF8.self).split(separator: ",")
        guard let field = fields.first(where: { $0.hasPrefix("i=") }), let id = Int(field.dropFirst(2)), id > 0 else {
            return nil
        }
        return .graphicsReply(id: id, success: bytes[(separator + 1)...].elementsEqual("OK".utf8))
    }
    private static func sequence(_ s: String, csi: Bool) -> InputEvent? {
        let arrows: [String: UInt32] = ["A": 82, "B": 81, "C": 79, "D": 80, "H": 74, "F": 77]
        if let code = arrows[s] { return .key(code) }
        guard csi else { return nil }
        switch s {
        case "3~": return .key(76)
        case "O": return .focus(false)
        case "I": return .focus(true)
        // Both report a new palette, including a different theme of the same brightness.
        case "?997;1n", "?997;2n": return .paletteChanged
        case "?1016;1$y", "?1016;2$y", "?1016;3$y": return .pixelMouse
        default: break
        }
        if s.first == "<", s.last == "M" || s.last == "m" {
            let fields = s.dropFirst().dropLast().split(separator: ";", omittingEmptySubsequences: false)
            if fields.count == 3, let b = Int(fields[0]), let x = Int(fields[1]), let y = Int(fields[2]),
                b >= 0, (1...65535).contains(x), (1...65535).contains(y)
            {
                return .mouse(button: b, x: x, y: y, up: s.last == "m")
            }
        }
        if s.hasPrefix("4;"), s.last == "t" {
            let fields = s.dropFirst(2).dropLast().split(separator: ";")
            if fields.count == 2, let y = Int(fields[0]), let x = Int(fields[1]), (1...65535).contains(x),
                (1...65535).contains(y)
            {
                return .size(height: y, width: x)
            }
        }
        return nil
    }
}
