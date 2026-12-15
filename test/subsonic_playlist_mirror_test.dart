import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:mornye/models/library_collections.dart';
import 'package:mornye/services/library_collections_database.dart';
import 'package:mornye/services/network_library_scanner.dart';
import 'package:mornye/services/library_database.dart';
import 'package:mornye/services/network_storage_service.dart';
import 'package:mornye/services/subsonic_playlist_mirror.dart';

import 'support/library_native_fixture.dart';
import 'support/subsonic_fixture.dart';

Map<String, dynamic> serverSong(String id, String title) => {
  'id': id,
  'title': title,
  'artist': 'An artist',
  'album': 'An album',
  'suffix': 'flac',
  'contentType': 'audio/flac',
  'duration': 200,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;

  late SubsonicFixture server;
  late NetworkStorageService storage;
  late Database libraryDb;
  late Database collectionsDb;
  late LibraryDatabase library;
  late LibraryCollectionsDatabase collections;
  late SubsonicPlaylistMirror mirror;
  late Directory covers;
  late NetworkConnection connection;

  String rowIdFor(String songId) {
    final source = NetworkStorageService.source(
      connection.id,
      subsonicSongPath(songId, 'flac'),
    );
    return 'network_${sha256.convert(utf8.encode(source))}';
  }

  Future<void> addLibrarySong(String songId, String title) async {
    final source = NetworkStorageService.source(
      connection.id,
      subsonicSongPath(songId, 'flac'),
    );
    await addNativeLibraryTrack(
      libraryDb,
      nativeLibraryTrack(rowIdFor(songId), path: source),
      source: 'source',
    );
    // The row name comes from the scan, so make it match the server title.
    await libraryDb.update(
      'library',
      {'track_name': title},
      where: 'id = ?',
      whereArgs: [rowIdFor(songId)],
    );
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    server = await SubsonicFixture.start();
    connection = server.connection();
    String? saved;
    storage = NetworkStorageService(
      read: () async => saved,
      write: (value) async => saved = value,
      ensureAccess: (_) async {},
    );
    await storage.save(connection);

    libraryDb = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await createNativeLibraryFixture(libraryDb);
    library = LibraryDatabase.withDatabase(libraryDb);
    final collectionsDir = await Directory.systemTemp.createTemp(
      'mirror-collections-',
    );
    addTearDown(() async {
      await collectionsDb.close();
      await collectionsDir.delete(recursive: true);
    });
    collectionsDb = await LibraryCollectionsDatabase.openWithFactory(
      databaseFactoryFfi,
      '${collectionsDir.path}/collections.db',
    );
    collections = LibraryCollectionsDatabase.withDatabase(collectionsDb);
    covers = await Directory.systemTemp.createTemp('mirror-covers-');
    mirror = SubsonicPlaylistMirror(
      library: library,
      collections: collections,
      storage: storage,
      coversDirectory: () async => covers,
    );
    await addLibrarySong('s1', 'One');
    await addLibrarySong('s2', 'Two');
  });

  tearDown(() async {
    await storage.dispose();
    await server.close();
    await libraryDb.close();
    await covers.delete(recursive: true);
  });

  final mirrorId = subsonicMirroredPlaylistId('fixture', 'pl1');

  test('creates, updates, reorders and deletes server mirrors', () async {
    server.cover = [9, 9, 9];
    server.playlists = [
      {
        'id': 'pl1',
        'name': 'Server list',
        'owner': 'listener',
        'coverArt': 'playlist-cover',
        'songCount': 4,
        'entry': [
          serverSong('s1', 'One'),
          serverSong('missing', 'Not scanned'),
          serverSong('s2', 'Two'),
          serverSong('s1', 'One'),
        ],
      },
      {
        'id': 'pl2',
        'name': 'Second',
        'entry': [serverSong('s2', 'Two')],
      },
    ];

    expect(await mirror.mirror(connection), isTrue);
    expect(isSubsonicMirroredPlaylist(mirrorId), isTrue);

    var rows = await collections.loadMirroredPlaylistRows('subsonic:fixture:');
    expect(rows.map((r) => r.id), contains(mirrorId));
    expect(rows.firstWhere((r) => r.id == mirrorId).name, 'Server list');
    final coverPath = rows.firstWhere((r) => r.id == mirrorId).coverImagePath;
    expect(coverPath, isNotNull);
    expect(await File(coverPath!).exists(), isTrue);

    // The unscanned song is skipped; the repeat keeps its own place.
    var tracks = await collections.loadPlaylistTracks(mirrorId);
    expect(tracks.map((t) => t.id), [
      rowIdFor('s1'),
      rowIdFor('s2'),
      rowIdFor('s1'),
    ]);
    expect(tracks.map((t) => t.name), ['One', 'Two', 'One']);
    expect(tracks.every((t) => t.source == 'local'), isTrue);

    // A rescan renames, reorders and drops the second playlist.
    server.playlists = [
      {
        'id': 'pl1',
        'name': 'Renamed on server',
        'entry': [serverSong('s2', 'Two'), serverSong('s1', 'One')],
      },
    ];
    expect(await mirror.mirror(connection), isTrue);

    rows = await collections.loadMirroredPlaylistRows('subsonic:fixture:');
    expect(rows.map((r) => r.id), [mirrorId]);
    expect(rows.single.name, 'Renamed on server');
    // The server dropped its coverArt, so the stored cover goes too.
    expect(rows.single.coverImagePath, isNull);
    tracks = await collections.loadPlaylistTracks(mirrorId);
    expect(tracks.map((t) => t.id), [rowIdFor('s2'), rowIdFor('s1')]);

    // The server emptied its list: the mirror leaves Biblioteca.
    server.playlists = [];
    expect(await mirror.mirror(connection), isTrue);
    expect(
      await collections.loadMirroredPlaylistRows('subsonic:fixture:'),
      isEmpty,
    );
    expect(await collections.loadPlaylistTracks(mirrorId), isEmpty);
  });

  Future<NetworkConnection> saveOtherConnection(String id) async {
    final other = NetworkConnection(
      id: id,
      name: 'Other server',
      protocol: NetworkProtocol.subsonic,
      address: connection.address,
      username: connection.username,
      password: connection.password,
    );
    await storage.save(other);
    return other;
  }

  Future<void> seedMirror(String connectionId, String serverPlaylistId) =>
      collections.upsertPlaylist(
        id: subsonicMirroredPlaylistId(connectionId, serverPlaylistId),
        name: 'Seeded',
        createdAt: '2026-01-01T00:00:00.000Z',
        updatedAt: '2026-01-01T00:00:00.000Z',
      );

  test('a mirror of another saved connection is untouched', () async {
    await saveOtherConnection('other-connection');
    // A playlist this server does not have, mirrored by the other saved
    // connection (its own server): mirroring here must not touch it.
    await seedMirror('other-connection', 'pl-other');
    server.playlists = [
      {
        'id': 'pl1',
        'name': 'Mine',
        'entry': [serverSong('s1', 'One')],
      },
    ];

    await mirror.mirror(connection);

    final remaining = await collections.loadMirroredPlaylistRows('subsonic:');
    expect(
      remaining.map((r) => r.id),
      unorderedEquals([
        subsonicMirroredPlaylistId('fixture', 'pl1'),
        subsonicMirroredPlaylistId('other-connection', 'pl-other'),
      ]),
    );
  });

  test('the same server playlist mirrored twice collapses to one', () async {
    await saveOtherConnection('other-connection');
    // The same playlist mirrored under an earlier connection id (the
    // connection was recreated): one copy must survive, not all of them.
    await seedMirror('other-connection', 'pl1');
    server.playlists = [
      {
        'id': 'pl1',
        'name': 'Mine',
        'entry': [serverSong('s1', 'One')],
      },
    ];

    await mirror.mirror(connection);

    final remaining = await collections.loadMirroredPlaylistRows('subsonic:');
    expect(remaining.map((r) => r.id), [
      subsonicMirroredPlaylistId('fixture', 'pl1'),
    ]);
    expect(
      (await collections.loadPlaylistTracks(remaining.single.id)).single.name,
      'One',
    );
  });

  test('mirrors of a deleted connection are removed', () async {
    // No such saved connection: its mirrors are orphans, even for playlists
    // this server still has or dropped long ago.
    await seedMirror('ghost-connection', 'pl1');
    await seedMirror('ghost-connection', 'pl-gone');
    server.playlists = [
      {
        'id': 'pl1',
        'name': 'Mine',
        'entry': [serverSong('s1', 'One')],
      },
    ];

    await mirror.mirror(connection);

    final remaining = await collections.loadMirroredPlaylistRows('subsonic:');
    expect(remaining.map((r) => r.id), [
      subsonicMirroredPlaylistId('fixture', 'pl1'),
    ]);
  });

  test('a cancelled mirror still deletes what the server dropped', () async {
    server.playlists = [
      {
        'id': 'pl1',
        'name': 'Kept',
        'entry': [serverSong('s1', 'One')],
      },
      {
        'id': 'pl2',
        'name': 'Dropped',
        'entry': [serverSong('s2', 'Two')],
      },
    ];
    await mirror.mirror(connection);

    server.playlists = [
      {
        'id': 'pl1',
        'name': 'Kept',
        'entry': [serverSong('s1', 'One')],
      },
    ];
    // Cancelled from the start: nothing is rewritten, but the dropped
    // playlist's mirror must not linger.
    expect(await mirror.mirror(connection, isCancelled: () => true), isTrue);

    final remaining = await collections.loadMirroredPlaylistRows('subsonic:');
    expect(remaining.map((r) => r.id), [
      subsonicMirroredPlaylistId('fixture', 'pl1'),
    ]);
  });

  test(
    'the scan imports playlists from its streamed rows, in the moment',
    () async {
      await saveOtherConnection('other-connection');
      // A stale copy of the same server playlist under an earlier connection:
      // the in-scan import must replace it, not wait for a later pass.
      await seedMirror('other-connection', 'pl1');
      // s3/s4 are not in the Library database: only the rows captured while
      // streaming the catalog can resolve them.
      server.library = [
        {...serverSong('s3', 'Three'), 'albumId': 'album1'},
        {...serverSong('s4', 'Four'), 'albumId': 'album1'},
      ];
      server.playlists = [
        {
          'id': 'pl1',
          'name': 'In scan',
          'entry': [serverSong('s4', 'Four'), serverSong('s3', 'Three')],
        },
      ];
      final scanner = NetworkLibraryScanner(
        storage: storage,
        supportDirectory: () async => covers,
        temporaryDirectory: () async => covers,
        importSubsonicPlaylists:
            ({
              required connection,
              required playlists,
              required rowsBySongId,
              required refreshCovers,
            }) async {
              await mirror.importFromScanRows(
                connection: connection,
                playlists: playlists,
                rowsBySongId: rowsBySongId,
                refreshCovers: refreshCovers,
              );
            },
      );

      final scanFile = await scanner.scan(
        'network://${connection.id}/',
        checkpoint: () async {},
        onProgress: (_, _, _) {},
      );
      addTearDown(scanFile.delete);

      final remaining = await collections.loadMirroredPlaylistRows('subsonic:');
      expect(remaining.map((r) => r.id), [
        subsonicMirroredPlaylistId('fixture', 'pl1'),
      ]);
      final tracks = await collections.loadPlaylistTracks(remaining.single.id);
      expect(tracks.map((t) => t.name), ['Four', 'Three']);
    },
  );
}
