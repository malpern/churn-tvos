import ChurnAPI
import SwiftUI

/// "Did you mean Paddington?" What was typed stays until this is pressed.
struct DidYouMeanLine: View {
    let name: String
    let search: (String) -> Void

    var body: some View {
        Button { search(name) } label: {
            Text("Did you mean \(Text(verbatim: name).fontWeight(.semibold).foregroundStyle(.tint))?")
                .font(.title3)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .pointerHover()
    }
}

/// The people a search found. When it was somebody's name, what they were in
/// follows, the household's own first. Its rows run to the screen's edges.
struct PeopleFound: View {
    let people: [PersonCredit]
    let films: PersonResponse?

    var body: some View {
        if !people.isEmpty {
            ShelfRow(title: Text("People")) {
                ForEach(people) { PersonCard(person: $0) }
            }
        }
        if let films {
            if !films.library.isEmpty {
                LibraryRow(title: Text("\(films.person.name) in Your Library"), items: films.library)
            }
            TitleRow(title: Text("More from \(films.person.name)"), results: films.more.results)
        }
    }
}
