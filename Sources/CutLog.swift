import SwiftUI

/// Últimos cortes de vídeo, guardados en el Apple TV. No incluye la dirección de la fuente.
@MainActor
final class CutLog: ObservableObject {
    static let shared = CutLog()

    struct Entry: Codable, Identifiable, Equatable {
        var id = UUID()
        var date: Date
        var title: String
        var detail: String
        /// Se reintentó sin preguntar.
        var retried: Bool
    }

    @Published private(set) var entries: [Entry] = []
    private let defaults: UserDefaults
    private let key = "cuts"
    private let limit = 30

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        entries = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }

    func add(_ cut: PlaybackCut, title: String, retried: Bool, date: Date = Date()) {
        cut.log(retrying: retried)
        entries.insert(Entry(date: date, title: title, detail: cut.description, retried: retried), at: 0)
        entries = Array(entries.prefix(limit))
        save()
    }

    func clear() {
        entries = []
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: key) }
    }
}

struct CutsView: View {
    @ObservedObject var log = CutLog.shared

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                Text("Cortes de vídeo").font(.title2)
                if log.entries.isEmpty {
                    Text("Ninguno. Aquí se apunta cada vez que un vídeo se queda parado.").foregroundStyle(.secondary)
                } else {
                    // Los botones reciben el foco, y sin foco tvOS no deja bajar por la lista.
                    ForEach(log.entries) { entry in Button {} label: { row(entry) } }
                    Button("Borrar historial", role: .destructive) { log.clear() }
                }
            }
            .padding(.vertical, 40)
        }
        .scrollClipDisabled()
    }

    private func row(_ entry: CutLog.Entry) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 8) {
                Text(entry.title).lineLimit(1)
                Text(entry.detail).font(.caption)
                Text("\(entry.date.formatted(.dateTime.day().month().hour().minute().locale(Locale(identifier: "es")))) · "
                     + (entry.retried ? "Se reintentó solo" : "Se mostró el aviso"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.leading)
            Spacer()
        }
    }
}
