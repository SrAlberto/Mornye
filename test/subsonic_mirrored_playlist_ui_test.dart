import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/l10n/l10n.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/providers/download_queue_provider.dart';
import 'package:mornye/providers/library_collections_provider.dart';
import 'package:mornye/providers/local_library_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/screens/library_tracks_folder_screen.dart';
import 'package:mornye/services/link/desktop/link_desktop_host.dart';
import 'package:mornye/theme/app_theme.dart';
import 'package:mornye/utils/desktop_platform.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixed_settings.dart';
import 'support/tooltip_finder.dart';

const _mirroredId = 'subsonic:fixture:abc123';

final _entries = [
  for (final id in ['a', 'b'])
    CollectionTrackEntry(
      key: id,
      addedAt: DateTime(2026),
      track: Track(
        id: id,
        name: 'Song $id',
        artistName: 'Artist',
        albumName: 'Album',
        duration: 180,
      ),
    ),
];

class _Collections extends LibraryCollectionsNotifier {
  _Collections(this.playlistId);

  final String playlistId;

  @override
  LibraryCollectionsState build() => LibraryCollectionsState(
    isLoaded: true,
    playlists: [
      UserPlaylistCollection(
        id: playlistId,
        name: 'Server mix',
        coverImagePath: '/missing/cover.jpg',
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
        tracks: _entries,
      ),
    ],
  );

  @override
  Future<void> ensurePlaylistLoaded(String id) async {}
}

class _Library extends LocalLibraryNotifier {
  @override
  LocalLibraryState build() => LocalLibraryState();
}

class _History extends DownloadHistoryNotifier {
  @override
  DownloadHistoryState build() => DownloadHistoryState();
}

class _Host extends LinkDesktopHost {
  @override
  LinkDesktopHostState build() => const LinkDesktopHostState();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => debugDesktopPlatformOverride = null);

  Future<void> open(WidgetTester tester, String playlistId) async {
    tester.view.physicalSize = const Size(430, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsProvider.overrideWith(FixedSettingsNotifier.new),
          libraryCollectionsProvider.overrideWith(
            () => _Collections(playlistId),
          ),
          linkDesktopHostProvider.overrideWith(_Host.new),
          localLibraryProvider.overrideWith(_Library.new),
          downloadHistoryProvider.overrideWith(_History.new),
          downloadHistoryVisibleBatchExistsProvider.overrideWith(
            (ref, request) => const {},
          ),
          localLibraryCoverProvider.overrideWith((ref, request) async => null),
          localLibraryFirstCoverProvider.overrideWith(
            (ref, request) async => null,
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: LibraryTracksFolderScreen(
            mode: LibraryTracksFolderMode.playlist,
            playlistId: playlistId,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Server mix'), findsWidgets);
  }

  Future<void> openMoreMenu(WidgetTester tester) async {
    await tester.tap(findByTooltip('Show menu').hitTestable().first);
    await tester.pumpAndSettle();
  }

  testWidgets('a server mirror offers no editing actions', (tester) async {
    await open(tester, _mirroredId);
    await openMoreMenu(tester);

    // Material keeps the ways to send on a page of their own.
    if (find.text('Send and share').evaluate().isNotEmpty) {
      await tester.tap(find.text('Send and share'));
      await tester.pumpAndSettle();
    }

    // Playing and exporting stay; every edit is gone.
    expect(find.text('Export as M3U8'), findsOneWidget);
    expect(find.text('Rename playlist'), findsNothing);
    expect(find.text('Change cover image'), findsNothing);
    expect(find.text('Remove cover image'), findsNothing);
    expect(find.text('Edit order'), findsNothing);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    // Selecting songs does not offer removing them from the mirror.
    await tester.longPress(find.text('Song a').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('Remove from playlist'), findsNothing);
  });

  testWidgets('a local playlist still offers its editing actions', (
    tester,
  ) async {
    await open(tester, 'mix');
    await openMoreMenu(tester);

    expect(find.text('Rename playlist'), findsOneWidget);
    expect(find.text('Change cover image'), findsOneWidget);
    expect(find.text('Remove cover image'), findsOneWidget);
    expect(find.text('Edit order'), findsOneWidget);
  });
}
