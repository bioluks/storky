# Home-screen widget provider is referenced from the manifest only.
-keep class com.askingmeric.storky.StorkyWidgetProvider { *; }
# WorkManager / flutter_local_notifications use reflection for receivers.
-keep class com.dexterous.** { *; }
-keep class dev.fluttercommunity.workmanager.** { *; }
# Play Core is referenced by the Flutter embedding for deferred components,
# which Storky does not use (and which F-Droid forbids).
-dontwarn com.google.android.play.core.**
