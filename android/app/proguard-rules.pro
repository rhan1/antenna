# Serialization, Media3, OkHttp, and Compose supply consumer rules.
# Preserve application models and generated serializers used by persisted JSON.
-keep @kotlinx.serialization.Serializable class io.github.rhan1.antenna.** { *; }

# Instrumentation links against these public APIs from the tested APK. Preserve
# that surface while allowing the unused extended icon set to be removed.
-keep public class !androidx.compose.material.icons.**,androidx.** { public *; protected *; }
-keep public class kotlin.** { public *; protected *; }
-keep public class kotlinx.coroutines.** { public *; protected *; }
-keep public class io.github.rhan1.antenna.** { public *; protected *; }

# Keep method boundaries stable across the app/instrumentation APKs. R8 still
# removes unreachable classes and members, obfuscates, and shrinks resources.
-dontoptimize
