import Foundation
import Observation

/// The movie-filters function takes at most this many characters, counted like
/// `unicodeScalars.count`.
let maxWishLength = 200

let noFiltersReason = "The AI found no filters in that, so this is a search by title."

/// The "I'm in the mood for..." search: one sentence becomes filters, the filters find movies.
/// When the model fails or finds no filters, the sentence is searched as a plain title.
/// A class only because SwiftUI's @Observable requires one.
@Observable
final class WishSearchViewModel {
    var wish = ""
    private(set) var state = LoadState.idle
    private(set) var movies: [Movie] = []
    private(set) var errorMessage = ""
    /// The checked filters of the last search, `noMovieFilters` after a plain search.
    private(set) var filters = noMovieFilters
    /// Why the last search was a plain title search, "" when it used the filters.
    private(set) var plainSearchReason = ""

    private let parseWish: MovieWishParser
    private let searchByFilters: FilteredMovieSearch
    private let searchByText: MovieSearch
    private let currentYear: Int

    init(
        parseWish: @escaping MovieWishParser,
        searchByFilters: @escaping FilteredMovieSearch,
        searchByText: @escaping MovieSearch,
        currentYear: Int = yearOfToday()
    ) {
        self.parseWish = parseWish
        self.searchByFilters = searchByFilters
        self.searchByText = searchByText
        self.currentYear = currentYear
    }

    var isPlainSearch: Bool {
        return !plainSearchReason.isEmpty
    }

    var canSearch: Bool {
        return !trimmedWish.isEmpty && state != .loading
    }

    func search() async {
        let wishToSearch = trimmedWish
        if wishToSearch.isEmpty {
            return
        }
        state = .loading
        plainSearchReason = ""
        await readFilters(wishToSearch)
        await findMovies(wishToSearch)
    }

    private var trimmedWish: String {
        return wish.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Asks the model and checks its answer. A failure is not an error on the screen:
    /// it only turns the search into a plain one.
    private func readFilters(_ wishToSearch: String) async {
        do {
            let modelFilters = try await parseWish(wishToSearch)
            filters = validatedFilters(modelFilters, currentYear: currentYear)
        } catch {
            filters = noMovieFilters
            plainSearchReason = error.localizedDescription
            return
        }
        if !hasAnyFilter(filters) {
            plainSearchReason = noFiltersReason
        }
    }

    private func findMovies(_ wishToSearch: String) async {
        do {
            if isPlainSearch {
                movies = try await searchByText(wishToSearch, noGenreId)
            } else {
                movies = try await searchByFilters(filters)
            }
            state = .loaded
        } catch {
            errorMessage = error.localizedDescription
            state = .failed
        }
    }
}

/// The text of the search field as a wish: without spaces around, at most 200 characters.
func wishFromQuery(_ query: String) -> String {
    let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    var wishScalars = String.UnicodeScalarView()
    var scalarCount = 0
    for scalar in trimmedQuery.unicodeScalars {
        if scalarCount == maxWishLength {
            break
        }
        wishScalars.append(scalar)
        scalarCount += 1
    }
    return String(wishScalars)
}
