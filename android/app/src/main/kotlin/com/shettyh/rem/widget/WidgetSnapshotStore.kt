package com.shettyh.rem.widget

import android.content.Context
import java.io.File
import java.io.IOException

/**
 * Atomic JSON file store for [WidgetSnapshot] inside `filesDir/rem/`, which is already excluded
 * from Android Auto Backup and Device Transfer in `data_extraction_rules.xml`.
 */
object WidgetSnapshotStore {
    private const val REM_DIR = "rem"
    private const val SNAPSHOT_FILE_NAME = "widget-snapshot.json"
    private const val TEMP_FILE_NAME = "widget-snapshot.json.tmp"

    fun snapshotFile(context: Context): File =
        File(File(context.applicationContext.filesDir, REM_DIR), SNAPSHOT_FILE_NAME)

    fun write(context: Context, snapshot: WidgetSnapshot) {
        val target = snapshotFile(context)
        val dir = target.parentFile ?: return
        if (!dir.exists()) {
            dir.mkdirs()
        }
        val tmp = File(dir, TEMP_FILE_NAME)
        val encoded = WidgetSnapshot.encode(snapshot)
        try {
            tmp.writeText(encoded, Charsets.UTF_8)
            if (!tmp.renameTo(target)) {
                target.writeText(encoded, Charsets.UTF_8)
                tmp.delete()
            }
        } catch (_: IOException) {
            tmp.delete()
        }
    }

    fun read(context: Context): WidgetSnapshot? {
        val file = snapshotFile(context)
        if (!file.isFile) return null
        val raw = runCatching { file.readText(Charsets.UTF_8) }.getOrNull() ?: return null
        return WidgetSnapshot.decode(raw)
    }

    fun clear(context: Context) {
        snapshotFile(context).delete()
    }
}
