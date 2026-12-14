# Keep rules for Aibipi Mobile POS (Offline-First Foundation)

# Preserve Flutter Activity & MethodChannel entry points
-keep class com.aibipi.pos.MainActivity { *; }

# Preserve sqflite & SQLite plugin classes under R8 minification
-keep class com.tekartik.sqflite.** { *; }

# Preserve connectivity_plus classes under R8 minification
-keep class dev.fluttercommunity.plus.connectivity.** { *; }
