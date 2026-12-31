import SwiftUI

@main
struct CleanSeApp: App {
    @StateObject private var settings = AppSettings.shared
    @StateObject private var mail = MailStore()
    @StateObject private var duplicates = DuplicateScanner()

    var body: some Scene {
        WindowGroup {
            Group {
                if settings.didOnboard {
                    RootView()
                } else {
                    OnboardingView()
                }
            }
            .environmentObject(settings)
            .environmentObject(mail)
            .environmentObject(duplicates)
            .tint(settings.accent.color)
            .fontDesign(.rounded)
            .preferredColorScheme(settings.appearance.scheme)
        }
    }
}

enum AppTab: Hashable {
    case home, photos, mail, apps, settings
}

struct RootView: View {
    @State private var tab: AppTab = .home

    var body: some View {
        TabView(selection: $tab) {
            HomeView(tab: $tab)
                .tabItem { Label("Übersicht", systemImage: "sparkles") }
                .tag(AppTab.home)
            PhotosHomeView()
                .tabItem { Label("Fotos", systemImage: "photo.on.rectangle") }
                .tag(AppTab.photos)
            MailHomeView()
                .tabItem { Label("E-Mail", systemImage: "envelope") }
                .tag(AppTab.mail)
            AppsHomeView()
                .tabItem { Label("Apps", systemImage: "square.grid.2x2") }
                .tag(AppTab.apps)
            SettingsView()
                .tabItem { Label("Einstellungen", systemImage: "gearshape") }
                .tag(AppTab.settings)
        }
    }
}

struct OnboardingView: View {
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            Spacer()
            Image(systemName: "sparkles")
                .font(.system(size: 56, weight: .semibold))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 10) {
                Text("Willkommen bei CleanSe")
                    .font(.largeTitle.bold())
                Text("Räum dein iPhone auf. Du entscheidest bei jedem Schritt, was gelöscht wird.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 20) {
                point("hand.draw", "Fotos wischen", "Nach rechts löschen, nach links behalten.")
                point("envelope.open", "Postfach entrümpeln", "Werbung und Spam gesammelt löschen oder abmelden.")
                point("lock.shield", "Bleibt bei dir", "Kein CleanSe-Server, keine Werbung, kein Tracking.")
            }
            Spacer()
            Button("Los geht's") {
                withAnimation { settings.didOnboard = true }
            }
            .buttonStyle(PrimaryButtonStyle())
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Theme.background.ignoresSafeArea())
    }

    private func point(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary)
            }
        }
    }
}
