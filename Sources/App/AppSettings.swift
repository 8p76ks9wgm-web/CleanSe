import SwiftUI

enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return "Automatisch"
        case .light: return "Hell"
        case .dark: return "Dunkel"
        }
    }
    var scheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum AccentChoice: String, CaseIterable, Identifiable {
    case mint, blue, violet, coral
    var id: String { rawValue }
    var title: String {
        switch self {
        case .mint: return "Mint"
        case .blue: return "Blau"
        case .violet: return "Violett"
        case .coral: return "Koralle"
        }
    }
    var color: Color {
        switch self {
        case .mint: return .adaptive(0x0B7A70, 0x63E2C0)
        case .blue: return .adaptive(0x1B62C9, 0x82B8FF)
        case .violet: return .adaptive(0x6A45C4, 0xBBA2FF)
        case .coral: return .adaptive(0xB8472F, 0xFFA48C)
        }
    }
}

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    @AppStorage("didOnboard") var didOnboard = false
    @AppStorage("appearance") var appearance: Appearance = .system
    @AppStorage("accent") var accent: AccentChoice = .mint
    @AppStorage("haptics") var haptics = true

    @AppStorage("strictness") var strictness: Strictness = .similar
    @AppStorage("scanVideos") var scanVideos = true
    @AppStorage("preselect") var preselect = true
    @AppStorage("skipFavorites") var skipFavorites = true

    @AppStorage("mailLimit") var mailLimit = 1000
    @AppStorage("scanJunk") var scanJunk = true
    @AppStorage("outlookClientID") var outlookClientID = ""

    @AppStorage("contactBackup") var contactBackup = true

    @AppStorage("freedBytes") var freedBytes = 0
    @AppStorage("removedItems") var removedItems = 0

    func record(items: Int, bytes: Int64) {
        removedItems += items
        freedBytes += Int(bytes)
        Haptics.success()
    }
}
