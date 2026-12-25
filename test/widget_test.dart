import 'dart:async';
import 'dart:convert';

import 'package:booruplus/core/app_state.dart';
import 'package:booruplus/core/models.dart';
import 'package:booruplus/core/services.dart';
import 'package:booruplus/core/updates.dart';
import 'package:booruplus/main.dart';
import 'package:booruplus/ui/downloads.dart';
import 'package:booruplus/ui/home.dart';
import 'package:booruplus/ui/media_image.dart';
import 'package:booruplus/ui/media_viewer.dart';
import 'package:booruplus/ui/multi_search.dart';
import 'package:booruplus/ui/recently_viewed.dart';
import 'package:booruplus/ui/onboarding.dart';
import 'package:booruplus/ui/search_guide.dart';
import 'package:booruplus/ui/site_catalog.dart';
import 'package:booruplus/ui/tag_input.dart';
import 'package:booruplus/ui/theme.dart';
import 'package:booruplus/ui/settings.dart';
import 'package:booruplus/ui/shorts.dart';
import 'package:booruplus/ui/update_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'core_test.dart' show FakeAccounts, MemoryStore, FakeRepo;

/// Suggests `frieren` for any query and records which website was asked.
class _SuggestingRepo extends FakeRepo {
  _SuggestingRepo() : super(const [[]]);
  final List<Board> boards = [];

  @override
  Future<List<Map<String, dynamic>>> autocomplete({
    required Board board,
    required String query,
    required int limit,
    Credentials? credentials,
  }) async {
    boards.add(board);
    return const [
      {'name': 'frieren', 'category': 'character', 'postCount': 1234},
    ];
  }
}

/// Finds [release] without the network or the Android host.
class _FakeUpdates extends UpdateService {
  _FakeUpdates(this.release);
  final AppRelease? release;
  int checks = 0;

  @override
  Future<InstalledVersion?> installedVersion() async =>
      const InstalledVersion(name: '1.0.0', build: 41);

  @override
  Future<AppRelease?> check() async {
    checks++;
    return release;
  }
}

/// Plays videos without the Android host: each player opens at once (or
/// fails, for [failing] URLs) and can be made to fail later with [fail].
class _FakeVideoPlatform extends VideoPlayerPlatform {
  final List<String> created = [];
  final Set<String> failing = {};
  final Map<int, Duration> positions = {};
  final Set<int> disposed = {};
  final Map<int, StreamController<VideoEvent>> _events = {};

  /// Uses this platform for the rest of the test.
  void install() {
    final previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = this;
    addTearDown(() => VideoPlayerPlatform.instance = previous);
  }

  int playerFor(String url) => created.lastIndexOf(url);

  void fail(int playerId) => _events[playerId]!.addError(
    PlatformException(code: 'VideoError', message: 'decoder reclaimed'),
  );

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = created.length;
    final url = options.dataSource.uri!;
    created.add(url);
    // Without onCancel, cancel() returns a root-zone future that the
    // test's fake async never completes, so dispose would stall.
    final events = _events[id] = StreamController<VideoEvent>(
      onCancel: () async {},
    );
    if (failing.contains(url)) {
      events.addError(
        PlatformException(code: 'VideoError', message: 'unplayable'),
      );
    } else {
      events.add(
        VideoEvent(
          eventType: VideoEventType.initialized,
          duration: const Duration(seconds: 30),
          size: const Size(720, 1280),
        ),
      );
    }
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _events[playerId]!.stream;

  @override
  Future<void> dispose(int playerId) async {
    disposed.add(playerId);
    await _events[playerId]?.close();
  }

  @override
  Future<void> seekTo(int playerId, Duration position) async =>
      positions[playerId] = position;

  @override
  Future<Duration> getPosition(int playerId) async =>
      positions[playerId] ?? Duration.zero;

  @override
  Future<void> setLooping(int playerId, bool looping) async {}

  final List<int> plays = [];

  @override
  Future<void> play(int playerId) async => plays.add(playerId);

  @override
  Future<void> pause(int playerId) async {}

  @override
  Future<void> setVolume(int playerId, double volume) async {}

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}

  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();
}

void main() {
  testWidgets('Sankaku sign-in sheet reports a refused password', (
    tester,
  ) async {
    final store = MemoryStore()..selected = Board.sankaku;
    final accounts = FakeAccounts();
    final state = AppState(
      repository: FakeRepo(const [[]]),
      store: store,
      accounts: accounts,
    );
    await state.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: Scaffold(
          body: AuthenticationSheet(state: state, board: Board.sankaku),
        ),
      ),
    );
    expect(find.text('Sign in to Sankaku Complex'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextField, 'Username or email'),
      'reader',
    );
    await tester.enterText(find.widgetWithText(TextField, 'Password'), 'bad');
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await tester.pumpAndSettle();
    expect(
      find.text('Sign-in failed. Check your username and password.'),
      findsOneWidget,
    );
    expect(accounts.logins, [('reader', 'bad')]);
    expect(store.credentials, isEmpty);
    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('Settings signs in to Sankaku and shows the account', (
    tester,
  ) async {
    final store = MemoryStore()..selected = Board.safebooru;
    final state = AppState(
      repository: FakeRepo(const [[]]),
      store: store,
      accounts: FakeAccounts(
        signInResult: const Credentials(userId: 'reader', apiKey: 'token'),
      ),
    );
    await state.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: SettingsScreen(state: state),
      ),
    );
    final signIn = find.byTooltip('Sign in to Sankaku Complex');
    await tester.scrollUntilVisible(
      signIn,
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(signIn);
    await tester.pumpAndSettle();
    expect(find.text('Not signed in (optional)'), findsOneWidget);
    await tester.tap(signIn);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Username or email'),
      'reader',
    );
    await tester.enterText(find.widgetWithText(TextField, 'Password'), 'pw');
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await tester.pumpAndSettle();
    expect(store.credentials[Board.sankaku]?.apiKey, 'token');
    expect(find.text('Signed in as reader'), findsOneWidget);
    expect(find.byTooltip('Sign out of Sankaku Complex'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('Leaving blocked tags keeps an unfinished tag', (tester) async {
    final store = MemoryStore();
    final state = AppState(repository: FakeRepo(const [[]]), store: store);
    await state.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: SettingsScreen(state: state),
      ),
    );
    await tester.scrollUntilVisible(
      find.text('No blocked tags yet.'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('No blocked tags yet.'));
    await tester.pumpAndSettle();
    // The first field blocks tags on every website.
    await tester.enterText(find.byType(TextField).first, 'blocked_tag');
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Save preferences'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save preferences'));
    await tester.pumpAndSettle();
    expect(store.settings.blacklist, contains('blocked_tag'));
    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets(
    'first launch chooses board, browse, then switches from the site list',
    (tester) async {
      final state = AppState(
        repository: FakeRepo(const [[]]),
        store: MemoryStore(),
      );
      await tester.pumpWidget(BooruPlusApp(state: state));
      await tester.pumpAndSettle();
      expect(find.textContaining('Welcome to BooruPlus!'), findsOneWidget);
      final button = find.text('Explore Safebooru');
      await tester.scrollUntilVisible(button, 350);
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.text('DISCOVER'), findsOneWidget);
      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();
      expect(find.text('Websites'), findsOneWidget);
      await tester.tap(find.text('Danbooru'));
      await tester.pumpAndSettle();
      expect(find.text('Danbooru'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      state.dispose();
    },
  );

  testWidgets('offers a newer release at launch unless the check is off', (
    tester,
  ) async {
    const release = AppRelease(
      tag: 'nightly',
      title: 'Nightly',
      version: '1.0.0',
      build: 42,
      apkUrl:
          'https://github.com/owner/repo/releases/download/nightly/'
          'booruplus-1.0.0-42-uncensored.apk',
      pageUrl: 'https://github.com/owner/repo/releases/tag/nightly',
      notes:
          'Fix Rule34 sign-in\n\nKeeps the user ID.\n\n'
          '${AppRelease.commitEnd}\nBuilt from abc1234.',
    );
    final updates = _FakeUpdates(release);
    final state = AppState(
      repository: FakeRepo(const [[]]),
      store: MemoryStore(),
    );
    await tester.pumpWidget(BooruPlusApp(state: state, updates: updates));
    await tester.pumpAndSettle();
    expect(find.text('An update is available.'), findsOneWidget);
    expect(find.text('Version: 1.0.0 (build 42)'), findsOneWidget);
    expect(find.text('Fix Rule34 sign-in'), findsOneWidget);
    expect(find.text('Keeps the user ID.'), findsOneWidget);
    expect(find.textContaining('Built from'), findsNothing);
    expect(find.text('Update'), findsOneWidget);
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(find.text('An update is available.'), findsNothing);
    expect(updates.checks, 1);
    await tester.pumpWidget(const SizedBox());
    state.dispose();

    final off = _FakeUpdates(release);
    final quiet = AppState(
      repository: FakeRepo(const [[]]),
      store: MemoryStore()..settings = const AppSettings(checkUpdates: false),
    );
    await tester.pumpWidget(BooruPlusApp(state: quiet, updates: off));
    await tester.pumpAndSettle();
    expect(find.text('An update is available.'), findsNothing);
    expect(off.checks, 0);
    await tester.pumpWidget(const SizedBox());
    quiet.dispose();
  });

  testWidgets('space tokenizes tags, preserves partial input, X removes tag', (
    tester,
  ) async {
    var tags = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => TagInput(
              tags: tags,
              onChanged: (value) => setState(() => tags = value),
            ),
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'blue_sky cat partial');
    await tester.pump();
    expect(tags, ['blue_sky', 'cat']);
    expect(find.byType(InputChip), findsNWidgets(2));
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'partial',
    );
    await tester.tap(find.byIcon(Icons.close).first);
    await tester.pump();
    expect(tags, ['cat']);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(tags, ['cat', 'partial']);
  });

  testWidgets('backspace with nothing typed deletes the last chip', (
    tester,
  ) async {
    var tags = ['blue_sky', 'cat'];
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => TagInput(
              tags: tags,
              onChanged: (value) => setState(() => tags = value),
            ),
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'dr');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(tags, ['blue_sky', 'cat']);

    await tester.enterText(find.byType(TextField), '');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(tags, ['blue_sky']);
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(tags, isEmpty);
  });

  testWidgets('onboarding and settings fit a narrow phone with large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final state = AppState(
      repository: FakeRepo(const [[]]),
      store: MemoryStore(),
    );
    await tester.pumpWidget(BooruPlusApp(state: state));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Explore Safebooru'), 350);
    await tester.ensureVisible(find.text('Explore Safebooru'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Explore Safebooru'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Open navigation menu'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Posts per batch'), 250);
    expect(find.text('Posts per batch'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Save preferences'),
      500,
      scrollable: find.byType(Scrollable).first,
      maxScrolls: 200,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('SiteLogo renders exact logo without border by default', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: SiteLogo(Board.safebooru, size: 40)),
      ),
    );
    final siteLogoFinder = find.byType(SiteLogo);
    expect(siteLogoFinder, findsOneWidget);
    final containers = tester.widgetList<Container>(
      find.descendant(of: siteLogoFinder, matching: find.byType(Container)),
    );
    for (final container in containers) {
      final decoration = container.decoration;
      if (decoration is BoxDecoration) {
        expect(decoration.border, isNull);
      }
    }
    expect(
      find.descendant(of: siteLogoFinder, matching: find.byType(SizedBox)),
      findsWidgets,
    );
  });

  testWidgets(
    'SettingsScreen shows top unsaved flair and flavor text when preferences change',
    (tester) async {
      final store = MemoryStore();
      final state = AppState(repository: FakeRepo(const [[]]), store: store);
      await state.initialize();
      await tester.pumpWidget(
        MaterialApp(
          theme: appTheme,
          home: SettingsScreen(state: state),
        ),
      );
      await tester.pumpAndSettle();

      // Initially, no unsaved flair should be present
      expect(
        find.byKey(const ValueKey('unsaved_settings_flair')),
        findsNothing,
      );
      expect(find.text('Unsaved preferences'), findsNothing);

      // Change a slider (e.g. Columns from 3 to 4)
      final slider = find.byType(Slider).first;
      await tester.scrollUntilVisible(
        find.text('Columns'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(slider);
      await tester.pumpAndSettle();

      // Flair and flavor text should now be visible at the top
      expect(
        find.byKey(const ValueKey('unsaved_settings_flair')),
        findsOneWidget,
      );
      expect(find.text('UNSAVED'), findsOneWidget);
      expect(find.text('Unsaved preferences'), findsOneWidget);
      expect(
        find.text('You have unsaved changes. Remember to save before leaving.'),
        findsOneWidget,
      );

      // Save via the top flair's Save button
      final topSaveButton = find.descendant(
        of: find.byKey(const ValueKey('unsaved_settings_flair')),
        matching: find.text('Save'),
      );
      expect(topSaveButton, findsOneWidget);
      await tester.tap(topSaveButton);
      await tester.pumpAndSettle();

      // Settings should be saved in the store
      expect(store.settings.columns, isNot(3));

      // Saving keeps the user on Settings instead of popping the route,
      // which raced a simultaneous back gesture into a black screen.
      expect(find.byType(SettingsScreen), findsOneWidget);
      expect(find.text('Settings saved.'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('unsaved_settings_flair')),
        findsNothing,
      );

      await tester.pumpWidget(const SizedBox());
      state.dispose();
    },
  );

  testWidgets(
    'Learn to search in sidebar is underlined and navigates to SearchGuideScreen',
    (tester) async {
      // The underlined link is in the classic drawer; the compact one has
      // an icon button instead.
      final state = AppState(
        repository: FakeRepo(const [[]]),
        store: MemoryStore()..settings = const AppSettings(classicDrawer: true),
      );
      await state.initialize();
      await state.chooseBoard(Board.safebooru);

      await tester.pumpWidget(BooruPlusApp(state: state));
      await tester.pumpAndSettle();

      // Open navigation drawer
      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();

      // Find 'Learn to search'
      final learnFinder = find.text('Learn to search');
      expect(learnFinder, findsOneWidget);

      // Verify text is underlined
      final textWidget = tester.widget<Text>(learnFinder);
      expect(textWidget.style?.decoration, TextDecoration.underline);

      // Tap 'Learn to search'
      await tester.tap(learnFinder);
      await tester.pumpAndSettle();

      // Verify we are on SearchGuideScreen with Safebooru icon and title
      expect(find.byType(SearchGuideScreen), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.text('Safebooru'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.byType(SiteLogo),
        ),
        findsOneWidget,
      );

      // Verify markdown content rendered
      expect(find.text('Safebooru Search Guide'), findsOneWidget);
      expect(find.text('Basic Tag Search'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      state.dispose();
    },
  );

  testWidgets(
    'autocomplete suggestions show category color and replace the draft',
    (tester) async {
      var tags = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: appTheme,
          home: Scaffold(
            body: TagInput(
              tags: tags,
              onChanged: (value) => tags = value,
              autocomplete: (_) async => const [
                TagSuggestion(
                  name: 'frieren',
                  category: TagCategory.character,
                  postCount: 42,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.enterText(find.byType(TextField), 'frie');
      await tester.pump(const Duration(milliseconds: 280));
      await tester.pump();

      expect(find.text('frieren'), findsOneWidget);
      expect(find.text('Character'), findsOneWidget);
      await tester.tap(find.text('frieren'));
      await tester.pump();
      expect(tags, ['frieren']);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '',
      );
    },
  );

  testWidgets(
    'excluded and either-or drafts suggest the bare tag and keep the prefix',
    (tester) async {
      var tags = <String>[];
      final queries = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: appTheme,
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => TagInput(
                tags: tags,
                onChanged: (value) => setState(() => tags = value),
                autocomplete: (query) async {
                  queries.add(query);
                  return const [
                    TagSuggestion(
                      name: 'frieren',
                      category: TagCategory.character,
                    ),
                  ];
                },
              ),
            ),
          ),
        ),
      );
      await tester.enterText(find.byType(TextField), '-frie');
      await tester.pump(const Duration(milliseconds: 280));
      await tester.pump();
      expect(queries, ['frie']);
      await tester.tap(find.text('frieren'));
      await tester.pump();
      expect(tags, ['-frieren']);

      await tester.enterText(find.byType(TextField), '~frie');
      await tester.pump(const Duration(milliseconds: 280));
      await tester.pump();
      await tester.tap(find.text('frieren').last);
      await tester.pump();
      expect(tags, ['-frieren', '~frieren']);

      // The operator sits in its own box inside the chip, apart from the
      // tag's name; a bare operator is not committed.
      expect(find.byType(InputChip), findsNWidgets(2));
      expect(
        find.descendant(
          of: find.byType(InputChip).first,
          matching: find.text('\u2212'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(InputChip).last,
          matching: find.text('~'),
        ),
        findsOneWidget,
      );
      expect(find.text('frieren', findRichText: true), findsNWidgets(2));
      await tester.enterText(find.byType(TextField), '~ ');
      await tester.pump();
      expect(tags, ['-frieren', '~frieren']);
    },
  );

  testWidgets('result tiles render typed tags with their category color', (
    tester,
  ) async {
    final value = MediaPost.fromMap(
      post(12, tags: ['artist_name'])
        ..['tagDetails'] = [
          {'name': 'artist_name', 'category': 'artist'},
        ],
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: Scaffold(
          body: SizedBox(
            width: 240,
            height: 180,
            child: MediaTile(post: value, board: Board.danbooru, onTap: () {}),
          ),
        ),
      ),
    );
    final tag = tester.widget<Text>(find.text('artist_name'));
    expect(tag.style?.color, const Color(0xFFE8A0FF));
  });

  testWidgets('Sankaku AVIF previews are fetched natively, not by the engine', (
    tester,
  ) async {
    // The engine decodes AVIF on the UI thread, freezing the grid.
    const avif = 'https://v.sankakucomplex.com/data/preview/a.avif?e=1&t=x';
    const webp = 'https://v.sankakucomplex.com/data/sample/a.webp?e=1&t=x';
    expect(MediaImage.fetchesNatively(Board.sankaku, avif), isTrue);
    expect(MediaImage.fetchesNatively(Board.sankaku, webp), isFalse);
    expect(
      MediaImage.fetchesNatively(
        Board.sankaku,
        avif.replaceAll('https', 'http'),
      ),
      isFalse,
    );
    expect(
      MediaImage.fetchesNatively(Board.sankaku, 'https://evil.example/a.avif'),
      isFalse,
    );
    expect(MediaImage.fetchesNatively(Board.danbooru, avif), isFalse);

    const channel = MethodChannel('booruplus/platform');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final requests = <Map<Object?, Object?>>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'fetchMedia') {
        requests.add(call.arguments as Map<Object?, Object?>);
      }
      return Uint8List.fromList([0]);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final value = MediaPost.fromMap({
      ...post(13),
      'id': 'abc13',
      'url': 'https://v.sankakucomplex.com/data/a.jpg?e=1&t=x',
      'previewUrl': avif,
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: Scaffold(
          body: SizedBox(
            width: 240,
            height: 180,
            child: MediaTile(post: value, board: Board.sankaku, onTap: () {}),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(requests, [
      {'board': 'sankaku', 'url': avif, 'apiKey': null, 'userId': null},
    ]);
    expect(find.byType(MediaImage), findsOneWidget);
    expect(networkImageUrls(tester), isNot(contains(avif)));
  });

  testWidgets('home hides post tags and switches between grid layouts', (
    tester,
  ) async {
    final store = MemoryStore()
      ..selected = Board.danbooru
      ..settings = const AppSettings(hidePostTags: true);
    final state = AppState(
      repository: FakeRepo([
        [
          post(1, tags: ['visible_tag'])
            ..['tagDetails'] = [
              {'name': 'visible_tag', 'category': 'general'},
            ],
        ],
      ]),
      store: store,
    );
    await state.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: HomeScreen(state: state),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('visible_tag'), findsNothing);
    expect(find.byType(SliverGrid), findsOneWidget);

    await state.updateSettings(
      const AppSettings(hierarchicalGrid: true, hidePostTags: false),
    );
    await tester.pumpAndSettle();
    expect(find.text('visible_tag'), findsOneWidget);
    expect(find.byType(SliverList), findsOneWidget);
    expect(find.byType(SliverGrid), findsNothing);

    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('bookmark and history buttons open separate query popups', (
    tester,
  ) async {
    final store = MemoryStore()
      ..selected = Board.safebooru
      ..settings = const AppSettings(
        boardSavedQueries: {
          Board.safebooru: [
            ['saved_tag'],
          ],
        },
        recentSearches: [
          ['recent_tag'],
          ['older_tag'],
        ],
        recentSearchBoards: {'recent_tag': Board.danbooru},
      );
    final state = AppState(repository: FakeRepo(const [[]]), store: store);
    await state.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: HomeScreen(state: state),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Open recent searches'));
    await tester.pumpAndSettle();
    expect(find.text('Recent searches'), findsOneWidget);
    expect(find.text('recent_tag'), findsOneWidget);
    expect(find.text('saved_tag'), findsNothing);
    Finder historyEntry(String query) =>
        find.ancestor(of: find.text(query), matching: find.byType(ListTile));
    final logo = find.descendant(
      of: historyEntry('recent_tag'),
      matching: find.byType(SiteLogo),
    );
    expect(logo, findsOneWidget);
    expect(tester.widget<SiteLogo>(logo).board, Board.danbooru);
    // Searches recorded before websites were kept show the history icon.
    expect(
      find.descendant(
        of: historyEntry('older_tag'),
        matching: find.byType(SiteLogo),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: historyEntry('older_tag'),
        matching: find.byIcon(Icons.history_rounded),
      ),
      findsOneWidget,
    );
    Navigator.of(tester.element(find.text('Recent searches'))).pop();
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Saved searches'));
    await tester.pumpAndSettle();
    expect(find.text('Saved searches'), findsOneWidget);
    expect(find.text('saved_tag'), findsOneWidget);
    expect(find.text('recent_tag'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('rating popup applies checkbox selection', (tester) async {
    final store = MemoryStore()..selected = Board.konachan;
    final repo = FakeRepo(const [[]]);
    final state = AppState(repository: repo, store: store);
    await state.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: HomeScreen(state: state),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Ratings'));
    await tester.pumpAndSettle();
    expect(find.byType(CheckboxListTile), findsNWidgets(4));
    expect(find.text('Used by Danbooru and Gelbooru'), findsOneWidget);

    await tester.tap(find.text('General'));
    await tester.tap(find.text('Sensitive'));
    await tester.tap(find.text('Questionable'));
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();

    expect(state.selectedRatings, [Rating.explicit]);
    expect(repo.queries.last, contains('rating:e'));
    expect(store.settings.selectedRatings, [Rating.explicit]);

    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets(
    'quick actions use the original image and dismiss on transformed release',
    (tester) async {
      final postValue = MediaPost.fromMap({
        ...post(14),
        'url': 'https://example.com/original.jpg',
        'previewUrl': 'https://example.com/preview.jpg',
      });
      final state = AppState(
        repository: FakeRepo(const [[]]),
        store: MemoryStore(),
      );
      await state.initialize();
      await state.favoritePost(postValue, board: Board.danbooru);
      final controller = QuickActionOverlayController();
      await tester.pumpWidget(
        MaterialApp(theme: appTheme, home: const Scaffold()),
      );

      final actions = showQuickPostActions(
        tester.element(find.byType(Scaffold)),
        post: postValue,
        board: Board.danbooru,
        state: state,
        controller: controller,
        origin: const Rect.fromLTWH(20, 40, 120, 120),
      );
      await tester.pump();
      expect(find.text('Unfavorite'), findsOneWidget);
      expect(networkImageUrls(tester), contains(postValue.url));
      final favoriteButtonFinder = find.ancestor(
        of: find.text('Unfavorite'),
        matching: find.byType(FilledButton),
      );
      final button = tester.widget<FilledButton>(favoriteButtonFinder);
      expect(button.style?.foregroundColor?.resolve({}), Colors.white);

      final favoriteRender = tester.renderObject<RenderBox>(
        favoriteButtonFinder,
      );
      final earlyTopLeft = favoriteRender.localToGlobal(Offset.zero);
      final earlyBottomRight = favoriteRender.localToGlobal(
        Offset(favoriteRender.size.width, favoriteRender.size.height),
      );
      final earlyButtonCenter = Offset(
        (earlyTopLeft.dx + earlyBottomRight.dx) / 2,
        (earlyTopLeft.dy + earlyBottomRight.dy) / 2,
      );
      controller.update(earlyButtonCenter);
      await tester.pumpAndSettle();
      controller.releaseAt(earlyButtonCenter);
      await tester.pumpAndSettle();
      await actions;
      expect(find.text('Unfavorite'), findsNothing);
      expect(state.isFavorite(postValue, board: Board.danbooru), isTrue);
      expect(tester.takeException(), isNull);

      final videoPost = MediaPost.fromMap({
        ...post(15),
        'url': 'https://example.com/video.mp4',
        'previewUrl': 'https://example.com/video-preview.jpg',
        'isVideo': true,
      });
      final videoController = QuickActionOverlayController();
      final videoActions = showQuickPostActions(
        tester.element(find.byType(Scaffold)),
        post: videoPost,
        board: Board.danbooru,
        state: state,
        controller: videoController,
        origin: const Rect.fromLTWH(20, 40, 120, 120),
      );
      await tester.pump();
      expect(networkImageUrls(tester), contains(videoPost.previewUrl));
      expect(networkImageUrls(tester), isNot(contains(videoPost.url)));
      videoController.release();
      await tester.pumpAndSettle();
      await videoActions;

      await tester.pumpWidget(const SizedBox());
      state.dispose();
    },
  );

  testWidgets('quick action preview matches the post aspect ratio', (
    tester,
  ) async {
    final state = AppState(
      repository: FakeRepo(const [[]]),
      store: MemoryStore(),
    );
    await state.initialize();
    await tester.pumpWidget(
      MaterialApp(theme: appTheme, home: const Scaffold()),
    );
    for (final (width, height) in [(1000, 2000), (1600, 900), (800, 800)]) {
      final controller = QuickActionOverlayController();
      final actions = showQuickPostActions(
        tester.element(find.byType(Scaffold)),
        post: MediaPost.fromMap({
          ...post(width),
          'url': 'https://example.com/$width.jpg',
          'previewUrl': 'https://example.com/$width-preview.jpg',
          'width': width,
          'height': height,
        }),
        board: Board.danbooru,
        state: state,
        controller: controller,
        origin: const Rect.fromLTWH(20, 40, 120, 120),
      );
      await tester.pumpAndSettle();
      final box = tester.getSize(find.byType(ClipRRect).last);
      expect(box.width / box.height, closeTo(width / height, .01));
      expect(tester.takeException(), isNull);
      controller.release();
      await tester.pumpAndSettle();
      await actions;
    }
    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('holding a feed post selects it for batch hide', (tester) async {
    final state = AppState(
      repository: FakeRepo([
        <Map<String, dynamic>>[
          for (final id in [31, 32, 33])
            {
              ...post(id),
              'url': 'https://example.com/select-$id.jpg',
              'previewUrl': 'https://example.com/select-$id-preview.jpg',
            },
        ],
      ]),
      store: MemoryStore()..selected = Board.danbooru,
    );
    await state.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: HomeScreen(state: state),
      ),
    );
    await tester.pumpAndSettle();

    await tester.longPress(find.byType(MediaTile).first);
    await tester.pumpAndSettle();
    expect(find.text('Favorite'), findsNothing);
    expect(find.text('1 selected'), findsOneWidget);

    await tester.tap(find.byType(MediaTile).at(1));
    await tester.pump();
    expect(find.text('2 selected'), findsOneWidget);
    expect(find.byTooltip('Favorite selected'), findsOneWidget);
    expect(find.byTooltip('Download selected'), findsOneWidget);

    await tester.tap(find.byTooltip('Hide selected'));
    await tester.pumpAndSettle();
    expect(state.hiddenPosts, hasLength(2));
    expect(state.posts.map((value) => value.id), [33]);
    expect(find.text('2 selected'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('quick actions survive a feed rebuild during a long press', (
    tester,
  ) async {
    final feedMap = {
      ...post(16),
      'url': 'https://example.com/feed-original.jpg',
      'previewUrl': 'https://example.com/feed-preview.jpg',
    };
    final state = AppState(
      repository: FakeRepo([
        <Map<String, dynamic>>[feedMap],
      ]),
      store: MemoryStore()
        ..selected = Board.danbooru
        ..settings = const AppSettings(holdQuickActions: true),
    );
    await state.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: HomeScreen(state: state),
      ),
    );
    await tester.pumpAndSettle();

    final hold = await tester.startGesture(
      tester.getCenter(find.byType(MediaTile).first),
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('Favorite'), findsOneWidget);

    await state.favoritePost(
      MediaPost.fromMap({
        ...post(17),
        'url': 'https://example.com/other.jpg',
        'previewUrl': 'https://example.com/other-preview.jpg',
      }),
      board: Board.danbooru,
    );
    await tester.pump();
    await hold.up();
    await tester.pumpAndSettle();

    expect(find.text('Favorite'), findsNothing);
    expect(
      state.isFavorite(MediaPost.fromMap(feedMap), board: Board.danbooru),
      isFalse,
    );

    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('quick actions retain release and cancel before first frame', (
    tester,
  ) async {
    final postValue = MediaPost.fromMap({
      ...post(18),
      'url': 'https://example.com/immediate-original.jpg',
      'previewUrl': 'https://example.com/immediate-preview.jpg',
    });
    final state = AppState(
      repository: FakeRepo(const [[]]),
      store: MemoryStore(),
    );
    await state.initialize();
    await tester.pumpWidget(
      MaterialApp(theme: appTheme, home: const Scaffold()),
    );

    final releaseController = QuickActionOverlayController();
    final releaseActions = showQuickPostActions(
      tester.element(find.byType(Scaffold)),
      post: postValue,
      board: Board.danbooru,
      state: state,
      controller: releaseController,
      origin: const Rect.fromLTWH(20, 40, 120, 120),
    );
    releaseController.release();
    await tester.pumpAndSettle();
    await releaseActions;
    expect(find.text('Favorite'), findsNothing);

    final cancelController = QuickActionOverlayController();
    final cancelActions = showQuickPostActions(
      tester.element(find.byType(Scaffold)),
      post: postValue,
      board: Board.danbooru,
      state: state,
      controller: cancelController,
      origin: const Rect.fromLTWH(20, 40, 120, 120),
    );
    cancelController.cancel();
    await tester.pumpAndSettle();
    await cancelActions;
    expect(find.text('Favorite'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('a cancelled tap does not cancel the next quick-action hold', (
    tester,
  ) async {
    final postValue = MediaPost.fromMap({
      ...post(19),
      'url': 'https://example.com/tap-original.jpg',
      'previewUrl': 'https://example.com/tap-preview.jpg',
    });
    final state = AppState(
      repository: FakeRepo(const [[]]),
      store: MemoryStore(),
    );
    await state.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: Scaffold(
          body: SizedBox(
            width: 240,
            height: 180,
            child: MediaTile(
              post: postValue,
              board: Board.danbooru,
              onTap: () {},
              onLongPressOrigin: (origin, controller) => showQuickPostActions(
                tester.element(find.byType(Scaffold)),
                post: postValue,
                board: Board.danbooru,
                state: state,
                controller: controller,
                origin: origin,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final tile = find.byType(MediaTile);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    final hold = await tester.startGesture(tester.getCenter(tile));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('Favorite'), findsOneWidget);
    await hold.up();
    await tester.pumpAndSettle();
    expect(find.text('Favorite'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets(
    'media tile enlarges only during a long press and taps normally',
    (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: appTheme,
          home: Scaffold(
            body: SizedBox(
              width: 240,
              height: 180,
              child: MediaTile(
                post: MediaPost.fromMap(post(13)),
                board: Board.danbooru,
                onTap: () => taps++,
              ),
            ),
          ),
        ),
      );
      final tile = find.byType(MediaTile);
      double scale() => tester
          .widget<AnimatedScale>(
            find.descendant(of: tile, matching: find.byType(AnimatedScale)),
          )
          .scale;

      expect(scale(), 1);
      final held = await tester.startGesture(tester.getCenter(tile));
      await tester.pump(const Duration(milliseconds: 600));
      expect(scale(), 1.08);
      await held.up();
      await tester.pump();
      expect(scale(), 1);

      final cancelled = await tester.startGesture(tester.getCenter(tile));
      await tester.pump(const Duration(milliseconds: 600));
      expect(scale(), 1.08);
      await cancelled.cancel();
      await tester.pump();
      expect(scale(), 1);

      await tester.tap(tile);
      expect(taps, 1);
    },
  );

  testWidgets('home back restores the query before a tag-originated search', (
    tester,
  ) async {
    final state = AppState(
      repository: FakeRepo([
        [
          post(21, tags: ['origin_tag'])
            ..['tagDetails'] = [
              {'name': 'origin_tag', 'category': 'general'},
            ],
        ],
      ]),
      store: MemoryStore()..selected = Board.danbooru,
    );
    await state.initialize();
    await state.search(['starting_query']);
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: HomeScreen(state: state),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(MediaTile).first);
    await tester.pumpAndSettle();
    expect(find.byType(MediaViewer), findsOneWidget);
    await tester.tap(find.byTooltip('Show details'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('origin_tag'));
    await tester.tap(find.text('origin_tag'));
    await tester.pumpAndSettle();
    expect(state.tags, ['origin_tag']);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(state.tags, ['starting_query']);

    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets(
    'media viewer navigates between result posts and groups details',
    (tester) async {
      final first = MediaPost.fromMap(
        post(1, tags: ['artist_name', 'character_name'])
          ..['tagDetails'] = [
            {'name': 'artist_name', 'category': 'artist'},
            {'name': 'character_name', 'category': 'character'},
          ]
          ..['postUrl'] = 'https://danbooru.donmai.us/posts/1',
      );
      final second = MediaPost.fromMap(post(2, tags: ['plain']));
      final third = MediaPost.fromMap(post(3, tags: ['another']));
      final state = AppState(
        repository: FakeRepo(const [[]]),
        store: MemoryStore()..selected = Board.danbooru,
      );
      await state.initialize();
      await tester.pumpWidget(
        MaterialApp(
          theme: appTheme,
          home: MediaViewer(
            key: const ValueKey('middle-viewer'),
            post: first,
            board: Board.danbooru,
            state: state,
            posts: [first, second, third],
            initialIndex: 1,
          ),
        ),
      );
      await tester.pump();
      expect(find.text('#2'), findsOneWidget);

      // Swiping left (finger moving right to left) advances to the next post.
      await tester.drag(find.byType(PageView), const Offset(-600, 0));
      await tester.pumpAndSettle();
      expect(find.text('#3'), findsOneWidget);

      // Reopen the middle post, then verify a rightward swipe goes back.
      await tester.pumpWidget(
        MaterialApp(
          theme: appTheme,
          home: MediaViewer(
            key: const ValueKey('right-viewer'),
            post: second,
            board: Board.danbooru,
            state: state,
            posts: [first, second, third],
            initialIndex: 1,
          ),
        ),
      );
      await tester.pump();
      expect(find.text('#2'), findsOneWidget);
      await tester.drag(find.byType(PageView), const Offset(600, 0));
      await tester.pumpAndSettle();
      expect(find.text('#1'), findsOneWidget);

      // A short drag that is released early settles back on the same post.
      await tester.drag(find.byType(PageView), const Offset(-120, 0));
      await tester.pumpAndSettle();
      expect(find.text('#1'), findsOneWidget);

      // Reopen the first post to verify the grouped details presentation.
      await tester.pumpWidget(
        MaterialApp(
          theme: appTheme,
          home: MediaViewer(
            key: const ValueKey('details-viewer'),
            post: first,
            board: Board.danbooru,
            state: state,
            posts: [first, second, third],
            initialIndex: 0,
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Tags & details'));
      await tester.pump();
      expect(find.text('Artist'), findsOneWidget);
      expect(find.text('Character'), findsOneWidget);
      expect(find.text('Open in browser'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      state.dispose();
    },
  );

  testWidgets('the feed explains hidden posts, and the menu turns on safe '
      'mode', (tester) async {
    final state = AppState(
      repository: FakeRepo([
        [
          post(1, tags: ['cat']),
          post(2, tags: ['dog']),
        ],
      ]),
      store: MemoryStore()..selected = Board.danbooru,
    );
    await state.initialize();
    await state.search(['cat', '-dog']);
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: HomeScreen(state: state),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(' · 1 hidden'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('feed_hidden_note')));
    await tester.pumpAndSettle();
    expect(find.text('1 posts hidden'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('filtered_excluded')),
        matching: find.text('Excluded by the search'),
      ),
      findsOneWidget,
    );
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();

    await tester.dragFrom(const Offset(300, 300), const Offset(300, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('drawer_safe_mode')));
    await tester.pumpAndSettle();
    expect(state.settings.safeMode, isTrue);
    expect(state.settings.selectedRatings, [Rating.general]);
    expect(find.byIcon(Icons.shield_rounded), findsWidgets);

    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('swiping anywhere on home screen opens drawer', (tester) async {
    final state = AppState(
      repository: FakeRepo(const [[]]),
      store: MemoryStore()..selected = Board.danbooru,
    );
    await state.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: HomeScreen(state: state),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Websites'), findsNothing);

    // Swipe right starting from middle of screen (x=300)
    await tester.dragFrom(const Offset(300, 300), const Offset(300, 0));
    await tester.pumpAndSettle();
    expect(find.text('Websites'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets(
    'swiping down when details visible dismisses details without closing post',
    (tester) async {
      final first = MediaPost.fromMap(
        post(1, tags: ['artist:cat'])
          ..['tagDetails'] = [
            {'name': 'artist:cat', 'category': 'artist'},
          ],
      );
      final state = AppState(
        repository: FakeRepo(const [[]]),
        store: MemoryStore()..selected = Board.danbooru,
      );
      await state.initialize();
      await tester.pumpWidget(
        MaterialApp(
          theme: appTheme,
          home: MediaViewer(post: first, board: Board.danbooru, state: state),
        ),
      );
      await tester.pump();
      expect(find.text('#1'), findsOneWidget);

      // Open details
      await tester.tap(find.text('Tags & details'));
      await tester.pump();
      expect(find.text('Artist'), findsOneWidget);

      // Swipe down on the media viewer
      final gesture = await tester.startGesture(const Offset(200, 200));
      await gesture.moveTo(const Offset(200, 350));
      await gesture.up();
      await tester.pump();

      // Details should be closed, post #1 should still be open
      expect(find.text('Artist'), findsNothing);
      expect(find.text('#1'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 350));

      await tester.pumpWidget(const SizedBox());
      state.dispose();
    },
  );

  testWidgets('opening details overlays the media instead of shrinking it', (
    tester,
  ) async {
    final state = AppState(
      repository: FakeRepo(const [[]]),
      store: MemoryStore()..selected = Board.danbooru,
    );
    await state.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: MediaViewer(
          post: MediaPost.fromMap(post(1)),
          board: Board.danbooru,
          state: state,
        ),
      ),
    );
    // The media area takes its size from the measured controls a frame later.
    await tester.pump();
    await tester.pump();
    final closed = tester.getSize(find.byType(PageView));

    await tester.tap(find.text('Tags & details'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('post_details')), findsOneWidget);
    expect(tester.getSize(find.byType(PageView)), closed);
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('post_details_panel'))).dy,
      lessThan(tester.getBottomLeft(find.byType(PageView)).dy),
    );

    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('viewer reads Realbooru files for the open and next post', (
    tester,
  ) async {
    final repo = _PageRepo();
    final state = AppState(
      repository: repo,
      store: MemoryStore()..selected = Board.realbooru,
    );
    await state.initialize();
    MediaPost listed(int id) => MediaPost.fromMap({
      ...post(id),
      'url': 'https://x/$id.jpg',
      'previewUrl': 'https://x/$id.jpg',
    });
    final posts = [listed(7), listed(8), listed(9)];
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: MediaViewer(
          post: posts.first,
          board: Board.realbooru,
          state: state,
          posts: posts,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(repo.lookups, [
      ['id:7'],
      ['id:8'],
    ]);
    expect(networkImageUrls(tester), contains('https://x/7-full.jpg'));
    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('the Download Manager pauses and resumes downloads, and its '
      'sections collapse', (tester) async {
    const channel = MethodChannel('booruplus/test-download-manager');
    const progress = MethodChannel('booruplus/test-download-manager-progress');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    var running = Completer<String>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method != 'download') return null;
      final url = (call.arguments as Map)['url'] as String;
      if (url.endsWith('/2.jpg')) return 'content://saved/2';
      return running.future;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final state = AppState(
      repository: FakeRepo(const [[]]),
      store: MemoryStore()..selected = Board.safebooru,
      downloads: DownloadService(channel: channel, progressChannel: progress),
    );
    await state.initialize();
    SavedPost saved(int id) => SavedPost(
      board: Board.safebooru,
      post: MediaPost.fromMap({...post(id), 'url': 'https://x/$id.jpg'}),
    );
    await state.downloadPost(saved(2).post, board: Board.safebooru);
    final task = state.downloads.add(saved(1));
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: DownloadsScreen(state: state),
      ),
    );
    await tester.pump();
    expect(find.text('IN PROGRESS · 1'), findsOneWidget);
    expect(find.text('COMPLETED · 1'), findsOneWidget);
    expect(find.text('1 downloading'), findsOneWidget);

    await tester.tap(find.byTooltip('Pause'));
    await tester.pump();
    final download = calls.lastWhere((call) => call.method == 'download');
    final pause = calls.lastWhere((call) => call.method == 'pauseDownload');
    expect((pause.arguments as Map)['id'], (download.arguments as Map)['id']);
    running.completeError(
      PlatformException(code: 'PAUSED', details: {'uri': 'content://part/1'}),
    );
    await tester.pump();
    await tester.pump();
    expect(task.status, DownloadStatus.paused);
    expect(find.text('1 paused'), findsOneWidget);

    running = Completer<String>();
    await tester.tap(find.byTooltip('Resume'));
    await tester.pump();
    await tester.pump();
    expect(
      (calls.lastWhere((call) => call.method == 'download').arguments
          as Map)['resume'],
      'content://part/1',
    );
    expect(find.byTooltip('Pause'), findsOneWidget);

    // Each section folds away under its header.
    await tester.tap(find.byKey(const ValueKey('downloads_completed_header')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byTooltip('Remove from history'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('downloads_active_header')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byTooltip('Pause'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('downloads_active_header')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byTooltip('Pause'), findsOneWidget);

    running.complete('content://saved/1');
    await tester.pump();
    await tester.pump();
    expect(find.text('COMPLETED · 2'), findsOneWidget);
    expect(find.textContaining('IN PROGRESS'), findsNothing);
    expect(
      calls.where((call) => call.method == 'setDownloadsActive').last.arguments,
      containsPair('active', false),
    );

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    state.dispose();
  });

  testWidgets('viewer shows download progress and the original size once '
      'details open', (tester) async {
    const channel = MethodChannel('booruplus/test-viewer-download');
    const progress = MethodChannel('booruplus/test-viewer-progress');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    final saved = Completer<String>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'mediaSize') return 2621440;
      if (call.method == 'download') return saved.future;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final state = AppState(
      repository: FakeRepo(const [[]]),
      store: MemoryStore()..selected = Board.danbooru,
      downloads: DownloadService(channel: channel, progressChannel: progress),
    );
    await state.initialize();
    final media = MediaPost.fromMap({...post(1), 'url': 'https://x/1.jpg'});
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: MediaViewer(post: media, board: Board.danbooru, state: state),
      ),
    );
    await tester.pump();
    // The size is only asked for once the details open.
    expect(calls.where((call) => call.method == 'mediaSize'), isEmpty);

    await tester.tap(find.byTooltip('Download original media'));
    await tester.pump();
    await tester.pump();
    final download = calls.singleWhere((call) => call.method == 'download');
    final id = (download.arguments as Map)['id'];
    expect(id, isA<int>());
    expect(
      find.byKey(const ValueKey('viewer_download_progress')),
      findsOneWidget,
    );
    await messenger.handlePlatformMessage(
      progress.name,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('progress', {'id': id, 'received': 42, 'total': 100}),
      ),
      (_) {},
    );
    await tester.pump();
    expect(find.text('42%'), findsOneWidget);

    saved.complete('content://saved');
    await tester.pump();
    await tester.pump();
    expect(
      find.byKey(const ValueKey('viewer_download_progress')),
      findsNothing,
    );

    await tester.tap(find.text('Tags & details'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      (calls.lastWhere((call) => call.method == 'mediaSize').arguments
          as Map)['url'],
      media.url,
    );
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('viewer_details_summary')))
          .data,
      contains('2.5 MB'),
    );

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    state.dispose();
  });

  testWidgets('holding a tag offers a search on all sites', (tester) async {
    final state = AppState(
      repository: FakeRepo(const [[]]),
      store: MemoryStore()..selected = Board.danbooru,
    );
    await state.initialize();
    final media = MediaPost.fromMap(post(1, tags: ['blue_sky']));
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: MediaViewer(post: media, board: Board.danbooru, state: state),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('Tags & details'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final chip = find.widgetWithText(ActionChip, 'blue_sky');
    await tester.ensureVisible(chip);
    await tester.pump();
    await tester.longPress(chip);
    await tester.pumpAndSettle();
    // Tag articles are Sankaku's.
    expect(find.byKey(const ValueKey('tag_about')), findsNothing);
    await tester.tap(find.text('Search on all sites'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<MultiSearchScreen>(find.byType(MultiSearchScreen))
          .initialTags,
      ['blue_sky'],
    );

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    state.dispose();
  });

  testWidgets('holding a Sankaku tag offers its article', (tester) async {
    const channel = MethodChannel('booruplus/platform');
    final messenger = tester.binding.defaultBinaryMessenger;
    final asked = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'tagWiki') return null;
      asked.add(call.arguments);
      return {
        'name': 'blue_sky',
        'displayName': 'Blue sky',
        'category': 'general',
        'postCount': 7,
        'body': 'A sky that is blue.',
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final state = AppState(
      repository: FakeRepo(const [[]]),
      store: MemoryStore()..selected = Board.sankaku,
    );
    await state.initialize();
    final media = MediaPost.fromMap(post(1, tags: ['blue_sky']));
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: MediaViewer(post: media, board: Board.sankaku, state: state),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('Tags & details'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final chip = find.widgetWithText(ActionChip, 'blue_sky');
    await tester.ensureVisible(chip);
    await tester.pump();
    await tester.longPress(chip);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('tag_about')));
    await tester.pumpAndSettle();
    expect(asked, [
      {'board': 'sankaku', 'tag': 'blue_sky'},
    ]);
    expect(find.text('Blue sky'), findsOneWidget);
    expect(find.text('A sky that is blue.'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    state.dispose();
  });

  testWidgets('a tag chosen in the viewer is searched on all sites', (
    tester,
  ) async {
    final state = AppState(
      repository: FakeRepo([
        [
          post(1, tags: ['red_sky']),
        ],
      ]),
      store: MemoryStore()..selected = Board.danbooru,
    );
    await state.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: MultiSearchScreen(state: state, initialTags: const ['blue_sky']),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(MediaTile).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tags & details'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final chip = find.widgetWithText(ActionChip, 'red_sky');
    await tester.ensureVisible(chip);
    await tester.pump();
    await tester.longPress(chip);
    await tester.pumpAndSettle();
    // Searching this tag already searches every website here.
    expect(find.text('Search on all sites'), findsNothing);
    await tester.tap(find.text('Search this tag'));
    await tester.pumpAndSettle();

    expect(find.byType(MediaViewer), findsNothing);
    expect(find.widgetWithText(InputChip, 'red_sky'), findsOneWidget);
    expect(find.widgetWithText(InputChip, 'blue_sky'), findsNothing);
    expect(state.multiSearchHistory, [
      ['red_sky'],
      ['blue_sky'],
    ]);

    // Back returns to the earlier search and the post the tag came from.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(MediaViewer), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(MediaViewer), findsNothing);
    expect(find.byType(MultiSearchScreen), findsOneWidget);
    expect(find.widgetWithText(InputChip, 'blue_sky'), findsOneWidget);
    expect(find.widgetWithText(InputChip, 'red_sky'), findsNothing);
    expect(find.byType(MediaTile), findsWidgets);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    state.dispose();
  });

  testWidgets('search on all sites history searches a recent query again', (
    tester,
  ) async {
    final state = AppState(
      repository: FakeRepo([
        [post(1)],
      ]),
      store: MemoryStore()..selected = Board.danbooru,
    );
    await state.initialize();
    await state.recordMultiSearch(['cat']);
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: MultiSearchScreen(state: state, initialTags: const ['blue_sky']),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('multi_search_history_button')));
    await tester.pumpAndSettle();
    final history = find.byKey(const ValueKey('multi_search_history'));
    expect(
      find.descendant(of: history, matching: find.text('blue_sky')),
      findsOneWidget,
    );
    await tester.tap(find.descendant(of: history, matching: find.text('cat')));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(InputChip, 'cat'), findsOneWidget);
    expect(find.widgetWithText(InputChip, 'blue_sky'), findsNothing);
    expect(state.multiSearchHistory.first, ['cat']);

    // Back returns to the search before it.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.widgetWithText(InputChip, 'blue_sky'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    state.dispose();
  });

  testWidgets('recently viewed lists opened posts and removes one held', (
    tester,
  ) async {
    final state = AppState(
      repository: FakeRepo(const [[]]),
      store: MemoryStore()..selected = Board.danbooru,
    );
    await state.initialize();
    final media = MediaPost.fromMap(post(7, tags: ['blue_sky']));
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: MediaViewer(post: media, board: Board.danbooru, state: state),
      ),
    );
    await tester.pump();
    expect(state.recentlyViewed.single.post.id, 7);

    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: RecentlyViewedScreen(state: state),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(MediaTile), findsOneWidget);

    await tester.longPress(find.byType(MediaTile));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('recently_viewed_remove')));
    await tester.pumpAndSettle();
    expect(find.byType(MediaTile), findsNothing);
    expect(state.recentlyViewed, isEmpty);
    expect(
      find.text('Posts you open from any website appear here.'),
      findsOneWidget,
    );

    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('search on all sites suggests tags from a switched-on website', (
    tester,
  ) async {
    final repo = _SuggestingRepo();
    final state = AppState(
      repository: repo,
      // Konachan has no suggestions, so the next switched-on website helps.
      store: MemoryStore()
        ..selected = Board.konachan
        ..settings = const AppSettings(multiSearchOff: [Board.safebooru]),
    );
    await state.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: MultiSearchScreen(state: state),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'fri');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    final expected = state.settings.visibleBoards.firstWhere(
      (board) => board != Board.safebooru && board.suggestsTags,
    );
    expect(repo.boards, [expected]);
    expect(find.text('frieren'), findsOneWidget);

    await tester.tap(find.text('frieren'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(InputChip, 'frieren  1.2k'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    state.dispose();
  });

  testWidgets('No share hides the viewer share actions but keeps copying', (
    tester,
  ) async {
    final state = AppState(
      repository: FakeRepo(const [[]]),
      store: MemoryStore()
        ..selected = Board.danbooru
        ..settings = const AppSettings(noShare: true),
    );
    await state.initialize();
    final media = MediaPost.fromMap(post(1, tags: ['blue_sky']));
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: MediaViewer(post: media, board: Board.danbooru, state: state),
      ),
    );
    await tester.pump();
    await tester.tap(find.byTooltip('Copy'));
    await tester.pumpAndSettle();
    expect(find.text('Share link'), findsNothing);
    expect(find.text('Share image'), findsNothing);
    expect(find.text('Copy post link'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('video quality menu lists renditions and saves the choice', (
    tester,
  ) async {
    final videoPost = MediaPost.fromMap({
      'id': 98,
      'url': 'https://example.com/video.webm',
      'previewUrl': 'https://example.com/thumb.jpg',
      'height': 1080,
      'width': 1920,
      'isVideo': true,
      'videoVariants': [
        {'label': '720p', 'url': 'https://example.com/720.mp4', 'height': 720},
        {'label': '480p', 'url': 'https://example.com/480.mp4', 'height': 480},
      ],
    });
    final store = MemoryStore()..selected = Board.e621;
    final state = AppState(repository: FakeRepo(const [[]]), store: store);
    await state.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: MediaViewer(post: videoPost, board: Board.e621, state: state),
      ),
    );
    await tester.pump();
    await tester.tap(find.byTooltip('Video quality'));
    await tester.pumpAndSettle();
    expect(find.text('Original · 1080p'), findsOneWidget);
    expect(find.text('720p'), findsOneWidget);
    await tester.tap(find.widgetWithText(CheckedPopupMenuItem<int>, '480p'));
    await tester.pumpAndSettle();
    expect(state.settings.videoQuality, 480);
    expect(store.settings.videoQuality, 480);

    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('video post renders black background and bottom controls', (
    tester,
  ) async {
    final videoPost = MediaPost.fromMap({
      'id': 99,
      'url': 'https://example.com/video.mp4',
      'previewUrl': 'https://example.com/thumb.jpg',
      'tags': ['animated'],
      'isVideo': true,
    });
    final state = AppState(
      repository: FakeRepo(const [[]]),
      store: MemoryStore()..selected = Board.danbooru,
    );
    await state.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: MediaViewer(post: videoPost, board: Board.danbooru, state: state),
      ),
    );
    await tester.pump();

    // Verify Scaffold background is black for video
    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(scaffold.backgroundColor, Colors.black);

    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('viewer opened without autoplay waits for play, and reopens '
      'a video that fails mid-stream where it was', (tester) async {
    final videos = _FakeVideoPlatform()..install();
    final videoPost = MediaPost.fromMap({
      'id': 99,
      'url': 'https://example.com/video.mp4',
      'previewUrl': '',
      'tags': ['animated'],
      'isVideo': true,
    });
    final state = AppState(
      repository: FakeRepo(const [[]]),
      store: MemoryStore()..selected = Board.danbooru,
    );
    await state.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: MediaViewer(
          post: videoPost,
          board: Board.danbooru,
          state: state,
          autoPlay: false,
        ),
      ),
    );
    await tester.pump();
    expect(videos.created, isEmpty);
    expect(find.byKey(const ValueKey('video_play')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('video_play')));
    await tester.pump();
    await tester.pump();
    expect(videos.created, ['https://example.com/video.mp4']);
    expect(find.byKey(const ValueKey('video_play')), findsNothing);

    // Playback reaches 0:07, then the player fails (a reclaimed decoder).
    videos.positions[0] = const Duration(seconds: 7);
    await tester.pump(const Duration(milliseconds: 600));
    videos.fail(0);
    await tester.pump();
    await tester.pump();
    expect(videos.disposed, contains(0));
    expect(videos.created, hasLength(2));
    expect(videos.positions[1], const Duration(seconds: 7));

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    state.dispose();
  });

  testWidgets('viewer plays a downloaded video from its file, streams a '
      'chosen lower quality, and streams when the file is gone', (
    tester,
  ) async {
    final videos = _FakeVideoPlatform()..install();
    const file = 'content://media/external/downloads/99';
    final media = MediaPost.fromMap({
      'id': 99,
      'url': 'https://x/video.webm',
      'previewUrl': '',
      'height': 1080,
      'width': 1920,
      'isVideo': true,
      'videoVariants': [
        {'label': '480p', 'url': 'https://x/480.mp4', 'height': 480},
      ],
    });
    final state = await _stateWithDownload(
      SavedPost(board: Board.e621, post: media),
      file,
      // The saved quality preference does not replace the file.
      settings: const AppSettings(videoQuality: 480),
    );
    Future<void> open() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        MaterialApp(
          theme: appTheme,
          home: MediaViewer(post: media, board: Board.e621, state: state),
        ),
      );
      await tester.pump();
      await tester.pump();
    }

    Future<void> choose(String quality) async {
      await tester.tap(find.byTooltip('Video quality'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(CheckedPopupMenuItem<int>, quality));
      await tester.pumpAndSettle();
    }

    await open();
    expect(videos.created, [file]);
    await choose('480p');
    expect(videos.created, [file, 'https://x/480.mp4']);
    await choose('Original · 1080p');
    expect(videos.created, [file, 'https://x/480.mp4', file]);

    // Playback fails twice: the file is reopened once, then streamed.
    videos.fail(2);
    await tester.pump();
    await tester.pump();
    expect(videos.created.last, file);
    videos.fail(3);
    await tester.pump();
    await tester.pump();
    expect(videos.created.last, 'https://x/video.webm');

    // The file was deleted: online, and not tried again this session.
    videos.created.clear();
    videos.failing.add(file);
    await open();
    expect(videos.created, [file, 'https://x/video.webm']);
    expect(find.byKey(const ValueKey('video_retry')), findsNothing);
    videos.created.clear();
    await open();
    expect(videos.created, ['https://x/video.webm']);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    state.dispose();
  });

  testWidgets('viewer shows a downloaded image from its file, and loads it '
      'online when the file is gone or damaged', (tester) async {
    const channel = MethodChannel('booruplus/platform');
    const file = 'content://media/external/downloads/7';
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final reads = <Object?>[];
    Uint8List? bytes = _png;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'readDownload') return null;
      reads.add((call.arguments as Map)['uri']);
      return bytes ?? (throw PlatformException(code: 'REQUEST_FAILED'));
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final media = MediaPost.fromMap({
      ...post(7),
      'url': 'https://x/7.png',
      'sampleUrl': 'https://x/7-sample.jpg',
    });

    Future<AppState> open() async {
      await tester.pumpWidget(const SizedBox());
      final state = await _stateWithDownload(
        SavedPost(board: Board.danbooru, post: media),
        file,
        settings: const AppSettings(dataSaver: DataSaverMode.always),
      );
      addTearDown(state.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: appTheme,
          home: MediaViewer(post: media, board: Board.danbooru, state: state),
        ),
      );
      // Decoding needs the real event loop.
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      return state;
    }

    // The original from the device, with nothing loaded and no sample.
    var state = await open();
    expect(reads, [file]);
    expect(
      networkImageUrls(tester).where((url) => url.startsWith('https://x/')),
      isEmpty,
    );
    final shown = find.descendant(
      of: find.byType(MediaImage),
      matching: find.byType(RawImage),
    );
    expect(tester.widget<RawImage>(shown).image, isNotNull);
    expect(find.text('Load original'), findsNothing);
    expect(state.downloadedFile(media, board: Board.danbooru), file);

    // Deleted, then damaged: the website's image, as without a download.
    for (final broken in [null, Uint8List.fromList(List.filled(64, 1))]) {
      bytes = broken;
      state = await open();
      expect(networkImageUrls(tester), contains('https://x/7-sample.jpg'));
      expect(find.text('Load original'), findsOneWidget);
      expect(state.downloadedFile(media, board: Board.danbooru), isNull);
      expect(state.isDownloaded(media, board: Board.danbooru), isTrue);
    }
    tester.takeException();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an image downloaded while it shows is not loaded again', (
    tester,
  ) async {
    Widget image(String? saved) => MaterialApp(
      home: MediaImage(
        url: 'https://x/1.jpg',
        board: Board.danbooru,
        savedUri: saved,
      ),
    );
    await tester.pumpWidget(image(null));
    await tester.pumpWidget(image('content://media/external/downloads/1'));
    expect(networkImageUrls(tester), ['https://x/1.jpg']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('booruShorts plays a downloaded video from its file, and '
      'streams it when the file is gone', (tester) async {
    for (final gone in [false, true]) {
      const file = 'content://media/external/downloads/1';
      final videos = _FakeVideoPlatform()..install();
      if (gone) videos.failing.add(file);
      final video = {
        'id': 1,
        'url': 'https://x/1.mp4',
        'previewUrl': '',
        'tags': 'cat',
        'rating': 'general',
      };
      final state = await _stateWithDownload(
        SavedPost(board: Board.danbooru, post: MediaPost.fromMap(video)),
        file,
        repository: FakeRepo([
          [video],
        ]),
        settings: AppSettings(
          shortsOff: [
            for (final board in Board.values)
              if (board != Board.danbooru) board,
          ],
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: appTheme,
          home: ShortsScreen(state: state),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(videos.created, [file, if (gone) 'https://x/1.mp4']);
      expect(videos.plays, isNotEmpty);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      state.dispose();
    }
  });

  testWidgets('booruShorts reopens a failed video where it was, and offers '
      'Try again when it cannot open', (tester) async {
    final videos = _FakeVideoPlatform()..install();
    videos.failing.add('https://x/2.mp4');
    final repo = FakeRepo([
      [
        for (var id = 1; id <= 3; id++)
          {
            'id': id,
            'url': 'https://x/$id.mp4',
            'previewUrl': '',
            'tags': 'cat',
            'rating': 'general',
          },
      ],
    ]);
    // One website, so the feed keeps the order above.
    final store = MemoryStore()
      ..settings = AppSettings(
        shortsOff: [
          for (final board in Board.values)
            if (board != Board.danbooru) board,
        ],
      );
    final state = AppState(repository: repo, store: store);
    await state.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: ShortsScreen(state: state),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final first = videos.playerFor('https://x/1.mp4');
    expect(first, isNot(-1));
    expect(videos.plays, contains(first));

    videos.positions[first] = const Duration(seconds: 4);
    await tester.pump(const Duration(milliseconds: 600));
    videos.fail(first);
    await tester.pump();
    await tester.pump();
    final reopened = videos.playerFor('https://x/1.mp4');
    expect(reopened, isNot(first));
    expect(videos.disposed, contains(first));
    expect(videos.positions[reopened], const Duration(seconds: 4));

    // The next video failed while waiting; shown, it is tried once more,
    // then offers Try again.
    final before = videos.created.where((url) => url.endsWith('/2.mp4'));
    expect(before, hasLength(1));
    await tester.drag(
      find.byKey(const ValueKey('shorts_pages')),
      const Offset(0, -500),
    );
    await tester.pumpAndSettle();
    expect(videos.created.where((url) => url.endsWith('/2.mp4')), hasLength(2));
    expect(find.byKey(const ValueKey('shorts_retry')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('shorts_retry')));
    // The page's double tap holds the tap until its timeout.
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    expect(videos.created.where((url) => url.endsWith('/2.mp4')), hasLength(3));

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    state.dispose();
  });

  testWidgets('booruShorts shows videos with its rail and edits tags from '
      'the gear', (tester) async {
    final repo = FakeRepo([
      [
        for (var id = 1; id <= 3; id++)
          {
            'id': id,
            'url': 'https://x/$id.mp4',
            'previewUrl': '',
            'tags': 'cat',
            'rating': 'general',
          },
      ],
    ]);
    final store = MemoryStore();
    final state = AppState(repository: repo, store: store);
    await state.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: ShortsScreen(state: state),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byKey(const ValueKey('shorts_pages')), findsOneWidget);
    expect(find.byKey(const ValueKey('shorts_favorite')), findsOneWidget);
    expect(find.byKey(const ValueKey('shorts_details')), findsOneWidget);
    expect(find.byKey(const ValueKey('shorts_site')), findsOneWidget);
    // Every request asks for video only.
    expect(repo.queries, isNotEmpty);
    expect(
      repo.queries.every(
        (tags) =>
            tags.contains('video') ||
            tags.contains('filetype:mp4,webm') ||
            tags.contains('~type:mp4'),
      ),
      isTrue,
    );

    await tester.tap(find.byKey(const ValueKey('shorts_favorite')));
    await tester.pump();
    expect(state.favoritePosts, hasLength(1));

    await tester.tap(find.byKey(const ValueKey('shorts_tags')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('shorts_tags_sheet')), findsOneWidget);
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('shorts_tags_sheet')),
        matching: find.byType(TextField),
      ),
      'dog',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('shorts_tags_done')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 100));
    // The unfinished tag is kept, saved, and searched.
    expect(store.settings.shortsTags, ['dog']);
    // A Sankaku media refresh (`id:`) may land after the search.
    expect(repo.queries.where((tags) => tags.contains('dog')), isNotEmpty);

    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('booruShorts blurs explicit videos until revealed and sets '
      'its content filter from the gear', (tester) async {
    final repo = FakeRepo([
      [
        {
          'id': 1,
          'url': 'https://x/1.mp4',
          'previewUrl': 'https://x/1.jpg',
          'tags': 'cat',
          'rating': 'explicit',
        },
      ],
    ]);
    final store = MemoryStore()
      ..settings = const AppSettings(blurExplicit: true);
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final state = AppState(repository: repo, store: store);
    await state.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: ShortsScreen(state: state),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byKey(const ValueKey('shorts_blurred_poster')), findsOneWidget);
    await tester.tap(find.text('Reveal'));
    // The page's double-tap gesture holds single taps for a moment.
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('shorts_blurred_poster')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('shorts_tags')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Safe only'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('shorts_tags_done')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 100));
    expect(store.settings.shortsContent, ShortsContent.safeOnly);
    // The feed starts over without the explicit video.
    expect(find.byKey(const ValueKey('shorts_blurred_poster')), findsNothing);
    expect(state.settings.shortsContent, ShortsContent.safeOnly);

    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('booruShorts learns from Like and Not for me, and the '
      'Following tab asks for followed tags', (tester) async {
    final repo = FakeRepo([
      [
        for (var id = 1; id <= 3; id++)
          {
            'id': id,
            'url': 'https://x/$id.mp4',
            'previewUrl': '',
            'tags': 'cat_$id',
            'rating': 'general',
          },
      ],
    ]);
    final state = AppState(repository: repo, store: MemoryStore());
    await state.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: ShortsScreen(state: state),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    await tester.tap(find.byKey(const ValueKey('shorts_like')));
    await tester.pump();
    expect(find.text('Liked'), findsOneWidget);
    expect(state.shortsProfile.tagWeights['cat_1'], greaterThan(0));

    await tester.tap(find.byKey(const ValueKey('shorts_dislike')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Showing fewer videos like this.'), findsOneWidget);
    // Not for me takes the like back and counts against the video.
    expect(state.shortsProfile.tagWeights['cat_1'], lessThan(0));
    await tester.tap(find.text('Undo'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(state.shortsProfile.tagWeights, isNot(contains('cat_1')));

    await tester.tap(find.byKey(const ValueKey('shorts_tab_following')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('Follow artists or characters'), findsOneWidget);

    await state.toggleShortsFollow('artist_a');
    final queries = repo.queries.length;
    await tester.tap(find.byKey(const ValueKey('shorts_tab_for_you')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('shorts_tab_following')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      repo.queries.skip(queries).where((tags) => tags.contains('artist_a')),
      isNotEmpty,
    );

    await tester.tap(find.byKey(const ValueKey('shorts_menu')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('shorts_auto_scroll')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('shorts_interests_open')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('shorts_interests')), findsOneWidget);
    expect(find.text('More of'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('back from a booruShorts tag returns to the feed', (
    tester,
  ) async {
    final repo = FakeRepo([
      [
        for (var id = 1; id <= 3; id++)
          {
            'id': id,
            'url': 'https://x/$id.mp4',
            'previewUrl': '',
            'tags': 'cat',
            'rating': 'general',
          },
      ],
    ]);
    final state = AppState(
      repository: repo,
      store: MemoryStore()..settings = const AppSettings(noShare: true),
    );
    await state.initialize();
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        theme: appTheme,
        home: const SizedBox(),
      ),
    );
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => ShortsScreen(state: state)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    // No share hides the rail's Share button.
    expect(find.text('Share'), findsNothing);

    await tester.tap(find.text('#cat').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const ValueKey('shorts_tag_filter')), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(ShortsScreen), findsOneWidget);
    expect(find.byKey(const ValueKey('shorts_tag_filter')), findsNothing);
    expect(find.byKey(const ValueKey('shorts_pages')), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(ShortsScreen), findsNothing);

    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('Settings switches a website off for booruShorts', (
    tester,
  ) async {
    final store = MemoryStore();
    final state = AppState(repository: FakeRepo(const [[]]), store: store);
    await state.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: SettingsScreen(state: state),
      ),
    );
    final sites = find.byKey(const ValueKey('settings_shorts_sites'));
    await tester.scrollUntilVisible(
      sites,
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    final chips = find.descendant(of: sites, matching: find.byType(FilterChip));
    // Only websites with video are offered.
    expect(
      chips,
      findsNWidgets(listedBoards.where((board) => board.hasShorts).length),
    );
    await tester.tap(chips.first);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Save preferences'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save preferences'));
    await tester.pumpAndSettle();
    expect(store.settings.shortsOff, hasLength(1));
    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });

  testWidgets('a launcher shortcut waits for the app lock and a saved search', (
    tester,
  ) async {
    const channel = MethodChannel('booruplus/platform');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var verified = false;
    final shortcuts = <Map<String, String>>[];
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => switch (call.method) {
        'authenticate' => verified,
        'takeShortcut' => shortcuts.isEmpty ? null : shortcuts.removeAt(0),
        _ => null,
      },
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    Future<FakeRepo> launch(AppSettings settings) async {
      final repo = FakeRepo(const [[]]);
      final state = AppState(
        repository: repo,
        store: MemoryStore()
          ..selected = Board.safebooru
          ..settings = settings,
      );
      addTearDown(state.dispose);
      await tester.pumpWidget(BooruPlusApp(state: state));
      await tester.pumpAndSettle();
      return repo;
    }

    bool searched(FakeRepo repo, String tag) =>
        repo.queries.any((tags) => tags.contains(tag));

    shortcuts.add({'kind': 'search', 'board': 'safebooru', 'tags': 'cat'});
    final locked = await launch(
      const AppSettings(
        appLock: true,
        boardSavedQueries: {
          Board.safebooru: [
            ['cat'],
          ],
        },
      ),
    );
    expect(find.text('BooruPlus is locked'), findsOneWidget);
    expect(searched(locked, 'cat'), isFalse);
    verified = true;
    await tester.tap(find.text('Unlock'));
    await tester.pumpAndSettle();
    expect(find.text('BooruPlus is locked'), findsNothing);
    expect(searched(locked, 'cat'), isTrue);
    await tester.pumpWidget(const SizedBox());

    // Another app can start the activity with any search; only saved ones run.
    shortcuts.add({'kind': 'search', 'board': 'safebooru', 'tags': 'dog'});
    final open = await launch(const AppSettings());
    expect(searched(open, 'dog'), isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a shared link waits for the app lock, then opens its post', (
    tester,
  ) async {
    const channel = MethodChannel('booruplus/platform');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var verified = false;
    final shortcuts = <Map<String, String>>[];
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => switch (call.method) {
        'authenticate' => verified,
        'takeShortcut' => shortcuts.isEmpty ? null : shortcuts.removeAt(0),
        _ => null,
      },
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    Future<(FakeRepo, AppState)> launch(AppSettings settings) async {
      final repo = FakeRepo(const [
        [
          {
            'id': 123,
            'url': 'https://x/123.jpg',
            'previewUrl': 'https://x/123.jpg',
            'tags': ['cat'],
          },
        ],
      ]);
      final state = AppState(
        repository: repo,
        store: MemoryStore()
          ..selected = Board.safebooru
          ..settings = settings,
      );
      addTearDown(state.dispose);
      await tester.pumpWidget(BooruPlusApp(state: state));
      await tester.pumpAndSettle();
      return (repo, state);
    }

    bool searched(FakeRepo repo, String tag) =>
        repo.queries.any((tags) => tags.contains(tag));

    shortcuts.add({
      'kind': 'link',
      'url': 'Look: https://safebooru.org/index.php?page=post&s=view&id=123.',
    });
    final (locked, _) = await launch(const AppSettings(appLock: true));
    expect(find.text('BooruPlus is locked'), findsOneWidget);
    expect(searched(locked, 'id:123'), isFalse);
    verified = true;
    await tester.tap(find.text('Unlock'));
    await tester.pumpAndSettle();
    expect(searched(locked, 'id:123'), isTrue);
    expect(find.byType(MediaViewer), findsOneWidget);
    await tester.pumpWidget(const SizedBox());

    // A search link on another website switches to it and searches there.
    shortcuts.add({
      'kind': 'link',
      'url': 'https://danbooru.donmai.us/posts?tags=dog+-cat',
    });
    final (other, state) = await launch(const AppSettings());
    expect(state.board, Board.danbooru);
    expect(state.tags, ['dog', '-cat']);
    expect(searched(other, 'dog'), isTrue);
    await tester.pumpWidget(const SizedBox());

    shortcuts.add({'kind': 'link', 'url': 'https://example.com/posts/1'});
    final (_, unchanged) = await launch(const AppSettings());
    expect(find.text('BooruPlus cannot open this link.'), findsOneWidget);
    expect(unchanged.board, Board.safebooru);
    expect(unchanged.tags, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a release signed with another key is not offered by hand', (
    tester,
  ) async {
    const release = AppRelease(
      tag: 'nightly',
      title: 'Nightly',
      version: '1.0.0',
      build: 42,
      apkUrl:
          'https://github.com/owner/repo/releases/download/nightly/'
          'booruplus-1.0.0-42-uncensored.apk',
      pageUrl: 'https://github.com/owner/repo/releases/tag/nightly',
      notes: 'Fixes',
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme,
        home: Scaffold(
          body: UpdateDialog(updates: _RefusedUpdates(), release: release),
        ),
      ),
    );
    await tester.tap(find.text('Update'));
    await tester.pumpAndSettle();
    expect(find.textContaining('cannot be verified'), findsOneWidget);
    expect(find.text('Open release'), findsNothing);
    expect(find.text('Try again'), findsNothing);
    expect(find.text('Not now'), findsOneWidget);
  });

  testWidgets('media images decode within a bound when none is given', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Column(
          children: [
            SizedBox(
              width: 100,
              height: 100,
              child: MediaImage(
                url: 'https://x/poster.jpg',
                board: Board.safebooru,
              ),
            ),
            SizedBox(
              width: 100,
              height: 100,
              child: MediaImage(
                url: 'https://x/tile.jpg',
                board: Board.safebooru,
                cacheWidth: 480,
              ),
            ),
          ],
        ),
      ),
    );
    expect(
      [
        for (final image in tester.widgetList<Image>(find.byType(Image)))
          switch (image.image) {
            ResizeImage(:final width, :final height, :final policy) => (
              width,
              height,
              policy,
            ),
            _ => null,
          },
      ],
      [
        (maxDecodeSide, maxDecodeSide, ResizeImagePolicy.fit),
        (480, maxDecodeSide, ResizeImagePolicy.fit),
      ],
    );
  });
}

/// Refuses every update the way a release signed with another key is.
class _RefusedUpdates extends UpdateService {
  @override
  Future<void> install(AppRelease release, {DownloadProgress? onProgress}) =>
      Future.error(const UpdateException(UpdateFailure.signature));
}

/// Network URLs of every rendered [Image], unwrapping decode-size wrappers.
List<String> networkImageUrls(WidgetTester tester) => [
  for (final image in tester.widgetList<Image>(find.byType(Image)))
    switch (image.image) {
      NetworkImage(:final url) => url,
      ResizeImage(imageProvider: NetworkImage(:final url)) => url,
      _ => '',
    },
];

Map<String, dynamic> post(int id, {List<String> tags = const []}) => {
  'id': id,
  'url': '',
  'previewUrl': '',
  'tags': tags,
};

/// An app whose download history holds [saved], written to [location].
Future<AppState> _stateWithDownload(
  SavedPost saved,
  String location, {
  BoardRepository? repository,
  AppSettings settings = const AppSettings(),
}) async {
  final posts = MemoryPostStore();
  await posts.saveDownloads([
    DownloadRecord(saved: saved, savedAt: DateTime(2026), location: location),
  ]);
  final state = AppState(
    repository: repository ?? FakeRepo(const [[]]),
    store: MemoryStore()
      ..selected = saved.board
      ..settings = settings,
    postStore: posts,
  );
  await state.initialize();
  return state;
}

/// A 1 x 1 PNG.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

/// Answers `id:` lookups with a full-size file for that post.
class _PageRepo extends FakeRepo {
  _PageRepo() : super(const [[]]);
  final List<List<String>> lookups = [];
  @override
  Future<List<Map<String, dynamic>>> fetch({
    required Board board,
    required List<String> tags,
    required int limit,
    required int page,
    required bool random,
    int? randomSeed,
    Credentials? credentials,
    bool feed = false,
  }) async {
    final id = tags.isEmpty
        ? null
        : RegExp(r'^id:(\d+)$').firstMatch(tags.first);
    if (id == null) return const [];
    lookups.add(tags);
    return [
      {
        'id': id[1],
        'url': 'https://x/${id[1]}-full.jpg',
        'previewUrl': 'https://x/${id[1]}.jpg',
      },
    ];
  }
}
