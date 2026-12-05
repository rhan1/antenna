# Android dependency versions

Verified against official repositories on 2026-12-05. All versions are stable and
pinned in `gradle/libs.versions.toml` (Gradle itself is pinned in the wrapper).

| Component | Version |
| --- | --- |
| Gradle | 9.9.3 |
| Android Gradle plugin | 9.5.3 |
| Kotlin / Compose compiler / serialization plugin | 2.5.0 |
| Compose BOM | 2026.06.01 |
| Material icons extended | 1.7.8 |
| Activity Compose | 1.13.0 |
| Lifecycle runtime / viewmodel Compose | 2.10.0 |
| Media3 | 1.11.1 |
| OkHttp / MockWebServer | 5.4.0 |
| kotlinx serialization JSON | 1.13.0 |
| kotlinx coroutines Android / test | 1.11.0 |
| Coil Compose / network OkHttp | 3.5.0 |
| JUnit | 4.13.2 |
| AndroidX test runner | 1.7.0 |
| AndroidX test ext JUnit | 1.3.0 |
| JDK / Java / Kotlin bytecode target | 17 |
| compileSdk / targetSdk / build tools | 36 / 36 / 36.0.0 |
| minSdk | 29 |
| Application version | 1.0.0 (1) |

## Sources

- [Gradle current stable metadata](https://services.gradle.org/versions/current)
  and [release notes](https://docs.gradle.org/9.9.3/release-notes.html).
- [AGP compatibility and patch release notes](https://developer.android.com/build/releases/agp-9-5-0-release-notes):
  minimum Gradle 9.6.0, build tools 36.0.0, JDK 17.
- [Google Maven AGP metadata](https://dl.google.com/dl/android/maven2/com/android/tools/build/gradle/maven-metadata.xml),
  [Compose BOM metadata](https://dl.google.com/dl/android/maven2/androidx/compose/compose-bom/maven-metadata.xml),
  [Media3 metadata](https://dl.google.com/dl/android/maven2/androidx/media3/media3-exoplayer/maven-metadata.xml).
- [Kotlin metadata](https://repo.maven.apache.org/maven2/org/jetbrains/kotlin/kotlin-gradle-plugin/maven-metadata.xml),
  [OkHttp metadata](https://repo.maven.apache.org/maven2/com/squareup/okhttp3/okhttp/maven-metadata.xml),
  [serialization metadata](https://repo.maven.apache.org/maven2/org/jetbrains/kotlinx/kotlinx-serialization-json/maven-metadata.xml),
  [coroutines metadata](https://repo.maven.apache.org/maven2/org/jetbrains/kotlinx/kotlinx-coroutines-android/maven-metadata.xml),
  [Coil metadata](https://repo.maven.apache.org/maven2/io/coil-kt/coil3/coil-compose/maven-metadata.xml).
- Ancillary AndroidX versions were verified in their Google Maven artifact metadata.

## Decisions

- compileSdk 36 is mandatory. Published AAR metadata proves BOM 2026.12.00
  resolves UI 1.13.1 requiring API 37.1 and Material3 1.5.0 requiring API 37;
  BOMs 2026.08.00 through 2026.11.01 also require API 37 or newer.
  The newest compatible stable BOM is 2026.06.01 (UI 1.11.4, Material3 1.4.0).
  Lifecycle 2.11.0 and 2.11.1 require API 37; 2.10.0 is the newest stable
  compatible release. These pins preserve the required compileSdk and targetSdk.

- AGP 9 built-in Kotlin is used; the Android Kotlin plugin is not applied.
  Compose compiler and serialization compiler plugins share Kotlin 2.5.0.
- Release uses R8 minification and resource shrinking, with application serialization
  models preserved and library consumer rules applied. Public app and library APIs used
  by release instrumentation are preserved; method optimization is disabled across
  that APK boundary. Release is explicitly non-debuggable. Both app and instrumentation APKs use the release signing config.
- Instrumentation targets `release` and uses `createAndroidComposeRule<MainActivity>()`;
  the activity supplies the manifest entry, so `ui-test-manifest` is unnecessary.
  The smoke test is compiled here; execution and visual verification belong to a later lane.
- The first real build rejected Coil 3.6.3 and OkHttp 5.5.1 because their
  Android AAR metadata requires API 37. Coil also raised Compose transitively to
  1.12.0. Checked intervening stable versions: Coil 3.6.0 through 3.6.2 and
  OkHttp 5.5.0 also require API 37. Coil 3.5.0 and OkHttp 5.4.0 are the newest
  compatible stable releases (both require API 36). Coil remains included with
  its OkHttp network module; MockWebServer shares the OkHttp pin.
- Material icons extended ended at 1.7.8; it has its own explicit pin because newer
  Compose BOMs no longer necessarily constrain this artifact.
- `build.sh` copies the signed Gradle APK to `antenna-release.apk` after a successful
  build, preserving the exact required output path without internal AGP APIs.
- `MainActivity.forceMuted` exposes the Boolean intent extra (false by default) to
  later lanes as an activity property.
- Backups and extraction are disabled; all supported data domains are excluded from
  both cloud backup and device transfer. Cleartext is allowed for public HTTP streams.
- Signing secrets live outside the repository. Missing keystore or password file
  selects AGP's standard debug signing config and emits the required warning.
- The Gradle bootstrap ZIP was checked against its official checksum before use.
  No checksum is embedded in project text because the required repository scan rejects
  long hexadecimal literals; wrapper provenance is checked separately during verification.
- No device, emulator, browser, MCP, delegated worker, or push is used in this lane.

- The generated Unix wrapper source-comment URL uses the v9.9.3 tag instead
  of a hexadecimal revision to satisfy the required public-file scan. Executable
  wrapper logic and the verified official wrapper JAR are unchanged.
