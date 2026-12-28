part of 'network_library_scanner.dart';

extension on NetworkLibraryScanner {
  Future<LibraryScanNDJSONFile> _scanSubsonic(
    NetworkConnection connection, {
    required bool forceFullScan,
    required Future<void> Function() checkpoint,
    required void Function(int, int, String) onProgress,
    void Function(File output)? onOutput,
  }) async {
    await checkpoint();
    final client = _storage.openSubsonic(connection);
    _activeSubsonic = client;
    File? file;
    RandomAccessFile? output;
    var complete = false;
    try {
      final temp = await Directory(
        '${(await _temporaryDirectory()).path}/network_scans',
      ).create(recursive: true);
      final covers = await Directory(
        '${(await _supportDirectory()).path}/library_covers',
      ).create(recursive: true);
      // The playlists to import when the catalog has streamed: remember
      // which songs they need so their rows can be kept as they pass by.
      // A failed fetch must not fail the scan, and without the server's
      // authoritative list no cleanup is safe, so it stays null then.
      List<SubsonicPlaylist>? playlists;
      final wantedSongIds = <String>{};
      final playlistRows = <String, Map<String, dynamic>>{};
      if (_importSubsonicPlaylists != null) {
        try {
          final listed = await client.playlists();
          final complete = <SubsonicPlaylist>[];
          for (final playlist in listed) {
            await checkpoint();
            // getPlaylists carries no songs; fetch each playlist in full so
            // the import knows its songs without asking the server again.
            final full = await client.playlist(playlist.id);
            complete.add(full);
            for (final song in full.songs) {
              wantedSongIds.add(song.id);
            }
          }
          playlists = complete;
        } on StateError {
          rethrow;
        } catch (error, stack) {
          _log.e(
            'Subsonic playlists unavailable during library sync',
            error,
            stack,
          );
          playlists = null;
          wantedSongIds.clear();
        }
      }
      file = File('${temp.path}/${NetworkStorageService.newId()}.ndjson');
      final writer = await _openOutput(file);
      output = writer;
      onOutput?.call(file);
      final buffer = StringBuffer();
      final artwork = <String, String?>{};
      final started = DateTime.now();
      var count = 0;
      var buffered = 0;
      await for (final song in client.catalog(checkpoint: checkpoint)) {
        await checkpoint();
        String? cover;
        if (song.coverId.isNotEmpty) {
          if (!artwork.containsKey(song.coverId)) {
            // A search3 catalog keeps no album's songs together.
            if (artwork.length >= 20000) artwork.remove(artwork.keys.first);
            try {
              artwork[song.coverId] = await client.cachedCover(
                song,
                covers,
                refresh: forceFullScan,
              );
            } catch (_) {
              await checkpoint();
              artwork[song.coverId] = null;
              _log.w('Subsonic artwork unavailable during library sync');
            }
          }
          cover = artwork[song.coverId];
        }
        await checkpoint();
        final source = NetworkStorageService.source(connection.id, song.path);
        final row = networkLibraryRow(source, song.entry, song.metadata);
        row['id'] = 'network_${sha256.convert(utf8.encode(source))}';
        if (client.catalogNewestFirst) {
          // The Library sorts latest by scannedAt: keep the server's order.
          row['scannedAt'] = started
              .subtract(Duration(milliseconds: count))
              .toIso8601String();
        }
        if (cover != null) row['coverPath'] = cover;
        if (wantedSongIds.contains(song.id)) playlistRows[song.id] = row;
        buffer.writeln(jsonEncode(row));
        count++;
        buffered++;
        if (buffered >= 64 || buffer.length >= 64 * 1024) {
          await writer.writeString(buffer.toString());
          buffer.clear();
          buffered = 0;
        }
        onProgress(count, 0, song.title);
      }
      if (buffer.isNotEmpty) await writer.writeString(buffer.toString());
      await writer.flush();
      await writer.close();
      output = null;
      await checkpoint();
      // Import the playlists now, in the same moment as the scan, from the
      // rows just streamed: existing mirrors are updated in place and
      // duplicates/orphans are cleaned before the library commit lands.
      if (playlists != null && _importSubsonicPlaylists != null) {
        try {
          await _importSubsonicPlaylists(
            connection: connection,
            playlists: playlists,
            rowsBySongId: playlistRows,
            refreshCovers: forceFullScan,
          );
        } on StateError {
          rethrow;
        } catch (error, stack) {
          _log.e(
            'Subsonic playlist import during library sync failed',
            error,
            stack,
          );
        }
      }
      complete = true;
      return LibraryScanNDJSONFile(
        file: file,
        expectedCount: count,
        preserveMissingPaths: const [],
      );
    } finally {
      client.close();
      try {
        await output?.close();
      } finally {
        if (!complete && file != null && await file.exists()) {
          await file.delete();
        }
      }
    }
  }
}
