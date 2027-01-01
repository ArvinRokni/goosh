# just_audio uses AndroidX Media3/ExoPlayer, which relies on reflection for
# codec/extractor discovery — keep it intact under R8.
-keep class androidx.media3.** { *; }
-dontwarn androidx.media3.**

# shelf's WebSocket/HTTP server runs on dart:io, nothing Java-side to keep.

# Play Core split-install stubs referenced by Flutter's deferred-components
# support; unused here but silence the missing-class warnings.
-dontwarn com.google.android.play.core.**
