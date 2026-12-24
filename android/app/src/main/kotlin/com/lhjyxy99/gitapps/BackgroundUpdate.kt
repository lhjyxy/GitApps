package com.lhjyxy99.gitapps

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.content.FileProvider
import org.json.JSONObject
import rikka.shizuku.Shizuku
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.UUID

/**
 * 后台自动下载安装（开关默认关，关时完全不跑）：
 * AlarmManager 定时（6 小时）+ 开机恢复 → 前台服务检查更新 →
 * 后台下载 → 按所选安装方式安装（Root/Shizuku 静默；
 * 系统/第三方只能发通知点按确认，如实不假装静默）。
 * 本机离线无 WorkManager AAR，故自研闹钟+前台服务保活链。
 * 作者防盗标识：lhjyxy99（雪鉴憬潜）。
 *
 * 3.2.7 审查修复：
 * - 服务单飞：并发启动合并为一轮 + 至多一轮补跑，不多线程抢同一文件；
 * - 关开关立即停：generation 代次 + 每步复查 settings 开关，
 *   已跑线程不再继续下载/静默安装；stopSelf(startId) 不误杀新一轮；
 * - 下载只进私有目录 files/background_updates + 唯一文件名，
 *   不用公共 Download 同名复用；装前校验 APK 包名/versionCode/
 *   签名与已装一致（见 ApkIdentity），去 -d 不允许降级。
 */
object BackgroundUpdateScheduler {
    private const val INTERVAL_MS = 6 * 60 * 60 * 1000L
    private const val PREFS = "gitapps_background"
    private const val KEY_LAST_ENABLED = "lastEnabled"

    /**
     * 开关代次：每次 setEnabled 调用递增。运行中的线程捕获启动时代次，
     * 代次变化（用户关/再开）即判定本轮作废，立即停下载/安装。
     */
    @Volatile
    var generation: Long = 0L
        private set

    /**
     * 同步开关状态。返回 true 表示本次是「关→开」转变（用户刚打开），
     * 调用方据此决定是否请求通知权限；应用启动时的状态同步不是转变，
     * 不弹权限、不立即跑一轮（只确保闹钟在）。
     */
    fun setEnabled(context: Context, enabled: Boolean): Boolean {
        generation++
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val wasEnabled = prefs.getBoolean(KEY_LAST_ENABLED, false)
        prefs.edit().putBoolean(KEY_LAST_ENABLED, enabled).apply()
        val alarm = context.getSystemService(AlarmManager::class.java)
        if (enabled) {
            scheduleNext(context)
            // 仅关→开时立即跑一次让用户确认链路；启动同步不重复跑。
            if (!wasEnabled) startService(context)
        } else {
            alarm.cancel(alarmPendingIntent(context))
            context.stopService(Intent(context, BackgroundUpdateService::class.java))
        }
        return enabled && !wasEnabled
    }

    fun scheduleNext(context: Context) {
        val alarm = context.getSystemService(AlarmManager::class.java)
        val trigger = System.currentTimeMillis() + INTERVAL_MS
        try {
            alarm.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, trigger, alarmPendingIntent(context))
        } catch (e: Exception) {
            alarm.set(AlarmManager.RTC_WAKEUP, trigger, alarmPendingIntent(context))
        }
    }

    fun startService(context: Context) {
        val intent = Intent(context, BackgroundUpdateService::class.java)
        try {
            if (Build.VERSION.SDK_INT >= 26) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        } catch (e: Exception) {
            // 后台启动前台服务被系统限制时静默，等下次闹钟/打开应用再同步。
        }
    }

    fun isEnabled(context: Context): Boolean {
        return try {
            val file = File(context.filesDir, "settings.json")
            if (!file.exists()) false
            else JSONObject(file.readText()).optBoolean("backgroundAutoUpdate", false)
        } catch (e: Exception) {
            false
        }
    }

    private fun alarmPendingIntent(context: Context): PendingIntent {
        val intent = Intent(context, BackgroundAlarmReceiver::class.java)
        return PendingIntent.getBroadcast(
            context, 4301, intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }
}

class BackgroundAlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (!BackgroundUpdateScheduler.isEnabled(context)) return
        BackgroundUpdateScheduler.scheduleNext(context)
        BackgroundUpdateScheduler.startService(context)
    }
}

class BackgroundBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_BOOT_COMPLETED &&
            BackgroundUpdateScheduler.isEnabled(context)
        ) {
            BackgroundUpdateScheduler.scheduleNext(context)
        }
    }
}

class BackgroundUpdateService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val notification = buildNotification("正在检查更新…", -1)
        if (Build.VERSION.SDK_INT >= 29) {
            startForeground(NOTIF_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(NOTIF_ID, notification)
        }
        // 单飞：已在跑时只登记补跑一轮，不再起第二个线程抢文件/重复装。
        val shouldStart = synchronized(stateLock) {
            latestStartId = startId
            if (running) {
                pendingRerun = true
                false
            } else {
                running = true
                true
            }
        }
        if (shouldStart) {
            Thread { workerLoop() }.apply { isDaemon = true; start() }
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        // 服务被停（关开关 stopService）：代次已在 setEnabled 递增，
        // 运行线程下一步复查即退出；这里只清补跑标记。
        synchronized(stateLock) { pendingRerun = false }
        super.onDestroy()
    }

    private fun workerLoop() {
        while (true) {
            val gen = BackgroundUpdateScheduler.generation
            try {
                runUpdateCheck(gen)
            } catch (e: Exception) {
                if (stillActive(gen)) {
                    notifyResult("后台更新检查失败：${e.message ?: "未知错误"}")
                }
            }
            val stopId = synchronized(stateLock) {
                if (pendingRerun && BackgroundUpdateScheduler.isEnabled(this)) {
                    pendingRerun = false
                    -1 // 继续补跑一轮
                } else {
                    pendingRerun = false
                    running = false
                    latestStartId
                }
            }
            if (stopId < 0) continue
            // 只停自己这一轮的 startId；期间若有更新的启动登记，
            // stopSelf(startId) 不会误杀新一轮（系统按最新 startId 判断）。
            try {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } catch (e: Exception) { }
            stopSelf(stopId)
            return
        }
    }

    /** 本轮是否仍有效：开关开着且代次未变（关/再开都作废旧轮）。 */
    private fun stillActive(gen: Long): Boolean =
        gen == BackgroundUpdateScheduler.generation &&
            BackgroundUpdateScheduler.isEnabled(this)

    private fun runUpdateCheck(gen: Long) {
        if (!stillActive(gen)) return
        cleanupStaleDownloads()
        val settings = readJson("settings.json")
        val method = settings.optString("installMethod", "auto")
        val arch = settings.optString("targetArch", "arm64-v8a")
        val linked = linkedRepos()
        if (linked.isEmpty()) return
        var updated = 0
        for ((pkg, fullName) in linked) {
            if (!stillActive(gen)) return
            val installed = try {
                // 带签名证书读取，装前比对签名用。
                packageManager.getPackageInfo(
                    pkg, PackageManager.GET_SIGNING_CERTIFICATES,
                )
            } catch (e: Exception) {
                continue
            }
            val parts = fullName.split("/")
            if (parts.size != 2) continue
            val (owner, repo) = parts
            // owner/repo 只允许 GitHub 合法字符，防本地记录拼 URL 穿越。
            if (!isValidRepoPart(owner) || !isValidRepoPart(repo)) continue
            val release = latestRelease(owner, repo) ?: continue
            if (!stillActive(gen)) return
            val tag = release.optString("tag_name")
            if (!isNewer(tag, installed.versionName ?: "")) continue
            val asset = pickAsset(release, arch) ?: continue
            val name = asset.optString("name")
            val url = asset.optString("browser_download_url")
            val size = asset.optLong("size")
            val digest = asset.optString("digest")
            if (name.isEmpty() || url.isEmpty()) continue
            // 只下 https 资产链接，防记录/接口被污染后下 http 假包。
            if (!url.startsWith("https://")) continue
            val file = download(url, name, size, digest, gen) ?: continue
            if (!stillActive(gen)) return
            // 装前身份校验：包名须与目标一致、versionCode 须高于已装
            // （不降级、不重装同版）、签名须与已装一致。不合格删包跳过，
            // 绝不静默装、也不发通知诱导用户点装错包。
            val verdict = ApkIdentity.verify(
                packageManager, file,
                expectedPackage = pkg,
                installed = installed,
                allowSameVersion = false,
            )
            if (verdict.error != null) {
                file.delete()
                notifyResult("$fullName 更新包校验未通过，已跳过：${verdict.error}")
                continue
            }
            writePending(pkg, fullName, tag, name, file, installed, verdict.archive)
            // 自动优先级默认 Root→Shizuku→Dhizuku→系统→第三方（设置可调）；
            // 后台静默只真走 Root/Shizuku，Dhizuku/系统/第三方通知点按确认。
            val priority = mutableListOf<String>()
            val arr = settings.optJSONArray("installPriority")
            if (arr != null) for (i in 0 until arr.length()) priority.add(arr.optString(i))
            if (priority.isEmpty()) priority.addAll(listOf("root", "shizuku", "dhizuku", "system", "thirdParty"))
            val order = if (method == "auto") priority else listOf(method)
            var done = false
            for (m in order) {
                // 每种方式动手前复查开关：关了立即停，不再静默装。
                if (!stillActive(gen)) return
                when (m) {
                    "root" -> if (rootInstall(file)) { updated++; done = true; break }
                    "shizuku" -> if (shizukuInstall(file)) { updated++; done = true; break }
                    else -> { notifyInstall(file, pkg, "$fullName 新版 $tag 已下载，点按安装"); done = true; break }
                }
            }
            if (!done && stillActive(gen)) {
                notifyInstall(file, pkg, "$fullName 新版 $tag 已下载，点按安装")
            }
        }
        if (updated > 0 && stillActive(gen)) {
            notifyResult("后台已自动更新 $updated 个应用")
        }
    }

    private fun isValidRepoPart(part: String): Boolean =
        part.isNotEmpty() && part != "." && part != ".." &&
            part.all { it.isLetterOrDigit() || it == '-' || it == '_' || it == '.' }

    private fun linkedRepos(): Map<String, String> {
        val map = LinkedHashMap<String, String>()
        val matches = readJson("matches.json")
        for (key in matches.keys()) {
            val o = matches.optJSONObject(key) ?: continue
            val status = o.optString("status")
            val full = o.optString("fullName")
            if ((status == "auto" || status == "confirmed") && full.contains("/")) {
                map[key] = full
            }
        }
        val records = readJson("install_records.json")
        for (key in records.keys()) {
            val full = records.optJSONObject(key)?.optString("fullName") ?: ""
            if (full.contains("/")) map[key] = full
        }
        // 后台自动更新含 GitApps 自身（lhjyxy/GitApps）。
        map[packageName] = "lhjyxy/GitApps"
        return map
    }

    private fun userAgent(): String {
        val version = try {
            packageManager.getPackageInfo(packageName, 0).versionName ?: ""
        } catch (e: Exception) {
            ""
        }.filter { it.isDigit() || it == '.' }.trim('.')
        return if (version.isEmpty()) "GitApps (Android)"
        else "GitApps/$version (Android)"
    }

    private fun latestRelease(owner: String, repo: String): JSONObject? {
        val conn = URL("https://api.github-store.org/v1/releases/$owner/$repo")
            .openConnection() as HttpURLConnection
        conn.setRequestProperty("User-Agent", userAgent())
        conn.connectTimeout = 15000
        conn.readTimeout = 30000
        if (conn.responseCode != 200) return null
        // 响应体限长读取，防异常接口回超大内容撑爆内存。
        val text = conn.inputStream.use { input ->
            val buffer = ByteArray(64 * 1024)
            val out = java.io.ByteArrayOutputStream()
            while (true) {
                val n = input.read(buffer)
                if (n < 0) break
                out.write(buffer, 0, n)
                if (out.size() > MAX_RELEASE_JSON_BYTES) return null
            }
            out.toString(Charsets.UTF_8.name())
        }
        val array = org.json.JSONArray(text)
        var fallback: JSONObject? = null
        for (i in 0 until array.length()) {
            val o = array.optJSONObject(i) ?: continue
            if (fallback == null) fallback = o
            if (!o.optBoolean("prerelease", false)) return o
        }
        return fallback
    }

    private fun pickAsset(release: JSONObject, arch: String): JSONObject? {
        val assets = release.optJSONArray("assets") ?: return null
        var universal: JSONObject? = null
        val archTokens = listOf(
            "arm64-v8a", "armeabi-v7a", "armeabi", "x86_64", "x86",
        )
        for (i in 0 until assets.length()) {
            val a = assets.optJSONObject(i) ?: continue
            val name = a.optString("name").lowercase()
            if (!name.endsWith(".apk")) continue
            val target = arch.lowercase()
            when {
                target != "universal" && name.contains(target) -> return a
                // 无任何架构标记视为通用包；带其它架构标记的不乱挑，
                // 避免装错架构（旧逻辑 any 兜底会挑到别的架构）。
                archTokens.none { name.contains(it) } &&
                    !name.contains("arm") -> if (universal == null) universal = a
            }
        }
        return universal
    }

    /** 文件名净化：只留 basename 白名单字符，防穿越与特殊字符。 */
    private fun safeFileName(name: String): String {
        val base = name.substringAfterLast('/').substringAfterLast('\\')
        val cleaned = base.map { c ->
            if (c.isLetterOrDigit() || c == '.' || c == '-' || c == '_' || c == '+') c
            else '_'
        }.joinToString("").trim('.')
        return cleaned.ifEmpty { "update.apk" }
    }

    private fun backgroundDir(): File =
        File(filesDir, "background_updates").apply { mkdirs() }

    /** 清理过期后台包：.part 超 1 天、成品包超 7 天（通知点按窗口）。 */
    private fun cleanupStaleDownloads() {
        try {
            val now = System.currentTimeMillis()
            backgroundDir().listFiles()?.forEach { f ->
                val age = now - f.lastModified()
                val limit = if (f.name.endsWith(".part")) DAY_MS else 7 * DAY_MS
                if (age > limit) f.delete()
            }
        } catch (e: Exception) { }
    }

    /**
     * 下载到私有目录唯一文件：不复用公共 Download 同名文件、不续传
     * 旧 .part（身份不明），每次全新下载；大小与资产声明一致、
     * 接口给 sha256 digest 时验哈希；下载途中关开关立即中止删残片。
     */
    private fun download(
        url: String, name: String, size: Long, digest: String, gen: Long,
    ): File? {
        val dir = backgroundDir()
        val unique = UUID.randomUUID().toString()
        val part = File(dir, "$unique.part")
        val dest = File(dir, "${unique}_${safeFileName(name)}")
        try {
            val conn = URL(url).openConnection() as HttpURLConnection
            conn.setRequestProperty("User-Agent", userAgent())
            conn.connectTimeout = 15000
            conn.readTimeout = 60000
            if (conn.responseCode !in 200..299) return null
            // 重定向后仍须 https，防降级到 http 被中间人换包。
            if (conn.url.protocol != "https") return null
            var have = 0L
            val sha256 = if (digest.startsWith("sha256:", ignoreCase = true)) {
                MessageDigest.getInstance("SHA-256")
            } else {
                null
            }
            conn.inputStream.use { input ->
                java.io.FileOutputStream(part).use { out ->
                    val buffer = ByteArray(64 * 1024)
                    var lastNotify = 0L
                    while (true) {
                        if (!stillActive(gen)) return null
                        val n = input.read(buffer)
                        if (n < 0) break
                        out.write(buffer, 0, n)
                        sha256?.update(buffer, 0, n)
                        have += n
                        // 超过声明大小或绝对上限即中止，防无限流写满磁盘。
                        if ((size > 0 && have > size) || have > MAX_APK_BYTES) {
                            return null
                        }
                        val now = System.currentTimeMillis()
                        if (size > 0 && now - lastNotify > 1000) {
                            lastNotify = now
                            val percent = (have * 100 / size).toInt().coerceIn(0, 100)
                            notificationManager().notify(
                                NOTIF_ID, buildNotification("后台下载 ${safeFileName(name)}", percent),
                            )
                        }
                    }
                }
            }
            if (size > 0 && part.length() != size) return null
            if (part.length() == 0L) return null
            if (sha256 != null) {
                val actual = sha256.digest()
                    .joinToString("") { "%02x".format(it) }
                val expected = digest.substringAfter(':').trim().lowercase()
                if (actual != expected) return null
            }
            return if (part.renameTo(dest)) dest else null
        } catch (e: Exception) {
            return null
        } finally {
            if (part.exists()) part.delete()
        }
    }

    private fun writePending(
        pkg: String, fullName: String, tag: String, assetName: String,
        file: File,
        installed: android.content.pm.PackageInfo,
        apkInfo: android.content.pm.PackageInfo?,
    ) {
        try {
            val pendingFile = File(filesDir, "pending_installs.json")
            val root = if (pendingFile.exists()) JSONObject(pendingFile.readText()) else JSONObject()
            root.put(pkg, JSONObject().apply {
                put("packageName", pkg)
                put("fullName", fullName)
                put("tag", tag)
                put("assetName", assetName)
                put("apkPath", file.absolutePath)
                put("apkVersionName", apkInfo?.versionName ?: "")
                put("apkVersionCode", apkInfo?.let { ApkIdentity.versionCode(it) } ?: 0)
                put("beforeVersionName", installed.versionName ?: "")
                put("beforeVersionCode", ApkIdentity.versionCode(installed))
                put("time", System.currentTimeMillis())
            })
            val tmp = File(filesDir, "pending_installs.json.tmp")
            tmp.writeText(root.toString())
            if (!tmp.renameTo(pendingFile)) {
                // rename 失败时直写兜底，避免记录丢失。
                pendingFile.writeText(root.toString())
                tmp.delete()
            }
        } catch (e: Exception) {
            // 收录记录失败不阻断安装，应用内识别仍可补关联。
        }
    }

    private fun rootInstall(file: File): Boolean {
        return try {
            val quoted = "'" + file.absolutePath.replace("'", "'\\''") + "'"
            // 不带 -d：后台更新不允许降级（身份校验已保证版本更高）。
            val process = ProcessBuilder("su", "-c", "pm install -r $quoted")
                .redirectErrorStream(true).start()
            // 后台 Root 同前台口径：排空输出（已合并 stderr）+ 超时，
            // su 授权弹窗无人点时不能永久挂住后台服务。
            val out = CappedOutput()
            val reader = Thread {
                try {
                    process.inputStream.bufferedReader().forEachLine { out.append(it) }
                } catch (e: Exception) { }
            }.apply { isDaemon = true; start() }
            val executor = java.util.concurrent.Executors.newSingleThreadExecutor { r ->
                Thread(r).apply { isDaemon = true }
            }
            val code = try {
                executor.submit<Int> { process.waitFor() }
                    .get(180, java.util.concurrent.TimeUnit.SECONDS)
            } catch (e: Exception) {
                try { process.destroy() } catch (ignored: Exception) { }
                try { process.destroyForcibly() } catch (ignored: Exception) { }
                -1
            } finally {
                executor.shutdownNow()
            }
            reader.join(2000)
            code == 0 && out.toString().contains("Success")
        } catch (e: Exception) {
            false
        }
    }

    private fun shizukuInstall(file: File): Boolean {
        return try {
            if (!Shizuku.pingBinder()) return false
            if (Shizuku.checkSelfPermission() != PackageManager.PERMISSION_GRANTED) {
                return false
            }
            val method = Shizuku::class.java.getDeclaredMethod(
                "newProcess", Array<String>::class.java,
                Array<String>::class.java, String::class.java,
            )
            method.isAccessible = true
            // shell 读不了应用私有路径：pm install -S 流式喂包（3.2.5 同前台修复）。
            // 不带 -d：后台更新不允许降级。
            val process = method.invoke(
                null,
                arrayOf("pm", "install", "-r", "-S", file.length().toString()),
                null, null,
            ) as Process
            val out = CappedOutput()
            val readers = listOf(process.inputStream, process.errorStream).map { stream ->
                Thread {
                    try {
                        stream.bufferedReader().forEachLine { out.append(it) }
                    } catch (e: Exception) { }
                }.apply { isDaemon = true; start() }
            }
            val writer = Thread {
                try {
                    process.outputStream.use { os ->
                        file.inputStream().use { it.copyTo(os, 64 * 1024) }
                    }
                } catch (e: Exception) { }
            }.apply { isDaemon = true; start() }
            val executor = java.util.concurrent.Executors.newSingleThreadExecutor { r ->
                Thread(r).apply { isDaemon = true }
            }
            val code = try {
                executor.submit<Int> { process.waitFor() }
                    .get(180, java.util.concurrent.TimeUnit.SECONDS)
            } catch (e: Exception) {
                try { process.destroy() } catch (ignored: Exception) { }
                try { process.destroyForcibly() } catch (ignored: Exception) { }
                -1
            } finally {
                executor.shutdownNow()
            }
            writer.join(2000)
            readers.forEach { it.join(2000) }
            code == 0 && out.toString().contains("Success")
        } catch (e: Exception) {
            false
        }
    }

    private fun isNewer(tag: String, installed: String): Boolean {
        fun parts(v: String) = v.trim().removePrefix("v").removePrefix("V")
            .split(Regex("[^0-9]+")).filter { it.isNotEmpty() }
            .mapNotNull { it.toIntOrNull() }
        val a = parts(tag)
        val b = parts(installed)
        if (a.isEmpty() || b.isEmpty()) return false
        for (i in 0 until maxOf(a.size, b.size)) {
            val x = a.getOrElse(i) { 0 }
            val y = b.getOrElse(i) { 0 }
            if (x != y) return x > y
        }
        return false
    }

    private fun readJson(name: String): JSONObject {
        return try {
            val file = File(filesDir, name)
            if (file.exists()) JSONObject(file.readText()) else JSONObject()
        } catch (e: Exception) {
            JSONObject()
        }
    }

    private fun notificationManager() =
        getSystemService(NotificationManager::class.java)

    private fun buildNotification(text: String, percent: Int): Notification {
        val manager = notificationManager()
        if (manager.getNotificationChannel(CHANNEL) == null) {
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL, "后台自动更新", NotificationManager.IMPORTANCE_LOW),
            )
        }
        val builder = NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle("GitApps 后台自动更新")
            .setContentText(text)
            .setOngoing(percent >= 0)
        if (percent >= 0) builder.setProgress(100, percent, false)
        return builder.build()
    }

    private fun notifyResult(text: String) {
        // 结果通知固定 ID，与前台服务/待安装通知互不覆盖。
        notificationManager().notify(
            NOTIF_RESULT_ID, buildNotification(text, -1),
        )
    }

    private fun notifyInstall(file: File, pkg: String, text: String) {
        val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        val pending = PendingIntent.getActivity(
            this, pkg.hashCode(), intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val notification = NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_download_done)
            .setContentTitle("GitApps 更新已下载")
            .setContentText(text)
            .setContentIntent(pending)
            .setAutoCancel(true)
            .build()
        // 按包名派生通知 ID：不同应用互不覆盖，同应用新版替换旧通知。
        val notifId = NOTIF_INSTALL_BASE + (pkg.hashCode() and 0x3FFF)
        notificationManager().notify(notifId, notification)
    }

    companion object {
        private const val CHANNEL = "gitapps_background_update"
        private const val NOTIF_ID = 4401
        private const val NOTIF_RESULT_ID = 4402
        private const val NOTIF_INSTALL_BASE = 10000
        private const val DAY_MS = 24 * 60 * 60 * 1000L
        private const val MAX_RELEASE_JSON_BYTES = 4 * 1024 * 1024
        private const val MAX_APK_BYTES = 4L * 1024 * 1024 * 1024

        // 单飞状态（跨服务实例共享，服务重建也不并发）。
        private val stateLock = Any()
        private var running = false
        private var pendingRerun = false
        private var latestStartId = 0
    }
}

/** 进程输出上限收集：超限只丢弃不阻塞排空，防子进程刷爆内存。 */
internal class CappedOutput(private val maxChars: Int = 64 * 1024) {
    private val buffer = StringBuffer()

    fun append(line: String) {
        synchronized(buffer) {
            if (buffer.length < maxChars) {
                buffer.append(line).append('\n')
            }
        }
    }

    override fun toString(): String = synchronized(buffer) { buffer.toString() }
}
