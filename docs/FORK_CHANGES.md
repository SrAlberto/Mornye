# Registro de cambios del fork

Este fork (`SrAlberto/Mornye`, rama `main-new`) parte de `mornyeapp/Mornye`.
Aquí se registran los cambios propios del fork que no vienen de upstream:
funcionalidades nuevas, cambios de compilación, publicación y CI. Para lo
visible al usuario que va en una release, añade también su entrada en
[`CHANGELOG.md`](../CHANGELOG.md).

## Cómo añadir una entrada

Al terminar un cambio, añádelo arriba del todo en *Sin publicar* o en la
sección de la versión correspondiente, con la fecha, el área y un resumen
claro. Cuando se publique, muévelo a su versión.

```markdown
## [Sin publicar] — AAAA-MM-DD

### Área (Subsonic, Discord, Release, CI, …)

- **Título corto**: qué hace y cómo se usa, en una o dos frases.
```

---

## Sin publicar

_(vacío por ahora)_

---

## 5.6.8-beta.1 — 2 de enero de 2027

### Versión

- Versión `5.6.8-beta.1` (build `193`), siguiente beta tras la estable
  `5.6.7`. Incluye el merge de Mornye `5.6.7` en `main-new`.

---

## 5.6.2-beta.1 — 28 de diciembre de 2026

### Versión

- Versión `5.6.2-beta.1` (build `192`), siguiente beta tras la estable
  `5.6.1`. Incluye el merge de Mornye `5.6.1` en `main-new`.

---

## 5.6.1-beta.1 — 27 de diciembre de 2026

### Versión

- Versión `5.6.1-beta.1` (build `191`), siguiente beta tras la estable
  `5.6.0`. Incluye el merge de Mornye `5.6.0` en `main-new`.

---

## 5.6.0-beta.2 — 26 de diciembre de 2026

### Versión

- Versión `5.5.6-beta.2` (build `190`). Se mantienen alineados a mano
  `pubspec.yaml` (`version:`) y `lib/constants/app_info.dart`
  (`AppInfo.version` y `buildNumber`).

---

## 14–15 de diciembre de 2026

### Subsonic: playlists como listas nativas de solo lectura

Las playlists del servidor Subsonic/OpenSubsonic (incluida una instancia de
Navidrome, etc.) se espejan en las listas nativas de Mornye y se pueden usar
como cualquier lista de Biblioteca, sin poder modificarlas.

- **Cliente** (`lib/services/network_storage_subsonic.dart`): nuevos
  `SubsonicPlaylist`, `playlists()`, `playlist(id)` (getPlaylist completo, con
  canciones), `playlistSongs(id)` y `cachedCoverId()`. Navegación en
  Almacenamiento en red → Subsonic → Playlists →
  `subsonic/playlist/<id>/`, además de Artists y Albums en la raíz.
- **Espejo** (`lib/services/subsonic_playlist_mirror.dart`): usa las tablas
  nativas `playlists` y `playlist_tracks`, sin migraciones de esquema. El id es
  estable: `subsonic:<connId>:<sha256(playlistId)>`. Se actualiza en sitio con
  INSERT/UPDATE (no UPSERT, para no romper los triggers de Link), y sincroniza
  título, orden, portada, canciones repetidas y omite canciones no escaneadas.
- **Limpieza**: en cada importación se borran duplicados del mismo servidor
  espejados por otra conexión y huérfanos de conexiones inexistentes; se
  respetan los espejos de otras conexiones guardadas. La limpieza se hace
  aunque el espejo se cancele. Al borrar una conexión se limpian sus espejos.
- **Solo lectura**: el notifier bloquea altas, edición, borrado, reordenado y
  arrastre sobre espejos; la UI oculta acciones de edición en menús de lista,
  rejilla, barra lateral, barra de selección y selector de playlist. Las
  tarjetas muestran el distintivo «Del servidor» (ARB en/es, l10n regenerada).
- **Importación durante el escaneo**: al empezar el escaneo se piden las
  playlists completas (`getPlaylists` + `getPlaylist` de cada una) y se anota
  qué canciones necesita cada lista. Mientras se transmite el catálogo se
  capturan las filas de esas canciones y, al terminar el bucle —dentro del
  propio escaneo, antes del commit de la biblioteca—, se importan con
  `SubsonicPlaylistMirror.importFromScanRows` (resolviendo contra las filas
  capturadas, sin depender de que las canciones ya estén en la BD) y se
  recargan las colecciones. Ya no hay pasada posterior tras el commit. Si la
  precarga de playlists falla, el escaneo de canciones sigue sin importar.
- **Pruebas**: `test/subsonic_playlist_mirror_test.dart`,
  `test/subsonic_mirrored_playlist_ui_test.dart`,
  `test/subsonic_storage_test.dart` (navegación Playlists) y
  `test/support/subsonic_fixture.dart`.

### Discord Rich Presence en builds de producción

- El job de Android de `release.yml` compila ahora con
  `scripts/build_android.sh --production` (con SDK de Discord) en vez de
  `--lite`; se activó el paso «Prepare pinned Discord SDK» y se quitó
  `MORNYE_DISCORD_SDK: "0"` del entorno del job.
- SDK móvil actualizado a `1.11.25595` y client ID del fork en Android, iOS,
  macOS y escritorio. El SDK se descifra en CI desde
  `DISCORD_MOBILE_SDK_PASSPHRASE`.
- **Diagnóstico**: si un APK contiene `libmornye_discord.so` pero no
  `libdiscord_partner_sdk.so`, se compiló con `MORNYE_DISCORD_SDK=0`. Eso deja
  la app en «SDK no disponible» aunque el SDK esté en disco. La causa típica
  es un build `--lite` previo con el daemon de Gradle o la caché de CMake del
  plugin en `OFF`. Solución: `gradlew --stop`, borrar
  `third_party/mornye_discord/android/.cxx` y recompilar con
  `--production` o `MORNYE_DISCORD_SDK=1`. Comprobación:
  `python scripts/check_backend_apk.py <apk> --backend rust --abis <abis> --discord-sdk`.
- `--lite` sigue disponible para builds sin SDK (CI de PRs sin secretos).

### Actualizaciones

- `lib/services/update_checker.dart` compara también los sufijos de
  pre-release para no ofrecer como actualización una versión anterior a la
  instalada.

### Identidad del fork

- Referencias de repositorio actualizadas a `SrAlberto/Mornye` y
  `SrAlberto/Mornye-Desktop`.
- Huella del certificado de firma Android del fork en `scripts/apk_signing.py`
  y su test, y en la documentación de firma.

### Publicación y CI

- **Release** (`.github/workflows/release.yml`): se dispara con tags `v*` o
  `workflow_dispatch`. Solo se publican **Android** y **Windows x64**; los
  jobs de iOS, macOS, Linux, Flatpak y AltStore están comentados (marcador
  `# --- Disabled for now: only Android + Windows x64 publish. Job: … ---`),
  y `create-release` solo depende de `build-android`, `create-desktop-release`
  solo de `build-windows`.
- Las releases de escritorio se crean en borrador salvo que la variable
  `DESKTOP_RELEASES_PUBLIC` sea `'true'`; la API de GitHub no las muestra a
  quien no está autenticado como propietario.
- **Android**: se instalan los NDK `30.0.16248370` y `28.2.13676358` (con
  reintentos de `sdkmanager`), además de CMake y platform/build-tools; se
  instala `unzip` en Windows x64 antes de Flutter; auditoría de APK con tests
  (`scripts/test_check_backend_apk.py`, `test_apk_signing.py`, etc.).
- `scripts/fetch_desktop_ffmpeg.sh` con extracción zip portable
  (`unzip` → `python3` → `python` → `pwsh`).
- Eliminado el workflow `sync-fork.yml` (la sincronización con upstream se
  hace a mano en `main-new`).

---

## Notas conocidas

- En Windows fallan 3 tests preexistentes de `test/subsonic_storage_test.dart`
  (`a stale cover is revalidated…`, `song metadata keeps 32 covers…`,
  `unchanged artwork keeps its path…`) porque comparan rutas con `/` y en
  Windows se separan con `\`. No están relacionados con los cambios del fork.
- `AppInfo.version`/`buildNumber` (`lib/constants/app_info.dart`) y
  `version` (`pubspec.yaml`) se actualizan a mano y deben coincidir. Las betas
  usan la versión siguiente y el formato `X.Y.Z-beta.N+BUILD`.
