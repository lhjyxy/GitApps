# GitApps by lhjyxy99（雪鉴憬潜）
# 说明：release 目前未开启 minify/shrink（app/build.gradle.kts 未设置
# isMinifyEnabled/isShrinkResources，默认关）。开启混淆涉及 Shizuku
# 反射调用 newProcess、Dhizuku API 与 Flutter 插件注册，须单独一版
# 真机验证五种安装方式后再开，本版不冒险开启；以下 keep 规则为将来
# 开启混淆时预置，保证关键类不被改名/裁剪。
# 无 Gecko/GeckoView 依赖（内置浏览器为系统 WebView），旧 Gecko/
# ExoPlayer/FIDO 残留规则已全部删除。

# 本应用原生类（MainActivity/后台服务/广播/平台视图，Manifest 与
# Flutter 平台视图注册按类名引用）
-keep class com.lhjyxy99.gitapps.** { *; }

# Shizuku（反射调用 Shizuku.newProcess，类名/方法名不可改）
-keep class rikka.shizuku.** { *; }
-dontwarn rikka.shizuku.**

# Dhizuku
-keep class com.rosan.dhizuku.** { *; }
-dontwarn com.rosan.dhizuku.**

# Flutter 引擎与插件注册（GeneratedPluginRegistrant 反射加载插件）
-keep class io.flutter.** { *; }
-dontwarn io.flutter.**
