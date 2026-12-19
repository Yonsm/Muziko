package me.muziko.android

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView
import me.muziko.core.MuzikoConfig
import me.muziko.core.PermissionHelper

private fun PlayerActivity.showCreateAndAddPlaylistDialog(track: TrackItem) {
    showInputDialog(tr("加入歌单", "Add to Playlist"), message = tr("输入新歌单名称，创建并将「${track.title}」加入", "Enter a playlist name to create and add \"${track.title}\""), hint = tr("新歌单名称", "New playlist name"), confirmText = tr("新建并加入", "Create & Add"), singleLine = true) { name ->
        runIo {
            userStore.createPlaylist(name).onSuccess { pl ->
                userStore.addToPlaylist(pl.id, track)
                main.post { toast(tr("已加入歌单：${pl.name}", "Added to playlist: ${pl.name}")) }
            }.onFailure { e -> main.post { toast(e.message?.takeIf { it.isNotEmpty() } ?: tr("创建歌单失败", "Failed to create playlist"), isError = true) } }
        }
    }
}

internal fun PlayerActivity.showPickOrCreatePlaylistDialog(track: TrackItem) {
    val dedupTag = "pick_playlist"
    if (MuzikoCardDialog.isTagShowing(this, dedupTag)) return
    val snapshot = playlists.filterNot { UserStore.isBuiltinPlaylist(it.id) }
    if (snapshot.isEmpty()) { showCreateAndAddPlaylistDialog(track); return }
    val th = currentTheme
    var dlgRef: MuzikoCardDialog? = null
    var firstRow: View? = null
    val list = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        for (pl in snapshot) {
            val row = TextView(this@showPickOrCreatePlaylistDialog).apply {
                text = "${pl.name} (${pl.items.size})"; textSize = 14f; typeface = MUZIKO_MEDIUM_TYPEFACE
                setTextColor(th.text); gravity = Gravity.CENTER_VERTICAL; minHeight = dp(42); isFocusable = true
                maxLines = 1; ellipsize = android.text.TextUtils.TruncateAt.END
                setPadding(dp(12), dp(8), dp(12), dp(8))
                background = focusableBg(android.graphics.Color.TRANSPARENT, dp(10), th.accent)
                setOnClickListener {
                    val d = dlgRef ?: return@setOnClickListener
                    if (!d.isInteractive) return@setOnClickListener
                    d.dismiss()
                    runIo {
                        val res = userStore.addToPlaylist(pl.id, track)
                        main.post {
                            res.onSuccess { toast(tr("已加入歌单：${pl.name}", "Added to playlist: ${pl.name}")) }
                                .onFailure { e -> toast(e.message?.takeIf { it.isNotEmpty() } ?: tr("添加到歌单失败", "Failed to add"), isError = true) }
                        }
                    }
                }
            }
            if (firstRow == null) firstRow = row
            addView(row, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }
    }
    val cancelBtn = dialogPill(tr("取消", "Cancel"), th) { dlgRef?.dismiss() }
    val newBtn = dialogPill(tr("+ 新建歌单", "+ New Playlist"), th) { val d = dlgRef ?: return@dialogPill; if (d.isInteractive) { d.dismiss(); showCreateAndAddPlaylistDialog(track) } }
    val card = dialogCard(th, tr("加入歌单", "Add to Playlist"), "", cancelBtn, neutralBtn = newBtn) {
        addView(android.widget.ScrollView(this@showPickOrCreatePlaylistDialog).apply {
            isFocusable = false; addView(list)
        }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { topMargin = dp(10) })
    }
    dlgRef = showCardDialog(card, maxWidthDp = 420, fullScreen = false, initialFocus = firstRow, autoFocusEmptyInput = false, dedupTag = dedupTag)
}


internal fun PlayerActivity.isPodcastDir(dir: String): Boolean {
    val seg = dir.trim().split('/').firstOrNull { it.isNotEmpty() }?.lowercase().orEmpty()
    return seg == "播客" || seg == "podcasts"
}


internal fun PlayerActivity.suggestedQueuePlaylistName(): String = activeQueueTitle

internal fun PlayerActivity.showCreatePlaylistDialog(initialTracks: List<TrackItem> = emptyList(), defaultName: String = "") = showInputDialog(
    if (initialTracks.isNotEmpty()) tr("存为歌单", "Save as Playlist") else tr("新建歌单", "New Playlist"),
    hint = tr("歌单名称", "Playlist name"),
    initial = defaultName,
    confirmText = if (initialTracks.isNotEmpty()) tr("保存", "Save") else tr("创建", "Create"),
    singleLine = true
) { name ->
    runIo {
        val res = userStore.createPlaylist(name)
        res.getOrNull()?.let { pl -> if (initialTracks.isNotEmpty()) userStore.addTracksToPlaylist(pl.id, initialTracks) }
        main.post {
            res.onSuccess { pl ->
                if (initialTracks.isEmpty()) {
                    mineMode = UserStore.PL_LOCAL; userStore.setMineTab(UserStore.PL_LOCAL)
                    if (activeTab == "mine") renderMineTab()
                    toast(tr("已创建歌单：${pl.name}", "Created playlist: ${pl.name}"))
                } else {
                    toast(tr("已存为歌单「${pl.name}」（${initialTracks.size} 首）", "Saved \"${pl.name}\" (${initialTracks.size} tracks)"))
                }
            }.onFailure { e -> toast(e.message?.takeIf { it.isNotEmpty() } ?: tr("创建歌单失败", "Failed to create playlist"), isError = true) }
        }
    }
}

internal fun PlayerActivity.showRenamePlaylistDialog(pl: PlaylistInfo) = showInputDialog(
    tr("重命名歌单", "Rename Playlist"),
    hint = tr("新歌单名称", "New playlist name"),
    initial = pl.name,
    confirmText = tr("保存", "Save"),
    singleLine = true,
    unchangedValue = pl.name
) { next ->
    runIo {
        val res = userStore.renamePlaylist(pl.id, next)
        main.post {
            res.onSuccess { toast(tr("已重命名为：$it", "Renamed to: $it")) }.onFailure { e -> toast(e.message?.takeIf { it.isNotEmpty() } ?: tr("重命名失败", "Rename failed"), isError = true) }
        }
    }
}

internal fun PlayerActivity.confirmDeletePlaylist(pl: PlaylistInfo) = showConfirmDialog(tr("删除歌单", "Delete Playlist"), tr("确定删除歌单「${pl.name}」吗？", "Delete playlist \"${pl.name}\"? This cannot be undone."), tr("删除", "Delete")) {
    runIo {
        val res = userStore.deletePlaylist(pl.id)
        main.post {
            res.onSuccess { toast(tr("已删除歌单", "Playlist deleted")) }.onFailure { e -> toast(e.message?.takeIf { it.isNotEmpty() } ?: tr("删除歌单失败", "Delete failed"), isError = true) }
        }
    }
}

// MARK: - Downloads & VIP & Backup

internal fun PlayerActivity.buildDownloadStatusBar(): FrameLayout {
    val bar = FrameLayout(this).apply {
        clipToOutline = true
        elevation = dp(7).toFloat()
        visibility = View.GONE
    }
    val row = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        setPadding(dp(12), dp(6), dp(8), dp(7))
    }
    downloadSpin = ProgressBar(this, null, android.R.attr.progressBarStyleSmall).apply {
        isIndeterminate = true
    }
    downloadStatusTv = TextView(this).apply {
        textSize = 12.5f
        typeface = MUZIKO_MEDIUM_TYPEFACE
        fontFeatureSettings = "tnum"
        maxLines = 1
        minWidth = dp(if (MuzikoL10n.isZh) 86 else 118)
    }
    downloadCancelBtn = TextView(this).apply {
        text = tr("取消", "Cancel")
        textSize = 12f
        typeface = MUZIKO_MEDIUM_TYPEFACE
        gravity = Gravity.CENTER
        minHeight = dp(28)
        setPadding(dp(10), 0, dp(10), 0)
        isFocusable = true
        setOnClickListener { cancelDownloads() }
    }
    row.addView(downloadSpin, LinearLayout.LayoutParams(dp(14), dp(14)).apply { rightMargin = dp(8) })
    row.addView(downloadStatusTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(8) })
    row.addView(downloadCancelBtn)
    bar.addView(row, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
    downloadProgressView = View(this).apply {
        pivotX = 0f
        scaleX = 0.06f
    }
    bar.addView(downloadProgressView, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(3), Gravity.BOTTOM))
    return bar
}

internal fun PlayerActivity.syncNowPlayingDownloadBar() {
    val dlg = nowPlayingDialog?.takeIf { it.isShowing } ?: return
    val hasToast = isToastReady && toastTv.visibility == View.VISIBLE
    val show = downloadRunning && !hasToast
    val total = downloadTotal.coerceAtLeast(1)
    val idx = (downloadDone + 1).coerceIn(1, total)
    val text = tr("下载中 $idx/$total", "Downloading $idx/$total")
    val progress = (downloadDone.toFloat() / total).coerceIn(0.06f, 1f)
    dlg.updateDownloadStatus(show, text, progress)
}

private fun PlayerActivity.syncDownloadBarProgress() {
    val total = downloadTotal.coerceAtLeast(1)
    val idx = (downloadDone + 1).coerceIn(1, total)
    downloadStatusTv.text = tr("下载中 $idx/$total", "Downloading $idx/$total")
    val target = (downloadDone.toFloat() / total).coerceIn(0.06f, 1f)
    downloadProgressView.pivotX = 0f
    downloadProgressView.animate().scaleX(target).setDuration(200L).start()
    syncNowPlayingDownloadBar()
}

private fun PlayerActivity.ensureMusicDirWritableForDownload(onReady: () -> Unit) {
    val currentDir = java.io.File(MuzikoConfig.getMusicDir(this))
    if (PermissionHelper.canWriteDirectory(currentDir)) {
        onReady()
        return
    }
    val appDir = MuzikoConfig.getAppMusicDir(this)
    val permLabel = if (Build.VERSION.SDK_INT >= 30) tr("授予存储权限", "Grant Access") else tr("申请存储权限", "Request Permission")
    showConfirmDialog(
        tr("曲库目录暂无写入权限", "Music Folder Not Writable"),
        tr("当前目录「${currentDir.path}」受 Android 存储限制无法直接保存下载文件。\n\n你可以授予所有文件访问权限以直接保存到公共音乐目录，或切换至应用专属音乐目录（即时可写）。", "Folder \"${currentDir.path}\" is restricted by Android storage rules.\n\nGrant all-files access to save here, or switch to the app's private music folder."),
        permLabel, currentTheme, tr("改存应用目录", "App Folder"), { applyMusicDir(appDir) { onReady() } }
    ) {
        if (Build.VERSION.SDK_INT >= 30) {
            PermissionHelper.requestAllFilesAccess(this)
            toast(tr("授权完成后请再次点击下载", "Tap download again after granting access"))
        } else PermissionHelper.requestIfNeeded(this)
    }
}

internal fun PlayerActivity.enqueueDownloads(tracks: List<TrackItem>, dir: String = "") {
    if (!features.canWriteLibrary) return
    val candidates = tracks.filter { it.isDownloadable }.distinctBy { it.key }
    if (candidates.isEmpty()) {
        toast(tr("当前列表中没有可下载的在线曲目", "No downloadable online tracks in this list"))
        return
    }
    val existingKeys = downloadQueue.mapTo(HashSet()) { it.key }.apply { activeDownloadKey?.let(::add) }
    val pending = candidates.filter { !existingKeys.contains(it.key) }
    if (pending.isEmpty()) {
        toast(tr("所选曲目已在下载队列中", "Selected tracks are already queued"))
        return
    }
    val checkAndConfirm = {
        if (!checkingDownload) {
            checkingDownload = true
            runIo {
                val exists = client.checkDownloaded(pending, dir)
                val toDownload = ArrayList<TrackItem>(pending.size)
                var skipped = 0
                for (i in pending.indices) {
                    if (i < exists.size && exists[i]) skipped++ else toDownload.add(pending[i])
                }
                main.post {
                    checkingDownload = false
                    if (!isUiAlive()) return@post
                    if (toDownload.isEmpty()) {
                        toast(if (skipped == 1) tr("该曲目已存在", "Track already exists") else tr("全部 $skipped 首曲目已存在", "All $skipped tracks already exist"))
                        return@post
                    }
                    val startAction = {
                        val liveKeys = downloadQueue.mapTo(HashSet()) { it.key }.apply { activeDownloadKey?.let(::add) }
                        var added = 0
                        for (t in toDownload) {
                            if (liveKeys.add(t.key)) {
                                if (dir.isNotEmpty()) downloadDirs[t.key] = dir
                                downloadQueue.addLast(t)
                                added++
                            }
                        }
                        if (added > 0) {
                            if (!downloadRunning) {
                                downloadSeq++
                                downloadDone = 0
                                downloadTotal = downloadQueue.size
                                downloadOk = 0
                                downloadSkipped = 0
                                downloadFail = 0
                                downloadLastErr = ""
                                processNextDownload(downloadSeq)
                            } else {
                                downloadTotal += added
                                syncDownloadBarProgress()
                                toast(tr("已追加 $added 首到下载队列", "Queued $added more tracks"))
                            }
                        }
                    }
                    if (toDownload.size > 1) {
                        val msg = if (skipped > 0) tr("即将下载 ${toDownload.size} 首在线曲目（已跳过 $skipped 首已存在），是否继续？", "Download ${toDownload.size} tracks ($skipped already exist)?")
                            else tr("即将下载 ${toDownload.size} 首在线曲目到曲库，是否继续？", "Download ${toDownload.size} online tracks to library?")
                        showConfirmDialog(tr("确认下载", "Confirm Download"), msg, tr("开始下载", "Download"), onConfirm = startAction)
                    } else startAction()
                }
            }
        }
    }
    if (features.isRemote) checkAndConfirm() else ensureMusicDirWritableForDownload(checkAndConfirm)
}

private fun PlayerActivity.resetDownloadBar() {
    val hadCancelFocus = downloadCancelBtn.hasFocus()
    downloadRunning = false
    activeDownloadKey = null
    downloadDone = 0
    downloadTotal = 0
    downloadProgressView.animate().cancel()
    downloadProgressView.scaleX = 0.06f
    downloadBar.visibility = View.GONE
    syncNowPlayingDownloadBar()
    if (hadCancelFocus) focusTopBar()
}

internal fun PlayerActivity.cancelDownloads() {
    if (!downloadRunning) return
    downloadSeq++
    downloadQueue.clear()
    downloadDirs.clear()
    resetDownloadBar()
    toast(tr("已取消下载", "Download cancelled"))
    if (downloadOk > 0) {
        downloadOk = 0
        refreshLibraryAfterDownload()
    }
    client.cancelDownloads()
}

private fun PlayerActivity.refreshLibraryAfterDownload() {
    loadedTabs.remove("library")
    localDirs = emptyList()
    localDirCounts = emptyMap()
    loadLocalPage(reset = true)
}

private fun PlayerActivity.processNextDownload(seq: Int) {
    if (seq != downloadSeq) return
    if (downloadQueue.isEmpty()) {
        resetDownloadBar()
        val ok = downloadOk
        val skipped = downloadSkipped
        val fail = downloadFail
        val errMsg = downloadLastErr
        if (ok + skipped + fail > 0) {
            val parts = ArrayList<String>()
            if (ok > 0) parts.add(tr("成功 $ok 首", "$ok downloaded"))
            if (skipped > 0) parts.add(tr("已存在 $skipped 首", "$skipped existing"))
            if (fail > 0) parts.add(tr("失败 $fail 首", "$fail failed"))
            val base = if (parts.size == 1 && skipped == 1) tr("该曲目已存在", "Track already exists") else tr("下载完成：${parts.joinToString("，")}", "Download finished: ${parts.joinToString(", ")}")
            toast(if (fail > 0 && ok == 0 && errMsg.isNotEmpty()) "$base ($errMsg)" else base, isError = fail > 0 && ok == 0)
        }
        if (ok > 0) refreshLibraryAfterDownload()
        return
    }
    downloadRunning = true
    val track = downloadQueue.removeFirst()
    activeDownloadKey = track.key
    val quality = playerService?.engine?.audioQuality ?: AudioQuality.HIGH
    downloadCancelBtn.visibility = View.VISIBLE; downloadProgressView.visibility = View.VISIBLE
    syncTopStatusBars()
    syncDownloadBarProgress()
    runIo {
        try {
            val res = client.downloadTrack(track, quality, downloadDirs.remove(track.key) ?: "")
            if (!features.isRemote && !res.skipped && res.file.isNotEmpty()) {
                val absFile = java.io.File(MuzikoConfig.getMusicDir(this), res.file).absolutePath
                android.media.MediaScannerConnection.scanFile(this, arrayOf(absFile), null, null)
            }
            main.post {
                if (seq != downloadSeq) {
                    if (!res.skipped) refreshLibraryAfterDownload()
                    return@post
                }
                if (res.skipped) downloadSkipped++ else downloadOk++
                downloadDone++
                processNextDownload(seq)
            }
        } catch (e: Throwable) {
            main.post {
                if (seq != downloadSeq) return@post
                downloadFail++
                downloadDone++
                downloadLastErr = e.message.orEmpty()
                processNextDownload(seq)
            }
        }
    }
}

@Suppress("DEPRECATION")
internal fun PlayerActivity.extractAudioUrisFromIntent(intent: Intent?): List<Uri> {
    if (intent == null) return emptyList()
    val out = ArrayList<Uri>()
    when (intent.action) {
        Intent.ACTION_VIEW -> intent.data?.let { out.add(it) }
        Intent.ACTION_SEND -> intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)?.let { out.add(it) }
        Intent.ACTION_SEND_MULTIPLE -> intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)?.let { out.addAll(it) }
    }
    return out
}

private fun PlayerActivity.resolveDisplayName(uri: Uri): String {
    var name = ""
    if (uri.scheme == "content") {
        runCatching {
            contentResolver.query(uri, arrayOf(android.provider.OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) name = c.getString(0).orEmpty()
            }
        }
    }
    if (name.isBlank()) name = uri.lastPathSegment?.substringAfterLast('/')?.substringAfterLast(':').orEmpty()
    val cleaned = name.trim().replace(Regex("[\\\\/:*?\"<>|]"), "_").trimStart('.')
    return cleaned.ifEmpty { "audio_${System.currentTimeMillis()}.mp3" }
}

internal fun PlayerActivity.importAudioUris(uris: List<Uri>) {
    uris.firstOrNull { it.scheme.equals("muziko", true) }?.let { uri ->
        runIo {
            try { val r = client.transferImport("", uri.toString()); main.post { applyTransferImported(r.kind, r.health, r.vips) } }
            catch (e: Throwable) { main.post { toast(e.message ?: tr("导入失败", "Import failed"), isError = true) } }
        }
        return
    }
    if (uris.isEmpty()) return
    if (features.isRemote) {
        toast(tr("当前已连接远程服务，无法导入到本地曲库", "Connected to remote server — cannot import locally"), isError = true)
        return
    }
    ensureMusicDirWritableForDownload {
        val musicDir = java.io.File(MuzikoConfig.getMusicDir(this))
        toast(tr("正在导入 ${uris.size} 个音频文件…", "Importing ${uris.size} audio file(s)…"))
        runIo {
            var ok = 0
            var skipped = 0
            var fail = 0
            val importedPaths = ArrayList<String>()
            for (uri in uris) {
                try {
                    val rawName = resolveDisplayName(uri)
                    val ext = rawName.substringAfterLast('.', "").lowercase()
                    if (ext.isEmpty() || ext !in AUDIO_IMPORT_EXTS) {
                        skipped++
                        continue
                    }
                    val stem = rawName.substringBeforeLast('.')
                    var target = java.io.File(musicDir, rawName)
                    var suffix = 1
                    while (target.exists()) {
                        target = java.io.File(musicDir, "$stem ($suffix).$ext")
                        suffix++
                    }
                    val tmp = java.io.File(musicDir, ".muziko_import_${System.nanoTime()}.tmp")
                    var copied = false
                    try {
                        contentResolver.openInputStream(uri)?.use { inp ->
                            tmp.outputStream().use { out -> inp.copyTo(out, 16 * 1024) }
                            copied = true
                        }
                        if (copied && tmp.renameTo(target)) {
                            importedPaths.add(target.absolutePath)
                            ok++
                        } else {
                            tmp.delete()
                            fail++
                        }
                    } catch (_: Throwable) {
                        tmp.delete()
                        fail++
                    }
                } catch (_: Throwable) {
                    fail++
                }
            }
            if (importedPaths.isNotEmpty()) {
                android.media.MediaScannerConnection.scanFile(this, importedPaths.toTypedArray(), null, null)
            }
            main.post {
                if (!isUiAlive()) return@post
                if (ok > 0) {
                    loadedTabs.remove("library")
                    rescanLocalLibrary()
                }
                val parts = ArrayList<String>()
                if (ok > 0) parts.add(tr("成功 $ok 个", "$ok imported"))
                if (skipped > 0) parts.add(tr("跳过 $skipped 个", "$skipped skipped"))
                if (fail > 0) parts.add(tr("失败 $fail 个", "$fail failed"))
                toast(tr("音频导入完成：${parts.joinToString("，")}", "Audio import: ${parts.joinToString(", ")}"))
            }
        }
    }
}

internal fun PlayerActivity.openMusicDirPicker() {
    // 权限与系统文件选择器不可同时弹窗：未授权时先申请，回调成功后再打开选择器。
    val perm = if (Build.VERSION.SDK_INT >= 33) android.Manifest.permission.READ_MEDIA_AUDIO else android.Manifest.permission.READ_EXTERNAL_STORAGE
    val granted = Build.VERSION.SDK_INT < 23 || checkSelfPermission(perm) == android.content.pm.PackageManager.PERMISSION_GRANTED
    if (!granted) {
        pendingMusicDirPick = true
        requestPermissions(arrayOf(perm), REQ_PERM_AUDIO)
        return
    }
    launchMusicDirPicker()
}

internal fun PlayerActivity.launchMusicDirPicker() {
    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
    val resolved = intent.resolveActivity(packageManager)
    if (resolved == null ||
        resolved.packageName.contains("stub", ignoreCase = true) ||
        resolved.className.contains("Stub", ignoreCase = true)
    ) {
        openMusicDirPickerFallback()
        return
    }
    try {
        @Suppress("DEPRECATION")
        startActivityForResult(intent, REQ_PICK_MUSIC_DIR)
    } catch (_: Throwable) {
        openMusicDirPickerFallback()
    }
}

internal fun PlayerActivity.resolveTreeUriToPath(uri: Uri): String? {
    val docId = try {
        android.provider.DocumentsContract.getTreeDocumentId(uri)
    } catch (_: Throwable) {
        uri.lastPathSegment ?: return null
    }
    val parts = docId.split(":", limit = 2)
    val ext = android.os.Environment.getExternalStorageDirectory().absolutePath
    return when {
        parts.size == 2 && parts[0].equals("primary", ignoreCase = true) ->
            if (parts[1].isEmpty()) ext else "$ext/${parts[1]}"
        parts.size == 2 && parts[0].isNotEmpty() -> "/storage/${parts[0]}/${parts[1]}"
        else -> null
    }
}

internal fun PlayerActivity.applyMusicDir(path: String, onReady: (() -> Unit)? = null) {
    MuzikoConfig.setMusicDir(this, path)
    rawLocalTracks.clear()
    localTracks.clear()
    localDirs = emptyList()
    localTotal = 0
    selectedLocalDir = ""
    updateHeaderActions()
    val writable = PermissionHelper.canWriteDirectory(java.io.File(path))
    val dirName = java.io.File(path).name.ifEmpty { path }
    toast(if (writable) tr("已切换曲库目录：$dirName", "Music folder: $dirName") else tr("已切换曲库目录：$dirName（当前仅可读，下载需授予存储权限）", "Music folder: $dirName (read-only; grant storage access to download)"))
    runIo {
        try {
            EmbeddedCore.close()
            EmbeddedCore.open(this, path)
            main.post {
                connectAndLoad()
                onReady?.invoke()
            }
        } catch (_: Throwable) {
            main.post {
                bootstrapCoreAndConnect()
                onReady?.invoke()
            }
        }
    }
}

