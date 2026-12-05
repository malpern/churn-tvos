import SwiftUI

struct PlayTarget: Hashable {
    let id: String
    let title: String
}

struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @State private var movies: [LibraryItem] = []
    @State private var resume: [ResumeItem] = []
    @State private var error: String?

    var body: some View {
        List {
            if let error {
                Text(error).foregroundStyle(.red)
            }
            if !resume.isEmpty {
                Section("Continue watching") {
                    ForEach(resume) { item in
                        NavigationLink(value: PlayTarget(id: item.id, title: label(item))) {
                            Text(label(item))
                        }
                    }
                }
            }
            Section("Movies (\(movies.count))") {
                ForEach(movies) { movie in
                    NavigationLink(value: PlayTarget(id: movie.id, title: movie.name)) {
                        Text(movie.year.map { "\(movie.name) (\($0))" } ?? movie.name)
                    }
                }
            }
        }
        .navigationTitle("Signed in as \(model.userName ?? "?")")
        .navigationDestination(for: PlayTarget.self) { target in
            PlayerScreen(target: target)
        }
        .task {
            do {
                async let library = model.client.library()
                async let resumeList = model.client.resume()
                movies = try await library.items.filter { $0.type == "Movie" }
                resume = (try? await resumeList.items) ?? []
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func label(_ item: ResumeItem) -> String {
        item.episodeTitle.map { "\(item.title) · \($0)" } ?? item.title
    }
}
