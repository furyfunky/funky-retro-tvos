import SwiftUI

struct SystemsView: View {
    @EnvironmentObject private var appState: AppState

    private let columns = [
        GridItem(.adaptive(minimum: 340, maximum: 420), spacing: 26)
    ]

    var body: some View {
        if let selected = appState.selectedSystem {
            SystemLibraryView(system: selected) {
                appState.selectedSystem = nil
            }
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 28) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Hệ máy Retro Arcade")
                            .font(.system(size: 42, weight: .heavy))
                            .foregroundColor(FRTheme.textPrimary)
                        Text("\(appState.systems.count) hệ máy hỗ trợ native trên Apple TV 4K · \(appState.totalGamesCount.formatted()) game")
                            .font(.system(size: 20))
                            .foregroundColor(FRTheme.textMuted)
                    }

                    LazyVGrid(columns: columns, spacing: 26) {
                        ForEach(appState.systems) { sys in
                            RetroSystemCard(system: sys, width: 360, height: 196) {
                                appState.selectedSystem = sys
                            }
                        }
                    }
                    .padding(.vertical, 10)
                }
                .padding(.horizontal, 48)
                .padding(.top, 34)
                .padding(.bottom, 72)
            }
        }
    }
}

struct SystemLibraryView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var inputManager: RetroInputManager
    let system: RetroSystem
    let onBack: () -> Void

    @State private var allGames: [RetroGame] = []
    @State private var isLoading = true
    @State private var errorMsg: String?
    @State private var filterText = ""
    @State private var onlyPlayed = false
    @State private var selectedLetter: String? = nil

    private let letters = ["#"] + (65...90).compactMap { UnicodeScalar($0).map { String($0) } }

    private var filteredGames: [RetroGame] {
        var list = allGames
        if onlyPlayed {
            list = list.filter { $0.played != nil }
        }
        let q = RetroFormat.foldVietnamese(filterText).trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            let words = q.split(separator: " ").map(String.init)
            list = list.filter { g in
                let hay = RetroFormat.foldVietnamese("\(g.title) \(g.key) \(g.maker ?? "")")
                return words.allSatisfy { hay.contains($0) }
            }
        }
        if let letter = selectedLetter {
            list = list.filter { Self.bucketLetter(for: $0.title) == letter }
        }
        return list
    }

    private var accent: Color { Color(hex: CoreCatalog.accentHex(for: system.id)) }

    private let gridColumns = [
        GridItem(.adaptive(minimum: 250, maximum: 290), spacing: 24)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Header bar
            HStack(spacing: 18) {
                Button {
                    onBack()
                } label: {
                    Label("Hệ máy", systemImage: "chevron.left")
                }
                .buttonStyle(ArcadeGlassButtonStyle(horizontalPadding: 20, verticalPadding: 12))

                VStack(alignment: .leading, spacing: 2) {
                    Text(system.name)
                        .font(.system(size: 36, weight: .heavy))
                        .foregroundColor(FRTheme.textPrimary)
                        .lineLimit(1)
                    HStack(spacing: 10) {
                        Text("\(filteredGames.count) / \(allGames.count) game")
                            .foregroundColor(accent)
                            .fontWeight(.bold)
                        if let padName = inputManager.primaryPadSummary {
                            Text("· 🎮 Đã nối: \(padName)")
                                .foregroundColor(FRTheme.green)
                        } else if CoreCatalog.needsGamepad(system.id) {
                            Text("· 🎮 Cần tay cầm Bluetooth")
                                .foregroundColor(FRTheme.amber)
                        } else {
                            Text("· Chơi được bằng Tay cầm hoặc Siri Remote")
                                .foregroundColor(FRTheme.green)
                        }
                    }
                    .font(.system(size: 18))
                }

                Spacer()

                TextField("Lọc tên game…", text: $filterText)
                    .frame(width: 320)

                Button {
                    onlyPlayed.toggle()
                } label: {
                    Text(onlyPlayed ? "★ Đã chơi" : "Đã chơi")
                }
                .buttonStyle(ArcadeChipButtonStyle(isSelected: onlyPlayed, activeColor: FRTheme.cyan))
            }
            .padding(.horizontal, 48)
            .padding(.top, 28)

            // Quick A-Z letter bar
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Button("Tất cả") {
                        selectedLetter = nil
                    }
                    .buttonStyle(ArcadeChipButtonStyle(isSelected: selectedLetter == nil, activeColor: accent))

                    ForEach(letters, id: \.self) { ch in
                        Button(ch) {
                            selectedLetter = (selectedLetter == ch) ? nil : ch
                        }
                        .buttonStyle(ArcadeChipButtonStyle(isSelected: selectedLetter == ch, activeColor: accent))
                    }
                }
                .padding(.horizontal, 48)
                .padding(.vertical, 6)
            }

            // Content
            if isLoading {
                VStack(spacing: 16) {
                    Spacer()
                    ProgressView()
                    Text("Đang tải danh sách \(system.name) từ NAS…")
                        .font(.system(size: 22))
                        .foregroundColor(FRTheme.textMuted)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else if let errorMsg {
                VStack(spacing: 16) {
                    Spacer()
                    Text("Không tải được danh sách: \(errorMsg)")
                        .font(.system(size: 22))
                        .foregroundColor(FRTheme.danger)
                    Button("Thử lại") { Task { await loadGames() } }
                        .buttonStyle(ArcadePrimaryButtonStyle())
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else if filteredGames.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 46))
                        .foregroundColor(FRTheme.textDim)
                    Text("Không tìm thấy game phù hợp")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundColor(FRTheme.textMuted)
                    if selectedLetter != nil || !filterText.isEmpty || onlyPlayed {
                        Button("Xoá bộ lọc") {
                            selectedLetter = nil
                            filterText = ""
                            onlyPlayed = false
                        }
                        .buttonStyle(ArcadeGlassButtonStyle())
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVGrid(columns: gridColumns, spacing: 26) {
                        ForEach(filteredGames) { game in
                            let thumbURL = game.hasThumb ? RetroAPIClient.shared.thumbURL(sys: system.id, key: game.key) : nil
                            let subParts = [game.year, game.region, game.played != nil ? "đã chơi" : nil].compactMap { $0 }.filter { !$0.isEmpty }
                            let badge: String? = (game.discs ?? 0) > 1
                                ? "\(game.discs!) đĩa"
                                : ((game.variants ?? 0) > 1 ? "\(game.variants!) bản" : nil)

                            RetroGameCard(
                                title: game.title,
                                subtitle: subParts.joined(separator: " · "),
                                imageURL: thumbURL,
                                badgeText: badge,
                                badgeColor: accent,
                                width: 258,
                                imageHeight: 192,
                                sysAccent: accent
                            ) {
                                let thumbRel = game.hasThumb ? "thumb/\(system.id)/\(URLQueryEncoder.encode(game.key))" : nil
                                appState.openGameDetail(sys: system.id, idParam: game.idParam, title: game.title, thumb: thumbRel, game: game)
                            }
                        }
                    }
                    .padding(.horizontal, 48)
                    .padding(.top, 14)
                    .padding(.bottom, 72)
                }
            }
        }
        .onExitCommand {
            onBack()
        }
        .task(id: system.id) {
            await loadGames()
        }
    }

    private func loadGames() async {
        isLoading = true
        errorMsg = nil
        do {
            allGames = try await RetroAPIClient.shared.fetchGames(sys: system.id)
        } catch {
            errorMsg = error.localizedDescription
        }
        isLoading = false
    }

    private static func bucketLetter(for title: String) -> String {
        guard let ch = title.trimmingCharacters(in: .whitespaces).first else { return "#" }
        let up = String(ch).uppercased()
        if let scalar = up.unicodeScalars.first, scalar.value >= 65 && scalar.value <= 90 {
            return up
        }
        return "#"
    }
}
