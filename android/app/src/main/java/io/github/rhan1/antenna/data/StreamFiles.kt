package io.github.rhan1.antenna.data

import java.io.File
import okhttp3.OkHttpClient
import okhttp3.Request
import okio.buffer
import okio.sink

/** Rename in the same directory so readers never see partial downloads. */
internal fun downloadFile(client: OkHttpClient, url: String, target: File) {
    target.parentFile?.mkdirs()
    val temporary = File.createTempFile(target.name, ".tmp", target.parentFile)
    try {
        client.newCall(Request.Builder().url(url).build()).execute().use { response ->
            check(response.isSuccessful) { "Catalog request failed (${response.code})" }
            temporary.sink().buffer().use { it.writeAll(response.body.source()) }
        }
        check(temporary.renameTo(target)) { "Cannot replace catalog resource" }
    } finally { temporary.delete() }
}
