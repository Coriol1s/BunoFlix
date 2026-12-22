import SwiftUI

/// TMDB's genres. The boosted and excluded lists are kept as its numbers, as
/// the Flutter app keeps them; names typed here before are understood too.
enum BunoGenres {
    static let all: [(id: Int, name: String)] = [
        (28, "Action"),
        (12, "Adventure"),
        (16, "Animation"),
        (35, "Comedy"),
        (80, "Crime"),
        (99, "Documentary"),
        (18, "Drama"),
        (10751, "Family"),
        (14, "Fantasy"),
        (36, "History"),
        (27, "Horror"),
        (10402, "Music"),
        (9648, "Mystery"),
        (10749, "Romance"),
        (878, "Sci-Fi"),
        (53, "Thriller"),
        (10752, "War"),
        (37, "Western"),
        (10764, "Reality"),
        (10766, "Soap"),
        (10767, "Talk"),
        (10762, "Kids"),
    ]

    private static func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }

    static func ids(_ list: String) -> Set<Int> {
        var out = Set<Int>()
        for part in list.split(whereSeparator: { ",\n;".contains($0) }) {
            let word = part.trimmingCharacters(in: .whitespaces)
            if let id = Int(word) { out.insert(id); continue }
            let wanted = plain(word)
            guard wanted.count >= 3 else { continue }
            for genre in all where plain(genre.name) == wanted || genre.name.components(separatedBy: " & ").contains(where: { plain($0) == wanted }) {
                out.insert(genre.id)
            }
        }
        return out
    }

    static func text(_ ids: Set<Int>) -> String { ids.sorted().map(String.init).joined(separator: ",") }

    static func summary(boost: String, exclude: String) -> String {
        let up = ids(boost).count, down = ids(exclude).count
        if up == 0, down == 0 { return "None" }
        return [up > 0 ? "\(up) boosted" : nil, down > 0 ? "\(down) hidden" : nil].compactMap { $0 }.joined(separator: ", ")
    }
}

/// Settings > Recommendations: each genre boosted, neutral or hidden.
struct BunoGenresView: View {
    @State private var config = BunoConfig.shared

    var body: some View {
        Form {
            Section {
                ForEach(BunoGenres.all, id: \.id) { genre in
                    Picker(genre.name, selection: choice(genre.id)) {
                        Text("Neutral").tag(0)
                        Text("Boost").tag(1)
                        Text("Hide").tag(2)
                    }
                    .pickerStyle(.menu)
                }
            } footer: {
                ListFooter("Boosted genres move up in your rows. Hidden ones never appear.")
            }
            .groupedRows()
        }
        .groupedList()
        #if os(iOS)
        .listPageHeader("Genres", large: true)
        #else
        .navigationTitle("Genres")
        #endif
    }

    private func choice(_ id: Int) -> Binding<Int> {
        Binding(
            get: { BunoGenres.ids(config.boostGenres).contains(id) ? 1 : BunoGenres.ids(config.excludeGenres).contains(id) ? 2 : 0 },
            set: { value in
                var up = BunoGenres.ids(config.boostGenres), down = BunoGenres.ids(config.excludeGenres)
                up.remove(id)
                down.remove(id)
                if value == 1 { up.insert(id) }
                if value == 2 { down.insert(id) }
                config.boostGenres = BunoGenres.text(up)
                config.excludeGenres = BunoGenres.text(down)
                config.save()
            }
        )
    }
}
