import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import 'package:mornye/models/library_collections.dart';
import 'package:mornye/models/track.dart';
import 'package:mornye/models/unified_library_item.dart';
import 'package:mornye/services/library_collections_database.dart';
import 'package:mornye/services/library_database.dart';
import 'package:mornye/services/network_storage_service.dart';
import 'package:mornye/utils/logger.dart';

final _log = AppLogger('SubsonicPlaylistMirror');

/// The stable id of the native mirror of the Subsonic playlist
/// [serverPlaylistId] of connection [connectionId]. The connection id makes
/// it survive recreating the connection, and the hash keeps any server id
/// (even one with slashes) inside the `subsonic:` namespace.
String subsonicMirroredPlaylistId(
  String connectionId,
  String serverPlaylistId,
) =>
    '$subsonicMirroredPlaylistPrefix$connectionId:'
    '${_serverPlaylistHash(serverPlaylistId)}';

/// The id prefix of every mirror of connection [connectionId].
String subsonicMirroredPlaylistScope(String connectionId) =>
    '$subsonicMirroredPlaylistPrefix$connectionId:';

/// The part of a mirror id that identifies the server playlist across
/// connections: `<connectionId>:<hash>` behind the `subsonic:` prefix.
({String connectionId, String hash})? parseSubsonicMirroredId(String id) {
  final parts = id.split(':');
  if (parts.length != 3 || parts[0] != 'subsonic') return null;
  if (parts[1].isEmpty || parts[2].isEmpty) return null;
  return (connectionId: parts[1], hash: parts[2]);
}

String _serverPlaylistHash(String serverPlaylistId) =>
    sha256.convert(utf8.encode(serverPlaylistId)).toString();

/// Mirrors a Subsonic server's playlists into the native playlist tables,
/// read-only: each successful network scan re-creates, updates, reorders and
/// deletes the mirrors to match the server. Songs are resolved against the
/// Library rows the scan just wrote, so a mirror plays exactly like a local
/// playlist; songs the Library does not have are skipped and counted.
class SubsonicPlaylistMirror {
  SubsonicPlaylistMirror({
    LibraryDatabase? library,
    LibraryCollectionsDatabase? collections,
    NetworkStorageService? storage,
    Future<Directory> Function()? coversDirectory,
  }) : _library = library ?? LibraryDatabase.instance,
       _collections = collections ?? LibraryCollectionsDatabase.instance,
       _storage = storage ?? NetworkStorageService.instance,
       _coversDirectory =
           coversDirectory ??
           (() async => Directory(
             '${(await getApplicationSupportDirectory()).path}/library_covers',
           ));

  final LibraryDatabase _library;
  final LibraryCollectionsDatabase _collections;
  final NetworkStorageService _storage;
  final Future<Directory> Function() _coversDirectory;

  /// Mirrors every playlist of [connection], resolving their songs against
  /// the Library rows already stored. Returns whether any stored playlist
  /// changed. A playlist whose songs cannot be read keeps its previous
  /// mirror; playlists the server no longer has are deleted.
  Future<bool> mirror(
    NetworkConnection connection, {
    bool refreshCovers = false,
    bool Function()? isCancelled,
  }) async {
    if (connection.protocol != NetworkProtocol.subsonic) return false;
    final client = _storage.openSubsonic(connection);
    try {
      final serverPlaylists = await client.playlists();
      return await _importPlaylists(
        connection,
        serverPlaylists,
        client: client,
        refreshCovers: refreshCovers,
        isCancelled: isCancelled,
        resolve: (playlist, onSkipped) async => _resolveTracks(
          connection,
          await client.playlistSongs(playlist.id),
          onSkipped: onSkipped,
        ),
      );
    } finally {
      client.close();
    }
  }

  /// Imports [playlists] (fetched in full, songs included) from the catalog
  /// rows a scan captured as it streamed, keyed by server song id. This is
  /// the in-scan path: playlists land in Biblioteca in the same moment as
  /// the scan instead of in a second pass after it, and a mirror that
  /// already exists is updated right there.
  Future<bool> importFromScanRows({
    required NetworkConnection connection,
    required List<SubsonicPlaylist> playlists,
    required Map<String, Map<String, dynamic>> rowsBySongId,
    bool refreshCovers = false,
    bool Function()? isCancelled,
  }) async {
    if (connection.protocol != NetworkProtocol.subsonic) return false;
    final client = _storage.openSubsonic(connection);
    try {
      return await _importPlaylists(
        connection,
        playlists,
        client: client,
        refreshCovers: refreshCovers,
        isCancelled: isCancelled,
        resolve: (playlist, onSkipped) async =>
            _tracksFromRows(playlist.songs, rowsBySongId, onSkipped),
      );
    } finally {
      client.close();
    }
  }

  Future<bool> _importPlaylists(
    NetworkConnection connection,
    List<SubsonicPlaylist> serverPlaylists, {
    required SubsonicClient client,
    required bool refreshCovers,
    required Future<List<Track>> Function(
      SubsonicPlaylist playlist,
      void Function() onSkipped,
    )
    resolve,
    bool Function()? isCancelled,
  }) async {
    // The server's list is authoritative even if the scan is cancelled
    // halfway through mirroring: stale rows are deleted either way, so a
    // playlist deleted on the server never lingers as an empty shell.
    final scope = subsonicMirroredPlaylistScope(connection.id);
    final allRows = await _collections.loadMirroredPlaylistRows(
      subsonicMirroredPlaylistPrefix,
    );
    final existing = {
      for (final row in allRows)
        if (row.id.startsWith(scope)) row.id: row,
    };
    var changed = false;

    // Duplicates and orphans outside this connection's scope: the same
    // server playlist mirrored under another (earlier) connection id, and
    // mirrors of connections that no longer exist. Left alone they pile
    // up as repeated, often empty, names in Biblioteca.
    final serverHashes = {
      for (final playlist in serverPlaylists) _serverPlaylistHash(playlist.id),
    };
    Set<String>? savedConnectionIds;
    try {
      savedConnectionIds = {
        for (final saved in await _storage.connections()) saved.id,
      };
    } catch (error, stack) {
      _log.e('Saved Subsonic connections unavailable', error, stack);
    }
    final stray = [
      for (final row in allRows)
        if (parseSubsonicMirroredId(row.id) case final parsed?
            when parsed.connectionId != connection.id &&
                (serverHashes.contains(parsed.hash) ||
                    (savedConnectionIds != null &&
                        !savedConnectionIds.contains(parsed.connectionId))))
          row.id,
    ];
    if (stray.isNotEmpty) {
      await _collections.deletePlaylists(stray);
      changed = true;
    }

    final stamp = DateTime.now().toIso8601String();
    final mirroredIds = {
      for (final playlist in serverPlaylists)
        subsonicMirroredPlaylistId(connection.id, playlist.id),
    };
    var skippedSongs = 0;
    for (final playlist in serverPlaylists) {
      if (isCancelled?.call() == true) break;
      final mirrorId = subsonicMirroredPlaylistId(connection.id, playlist.id);
      try {
        final tracks = await resolve(playlist, () => skippedSongs++);
        if (isCancelled?.call() == true) break;
        final previous = existing[mirrorId];
        final name = playlist.name.trim();
        await _collections.replaceMirroredPlaylist(
          id: mirrorId,
          name: name.isEmpty ? 'Playlist' : name,
          createdAt:
              previous?.createdAt ??
              (playlist.created ?? DateTime.now()).toIso8601String(),
          updatedAt: stamp,
          coverImagePath: await _playlistCover(
            client,
            playlist,
            previousCover: previous?.coverImagePath,
            refresh: refreshCovers,
          ),
          tracks: _trackRows(tracks, stamp),
        );
        changed = true;
      } catch (error, stack) {
        _log.e(
          'Subsonic playlist ${playlist.id} could not be mirrored',
          error,
          stack,
        );
      }
    }
    final stale = [
      for (final id in existing.keys)
        if (!mirroredIds.contains(id)) id,
    ];
    if (stale.isNotEmpty) {
      await _collections.deletePlaylists(stale);
      changed = true;
    }
    if (skippedSongs > 0) {
      _log.i('Subsonic playlists skipped $skippedSongs unindexed songs');
    }
    return changed;
  }

  static Track _trackFromRow(Map<String, dynamic> row) =>
      UnifiedLibraryItem.fromLocalLibrary(
        LocalLibraryItem.fromJson(row),
      ).toTrack();

  List<Track> _tracksFromRows(
    List<SubsonicSong> songs,
    Map<String, Map<String, dynamic>> rowsBySongId,
    void Function() onSkipped,
  ) {
    final tracks = <Track>[];
    for (final song in songs) {
      final row = rowsBySongId[song.id];
      if (row == null) {
        onSkipped();
        continue;
      }
      tracks.add(_trackFromRow(row));
    }
    return tracks;
  }

  Future<List<Track>> _resolveTracks(
    NetworkConnection connection,
    List<SubsonicSong> songs, {
    required void Function() onSkipped,
  }) async {
    // The scan stored each song under this id; see the Subsonic scanner.
    final rowIds = [
      for (final song in songs)
        'network_${sha256.convert(utf8.encode(NetworkStorageService.source(connection.id, song.path)))}',
    ];
    final rows = await _library.getByIds(rowIds.toSet().toList());
    final byId = {for (final row in rows) row['id'] as String: row};
    final tracks = <Track>[];
    for (final rowId in rowIds) {
      final row = byId[rowId];
      if (row == null) {
        onSkipped();
        continue;
      }
      tracks.add(_trackFromRow(row));
    }
    return tracks;
  }

  Future<String?> _playlistCover(
    SubsonicClient client,
    SubsonicPlaylist playlist, {
    required String? previousCover,
    required bool refresh,
  }) async {
    if (playlist.coverId.isEmpty) return null;
    try {
      final cover = await client.cachedCoverId(
        playlist.coverId,
        await _coversDirectory(),
        refresh: refresh,
      );
      return cover ?? previousCover;
    } catch (error, stack) {
      _log.e('Subsonic playlist cover unavailable', error, stack);
      return previousCover;
    }
  }

  List<Map<String, String>> _trackRows(List<Track> tracks, String stamp) {
    final keys = playlistImportKeys(tracks).toList();
    return [
      for (var i = 0; i < tracks.length; i++)
        {
          'track_key': keys[i],
          'track_json': jsonEncode(tracks[i].toJson()),
          'added_at': stamp,
        },
    ];
  }
}
