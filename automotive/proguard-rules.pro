# Convoy car app — R8 rules.
# Libraries (Car App Library, Firebase, MapLibre, coroutines) ship their own consumer rules.

# Keep our own classes whole: Car App screens, services and the receiver are created by the
# system or by name, and stack traces stay readable. R8 still shrinks the libraries.
-keep class com.marvelapps.convoy.** { *; }

# Firebase Realtime Database reads values reflectively; keep generic types and annotations.
-keepattributes Signature, *Annotation*, InnerClasses, EnclosingMethod
-keepattributes SourceFile, LineNumberTable

# Optional dependencies some libraries reference but this app doesn't use.
-dontwarn org.slf4j.**
-dontwarn javax.annotation.**
-dontwarn com.google.errorprone.annotations.**
