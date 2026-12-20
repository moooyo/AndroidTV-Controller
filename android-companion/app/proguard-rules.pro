# Keep kotlinx.serialization generated serializers and Ktor classes
-keepattributes *Annotation*, InnerClasses
-dontnote kotlinx.serialization.AnnotationsKt

-keepclassmembers class kotlinx.serialization.json.** {
    *** Companion;
}
-keepclasseswithmembers class kotlinx.serialization.json.** {
    kotlinx.serialization.KSerializer serializer(...);
}

-keep,includedescriptorclasses class dev.moooyo.tx5companion.api.**$$serializer { *; }
-keepclassmembers class dev.moooyo.tx5companion.api.** {
    *** Companion;
}
-keepclasseswithmembers class dev.moooyo.tx5companion.api.** {
    kotlinx.serialization.KSerializer serializer(...);
}
