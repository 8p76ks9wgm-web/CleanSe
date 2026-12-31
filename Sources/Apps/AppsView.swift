import SwiftUI
import UIKit

struct AppInfo: Identifiable, Hashable {
    let name: String
    let icon: String
    let scheme: String?
    /// Weg zum Leeren des Caches innerhalb der App.
    let steps: [String]
    /// `false`, wenn die App selbst keine Cache-Funktion hat.
    var hasCacheButton = true
    var id: String { name }

    static let known: [AppInfo] = [
        AppInfo(name: "WhatsApp", icon: "phone.bubble", scheme: "whatsapp://", steps: [
            "Öffne in WhatsApp die Einstellungen.",
            "Tippe auf Speicher und Daten, dann auf Speicher verwalten.",
            "Wähle Größer als 5 MB oder einen Chat aus.",
            "Tippe auf Auswählen, markiere Fotos und Videos und lösche sie."
        ]),
        AppInfo(name: "Telegram", icon: "paperplane", scheme: "tg://", steps: [
            "Öffne in Telegram die Einstellungen.",
            "Tippe auf Daten und Speicher, dann auf Speichernutzung.",
            "Tippe auf Cache leeren."
        ]),
        AppInfo(name: "Instagram", icon: "camera", scheme: "instagram://", steps: [], hasCacheButton: false),
        AppInfo(name: "TikTok", icon: "music.note", scheme: "snssdk1233://", steps: [
            "Öffne in TikTok dein Profil und das Menü oben rechts.",
            "Tippe auf Einstellungen und Datenschutz.",
            "Tippe auf Speicherplatz freigeben und lösche den Cache."
        ]),
        AppInfo(name: "Snapchat", icon: "bolt", scheme: "snapchat://", steps: [
            "Öffne in Snapchat dein Profil und die Einstellungen.",
            "Scrolle zu den Kontoaktionen und tippe auf Cache leeren."
        ]),
        AppInfo(name: "Facebook", icon: "person.2.circle", scheme: "fb://", steps: [], hasCacheButton: false),
        AppInfo(name: "Signal", icon: "bubble.left", scheme: "sgnl://", steps: [
            "Öffne in Signal die Einstellungen.",
            "Tippe auf Daten und Speicher, dann auf Speicher verwalten."
        ]),
        AppInfo(name: "Spotify", icon: "headphones", scheme: "spotify://", steps: [
            "Öffne in Spotify die Einstellungen.",
            "Suche den Bereich Speicher und tippe auf Cache leeren."
        ]),
        AppInfo(name: "YouTube", icon: "play.rectangle", scheme: "youtube://", steps: [
            "Öffne in YouTube dein Profil und die Downloads.",
            "Lösche Videos, die du nicht mehr brauchst."
        ]),
        AppInfo(name: "Netflix", icon: "tv", scheme: "nflx://", steps: [
            "Öffne in Netflix die Downloads.",
            "Lösche Titel, die du schon gesehen hast."
        ]),
        AppInfo(name: "Chrome", icon: "globe", scheme: "googlechrome://", steps: [
            "Öffne in Chrome das Menü mit den drei Punkten.",
            "Tippe auf Browserdaten löschen und wähle Bilder und Dateien im Cache."
        ]),
        AppInfo(name: "Safari", icon: "safari", scheme: nil, steps: [
            "Öffne die iOS-Einstellungen und dort Apps, dann Safari.",
            "Tippe auf Verlauf und Websitedaten löschen."
        ])
    ]

    @MainActor var isInstalled: Bool {
        guard let scheme, let url = URL(string: scheme) else { return true }
        return UIApplication.shared.canOpenURL(url)
    }
}

enum SystemSettings {
    /// Springt zum iPhone-Speicher. Apple bietet dafür keinen offiziellen Weg,
    /// deshalb folgt bei einem Fehlschlag die normale Einstellungsseite.
    @MainActor static func openStorage() {
        guard let storage = URL(string: "App-prefs:General&path=STORAGE_MGMT"),
              let fallback = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(storage, options: [:]) { success in
            if !success {
                Task { @MainActor in _ = await UIApplication.shared.open(fallback) }
            }
        }
    }
}

struct AppsHomeView: View {
    @State private var installed: [AppInfo] = []

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    storageCard
                    VStack(spacing: 18) {
                        ForEach(installed) { app in
                            NavigationLink { AppDetailView(app: app) } label: {
                                FeatureRow(
                                    icon: app.icon,
                                    title: app.name,
                                    subtitle: app.hasCacheButton ? "Medien und Cache" : "Medien und Neuinstallation"
                                )
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .card()
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .screenBackground()
            .navigationTitle("Apps")
            .onAppear { installed = AppInfo.known.filter { $0.isInstalled } }
        }
    }

    private var storageCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Alle Apps nach Größe").font(.title2.bold())
            Text("iOS erlaubt keiner App, den Cache anderer Apps zu löschen. Im iPhone-Speicher siehst du jede App und kannst sie auslagern: Die App wird entfernt, deine Daten bleiben.")
                .foregroundStyle(.secondary)
            Button("iPhone-Speicher öffnen") { SystemSettings.openStorage() }
                .buttonStyle(PrimaryButtonStyle())
            Text("Falls du woanders landest: Einstellungen, Allgemein, iPhone-Speicher.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .card()
    }
}

struct AppDetailView: View {
    let app: AppInfo
    @State private var albums: [AlbumInfo] = []
    @State private var didLoad = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                mediaCard
                cacheCard
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .screenBackground()
        .navigationTitle(app.name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if await PhotoLibrary.requestAccess() {
                albums = await PhotoLibrary.albums().filter { $0.title.localizedCaseInsensitiveContains(app.name) }
            }
            didLoad = true
        }
    }

    private var mediaCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Fotos und Videos").font(.title3.bold())
            if !didLoad {
                ProgressView()
            } else if albums.isEmpty {
                Text("In deiner Mediathek gibt es kein Album von \(app.name). Es entsteht, sobald die App Medien in Fotos sichert.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(albums) { album in
                    NavigationLink {
                        MediaGridView(source: .album(id: album.id, title: album.title))
                    } label: {
                        FeatureRow(icon: "photo.stack", title: album.title, subtitle: "Auswählen und löschen", trailing: "\(album.count)")
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .card()
    }

    private var cacheCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(app.hasCacheButton ? "Speicher in \(app.name) freigeben" : "Cache durch Neuinstallation leeren").font(.title3.bold())
            if app.hasCacheButton {
                ForEach(Array(app.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("\(index + 1)").font(.headline).foregroundStyle(.tint).frame(width: 18)
                        Text(step)
                    }
                }
            } else {
                Text("\(app.name) bietet keinen festen Knopf zum Leeren. Lösche die App im iPhone-Speicher und lade sie neu. Notiere dir vorher deine Zugangsdaten und sichere Entwürfe.")
            }
            if app.hasCacheButton, let scheme = app.scheme, let url = URL(string: scheme) {
                Button("\(app.name) öffnen") { UIApplication.shared.open(url) }
                    .buttonStyle(PrimaryButtonStyle())
            } else {
                Button("iPhone-Speicher öffnen") { SystemSettings.openStorage() }
                    .buttonStyle(PrimaryButtonStyle())
            }
        }
        .card()
    }
}
