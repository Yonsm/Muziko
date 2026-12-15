package me.muziko.android

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import java.io.File
import java.io.FileNotFoundException

/**
 * 零依赖轻量只读 FileProvider：仅允许系统安装器读取 `cacheDir/updates/` 下的 `.apk` 安装包，
 * 严格校验规范路径防止目录穿越，并提供 `_display_name` / `_size` 元数据。
 */
class UpdateApkProvider : ContentProvider() {

    override fun onCreate(): Boolean = true

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?
    ): Cursor? {
        val file = resolveApkFile(uri) ?: return null
        val cols = projection ?: arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
        val outCols = ArrayList<String>(cols.size)
        val values = ArrayList<Any?>(cols.size)
        for (col in cols) {
            when (col) {
                OpenableColumns.DISPLAY_NAME -> {
                    outCols.add(OpenableColumns.DISPLAY_NAME)
                    values.add(file.name)
                }
                OpenableColumns.SIZE -> {
                    outCols.add(OpenableColumns.SIZE)
                    values.add(file.length())
                }
            }
        }
        return MatrixCursor(outCols.toTypedArray(), 1).apply { addRow(values.toTypedArray()) }
    }

    override fun getType(uri: Uri): String? =
        if (resolveApkFile(uri) != null) APK_MIME_TYPE else null

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        if (mode != "r") throw SecurityException("Read-only provider")
        val file = resolveApkFile(uri) ?: throw FileNotFoundException("APK not found: $uri")
        return ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
    }

    override fun insert(uri: Uri, values: ContentValues?): Uri? {
        throw UnsupportedOperationException("Read-only provider")
    }

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int {
        throw UnsupportedOperationException("Read-only provider")
    }

    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int {
        throw UnsupportedOperationException("Read-only provider")
    }

    private fun resolveApkFile(uri: Uri): File? {
        val ctx = context ?: return null
        val segs = uri.pathSegments
        if (segs.size != 2 || segs[0] != UPDATES_DIR_NAME) return null
        val name = segs[1]
        if (name.isBlank() || !name.endsWith(".apk", ignoreCase = true) ||
            name.contains("..") || name.contains('/') || name.contains('\\')
        ) return null
        val dir = updatesDir(ctx).canonicalFile
        val target = File(dir, name).canonicalFile
        if (target.parentFile != dir || !target.isFile) return null
        return target
    }

    companion object {
        const val APK_MIME_TYPE = "application/vnd.android.package-archive"
        const val UPDATES_DIR_NAME = "updates"

        fun updatesDir(context: Context): File =
            File(context.cacheDir, UPDATES_DIR_NAME).apply { mkdirs() }

        fun authority(context: Context): String = "${context.packageName}.update.fileprovider"

        fun uriForFile(context: Context, file: File): Uri = Uri.Builder()
            .scheme("content")
            .authority(authority(context))
            .appendPath(UPDATES_DIR_NAME)
            .appendPath(file.name)
            .build()
    }
}
