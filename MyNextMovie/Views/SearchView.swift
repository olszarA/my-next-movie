import SwiftData
import SwiftUI

/// How long to wait after the last keystroke before searching.
private let searchDelayAfterTyping = Duration.milliseconds(300)

private let searchInputKeySeparator = "|"
private let askingAIText = "Asking AI\u{2026}"
private let wishSummaryMaxLines = 2

struct SearchView: View {
    @State private var viewModel: SearchViewModel
    @State private var wishViewModel: WishSearchViewModel
    @State private var isShowingAIResults = false
    private let loadDetails: MovieDetailsLoader

    @Environment(\.modelContext) private var modelContext

    init(
        viewModel: SearchViewModel,
        wishViewModel: WishSearchViewModel,
        loadDetails: @escaping MovieDetailsLoader
    ) {
        _viewModel = State(initialValue: viewModel)
        _wishViewModel = State(initialValue: wishViewModel)
        self.loadDetails = loadDetails
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                genreFilter
                aiBar
                content.frame(maxHeight: .infinity)
            }
            .navigationTitle("Search")
            .searchable(text: $viewModel.query, prompt: "Title, keyword or a wish")
            .onSubmit(of: .search, askAI)
            .onChange(of: viewModel.query) {
                isShowingAIResults = false
            }
            .onChange(of: viewModel.selectedGenreId) {
                isShowingAIResults = false
            }
            .navigationDestination(for: Movie.self) { movie in
                MovieDetailView(movie: movie, loadDetails: loadDetails)
            }
            .task(id: searchInputKey(viewModel.query, viewModel.selectedGenreId)) {
                await searchAfterPause()
            }
        }
    }

    private var genreFilter: some View {
        GenreFilter(selectedGenreId: viewModel.selectedGenreId, toggleGenre: viewModel.toggleGenre)
    }

    /// While there is text: the "Ask AI" button, or after asking, a gray line
    /// with what the AI understood.
    @ViewBuilder
    private var aiBar: some View {
        if isShowingAIResults {
            WishSummaryLine(viewModel: wishViewModel)
        } else if !wishFromQuery(viewModel.query).isEmpty {
            askAIButton
        }
    }

    private var askAIButton: some View {
        Button(action: askAI) {
            Label("Ask AI", systemImage: symbolNameWish)
        }
        .buttonStyle(.bordered)
        .padding(.bottom, spacingSmall)
    }

    @ViewBuilder
    private var content: some View {
        if isShowingAIResults {
            wishResults
        } else {
            searchResults
        }
    }

    @ViewBuilder
    private var wishResults: some View {
        switch wishViewModel.state {
        case .idle, .loading:
            ProgressView()
        case .loaded:
            SearchResults(movies: wishViewModel.movies, query: wishViewModel.wish)
        case .failed:
            ErrorView(title: "Search failed", message: wishViewModel.errorMessage) {
                Task { await wishViewModel.search() }
            }
        }
    }

    @ViewBuilder
    private var searchResults: some View {
        switch viewModel.state {
        case .idle:
            SearchStartView(selectQuery: selectQuery)
        case .loading:
            ProgressView()
        case .loaded:
            SearchResults(movies: viewModel.movies, query: viewModel.query)
        case .failed:
            ErrorView(title: "Search failed", message: viewModel.errorMessage) {
                Task { await viewModel.search() }
            }
        }
    }

    /// Called by the "Ask AI" button and by the Search key, which also records the search.
    /// Recording every letter would fill the history with "m", "ma".
    private func askAI() {
        let wish = wishFromQuery(viewModel.query)  // at most 200 characters
        if wish.isEmpty {
            return
        }
        recordSearch(modelContext, query: viewModel.query, now: Date.now)
        wishViewModel.wish = wish
        isShowingAIResults = true
        Task { await wishViewModel.search() }
    }

    /// Puts a query from the history into the search field and records it again.
    private func selectQuery(_ query: String) {
        viewModel.query = query
        recordSearch(modelContext, query: query, now: Date.now)
    }

    /// Waits until the user stops typing. Every keystroke cancels the previous wait.
    private func searchAfterPause() async {
        try? await Task.sleep(for: searchDelayAfterTyping)
        if Task.isCancelled {
            return
        }
        await viewModel.search()
    }
}

/// Changes whenever the search input changes, which restarts the search task.
private func searchInputKey(_ query: String, _ selectedGenreId: Int) -> String {
    return String(selectedGenreId) + searchInputKeySeparator + query
}

/// Before searching: recent searches, or a hint when there are none.
private struct SearchStartView: View {
    let selectQuery: (String) -> Void

    @Environment(\.modelContext) private var modelContext
    @Query(sort: \SearchHistoryEntry.searchedAt, order: .reverse)
    private var searchHistory: [SearchHistoryEntry]

    @ViewBuilder
    var body: some View {
        if searchHistory.isEmpty {
            ContentUnavailableView(
                "Find a movie",
                systemImage: symbolNameSearch,
                description: Text("Search by title or keyword, or pick a genre.")
            )
        } else {
            recentSearchList
        }
    }

    private var recentSearchList: some View {
        List {
            Section {
                recentSearchRows
            } header: {
                recentSearchesHeader
            }
        }
        .listStyle(.plain)
    }

    private var recentSearchesHeader: some View {
        HStack {
            Text("Recent Searches")
            Spacer()
            Button("Clear") { clearSearchHistory(modelContext) }
        }
    }

    private var recentSearchRows: some View {
        ForEach(searchHistory) { entry in
            recentSearchRow(entry.query)
        }
    }

    private func recentSearchRow(_ query: String) -> some View {
        Button {
            selectQuery(query)
        } label: {
            Label(query, systemImage: symbolNameRecentSearch)
        }
    }
}

/// Every genre from `genreTable` as a chip in one row that scrolls sideways.
/// Tapping a chip selects its genre, tapping it again clears the selection.
private struct GenreFilter: View {
    let selectedGenreId: Int
    let toggleGenre: (Int) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            chips
        }
    }

    private var chips: some View {
        HStack(spacing: spacingSmall) {
            ForEach(genreTable) { genre in
                genreFilterChip(genre.id)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, spacingSmall)
    }

    private func genreFilterChip(_ genreId: Int) -> some View {
        Button {
            toggleGenre(genreId)
        } label: {
            GenreChip(genreId: genreId, isSelected: genreId == selectedGenreId)
        }
        .buttonStyle(.plain)
    }
}

/// What the AI understood: the filters, or why the sentence was searched as a plain title.
private struct WishSummaryLine: View {
    let viewModel: WishSearchViewModel

    var body: some View {
        Label(wishSummaryText(viewModel), systemImage: symbolNameWish)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .lineLimit(wishSummaryMaxLines)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .padding(.bottom, spacingSmall)
    }
}

/// "Asking AI…" while the model answers, then the filters or the reason of a plain search.
private func wishSummaryText(_ viewModel: WishSearchViewModel) -> String {
    if viewModel.state == .loading {
        return askingAIText
    }
    if viewModel.isPlainSearch {
        return viewModel.plainSearchReason
    }
    return filtersSummary(viewModel.filters)
}

#Preview {
    SearchView(
        viewModel: SearchViewModel(searchMovies: searchTMDBMovies),
        wishViewModel: WishSearchViewModel(
            parseWish: parseWishWithAI,
            searchByFilters: searchTMDBMoviesByFilters,
            searchByText: searchTMDBMovies
        ),
        loadDetails: fetchMovieDetails
    )
    .modelContainer(for: storedModelTypes, inMemory: true)
}
