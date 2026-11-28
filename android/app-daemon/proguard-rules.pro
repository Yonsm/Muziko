# 仅保留 JNI 入口类与 native 方法签名，其余 Java 代码由 R8 裁剪与混淆
-keep class org.muziko.core.MuzikoService {
    native <methods>;
}
-keepclassmembers class * {
    native <methods>;
}
