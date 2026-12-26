# Keep kotlinx.serialization generated serializers and Ktor classes
-keepattributes *Annotation*, InnerClasses, Signature
-dontnote kotlinx.serialization.AnnotationsKt

-keepclassmembers class kotlinx.serialization.json.** {
    *** Companion;
}
-keepclasseswithmembers class kotlinx.serialization.json.** {
    kotlinx.serialization.KSerializer serializer(...);
}

-keep,includedescriptorclasses class dev.moooyo.tx5companion.api.** { *; }
-keep,includedescriptorclasses class dev.moooyo.tx5companion.api.**$$serializer { *; }

# Keep Ktor CIO / WebSockets / ContentNegotiation runtime hooks
-keep class io.ktor.** { *; }
-dontwarn io.ktor.**
-dontwarn kotlinx.atomicfu.**
-dontwarn org.slf4j.**
-dontwarn java.lang.instrument.**
-dontwarn java.lang.management.**
-dontwarn javax.naming.**
-dontwarn sun.misc.**

