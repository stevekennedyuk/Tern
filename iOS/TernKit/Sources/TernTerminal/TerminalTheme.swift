import Foundation

/// A terminal colour scheme: 16 ANSI colours plus foreground, background, cursor and selection.
/// Colours are 0xRRGGBB. Kept platform-neutral so the same table can be shared with Android.
public struct TerminalTheme: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let foreground: UInt32
    public let background: UInt32
    public let cursor: UInt32
    public let selection: UInt32
    public let ansi: [UInt32] // 16 entries: 0–7 normal, 8–15 bright

    public static let all: [TerminalTheme] = [.ternDark, .ternLight, .solarizedDark, .dracula, .nord, .gruvboxDark]
    public static func named(_ id: String?) -> TerminalTheme { all.first { $0.id == id } ?? .ternDark }

    public static let ternDark = TerminalTheme(
        id: "tern-dark", name: "Tern Dark", foreground: 0xD8DEE9, background: 0x0F1117, cursor: 0x7AA2F7, selection: 0x2E3A55,
        ansi: [0x1B1E28, 0xF7768E, 0x9ECE6A, 0xE0AF68, 0x7AA2F7, 0xBB9AF7, 0x7DCFFF, 0xC0CAF5,
               0x414868, 0xFF7A93, 0xB9F27C, 0xFF9E64, 0x9AB8FF, 0xC7A9FF, 0xA4DAFF, 0xFFFFFF])

    public static let ternLight = TerminalTheme(
        id: "tern-light", name: "Tern Light", foreground: 0x2B2F3A, background: 0xFAFAF7, cursor: 0x3760BF, selection: 0xC8D3F5,
        ansi: [0x2B2F3A, 0xC64343, 0x387068, 0x8C6C3E, 0x2E7DE9, 0x9854F1, 0x007197, 0x6172B0,
               0x68709A, 0xF52A65, 0x587539, 0x8C6C3E, 0x2E7DE9, 0x9854F1, 0x007197, 0x3760BF])

    public static let solarizedDark = TerminalTheme(
        id: "solarized-dark", name: "Solarized Dark", foreground: 0x839496, background: 0x002B36, cursor: 0x93A1A1, selection: 0x073642,
        ansi: [0x073642, 0xDC322F, 0x859900, 0xB58900, 0x268BD2, 0xD33682, 0x2AA198, 0xEEE8D5,
               0x002B36, 0xCB4B16, 0x586E75, 0x657B83, 0x839496, 0x6C71C4, 0x93A1A1, 0xFDF6E3])

    public static let dracula = TerminalTheme(
        id: "dracula", name: "Dracula", foreground: 0xF8F8F2, background: 0x282A36, cursor: 0xF8F8F2, selection: 0x44475A,
        ansi: [0x21222C, 0xFF5555, 0x50FA7B, 0xF1FA8C, 0xBD93F9, 0xFF79C6, 0x8BE9FD, 0xF8F8F2,
               0x6272A4, 0xFF6E6E, 0x69FF94, 0xFFFFA5, 0xD6ACFF, 0xFF92DF, 0xA4FFFF, 0xFFFFFF])

    public static let nord = TerminalTheme(
        id: "nord", name: "Nord", foreground: 0xD8DEE9, background: 0x2E3440, cursor: 0xD8DEE9, selection: 0x434C5E,
        ansi: [0x3B4252, 0xBF616A, 0xA3BE8C, 0xEBCB8B, 0x81A1C1, 0xB48EAD, 0x88C0D0, 0xE5E9F0,
               0x4C566A, 0xBF616A, 0xA3BE8C, 0xEBCB8B, 0x81A1C1, 0xB48EAD, 0x8FBCBB, 0xECEFF4])

    public static let gruvboxDark = TerminalTheme(
        id: "gruvbox-dark", name: "Gruvbox Dark", foreground: 0xEBDBB2, background: 0x282828, cursor: 0xEBDBB2, selection: 0x504945,
        ansi: [0x282828, 0xCC241D, 0x98971A, 0xD79921, 0x458588, 0xB16286, 0x689D6A, 0xA89984,
               0x928374, 0xFB4934, 0xB8BB26, 0xFABD2F, 0x83A598, 0xD3869B, 0x8EC07C, 0xEBDBB2])
}
