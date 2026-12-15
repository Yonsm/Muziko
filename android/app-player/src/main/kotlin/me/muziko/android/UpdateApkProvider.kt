package me.muziko.android

import android.content.*
import android.database.*
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import java.io.*

/** 零依赖只读 FileProvider：仅暴露 `cacheDir/updates/` 下 `.apk` 并校验规范路径防穿越。 */
class UpdateApkProvider : ContentProvider() {
    override fun onCreate() = true
    override fun getType(uri: Uri) = resolveApkFile(uri)?.let { APK_MIME_TYPE }
    override fun insert(uri: Uri, values: ContentValues?): Uri? = throw UnsupportedOperationException("Read-only provider")
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = throw UnsupportedOperationException("Read-only provider")
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int = throw UnsupportedOperationException("Read-only provider")

    override fun query(uri: Uri, projection: Array<out String>?, selection: String?, selectionArgs: Array<out String>?, sortOrder: String?): Cursor? {
        val file = resolveApkFile(uri) ?: return null
        val cols = (projection ?: arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)).filter { it == OpenableColumns.DISPLAY_NAME || it == OpenableColumns.SIZE }
        return MatrixCursor(cols.toTypedArray(), 1).apply { addRow(cols.map<String, Any> { if (it == OpenableColumns.DISPLAY_NAME) file.name else file.length() }.toTypedArray()) }
    }
    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        if (mode != "r") throw SecurityException("Read-only provider")
        return ParcelFileDescriptor.open(resolveApkFile(uri) ?: throw FileNotFoundException("APK not found: $uri"), ParcelFileDescriptor.MODE_READ_ONLY)
    }
    private fun resolveApkFile(uri: Uri): File? {
        val ctx = context ?: return null; val segs = uri.pathSegments
        if (segs.size != 2 || segs[0] != UPDATES_DIR_NAME) return null
        val name = segs[1]
        if (name.isBlank() || !name.endsWith(".apk", true) || ".." in name || '/' in name || '\\' in name) return null
        val dir = updatesDir(ctx).canonicalFile
        return File(dir, name).canonicalFile.takeIf { it.parentFile == dir && it.isFile }
    }

    companion object {
        const val APK_MIME_TYPE = "application/vnd.android.package-archive"
        const val UPDATES_DIR_NAME = "updates"
        fun updatesDir(context: Context) = File(context.cacheDir, UPDATES_DIR_NAME).apply { mkdirs() }
        fun uriForFile(context: Context, file: File): Uri = Uri.Builder().scheme("content")
            .authority("${context.packageName}.update.fileprovider").appendPath(UPDATES_DIR_NAME).appendPath(file.name).build()
    }
}
