DONE: Android stream-only region routing, encrypted settings, Nord and custom proxies, settings UI, and instrumented import/toggle helpers. Visual verification is the manager's; no browser or device used.

Gates (from android/):
- `./gradlew --no-daemon testReleaseUnitTest`: BUILD SUCCESSFUL. Routing XML: 12 tests, 0 failures, 0 errors.
- RED: temporarily allowing port 0: `CustomValidationTest > invalidValuesFail FAILED`; `java.lang.AssertionError at CustomValidationTest.kt:9`; assertion: `assertNotNull(validate(good.copy(port = 0)))`. GREEN: validation restored; full suite BUILD SUCCESSFUL.
- `./gradlew --no-daemon assembleRelease assembleReleaseAndroidTest`: BUILD SUCCESSFUL.
- `git grep -nE 'VpnService|setDefault\(|ProxySelector\.setDefault|HttpLoggingInterceptor' -- android/app/src/main`: only `AppStreamRouter.kt:77`, the documented scoped SOCKS authenticator.
- `git grep -nE 'Log\.(d|i|w|e|v)\(' -- android/app/src/main/java/io/github/rhan1/antenna/routing`: no matches.
- Diff checked against android-v1 merge base; `git diff --check` passed.

Decision: HTTPS proxy uses a per-client TLS-wrapping socket factory. SOCKS authentication requires the JVM-wide authenticator; its credential lookup is restricted to registered SOCKS proxy host/port endpoints. This replaces the process's default authenticator when authenticated SOCKS is used.
