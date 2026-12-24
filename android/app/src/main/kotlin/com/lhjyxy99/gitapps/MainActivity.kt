package com.lhjyxy99.gitapps

import android.app.Activity
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.BitmapDrawable
import android.graphics.drawable.Drawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.io.ByteArrayOutputStream
import java.io.File
import java.security.KeyStore
import java.security.MessageDigest
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import rikka.shizuku.Shizuku
import com.rosan.dhizuku.api.Dhizuku
import com.rosan.dhizuku.api.DhizukuRequestPermissionListener

class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var initialUrl: String? = null
    private var pendingExport: MethodChannel.Result? = null
    private var pendingExportContent: String? = null
    private var pendingImport: MethodChannel.Result? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        initialUrl = intent?.dataString?.takeIf { isGithubWebUrl(it) }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val url = intent.dataString
        if (url != null && isGithubWebUrl(url)) {
            channel?.invokeMethod("incomingUrl", url)
        }
    }

    override fun onDestroy() {
        // 完成挂起的备份导入/导出 Future，避免 Dart 侧永久等待。
        try { pendingExport?.success(false) } catch (e: Exception) { }
        try { pendingImport?.success(null) } catch (e: Exception) { }
        pendingExport = null
        pendingExportContent = null
        pendingImport = null
        super.onDestroy()
    }

    /** 深链只接受 github.com 的 http/https（与 Manifest 过滤器同口径）。 */
    private fun isGithubWebUrl(url: String): Boolean {
        val uri = Uri.parse(url)
        val scheme = uri.scheme?.lowercase()
        return (scheme == "http" || scheme == "https") &&
            uri.host?.lowercase() == "github.com"
    }

    /**
     * 重活移后台线程执行、结果回主线程交付（MethodChannel.Result
     * 须在主线程回调）：已装列表/图标/状态检测/加解密不再卡 UI。
     */
    private fun asyncResult(
        result: MethodChannel.Result,
        block: () -> Any?,
    ) {
        Thread {
            try {
                val value = block()
                runOnUiThread {
                    try { result.success(value) } catch (e: Exception) { }
                }
            } catch (e: Exception) {
                runOnUiThread {
                    try {
                        result.error("platform_error", e.message, null)
                    } catch (ignored: Exception) { }
                }
            }
        }.apply { isDaemon = true; start() }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "com.lhjyxy99.gitapps/webview",
            WebViewFactory(flutterEngine.dartExecutor.binaryMessenger),
        )
        channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.lhjyxy99.gitapps/platform"
        )
        channel?.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "supportDir" -> result.success(filesDir.absolutePath)
                    "initialUrl" -> {
                        result.success(initialUrl)
                        initialUrl = null
                    }
                    "downloadDir" -> asyncResult(result) {
                        val publicDir = File(
                            Environment.getExternalStoragePublicDirectory(
                                Environment.DIRECTORY_DOWNLOADS
                            ),
                            "GitApps"
                        )
                        val chosen = if (isWritable(publicDir)) {
                            publicDir
                        } else {
                            val external = getExternalFilesDir(
                                Environment.DIRECTORY_DOWNLOADS
                            ) ?: filesDir
                            File(external, "GitApps").apply { mkdirs() }
                        }
                        chosen.absolutePath
                    }
                    "installedApps" -> asyncResult(result) { queryInstalledApps() }
                    "apkPackageInfo" -> {
                        val path = call.argument<String>("path")!!
                        asyncResult(result) { apkPackageInfo(path) }
                    }
                    "appIcon" -> {
                        val pkg = call.argument<String>("packageName")!!
                        asyncResult(result) { appIconPng(pkg) }
                    }
                    "openApp" -> {
                        val pkg = call.argument<String>("packageName")!!
                        val intent = packageManager.getLaunchIntentForPackage(pkg)
                        if (intent == null) {
                            result.success(false)
                        } else {
                            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(intent)
                            result.success(true)
                        }
                    }
                    "uninstallApp" -> {
                        val pkg = call.argument<String>("packageName")!!
                        val intent = Intent(
                            Intent.ACTION_DELETE,
                            Uri.parse("package:$pkg")
                        ).apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
                        startActivity(intent)
                        result.success(true)
                    }
                    "installApk" -> {
                        val path = call.argument<String>("path")!!
                        if (Build.VERSION.SDK_INT >= 26 &&
                            !packageManager.canRequestPackageInstalls()
                        ) {
                            val settingsIntent = Intent(
                                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                Uri.parse("package:$packageName")
                            ).apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
                            startActivity(settingsIntent)
                            result.success(false)
                        } else {
                            val uri = FileProvider.getUriForFile(
                                this, "$packageName.fileprovider", File(path)
                            )
                            val intent = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(
                                    uri,
                                    "application/vnd.android.package-archive"
                                )
                                addFlags(
                                    Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                        Intent.FLAG_ACTIVITY_NEW_TASK
                                )
                            }
                            startActivity(intent)
                            result.success(true)
                        }
                    }
                    "openApkWith" -> {
                        val path = call.argument<String>("path")!!
                        val uri = FileProvider.getUriForFile(
                            this, "$packageName.fileprovider", File(path)
                        )
                        val intent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(
                                uri,
                                "application/vnd.android.package-archive"
                            )
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        val chooser = Intent.createChooser(intent, "选择打开方式")
                            .apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
                        startActivity(chooser)
                        result.success(true)
                    }
                    "openFile", "shareFile" -> {
                        val path = call.argument<String>("path")!!
                        val file = File(path)
                        val uri = FileProvider.getUriForFile(
                            this, "$packageName.fileprovider", file
                        )
                        val mime = android.webkit.MimeTypeMap.getSingleton()
                            .getMimeTypeFromExtension(file.extension.lowercase())
                            ?: "application/octet-stream"
                        val intent = if (call.method == "shareFile") {
                            Intent(Intent.ACTION_SEND).apply {
                                type = mime
                                putExtra(Intent.EXTRA_STREAM, uri)
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            }
                        } else {
                            Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(uri, mime)
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            }
                        }
                        val chooser = Intent.createChooser(
                            intent, if (call.method == "shareFile") "分享文件" else "选择打开方式"
                        ).apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
                        startActivity(chooser)
                        result.success(true)
                    }
                    "shareText" -> {
                        val text = call.argument<String>("text") ?: ""
                        val title = call.argument<String>("title") ?: ""
                        val intent = Intent(Intent.ACTION_SEND).apply {
                            type = "text/plain"
                            putExtra(Intent.EXTRA_TEXT, text)
                            if (title.isNotEmpty()) {
                                putExtra(Intent.EXTRA_SUBJECT, title)
                            }
                        }
                        val chooser = Intent.createChooser(intent, "分享链接")
                            .apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
                        startActivity(chooser)
                        result.success(true)
                    }
                    "installMethodStatus" -> result.success(installMethodStatus())
                    "requestInstallPermission" -> {
                        val method = call.argument<String>("method") ?: ""
                        asyncResult(result) { requestInstallPermission(method) }
                    }
                    "rootInstall" -> {
                        val path = call.argument<String>("path")!!
                        asyncResult(result) { rootInstall(path) }
                    }
                    "shizukuInstall" -> {
                        val path = call.argument<String>("path")!!
                        asyncResult(result) { shizukuInstall(path) }
                    }
                    "dhizukuInstall" -> {
                        val path = call.argument<String>("path")!!
                        asyncResult(result) { dhizukuInstall(path) }
                    }
                    "installerApps" -> asyncResult(result) { installerApps() }
                    "installWithPackage" -> {
                        val path = call.argument<String>("path")!!
                        val pkg = call.argument<String>("packageName")!!
                        result.success(installWithPackage(path, pkg))
                    }
                    "setBackgroundAutoUpdate" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        // setEnabled 返回是否关→开转变：启动同步不算转变，
                        // 不再每启动弹通知权限；用户刚打开开关时才请求。
                        val turnedOn =
                            BackgroundUpdateScheduler.setEnabled(this, enabled)
                        if (turnedOn && Build.VERSION.SDK_INT >= 33 &&
                            checkSelfPermission(
                                android.Manifest.permission.POST_NOTIFICATIONS
                            ) != PackageManager.PERMISSION_GRANTED
                        ) {
                            requestPermissions(
                                arrayOf(android.Manifest.permission.POST_NOTIFICATIONS),
                                4202,
                            )
                        }
                        result.success(true)
                    }
                    "isBatteryExempt" -> {
                        val pm = getSystemService(android.os.PowerManager::class.java)
                        result.success(pm.isIgnoringBatteryOptimizations(packageName))
                    }
                    "openBatterySettings" -> {
                        try {
                            val intent = Intent(
                                Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                                Uri.parse("package:$packageName"),
                            ).apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
                            startActivity(intent)
                            result.success(true)
                        } catch (e: Exception) {
                            val intent = Intent(
                                Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS
                            ).apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
                            startActivity(intent)
                            result.success(true)
                        }
                    }
                    "openUrl" -> {
                        // 外链 scheme 白名单：网页与 tel/mailto 等明确
                        // 外部 scheme 才交系统；file/content/intent/
                        // javascript/data 等一律拒绝，不当跳板。
                        val url = call.argument<String>("url")!!
                        val scheme = Uri.parse(url).scheme?.lowercase()
                        if (scheme == null || scheme !in OPEN_URL_SCHEMES) {
                            result.success(false)
                        } else {
                            try {
                                val intent = Intent(
                                    Intent.ACTION_VIEW, Uri.parse(url)
                                ).apply {
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                }
                                startActivity(intent)
                                result.success(true)
                            } catch (e: Exception) {
                                result.success(false)
                            }
                        }
                    }
                    "openQqGroup" -> {
                        // 直接拉起 QQ 加群，不进浏览器；未装 QQ/TIM 返回
                        // false，由 Dart 层回退打开群链接。
                        val uin = call.argument<String>("groupUin") ?: ""
                        if (!uin.matches(Regex("[0-9]{5,12}"))) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        val uri = Uri.parse(
                            "mqqapi://card/show_pslcard?src_type=internal" +
                                "&version=1&uin=$uin&card_type=group&source=qrcode"
                        )
                        var ok = false
                        for (pkg in listOf(
                            "com.tencent.mobileqq", "com.tencent.tim"
                        )) {
                            try {
                                val intent = Intent(Intent.ACTION_VIEW, uri)
                                    .apply {
                                        setPackage(pkg)
                                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                    }
                                startActivity(intent)
                                ok = true
                                break
                            } catch (e: Exception) {
                                // 未装该包，试下一个
                            }
                        }
                        result.success(ok)
                    }
                    "openUrlChooser" -> {
                        // 系统浏览器选择器：默认弹出选择，可选手机上任意
                        // 浏览器；排除 GitApps 自身（github.com 链接会
                        // 匹配到自己，选回去等于没打开）。
                        val url = call.argument<String>("url")!!
                        val scheme = Uri.parse(url).scheme?.lowercase()
                        if (scheme != "http" && scheme != "https") {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        val view = Intent(Intent.ACTION_VIEW, Uri.parse(url))
                            .apply { addCategory(Intent.CATEGORY_BROWSABLE) }
                        val targets = packageManager
                            .queryIntentActivities(view, PackageManager.MATCH_ALL)
                            .filter { it.activityInfo.packageName != packageName }
                        if (targets.isEmpty()) {
                            result.success(false)
                        } else {
                            val chooser = Intent.createChooser(view, "选择浏览器")
                            val exclude = packageManager
                                .queryIntentActivities(view, PackageManager.MATCH_ALL)
                                .filter { it.activityInfo.packageName == packageName }
                                .map {
                                    android.content.ComponentName(
                                        it.activityInfo.packageName,
                                        it.activityInfo.name,
                                    )
                                }.toTypedArray()
                            if (exclude.isNotEmpty()) {
                                chooser.putExtra(
                                    Intent.EXTRA_EXCLUDE_COMPONENTS, exclude
                                )
                            }
                            chooser.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(chooser)
                            result.success(true)
                        }
                    }
                    "exportBackup" -> {
                        // pending 单槽：已有未完成导入/导出时直接报错，
                        // 不覆盖旧 Future 造成 Dart 侧永久挂死。
                        if (pendingExport != null || pendingImport != null) {
                            result.error("busy", "已有备份导入/导出进行中", null)
                        } else {
                            pendingExport = result
                            pendingExportContent =
                                call.argument<String>("content") ?: ""
                            val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = "application/json"
                                putExtra(
                                    Intent.EXTRA_TITLE,
                                    call.argument<String>("fileName")
                                        ?: "gitapps-backup.json"
                                )
                            }
                            try {
                                startActivityForResult(intent, 4101)
                            } catch (e: Exception) {
                                pendingExport = null
                                pendingExportContent = null
                                result.error("export_failed", e.message, null)
                            }
                        }
                    }
                    "importBackup" -> {
                        if (pendingExport != null || pendingImport != null) {
                            result.error("busy", "已有备份导入/导出进行中", null)
                        } else {
                            pendingImport = result
                            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = "*/*"
                            }
                            try {
                                startActivityForResult(intent, 4102)
                            } catch (e: Exception) {
                                pendingImport = null
                                result.error("import_failed", e.message, null)
                            }
                        }
                    }
                    "secureStore" -> {
                        val key = call.argument<String>("key") ?: ""
                        val value = call.argument<String>("value") ?: ""
                        asyncResult(result) { secureStore(key, value) }
                    }
                    "secureRead" -> {
                        val key = call.argument<String>("key") ?: ""
                        asyncResult(result) { secureRead(key) }
                    }
                    "secureDelete" -> {
                        val key = call.argument<String>("key") ?: ""
                        asyncResult(result) { secureDelete(key) }
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("platform_error", e.message, null)
            }
        }
    }

    @Deprecated("SAF 文件选择器结果")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        val uri = data?.data
        when (requestCode) {
            4101 -> {
                val result = pendingExport; pendingExport = null
                val content = pendingExportContent; pendingExportContent = null
                if (resultCode != Activity.RESULT_OK || uri == null) {
                    result?.success(false)
                } else if (result != null) {
                    // IO 移后台线程；输出流为 null 判失败不假成功；
                    // "wt" 截断旧文件，防新备份短于旧文件残留尾巴。
                    Thread {
                        try {
                            val stream = contentResolver.openOutputStream(uri, "wt")
                                ?: throw IllegalStateException("打不开导出文件")
                            stream.use {
                                it.write((content ?: "").toByteArray(Charsets.UTF_8))
                                it.flush()
                            }
                            runOnUiThread { result.success(true) }
                        } catch (e: Exception) {
                            runOnUiThread {
                                result.error("export_failed", e.message, null)
                            }
                        }
                    }.apply { isDaemon = true; start() }
                }
            }
            4102 -> {
                val result = pendingImport; pendingImport = null
                if (resultCode != Activity.RESULT_OK || uri == null) {
                    result?.success(null)
                } else if (result != null) {
                    // IO 移后台线程；输入流为 null 判失败；限 10MB，
                    // 超限报错，不把超大文件整读进内存。
                    Thread {
                        try {
                            val stream = contentResolver.openInputStream(uri)
                                ?: throw IllegalStateException("打不开导入文件")
                            val text = stream.use { input ->
                                val buffer = ByteArray(64 * 1024)
                                val out = ByteArrayOutputStream()
                                while (true) {
                                    val n = input.read(buffer)
                                    if (n < 0) break
                                    out.write(buffer, 0, n)
                                    if (out.size() > MAX_BACKUP_BYTES) {
                                        throw IllegalStateException(
                                            "备份文件超过 10MB 上限"
                                        )
                                    }
                                }
                                String(out.toByteArray(), Charsets.UTF_8)
                            }
                            runOnUiThread { result.success(text) }
                        } catch (e: Exception) {
                            runOnUiThread {
                                result.error("import_failed", e.message, null)
                            }
                        }
                    }.apply { isDaemon = true; start() }
                }
            }
        }
    }

    /** 安装方式可用性真检测：Root（su 存在）/Shizuku（已装/运行/授权）。 */
    private fun installMethodStatus(): Map<String, Any?> {
        val suPaths = listOf(
            "/system/bin/su", "/system/xbin/su", "/sbin/su",
            "/data/adb/magisk/magisk", "/data/adb/ksu/bin/su",
        )
        val rootManagers = listOf(
            "com.topjohnwu.magisk", "me.weishu.kernelsu",
            "me.bmax.apatch", "io.github.huskydg.magisk",
        )
        val root = suPaths.any { File(it).exists() } ||
            (System.getenv("PATH") ?: "").split(":").any { File(it, "su").exists() } ||
            rootManagers.any {
                try { packageManager.getPackageInfo(it, 0); true }
                catch (e: Exception) { false }
            }
        val shizukuInstalled = try {
            packageManager.getPackageInfo("moe.shizuku.privileged.api", 0)
            true
        } catch (e: Exception) {
            false
        }
        val running = try {
            Shizuku.pingBinder()
        } catch (e: Exception) {
            false
        }
        val permission = running && try {
            Shizuku.checkSelfPermission() ==
                android.content.pm.PackageManager.PERMISSION_GRANTED
        } catch (e: Exception) {
            false
        }
        val dhizukuInstalled = try {
            packageManager.getPackageInfo("com.rosan.dhizuku", 0)
            true
        } catch (e: Exception) {
            false
        }
        val dhizukuActive = dhizukuInstalled && try {
            Dhizuku.init(this)
        } catch (e: Exception) { false }
        val dhizukuPermission = dhizukuActive && try {
            Dhizuku.isPermissionGranted()
        } catch (e: Exception) { false }
        return mapOf(
            "root" to root,
            "dhizukuInstalled" to dhizukuInstalled,
            "dhizukuActive" to dhizukuActive,
            "dhizukuPermission" to dhizukuPermission,
            "shizukuInstalled" to shizukuInstalled,
            "shizukuRunning" to running,
            "shizukuPermission" to permission,
        )
    }

    /**
     * 进程执行带超时与双流排空（3.2.5 修 Shizuku "process hasn't exited"）：
     * Shizuku/Dhizuku 远程进程 exitValue() 未退出即抛 IllegalThreadStateException，
     * 且 waitFor(timeout) 靠轮询 exitValue 不可靠；改用 waitFor() 直返退出码
     * （远程 Binder 阻塞等待）+ Future 超时。stdout/stderr 必须同时排空，
     * 只读一路时另一路管道写满会死锁。stdinFile 非空时把文件流式喂入 stdin
     * （pm install -S），shell 身份读不了应用私有目录路径，必须这样喂包。
     */
    private fun runProcess(
        process: Process,
        timeoutSec: Long = 120,
        stdinFile: java.io.File? = null,
    ): Pair<Int, String> {
        // 输出有上限（64KB）：子进程刷屏不撑爆内存，超限仍继续排空防死锁。
        val out = CappedOutput()
        fun drain(stream: java.io.InputStream): Thread {
            val t = Thread {
                try {
                    stream.bufferedReader().forEachLine { out.append(it) }
                } catch (e: Exception) { }
            }
            t.isDaemon = true
            t.start()
            return t
        }
        val readers = listOf(drain(process.inputStream), drain(process.errorStream))
        val writer = Thread {
            try {
                process.outputStream.use { os ->
                    stdinFile?.inputStream()?.use { it.copyTo(os, 64 * 1024) }
                }
            } catch (e: Exception) { }
        }
        writer.isDaemon = true
        writer.start()
        val executor = java.util.concurrent.Executors.newSingleThreadExecutor { r ->
            Thread(r).apply { isDaemon = true }
        }
        return try {
            val code = executor.submit<Int> { process.waitFor() }
                .get(timeoutSec, java.util.concurrent.TimeUnit.SECONDS)
            writer.join(2000)
            readers.forEach { it.join(2000) }
            code to out.toString()
        } catch (e: java.util.concurrent.TimeoutException) {
            // 超时先 destroy 再强杀，不留残留子进程占着安装通道。
            try { process.destroy() } catch (ignored: Exception) { }
            try { process.destroyForcibly() } catch (ignored: Exception) { }
            -1 to "超时（${timeoutSec}秒）"
        } finally {
            executor.shutdownNow()
        }
    }

    /**
     * 自动申请安装权限并等待用户决定（3.2.4）：
     * Root 跑 su -c id 触发管理器授权；Shizuku 注册结果监听等待；
     * Dhizuku 监听器等待；system 跳未知来源设置。
     * 接法参照官方 Shizuku-API（MIT）/ Dhizuku-API（MIT）与 Ackpine（Apache-2.0）
     * 的授权状态机；离线无 Ackpine 构件，故用官方 API 直连实现同等流程。
     */
    private fun requestInstallPermission(method: String): Map<String, Any?> {
        return try {
            when (method) {
                "root" -> {
                    val process = ProcessBuilder("su", "-c", "id")
                        .redirectErrorStream(true).start()
                    val (code, output) = runProcess(process, 60)
                    if (code == 0 && output.contains("uid=0")) {
                        mapOf("ok" to true, "error" to "")
                    } else {
                        mapOf("ok" to false, "error" to "Root 未授权")
                    }
                }
                "shizuku" -> {
                    if (!Shizuku.pingBinder()) {
                        return mapOf("ok" to false, "error" to "Shizuku 未运行")
                    }
                    if (Shizuku.checkSelfPermission() ==
                        PackageManager.PERMISSION_GRANTED
                    ) {
                        return mapOf("ok" to true, "error" to "")
                    }
                    val latch = java.util.concurrent.CountDownLatch(1)
                    var granted = false
                    val listener = Shizuku.OnRequestPermissionResultListener { _, result ->
                        granted = result == PackageManager.PERMISSION_GRANTED
                        latch.countDown()
                    }
                    Shizuku.addRequestPermissionResultListener(listener)
                    try {
                        runOnUiThread { Shizuku.requestPermission(4201) }
                        latch.await(60, java.util.concurrent.TimeUnit.SECONDS)
                    } finally {
                        Shizuku.removeRequestPermissionResultListener(listener)
                    }
                    if (granted) mapOf("ok" to true, "error" to "")
                    else mapOf("ok" to false, "error" to "Shizuku 未授权")
                }
                "dhizuku" -> {
                    if (!Dhizuku.init(this)) {
                        return mapOf("ok" to false, "error" to "Dhizuku 未激活")
                    }
                    if (Dhizuku.isPermissionGranted()) {
                        return mapOf("ok" to true, "error" to "")
                    }
                    val latch = java.util.concurrent.CountDownLatch(1)
                    var granted = false
                    runOnUiThread {
                        Dhizuku.requestPermission(
                            object : DhizukuRequestPermissionListener() {
                                override fun onRequestPermission(grantResult: Int) {
                                    granted =
                                        grantResult == PackageManager.PERMISSION_GRANTED
                                    latch.countDown()
                                }
                            }
                        )
                    }
                    latch.await(60, java.util.concurrent.TimeUnit.SECONDS)
                    if (granted) mapOf("ok" to true, "error" to "")
                    else mapOf("ok" to false, "error" to "Dhizuku 未授权")
                }
                else -> {
                    if (packageManager.canRequestPackageInstalls()) {
                        mapOf("ok" to true, "error" to "")
                    } else {
                        runOnUiThread {
                            startActivity(
                                Intent(
                                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                    Uri.parse("package:$packageName")
                                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            )
                        }
                        mapOf("ok" to false, "error" to "请允许未知来源安装后重试")
                    }
                }
            }
        } catch (e: Exception) {
            mapOf("ok" to false, "error" to "申请权限失败：${e.message ?: "未知错误"}")
        }
    }

    /**
     * 静默安装前身份校验（Root/Shizuku/Dhizuku 共用）：APK 须可解析；
     * 已装同包时拒绝降级（versionCode 更低）与签名不一致。
     * 无用户明确降级入口，故 pm install 不带 -d。
     * 返回 null 表示可装，否则为拒绝原因（不假成功）。
     */
    private fun verifySilentInstall(path: String): String? {
        val file = File(path)
        if (!file.isFile || file.length() == 0L) return "安装包不存在或为空"
        val archive = ApkIdentity.archiveInfo(packageManager, file)
            ?: return "安装包解析失败，不是有效 APK"
        val installed = try {
            packageManager.getPackageInfo(
                archive.packageName,
                PackageManager.GET_SIGNING_CERTIFICATES,
            )
        } catch (e: Exception) {
            null // 未装过：用户明确安装新应用，放行
        }
        if (installed == null) return null
        return ApkIdentity.verify(
            packageManager, file,
            expectedPackage = archive.packageName,
            installed = installed,
            allowSameVersion = true,
        ).error
    }

    /** Root 静默安装：su -c pm install，未就绪/被拒明确报错。 */
    private fun rootInstall(path: String): Map<String, Any?> {
        verifySilentInstall(path)?.let {
            return mapOf("ok" to false, "error" to "拒绝安装：$it")
        }
        return try {
            val quoted = "'" + path.replace("'", "'\\''") + "'"
            val process = ProcessBuilder(
                "su", "-c", "pm install -r $quoted"
            ).redirectErrorStream(true).start()
            val (code, output) = runProcess(process)
            if (code == 0 && output.contains("Success")) {
                mapOf("ok" to true, "error" to "")
            } else {
                mapOf(
                    "ok" to false,
                    "error" to "Root 安装失败：${output.trim().take(160).ifEmpty { "su 未授权或不可用" }}",
                )
            }
        } catch (e: Exception) {
            mapOf("ok" to false, "error" to "Root 未就绪：${e.message ?: "su 不可用"}")
        }
    }

    /** Shizuku 静默安装：未运行/未授权明确提示，不假装成功。 */
    private fun shizukuInstall(path: String): Map<String, Any?> {
        verifySilentInstall(path)?.let {
            return mapOf("ok" to false, "error" to "拒绝安装：$it")
        }
        val running = try {
            Shizuku.pingBinder()
        } catch (e: Exception) {
            false
        }
        if (!running) {
            return mapOf("ok" to false, "error" to "Shizuku 未运行，先启动 Shizuku 再试")
        }
        val granted = try {
            Shizuku.checkSelfPermission() ==
                android.content.pm.PackageManager.PERMISSION_GRANTED
        } catch (e: Exception) {
            false
        }
        if (!granted) {
            try {
                Shizuku.requestPermission(4201)
            } catch (e: Exception) {
                // 忽略，下面统一提示
            }
            return mapOf(
                "ok" to false,
                "error" to "Shizuku 未授权，已弹出授权请求，授权后再点一次安装",
            )
        }
        return try {
            // Shizuku 13.1.5 的 newProcess 为 private，反射调用其 shell 进程。
            val method = Shizuku::class.java.getDeclaredMethod(
                "newProcess",
                Array<String>::class.java,
                Array<String>::class.java,
                String::class.java,
            )
            method.isAccessible = true
            val apk = java.io.File(path)
            val process = method.invoke(
                null,
                arrayOf("pm", "install", "-r", "-S", apk.length().toString()),
                null, null,
            ) as Process
            val (code, output) = runProcess(process, stdinFile = apk)
            if (code == 0 && output.contains("Success")) {
                mapOf("ok" to true, "error" to "")
            } else {
                mapOf(
                    "ok" to false,
                    "error" to "Shizuku 安装失败：${output.trim().take(160)}",
                )
            }
        } catch (e: Exception) {
            mapOf("ok" to false, "error" to "Shizuku 安装失败：${e.message ?: "未知错误"}")
        }
    }

    /** Dhizuku 静默安装：真接 Dhizuku-API，未激活/未授权明确提示。 */
    private fun dhizukuInstall(path: String): Map<String, Any?> {
        verifySilentInstall(path)?.let {
            return mapOf("ok" to false, "error" to "拒绝安装：$it")
        }
        val inited = try {
            Dhizuku.init(this)
        } catch (e: Exception) {
            false
        }
        if (!inited) {
            return mapOf("ok" to false, "error" to "Dhizuku 未激活或未安装，先激活 Dhizuku 再试")
        }
        val granted = try {
            Dhizuku.isPermissionGranted()
        } catch (e: Exception) {
            false
        }
        if (!granted) {
            try {
                Dhizuku.requestPermission(object : DhizukuRequestPermissionListener() {
                    override fun onRequestPermission(grantResult: Int) {}
                })
            } catch (e: Exception) {
                // 忽略，下面统一提示
            }
            return mapOf(
                "ok" to false,
                "error" to "Dhizuku 未授权，已弹出授权请求，授权后再点一次安装",
            )
        }
        return try {
            val apk = java.io.File(path)
            val process = Dhizuku.newProcess(
                arrayOf("pm", "install", "-r", "-S", apk.length().toString()),
                null, null,
            )
            val (code, output) = runProcess(process, stdinFile = apk)
            if (code == 0 && output.contains("Success")) {
                mapOf("ok" to true, "error" to "")
            } else {
                mapOf(
                    "ok" to false,
                    "error" to "Dhizuku 安装失败：${output.trim().take(160)}",
                )
            }
        } catch (e: Exception) {
            mapOf("ok" to false, "error" to "Dhizuku 安装失败：${e.message ?: "未知错误"}")
        }
    }

    /** 已装第三方安装器（能处理 APK 的应用，排除自己）。 */
    private fun installerApps(): List<Map<String, Any?>> {
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(
                Uri.parse("content://com.lhjyxy99.gitapps/dummy.apk"),
                "application/vnd.android.package-archive",
            )
        }
        val resolved = try {
            packageManager.queryIntentActivities(intent, PackageManager.MATCH_ALL)
        } catch (e: Exception) {
            emptyList()
        }
        val byPackage = LinkedHashMap<String, Map<String, Any?>>()
        for (info in resolved) {
            val pkg = info.activityInfo.packageName
            if (pkg == packageName || byPackage.containsKey(pkg)) continue
            byPackage[pkg] = mapOf(
                "label" to info.loadLabel(packageManager).toString().ifEmpty { pkg },
                "packageName" to pkg,
            )
        }
        return byPackage.values.sortedBy { (it["label"] as String).lowercase() }
    }

    private fun installWithPackage(path: String, pkg: String): Boolean {
        return try {
            val uri = FileProvider.getUriForFile(
                this, "$packageName.fileprovider", File(path)
            )
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                setPackage(pkg)
                addFlags(
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or
                        Intent.FLAG_ACTIVITY_NEW_TASK
                )
            }
            startActivity(intent)
            true
        } catch (e: Exception) {
            false
        }
    }

    /** 解析下载的 APK 自身包名/版本（安装收录用，解析不到返回 null）。 */
    private fun apkPackageInfo(path: String): Map<String, Any?>? {
        return try {
            val info = packageManager.getPackageArchiveInfo(path, 0)
                ?: return null
            mapOf(
                "packageName" to info.packageName,
                "versionName" to (info.versionName ?: ""),
                "versionCode" to if (Build.VERSION.SDK_INT >= 28) {
                    info.longVersionCode
                } else {
                    @Suppress("DEPRECATION")
                    info.versionCode.toLong()
                },
            )
        } catch (e: Exception) {
            null
        }
    }

    /** 可启动应用列表（queries 声明 MAIN/LAUNCHER，不申请 QUERY_ALL_PACKAGES）。 */
    private fun queryInstalledApps(): List<Map<String, Any?>> {
        val pm = packageManager
        val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val resolved = pm.queryIntentActivities(intent, PackageManager.MATCH_ALL)
        val byPackage = LinkedHashMap<String, Map<String, Any?>>()
        for (info in resolved) {
            val pkg = info.activityInfo.packageName
            if (byPackage.containsKey(pkg)) continue
            val pkgInfo = try {
                if (Build.VERSION.SDK_INT >= 28) {
                    pm.getPackageInfo(pkg, PackageManager.GET_SIGNING_CERTIFICATES)
                } else {
                    @Suppress("DEPRECATION")
                    pm.getPackageInfo(pkg, PackageManager.GET_SIGNATURES)
                }
            } catch (e: Exception) {
                continue
            }
            byPackage[pkg] = mapOf(
                "label" to info.loadLabel(pm).toString().ifEmpty { pkg },
                "packageName" to pkg,
                "versionName" to (pkgInfo.versionName ?: ""),
                 "versionCode" to if (Build.VERSION.SDK_INT >= 28) {
                    pkgInfo.longVersionCode
                } else {
                    @Suppress("DEPRECATION")
                    pkgInfo.versionCode.toLong()
                },
                "signingFingerprint" to signingFingerprint(pkgInfo),
                "installerKind" to installerKind(pkg, pkgInfo.applicationInfo),
                "manifestHint" to manifestHint(pkg),
                "lastUpdateTime" to pkgInfo.lastUpdateTime,
            )
        }
        return byPackage.values.sortedBy {
            (it["label"] as String).lowercase()
        }
    }

    /** manifest meta-data 里 github/repo/update 相关提示，给识别后端参考。 */
    private fun manifestHint(pkg: String): String {
        return try {
            val info = packageManager.getApplicationInfo(
                pkg, PackageManager.GET_META_DATA
            )
            val meta = info.metaData ?: return ""
            val hints = mutableListOf<String>()
            for (key in meta.keySet()) {
                val k = key.lowercase()
                if ("github" in k || "repo" in k || "update" in k || "source" in k) {
                    val v = meta.get(key)?.toString()?.take(200) ?: continue
                    hints.add("$key=$v")
                }
            }
            hints.joinToString(";").take(500)
        } catch (e: Exception) {
            ""
        }
    }

    /** 签名证书 SHA-256（冒号分隔大写，上游 SigningFingerprint 口径）。 */
    private fun signingFingerprint(info: PackageInfo): String {
        val certBytes = try {
            if (Build.VERSION.SDK_INT >= 28) {
                val sigInfo = info.signingInfo ?: return ""
                val cert = if (sigInfo.hasMultipleSigners()) {
                    sigInfo.apkContentsSigners?.firstOrNull()
                } else {
                    sigInfo.signingCertificateHistory?.lastOrNull()
                } ?: return ""
                cert.toByteArray()
            } else {
                @Suppress("DEPRECATION")
                info.signatures?.firstOrNull()?.toByteArray() ?: return ""
            }
        } catch (e: Exception) {
            return ""
        }
        return MessageDigest.getInstance("SHA-256")
            .digest(certBytes)
            .joinToString(":") { "%02X".format(it) }
    }

    /** 安装来源分类（上游 InstallerSourceClassifier wire 值口径）。 */
    private fun installerKind(packageName: String, appInfo: ApplicationInfo?): String {
        if (packageName == this.packageName) return "github_store_self"
        val flags = appInfo?.flags ?: 0
        if (flags and ApplicationInfo.FLAG_SYSTEM != 0) return "system"
        if (OEM_PREFIXES.any { packageName.startsWith(it) }) return "oem_other"
        val installer = try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                packageManager.getInstallSourceInfo(packageName)
                    .installingPackageName
            } else {
                @Suppress("DEPRECATION")
                packageManager.getInstallerPackageName(packageName)
            }
        } catch (e: Exception) {
            null
        } ?: return "sideload"
        return when (installer) {
            in OBTAINIUM -> "obtainium"
            "org.fdroid.fdroid" -> "fdroid"
            "com.android.vending" -> "play"
            "com.aurora.store" -> "aurora"
            "com.sec.android.app.samsungapps" -> "galaxy"
            in OEM_STORES -> "oem_other"
            in BROWSERS -> "browser"
            in SIDELOADERS -> "sideload"
            else -> "unknown"
        }
    }

    private fun appIconPng(pkg: String): ByteArray? {
        return try {
            val drawable = packageManager.getApplicationIcon(pkg)
            val bitmap = drawableToBitmap(drawable, 96)
            val out = ByteArrayOutputStream()
            bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
            out.toByteArray()
        } catch (e: Exception) {
            null
        }
    }

    private fun drawableToBitmap(drawable: Drawable, size: Int): Bitmap {
        if (drawable is BitmapDrawable && drawable.bitmap != null) {
            return Bitmap.createScaledBitmap(drawable.bitmap, size, size, true)
        }
        val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        drawable.setBounds(0, 0, size, size)
        drawable.draw(canvas)
        return bitmap
    }

    private fun isWritable(dir: File): Boolean {
        return try {
            if (!dir.exists()) dir.mkdirs()
            if (!dir.isDirectory) return false
            val probe = File(dir, ".gitapps_write_test")
            probe.writeText("ok")
            probe.delete()
            true
        } catch (e: Exception) {
            false
        }
    }

    // ---- 安全存储：Android Keystore AES-GCM，Token 只存本机加密 ----
    private fun secureKey(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getEntry("gitapps_secure", null) as? KeyStore.SecretKeyEntry)
            ?.let { return it.secretKey }
        val gen = KeyGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore"
        )
        gen.init(
            KeyGenParameterSpec.Builder(
                "gitapps_secure",
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build()
        )
        return gen.generateKey()
    }

    private fun secureStore(key: String, value: String): Boolean {
        if (key.isEmpty() || value.length > 64 * 1024) return false
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, secureKey())
        val iv = Base64.encodeToString(cipher.iv, Base64.NO_WRAP)
        val ct = Base64.encodeToString(
            cipher.doFinal(value.toByteArray(Charsets.UTF_8)), Base64.NO_WRAP
        )
        // commit 同步落盘并真判结果，apply 异步失败会假成功丢 Token。
        return getSharedPreferences("gitapps_secure", MODE_PRIVATE).edit()
            .putString(key, "$iv:$ct").commit()
    }

    private fun secureRead(key: String): String? {
        val stored = getSharedPreferences("gitapps_secure", MODE_PRIVATE)
            .getString(key, null) ?: return null
        return try {
            val (iv, ct) = stored.split(":", limit = 2)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(
                Cipher.DECRYPT_MODE, secureKey(),
                GCMParameterSpec(128, Base64.decode(iv, Base64.NO_WRAP))
            )
            String(
                cipher.doFinal(Base64.decode(ct, Base64.NO_WRAP)),
                Charsets.UTF_8
            )
        } catch (e: Exception) {
            null
        }
    }

    private fun secureDelete(key: String): Boolean {
        return getSharedPreferences("gitapps_secure", MODE_PRIVATE).edit()
            .remove(key).commit()
    }

    companion object {
        private const val MAX_BACKUP_BYTES = 10 * 1024 * 1024
        private val OPEN_URL_SCHEMES = setOf(
            "http", "https", "tel", "mailto", "sms", "smsto", "geo", "market",
        )
        private val OEM_PREFIXES = listOf(
            "com.samsung.", "com.sec.", "com.lge.", "com.huawei.",
            "com.honor.", "com.miui.", "com.xiaomi.", "com.mi.",
            "com.oneplus.", "com.oppo.", "com.heytap.", "com.coloros.",
            "com.realme.", "com.vivo.", "com.iqoo.", "com.motorola.",
            "com.lenovo.", "com.asus.", "com.sony.", "com.nokia.",
            "com.htc.", "com.amazon.", "com.google.android.", "com.android."
        )
        private val OBTAINIUM = setOf(
            "dev.imranr.obtainium", "dev.imranr.obtainium.app",
            "dev.imranr.obtainium.fdroid"
        )
        private val OEM_STORES = setOf(
            "com.huawei.appmarket", "com.xiaomi.market", "com.heytap.market",
            "com.oppo.market", "com.vivo.appstore", "com.miui.packageinstaller"
        )
        private val BROWSERS = setOf(
            "com.android.chrome", "com.chrome.beta", "com.chrome.dev",
            "com.chrome.canary", "com.brave.browser", "org.mozilla.firefox",
            "org.mozilla.firefox_beta", "org.mozilla.fenix",
            "com.microsoft.emmx", "com.vivaldi.browser",
            "com.sec.android.app.sbrowser", "com.duckduckgo.mobile.android",
            "com.opera.browser", "com.opera.mini.native"
        )
        private val SIDELOADERS = setOf(
            "com.android.shell", "com.android.packageinstaller",
            "com.google.android.packageinstaller"
        )
    }
}

/**
 * APK 身份校验（前台静默安装与后台自动更新共用，lhjyxy99）：
 * 装前用 getPackageArchiveInfo 核包名/versionCode/签名，
 * 不合格明确拒绝，绝不静默装错包、降级包或换签名包。
 * minSdk 28，GET_SIGNING_CERTIFICATES/longVersionCode 均可用。
 */
internal object ApkIdentity {
    class Verdict(val archive: PackageInfo?, val error: String?)

    fun archiveInfo(pm: PackageManager, file: File): PackageInfo? = try {
        pm.getPackageArchiveInfo(
            file.absolutePath, PackageManager.GET_SIGNING_CERTIFICATES,
        )
    } catch (e: Exception) {
        null
    }

    fun versionCode(info: PackageInfo): Long = info.longVersionCode

    /** 当前签名证书 SHA-256 集合（多签时为全部签名者）。 */
    private fun signerDigests(info: PackageInfo): Set<String> {
        val signers = try {
            info.signingInfo?.apkContentsSigners
        } catch (e: Exception) {
            null
        } ?: return emptySet()
        return signers.map { digest(it.toByteArray()) }.toSet()
    }

    /** 签名历史（含轮换前旧证书），升级换钥匙时靠它认亲。 */
    private fun historyDigests(info: PackageInfo): Set<String> {
        val history = try {
            info.signingInfo?.signingCertificateHistory
        } catch (e: Exception) {
            null
        } ?: return emptySet()
        return history.map { digest(it.toByteArray()) }.toSet()
    }

    private fun digest(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes)
            .joinToString("") { "%02x".format(it) }

    /**
     * 签名是否与已装一致：多签须集合完全相等；单签允许证书轮换
     * （新包签名历史包含已装当前证书）。取不到证书一律判不一致，
     * 宁可拒绝静默安装，也不冒换签名包的风险。
     */
    fun signatureMatches(installed: PackageInfo, archive: PackageInfo): Boolean {
        val installedSigners = signerDigests(installed)
        val archiveSigners = signerDigests(archive)
        if (installedSigners.isEmpty() || archiveSigners.isEmpty()) return false
        val multiple = installedSigners.size > 1 || archiveSigners.size > 1
        if (multiple) return installedSigners == archiveSigners
        val installedSigner = installedSigners.first()
        return installedSigner in archiveSigners ||
            installedSigner in historyDigests(archive)
    }

    /**
     * 校验待装 APK：包名须等于 [expectedPackage]（非空时）；
     * [installed] 非空时 versionCode 不得更低（[allowSameVersion]
     * 为 false 时须严格更高，后台更新用），签名须一致。
     */
    fun verify(
        pm: PackageManager,
        file: File,
        expectedPackage: String?,
        installed: PackageInfo?,
        allowSameVersion: Boolean,
    ): Verdict {
        if (!file.isFile || file.length() == 0L) {
            return Verdict(null, "安装包不存在或为空")
        }
        val archive = archiveInfo(pm, file)
            ?: return Verdict(null, "安装包解析失败，不是有效 APK")
        if (expectedPackage != null && archive.packageName != expectedPackage) {
            return Verdict(
                archive,
                "包名不一致（期望 $expectedPackage，实际 ${archive.packageName}）",
            )
        }
        if (installed != null) {
            val archiveCode = versionCode(archive)
            val installedCode = versionCode(installed)
            if (archiveCode < installedCode ||
                (!allowSameVersion && archiveCode == installedCode)
            ) {
                return Verdict(
                    archive,
                    "版本不高于已装（已装 $installedCode，待装 $archiveCode），拒绝降级/重复安装",
                )
            }
            if (!signatureMatches(installed, archive)) {
                return Verdict(archive, "签名与已装应用不一致，拒绝安装")
            }
        }
        return Verdict(archive, null)
    }
}
