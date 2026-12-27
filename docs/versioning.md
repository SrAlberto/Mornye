# Versiones y siguiente release

Dónde se indica la versión de Mornye y qué hay que tocar para generar la
siguiente release (Android y Windows).

## Dónde está la versión

| Archivo | Qué contiene | ¿A mano? | Lo usa |
| --- | --- | --- | --- |
| `pubspec.yaml` | `version: X.Y.Z[-beta.N]+M` (ahora `5.5.6-beta.2+190`) | **Sí** | Flutter para `versionName` (`X.Y.Z[-beta.N]`) y `versionCode` base (`M`); de aquí lo toman Android, Windows y el CI. |
| `lib/constants/app_info.dart` | `AppInfo.version` y `AppInfo.buildNumber` (ahora `'5.5.6-beta.2'` y `'190'`) | **Sí** | Lo muestra la app (Ajustes/Acerca), los diagnósticos y el updater (`UpdateChecker` compara con `AppInfo.version`). Se mantiene sincronizado a mano con `pubspec.yaml`. |
| `android/app/build.gradle.kts` | `versionCode = flutter.versionCode` y `versionName = flutter.versionName` | No | Gradle lo deriva de `pubspec.yaml`; no se edita para una release. |
| `.github/workflows/release.yml` | Versión de la release = tag `v*` empujado o entrada `version` de `workflow_dispatch` | **Sí (vía tag)** | Valida el formato, detecta prerelease (`-alpha`, `-beta`, `-preview`, `-rc`) y nombra APKs, instaladores y releases. **No lee `pubspec.yaml`**: el tag debe coincidir con la versión de `pubspec.yaml`/`AppInfo`. |
| `CHANGELOG.md` | Sección `## [X.Y.Z[-beta.N]] - AAAA-MM-DD` (o `## [Unreleased]`) | **Sí** | `scripts/release_notes.py` toma esa sección como notas de la release; si no existe, usa `Unreleased` y, si tampoco, la lista de commits. |
| `docs/FORK_CHANGES.md` | Registro manual de cambios del fork | Sí (informativo) | No lo usa el build ni el CI. |
| `apps.json` | Manifiesto AltStore/SideStore para la IPA de iOS (`version`, `downloadURL`) | Sí | Solo iOS. En el fork el job `update-altstore` está deshabilitado y no afecta a Android ni Windows; suele estar desactualizado. |
| `.fvmrc` | Versión de Flutter (`"3.50.4"`) | No para releases | Fija el SDK que usa el CI (`flutter-version-file`) y `scripts/build_android.sh` comprueba que coincida. No es la versión de la app. |
| `windows/runner/CMakeLists.txt`, `windows/runner/Runner.rc` | Versión embebida en `mornye.exe` | No | Flutter los rellena con la versión de `pubspec.yaml`. |
| `windows/installer/mornye.iss` | `AppVersion` y `NumericVersion` | No | Los pasa `scripts/package_windows.ps1 -Version <tag>`: `AppVersion` = tag sin `v`, `NumericVersion` = `X.Y.Z.0`. |

### versionCode de Android

`android/app/build.gradle.kts` usa `versionCode = flutter.versionCode`, que es
el número `M` de `pubspec.yaml` después de `+`. Al compilar con
`--split-per-abi`, Flutter suma un prefijo por ABI
(`ABI_VERSION * 1000 + M`):

| APK | versionCode con `+190` |
| --- | --- |
| `arm64-v8a` | `2190` (`2000 + 190`) |
| `armeabi-v7a` | `1190` (`1000 + 190`) |
| universal | `190` |

Android exige un `versionCode` estrictamente mayor para instalar una
actualización encima. Por tanto, **el siguiente build number debe ser mayor que
190** (por ejemplo `191`); si no, la instalación sobre `5.5.6-beta.2` falla.

## Qué tocar para la siguiente release

Ejemplo con la próxima beta `5.5.6-beta.3` y build `191`:

1. `pubspec.yaml`: cambiar `version: 5.5.6-beta.2+190` por
   `version: 5.5.6-beta.3+191` (el build `191` debe ser mayor que el `190`
   actual).
2. `lib/constants/app_info.dart`: poner `version = '5.5.6-beta.3'` y
   `buildNumber = '191'`, iguales a `pubspec.yaml`.
3. `CHANGELOG.md`: añadir la sección `## [5.5.6-beta.3] - AAAA-MM-DD` (o
   actualizar `## [Unreleased]`) con las notas visibles para el usuario.
4. `docs/FORK_CHANGES.md` (opcional): anotar la versión/build y los cambios
   propios del fork.
5. Commit y push a `main-new`.
6. Crear y empujar el tag con prefijo `v` y sin `+build`:
   `git tag v5.5.6-beta.3` y `git push origin v5.5.6-beta.3`.
   Ese tag dispara `.github/workflows/release.yml`. Como alternativa se puede
   lanzar el workflow a mano con `version = v5.5.6-beta.3`.
7. El CI compila y publica:
   - Android en `SrAlberto/Mornye` (APKs, `.idsig` y `SHA256SUMS.txt`).
   - Windows en `SrAlberto/Mornye-Desktop` (instalador y portable). La variable
     `DESKTOP_RELEASES_PUBLIC=true` hace que la release de escritorio se
     publique directamente en vez de quedar en borrador.

## Comprobaciones antes de publicar

- `version` de `pubspec.yaml`, `AppInfo.version` y el tag (sin `v`) coinciden.
- `AppInfo.buildNumber` coincide con el número tras `+` en `pubspec.yaml` y es
  mayor que el build de la release instalada (ahora `> 190`).
- Existe la sección de `CHANGELOG.md` para esa versión (o `Unreleased`).
- El updater de escritorio lee las releases de `SrAlberto/Mornye-Desktop` y el
  de Android las de `SrAlberto/Mornye`, y compara contra `AppInfo.version`; en
  betas/prereleases el canal de actualizaciones debe ser `preview`.

## Valores actuales (27/12/2026)

- `pubspec.yaml`: `5.5.6-beta.2+190`
- `lib/constants/app_info.dart`: `version = '5.5.6-beta.2'`, `buildNumber = '190'`
- Último tag publicado: `v5.5.6-beta.2`
- Próximo build number mínimo: `191`
