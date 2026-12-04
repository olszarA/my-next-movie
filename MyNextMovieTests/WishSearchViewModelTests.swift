import Foundation
import Testing

@testable import MyNextMovie

private let testWish = "something light with Keanu from the 90s"

/// Pretends to be the model and TMDB. A class, so the closures and the test see the same fields.
@MainActor
private final class TestWishSearch {
    var modelFilters = makeFilters(
        genreIds: [genreIdComedy], fromYear: 1990, toYear: 1999, people: ["Keanu Reeves"])
    var isModelFailing = false
    var isMovieSearchFailing = false
    var parsedWishes: [String] = []
    var filterSearches: [MovieFilters] = []
    var textSearches: [String] = []

    func parse(_ wish: String) throws -> MovieFilters {
        parsedWishes.append(wish)
        if isModelFailing {
            throw NoConnection()
        }
        return modelFilters
    }

    func searchByFilters(_ filters: MovieFilters) throws -> [Movie] {
        filterSearches.append(filters)
        if isMovieSearchFailing {
            throw NoConnection()
        }
        return testMovies
    }

    func searchByText(_ query: String, _ genreId: Int) throws -> [Movie] {
        textSearches.append(query)
        if isMovieSearchFailing {
            throw NoConnection()
        }
        return testMovies
    }
}

@MainActor
private func makeViewModel(_ testSearch: TestWishSearch) -> WishSearchViewModel {
    let viewModel = WishSearchViewModel(
        parseWish: { wish in try testSearch.parse(wish) },
        searchByFilters: { filters in try testSearch.searchByFilters(filters) },
        searchByText: { query, genreId in try testSearch.searchByText(query, genreId) },
        currentYear: testCurrentYear
    )
    viewModel.wish = testWish
    return viewModel
}

@MainActor
struct WishSearchViewModelTests {
    @Test func searchesWithTheFiltersOfTheModel() async {
        let testSearch = TestWishSearch()
        let viewModel = makeViewModel(testSearch)

        await viewModel.search()

        #expect(testSearch.parsedWishes == [testWish])
        #expect(testSearch.filterSearches == [testSearch.modelFilters])
        #expect(testSearch.textSearches.isEmpty)
        #expect(viewModel.state == .loaded)
        #expect(viewModel.movies == testMovies)
        #expect(viewModel.filters == testSearch.modelFilters)
        #expect(!viewModel.isPlainSearch)
    }

    @Test func checksTheModelAnswerBeforeSearching() async {
        let testSearch = TestWishSearch()
        let unknownGenreId = 12345
        testSearch.modelFilters = makeFilters(
            genreIds: [unknownGenreId, genreIdComedy], fromYear: 1999, toYear: 1990)
        let viewModel = makeViewModel(testSearch)

        await viewModel.search()

        let checked = makeFilters(genreIds: [genreIdComedy], fromYear: 1990, toYear: 1999)
        #expect(testSearch.filterSearches == [checked])
    }

    @Test func fallsBackToTextSearchWhenTheModelFails() async {
        let testSearch = TestWishSearch()
        testSearch.isModelFailing = true
        let viewModel = makeViewModel(testSearch)

        await viewModel.search()

        #expect(testSearch.textSearches == [testWish])
        #expect(testSearch.filterSearches.isEmpty)
        #expect(viewModel.isPlainSearch)
        #expect(viewModel.plainSearchReason == NoConnection().localizedDescription)
        #expect(viewModel.state == .loaded)
        #expect(viewModel.movies == testMovies)
    }

    @Test func fallsBackToTextSearchWithoutFilters() async {
        let testSearch = TestWishSearch()
        testSearch.modelFilters = noMovieFilters
        let viewModel = makeViewModel(testSearch)

        await viewModel.search()

        #expect(testSearch.textSearches == [testWish])
        #expect(viewModel.plainSearchReason == noFiltersReason)
    }

    @Test func showsErrorWhenTheMovieSearchFails() async {
        let testSearch = TestWishSearch()
        testSearch.isMovieSearchFailing = true
        let viewModel = makeViewModel(testSearch)

        await viewModel.search()

        #expect(viewModel.state == .failed)
        #expect(viewModel.errorMessage == NoConnection().localizedDescription)
    }

    @Test func emptyWishDoesNothing() async {
        let testSearch = TestWishSearch()
        let viewModel = makeViewModel(testSearch)
        viewModel.wish = "  \n "

        await viewModel.search()

        #expect(!viewModel.canSearch)
        #expect(viewModel.state == .idle)
        #expect(testSearch.parsedWishes.isEmpty)
    }

    @Test func nextSearchForgetsThePlainSearchReason() async {
        let testSearch = TestWishSearch()
        testSearch.isModelFailing = true
        let viewModel = makeViewModel(testSearch)
        await viewModel.search()
        testSearch.isModelFailing = false

        await viewModel.search()

        #expect(!viewModel.isPlainSearch)
        #expect(viewModel.plainSearchReason.isEmpty)
        #expect(testSearch.filterSearches == [testSearch.modelFilters])
    }
}
