# Serialization, Media3, OkHttp, and Compose supply consumer rules.
# Preserve application models and generated serializers used by persisted JSON.
-keep @kotlinx.serialization.Serializable class io.github.rhan1.antenna.** { *; }
