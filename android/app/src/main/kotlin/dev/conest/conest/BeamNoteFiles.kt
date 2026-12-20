package dev.conest.conest

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel.Result
import java.util.UUID

/** Activity-scoped SAF selections. No permission is retained across launches. */
internal class BeamNoteFiles(private val activity: Activity) {
    private companion object {
        const val PICK_NOTE = 0x4B31
        const val LIMIT = 16 * 1024
    }

    private data class Grant(val ticket: String, val uri: Uri, val save: Boolean)
    private var grant: Grant? = null
    private var pending: Result? = null
    private var saving = false
    private var working = false
    private var closed = false

    private fun reject(result: Result) = result.error("note_unavailable", null, null)

    fun handle(call: MethodCall, result: Result) {
        if (closed) return reject(result)
        if (call.method == "pickBeamNote") {
            if (pending != null || working || grant != null) return reject(result)
            saving = call.argument<Boolean>("save") ?: return reject(result)
            val action = if (saving) Intent.ACTION_CREATE_DOCUMENT else Intent.ACTION_OPEN_DOCUMENT
            val intent = Intent(action).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                putExtra(Intent.EXTRA_LOCAL_ONLY, true)
                type = if (saving) "application/octet-stream" else "*/*"
                if (saving) putExtra(Intent.EXTRA_TITLE, "Conest.beam")
            }
            pending = result
            try {
                activity.startActivityForResult(intent, PICK_NOTE)
            } catch (_: Exception) {
                pending = null
                reject(result)
            }
            return
        }
        val ticket = call.argument<String>("ticket") ?: return reject(result)
        val selected = grant?.takeIf { it.ticket == ticket }
        if (call.method == "discardBeamNote") {
            if (selected != null) grant = null
            return result.success(null)
        }
        if (selected == null || working) return reject(result)
        grant = null
        if (selected.save != (call.method == "writeBeamNote")) return reject(result)
        val bytes = call.argument<ByteArray>("bytes")
        if (selected.save && (bytes == null || bytes.size !in 1..LIMIT)) return reject(result)
        working = true
        Thread {
            val value = try {
                if (selected.save) write(selected.uri, bytes!!) else read(selected.uri)
            } catch (_: Exception) {
                null
            }
            activity.runOnUiThread {
                working = false
                if (closed || value == null) reject(result) else result.success(value)
            }
        }.start()
    }

    fun onResult(code: Int, status: Int, data: Intent?): Boolean {
        if (code != PICK_NOTE) return false
        val result = pending ?: return false
        pending = null
        if (status != Activity.RESULT_OK) {
            result.success(null)
            return true
        }
        val uri = data?.data
        if (uri == null || uri.scheme != "content" || data.clipData != null ||
            !DocumentsContract.isDocumentUri(activity, uri)) {
            reject(result)
            return true
        }
        val selection = Grant(UUID.randomUUID().toString(), uri, saving)
        grant = selection
        result.success(selection.ticket)
        return true
    }

    fun close() {
        closed = true
        grant = null
        val result = pending
        pending = null
        result?.success(null)
    }

    private fun read(uri: Uri): ByteArray {
        val data = ByteArray(LIMIT + 1)
        var used = 0
        checkNotNull(activity.contentResolver.openInputStream(uri)).use { input ->
            while (used < data.size) {
                val count = input.read(data, used, data.size - used)
                if (count < 0) break
                check(count > 0)
                used += count
            }
        }
        check(used in 1..LIMIT)
        return data.copyOf(used)
    }

    private fun write(uri: Uri, bytes: ByteArray): Boolean {
        // CREATE_DOCUMENT creates a new file. Refuse non-empty or unknown-size
        // destinations on the opened descriptor and never request truncation.
        val descriptor = checkNotNull(activity.contentResolver.openFileDescriptor(uri, "rw"))
        ParcelFileDescriptor.AutoCloseOutputStream(descriptor).use { output ->
            check(descriptor.statSize == 0L)
            output.write(bytes)
            output.flush()
            check(descriptor.statSize == bytes.size.toLong())
        }
        return true
    }
}
