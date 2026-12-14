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
    '${sha256.convert(utf8.encode(serverPlaylistId))}';

/// The id prefix of every mirror of connection [connectionId].
String subsonicMirroredPlaylistScope(String connectionId) =>
    '$subsonicMirroredPlaylistPrefix$connectionId:';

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

  /// Mirrors every playlist of [connection]. Returns whether any stored
  /// playlist changed. A playlist whose songs cannot be read keeps its
  /// previous mirror; playlists the server no longer has are deleted.
  Future<bool> mirror(
    NetworkConnection connection, {
    bool refreshCovers = false,
    bool Function()? isCancelled,
  }) async {
    if (connection.protocol != NetworkProtocol.subsonic) return false;
    final client = _storage.openSubsonic(connection);
    try {
      final serverPlaylists = await client.playlists();
      final scope = subsonicMirroredPlaylistScope(connection.id);
      final existing = {
        for (final row in await _collections.loadMirroredPlaylistRows(scope))
          row.id: row,
      };
      final stamp = DateTime.now().toIso8601String();
      final mirroredIds = <String>{};
      var changed = false;
      var skippedSongs = 0;
      for (final playlist in serverPlaylists) {
        if (isCancelled?.call() == true) return changed;
        final mirrorId = subsonicMirroredPlaylistId(connection.id, playlist.id);
        mirroredIds.add(mirrorId);
        try {
          final tracks = await _resolveTracks(
            connection,
            await client.playlistSongs(playlist.id),
            onSkipped: () => skippedSongs++,
          );
          if (isCancelled?.call() == true) return changed;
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
    } finally {
      client.close();
    }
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
      tracks.add(
        UnifiedLibraryItem.fromLocalLibrary(
          LocalLibraryItem.fromJson(row),
        ).toTrack(),
      );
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
