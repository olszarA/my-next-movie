import Foundation
import Testing

@testable import MyNextMovie

/// The tests do not depend on the real year.
let testCurrentYear = 2026

/// The answer of the movie-filters function, as in its comment.
private let functionAnswerJSON = """
    {"genreIds": [35], "fromYear": 1990, "toYear": 1999,
     "people": ["Keanu Reeves"], "keywords": [], "title": ""}
    """

private let dailyLimitMessage = "You can ask 50 times a day. Try again tomorrow."
private let httpStatusTooManyRequests = 429

/// A shortened answer of `/3/search/person`, the best match first.
private let personSearchJSON = """
    {"page": 1, "results": [{"id": 6384, "name": "Keanu Reeves"}, {"id": 1, "name": "Other"}]}
    """

private let emptySearchJSON = """
    {"page": 1, "results": []}
    """

/// An id that is not in `genreTable`.
private let unknownGenreId = 12345

/// Filters with only the given fields, the rest empty.
@MainActor
func makeFilters(
    genreIds: [Int] = [],
    fromYear: Int = noYear,
    toYear: Int = noYear,
    people: [String] = [],
    keywords: [String] = [],
    title: String = ""
) -> MovieFilters {
    return MovieFilters(
        genreIds: genreIds,
        fromYear: fromYear,
        toYear: toYear,
        people: people,
        keywords: keywords,
        title: title
    )
}

/// The value of one parameter of the request, "" when the request does not have it.
@MainActor
func parameterValue(_ request: TMDBRequest, _ name: String) -> String {
    for parameter in request.parameters {
        if parameter.name == name {
            return parameter.value ?? ""
        }
    }
    return ""
}

@MainActor
struct MovieFiltersValidationTests {
    @Test func keepsValidFilters() {
        let filters = makeFilters(
            genreIds: [genreIdComedy],
            fromYear: 1990,
            toYear: 1999,
            people: ["Keanu Reeves"],
            keywords: ["heist"],
            title: "Speed"
        )

        #expect(validatedFilters(filters, currentYear: testCurrentYear) == filters)
    }

    @Test func dropsUnknownAndRepeatedGenres() {
        let genreIds = [genreIdComedy, unknownGenreId, genreIdComedy, genreIdAction]

        let validated = validatedFilters(
            makeFilters(genreIds: genreIds), currentYear: testCurrentYear)

        #expect(validated.genreIds == [genreIdComedy, genreIdAction])
    }

    @Test func keepsAtMostThreeOfEach() {
        let filters = makeFilters(
            genreIds: [genreIdComedy, genreIdAction, genreIdDrama, genreIdHorror],
            people: ["A", "B", "C", "D"],
            keywords: ["heist", "ghost", "time travel", "robot"]
        )

        let validated = validatedFilters(filters, currentYear: testCurrentYear)

        #expect(validated.genreIds == [genreIdComedy, genreIdAction, genreIdDrama])
        #expect(validated.people == ["A", "B", "C"])
        #expect(validated.keywords == ["heist", "ghost", "time travel"])
    }

    @Test func dropsYearsOutOfRange() {
        let latestYear = testCurrentYear + yearsAheadOfToday
        let outOfRange = makeFilters(fromYear: earliestMovieYear - 1, toYear: latestYear + 1)
        let atTheLimits = makeFilters(fromYear: earliestMovieYear, toYear: latestYear)

        let validatedOutOfRange = validatedFilters(outOfRange, currentYear: testCurrentYear)
        let validatedAtTheLimits = validatedFilters(atTheLimits, currentYear: testCurrentYear)

        #expect(validatedOutOfRange.fromYear == noYear)
        #expect(validatedOutOfRange.toYear == noYear)
        #expect(validatedAtTheLimits == atTheLimits)
    }

    @Test func swapsYearsInWrongOrder() {
        let filters = makeFilters(fromYear: 1999, toYear: 1990)

        let validated = validatedFilters(filters, currentYear: testCurrentYear)

        #expect(validated.fromYear == 1990)
        #expect(validated.toYear == 1999)
    }

    @Test func trimsAndDropsEmptyOrRepeatedNames() {
        let filters = makeFilters(
            people: ["  Keanu Reeves ", "", "keanu reeves", "   "],
            keywords: ["heist\n", "Heist"],
            title: "  Speed \n"
        )

        let validated = validatedFilters(filters, currentYear: testCurrentYear)

        #expect(validated.people == ["Keanu Reeves"])
        #expect(validated.keywords == ["heist"])
        #expect(validated.title == "Speed")
    }

    @Test func emptyFiltersHaveNoFilter() {
        #expect(!hasAnyFilter(noMovieFilters))
        #expect(hasAnyFilter(makeFilters(toYear: 1999)))
        #expect(hasAnyFilter(makeFilters(title: "Speed")))
    }

    @Test func onlyUnknownGenresLeaveNoFilter() {
        let filters = makeFilters(genreIds: [unknownGenreId])

        let validated = validatedFilters(filters, currentYear: testCurrentYear)

        #expect(!hasAnyFilter(validated))
    }
}

@MainActor
struct MovieFiltersTextTests {
    @Test func summaryListsEveryFilter() {
        let filters = makeFilters(
            genreIds: [genreIdComedy, genreIdAction],
            fromYear: 1990,
            toYear: 1999,
            people: ["Keanu Reeves"],
            keywords: ["heist"],
            title: "Speed"
        )

        #expect(
            filtersSummary(filters)
                == "Comedy \u{00B7} Action \u{00B7} 1990\u{2013}1999 \u{00B7} Keanu Reeves"
                + " \u{00B7} heist \u{00B7} \"Speed\""
        )
        #expect(filtersSummary(noMovieFilters).isEmpty)
    }

    @Test func yearRangeTextCoversEveryCase() {
        #expect(yearRangeText(fromYear: 1990, toYear: 1999) == "1990\u{2013}1999")
        #expect(yearRangeText(fromYear: 1990, toYear: noYear) == "1990 or later")
        #expect(yearRangeText(fromYear: noYear, toYear: 1999) == "up to 1999")
        #expect(yearRangeText(fromYear: noYear, toYear: noYear).isEmpty)
    }

    @Test func decodesAnswerOfTheFunction() throws {
        let filters = try JSONDecoder().decode(
            MovieFilters.self, from: Data(functionAnswerJSON.utf8))

        let expected = makeFilters(
            genreIds: [genreIdComedy], fromYear: 1990, toYear: 1999, people: ["Keanu Reeves"])
        #expect(filters == expected)
    }

    @Test func errorAnswerShowsItsMessage() {
        let answer = Data("{\"message\": \"\(dailyLimitMessage)\"}".utf8)
        let withoutMessage = Data("Bad Gateway".utf8)

        let message = functionErrorMessage(statusCode: httpStatusTooManyRequests, data: answer)
        let fallback = functionErrorMessage(statusCode: 502, data: withoutMessage)

        #expect(message == dailyLimitMessage)
        #expect(fallback.contains("502"))
    }
}

@MainActor
struct DiscoverRequestTests {
    @Test func withoutFiltersHasNoParameters() {
        let request = tmdbDiscoverRequest(noMovieFilters, personIds: [], keywordIds: [])

        #expect(request == TMDBRequest(path: tmdbPathDiscoverMovies, parameters: []))
    }

    @Test func anyGenreAndKeywordButEveryPerson() {
        let filters = makeFilters(genreIds: [genreIdComedy, genreIdAction])

        let request = tmdbDiscoverRequest(
            filters, personIds: [6384, 18277], keywordIds: [10051, 9748])

        #expect(parameterValue(request, tmdbParameterWithGenres) == "35|28")
        #expect(parameterValue(request, tmdbParameterWithPeople) == "6384,18277")
        #expect(parameterValue(request, tmdbParameterWithKeywords) == "10051|9748")
    }

    @Test func yearsCoverWholeYears() {
        let filters = makeFilters(fromYear: 1990, toYear: 1999)

        let request = tmdbDiscoverRequest(filters, personIds: [], keywordIds: [])

        #expect(parameterValue(request, tmdbParameterReleasedFrom) == "1990-01-01")
        #expect(parameterValue(request, tmdbParameterReleasedUntil) == "1999-12-31")
    }

    @Test func nameSearchSendsTheName() {
        let request = tmdbNameSearchRequest(path: tmdbPathSearchPeople, name: "Keanu Reeves")

        let nameParameter = URLQueryItem(name: tmdbParameterQuery, value: "Keanu Reeves")
        #expect(request == TMDBRequest(path: "/3/search/person", parameters: [nameParameter]))
    }

    @Test func firstIdIsTheBestMatch() throws {
        #expect(try decodeFirstTMDBId(Data(personSearchJSON.utf8)) == 6384)
        #expect(try decodeFirstTMDBId(Data(emptySearchJSON.utf8)) == noTMDBId)
    }
}
