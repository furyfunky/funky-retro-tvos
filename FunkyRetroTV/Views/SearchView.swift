import SwiftUI

struct SearchView: View {
    @EnvironmentObject private var appState: AppState

    @State private var query = ""
    @State private var results: [RetroGame] = []
    @State private var isSearching = false
    @State private var errorMsg: String?
    @State private var searchTask: Task<Void, Never>?

    private let quickTags = [
        "Mario", "Pokemon", "Contra", "Metal Slug", "Street Fighter",
        "Bomberman", "Zelda", "Kirby", "Sonic", "Crash", "Final Fantasy", "Castlevania"
    ]

    private let gridColumns = [
        GridItem(.adaptive(minimum: 250, maximum: 290), spacing: 24)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Tìm game Retro")
                    .font(.system(size: 42, weight: .heavy))
                    .foregroundColor(FRTheme.textPrimary)

                HStack(spacing: 16) {
                    TextField("Nhập tên game (vd: mario, pokemon, street fighter)…", text: $query)
                        .frame(maxWidth: 680)
                        .onSubmit { triggerSearch(immediate: true) }

                    Button {
                        triggerSearch(immediate: true)
                    } label: {
                        Label("Tìm", systemImage: "magnifyingglass")
                    }
                    .buttonStyle(ArcadePrimaryButtonStyle())

                    if !query.isEmpty {
                        Button("Xoá") {
                            query = ""
                            results = []
                            errorMsg = nil
                        }
                        .buttonStyle(ArcadeGlassButtonStyle())
                    }
                }

                // Quick popular franchises
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(quickTags, id: \.self) { tag in
                            Button(tag) {
                                query = tag
                                triggerSearch(immediate: true)
                            }
                            .buttonStyle(ArcadeChipButtonStyle(isSelected: query.caseInsensitiveCompare(tag) == .orderedSame))
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
            .padding(.horizontal, 48)
            .padding(.top, 30)

            if isSearching {
                HStack(spacing: 14) {
                    ProgressView()
                    Text("Đang tìm trong toàn bộ kho NAS…")
                        .font(.system(size: 22))
                        .foregroundColor(FRTheme.textMuted)
                }
                .padding(.horizontal, 48)
                .padding(.top, 20)
                Spacer()
            } else if let errorMsg {
                Text("Lỗi tìm kiếm: \(errorMsg)")
                    .font(.system(size: 22))
                    .foregroundColor(FRTheme.danger)
                    .padding(.horizontal, 48)
                Spacer()
            } else if results.isEmpty && !query.trimmingCharacters(in: .whitespaces).isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 48))
                        .foregroundColor(FRTheme.textDim)
                    Text("Không thấy game nào khớp \"\(query)\"")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundColor(FRTheme.textMuted)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else if results.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "sparkles.tv.fill")
                        .font(.system(size: 52))
                        .foregroundColor(FRTheme.accent.opacity(0.6))
                    Text("Chọn từ khoá gợi ý hoặc nhập tên game để tìm trong \(appState.totalGamesCount.formatted()) game")
                        .font(.system(size: 22))
                        .foregroundColor(FRTheme.textMuted)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Tìm thấy \(results.count) kết quả")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundColor(FRTheme.textMuted)

                        LazyVGrid(columns: gridColumns, spacing: 26) {
                            ForEach(results) { game in
                                let sys = game.sys ?? ""
                                let short = appState.systemShort(for: sys)
                                let thumbURL = game.hasThumb ? RetroAPIClient.shared.thumbURL(sys: sys, key: game.key) : nil
                                let sub = [short, game.year, game.region].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")

                                RetroGameCard(
                                    title: game.title,
                                    subtitle: sub,
                                    imageURL: thumbURL,
                                    badgeText: short,
                                    badgeColor: Color(hex: CoreCatalog.accentHex(for: sys)),
                                    width: 258,
                                    imageHeight: 192,
                                    sysAccent: Color(hex: CoreCatalog.accentHex(for: sys))
                                ) {
                                    let thumbRel = game.hasThumb ? "thumb/\(sys)/\(URLQueryEncoder.encode(game.key))" : nil
                                    appState.openGameDetail(sys: sys, idParam: game.idParam, title: game.title, thumb: thumbRel, game: game)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 48)
                    .padding(.top, 8)
                    .padding(.bottom, 72)
                }
            }
        }
        .onChange(of: query) { _, _ in
            triggerSearch(immediate: false)
        }
    }

    private func triggerSearch(immediate: Bool) {
        searchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            if trimmed.isEmpty { results = []; errorMsg = nil }
            return
        }
        searchTask = Task {
            if !immediate {
                try? await Task.sleep(nanoseconds: 350_000_000)
                if Task.isCancelled { return }
            }
            isSearching = true
            errorMsg = nil
            do {
                let raw = try await RetroAPIClient.shared.search(query: trimmed)
                if !Task.isCancelled {
                    results = raw.filter { CoreCatalog.isPlayable(game: $0, sys: $0.sys ?? "") }
                }
            } catch {
                if !Task.isCancelled { errorMsg = error.localizedDescription }
            }
            if !Task.isCancelled { isSearching = false }
        }
    }
}
