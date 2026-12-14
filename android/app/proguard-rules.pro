# Keep rules for Aibipi Mobile POS (Offline-First Foundation + Phase 6 WorkManager)

# Preserve Flutter Activity & MethodChannel entry points
-keep class com.aibipi.pos.MainActivity { *; }

# Preserve Flutter background callback lookup for headless isolates (WorkManager)
-keep class io.flutter.view.FlutterCallbackInformation { *; }

# Preserve sqflite & SQLite plugin classes under R8 minification
-keep class com.tekartik.sqflite.** { *; }

# Preserve connectivity_plus classes under R8 minification
-keep class dev.fluttercommunity.plus.connectivity.** { *; }

# Preserve workmanager plugin (BackgroundWorker, Pigeon APIs, debug handlers)
-keep class dev.fluttercommunity.workmanager.** { *; }
-dontwarn dev.fluttercommunity.workmanager.**

# Preserve AndroidX WorkManager workers & Room WorkDatabase reflection under R8
-keep class androidx.work.** { *; }
-dontwarn androidx.work.**
-keep class * extends androidx.work.ListenableWorker {
    public <init>(android.content.Context, androidx.work.WorkerParameters);
}
-keep class * extends androidx.work.Worker {
    public <init>(android.content.Context, androidx.work.WorkerParameters);
}
-keep class androidx.work.impl.WorkDatabase { *; }
-keep class androidx.work.impl.WorkDatabase_Impl { <init>(); }
-keep class * extends androidx.room.RoomDatabase { <init>(); }
