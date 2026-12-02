# Car App Library host binder interfaces must survive shrinking.
-keep class androidx.car.app.** { *; }
-keep class com.bronxcurbwatch.auto.** { *; }
# ML Kit optional script recognizers (we only ship Latin).
-dontwarn com.google.mlkit.vision.text.chinese.**
-dontwarn com.google.mlkit.vision.text.devanagari.**
-dontwarn com.google.mlkit.vision.text.japanese.**
-dontwarn com.google.mlkit.vision.text.korean.**

# ---------------------------------------------------------------------------------------------------------------------
# Background work and motion detection (Team B features). What R8 does and does not need here:
#
# * plateWatchCallbackDispatcher (lib/core/sync/plate_watch.dart) is DART code. R8 shrinks JVM bytecode only; it never
#   sees Dart. The Dart AOT compiler could tree-shake it, which is what @pragma('vm:entry-point') on that function
#   prevents (verified present). No keep rule can or needs to exist for it.
# * Manifest components (ActivityTransitionReceiver, ActivityBootReceiver, BluetoothAclReceiver, CurbWidgetProvider,
#   WorkManager's SystemForegroundService, flutter_local_notifications receivers) are kept automatically by the
#   AAPT2-generated rules from the MERGED manifest. Evidence: the 0.5.0 release build's seeds.txt lists
#   BluetoothAclReceiver and both ScheduledNotification*Receiver classes as kept. The explicit rules below only pin the
#   names so a future manifest edit (or a switch to reflection) cannot silently drop them. They are deliberately narrow.
# * androidx.work:work-runtime 2.11.x ships consumer rules that only -keepnames ListenableWorker subclasses and keep
#   constructors "if the class is kept". Nothing there prevents removal of a worker nobody references, and WorkManager
#   re-creates workers by the CLASS NAME stored in its database (also across app updates), so the plugin's worker is
#   pinned explicitly (class name and the (Context, WorkerParameters) constructor WorkManager calls reflectively).
# ---------------------------------------------------------------------------------------------------------------------
-keep class dev.fluttercommunity.workmanager.BackgroundWorker {
    public <init>(android.content.Context, androidx.work.WorkerParameters);
}
-keep class androidx.work.impl.foreground.SystemForegroundService { <init>(); }
-keep class com.bronxcurbwatch.ActivityTransitionReceiver { <init>(); }
-keep class com.bronxcurbwatch.ActivityBootReceiver { <init>(); }
# Activity Recognition Transition API results are Parcelables read by Play services; its own consumer rules cover the
# gms classes. Our code touches them only through public API, so no extra gms rule is added.

# flutter_local_notifications stores scheduled notifications with Gson (reflection on its model classes); R8 would
# otherwise rename their fields and scheduled alerts would fail to reload after a restart.
-keep class com.dexterous.flutterlocalnotifications.models.** { *; }
-keepattributes Signature
-keepattributes *Annotation*
-keep class com.google.gson.reflect.TypeToken { *; }
-keep class * extends com.google.gson.reflect.TypeToken
