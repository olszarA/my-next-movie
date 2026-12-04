import Foundation
import SwiftData

// TMDB REST API. See https://developer.themoviedb.org/reference/intro/getting-started

private let tmdbScheme = "https"
private let tmdbHost = "api.themoviedb.org"

let tmdbPopularPath = "/3/movie/popular"
let tmdbSearchPath = "/3/search/movie"
let tmdbDiscoverPath = "/3/discover/movie"
let tmdbMovieDetailsPathPrefix = "/3/movie/"

let tmdbParameterAPIKey = "api_key"
let tmdbParameterQuery = "query"
let tmdbParameterWithGenres = "with_genres"
let tmdbParameterAppendToResponse = "append_to_response"

/// Parts of the details answer that TMDB sends in the same request.
let tmdbDetailsAppendedParts = "credits,videos,release_dates,watch/providers,recommendations"

/// Keys of the cached answers: the popular list, and the details as "movie/603".
let popularMoviesCacheKey = "popular"
let movieDetailsCacheKeyPrefix = "movie/"

let httpStatusOK = 200
let httpStatusUnauthorized = 401

private let missingTMDBAPIKeyMessage = "Missing TMDB API key. Add it to Config/Secrets.xcconfig."
private let rejectedTMDBAPIKeyMessage =
    "TMDB did not accept the API key. Check it in Config/Secrets.xcconfig."
private let invalidTMDBAddressMessage = "Could not build the TMDB address."

/// One page of a TMDB movie list.
nonisolated struct TMDBMoviePage: Decodable {
    let results: [Movie]
}

/// An error with a message that the screen shows as it is.
nonisolated struct TMDBError: LocalizedError {
    let message: String

    var errorDescription: String? {
        return message
    }
}

// MARK: - Addresses

/// TMDB address with `api_key` as the first parameter, then `parameters`.
func tmdbURL(path: String, parameters: [URLQueryItem], apiKey: String) -> URL? {
    var components = URLComponents()
    components.scheme = tmdbScheme
    components.host = tmdbHost
    components.path = path
    let apiKeyParameter = URLQueryItem(name: tmdbParameterAPIKey, value: apiKey)
    components.queryItems = [apiKeyParameter] + parameters
    return components.url
}

func tmdbPopularURL(apiKey: String) -> URL? {
    return tmdbURL(path: tmdbPopularPath, parameters: [], apiKey: apiKey)
}

/// With text `/search/movie` with `query`. Without text `/discover/movie` with `with_genres`.
func tmdbSearchURL(query: String, genreId: Int, apiKey: String) -> URL? {
    let trimmedQuery = query.trimmingCharacters(in: .whitespaces)
    if trimmedQuery.isEmpty {
        var genreParameters: [URLQueryItem] = []
        if genreId != noGenreId {
            let genreValue = String(genreId)
            genreParameters.append(URLQueryItem(name: tmdbParameterWithGenres, value: genreValue))
        }
        return tmdbURL(path: tmdbDiscoverPath, parameters: genreParameters, apiKey: apiKey)
    }
    let queryParameter = URLQueryItem(name: tmdbParameterQuery, value: trimmedQuery)
    return tmdbURL(path: tmdbSearchPath, parameters: [queryParameter], apiKey: apiKey)
}

/// Details of one movie with every part from `tmdbDetailsAppendedParts`.
func tmdbMovieDetailsURL(movieId: Int, apiKey: String) -> URL? {
    let appendParameter = URLQueryItem(
        name: tmdbParameterAppendToResponse,
        value: tmdbDetailsAppendedParts
    )
    let path = tmdbMovieDetailsPathPrefix + String(movieId)
    return tmdbURL(path: path, parameters: [appendParameter], apiKey: apiKey)
}

// MARK: - Answers

func decodeTMDBMovies(_ data: Data) throws -> [Movie] {
    let moviePage = try makeTMDBDecoder().decode(TMDBMoviePage.self, from: data)
    return moviePage.results
}

func decodeTMDBMovieDetails(_ data: Data) throws -> MovieDetails {
    return try makeTMDBDecoder().decode(MovieDetails.self, from: data)
}

/// TMDB JSON keys are snake_case, Swift fields camelCase.
private func makeTMDBDecoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return decoder
}

/// `URLSession` does not throw for 401 or 404, so the status is checked here.
func checkTMDBResponse(_ response: URLResponse) throws {
    let httpResponse = response as? HTTPURLResponse
    let statusCode = httpResponse?.statusCode ?? httpStatusOK
    if statusCode == httpStatusUnauthorized {
        throw TMDBError(message: rejectedTMDBAPIKeyMessage)
    }
    if statusCode != httpStatusOK {
        throw TMDBError(message: "TMDB answered with HTTP status \(statusCode).")
    }
}

// MARK: - Requests

/// Has the type `MovieLoader`.
func fetchPopularMovies() async throws -> [Movie] {
    let apiKey = try requireTMDBAPIKey()
    let data = try await fetchTMDBData(tmdbPopularURL(apiKey: apiKey))
    return try decodeTMDBMovies(data)
}

/// Has the type `MovieSearch`. `/search/movie` cannot filter by genre,
/// so the found movies are filtered here.
func searchTMDBMovies(query: String, genreId: Int) async throws -> [Movie] {
    let apiKey = try requireTMDBAPIKey()
    let trimmedQuery = query.trimmingCharacters(in: .whitespaces)
    let searchAddress = tmdbSearchURL(query: trimmedQuery, genreId: genreId, apiKey: apiKey)
    let data = try await fetchTMDBData(searchAddress)
    let foundMovies = try decodeTMDBMovies(data)
    return filterMovies(foundMovies, query: "", genreId: genreId)
}

/// Has the type `MovieDetailsLoader`.
func fetchMovieDetails(movieId: Int) async throws -> MovieDetails {
    let apiKey = try requireTMDBAPIKey()
    let data = try await fetchTMDBData(tmdbMovieDetailsURL(movieId: movieId, apiKey: apiKey))
    return try decodeTMDBMovieDetails(data)
}

/// Like `fetchPopularMovies`, but shows the last answer when the request fails.
func loadPopularMovies(cache: ModelContext) async throws -> [Movie] {
    let data = try await fetchWithCacheFallback(cache, key: popularMoviesCacheKey) {
        let apiKey = try requireTMDBAPIKey()
        return try await fetchTMDBData(tmdbPopularURL(apiKey: apiKey))
    }
    return try decodeTMDBMovies(data)
}

/// Like `fetchMovieDetails`, but shows the last answer when the request fails.
func loadTMDBMovieDetails(movieId: Int, cache: ModelContext) async throws -> MovieDetails {
    let cacheKey = movieDetailsCacheKeyPrefix + String(movieId)
    let data = try await fetchWithCacheFallback(cache, key: cacheKey) {
        let apiKey = try requireTMDBAPIKey()
        return try await fetchTMDBData(tmdbMovieDetailsURL(movieId: movieId, apiKey: apiKey))
    }
    return try decodeTMDBMovieDetails(data)
}

private func requireTMDBAPIKey() throws -> String {
    let apiKey = tmdbAPIKey()
    if apiKey.isEmpty {
        throw TMDBError(message: missingTMDBAPIKeyMessage)
    }
    return apiKey
}

/// Sends the request, checks the status and returns the JSON. Every request goes through here.
private func fetchTMDBData(_ address: URL?) async throws -> Data {
    guard let address else {
        throw TMDBError(message: invalidTMDBAddressMessage)
    }
    let (data, response) = try await URLSession.shared.data(from: address)
    try checkTMDBResponse(response)
    return data
}

// MARK: - Search by filters

let tmdbPathDiscoverMovies = "/3/discover/movie"
let tmdbPathSearchPeople = "/3/search/person"
let tmdbPathSearchKeywords = "/3/search/keyword"

/// Returned by `decodeFirstTMDBId` when TMDB found nothing.
let noTMDBId = 0

let tmdbParameterWithPeople = "with_people"
let tmdbParameterWithKeywords = "with_keywords"
let tmdbParameterReleasedFrom = "primary_release_date.gte"
let tmdbParameterReleasedUntil = "primary_release_date.lte"

/// In `/discover/movie` "|" means any of the values and "," means all of them.
let tmdbAnyOfSeparator = "|"
let tmdbAllOfSeparator = ","

private let firstDayOfYear = "-01-01"
private let lastDayOfYear = "-12-31"

/// A TMDB request without the API key, so tests can check it without the network.
nonisolated struct TMDBRequest: Equatable {
    let path: String
    let parameters: [URLQueryItem]
}

/// Any function that sends a TMDB request and returns the JSON.
/// `@MainActor` makes it safe to call from many tasks at once.
typealias TMDBFetch = @MainActor (_ request: TMDBRequest) async throws -> Data

/// A page of found people or keywords. Only their ids are needed.
nonisolated struct TMDBIdPage: Decodable {
    let results: [TMDBIdResult]
}

nonisolated struct TMDBIdResult: Decodable {
    let id: Int
}

/// Has the type `TMDBFetch`.
func fetchTMDBRequest(_ request: TMDBRequest) async throws -> Data {
    let apiKey = try requireTMDBAPIKey()
    let address = tmdbURL(path: request.path, parameters: request.parameters, apiKey: apiKey)
    return try await fetchTMDBData(address)
}

/// Has the type `FilteredMovieSearch`.
func searchTMDBMoviesByFilters(_ filters: MovieFilters) async throws -> [Movie] {
    return try await searchMoviesByFilters(filters, fetch: fetchTMDBRequest)
}

/// With a title: `/search/movie`, then only the movies with the genres and years.
/// Without a title: names of people and keywords become TMDB ids, all looked up at once,
/// then one `/discover/movie` request. An unknown person or no filter left finds nothing,
/// because `/discover/movie` without filters returns the popular movies.
func searchMoviesByFilters(_ filters: MovieFilters, fetch: @escaping TMDBFetch) async throws
    -> [Movie]
{
    if !filters.title.isEmpty {
        return try await searchMoviesByTitle(filters, fetch: fetch)
    }
    async let personLookup = findTMDBIds(filters.people, path: tmdbPathSearchPeople, fetch: fetch)
    async let keywordLookup = findTMDBIds(
        filters.keywords, path: tmdbPathSearchKeywords, fetch: fetch)
    let personIds = try await personLookup
    let keywordIds = knownTMDBIds(try await keywordLookup)
    if personIds.contains(noTMDBId) {
        return []
    }
    let hasYears = filters.fromYear != noYear || filters.toYear != noYear
    let hasIds = !personIds.isEmpty || !keywordIds.isEmpty
    if filters.genreIds.isEmpty && !hasYears && !hasIds {
        return []
    }
    let request = tmdbDiscoverRequest(filters, personIds: personIds, keywordIds: keywordIds)
    let data = try await fetch(request)
    return try decodeTMDBMovies(data)
}

/// `/discover/movie`: any of the genres and keywords, every person, whole years.
func tmdbDiscoverRequest(_ filters: MovieFilters, personIds: [Int], keywordIds: [Int])
    -> TMDBRequest
{
    var parameters: [URLQueryItem] = []
    if !filters.genreIds.isEmpty {
        let genres = joinedIds(filters.genreIds, separator: tmdbAnyOfSeparator)
        parameters.append(URLQueryItem(name: tmdbParameterWithGenres, value: genres))
    }
    if filters.fromYear != noYear {
        let fromDate = String(filters.fromYear) + firstDayOfYear
        parameters.append(URLQueryItem(name: tmdbParameterReleasedFrom, value: fromDate))
    }
    if filters.toYear != noYear {
        let untilDate = String(filters.toYear) + lastDayOfYear
        parameters.append(URLQueryItem(name: tmdbParameterReleasedUntil, value: untilDate))
    }
    if !personIds.isEmpty {
        let people = joinedIds(personIds, separator: tmdbAllOfSeparator)
        parameters.append(URLQueryItem(name: tmdbParameterWithPeople, value: people))
    }
    if !keywordIds.isEmpty {
        let keywords = joinedIds(keywordIds, separator: tmdbAnyOfSeparator)
        parameters.append(URLQueryItem(name: tmdbParameterWithKeywords, value: keywords))
    }
    return TMDBRequest(path: tmdbPathDiscoverMovies, parameters: parameters)
}

/// Searches a person, a keyword or a movie title by name.
func tmdbNameSearchRequest(path: String, name: String) -> TMDBRequest {
    let queryParameter = URLQueryItem(name: tmdbParameterQuery, value: name)
    return TMDBRequest(path: path, parameters: [queryParameter])
}

/// TMDB sorts the results by how well they match, so the first one is the best.
func decodeFirstTMDBId(_ data: Data) throws -> Int {
    let idPage = try makeTMDBDecoder().decode(TMDBIdPage.self, from: data)
    return idPage.results.first?.id ?? noTMDBId
}

private func searchMoviesByTitle(_ filters: MovieFilters, fetch: TMDBFetch) async throws
    -> [Movie]
{
    let request = tmdbNameSearchRequest(path: tmdbSearchPath, name: filters.title)
    let data = try await fetch(request)
    let foundMovies = try decodeTMDBMovies(data)
    return moviesMatchingFilters(foundMovies, filters)
}

/// Looks up every name at once, in a task group. The ids keep the order of the names,
/// with `noTMDBId` for a name TMDB does not know.
private func findTMDBIds(
    _ names: [String], path: String, fetch: @escaping TMDBFetch
) async throws -> [Int] {
    let answers = try await withThrowingTaskGroup(
        of: (Int, Data).self, returning: [Int: Data].self
    ) { group in
        for position in 0..<names.count {
            let request = tmdbNameSearchRequest(path: path, name: names[position])
            group.addTask {
                return (position, try await fetch(request))
            }
        }
        var answersByPosition: [Int: Data] = [:]
        for try await (position, data) in group {
            answersByPosition[position] = data
        }
        return answersByPosition
    }
    var ids: [Int] = []
    for position in 0..<names.count {
        let data = answers[position] ?? Data()
        ids.append(try decodeFirstTMDBId(data))
    }
    return ids
}

private func knownTMDBIds(_ ids: [Int]) -> [Int] {
    var knownIds: [Int] = []
    for id in ids {
        if id != noTMDBId {
            knownIds.append(id)
        }
    }
    return knownIds
}

/// [28, 35] -> "28|35"
private func joinedIds(_ ids: [Int], separator: String) -> String {
    var idTexts: [String] = []
    for id in ids {
        idTexts.append(String(id))
    }
    return idTexts.joined(separator: separator)
}
