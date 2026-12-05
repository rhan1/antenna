# AndroidX Test references these optional compile-time annotations only.
-dontwarn com.google.errorprone.annotations.CanIgnoreReturnValue
-dontwarn com.google.errorprone.annotations.MustBeClosed

# Keep instrumentation builds quick; production optimization remains enabled.
-dontoptimize
