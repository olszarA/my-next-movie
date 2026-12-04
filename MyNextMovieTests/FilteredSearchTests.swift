import Foundation
import Testing

@testable import MyNextMovie

private let keanuReevesId = 6384
private let sandraBullockId = 18277
private let heistKeywordId = 10051

/// `/discover/movie` and `/search/movie` answer with a page of movies.
private struct TestMoviePage: Encodable {
    let results: [Movie]
}

/// Pretends to be TMDB: remembers every request and answers with JSON made here.
/// A class, so the closure and the test see the same fields.
@MainActor
private final class TestTMDB {
    var requests: [TMDBRequest] = []
    var personIds = ["Keanu Reeves": keanuReevesId, "Sandra Bullock": sandraBullockId]
    var keywordIds = ["heist": heistKeywordId]
    var foundMovies = testMovies
    /// Above 0, every name lookup waits until this many lookups have started,
    /// so lookups sent one after another never finish.
    var lookupsToWaitFor = 0
    private var waitingLookups: [CheckedContinuation<Void, Never>] = []

    func fetch(_ request: TMDBRequest) async throws -> Data {
        requests.append(request)
        let name = parameterValue(request, tmdbParameterQuery)
        if request.path == tmdbPathSearchPeople {
            await waitForOtherLookups()
            return idPageJSON(personIds[name])
        }
        if request.path == tmdbPathSearchKeywords {
            await waitForOtherLookups()
            return idPageJSON(keywordIds[name])
        }
        return try moviePageJSON(foundMovies)
    }

    var discoverRequests: [TMDBRequest] {
        var found: [TMDBRequest] = []
        for request in requests {
            if request.path == tmdbPathDiscoverMovies {
                found.append(request)
            }
        }
        return found
    }

    private func waitForOtherLookups() async {
        if lookupsToWaitFor == 0 {
            return
        }
        await withCheckedContinuation { continuation in
            waitingLookups.append(continuation)
            if waitingLookups.count == lookupsToWaitFor {
                resumeWaitingLookups()
            }
        }
    }

    private func resumeWaitingLookups() {
        for waitingLookup in waitingLookups {
            waitingLookup.resume()
        }
        waitingLookups = []
    }
}

/// `{"results": [{"id": 6384}]}`, or no results for an unknown name.
private func idPageJSON(_ id: Int?) -> Data {
    guard let id else {
        return Data("{\"results\": []}".utf8)
    }
    return Data("{\"results\": [{\"id\": \(id)}]}".utf8)
}

private func moviePageJSON(_ movies: [Movie]) throws -> Data {
    let encoder = JSONEncoder()
    encoder.keyEncodingStrategy = .convertToSnakeCase
    return try encoder.encode(TestMoviePage(results: movies))
}

@MainActor
private func searchWithTestTMDB(_ filters: MovieFilters, _ testTMDB: TestTMDB) async throws
    -> [Movie]
{
    return try await searchMoviesByFilters(filters) { request in
        try await testTMDB.fetch(request)
    }
}

@MainActor
struct FilteredSearchTests {
    @Test func namesBecomeIdsInOneDiscoverRequest() async throws {
        let testTMDB = TestTMDB()
        let filters = makeFilters(
            genreIds: [genreIdComedy], people: ["Keanu Reeves"], keywords: ["heist"])

        let movies = try await searchWithTestTMDB(filters, testTMDB)

        #expect(movies == testMovies)
        #expect(testTMDB.requests.count == 3)
        let discover = try #require(testTMDB.discoverRequests.first)
        #expect(testTMDB.discoverRequests.count == 1)
        #expect(parameterValue(discover, tmdbParameterWithGenres) == "35")
        #expect(parameterValue(discover, tmdbParameterWithPeople) == "6384")
        #expect(parameterValue(discover, tmdbParameterWithKeywords) == "10051")
    }

    @Test(.timeLimit(.minutes(1)))
    func looksUpEveryNameAtOnce() async throws {
        let testTMDB = TestTMDB()
        testTMDB.lookupsToWaitFor = 3
        let filters = makeFilters(people: ["Keanu Reeves", "Sandra Bullock"], keywords: ["heist"])

        _ = try await searchWithTestTMDB(filters, testTMDB)

        let discover = try #require(testTMDB.discoverRequests.first)
        #expect(parameterValue(discover, tmdbParameterWithPeople) == "6384,18277")
    }

    @Test func unknownPersonFindsNothing() async throws {
        let testTMDB = TestTMDB()
        let filters = makeFilters(genreIds: [genreIdComedy], people: ["Keanu Reeves", "Nobody"])

        let movies = try await searchWithTestTMDB(filters, testTMDB)

        #expect(movies.isEmpty)
        #expect(testTMDB.discoverRequests.isEmpty)
    }

    @Test func onlyUnknownKeywordsFindNothing() async throws {
        let testTMDB = TestTMDB()
        let filters = makeFilters(keywords: ["no such keyword"])

        let movies = try await searchWithTestTMDB(filters, testTMDB)

        #expect(movies.isEmpty)
        #expect(testTMDB.discoverRequests.isEmpty)
    }

    @Test func unknownKeywordNextToGenreStillSearches() async throws {
        let testTMDB = TestTMDB()
        let filters = makeFilters(genreIds: [genreIdComedy], keywords: ["no such keyword"])

        let movies = try await searchWithTestTMDB(filters, testTMDB)

        #expect(movies == testMovies)
        let discover = try #require(testTMDB.discoverRequests.first)
        #expect(parameterValue(discover, tmdbParameterWithGenres) == "35")
        #expect(parameterValue(discover, tmdbParameterWithKeywords).isEmpty)
    }

    @Test func titleSearchKeepsYearsAndGenres() async throws {
        let testTMDB = TestTMDB()
        let filters = makeFilters(
            genreIds: [genreIdScienceFiction], fromYear: 1990, toYear: 1999, title: "Matrix")

        let movies = try await searchWithTestTMDB(filters, testTMDB)

        #expect(titlesOf(movies) == ["The Matrix"])
        let request = try #require(testTMDB.requests.first)
        #expect(testTMDB.requests.count == 1)
        #expect(request.path == tmdbSearchPath)
        #expect(parameterValue(request, tmdbParameterQuery) == "Matrix")
    }
}

@MainActor
struct MoviesMatchingFiltersTests {
    @Test func withoutGenresAndYearsAllMatch() {
        let filters = makeFilters(people: ["Keanu Reeves"], keywords: ["heist"])

        #expect(moviesMatchingFilters(testMovies, filters) == testMovies)
    }

    @Test func anyOfTheGenresMatches() {
        let filters = makeFilters(genreIds: [genreIdAnimation, genreIdCrime])

        let movies = moviesMatchingFilters(testMovies, filters)

        #expect(titlesOf(movies) == ["Pulp Fiction", "Spirited Away", "Knives Out"])
    }

    @Test func movieWithoutYearDoesNotMatchYears() {
        let withoutDate = Movie(
            id: 1,
            title: "No Date",
            overview: "",
            releaseDate: "",
            posterPath: nil,
            voteAverage: 0,
            genreIds: []
        )

        let movies = moviesMatchingFilters([withoutDate], makeFilters(fromYear: 1990))

        #expect(movies.isEmpty)
    }

    @Test func yearsIncludeBothEnds() {
        let filters = makeFilters(fromYear: 1994, toYear: 1999)

        let movies = moviesMatchingFilters(testMovies, filters)

        #expect(titlesOf(movies) == ["The Matrix", "Pulp Fiction", "Titanic"])
    }
}

private func titlesOf(_ movies: [Movie]) -> [String] {
    var titles: [String] = []
    for movie in movies {
        titles.append(movie.title)
    }
    return titles
}
