import SwiftUI

struct StorageInfo {
    var total: Int64 = 0
    var free: Int64 = 0
    var used: Int64 { max(0, total - free) }
    var fraction: Double { total > 0 ? Double(used) / Double(total) : 0 }

    static func current() -> StorageInfo {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return StorageInfo() }
        return StorageInfo(
            total: Int64(values.volumeTotalCapacity ?? 0),
            free: values.volumeAvailableCapacityForImportantUsage ?? 0
        )
    }
}

struct HomeView: View {
    @Binding var tab: AppTab
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.scenePhase) private var scenePhase
    @State private var storage = StorageInfo()
    @State private var shownFraction = 0.0
    @State private var showSwipe = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    storageCard
                    Button { showSwipe = true } label: {
                        Label("Fotos wischen", systemImage: "hand.draw")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    tools
                    if settings.removedItems > 0 { historyCard }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .screenBackground()
            .navigationTitle("CleanSe")
            .onAppear(perform: refresh)
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { refresh() }
            }
            .fullScreenCover(isPresented: $showSwipe, onDismiss: refresh) { SwipeView() }
        }
    }

    private func refresh() {
        storage = StorageInfo.current()
        withAnimation(.spring(duration: 0.9)) { shownFraction = storage.fraction }
    }

    private var storageCard: some View {
        VStack(spacing: 20) {
            ZStack {
                Circle().stroke(Theme.track, lineWidth: 20)
                Circle()
                    .trim(from: 0, to: shownFraction)
                    .stroke(
                        storage.fraction > 0.9 ? AnyShapeStyle(Theme.danger) : AnyShapeStyle(.tint),
                        style: StrokeStyle(lineWidth: 20, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 2) {
                    Text(storage.free.fileSizeText)
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                    Text("verfügbar").foregroundStyle(.secondary)
                }
                .padding(30)
            }
            .frame(width: 210, height: 210)
            .accessibilityElement(children: .combine)
            Text("\(storage.used.fileSizeText) von \(storage.total.fileSizeText) belegt")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .card(padding: 26)
    }

    private var tools: some View {
        VStack(spacing: 18) {
            NavigationLink { DuplicatesView() } label: {
                FeatureRow(icon: "square.on.square", title: "Doppelte Fotos", subtitle: "Duplikate und ähnliche Aufnahmen")
            }
            Button { tab = .mail } label: {
                FeatureRow(icon: "envelope.badge", title: "E-Mail aufräumen", subtitle: "Spam, Werbung, Newsletter")
            }
            Button { tab = .apps } label: {
                FeatureRow(icon: "square.grid.2x2", title: "Apps und Cache", subtitle: "WhatsApp, Instagram und mehr")
            }
            NavigationLink { ContactsView() } label: {
                FeatureRow(icon: "person.2", title: "Doppelte Kontakte", subtitle: "Zusammenführen oder löschen")
            }
            NavigationLink { FilesView() } label: {
                FeatureRow(icon: "folder", title: "Dateien und Reste", subtitle: "Downloads, Archive, doppelte Dateien")
            }
        }
        .buttonStyle(.plain)
        .card()
    }

    private var historyCard: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("Bisher aufgeräumt").font(.subheadline).foregroundStyle(.secondary)
                Text(Int64(settings.freedBytes).fileSizeText).font(.title2.bold())
            }
            Spacer()
            Text("\(settings.removedItems) Elemente")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .card()
    }
}
