# Car App Library host binder interfaces must survive shrinking.
-keep class androidx.car.app.** { *; }
-keep class com.bronxcurbwatch.auto.** { *; }
# ML Kit optional script recognizers (we only ship Latin).
-dontwarn com.google.mlkit.vision.text.chinese.**
-dontwarn com.google.mlkit.vision.text.devanagari.**
-dontwarn com.google.mlkit.vision.text.japanese.**
-dontwarn com.google.mlkit.vision.text.korean.**
