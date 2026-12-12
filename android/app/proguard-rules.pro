# 保留 ONNX Runtime Android 所有 JNI 反射类、字段与方法（防止 R8 裁剪 TensorInfo/OnnxValue 等导致 SIGABRT）
-keep class ai.onnxruntime.** { *; }
-keep interface ai.onnxruntime.** { *; }
-keep enum ai.onnxruntime.** { *; }
-dontwarn ai.onnxruntime.**

# 保留本应用原生桥接与编解码类
-keep class com.goodbadminton.good_badminton_app.** { *; }
