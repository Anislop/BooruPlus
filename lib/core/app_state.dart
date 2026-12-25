import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;

import 'content_policy.dart';
import 'edition.dart';
import 'models.dart';
import 'premium.dart';
import 'services.dart';
import 'shorts_profile.dart';

export 'content_policy.dart';
export 'premium.dart';
export 'shorts_profile.dart';

part 'download_queue.dart';

class AppState extends ChangeNotifier {
  AppState({
    BoardRepository? repository,
    SettingsStore? store,
    PostStore? postStore,
    AccountRepository? accounts,
    DownloadService? downloads,
    ShortsProfileStore? shortsStore,
    ContentPolicy? policy,
    PremiumService? premium,
  }) : _policy = policy ?? ContentPolicy.current,
       _premium =
           premium ??
           ((policy ?? ContentPolicy.current).restricted
               ? ManualPremium()
               : UnlockedPremium()),
       _repository = _guarded(
         repository ?? PlatformBoardRepository(),
         policy ?? ContentPolicy.current,
       ),
       _accounts = accounts ?? PlatformAccountRepository(),
       _downloads = downloads ?? DownloadService(),
       _settingsStore = store ?? LocalSettingsStore(),
       _postStore =
           postStore ??
           (store == null || store is LocalSettingsStore
               ? LocalPostStore()
               : MemoryPostStore()),
       _shortsStore =
           shortsStore ??
           (store == null || store is LocalSettingsStore
               ? LocalShortsProfileStore()
               : MemoryShortsProfileStore()) {
    _premium.addListener(_premiumChanged);
  }

  static BoardRepository _guarded(
    BoardRepository repository,
    ContentPolicy policy,
  ) => policy.restricted
      ? PolicyBoardRepository(repository, policy)
      : repository;

  /// What this edition may show; see [ContentPolicy].
  final ContentPolicy _policy;
  ContentPolicy get policy => _policy;

  /// Premium (the Play edition's purchase); always active in Full.
  final PremiumService _premium;
  PremiumService get premium => _premium;
  bool get premiumActive => _premium.active;

  /// Whether [feature] can be used now.
  bool unlocked(PremiumFeature feature) => _premium.active;

  /// Whether [board] needs Premium that is not owned.
  bool boardLocked(Board board) =>
      _policy.needsPremium(board) && !_premium.active;

  /// Whether [board] can be opened and searched now: offered by this
  /// edition, not retired, and not waiting for Premium.
  bool canOpen(Board board) =>
      !board.isRetired && _policy.offers(board) && !boardLocked(board);

  final BoardRepository _repository;
  final AccountRepository _accounts;
  final DownloadService _downloads;
  final SettingsStore _settingsStore;
  // Saves what was chosen ([_kept]) rather than the narrowed settings, so
  // a change made without Premium keeps the Premium choices on disk.
  late final SettingsStore _store = _KeptSettingsStore(_settingsStore, _kept);
  final PostStore _postStore;
  final ShortsProfileStore _shortsStore;
  final ShortsProfile _shortsProfile = ShortsProfile();
  bool _shortsSaving = false, _shortsDirty = false;
  late AppSettings _settingsValue = _enforced(const AppSettings());
  // As chosen, before the rules, so Premium arriving after the settings
  // loaded (or returning) brings back the choices it allows.
  AppSettings _settingsChosen = const AppSettings();
  AppSettings get _settings => _settingsValue;
  // Every settings change passes through the edition's rules, so restored
  // backups, old saved settings, and stray writes can never widen them.
  set _settings(AppSettings value) =>
      _settingsValue = _enforced(_settingsChosen = _kept(value));
  Future<void> _settingsQueue = Future<void>.value();
  Board? _board;
  List<MediaPost> _posts = const [];
  List<String> _tags = const [];
  bool _loading = false, _hasMore = true, _initialized = false;
  String? _error;
  int _generation = 0, _page = -1;
  int _autocompleteGeneration = 0;
  int? _randomSeed;
  Credentials? _credentials;
  final Map<Board, Credentials?> _credentialsByBoard = {};
  // One renewal per board at a time: concurrent requests share it, so a
  // rotated refresh token is never spent twice.
  final Map<Board, Future<Credentials?>> _sessionRenewals = {};
  // Every sign-in, sign-out, and renewal changes the session in memory at
  // once and bumps its board's generation, then queues the stored copy's
  // write behind the board's earlier ones. Storage therefore ends with the
  // latest session, and a renewal or read finishing late cannot bring back
  // one that was signed out.
  final Map<Board, int> _sessionGenerations = {};
  final Map<Board, Future<void>> _credentialQueue = {};
  // Sankaku's signed-in tag limit is not documented. It is learned from the
  // provider's tag-limit refusal; until then exclusions are not trimmed.
  // Only Sankaku Complex has sign-in, so the limit is not per board.
  int? _sankakuSignedInTagLimit;
  String? _notice;
  List<SavedPost> _favoritePosts = const [];
  // Posts opened in the viewer, newest first (Recently viewed).
  List<SavedPost> _viewed = const [];
  List<SavedPost> _hiddenPosts = const [];
  // Identity indexes keep favorite/hidden checks O(1) per tile and per
  // incoming post instead of scanning every saved post.
  Set<String> _favoriteIds = const {};
  Set<String> _hiddenIds = const {};
  // Sankaku signs media URLs with an expiry of about an hour. Saved and
  // long-open posts are looked up again by ID; fresh copies are kept by
  // identity, and attempts are throttled so a deleted post is not re-queried
  // on every rebuild.
  final Map<String, MediaPost> _refreshedMedia = {};
  // On-demand media lookups in flight, by post identity, so a viewer and
  // Shorts opening the same post share one request.
  final Map<String, Future<bool>> _mediaLookups = {};
  final Map<String, DateTime> _refreshAttempts = {};
  final Map<String, SavedPost> _refreshQueue = {};
  bool _refreshScheduled = false;
  // Realbooru lists thumbnails only. Posts read from their pages are kept
  // by identity; each in-flight read is shared.
  final Map<String, MediaPost> _resolvedMedia = {};
  final Map<String, Future<bool>> _resolving = {};
  List<DownloadRecord> _downloadRecords = const [];
  Map<String, DownloadRecord> _downloadsById = const {};
  // Downloads whose file could not be opened this session, by identity.
  final Set<String> _unreadableDownloads = {};
  // Post counts from autocomplete, per website, for the search chips.
  final Map<Board, Map<String, int>> _postCounts = {};
  // When a rate-limited feed may be retried.
  DateTime? _retryAt;
  // Recent new-post counts per saved search, so reopening the list does not
  // query every search again.
  final Map<String, (DateTime, int?)> _newPostCounts = {};

  AppSettings get settings => _settings;

  /// [value] within the edition's fixed rules and, without Premium, the
  /// free limits. A change saved without Premium saves the narrowed
  /// settings.
  AppSettings _enforced(AppSettings value) {
    var next = value;
    if (_policy.restricted) {
      next = next.copyWith(
        selectedRatings: _policy.ratings,
        safeMode: false,
        safeModeRatings: const [],
        safeModeBlurExplicit: false,
        safeModeBlurQuestionable: false,
        shortsContent: ShortsContent.safeOnly,
        checkUpdates: false,
      );
    }
    if (!_premium.active) {
      final quality = next.videoQuality;
      next = next.copyWith(
        noShare: false,
        classicDrawer: false,
        theme: next.theme == ThemeChoice.amoled
            ? ThemeChoice.standard
            : next.theme,
        downloadConcurrency: min(
          next.downloadConcurrency,
          FreeLimits.downloadConcurrency,
        ),
        videoQuality: quality <= 0 || quality > FreeLimits.videoQuality
            ? FreeLimits.videoQuality
            : quality,
        boardOrder: const AppSettings().boardOrder,
      );
    }
    return next;
  }

  /// [next] (built from the narrowed [settings]) with the Premium choices
  /// it did not change taken from [_settingsChosen]. Without Premium a
  /// free-limited field still at its narrowed value was not chosen.
  AppSettings _kept(AppSettings next) {
    if (_premium.active) return next;
    final shown = _settingsValue, chosen = _settingsChosen;
    T keep<T>(T Function(AppSettings) field) =>
        field(next) == field(shown) ? field(chosen) : field(next);
    return next.copyWith(
      noShare: keep((s) => s.noShare),
      classicDrawer: keep((s) => s.classicDrawer),
      theme: keep((s) => s.theme),
      downloadConcurrency: keep((s) => s.downloadConcurrency),
      videoQuality: keep((s) => s.videoQuality),
      boardOrder: listEquals(next.boardOrder, shown.boardOrder)
          ? chosen.boardOrder
          : next.boardOrder,
    );
  }

  void _premiumChanged() {
    _settings = _settingsChosen;
    downloads._pump();
    final current = _board;
    if (current != null && !canOpen(current)) {
      final fallback = _settings.visibleBoards.where(canOpen).firstOrNull;
      if (fallback != null) unawaited(chooseBoard(fallback));
    }
    notifyListeners();
  }

  /// Posts the local filters left out of the current feed, by reason, for
  /// the feed's "hidden by your filters" note.
  Map<FilterReason, int> get filteredCounts => _filtered;
  Map<FilterReason, int> _filtered = const {};

  /// A recent problem reaching [board] (within the last 30 minutes), for
  /// the website list's status badges. Cleared by its next successful load.
  BoardIssue? boardIssue(Board board) {
    final (issue, at) = _boardIssues[board] ?? (null, null);
    if (issue == null || at == null) return null;
    if (DateTime.now().difference(at) > const Duration(minutes: 30)) {
      _boardIssues.remove(board);
      return null;
    }
    return issue;
  }

  final Map<Board, (BoardIssue, DateTime)> _boardIssues = {};

  /// The Download Manager's queue of downloads waiting, running, paused,
  /// or failed.
  late final DownloadQueue downloads = DownloadQueue._(this);
  Board? get board => _board;
  // _posts is always replaced, never mutated in place, so a view is a
  // stable snapshot without copying the whole feed on every access.
  List<MediaPost> get posts => UnmodifiableListView(_posts);
  List<String> get tags => List.unmodifiable(_tags);
  bool get loading => _loading;
  String? get error => _error;

  /// A one-time message for the user, such as an expired sign-in. Reading it
  /// clears it.
  String? takeNotice() {
    final notice = _notice;
    _notice = null;
    return notice;
  }

  bool get hasMore => _hasMore;
  bool get initialized => _initialized;

  /// The bookmarked searches of the current website, or the shared ones
  /// when [AppSettings.globalSavedQueries] is on.
  List<List<String>> get savedQueries =>
      List.unmodifiable(_settings.savedQueriesFor(_board));
  List<List<String>> get recentSearches =>
      List.unmodifiable(_settings.recentSearches);

  /// The website [query] last ran on in the feed, when it was recorded.
  Board? recentSearchBoard(List<String> query) =>
      _settings.recentSearchBoards[AppSettings.recentSearchKey(query)];

  /// Recent searches made in Search all sites, newest first.
  List<List<String>> get multiSearchHistory =>
      List.unmodifiable(_settings.multiSearchHistory);
  List<Rating> get selectedRatings =>
      List.unmodifiable(_settings.selectedRatings);
  Map<String, int> get searchedTagCounts =>
      Map.unmodifiable(_settings.searchedTagCounts);
  Map<String, int> get browsedTagCounts =>
      Map.unmodifiable(_settings.browsedTagCounts);
  List<String> get topSearchedTags => _topTags(_settings.searchedTagCounts);
  List<String> get topBrowsedTags => _topTags(_settings.browsedTagCounts);
  List<SavedPost> get favoritePosts => List.unmodifiable(
    _policy.restricted
        ? _favoritePosts.where(_policy.allowsSaved)
        : _favoritePosts,
  );
  List<SavedPost> get hiddenPosts => List.unmodifiable(
    _policy.restricted ? _hiddenPosts.where(_policy.allowsSaved) : _hiddenPosts,
  );
  bool isFavorite(MediaPost post, {Board? board}) =>
      _savedIn(_favoriteIds, post, board);
  bool isHidden(MediaPost post, {Board? board}) =>
      _savedIn(_hiddenIds, post, board);

  /// Posts opened in the viewer, newest first, at most
  /// [AppSettings.recentlyViewedLimit]. Hidden posts are left out.
  List<SavedPost> get recentlyViewed => List.unmodifiable(
    _viewed
        .where(
          (saved) =>
              (!_policy.restricted || _policy.allowsSaved(saved)) &&
              !isHidden(saved.post, board: saved.board),
        )
        .take(_settings.recentlyViewedLimit),
  );

  /// Puts [post] at the top of Recently viewed. Nothing is kept in
  /// incognito. The returned future completes once the list is saved.
  Future<void> recordViewed(MediaPost post, {Board? board}) {
    board ??= _board;
    if (board == null || _settings.incognito) return Future<void>.value();
    final saved = SavedPost(board: board, post: post).sanitized();
    if (_policy.restricted && !_policy.allowsSaved(saved)) {
      return Future<void>.value();
    }
    final same = _same(post, board);
    _viewed = List.unmodifiable(
      [
        saved,
        ..._viewed.where((other) => !same(other)),
      ].take(_settings.recentlyViewedLimit),
    );
    notifyListeners();
    return _writeViewed();
  }

  Future<void> removeRecentlyViewed(Iterable<SavedPost> posts) {
    final keys = {for (final saved in posts) saved.identity};
    final next = _viewed.where((saved) => !keys.contains(saved.identity));
    if (next.length == _viewed.length) return Future<void>.value();
    _viewed = List.unmodifiable(next);
    notifyListeners();
    return _writeViewed();
  }

  Future<void> clearRecentlyViewed() {
    if (_viewed.isEmpty) return Future<void>.value();
    _viewed = const [];
    notifyListeners();
    return _writeViewed();
  }

  // Recently viewed is saved one write at a time; changes made during a
  // write are saved together once it finishes.
  Future<void>? _viewedSaving;
  bool _viewedChanged = false;

  Future<void> _writeViewed() {
    _viewedChanged = true;
    return _viewedSaving ??= _saveViewed();
  }

  Future<void> _saveViewed() async {
    try {
      while (_viewedChanged) {
        _viewedChanged = false;
        try {
          await _postStore.saveViewed(_viewed);
        } catch (_) {
          // Recently viewed is a convenience; a failed write is not retried.
        }
      }
    } finally {
      _viewedSaving = null;
    }
  }

  /// Whether [post] is among [ids], including by its pre-ID identity.
  bool _savedIn(Set<String> ids, MediaPost post, Board? board) {
    final saved = SavedPost(
      board: board ?? _board ?? Board.safebooru,
      post: post,
    );
    if (ids.contains(saved.identity)) return true;
    final legacy = saved.legacyIdentity;
    return legacy != null && ids.contains(legacy);
  }

  /// Saved posts that are [post], including by its pre-ID identity.
  bool Function(SavedPost) _same(MediaPost post, Board? board) {
    final saved = SavedPost(
      board: board ?? _board ?? Board.safebooru,
      post: post,
    );
    final keys = {saved.identity, ?saved.legacyIdentity};
    return (value) => keys.contains(value.identity);
  }

  /// Download history, newest last.
  List<DownloadRecord> get downloadHistory => List.unmodifiable(
    _policy.restricted
        ? _downloadRecords.where((record) => _policy.allowsSaved(record.saved))
        : _downloadRecords,
  );
  bool isDownloaded(MediaPost post, {Board? board}) =>
      _downloadsById.containsKey(_identity(post, board));

  /// The content URI [post]'s original was downloaded to, for showing it
  /// without loading it again; null when it is not in the download history
  /// or [forgetDownloadedFile] was called for it. The file may have been
  /// moved or deleted since, so callers load the post online when it does
  /// not open.
  String? downloadedFile(MediaPost post, {Board? board}) =>
      _readableDownload(_identity(post, board))?.location;

  DownloadRecord? _readableDownload(String identity) {
    final record = _downloadsById[identity];
    return record == null ||
            record.location.isEmpty ||
            _unreadableDownloads.contains(identity)
        ? null
        : record;
  }

  /// Stops offering [post]'s downloaded file after it failed to open, until
  /// the next launch or download. Its history entry stays.
  void forgetDownloadedFile(MediaPost post, {Board? board}) =>
      _unreadableDownloads.add(_identity(post, board));

  /// When the rate-limited feed can be retried, while its error shows.
  DateTime? get retryAt => _error == null ? null : _retryAt;

  /// The post count autocomplete last reported for [tag] on [board], or on
  /// this website.
  int? postCountFor(String tag, {Board? board}) {
    board ??= _board;
    if (board == null) return null;
    return _postCounts[board]?[_normalize(tag)];
  }

  SavedPost displayReady(SavedPost post) {
    final authorized = post.authorized(_credentialsByBoard[post.board]);
    if (_needsMedia(authorized)) {
      // A downloaded post was read when it was saved, so it needs no lookup.
      final read =
          _resolvedMedia[authorized.identity] ??
          _readableDownload(authorized.identity)?.saved.post;
      if (read == null) return authorized;
      return SavedPost(
        board: authorized.board,
        post: read.previewUrl.isEmpty
            ? read.withUrls(
                url: read.url,
                previewUrl: authorized.post.previewUrl,
              )
            : read,
      );
    }
    if (!authorized.board.isSankakuFamily || !authorized.post.hasId) {
      return authorized;
    }
    final fresh = _refreshedMedia[authorized.identity];
    if (fresh != null && !_mediaExpired(fresh)) {
      return SavedPost(
        board: authorized.board,
        post: authorized.post.withUrls(
          url: fresh.url,
          previewUrl: fresh.previewUrl,
        ),
      );
    }
    if (_mediaExpired(authorized.post)) _queueMediaRefresh(authorized);
    return authorized;
  }

  MediaPost authorizedPost(MediaPost post, {Board? board}) =>
      displayReady(_saved(post, board)).post;

  /// [post] with media URLs that are still valid for display. Only boards
  /// with expiring media URLs or thumbnail-only listings are rewritten;
  /// other posts pass through.
  MediaPost displayPost(MediaPost post, {required Board board}) =>
      board.isSankakuFamily || board.listsThumbnailsOnly
      ? displayReady(SavedPost(board: board, post: post)).post
      : post;

  /// Whether [saved] still has only its listing's thumbnail as media.
  static bool _needsMedia(SavedPost saved) =>
      saved.board.listsThumbnailsOnly &&
      saved.post.hasId &&
      saved.post.url == saved.post.previewUrl;

  /// Reads [post]'s file, size, and typed tags from its page on boards
  /// that list thumbnails only (Realbooru); [displayReady] then returns
  /// them. Completes with whether anything new arrived. Failures are not
  /// remembered, so the next call tries again.
  Future<bool> resolveMedia(MediaPost post, {required Board board}) {
    final saved = SavedPost(board: board, post: post);
    final key = saved.identity;
    if (!_needsMedia(saved) || _resolvedMedia.containsKey(key)) {
      return Future.value(false);
    }
    final pending = _resolving[key];
    if (pending != null) return pending;
    final read = _readMedia(post, board, key);
    _resolving[key] = read;
    unawaited(read.whenComplete(() => _resolving.remove(key)));
    return read;
  }

  Future<bool> _readMedia(MediaPost post, Board board, String key) async {
    try {
      final raw = await _repository.fetch(
        board: board,
        tags: ['id:${post.displayId}'],
        limit: 1,
        page: 0,
        random: false,
      );
      for (final read in raw.map(MediaPost.fromMap)) {
        if (SavedPost(board: board, post: read).identity != key ||
            read.url.isEmpty ||
            read.url == read.previewUrl) {
          continue;
        }
        _resolvedMedia.remove(key);
        _resolvedMedia[key] = read;
        while (_resolvedMedia.length > 500) {
          _resolvedMedia.remove(_resolvedMedia.keys.first);
        }
        notifyListeners();
        return true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<void> toggleFavorite(MediaPost post, {Board? board}) async {
    if (isFavorite(post, board: board)) {
      await unfavoritePost(post, board: board);
    } else {
      await favoritePost(post, board: board);
    }
  }

  Future<void> favoritePost(MediaPost post, {Board? board}) async {
    final saved = _saved(post, board);
    if (_savedIn(_favoriteIds, post, board)) return;
    _setFavorites([..._favoritePosts, saved]);
    await _postStore.saveFavorites(_favoritePosts);
    notifyListeners();
  }

  Future<void> unfavoritePost(MediaPost post, {Board? board}) async {
    final same = _same(post, board);
    _setFavorites(
      _favoritePosts.where((value) => !same(value)).toList(growable: false),
    );
    await _postStore.saveFavorites(_favoritePosts);
    notifyListeners();
  }

  Future<void> hidePost(MediaPost post, {Board? board}) async {
    final saved = _saved(post, board);
    if (!_savedIn(_hiddenIds, post, board)) {
      _setHidden([..._hiddenPosts, saved]);
      await _postStore.saveHidden(_hiddenPosts);
    }
    if (saved.board == _board) {
      _posts = _posts
          .where((value) => _postKey(value) != _postKey(post))
          .toList();
    }
    notifyListeners();
  }

  /// Hides several posts with one write and drops the current board's
  /// from the feed.
  Future<void> hidePosts(Iterable<SavedPost> posts) async {
    final added = <SavedPost>[];
    final dropped = <String>{};
    for (final saved in posts) {
      if (!_savedIn(_hiddenIds, saved.post, saved.board) &&
          !added.any((value) => value.identity == saved.identity)) {
        added.add(_saved(saved.post, saved.board));
      }
      if (saved.board == _board) dropped.add(_postKey(saved.post));
    }
    if (added.isNotEmpty) {
      _setHidden([..._hiddenPosts, ...added]);
      await _postStore.saveHidden(_hiddenPosts);
    }
    if (dropped.isNotEmpty) {
      _posts = _posts
          .where((value) => !dropped.contains(_postKey(value)))
          .toList();
    }
    notifyListeners();
  }

  Future<void> unhidePost(MediaPost post, {Board? board}) async {
    final same = _same(post, board);
    _setHidden(
      _hiddenPosts.where((value) => !same(value)).toList(growable: false),
    );
    await _postStore.saveHidden(_hiddenPosts);
    notifyListeners();
  }

  /// Removes several favorites with one write.
  Future<void> unfavoritePosts(Iterable<SavedPost> posts) async {
    final remove = {for (final saved in posts) saved.identity};
    if (remove.isEmpty) return;
    _setFavorites(
      _favoritePosts
          .where((value) => !remove.contains(value.identity))
          .toList(growable: false),
    );
    await _postStore.saveFavorites(_favoritePosts);
    notifyListeners();
  }

  /// Unhides several posts with one write. Unhidden posts return to the
  /// feed on its next load.
  Future<void> unhidePosts(Iterable<SavedPost> posts) async {
    final remove = {for (final saved in posts) saved.identity};
    if (remove.isEmpty) return;
    _setHidden(
      _hiddenPosts
          .where((value) => !remove.contains(value.identity))
          .toList(growable: false),
    );
    await _postStore.saveHidden(_hiddenPosts);
    notifyListeners();
  }

  /// Blocks [tag] on [board], or on every website when [board] is null, and
  /// drops matching posts from the current feed without reloading it.
  Future<void> blockTag(String tag, {Board? board}) async {
    var value = _normalize(tag);
    if (value.startsWith('-')) value = value.substring(1);
    if (value.isEmpty) return;
    await _enqueueSettingsUpdate(() async {
      final next = board == null
          ? _settings.copyWith(blacklist: [..._settings.blacklist, value])
          : _settings.copyWith(
              boardBlacklists: {
                ..._settings.boardBlacklists,
                board: [...?_settings.boardBlacklists[board], value],
              },
            );
      if (next == _settings) return;
      await _store.saveSettings(next);
      _settings = next;
    });
    _posts = _posts.where(_allowed).toList(growable: false);
    notifyListeners();
  }

  /// Hides every post by [uploader] on [board] and drops them from the
  /// current feed without reloading it.
  Future<void> hideUploader(String uploader, {required Board board}) async {
    final name = _normalize(uploader);
    if (name.isEmpty) return;
    await _enqueueSettingsUpdate(() async {
      final next = _settings.copyWith(
        boardHiddenUploaders: {
          ..._settings.boardHiddenUploaders,
          board: [...?_settings.boardHiddenUploaders[board], name],
        },
      );
      if (next == _settings) return;
      await _store.saveSettings(next);
      _settings = next;
    });
    _posts = _posts.where(_allowed).toList(growable: false);
    notifyListeners();
  }

  /// Saves [post]'s original media with the file name template, records it
  /// in the download history, and favorites it when that setting is on.
  /// Returns the saved file's location; platform errors are rethrown.
  /// Use [downloads] to queue posts; this saves one now, which [control]
  /// can pause ([DownloadPausedException]).
  Future<String> downloadPost(
    MediaPost post, {
    Board? board,
    DownloadProgress? onProgress,
    DownloadControl? control,
  }) async {
    final target = _saved(post, board);
    if (!_policy.allowsPost(target.board, post)) {
      throw StateError('This post is not available');
    }
    await resolveMedia(post, board: target.board);
    final display = displayReady(target);
    final url = display.post.url;
    // A thumbnail-only listing must not be saved as the original.
    if (url.isEmpty || _needsMedia(display)) {
      throw StateError('Missing media URL');
    }
    final location = await _downloads.download(
      url: url,
      name: mediaFileName(
        display.board,
        display.post,
        url,
        template: _settings.filenameTemplate,
      ),
      directory: _settings.downloadDirectory,
      onProgress: onProgress,
      control: control,
    );
    final record = DownloadRecord(
      saved: display.sanitized(),
      savedAt: DateTime.now(),
      location: location,
    );
    final identity = record.saved.identity;
    _unreadableDownloads.remove(identity);
    final records = [
      ..._downloadRecords.where((value) => value.saved.identity != identity),
      record,
    ];
    _setDownloads(
      records.length > _maxDownloadRecords
          ? records.sublist(records.length - _maxDownloadRecords)
          : records,
    );
    try {
      await _postStore.saveDownloads(_downloadRecords);
    } catch (_) {
      // The file is saved; only its history entry may be lost.
    }
    if (_settings.autoFavoriteOnDownload) {
      await favoritePost(post, board: display.board);
    }
    notifyListeners();
    return location;
  }

  static const _maxDownloadRecords = 1000;

  /// The size in bytes of [post]'s original media (what [downloadPost]
  /// saves), or null when unknown.
  Future<int?> mediaSize(MediaPost post, {Board? board}) async {
    final target = _saved(post, board);
    await resolveMedia(post, board: target.board);
    final display = displayReady(target);
    final url = display.post.url;
    if (url.isEmpty || _needsMedia(display)) return null;
    return _downloads.mediaSize(url);
  }

  /// Removes entries from the download history; the files stay.
  Future<void> removeDownloadRecords(Iterable<DownloadRecord> records) async {
    final remove = {for (final record in records) record.saved.identity};
    if (remove.isEmpty) return;
    _setDownloads(
      _downloadRecords
          .where((record) => !remove.contains(record.saved.identity))
          .toList(growable: false),
    );
    await _postStore.saveDownloads(_downloadRecords);
    notifyListeners();
  }

  // Feeds saved for the next launch, by website name (see persistFeed).
  Map<String, dynamic> _resumeFeeds = const {};
  // Websites whose saved feed this session already reopened or skipped;
  // later visits load fresh posts as before.
  final Set<Board> _resumeChecked = {};
  double? _restoredOffset;
  static const _resumePostLimit = 300;
  static const _resumeBoardLimit = 3;
  static const _resumeMaxAge = Duration(days: 7);

  /// The scroll position of a feed reopened from an earlier session, once.
  double? takeRestoredOffset() {
    final offset = _restoredOffset;
    _restoredOffset = null;
    return offset;
  }

  /// Saves the visible feed and its scroll [offset] so the next launch
  /// reopens it ("Resume where you left off"). Nothing is saved in
  /// incognito or for Sankaku's expiring media links; the saved posts carry
  /// no credentials. Only the most recent feeds of a few websites are kept.
  Future<void> persistFeed({double offset = 0}) async {
    final board = _board;
    if (!_initialized ||
        board == null ||
        !_settings.resumeFeed ||
        _settings.incognito ||
        board.isSankakuFamily ||
        _posts.isEmpty) {
      return;
    }
    final posts = _posts.take(_resumePostLimit).toList(growable: false);
    // A trimmed feed continues from an earlier page; posts loaded twice
    // are skipped.
    final page = posts.length == _posts.length
        ? _page
        : (_page * posts.length / _posts.length).floor();
    final feeds = Map<String, dynamic>.from(_resumeFeeds)
      ..remove(board.name)
      ..[board.name] = {
        'tags': _tags,
        'page': page,
        'hasMore': _hasMore || posts.length < _posts.length,
        'seed': ?_randomSeed,
        'offset': posts.length == _posts.length ? offset : 0.0,
        'savedAt': DateTime.now().millisecondsSinceEpoch,
        'posts': [
          for (final post in posts)
            SavedPost(board: board, post: post).sanitized().post.toMap(),
        ],
      };
    // Insertion order is oldest first.
    while (feeds.length > _resumeBoardLimit) {
      feeds.remove(feeds.keys.first);
    }
    _resumeFeeds = feeds;
    await _writeFeeds(feeds);
  }

  // Saved-feed writes, in the order they were made.
  Future<void> _feedWrites = Future<void>.value();

  Future<void> _writeFeeds(Map<String, dynamic> feeds) =>
      _feedWrites = _feedWrites.then(
        (_) => _postStore.saveFeeds(feeds).catchError((Object _) {
          // Resuming is a convenience; the feed loads fresh instead.
        }),
      );

  Future<void> _forgetSavedFeeds() async {
    if (_resumeFeeds.isEmpty) return;
    _resumeFeeds = const {};
    await _writeFeeds(const {});
  }

  /// Shows [board]'s feed saved by an earlier session, once per session;
  /// with [browseOnly], only a feed that was not a search. Returns false
  /// when there is none to show.
  bool _resumeSavedFeed(Board board, {bool browseOnly = false}) {
    if (!_resumeChecked.add(board) ||
        !_settings.resumeFeed ||
        _settings.incognito ||
        board.isSankakuFamily) {
      return false;
    }
    final saved = _resumeFeeds[board.name];
    if (saved is! Map) return false;
    if (browseOnly && (saved['tags'] as List?)?.isNotEmpty != false) {
      return false;
    }
    // Signed out since: the feed shows the sign-in error instead.
    if (board.requiresAuth && _credentialsByBoard[board] == null) return false;
    try {
      final savedAt = DateTime.fromMillisecondsSinceEpoch(
        (saved['savedAt'] as num).toInt(),
      );
      if (DateTime.now().difference(savedAt) > _resumeMaxAge) return false;
      final credentials = _credentialsByBoard[board];
      final posts = [
        for (final map in saved['posts'] as List)
          SavedPost(
            board: board,
            post: MediaPost.fromMap(map as Map, board: board),
          ).authorized(credentials).post,
      ];
      final tags = List<String>.unmodifiable([
        for (final tag in saved['tags'] as List) '$tag',
      ]);
      // Filters may have changed since it was saved; what they hide now is
      // counted like on a fresh load.
      final visible = <MediaPost>[];
      final filtered = <FilterReason, int>{};
      for (final post in posts) {
        final reason = _filterReason(post, board, tags);
        if (reason == null) {
          visible.add(post);
        } else {
          filtered[reason] = (filtered[reason] ?? 0) + 1;
        }
      }
      if (visible.isEmpty) return false;
      _tags = tags;
      _posts = visible;
      _filtered = Map.unmodifiable(filtered);
      _page = (saved['page'] as num).toInt();
      _hasMore = saved['hasMore'] != false;
      _randomSeed = (saved['seed'] as num?)?.toInt();
      final offset = (saved['offset'] as num?)?.toDouble() ?? 0;
      _restoredOffset = offset > 0 ? offset : null;
      _error = null;
      _retryAt = null;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// The visible feed's state, so going back to it can restore its posts
  /// and pages instead of searching again.
  FeedSnapshot? snapshotFeed() {
    final board = _board;
    if (board == null || _posts.isEmpty) return null;
    return FeedSnapshot._(
      board: board,
      tags: _tags,
      posts: _posts,
      page: _page,
      hasMore: _hasMore,
      randomSeed: _randomSeed,
    );
  }

  /// Shows [snapshot] again without fetching. Returns false when it belongs
  /// to another website.
  bool restoreFeed(FeedSnapshot snapshot) {
    if (snapshot.board != _board) return false;
    _invalidate();
    _tags = snapshot.tags;
    // Settings or hidden posts may have changed since it was taken.
    _posts = snapshot.posts.where(_allowed).toList(growable: false);
    _page = snapshot.page;
    _hasMore = snapshot.hasMore;
    _randomSeed = snapshot.randomSeed;
    _error = null;
    _retryAt = null;
    notifyListeners();
    return true;
  }

  /// How many posts newer than the last visit [query] has on this website,
  /// up to 100; null when unknown (never visited, Sankaku's opaque IDs, a
  /// custom sort order, or a failed request). Results are kept briefly.
  Future<int?> newPostCount(List<String> query) async {
    final board = _board;
    if (board == null || board.isSankakuFamily) return null;
    final key = AppSettings.savedSearchKey(board, query);
    final mark = _settings.savedSearchMarks[key];
    if (mark == null ||
        query.any(
          (tag) => tag.startsWith('order:') || tag.startsWith('sort:'),
        )) {
      return null;
    }
    if (board.requiresAuth && _credentialsByBoard[board] == null) return null;
    final cached = _newPostCounts[key];
    if (cached != null &&
        DateTime.now().difference(cached.$1) < const Duration(minutes: 5)) {
      return cached.$2;
    }
    int? count;
    try {
      final raw = await _withSession(
        board,
        (credentials) => _repository.fetch(
          board: board,
          tags: _queryTagsFor(board, query, signedIn: credentials != null),
          limit: 100,
          page: 0,
          random: false,
          credentials: credentials,
        ),
      );
      count = raw
          .map(MediaPost.fromMap)
          .where((post) => post.id > mark && _allowedOn(post, board, query))
          .length;
    } catch (_) {
      count = null;
    }
    _newPostCounts[key] = (DateTime.now(), count);
    return count;
  }

  /// Remembers the newest post ID seen for a saved search on [board].
  void _markSavedSearch(Board board, List<String> tags, int highest) {
    if (board.isSankakuFamily || tags.isEmpty || highest <= 0) return;
    final key = AppSettings.savedSearchKey(board, tags);
    final saved = _settings
        .savedQueriesFor(board)
        .any((query) => AppSettings.savedSearchKey(board, query) == key);
    if (!saved || (_settings.savedSearchMarks[key] ?? 0) >= highest) return;
    _newPostCounts.remove(key);
    unawaited(
      _enqueueSettingsUpdate(() async {
        if ((_settings.savedSearchMarks[key] ?? 0) >= highest) return;
        // Re-inserted last, so the newest marks survive trimming.
        final marks = {..._settings.savedSearchMarks}..remove(key);
        marks[key] = highest;
        final next = _settings.copyWith(savedSearchMarks: marks);
        try {
          await _store.saveSettings(next);
        } catch (_) {
          return;
        }
        _settings = next;
        notifyListeners();
      }),
    );
  }

  /// Websites that can search now: those not needing credentials, or with
  /// credentials saved.
  Future<List<Board>> searchableBoards({Iterable<Board>? among}) async {
    final boards = (among ?? listedBoards).where(canOpen).toList();
    for (final board in boards) {
      if (board.supportsAuth && !_credentialsByBoard.containsKey(board)) {
        try {
          _credentialsByBoard[board] = await _loadCredentials(board);
        } catch (_) {
          _credentialsByBoard[board] = null;
        }
      }
    }
    return boards
        .where(
          (board) => !board.requiresAuth || _credentialsByBoard[board] != null,
        )
        .toList(growable: false);
  }

  /// The same file (by MD5 hash) on other websites, using each website's
  /// `md5:` search. Results must report the same hash.
  Future<List<SavedPost>> findOnOtherSites(
    MediaPost post, {
    required Board board,
  }) async {
    final md5 = post.md5;
    if (md5.isEmpty) return const [];
    final boards = await searchableBoards(
      among: listedBoards.where((other) => other != board),
    );
    final found = await Future.wait(
      boards.map((other) async {
        try {
          final raw = await _withSession(
            other,
            (credentials) => _repository.fetch(
              board: other,
              tags: ['md5:$md5'],
              limit: 5,
              page: 0,
              random: false,
              credentials: credentials,
            ),
          );
          return raw
              .map(MediaPost.fromMap)
              .where((match) => match.md5 == md5 && _allowedOn(match, other))
              .map((match) => SavedPost(board: other, post: match))
              .toList(growable: false);
        } catch (_) {
          return const <SavedPost>[];
        }
      }),
    );
    return [for (final posts in found) ...posts];
  }

  /// Fetches one page of [tags] on [board] for a lookup outside the feed
  /// (never sent as a feed request, so it cannot cancel the feed), keeping
  /// only posts the local filters allow. Failures are rethrown so callers
  /// can offer a retry rather than report no posts.
  Future<List<MediaPost>> _lookup(
    Board board,
    List<String> tags, {
    int limit = 40,
    bool filter = true,
  }) async {
    final raw = await _withSession(
      board,
      (credentials) => _repository.fetch(
        board: board,
        tags: _queryTagsFor(board, tags, signedIn: credentials != null),
        limit: limit,
        page: 0,
        random: false,
        credentials: credentials,
      ),
    );
    // [filter] skips the user's own filters, never the edition's policy.
    return raw
        .map(MediaPost.fromMap)
        .where(
          (post) =>
              _policy.allowsPost(board, post) &&
              (!filter || _allowedOn(post, board, tags)),
        )
        .toList(growable: false);
  }

  static final _linkPattern = RegExp(r'https?://[^\s<>"]+');
  static const _importLookupLimit = 1000;

  /// Adds the favorites in another app's export to favorites (see
  /// [importPostLinks]). [format] `lolisnatcher` is the post links the
  /// platform read from a LoliSnatcher `store.db`; text that is a Boorusama
  /// bookmarks export (`{version, data: [bookmark]}`, or the older bare
  /// list) uses each bookmark's `sourceUrl`, its post link; any other text
  /// uses the post links found anywhere in it.
  Future<LinkImportSummary> importFavoriteList(
    String format,
    String text, {
    void Function(int done, int total)? onProgress,
  }) {
    var source = format == 'lolisnatcher'
        ? ImportSource.loliSnatcher
        : ImportSource.links;
    var links = text;
    if (source == ImportSource.links) {
      final bookmarks = _boorusamaBookmarkLinks(text);
      if (bookmarks != null) {
        source = ImportSource.boorusama;
        links = bookmarks.join('\n');
      }
    }
    return importPostLinks(links, onProgress: onProgress, source: source);
  }

  /// The post links of a Boorusama bookmarks export, or null when [text]
  /// is not one.
  static List<String>? _boorusamaBookmarkLinks(String text) {
    final trimmed = text.trimLeft();
    if (!trimmed.startsWith('{') && !trimmed.startsWith('[')) return null;
    Object? json;
    try {
      json = jsonDecode(trimmed);
    } on FormatException {
      return null;
    }
    final items = switch (json) {
      {'version': num _, 'data': final List data} => data,
      final List list => list,
      _ => null,
    };
    if (items == null || items.isEmpty) return null;
    final links = <String>[];
    for (final item in items) {
      if (item is! Map ||
          item['booruId'] is! num ||
          !item.containsKey('originalUrl')) {
        return null;
      }
      final link = item['sourceUrl'];
      if (link is String && link.isNotEmpty) links.add(link);
    }
    return links;
  }

  /// Adds the posts linked in [text] to favorites: one link per line, or
  /// links anywhere in a file such as another app's export. Posts already
  /// in favorites are skipped without a request; the others are looked up
  /// on their website (ignoring the local filters, like favorites restored
  /// from a backup), at most 1000 per import, so importing the same file
  /// again continues where it stopped. [onProgress] reports looked-up links.
  Future<LinkImportSummary> importPostLinks(
    String text, {
    void Function(int done, int total)? onProgress,
    ImportSource source = ImportSource.links,
  }) async {
    final links = <String, PostLink>{};
    final overflow = <String>{};
    var existing = 0, unavailable = 0;
    for (final match in _linkPattern.allMatches(text)) {
      final link = PostLink.parse(match[0]!);
      final id = link?.postId;
      if (link == null || id == null) continue;
      // Links to websites outside this edition are counted, not looked up.
      if (!_policy.offers(link.board)) {
        unavailable++;
        continue;
      }
      final key = '${link.board.name}:id:$id';
      if (links.containsKey(key) || overflow.contains(key)) continue;
      if (_favoriteIds.contains(key)) {
        existing++;
        links[key] = link;
        continue;
      }
      if (links.length - existing >= _importLookupLimit) {
        overflow.add(key);
        continue;
      }
      links[key] = link;
    }
    final remaining = overflow.length;
    final lookups = [
      for (final entry in links.entries)
        if (!_favoriteIds.contains(entry.key)) entry.value,
    ];
    final found = <SavedPost>[];
    // Favorites saved before their website reported post IDs (see
    // SavedPost.legacyIdentity), stored again with their ID so the next
    // import skips them without a lookup.
    final upgraded = <SavedPost>[];
    final seen = <String>{};
    var added = 0, failed = unavailable, done = 0;
    for (final link in lookups) {
      final board = link.board;
      if (board.supportsAuth && !_credentialsByBoard.containsKey(board)) {
        _credentialsByBoard[board] = await _loadCredentials(board);
      }
      Future<MediaPost?> lookUp() async {
        final id = link.postId!;
        final posts = await _lookup(board, ['id:$id'], limit: 5, filter: false);
        return posts
            .where((post) => post.displayId == id || '${post.id}' == id)
            .firstOrNull;
      }

      try {
        MediaPost? post;
        try {
          post = await lookUp();
        } on RateLimitedException catch (error) {
          // Waits once for the website, then tries again.
          final wait = error.retryAfter ?? const Duration(seconds: 15);
          await Future<void>.delayed(
            wait > const Duration(minutes: 1)
                ? const Duration(minutes: 1)
                : wait,
          );
          post = await lookUp();
        }
        if (post == null) {
          failed++;
        } else {
          final saved = _saved(post, board);
          if (isFavorite(post, board: board) || !seen.add(saved.identity)) {
            existing++;
            if (!_favoriteIds.contains(saved.identity) &&
                isFavorite(post, board: board)) {
              upgraded.add(saved);
            }
          } else {
            found.add(saved);
          }
          // Saved as it goes, so an interrupted import keeps what it found.
          if (found.length >= 25) {
            added += await _addFavorites(found);
            existing += found.length;
            found.clear();
          }
        }
      } catch (_) {
        failed++;
      }
      onProgress?.call(++done, lookups.length);
    }
    added += await _addFavorites(found);
    existing += found.length;
    if (upgraded.isNotEmpty) {
      final replace = [
        for (final saved in upgraded) (_same(saved.post, saved.board), saved),
      ];
      _setFavorites([
        for (final value in _favoritePosts)
          replace.where((entry) => entry.$1(value)).firstOrNull?.$2 ?? value,
      ]);
      await _postStore.saveFavorites(_favoritePosts);
      notifyListeners();
    }
    return LinkImportSummary(
      source: source,
      links: links.length + remaining + unavailable,
      added: added,
      // Favorited meanwhile from elsewhere counts as already saved.
      existing: existing - added,
      failed: failed,
      remaining: remaining,
    );
  }

  /// Adds [posts] to favorites, skipping any favorited meanwhile; returns
  /// how many were added.
  Future<int> _addFavorites(List<SavedPost> posts) async {
    final added = [
      for (final saved in posts)
        if (!isFavorite(saved.post, board: saved.board)) saved,
    ];
    if (added.isEmpty) return 0;
    _setFavorites([..._favoritePosts, ...added]);
    await _postStore.saveFavorites(_favoritePosts);
    notifyListeners();
    return added.length;
  }

  /// The post [id] on [board], for a link opened in the app. Null when the
  /// website has no such post or the local filters hide it; throws when the
  /// lookup fails.
  Future<MediaPost?> postById(Board board, String id) async {
    final posts = await _lookup(board, ['id:$id'], limit: 5);
    return posts
        .where((post) => post.displayId == id || '${post.id}' == id)
        .firstOrNull;
  }

  /// The parent of [post] and its child posts, when the website reports
  /// them. Either part is empty when missing; throws when a lookup fails.
  Future<({MediaPost? parent, List<MediaPost> children})> postFamily(
    MediaPost post, {
    required Board board,
  }) async {
    final parentId = post.parentId;
    final results = await Future.wait([
      parentId == null
          ? Future.value(const <MediaPost>[])
          : _lookup(board, ['id:$parentId'], limit: 5),
      post.hasChildren && post.hasId
          ? _lookup(board, ['parent:${post.displayId}'])
          : Future.value(const <MediaPost>[]),
    ]);
    final self = SavedPost(board: board, post: post).identity;
    bool other(MediaPost candidate) =>
        SavedPost(board: board, post: candidate).identity != self;
    return (
      parent: results[0]
          .where(
            (candidate) =>
                candidate.displayId == parentId ||
                '${candidate.id}' == parentId,
          )
          .firstOrNull,
      children: results[1]
          .where(
            (candidate) => other(candidate) && candidate.displayId != parentId,
          )
          .toList(growable: false),
    );
  }

  /// How much a shared tag of each category says two posts are related:
  /// the same artist or character counts most.
  static double _relatedWeight(TagCategory category) => switch (category) {
    TagCategory.artist => 4,
    TagCategory.character => 3,
    TagCategory.copyright => 2,
    TagCategory.species || TagCategory.lore => 1.5,
    TagCategory.meta => 0,
    _ => 1,
  };

  // Placeholder or catch-all names that do not identify a creator or work.
  static const _vagueRelatedTags = {
    'original',
    'unknown_artist',
    'anonymous_artist',
    'artist_request',
    'character_request',
    'copyright_request',
    'conditional_dnp',
    'avoid_posting',
    'sound_warning',
    'third-party_edit',
  };

  /// Posts related to [post] on [board], best first: posts by its artists
  /// and of its characters are searched, then ranked by the tags they share
  /// with [post], where artist and character tags weigh most. Websites
  /// without tag categories fall back to its first general tags.
  Future<List<MediaPost>> relatedPosts(
    MediaPost post, {
    required Board board,
    int limit = 24,
  }) async {
    final details = post.tagDetails.isEmpty
        ? [
            for (final name in post.tags)
              TagInfo(name: name, category: TagCategory.general),
          ]
        : post.tagDetails;
    final weights = <String, double>{
      for (final tag in details)
        if (tag.name.isNotEmpty) tag.name: _relatedWeight(tag.category),
    };
    String? strongest(TagCategory category) => details
        .where(
          (tag) =>
              tag.category == category &&
              tag.name.isNotEmpty &&
              !_vagueRelatedTags.contains(tag.name),
        )
        .firstOrNull
        ?.name;
    final queries = <List<String>>[
      for (final category in [TagCategory.artist, TagCategory.character])
        if (strongest(category) case final tag?) [tag],
    ];
    if (queries.isEmpty) {
      final copyright = strongest(TagCategory.copyright);
      final general = details
          .where(
            (tag) =>
                tag.category == TagCategory.general &&
                !_vagueRelatedTags.contains(tag.name),
          )
          .map((tag) => tag.name)
          .take(2)
          .toList();
      if (copyright != null) {
        queries.add([copyright]);
      } else if (general.isNotEmpty) {
        queries.add(general);
      }
    }
    if (queries.isEmpty) return const [];
    final batches = await Future.wait(
      queries.map((query) => _lookup(board, query)),
    );
    final self = SavedPost(board: board, post: post).identity;
    final scored = <String, (MediaPost, double)>{};
    for (final candidate in batches.expand((batch) => batch)) {
      final identity = SavedPost(board: board, post: candidate).identity;
      if (identity == self || scored.containsKey(identity)) continue;
      if (post.md5.isNotEmpty && candidate.md5 == post.md5) continue;
      final score = candidate.tags.fold<double>(
        0,
        (total, tag) => total + (weights[tag] ?? 0),
      );
      scored[identity] = (candidate, score);
    }
    final ranked = scored.values.toList()
      ..sort((a, b) {
        final byScore = b.$2.compareTo(a.$2);
        return byScore != 0 ? byScore : b.$1.id.compareTo(a.$1.id);
      });
    return [for (final (candidate, _) in ranked.take(limit)) candidate];
  }

  /// A search across several websites at once; see [MultiSiteSearch].
  MultiSiteSearch multiSiteSearch() => MultiSiteSearch._(this);

  /// The booruShorts video feed; see [ShortsFeed]. [random] makes its
  /// ranking repeatable in tests.
  ShortsFeed shortsFeed({Random? random}) => ShortsFeed._(this, random: random);

  /// The booruShorts interests learned on this device.
  ShortsProfile get shortsProfile => _shortsProfile;

  /// Whether booruShorts learns now: personalization is on and incognito
  /// is off.
  bool get _shortsLearning =>
      _settings.shortsPersonalized && !_settings.incognito;

  /// Learns [signal] from [saved] for booruShorts' order; [undo] takes back
  /// an earlier one.
  void learnShorts(SavedPost saved, ShortsSignal signal, {bool undo = false}) {
    if (!_shortsLearning) return;
    _shortsProfile.learn(saved, signal, undo: undo);
    unawaited(_saveShortsProfile());
  }

  /// Learns interest in one tag, such as one tapped in booruShorts.
  void learnShortsTag(String tag, {double amount = .5}) {
    if (!_shortsLearning) return;
    _shortsProfile.learnTag(tag, amount);
    unawaited(_saveShortsProfile());
  }

  /// Remembers one visit to a booruShorts video: it counts as seen, joins
  /// the watch history when played for two seconds, and its watch time is
  /// learned from. Nothing is kept in incognito.
  void watchedShorts(SavedPost saved, ShortsWatch watch) {
    if (_settings.incognito || watch.duration <= Duration.zero) return;
    _shortsProfile.observe(
      saved,
      watched: watch.played >= const Duration(seconds: 2),
    );
    if (_settings.shortsPersonalized) {
      for (final signal in watch.signals) {
        _shortsProfile.learn(saved, signal);
      }
    }
    unawaited(_saveShortsProfile());
  }

  /// Never shows booruShorts videos with [tag] again.
  Future<void> muteShortsTag(String tag) =>
      _changeShortsProfile((profile) => profile.mute(tag));

  Future<void> unmuteShortsTag(String tag) =>
      _changeShortsProfile((profile) => profile.unmute(tag));

  /// Forgets what booruShorts learned about [tag].
  Future<void> forgetShortsTag(String tag) =>
      _changeShortsProfile((profile) => profile.forgetTag(tag));

  /// Forgets every booruShorts interest; muted tags and history stay.
  Future<void> resetShortsInterests() =>
      _changeShortsProfile((profile) => profile.resetInterests());

  /// Clears the booruShorts watch history and the videos marked seen.
  Future<void> clearShortsHistory() =>
      _changeShortsProfile((profile) => profile.clearHistory());

  Future<void> _changeShortsProfile(void Function(ShortsProfile) change) {
    change(_shortsProfile);
    notifyListeners();
    return _saveShortsProfile();
  }

  /// Saves the profile. Changes made while a save runs are written once it
  /// finishes, so frequent updates never queue up writes.
  Future<void> _saveShortsProfile() async {
    if (_shortsSaving) {
      _shortsDirty = true;
      return;
    }
    _shortsSaving = true;
    try {
      do {
        _shortsDirty = false;
        try {
          await _shortsStore.save(_shortsProfile.toMap());
        } catch (_) {
          // The profile is optional; the next change saves it again.
        }
      } while (_shortsDirty);
    } finally {
      _shortsSaving = false;
    }
  }

  /// Saves the tags followed in booruShorts' Following tab.
  Future<void> setShortsFollowing(List<String> tags) =>
      _saveQuietly((settings) => settings.copyWith(shortsFollowing: tags));

  bool followsShortsTag(String tag) =>
      _settings.shortsFollowing.contains(tag.trim().toLowerCase());

  /// Follows or unfollows [tag] in booruShorts.
  Future<void> toggleShortsFollow(String tag) {
    final name = tag.trim().toLowerCase();
    final following = _settings.shortsFollowing;
    return setShortsFollowing(
      following.contains(name)
          ? following.where((other) => other != name).toList()
          : [...following, name],
    );
  }

  /// Websites booruShorts can show now: visible, hosting video, switched on
  /// for Shorts, and usable (credentials saved where required).
  Future<List<Board>> shortsBoards() => searchableBoards(
    among: _settings.visibleBoards.where(
      (board) => board.hasShorts && !_settings.shortsOff.contains(board),
    ),
  );

  /// Saves the booruShorts tags, without reloading the feed.
  Future<void> setShortsTags(List<String> tags) =>
      _saveQuietly((settings) => settings.copyWith(shortsTags: tags));

  /// Saves the websites switched off in booruShorts.
  Future<void> setShortsOff(Iterable<Board> boards) =>
      _saveQuietly((settings) => settings.copyWith(shortsOff: boards.toList()));

  /// Saves which ratings booruShorts keeps.
  Future<void> setShortsContent(ShortsContent content) =>
      _saveQuietly((settings) => settings.copyWith(shortsContent: content));

  /// Remembers whether booruShorts plays without sound.
  Future<void> setShortsMuted(bool muted) =>
      _saveQuietly((settings) => settings.copyWith(shortsMuted: muted));

  /// Saves a settings change made outside the Settings screen, without
  /// reloading the feed. A failed save keeps the previous settings.
  Future<void> _saveQuietly(AppSettings Function(AppSettings) change) =>
      _enqueueSettingsUpdate(() async {
        final next = change(_settings);
        if (next == _settings) return;
        try {
          await _store.saveSettings(next);
        } catch (_) {
          return;
        }
        _settings = next;
        notifyListeners();
      });

  /// Saves which websites are switched off in Search all sites, without
  /// reloading the feed.
  Future<void> setMultiSearchOff(Iterable<Board> boards) =>
      _enqueueSettingsUpdate(() async {
        final next = _settings.copyWith(multiSearchOff: boards.toList());
        if (next == _settings) return;
        try {
          await _store.saveSettings(next);
        } catch (_) {
          return;
        }
        _settings = next;
        notifyListeners();
      });

  /// Turns incognito on or off without reloading the feed.
  Future<void> setIncognito(bool enabled) => _enqueueSettingsUpdate(() async {
    final next = _settings.copyWith(incognito: enabled);
    if (next == _settings) return;
    try {
      await _store.saveSettings(next);
    } catch (_) {
      return;
    }
    _settings = next;
    notifyListeners();
  });

  /// Turns the app lock off without reloading the feed, for when the device
  /// no longer has a screen lock to verify with.
  Future<void> disableAppLock() => _enqueueSettingsUpdate(() async {
    final next = _settings.copyWith(appLock: false);
    if (next == _settings) return;
    try {
      await _store.saveSettings(next);
    } catch (_) {
      return;
    }
    _settings = next;
    notifyListeners();
  });

  static const backupFormat = 'booruplus-backup';

  /// Settings, saved searches, blocked tags, favorites, and hidden posts as
  /// JSON. Credentials and the device-specific download folder are left out;
  /// saved posts are stored without API keys.
  String exportBackup() => jsonEncode({
    'format': backupFormat,
    'version': 1,
    'exportedAt': DateTime.now().toUtc().toIso8601String(),
    'settings': _settings.copyWith(downloadDirectory: null).toMap(),
    'favorites': [
      for (final saved in _favoritePosts) saved.sanitized().toMap(),
    ],
    'hidden': [for (final saved in _hiddenPosts) saved.sanitized().toMap()],
    'shortsProfile': _shortsProfile.interestsToMap(),
  });

  /// Restores an [exportBackup] file: its settings replace the current ones
  /// (keeping this device's download folder and app lock, and secure screen
  /// when it is on), and its favorites
  /// and hidden posts are merged with the current ones.
  Future<BackupSummary> importBackup(String source) async {
    final Object? decoded;
    try {
      decoded = jsonDecode(source);
    } on FormatException {
      throw const FormatException('This file is not a BooruPlus backup.');
    }
    if (decoded is! Map || decoded['format'] != backupFormat) {
      throw const FormatException('This file is not a BooruPlus backup.');
    }
    List<SavedPost> posts(Object? value) => value is List
        ? value
              .whereType<Map>()
              .map((map) {
                try {
                  return SavedPost.fromMap(map).sanitized();
                } catch (_) {
                  return null;
                }
              })
              .whereType<SavedPost>()
              .toList(growable: false)
        : const [];
    final settings = decoded['settings'];
    if (settings is Map) {
      await _enqueueSettingsUpdate(() async {
        final restored = AppSettings.fromMap(settings);
        final next = restored.copyWith(
          downloadDirectory: _settings.downloadDirectory,
          appLock: _settings.appLock,
          // A backup can turn secure screen on, never off.
          secureScreen: _settings.secureScreen || restored.secureScreen,
        );
        // The backup's settings are all chosen, even where they equal a
        // free limit.
        await _settingsStore.saveSettings(next);
        _settingsChosen = next;
        _settings = next;
      });
    }
    // SavedPost equality is its identity, so the sets also drop duplicates
    // inside the backup.
    // Posts this edition cannot show are left out (and counted).
    var skipped = 0;
    Iterable<SavedPost> allowed(Iterable<SavedPost> saved) =>
        saved.where((value) {
          if (_policy.allowsSaved(value)) return true;
          skipped++;
          return false;
        });
    final newFavorites = allowed(posts(decoded['favorites']))
        .where((saved) => !_favoriteIds.contains(saved.identity))
        .toSet();
    final newHidden = allowed(posts(decoded['hidden']))
        .where((saved) => !_hiddenIds.contains(saved.identity))
        .toSet();
    if (newFavorites.isNotEmpty) {
      _setFavorites([..._favoritePosts, ...newFavorites]);
      await _postStore.saveFavorites(_favoritePosts);
    }
    if (newHidden.isNotEmpty) {
      _setHidden([..._hiddenPosts, ...newHidden]);
      await _postStore.saveHidden(_hiddenPosts);
    }
    // Interests only: the watch history stays this device's.
    final shortsProfile = decoded['shortsProfile'];
    if (shortsProfile is Map) {
      _shortsProfile.loadMap({
        for (final key in ['tags', 'boards', 'uploaders', 'muted', 'updatedAt'])
          if (shortsProfile.containsKey(key)) key: shortsProfile[key],
      });
      await _saveShortsProfile();
    }
    for (final saved in [...newFavorites, ...newHidden]) {
      if (saved.board.supportsAuth &&
          !_credentialsByBoard.containsKey(saved.board)) {
        _credentialsByBoard[saved.board] = await _loadCredentials(saved.board);
      }
    }
    _invalidate();
    _clearResults();
    notifyListeners();
    unawaited(_load(reset: true, generation: _generation));
    return BackupSummary(
      settings: settings is Map,
      favorites: newFavorites.length,
      hidden: newHidden.length,
      skipped: skipped,
    );
  }

  /// Tag suggestions from [from], or from the current website.
  Future<List<TagSuggestion>> autocomplete(String query, {Board? from}) async {
    final generation = ++_autocompleteGeneration;
    final value = query.trim();
    final board = from ?? _board;
    if (value.length < 2 ||
        board == null ||
        (board.requiresAuth && _credentialsByBoard[board] == null)) {
      return const [];
    }
    try {
      final response = await _withSession(
        board,
        (credentials) => _repository.autocomplete(
          board: board,
          query: value,
          limit: 20,
          credentials: credentials,
        ),
      );
      if (generation != _autocompleteGeneration) return const [];
      final suggestions = response
          .map(TagSuggestion.fromMap)
          .where((item) => item.name.isNotEmpty)
          .toList();
      final counts = _postCounts.putIfAbsent(board, () => {});
      for (final suggestion in suggestions) {
        final count = suggestion.postCount;
        if (count == null) continue;
        final key = _normalize(suggestion.name);
        counts.remove(key);
        counts[key] = count;
      }
      while (counts.length > 500) {
        counts.remove(counts.keys.first);
      }
      return suggestions;
    } catch (_) {
      return const [];
    }
  }

  Future<void> initialize() async {
    try {
      final settings = await _store.loadSettings();
      final stored = await _store.loadBoard();
      // A retired website reopens on the first website the drawer shows.
      // Stored settings are all chosen, even where they equal a limit.
      _settingsChosen = settings;
      _settings = settings;
      final board = stored != null && !canOpen(stored)
          ? _settings.visibleBoards.where(canOpen).firstOrNull
          : stored;
      final credentials = board == null ? null : await _loadCredentials(board);
      _board = board;
      _noteIgnoredAiSetting(board);
      _credentials = credentials;
      if (board != null) _credentialsByBoard[board] = credentials;
      _setFavorites(
        (await _postStore.loadFavorites())
            .map((saved) => saved.sanitized())
            .toList(growable: false),
      );
      _setHidden(
        (await _postStore.loadHidden())
            .map((saved) => saved.sanitized())
            .toList(growable: false),
      );
      try {
        _setDownloads(await _postStore.loadDownloads());
      } catch (_) {
        // History is optional; a damaged list starts empty.
      }
      try {
        _viewed = List.unmodifiable(
          (await _postStore.loadViewed())
              .map((saved) => saved.sanitized())
              .take(AppSettings.maxRecentlyViewedLimit),
        );
      } catch (_) {
        // Recently viewed is optional too.
      }
      List<PendingDownload> queued = const [];
      try {
        queued = await _postStore.loadDownloadQueue();
      } catch (_) {
        // The queue is optional too.
      }
      try {
        final profile = await _shortsStore.load();
        if (profile != null) _shortsProfile.loadMap(profile);
      } catch (_) {
        // The booruShorts profile is optional; a damaged one starts empty.
      }
      try {
        _resumeFeeds = settings.resumeFeed
            ? Map<String, dynamic>.from(await _postStore.loadFeeds())
            : const {};
      } catch (_) {
        // Saved feeds are optional too.
      }
      for (final saved in [
        ..._favoritePosts,
        ..._hiddenPosts,
        for (final record in _downloadRecords) record.saved,
        for (final download in queued) download.saved,
      ]) {
        if (saved.board.supportsAuth &&
            !_credentialsByBoard.containsKey(saved.board)) {
          _credentialsByBoard[saved.board] = await _loadCredentials(
            saved.board,
          );
        }
      }
    } catch (error) {
      _error = _friendly(error);
    }
    _initialized = true;
    final resumed = _board != null && _error == null
        ? _resumeSavedFeed(_board!)
        : false;
    notifyListeners();
    unawaited(downloads._restore());
    if (_board != null && _error == null && !resumed) {
      await _load(reset: true, generation: _generation);
    }
  }

  /// Switches to [value], showing a search for [tags] when given.
  Future<void> chooseBoard(
    Board value, {
    Credentials? credentials,
    List<String> tags = const [],
  }) async {
    // Retired websites stay reachable here (saved links, tests); the lists
    // leave them out.
    if (!_policy.offers(value) || boardLocked(value)) return;
    _invalidate();
    final generation = _generation;
    tags = _sanitized(tags, value);
    try {
      final loadedCredentials = credentials ?? await _loadCredentials(value);
      if (generation != _generation) return;
      await _store.saveBoard(value);
      if (generation != _generation) return;
      _board = value;
      _noteIgnoredAiSetting(value);
      _credentials = loadedCredentials;
      _credentialsByBoard[value] = loadedCredentials;
      _clearResults();
      _tags = List.unmodifiable(tags);
      // A website opened without a search reopens its feed from an
      // earlier session.
      if (tags.isEmpty && _resumeSavedFeed(value, browseOnly: true)) {
        notifyListeners();
        return;
      }
      _resumeChecked.add(value);
      notifyListeners();
      await _load(reset: true, generation: generation);
    } catch (error) {
      if (generation == _generation) {
        _error = _friendly(error);
        _loading = false;
        notifyListeners();
      }
    }
  }

  Future<void> changeWebsite() async {
    try {
      await _store.saveBoard(null);
    } catch (error) {
      _error = _friendly(error);
      notifyListeners();
      return;
    }
    _invalidate();
    _board = null;
    _credentials = null;
    _clearResults();
    _tags = const [];
    _error = null;
    notifyListeners();
  }

  Future<void> search(List<String> value) async {
    _invalidate();
    final generation = _generation;
    value = _sanitized(value, _board);
    _tags = value
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList(growable: false);
    _clearResults();
    notifyListeners();
    final recent = _recordRecentSearch(value);
    if (_board != null) {
      await Future.wait<void>([
        recent,
        _load(reset: true, generation: generation),
      ]);
    } else {
      await recent;
    }
  }

  /// [tags] without the terms this edition never searches for; tells the
  /// user when some were removed.
  List<String> _sanitized(List<String> tags, Board? board) {
    final result = _policy.sanitize(tags, board: board);
    if (result.removed.isNotEmpty) {
      _notice =
          "Some search terms aren't available and were left out: ${result.removed.join(' ')}";
    }
    return result.tags;
  }

  Future<void> recordBrowsedTags(Iterable<String> tags) =>
      _recordTagCounts(tags, searched: false);

  Future<void> recordBrowsedTag(String tag) =>
      _recordTagCounts([tag], searched: false);

  Future<void> setRatingFilters(Iterable<Rating> ratings) async {
    final normalized = ratings.toSet().toList();
    await _enqueueSettingsUpdate(() async {
      final next = _settings.copyWith(selectedRatings: normalized);
      try {
        await _store.saveSettings(next);
      } catch (_) {
        return;
      }
      _settings = next;
    });
    _invalidate();
    _clearResults();
    notifyListeners();
    await _load(reset: true, generation: _generation);
  }

  /// Persists the preferred video height without reloading the feed.
  Future<void> setVideoQuality(int maxHeight) =>
      _enqueueSettingsUpdate(() async {
        final next = _settings.copyWith(videoQuality: maxHeight);
        if (next == _settings) return;
        try {
          await _store.saveSettings(next);
        } catch (_) {
          return;
        }
        _settings = next;
        notifyListeners();
      });

  /// Safe mode: only safe-rated posts, with explicit and questionable
  /// blurring on. Switching it off restores the ratings and blur settings
  /// from before it was switched on. Reloads the feed.
  Future<void> setSafeMode(bool enabled) async {
    var changed = false;
    await _enqueueSettingsUpdate(() async {
      final current = _settings;
      if (current.safeMode == enabled) return;
      final next = enabled
          ? current.copyWith(
              safeMode: true,
              safeModeRatings: current.selectedRatings,
              safeModeBlurExplicit: current.blurExplicit,
              safeModeBlurQuestionable: current.blurQuestionable,
              selectedRatings: const [Rating.general],
              blurExplicit: true,
              blurQuestionable: true,
            )
          : current.copyWith(
              safeMode: false,
              selectedRatings: current.safeModeRatings.isEmpty
                  ? Rating.values
                  : current.safeModeRatings,
              blurExplicit: current.safeModeBlurExplicit,
              blurQuestionable: current.safeModeBlurQuestionable,
            );
      try {
        await _store.saveSettings(next);
      } catch (_) {
        return;
      }
      _settings = next;
      changed = true;
    });
    if (!changed) return;
    _invalidate();
    _clearResults();
    notifyListeners();
    await _load(reset: true, generation: _generation);
  }

  /// How many queued downloads run at once; more start right away.
  Future<void> setDownloadConcurrency(int value) async {
    await _saveQuietly(
      (settings) => settings.copyWith(downloadConcurrency: value),
    );
    downloads._pump();
  }

  /// Persists the drawer's website order and hidden set without reloading
  /// the feed.
  Future<void> setBoardLayout(List<Board> order, Iterable<Board> hidden) =>
      _enqueueSettingsUpdate(() async {
        final next = _settings.copyWith(
          boardOrder: order,
          hiddenBoards: hidden.toList(),
        );
        if (next == _settings) return;
        try {
          await _store.saveSettings(next);
        } catch (_) {
          return;
        }
        _settings = next;
        notifyListeners();
      });

  Future<void> _recordRecentSearch(List<String> value) {
    if (_settings.incognito) return Future<void>.value();
    final query = value
        .map(_normalize)
        .where((tag) => tag.isNotEmpty)
        .toSet()
        .toList();
    final searchedTags = _usageTags(value, searched: true);
    if (query.isEmpty && searchedTags.isEmpty) return Future<void>.value();
    final board = _board;
    return _enqueueSettingsUpdate(() async {
      final counts = {..._settings.searchedTagCounts};
      for (final tag in searchedTags) {
        counts[tag] = (counts[tag] ?? 0) + 1;
      }
      final boards = _settings.recentSearchBoards;
      final normalized = _settings.copyWith(
        recentSearches: query.isEmpty
            ? _settings.recentSearches
            : [query, ..._settings.recentSearches],
        searchedTagCounts: counts,
        recentSearchBoards: query.isEmpty || board == null
            ? boards
            : {...boards, AppSettings.recentSearchKey(query): board},
      );
      try {
        await _store.saveSettings(normalized);
      } catch (_) {
        return;
      }
      _settings = normalized;
      notifyListeners();
    });
  }

  Future<void> _recordTagCounts(
    Iterable<String> values, {
    required bool searched,
  }) {
    if (_settings.incognito) return Future<void>.value();
    final tags = _usageTags(values, searched: searched);
    if (tags.isEmpty) return Future<void>.value();
    return _enqueueSettingsUpdate(() async {
      final source = searched
          ? _settings.searchedTagCounts
          : _settings.browsedTagCounts;
      final counts = {...source};
      for (final tag in tags) {
        counts[tag] = (counts[tag] ?? 0) + 1;
      }
      final next = _settings.copyWith(
        searchedTagCounts: searched ? counts : _settings.searchedTagCounts,
        browsedTagCounts: searched ? _settings.browsedTagCounts : counts,
      );
      try {
        await _store.saveSettings(next);
      } catch (_) {
        return;
      }
      _settings = next;
      notifyListeners();
    });
  }

  Set<String> _usageTags(Iterable<String> values, {required bool searched}) =>
      values
          .map(_normalize)
          .map(
            (tag) => tag.startsWith('-') || tag.startsWith('~')
                ? tag.substring(1)
                : tag,
          )
          .where((tag) => tag.isNotEmpty && (!searched || _isOrdinaryTag(tag)))
          .toSet();

  List<String> _topTags(Map<String, int> counts) =>
      (counts.entries.toList()..sort((a, b) {
            final byCount = b.value.compareTo(a.value);
            return byCount == 0 ? a.key.compareTo(b.key) : byCount;
          }))
          .take(10)
          .map((entry) => entry.key)
          .toList(growable: false);

  /// Adds [value] to the top of the Search all sites history. Nothing is
  /// kept in incognito.
  Future<void> recordMultiSearch(List<String> value) {
    if (_settings.incognito) return Future<void>.value();
    final query = value
        .map(_normalize)
        .where((tag) => tag.isNotEmpty)
        .toSet()
        .toList();
    if (query.isEmpty) return Future<void>.value();
    return _setMultiSearchHistory(
      () => [query, ..._settings.multiSearchHistory],
    );
  }

  Future<void> removeMultiSearch(List<String> value) {
    final key = _queryKey(value);
    return _setMultiSearchHistory(
      () => _settings.multiSearchHistory
          .where((query) => _queryKey(query) != key)
          .toList(),
    );
  }

  Future<void> clearMultiSearchHistory() =>
      _setMultiSearchHistory(() => const []);

  Future<void> _setMultiSearchHistory(List<List<String>> Function() next) =>
      _enqueueSettingsUpdate(() async {
        final normalized = _settings.copyWith(multiSearchHistory: next());
        if (normalized == _settings) return;
        try {
          await _store.saveSettings(normalized);
        } catch (_) {
          return;
        }
        _settings = normalized;
        notifyListeners();
      });

  Future<void> removeRecentSearch(List<String> value) async {
    final key = value
        .map(_normalize)
        .where((tag) => tag.isNotEmpty)
        .toSet()
        .join('\u0000');
    await _enqueueSettingsUpdate(() async {
      final next = _settings.recentSearches
          .where(
            (query) =>
                query
                    .map(_normalize)
                    .where((tag) => tag.isNotEmpty)
                    .toSet()
                    .join('\u0000') !=
                key,
          )
          .toList();
      final normalized = _settings.copyWith(recentSearches: next);
      try {
        await _store.saveSettings(normalized);
      } catch (_) {
        return;
      }
      _settings = normalized;
      notifyListeners();
    });
  }

  /// Recent searches pinned to the top of the history.
  List<List<String>> get pinnedSearches => _settings.pinnedSearches;

  String _queryKey(List<String> query) => query
      .map(_normalize)
      .where((tag) => tag.isNotEmpty)
      .toSet()
      .join('\u0000');

  bool isPinnedSearch(List<String> query) {
    final key = _queryKey(query);
    return _settings.pinnedSearches.any((pinned) => _queryKey(pinned) == key);
  }

  /// Whether [query] is one of the current website's saved searches.
  bool isSavedQuery(List<String> query) {
    final key = _queryKey(query);
    return savedQueries.any((saved) => _queryKey(saved) == key);
  }

  /// Pins [query] to the top of the search history, or unpins it.
  Future<void> togglePinnedSearch(List<String> query) {
    final key = _queryKey(query);
    if (key.isEmpty) return Future<void>.value();
    return _saveQuietly((settings) {
      final pinned = settings.pinnedSearches;
      final kept = pinned.where((value) => _queryKey(value) != key).toList();
      return settings.copyWith(
        pinnedSearches: kept.length == pinned.length
            ? [query, ...pinned]
            : kept,
      );
    });
  }

  /// The grid's column count, changed by pinching the feed; the feed is
  /// not reloaded.
  Future<void> setColumns(int columns) =>
      _saveQuietly((settings) => settings.copyWith(columns: columns));

  Future<T> _enqueueSettingsUpdate<T>(Future<T> Function() update) {
    final operation = _settingsQueue.then<T>((_) => update());
    _settingsQueue = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }

  Future<void> addSavedQuery(List<String> value) async {
    final query = value
        .map(_normalize)
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList();
    if (query.isEmpty) return;
    final board = _board;
    await _enqueueSettingsUpdate(() async {
      final next = [query, ..._settings.savedQueriesFor(board)];
      final normalized = _withSavedQueries(board, next);
      await _store.saveSettings(normalized);
      _settings = normalized;
      notifyListeners();
    });
    // Saving the search on screen counts as visiting it.
    if (board != null &&
        AppSettings.savedSearchKey(board, _tags) ==
            AppSettings.savedSearchKey(board, query)) {
      _markSavedSearch(board, query, _posts.fold(0, (a, b) => max(a, b.id)));
    }
  }

  /// [_settings] with [queries] as [board]'s bookmarks, or as the shared
  /// bookmarks when they are global.
  AppSettings _withSavedQueries(Board? board, List<List<String>> queries) =>
      _settings.globalSavedQueries || board == null
      ? _settings.copyWith(savedQueries: queries)
      : _settings.copyWith(
          boardSavedQueries: {..._settings.boardSavedQueries, board: queries},
        );

  Future<void> removeSavedQuery(List<String> value) async {
    final key = value
        .map(_normalize)
        .where((e) => e.isNotEmpty)
        .toSet()
        .join('\u0000');
    final board = _board;
    await _enqueueSettingsUpdate(() async {
      final next = _settings
          .savedQueriesFor(board)
          .where((query) => query.map(_normalize).toSet().join('\u0000') != key)
          .toList();
      final normalized = _withSavedQueries(board, next);
      await _store.saveSettings(normalized);
      _settings = normalized;
      notifyListeners();
    });
  }

  Future<void> refresh() async {
    _invalidate();
    _clearResults();
    notifyListeners();
    await _load(reset: true, generation: _generation);
  }

  Future<void> loadMore() async {
    if (!_loading && _hasMore) {
      await _load(reset: false, generation: _generation);
    }
  }

  Future<void> updateSettings(AppSettings value) async {
    await _enqueueSettingsUpdate(() async {
      final normalized = value
          .copyWith(
            savedQueries: _settings.savedQueries,
            boardSavedQueries: _settings.boardSavedQueries,
            recentSearches: _settings.recentSearches,
            selectedRatings: _settings.selectedRatings,
            searchedTagCounts: _settings.searchedTagCounts,
            browsedTagCounts: _settings.browsedTagCounts,
            boardOrder: _settings.boardOrder,
            hiddenBoards: _settings.hiddenBoards,
            savedSearchMarks: _settings.savedSearchMarks,
            aiNoticeShown: _settings.aiNoticeShown,
            multiSearchOff: _settings.multiSearchOff,
            downloadConcurrency: _settings.downloadConcurrency,
            safeMode: _settings.safeMode,
            safeModeRatings: _settings.safeModeRatings,
            safeModeBlurExplicit: _settings.safeModeBlurExplicit,
            safeModeBlurQuestionable: _settings.safeModeBlurQuestionable,
            pinnedSearches: _settings.pinnedSearches,
            multiSearchHistory: _settings.multiSearchHistory,
            recentSearchBoards: _settings.recentSearchBoards,
          )
          .normalized();
      await _store.saveSettings(normalized);
      _settings = normalized;
    });
    if (!_settings.resumeFeed) await _forgetSavedFeeds();
    _invalidate();
    _clearResults();
    notifyListeners();
    await _load(reset: true, generation: _generation);
  }

  Future<Credentials?> credentialsFor(Board value) async {
    final credentials = await _loadCredentials(value);
    _credentialsByBoard[value] = credentials;
    return credentials;
  }

  Future<void> saveCredentials(Board value, Credentials credentials) async {
    final stored = _setSession(value, credentials);
    notifyListeners();
    await stored;
  }

  Future<void> forgetCredentials(Board value) async {
    // Signed out at once, so a renewal finishing meanwhile cannot keep or
    // store the session again.
    final removed = _setSession(value, null);
    if (value == Board.sankaku) _sankakuSignedInTagLimit = null;
    if (value == _board) {
      _invalidate();
      _clearResults();
      _error = value.requiresAuth
          ? 'Authentication is required for ${value.label}.'
          : null;
    }
    notifyListeners();
    try {
      await removed;
    } finally {
      // Optional sign-in: keep browsing anonymously.
      if (value == _board && !value.requiresAuth) {
        await _load(reset: true, generation: _generation);
      }
    }
  }

  /// Makes [credentials] [board]'s session (null signs out) in memory now,
  /// and stores it once the board's earlier credential writes finish.
  Future<void> _setSession(Board board, Credentials? credentials) {
    _sessionGenerations[board] = (_sessionGenerations[board] ?? 0) + 1;
    _credentialsByBoard[board] = credentials;
    if (board == _board) _credentials = credentials;
    return _queueCredentials(
      board,
      () => credentials == null
          ? _store.removeCredentials(board)
          : _store.saveCredentials(board, credentials),
    );
  }

  /// [board]'s stored credentials, read after its pending writes. When the
  /// session changed during the read, the current session is returned.
  Future<Credentials?> _loadCredentials(Board board) async {
    // Sign-ins this edition leaves out are ignored, even when stored.
    if (!_policy.allowsSignIn(board)) return null;
    final generation = _sessionGenerations[board];
    final stored = await _queueCredentials(
      board,
      () => _store.loadCredentials(board),
    );
    return generation == _sessionGenerations[board]
        ? stored
        : _credentialsByBoard[board];
  }

  /// Runs [operation] on [board]'s stored credentials after the earlier ones.
  Future<T> _queueCredentials<T>(Board board, Future<T> Function() operation) {
    final result = (_credentialQueue[board] ?? Future<void>.value()).then(
      (_) => operation(),
    );
    _credentialQueue[board] = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  /// Signs in to a [BoardInfo.supportsSignIn] board. Only the returned
  /// session is stored; [password] is passed to the platform and dropped.
  Future<void> signIn(Board value, String login, String password) async {
    if (!value.supportsSignIn || !_policy.allowsSignIn(value)) {
      throw ArgumentError('${value.label} does not support signing in.');
    }
    if (login.trim().isEmpty || password.isEmpty) {
      throw ArgumentError('A username and password are required.');
    }
    final credentials = await _accounts.signIn(
      board: value,
      login: login.trim(),
      password: password,
    );
    if (value == Board.sankaku) _sankakuSignedInTagLimit = null;
    await _useCredentials(value, credentials);
  }

  Future<bool> authenticate(Board value, Credentials credentials) async {
    if (!credentials.isValid) {
      throw ArgumentError('A user ID and API key are required.');
    }
    await _repository.fetch(
      board: value,
      tags: const [],
      limit: 1,
      page: 0,
      random: false,
      credentials: credentials,
    );
    await _useCredentials(value, credentials);
    return true;
  }

  Future<void> _useCredentials(Board value, Credentials credentials) async {
    await _setSession(value, credentials);
    if (value == _board) {
      _invalidate();
      _credentials = _credentialsByBoard[value];
      _clearResults();
      notifyListeners();
      await _load(reset: true, generation: _generation);
    }
  }

  /// Runs [request] with [board]'s stored credentials. A sign-in session is
  /// renewed when it is about to expire or the provider refuses it; one that
  /// can no longer be renewed is dropped so browsing continues anonymously.
  Future<T> _withSession<T>(
    Board board,
    Future<T> Function(Credentials? credentials) request,
  ) async {
    var credentials = _credentialsByBoard[board];
    if (!board.supportsSignIn || credentials == null) {
      return request(credentials);
    }
    if (credentials.expiresSoon(DateTime.now())) {
      try {
        credentials = await _renewSession(board, credentials);
      } catch (_) {
        // A renewal that failed for another reason (such as the network)
        // keeps the stored session; the request itself decides.
      }
    }
    try {
      return await request(credentials);
    } on AuthExpiredException {
      if (credentials == null) rethrow;
      return request(await _renewSession(board, credentials));
    }
  }

  Future<Credentials?> _renewSession(Board board, Credentials stale) =>
      _sessionRenewals[board] ??= _replaceSession(board, stale).whenComplete(
        // A block body: returning the removed future would await itself.
        () {
          _sessionRenewals.remove(board);
        },
      );

  Future<Credentials?> _replaceSession(Board board, Credentials stale) async {
    Credentials? fresh;
    try {
      if (stale.refreshToken.isNotEmpty) {
        fresh = await _accounts.refreshSignIn(board: board, credentials: stale);
      }
    } on SignInRejectedException {
      fresh = null;
    }
    // The user signed out or in again while the renewal was in flight.
    if (!identical(_credentialsByBoard[board], stale)) {
      return _credentialsByBoard[board];
    }
    final stored = _setSession(board, fresh);
    if (fresh == null) {
      if (board == Board.sankaku) _sankakuSignedInTagLimit = null;
      _notice =
          'Your ${board.label} sign-in expired. Sign in again in Settings.';
      notifyListeners();
    }
    await stored;
    return fresh;
  }

  Future<void> _load({required bool reset, required int generation}) async {
    if (generation != _generation || _board == null) return;
    if (_board!.requiresAuth && _credentials == null) {
      _error = 'Authentication is required for ${_board!.label}.';
      notifyListeners();
      return;
    }
    _loading = true;
    _error = null;
    _retryAt = null;
    notifyListeners();
    final page = reset ? 0 : _page + 1;
    if (reset && _tags.isEmpty) _randomSeed = Random().nextInt(1 << 31);
    var superseded = false;
    final board = _board!;
    final tags = _tags;
    var highest = 0;
    final filtered = <FilterReason, int>{};
    try {
      var accepted = <MediaPost>[];
      var currentPage = page;
      var lastFetchedPage = page;
      for (
        var attempt = 0;
        attempt < 3 && accepted.length < _settings.batchSize;
        attempt++
      ) {
        final raw = await _fetchFeedPage(_board!, currentPage, generation);
        if (generation != _generation) return;
        lastFetchedPage = currentPage;
        if (raw.isEmpty) {
          _hasMore = false;
          break;
        }
        final parsed = raw.map(MediaPost.fromMap).toList(growable: false);
        for (final post in parsed) {
          if (post.id > highest) highest = post.id;
        }
        final incoming = <MediaPost>[];
        for (final post in parsed) {
          final reason = _filterReason(post, board, tags);
          if (reason == null) {
            incoming.add(post);
          } else {
            filtered[reason] = (filtered[reason] ?? 0) + 1;
          }
        }
        final seen = {
          ...(reset ? const <String>[] : _posts.map(_postKey)),
          ...accepted.map(_postKey),
        };
        accepted.addAll(incoming.where((post) => seen.add(_postKey(post))));
        currentPage++;
        // Sankaku deliberately returns short batches when some records have
        // no accessible media. Show usable posts now instead of multiplying
        // the native page search to fill the configured batch size.
        if (_board!.isSankakuFamily && accepted.isNotEmpty) break;
      }
      if (generation != _generation) return;
      _page = lastFetchedPage;
      if (accepted.length >= _settings.batchSize) _hasMore = true;
      _posts = [...(reset ? const <MediaPost>[] : _posts), ...accepted];
      final counts = reset ? <FilterReason, int>{} : {..._filtered};
      for (final entry in filtered.entries) {
        counts[entry.key] = (counts[entry.key] ?? 0) + entry.value;
      }
      _filtered = Map.unmodifiable(counts);
      _boardIssues.remove(board);
      if (reset) _markSavedSearch(board, tags, highest);
    } on RequestCancelledException {
      // A newer feed request superseded this one natively. A newer
      // generation discards it anyway; within this generation the newer
      // load owns the loading state.
      superseded = true;
    } catch (error) {
      if (generation == _generation) {
        _error = _friendly(error);
        if (error is RateLimitedException) {
          _retryAt = DateTime.now().add(
            error.retryAfter ?? const Duration(seconds: 15),
          );
        }
      }
      _noteBoardIssue(board, error);
    } finally {
      if (generation == _generation && !superseded) {
        _loading = false;
        notifyListeners();
      }
    }
  }

  /// Fetches a feed page as a `feed` request, which cancels the previous
  /// feed request natively. A stale [generation] (for example after a
  /// session renewal) sends nothing, so it cannot cancel a newer feed.
  Future<List<Map<String, dynamic>>> _fetchFeedPage(
    Board board,
    int page,
    int generation,
  ) {
    Future<List<Map<String, dynamic>>> fetch() =>
        _withSession(board, (credentials) async {
          if (generation != _generation) return const [];
          return _repository.fetch(
            board: board,
            tags: _queryTags(signedIn: credentials != null),
            limit: _settings.batchSize,
            page: page,
            random: _tags.isEmpty,
            randomSeed: _randomSeed,
            credentials: credentials,
            feed: true,
          );
        });
    return fetch().catchError((Object error) {
      // A signed-in Sankaku search hit the account's limit: remember it and
      // retry once with the exclusions trimmed to fit.
      final limit = (error as TagLimitException).limit;
      final signedIn = _credentialsByBoard[board] != null;
      final before = _queryTags(signedIn: signedIn);
      if (board != Board.sankaku ||
          !signedIn ||
          limit == null ||
          limit == _sankakuSignedInTagLimit) {
        throw error;
      }
      _sankakuSignedInTagLimit = limit;
      if (listEquals(before, _queryTags(signedIn: signedIn))) throw error;
      return fetch();
    }, test: (error) => error is TagLimitException);
  }

  List<String> _queryTags({bool signedIn = false}) =>
      _queryTagsFor(_board, _tags, signedIn: signedIn);

  /// The provider query for [tags] on [board]: the user's tags plus rating
  /// and blocked-tag exclusions within the website's tag budget.
  List<String> _queryTagsFor(
    Board? board,
    List<String> userTags, {
    bool signedIn = false,
  }) {
    final tags = providerSyntax(
      board,
      _policy.sanitize(userTags, board: board).tags,
    );
    final exclusions = [
      ..._settings.blacklistFor(board).map((tag) => '-$tag'),
      if (_excludesAiOn(board)) '-${_aiTagFor(board)}',
    ];
    final rating = _providerRatingTag(board);
    // Anonymous Sankaku searches allow four counted tags: ordinary tags,
    // negated or not, plus rating:q/rating:e (order:, rating:s and other
    // metatags are free). Exclusions are rejected unless a positive tag is
    // present, so the unfiltered feed relies on local filtering instead.
    // Signed-in searches allow more; their limit is learned on refusal.
    // Idol Complex uses the same API and is treated the same way.
    if (board?.isSankakuFamily == true) {
      final query = [...tags, ?rating];
      final hasPositive = tags.any(
        (tag) => _isOrdinaryTag(tag) && !tag.startsWith('-'),
      );
      final limit = signedIn ? _sankakuSignedInTagLimit : 4;
      final budget = limit == null
          ? exclusions.length
          : (limit - query.where(_countsTowardSankakuLimit).length).clamp(
              0,
              limit,
            );
      return [...query, if (hasPositive) ...exclusions.take(budget)];
    }
    // Anonymous Danbooru searches accept only two ordinary tags. Keep the
    // user's search intact and let the local filter enforce any remaining
    // blacklist/no-AI exclusions instead of turning a valid query into a
    // provider-side "too many tags" error. AIBooru runs Danbooru with a
    // four-tag limit.
    if (board == Board.danbooru || board == Board.aibooru) {
      final limit = board == Board.aibooru ? 4 : 2;
      final ordinary = tags.where(_isOrdinaryTag).length;
      final budget = (limit - ordinary).clamp(0, limit);
      return [...tags, ?rating, ...exclusions.take(budget)];
    }
    return [...tags, ?rating, ...exclusions];
  }

  /// The user's [tags] in [board]'s search syntax. `-tag` excludes on every
  /// website. Danbooru-style boards take `~a ~b` (either tag) as typed;
  /// Gelbooru 0.2 boards need it grouped: `{a ~ b}`, or `( a ~ b )` on
  /// Rule34. A lone `~tag` is a plain required tag there.
  @visibleForTesting
  static List<String> providerSyntax(Board? board, List<String> tags) {
    if (board?.usesGelbooruSyntax != true) return tags;
    final either = [
      for (final tag in tags)
        if (tag.startsWith('~') && tag.length > 1) tag.substring(1),
    ];
    if (either.isEmpty) return tags;
    final group = either.length == 1
        ? either.single
        : board == Board.rule34
        ? '( ${either.join(' ~ ')} )'
        : '{${either.join(' ~ ')}}';
    // The group takes the place of the first `~` tag.
    final result = <String>[];
    var placed = false;
    for (final tag in tags) {
      if (!tag.startsWith('~')) {
        result.add(tag);
      } else if (!placed) {
        result.add(group);
        placed = true;
      }
    }
    return result;
  }

  /// The `rating:` tag sent to [board] when the selected ratings that exist
  /// there come down to one (General and Sensitive is General alone on a
  /// website without sensitive); null leaves ratings to the local filter.
  String? _providerRatingTag(Board? board) {
    if (board == null || board.usesGelbooruSyntax || !board.hasRatings) {
      return null;
    }
    final values = {
      for (final rating in _settings.selectedRatings) board.ratingQuery(rating),
    }..remove(null);
    return values.length == 1 ? 'rating:${values.single}' : null;
  }

  /// Tells the user, once, that the AI-only [board] ignores the no-AI
  /// setting, when it is chosen or restored at startup.
  void _noteIgnoredAiSetting(Board? board) {
    if (board == null ||
        !board.isAiBoard ||
        !_settings.excludeAi ||
        _settings.excludesAiOn(board) ||
        _settings.aiNoticeShown) {
      return;
    }
    _notice =
        '${board.label} only hosts AI-generated posts, so the "No AI-generated posts" setting is ignored here.';
    unawaited(
      _enqueueSettingsUpdate(() async {
        if (_settings.aiNoticeShown) return;
        final next = _settings.copyWith(aiNoticeShown: true);
        try {
          await _store.saveSettings(next);
        } catch (_) {
          return;
        }
        _settings = next;
      }),
    );
  }

  /// Whether the no-AI setting applies on [board]; exempt boards ignore it.
  bool _excludesAiOn(Board? board) => _settings.excludesAiOn(board);

  bool _isOrdinaryTag(String value) {
    final tag = value.startsWith('-') ? value.substring(1) : value;
    return tag.isNotEmpty && !tag.contains(':');
  }

  bool _countsTowardSankakuLimit(String value) {
    final tag = value.toLowerCase();
    return _isOrdinaryTag(tag) ||
        const {
          'rating:q',
          'rating:questionable',
          'rating:e',
          'rating:explicit',
        }.contains(tag);
  }

  /// The provider's tag for AI-generated media.
  String _aiTagFor(Board? board) =>
      board?.isSankakuFamily == true ? 'ai-created' : 'ai_generated';

  bool _allowed(MediaPost post) => _allowedOn(post, _board, _tags);

  /// The local no-AI, blocked-tag, uploader, rating, and hidden-post checks
  /// for [post] on [board], plus the exclusions (`-tag`) in [query], which
  /// some websites skip or name differently.
  bool _allowedOn(
    MediaPost post,
    Board? board, [
    List<String> query = const [],
  ]) => _filterReason(post, board, query) == null;

  /// Why [_allowedOn] leaves [post] out, or null when it is shown.
  FilterReason? _filterReason(
    MediaPost post,
    Board? board, [
    List<String> query = const [],
  ]) {
    if (board != null && !_policy.allowsPost(board, post)) {
      return FilterReason.policy;
    }
    if (excludedByQuery(post.tags, query)) return FilterReason.excluded;
    final aiTag = _aiTagFor(board);
    if (_excludesAiOn(board) &&
        post.tags.any((tag) => _normalize(tag) == aiTag)) {
      return FilterReason.ai;
    }
    final blocked = _settings.blacklistFor(board);
    if (blocked.isNotEmpty) {
      final tags = post.tags.map(_normalize).toSet();
      if (blocked.any((tag) => tags.contains(_normalize(tag)))) {
        return FilterReason.blocked;
      }
    }
    if (_settings.hidesUploader(board, post.uploader)) {
      return FilterReason.uploader;
    }
    if (board?.hasRatings != false && !_ratingAllowed(post)) {
      return FilterReason.rating;
    }
    if (isHidden(post, board: board)) return FilterReason.hidden;
    return null;
  }

  static final _tagSeparators = RegExp(r'[\s_-]+');
  static final _tagQualifier = RegExp(r'^(.+?)_\([^()]*\)$');

  /// Whether [postTags] include a tag that [query] excludes (`-tag`).
  /// Websites name tags differently, so names match ignoring case and
  /// whether words are joined by spaces, hyphens, or underscores, and
  /// ignoring a trailing `_(qualifier)` on either side: `-hu_tao` also
  /// excludes `hu_tao_(genshin_impact)`, and the reverse. Wildcard
  /// exclusions are left to the website.
  @visibleForTesting
  static bool excludedByQuery(Iterable<String> postTags, List<String> query) {
    final excluded = {
      for (final tag in query)
        if (tag.startsWith('-') && !tag.contains('*'))
          _looseTag(tag.substring(1)),
    }..remove('');
    if (excluded.isEmpty) return false;
    final tags = postTags.map(_looseTag).toSet();
    final unqualified = tags.map(_unqualified).toSet();
    return excluded.any(
      (tag) =>
          tags.contains(tag) ||
          unqualified.contains(tag) ||
          tags.contains(_unqualified(tag)),
    );
  }

  static String _looseTag(String tag) =>
      tag.trim().toLowerCase().replaceAll(_tagSeparators, '_');

  static String _unqualified(String tag) =>
      _tagQualifier.firstMatch(tag)?.group(1) ?? tag;

  Rating? _postRating(MediaPost post) => RatingInfo.parse(post.rating);
  bool _ratingAllowed(MediaPost post) {
    if (_settings.selectedRatings.length == Rating.values.length) return true;
    final rating = _postRating(post);
    return rating != null && _settings.selectedRatings.contains(rating);
  }

  SavedPost _saved(MediaPost post, Board? board) => SavedPost(
    board: board ?? _board ?? Board.safebooru,
    post: post,
  ).sanitized();
  // identity already strips credentials, so it needs no sanitized copy.
  String _identity(MediaPost post, Board? board) =>
      SavedPost(board: board ?? _board ?? Board.safebooru, post: post).identity;
  String _postKey(MediaPost post) => _identity(post, _board);
  void _setFavorites(List<SavedPost> value) {
    _favoritePosts = value;
    _favoriteIds = {for (final saved in value) saved.identity};
  }

  void _setHidden(List<SavedPost> value) {
    _hiddenPosts = value;
    _hiddenIds = {for (final saved in value) saved.identity};
  }

  void _setDownloads(List<DownloadRecord> value) {
    _downloadRecords = value;
    _downloadsById = {
      for (final record in value) record.saved.identity: record,
    };
  }

  static bool _mediaExpired(MediaPost post) {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    for (final value in [post.url, post.previewUrl]) {
      final query = Uri.tryParse(value)?.queryParameters ?? const {};
      final expiry = int.tryParse(query['e'] ?? query['expires'] ?? '');
      // Refresh slightly early so a URL does not expire mid-download.
      if (expiry != null && now >= expiry - 120) return true;
    }
    return false;
  }

  void _queueMediaRefresh(SavedPost saved) {
    final key = saved.identity;
    final now = DateTime.now();
    final last = _refreshAttempts[key];
    if (last != null && now.difference(last) < const Duration(minutes: 5)) {
      return;
    }
    _refreshAttempts[key] = now;
    _refreshQueue[key] = saved;
    if (_refreshScheduled) return;
    _refreshScheduled = true;
    // A separate task batches every post queued by the current build and
    // keeps notifyListeners out of the build phase.
    Future<void>(_refreshExpiredMedia);
  }

  /// [post] with media URLs that can be streamed now. Sankaku's signed URLs
  /// expire about an hour after a fetch and then answer 403, so a player
  /// must not start from one that is (nearly) expired; such a post is looked
  /// up again first. [force] looks it up even when the URLs look current,
  /// for a stream that failed anyway. Other boards, and failed lookups,
  /// return the URLs [displayPost] would.
  Future<MediaPost> streamablePost(
    MediaPost post, {
    required Board board,
    bool force = false,
  }) async {
    final ready = displayReady(SavedPost(board: board, post: post));
    if (!board.isSankakuFamily || !ready.post.hasId) return ready.post;
    if (!force && !_mediaExpired(ready.post)) return ready.post;
    final key = ready.identity;
    final lookup = _mediaLookups[key] ??= _lookUpMedia(board, [ready])
        .whenComplete(
          // A block body: returning the removed future would await itself.
          () {
            _mediaLookups.remove(key);
          },
        );
    if (await lookup) notifyListeners();
    return displayReady(SavedPost(board: board, post: post)).post;
  }

  /// Fetches [batch] (one board's posts) again and keeps their current
  /// media URLs in [_refreshedMedia]; whether any arrived.
  Future<bool> _lookUpMedia(Board board, List<SavedPost> batch) async {
    final wanted = {for (final saved in batch) saved.identity};
    var changed = false;
    try {
      final raw = await _withSession(
        board,
        (credentials) => _repository.fetch(
          board: board,
          tags: ['id:${batch.map((saved) => saved.post.displayId).join(',')}'],
          limit: batch.length,
          page: 0,
          random: false,
          credentials: credentials,
        ),
      );
      for (final fresh in raw.map(MediaPost.fromMap)) {
        final identity = SavedPost(board: board, post: fresh).identity;
        if (!wanted.contains(identity)) continue;
        _refreshedMedia.remove(identity);
        _refreshedMedia[identity] = fresh;
        changed = true;
      }
    } catch (_) {
      // Keep the stored URLs; the post is retried after the cooldown.
    }
    return changed;
  }

  Future<void> _refreshExpiredMedia() async {
    _refreshScheduled = false;
    final queued = _refreshQueue.values.toList(growable: false);
    _refreshQueue.clear();
    var changed = false;
    for (final board in queued.map((saved) => saved.board).toSet()) {
      final posts = queued.where((saved) => saved.board == board).toList();
      for (var start = 0; start < posts.length; start += 40) {
        final batch = posts.skip(start).take(40).toList(growable: false);
        if (await _lookUpMedia(board, batch)) changed = true;
      }
    }
    while (_refreshedMedia.length > 500) {
      _refreshedMedia.remove(_refreshedMedia.keys.first);
    }
    if (_refreshAttempts.length > 1000) {
      _refreshAttempts.removeWhere(
        (_, time) =>
            DateTime.now().difference(time) >= const Duration(minutes: 5),
      );
    }
    if (changed) notifyListeners();
  }

  String _normalize(String value) =>
      value.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
  void _clearResults() {
    _posts = const [];
    _page = -1;
    _hasMore = true;
    _filtered = const {};
  }

  /// Remembers that [board] failed recently, for the website list's status
  /// badges. Errors about the search itself or the session say nothing
  /// about the website.
  void _noteBoardIssue(Board board, Object error) {
    final issue = switch (error) {
      RateLimitedException() => BoardIssue.rateLimited,
      ApiOffException() => BoardIssue.apiOff,
      TagLimitException() ||
      AuthExpiredException() ||
      SignInRejectedException() ||
      RequestCancelledException() => null,
      _ => BoardIssue.unreachable,
    };
    if (issue != null) _boardIssues[board] = (issue, DateTime.now());
  }

  void _invalidate() {
    _generation++;
    _autocompleteGeneration++;
    _loading = false;
  }

  String _friendly(Object error) => _friendlyFor(_board, error);

  String _friendlyFor(Board? board, Object error) {
    if (error is TagLimitException && board != null) {
      final limit = error.limit == null
          ? 'fewer tags'
          : 'up to ${error.limit} tags';
      final hint = board.supportsSignIn && _credentialsByBoard[board] == null
          ? ' Sign in from Settings to search with more tags.'
          : '';
      return '${board.label} allows $limit per search, including rating and excluded tags.$hint';
    }
    if (error is RateLimitedException) {
      final seconds = error.retryAfter?.inSeconds ?? 0;
      final wait = seconds > 1 ? 'about $seconds seconds' : 'a moment';
      return '${board?.label ?? 'This website'} is busy or limiting requests. Wait $wait, then try again.';
    }
    if (error is EditionBoardException) {
      return '${error.board.label} is not available in this edition.';
    }
    if (error is ApiOffException) {
      return '${board?.label ?? 'This website'} has switched off its API, so BooruPlus cannot load it right now. Try again later or choose another website.';
    }
    return 'Unable to load ${board?.label ?? 'the selected board'}. Check your connection and search tag limits. If this website needs an API key, reconnect in Settings.';
  }
}

/// Why the local filters left a post out of the feed.
enum FilterReason {
  /// A tag the search excludes (`-tag`).
  excluded,
  ai,
  blocked,
  uploader,
  rating,
  hidden,

  /// The edition's fixed content rules (Play edition).
  policy;

  String get label => switch (this) {
    excluded => 'Excluded by the search',
    ai => 'AI-generated',
    blocked => 'Blocked tags',
    uploader => 'Hidden uploaders',
    rating => 'Rating filter',
    hidden => 'Hidden posts',
    policy => 'Content rules',
  };
}

/// A recent problem reaching a website; see [AppState.boardIssue].
enum BoardIssue {
  rateLimited,
  apiOff,
  unreachable;

  String get label => switch (this) {
    rateLimited => 'Limiting requests',
    apiOff => 'API switched off',
    unreachable => 'Not reachable recently',
  };
}

/// The feed as it was before a search, from [AppState.snapshotFeed].
class FeedSnapshot {
  const FeedSnapshot._({
    required this.board,
    required this.tags,
    required this.posts,
    required this.page,
    required this.hasMore,
    required this.randomSeed,
  });
  final Board board;
  final List<String> tags;
  final List<MediaPost> posts;
  final int page;
  final bool hasMore;
  final int? randomSeed;
}

/// One search on several websites at once, merged into a single feed.
/// Each website keeps its own page, tag budget, and error, and a newer
/// search discards responses from an older one. It never sends `feed`, so
/// it does not cancel the main feed's requests.
class MultiSiteSearch extends ChangeNotifier {
  MultiSiteSearch._(this._app);
  final AppState _app;
  static const _pageSize = 40;

  List<String> _tags = const [];
  List<Board> _boards = const [];
  // Websites switched on; results from the others stay fetched but hidden.
  Set<Board> _enabled = const {};
  List<SavedPost> _results = const [];
  List<SavedPost>? _visible;
  final Map<Board, int> _pages = {};
  final Set<Board> _exhausted = {};
  final Map<Board, String> _errors = {};
  final Set<String> _seen = {};
  int _generation = 0;
  bool _loading = false;
  bool _disposed = false;

  List<String> get tags => _tags;
  List<Board> get boards => _boards;

  /// Fetched results from the websites currently switched on.
  List<SavedPost> get results => _visible ??= List.unmodifiable(
    _results.where((saved) => _enabled.contains(saved.board)),
  );
  bool get loading => _loading;

  /// Why a switched-on website stopped returning results, by website.
  Map<Board, String> get errors => Map.unmodifiable({
    for (final entry in _errors.entries)
      if (_enabled.contains(entry.key)) entry.key: entry.value,
  });
  bool get hasMore => _boards.any(_active);
  bool _active(Board board) =>
      _enabled.contains(board) &&
      !_exhausted.contains(board) &&
      !_errors.containsKey(board);

  Future<void> search(List<String> tags, Iterable<Board> boards) async {
    _generation++;
    _tags = List.unmodifiable(
      tags.map((tag) => tag.trim()).where((tag) => tag.isNotEmpty),
    );
    _boards = List.unmodifiable(boards.where(_app.canOpen));
    _enabled = _boards.toSet();
    _results = const [];
    _visible = null;
    _pages.clear();
    _exhausted.clear();
    _errors.clear();
    _seen.clear();
    _loading = false;
    _notify();
    await loadMore();
  }

  Future<void> loadMore() async {
    final boards = _boards.where(_active).toList(growable: false);
    if (_loading || boards.isEmpty) return;
    final generation = _generation;
    _loading = true;
    _notify();
    final batches = await Future.wait(
      boards.map((board) => _fetch(board, generation)),
    );
    if (generation != _generation || _disposed) return;
    // Interleave so every website's newest posts appear near the top.
    final merged = <SavedPost>[];
    for (var i = 0; ; i++) {
      var added = false;
      for (final batch in batches) {
        if (i < batch.length) {
          merged.add(batch[i]);
          added = true;
        }
      }
      if (!added) break;
    }
    _results = [..._results, ...merged];
    _visible = null;
    _loading = false;
    _notify();
    // A website switched on while this page loaded has not been asked yet.
    if (_boards.any((board) => _active(board) && !_pages.containsKey(board))) {
      await loadMore();
    }
  }

  /// Switches websites on or off for the current search without starting
  /// over. Results already fetched from a website switched off are hidden
  /// (and come back if it is switched on again); loading more asks only the
  /// websites switched on. A website not yet in the search joins it from
  /// its first page.
  Future<void> setEnabled(Iterable<Board> boards) async {
    final enabled = boards.where(_app.canOpen).toSet();
    _enabled = enabled;
    final added = enabled.where((board) => !_boards.contains(board));
    if (added.isNotEmpty) _boards = List.unmodifiable([..._boards, ...added]);
    _visible = null;
    _notify();
    if (_tags.isEmpty) return;
    // Fetch when a website has not been asked yet, or when hiding left
    // nothing to show.
    final unasked = _boards.any(
      (board) => _active(board) && !_pages.containsKey(board),
    );
    if (unasked || results.isEmpty) await loadMore();
  }

  Future<List<SavedPost>> _fetch(Board board, int generation) async {
    final page = (_pages[board] ?? -1) + 1;
    try {
      final raw = await _app._withSession(
        board,
        (credentials) => _app._repository.fetch(
          board: board,
          tags: _app._queryTagsFor(board, _tags, signedIn: credentials != null),
          limit: _pageSize,
          page: page,
          random: false,
          credentials: credentials,
        ),
      );
      if (generation != _generation) return const [];
      _pages[board] = page;
      if (raw.isEmpty) {
        _exhausted.add(board);
        return const [];
      }
      return raw
          .map(MediaPost.fromMap)
          .where((post) => _app._allowedOn(post, board, _tags))
          .map((post) => SavedPost(board: board, post: post))
          .where((saved) => _seen.add(saved.identity))
          .toList(growable: false);
    } catch (error) {
      if (generation == _generation) {
        _errors[board] = _app._friendlyFor(board, error);
      }
      return const [];
    }
  }

  /// The search as it is now, so back can return to it without searching
  /// again; null before the first search.
  MultiSiteSearchSnapshot? snapshot() => _tags.isEmpty
      ? null
      : MultiSiteSearchSnapshot._(
          tags: _tags,
          boards: _boards,
          results: _results,
          pages: Map.unmodifiable(_pages),
          exhausted: Set.unmodifiable(_exhausted),
          errors: Map.unmodifiable(_errors),
        );

  /// Returns to [snapshot]: newer responses are discarded, the websites
  /// switched on now ([boards]) apply, and the local filters run again,
  /// since settings or hidden posts may have changed meanwhile.
  Future<void> restore(
    MultiSiteSearchSnapshot snapshot,
    Iterable<Board> boards,
  ) async {
    _generation++;
    _tags = snapshot.tags;
    _boards = snapshot.boards;
    _results = List.unmodifiable(
      snapshot.results.where(
        (saved) => _app._allowedOn(saved.post, saved.board, _tags),
      ),
    );
    _visible = null;
    _pages
      ..clear()
      ..addAll(snapshot.pages);
    _exhausted
      ..clear()
      ..addAll(snapshot.exhausted);
    _errors
      ..clear()
      ..addAll(snapshot.errors);
    _seen
      ..clear()
      ..addAll(snapshot.results.map((saved) => saved.identity));
    _loading = false;
    await setEnabled(boards);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    super.dispose();
  }
}

/// A [MultiSiteSearch] as it was, from [MultiSiteSearch.snapshot].
class MultiSiteSearchSnapshot {
  const MultiSiteSearchSnapshot._({
    required this.tags,
    required this.boards,
    required this.results,
    required this.pages,
    required this.exhausted,
    required this.errors,
  });
  final List<String> tags;
  final List<Board> boards;
  final List<SavedPost> results;
  final Map<Board, int> pages;
  final Set<Board> exhausted;
  final Map<Board, String> errors;
}

/// Which booruShorts tab a [ShortsFeed] fills.
enum ShortsMode {
  /// Random videos, ordered by the viewer's interests once there are some.
  forYou,

  /// Newest videos with the followed tags, in the websites' order.
  following,
}

/// The booruShorts feed: videos from several websites, merged into one
/// list. Each Shorts tag is its own stream per website (any tag matches),
/// combined with the website's video query, so every request stays within
/// the website's tag budget. Like [MultiSiteSearch] it keeps its own
/// generation and never sends `feed`, so it does not cancel the main feed's
/// requests.
///
/// Fetched videos wait in a pool. Without interests they move to the feed
/// in the order they arrived; with interests ([ShortsProfile]) a few at a
/// time are picked by [ShortsRanker], so feedback changes what comes next
/// within a few videos, and up to three liked tags get streams of their
/// own.
class ShortsFeed extends ChangeNotifier {
  ShortsFeed._(this._app, {Random? random}) : _random = random ?? Random();
  final AppState _app;
  final Random _random;
  static const _pageSize = 40;
  // Streams asked per round, so many tags times many websites do not fire
  // dozens of requests at once.
  static const _perRound = 6;
  // Videos moved from the pool to the feed at a time while ranking.
  static const _chunk = 5;
  // The pool is refilled once fewer unseen videos than this wait in it.
  static const _refillAt = 20;
  static const _interestStreams = 3;

  ShortsMode _mode = ShortsMode.forYou;
  bool _ranked = false;
  late ShortsRanker _ranker = ShortsRanker(
    _app._shortsProfile,
    random: _random,
  );
  List<String> _tags = const [];
  List<String> _interestTags = const [];
  List<Board> _boards = const [];
  List<(Board, String?)> _streams = const [];
  List<SavedPost> _posts = const [];
  List<SavedPost> _pool = [];
  final Set<String> _explored = {};
  final Map<(Board, String?), int> _pages = {};
  final Set<(Board, String?)> _exhausted = {};
  final Map<(Board, String?), String> _errors = {};
  // Pages in a row that added nothing playable, by stream.
  final Map<(Board, String?), int> _barren = {};
  final Set<String> _seen = {};
  int _seed = 0;
  bool _retryPending = false;
  int _cursor = 0;
  int _generation = 0;
  bool _loading = false;
  bool _disposed = false;

  ShortsMode get mode => _mode;

  /// The tags this feed matches (any of them); empty for every video.
  List<String> get tags => _tags;
  List<Board> get boards => _boards;
  List<SavedPost> get posts => _posts;
  bool get loading => _loading;
  bool get hasMore => _pool.isNotEmpty || _streams.any(_active);

  /// Whether videos are ordered by the viewer's interests this session.
  bool get personalized => _ranked;

  /// Liked tags asked for in streams of their own this session.
  List<String> get interestTags => _interestTags;

  /// Whether [saved] was picked at random rather than for its interests.
  bool explored(SavedPost saved) => _explored.contains(saved.identity);

  /// Why a website stopped returning videos, by website.
  Map<Board, String> get errors => Map.unmodifiable({
    for (final entry in _errors.entries) entry.key.$1: entry.value,
  });

  bool _active((Board, String?) stream) =>
      !_exhausted.contains(stream) && !_errors.containsKey(stream);

  ShortsProfile get _profile => _app._shortsProfile;

  /// Starts over with videos matching any of [tags] on [boards]. Boards
  /// without video are skipped. The Following tab without [tags] has
  /// nothing to show.
  Future<void> start({
    required List<String> tags,
    required Iterable<Board> boards,
    ShortsMode mode = ShortsMode.forYou,
  }) async {
    _generation++;
    _mode = mode;
    _ranked =
        mode == ShortsMode.forYou &&
        _app.settings.shortsPersonalized &&
        !_profile.isEmpty;
    _ranker = ShortsRanker(_profile, random: _random);
    _tags = List.unmodifiable(
      tags.map((tag) => tag.trim()).where((tag) => tag.isNotEmpty).toSet(),
    );
    _boards = List.unmodifiable(
      boards.where((board) => board.hasShorts && _app.canOpen(board)),
    );
    _interestTags = _ranked && _tags.isEmpty
        ? List.unmodifiable(_profile.topTags(_interestStreams))
        : const [];
    _streams = mode == ShortsMode.following && _tags.isEmpty
        ? const []
        : List.unmodifiable([
            for (final board in _boards)
              if (_tags.isEmpty)
                (board, null)
              else
                for (final tag in _tags) (board, tag),
            for (final tag in _interestTags)
              for (final board in _boards) (board, tag),
          ]);
    _posts = const [];
    _pool = [];
    _explored.clear();
    _pages.clear();
    _exhausted.clear();
    _errors.clear();
    _barren.clear();
    _seen.clear();
    _seed = Random().nextInt(1 << 31);
    _retryPending = false;
    _cursor = 0;
    _loading = false;
    _notify();
    await loadMore();
  }

  /// The feed as it is now, for [restore] after a detour such as a tag
  /// filter.
  ShortsFeedSnapshot snapshot() => ShortsFeedSnapshot._(
    mode: _mode,
    ranked: _ranked,
    ranker: _ranker,
    tags: _tags,
    interestTags: _interestTags,
    boards: _boards,
    streams: _streams,
    posts: _posts,
    pool: List.of(_pool),
    explored: Set.of(_explored),
    pages: Map.of(_pages),
    exhausted: Set.of(_exhausted),
    errors: Map.of(_errors),
    barren: Map.of(_barren),
    seen: Set.of(_seen),
    seed: _seed,
    cursor: _cursor,
  );

  /// Returns to [snapshot], dropping any load in progress. Videos muted
  /// since then leave the pool.
  void restore(ShortsFeedSnapshot snapshot) {
    _generation++;
    _mode = snapshot.mode;
    _ranked = snapshot.ranked;
    _ranker = snapshot.ranker;
    _tags = snapshot.tags;
    _interestTags = snapshot.interestTags;
    _boards = snapshot.boards;
    _streams = snapshot.streams;
    _posts = snapshot.posts;
    _pool = List.of(snapshot.pool)..removeWhere(_profile.isMuted);
    _explored
      ..clear()
      ..addAll(snapshot.explored);
    _pages
      ..clear()
      ..addAll(snapshot.pages);
    _exhausted
      ..clear()
      ..addAll(snapshot.exhausted);
    _errors
      ..clear()
      ..addAll(snapshot.errors);
    _barren
      ..clear()
      ..addAll(snapshot.barren);
    _seen
      ..clear()
      ..addAll(snapshot.seen);
    _seed = snapshot.seed;
    _cursor = snapshot.cursor;
    _retryPending = false;
    _loading = false;
    _notify();
  }

  /// Asks the websites that stopped with an error again.
  Future<void> retry() async {
    if (_errors.isEmpty) return;
    // A round in progress could report the same errors again; retry once
    // it finishes.
    if (_loading) {
      _retryPending = true;
      return;
    }
    _errors.clear();
    _notify();
    await loadMore();
  }

  /// Shows the next videos waiting in the pool, and fetches more once the
  /// pool runs low.
  Future<void> loadMore() async {
    final committed = _commit();
    if (committed) _notify();
    if (_loading || !_streams.any(_active) || _fresh >= _refillAt) return;
    final generation = _generation;
    _loading = true;
    _notify();
    // A round can come back with nothing playable (all filtered out); ask
    // the next streams instead of stalling at the end of the list.
    var added = 0;
    for (var round = 0; round < 3 && added == 0; round++) {
      final streams = _nextStreams();
      if (streams.isEmpty) break;
      final batches = await Future.wait(
        streams.map((stream) => _fetch(stream, generation)),
      );
      if (generation != _generation || _disposed) return;
      // Interleave so the websites and tags mix.
      final merged = <SavedPost>[];
      final accepted = List.filled(batches.length, 0);
      for (var i = 0; ; i++) {
        var any = false;
        for (var b = 0; b < batches.length; b++) {
          final batch = batches[b];
          if (i >= batch.length) continue;
          any = true;
          if (_accept(batch[i])) {
            merged.add(batch[i]);
            // While ranking, videos already watched wait at the back and
            // do not keep a stream going.
            if (!_ranked || !_profile.hasSeen(batch[i])) accepted[b]++;
          }
        }
        if (!any) break;
      }
      // A stream whose pages keep adding nothing playable (all filtered
      // out or already shown) is treated as finished, so the end of the
      // list cannot keep asking forever.
      for (var b = 0; b < streams.length; b++) {
        final stream = streams[b];
        if (!_pages.containsKey(stream) || !_active(stream)) continue;
        if (accepted[b] > 0) {
          _barren.remove(stream);
        } else if ((_barren[stream] = (_barren[stream] ?? 0) + 1) >= 2) {
          _exhausted.add(stream);
        }
      }
      _pool.addAll(merged);
      added += accepted.fold(0, (sum, count) => sum + count);
    }
    _loading = false;
    if (!committed || !_ranked) _commit();
    _notify();
    if (_retryPending) {
      _retryPending = false;
      await retry();
    }
  }

  /// Unseen videos waiting in the pool.
  int get _fresh => _ranked
      ? _pool.where((saved) => !_profile.hasSeen(saved)).length
      : _pool.length;

  /// Moves the next videos from the pool to the feed: all of them in
  /// arrival order, or the best few while ranking.
  bool _commit() {
    if (_pool.isEmpty) return false;
    final List<SavedPost> next;
    if (_ranked) {
      next = _ranker.take(
        _pool,
        _chunk,
        exploration: _app.settings.shortsExploration,
        recent: _posts.length > 3 ? _posts.sublist(_posts.length - 3) : _posts,
        explored: _explored,
      );
    } else {
      next = _pool;
      _pool = [];
    }
    _posts = List.unmodifiable([..._posts, ...next]);
    return true;
  }

  /// The next streams to ask, rotating through the active ones.
  List<(Board, String?)> _nextStreams() {
    final active = _streams.where(_active).toList(growable: false);
    if (active.length <= _perRound) return active;
    final start = _cursor % active.length;
    _cursor += _perRound;
    return [
      for (var i = 0; i < _perRound; i++) active[(start + i) % active.length],
    ];
  }

  /// Whether [saved] is new to the feed, by identity and, across websites,
  /// by file hash, and not muted (or, while ranking, clearly disliked).
  bool _accept(SavedPost saved) {
    final md5 = saved.post.md5;
    if (_seen.contains(saved.identity) ||
        (md5.isNotEmpty && _seen.contains('md5:$md5'))) {
      return false;
    }
    _seen.add(saved.identity);
    if (md5.isNotEmpty) _seen.add('md5:$md5');
    if (_profile.isMuted(saved)) return false;
    return !_ranked || !_profile.isDisliked(saved);
  }

  /// Learns [signal] from [saved] (see [AppState.learnShorts]); videos
  /// still in the pool are picked with it.
  void feedback(SavedPost saved, ShortsSignal signal, {bool undo = false}) =>
      _app.learnShorts(saved, signal, undo: undo);

  /// Learns from one visit to [saved] (see [AppState.watchedShorts]).
  void watched(SavedPost saved, ShortsWatch watch) =>
      _app.watchedShorts(saved, watch);

  /// Mutes [tag] and drops the videos with it that wait in the pool.
  Future<void> muteTag(String tag) async {
    await _app.muteShortsTag(tag);
    _pool.removeWhere(_profile.isMuted);
  }

  Future<List<SavedPost>> _fetch(
    (Board, String?) stream,
    int generation,
  ) async {
    final (board, tag) = stream;
    final page = (_pages[stream] ?? -1) + 1;
    final query = [...board.shortsVideoQuery!, ?tag];
    final random = _mode == ShortsMode.forYou;
    try {
      final raw = await _app._withSession(
        board,
        (credentials) => _app._repository.fetch(
          board: board,
          tags: _app._queryTagsFor(board, query, signedIn: credentials != null),
          limit: _pageSize,
          page: page,
          random: random,
          randomSeed: random ? _seed : null,
          credentials: credentials,
        ),
      );
      if (generation != _generation) return const [];
      _pages[stream] = page;
      if (raw.isEmpty) {
        _exhausted.add(stream);
        return const [];
      }
      return raw
          .map(MediaPost.fromMap)
          .where(
            (post) =>
                post.isVideo &&
                _app._allowedOn(post, board, query) &&
                _app._settings.shortsContent.allows(_app._postRating(post)),
          )
          .map((post) => SavedPost(board: board, post: post))
          .toList(growable: false);
    } catch (error) {
      if (generation == _generation) {
        _errors[stream] = _app._friendlyFor(board, error);
      }
      return const [];
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    super.dispose();
  }
}

/// A [ShortsFeed] saved by [ShortsFeed.snapshot].
class ShortsFeedSnapshot {
  const ShortsFeedSnapshot._({
    required this.mode,
    required this.ranked,
    required this.ranker,
    required this.tags,
    required this.interestTags,
    required this.boards,
    required this.streams,
    required this.posts,
    required this.pool,
    required this.explored,
    required this.pages,
    required this.exhausted,
    required this.errors,
    required this.barren,
    required this.seen,
    required this.seed,
    required this.cursor,
  });
  final ShortsMode mode;
  final bool ranked;
  final ShortsRanker ranker;
  final List<String> tags, interestTags;
  final List<Board> boards;
  final List<(Board, String?)> streams;
  final List<SavedPost> posts, pool;
  final Set<String> explored, seen;
  final Map<(Board, String?), int> pages, barren;
  final Set<(Board, String?)> exhausted;
  final Map<(Board, String?), String> errors;
  final int seed, cursor;
}

/// What [AppState.importPostLinks] found: the post links read, the posts
/// added to favorites, those already there, and those that could not be
/// found or looked up.
class LinkImportSummary {
  const LinkImportSummary({
    this.source = ImportSource.links,
    required this.links,
    required this.added,
    required this.existing,
    required this.failed,
    this.remaining = 0,
  });
  final ImportSource source;

  /// [remaining]: links left for another import, past the lookup limit.
  final int links, added, existing, failed, remaining;
}

/// What a favorites import read.
enum ImportSource {
  links,
  loliSnatcher,
  boorusama;

  String get label => switch (this) {
    links => 'post links',
    // The Play edition names neither app.
    loliSnatcher =>
      kPlayEdition
          ? "another app's favorites database"
          : 'LoliSnatcher favorites',
    boorusama =>
      kPlayEdition ? "another app's bookmarks" : 'Boorusama bookmarks',
  };
}

/// What [AppState.importBackup] restored.
class BackupSummary {
  const BackupSummary({
    required this.settings,
    required this.favorites,
    required this.hidden,
    this.skipped = 0,
  });
  final bool settings;
  final int favorites, hidden;

  /// Saved posts this edition cannot show, left out of the restore.
  final int skipped;
}

/// Saves settings through [kept] (see `AppState._kept`); everything else
/// goes to [inner] unchanged.
class _KeptSettingsStore implements SettingsStore {
  _KeptSettingsStore(this.inner, this.kept);
  final SettingsStore inner;
  final AppSettings Function(AppSettings) kept;

  @override
  Future<AppSettings> loadSettings() => inner.loadSettings();
  @override
  Future<void> saveSettings(AppSettings settings) =>
      inner.saveSettings(kept(settings));
  @override
  Future<Board?> loadBoard() => inner.loadBoard();
  @override
  Future<void> saveBoard(Board? board) => inner.saveBoard(board);
  @override
  Future<Credentials?> loadCredentials(Board board) =>
      inner.loadCredentials(board);
  @override
  Future<void> saveCredentials(Board board, Credentials credentials) =>
      inner.saveCredentials(board, credentials);
  @override
  Future<void> removeCredentials(Board board) => inner.removeCredentials(board);
}
