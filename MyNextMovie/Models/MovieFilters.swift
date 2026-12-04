import Foundation

/// What the language model reads from one sentence. The model never names movies:
/// TMDB finds them by these filters.
nonisolated struct MovieFilters: Codable, Equatable {
    let genreIds: [Int]
    let fromYear: Int  // noYear when there is no lower limit
    let toYear: Int  // noYear when there is no upper limit
    let people: [String]
    let keywords: [String]
    let title: String
}

/// A year limit that is not set.
let noYear = 0
/// The first movies come from the 1880s.
let earliestMovieYear = 1880
/// TMDB already lists movies announced a few years ahead.
let yearsAheadOfToday = 5
/// The same limit as in the instructions of the model.
let maxFilterValues = 3

let noMovieFilters = MovieFilters(
    genreIds: [],
    fromYear: noYear,
    toYear: noYear,
    people: [],
    keywords: [],
    title: ""
)

private let yearRangeDash = "\u{2013}"
private let titleQuote = "\""

/// The current year, for the upper limit of the years.
func yearOfToday() -> Int {
    return Calendar.current.component(.year, from: Date.now)
}

// MARK: - Checking the answer of the model

/// The model can make mistakes, so its answer is checked before searching:
/// genres only from `genreTable`, years from 1880 to 5 years from now in the right order,
/// names without spaces around, without empty and repeated ones, at most 3 of each kind.
func validatedFilters(_ filters: MovieFilters, currentYear: Int) -> MovieFilters {
    let latestYear = currentYear + yearsAheadOfToday
    var fromYear = yearInRange(filters.fromYear, latestYear: latestYear)
    var toYear = yearInRange(filters.toYear, latestYear: latestYear)
    if fromYear != noYear && toYear != noYear && fromYear > toYear {
        swap(&fromYear, &toYear)
    }
    return MovieFilters(
        genreIds: knownGenreIdsOnce(filters.genreIds),
        fromYear: fromYear,
        toYear: toYear,
        people: cleanedNames(filters.people),
        keywords: cleanedNames(filters.keywords),
        title: filters.title.trimmingCharacters(in: .whitespacesAndNewlines)
    )
}

func hasAnyFilter(_ filters: MovieFilters) -> Bool {
    if !filters.genreIds.isEmpty || !filters.people.isEmpty || !filters.keywords.isEmpty {
        return true
    }
    if filters.fromYear != noYear || filters.toYear != noYear {
        return true
    }
    return !filters.title.isEmpty
}

/// `noYear` for a year before the first movies or too far ahead.
private func yearInRange(_ year: Int, latestYear: Int) -> Int {
    if year < earliestMovieYear || year > latestYear {
        return noYear
    }
    return year
}

private func knownGenreIdsOnce(_ genreIds: [Int]) -> [Int] {
    var knownIds: [Int] = []
    for genreId in genreIds {
        if knownIds.count == maxFilterValues {
            break
        }
        if positionInGenreTable(genreId) != genreNotInTable && !knownIds.contains(genreId) {
            knownIds.append(genreId)
        }
    }
    return knownIds
}

/// "keanu reeves" and "Keanu Reeves" count as the same name.
private func cleanedNames(_ names: [String]) -> [String] {
    var cleaned: [String] = []
    var lowercasedNames: [String] = []
    for name in names {
        if cleaned.count == maxFilterValues {
            break
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowercasedName = trimmedName.lowercased()
        if !trimmedName.isEmpty && !lowercasedNames.contains(lowercasedName) {
            cleaned.append(trimmedName)
            lowercasedNames.append(lowercasedName)
        }
    }
    return cleaned
}

// MARK: - Matching movies

/// Movies with any of the genres and with the release year in the range.
/// Without genres every genre matches, without years every year.
/// A movie without a known year does not match a year range.
func moviesMatchingFilters(_ movies: [Movie], _ filters: MovieFilters) -> [Movie] {
    var matchingMovies: [Movie] = []
    for movie in movies {
        if movieHasAnyGenre(movie, filters.genreIds) && movieIsInYears(movie, filters) {
            matchingMovies.append(movie)
        }
    }
    return matchingMovies
}

private func movieHasAnyGenre(_ movie: Movie, _ genreIds: [Int]) -> Bool {
    if genreIds.isEmpty {
        return true
    }
    for genreId in genreIds {
        if movie.genreIds.contains(genreId) {
            return true
        }
    }
    return false
}

private func movieIsInYears(_ movie: Movie, _ filters: MovieFilters) -> Bool {
    if filters.fromYear == noYear && filters.toYear == noYear {
        return true
    }
    let year = Int(releaseYear(movie)) ?? noYear
    if year == noYear {
        return false
    }
    if filters.fromYear != noYear && year < filters.fromYear {
        return false
    }
    if filters.toYear != noYear && year > filters.toYear {
        return false
    }
    return true
}

// MARK: - Text

/// "Comedy · 1990–1999 · Keanu Reeves · heist · "Speed"", "" without filters.
func filtersSummary(_ filters: MovieFilters) -> String {
    var parts: [String] = []
    for genreId in filters.genreIds {
        parts.append(genreName(genreId))
    }
    let years = yearRangeText(fromYear: filters.fromYear, toYear: filters.toYear)
    if !years.isEmpty {
        parts.append(years)
    }
    parts.append(contentsOf: filters.people)
    parts.append(contentsOf: filters.keywords)
    if !filters.title.isEmpty {
        parts.append(titleQuote + filters.title + titleQuote)
    }
    return parts.joined(separator: textSeparator)
}

/// "1990–1999", "1990 or later", "up to 1999", "" without years.
func yearRangeText(fromYear: Int, toYear: Int) -> String {
    if fromYear != noYear && toYear != noYear {
        return String(fromYear) + yearRangeDash + String(toYear)
    }
    if fromYear != noYear {
        return String(fromYear) + " or later"
    }
    if toYear != noYear {
        return "up to " + String(toYear)
    }
    return ""
}
