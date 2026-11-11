package com.example.smart_compressor.media

import android.util.AtomicFile
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileNotFoundException

/** Private bounded records. They survive Dart/process restarts, never public media. */
internal class PublicationJournal(private val directory: File) {
    private fun file(name: String) = AtomicFile(File(directory, name))
    fun read(name: String): JSONObject? {
        val bytes = try {
            file(name).openRead().use { input ->
                val output = ByteArrayOutputStream()
                val buffer = ByteArray(4096)
                while (true) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    if (output.size() + count > 16384) conflict()
                    output.write(buffer, 0, count)
                }
                output.toByteArray()
            }
        } catch (_: FileNotFoundException) {
            if (!directory.canRead() || File(directory, name).exists() || File(directory, "$name.bak").exists()) conflict()
            return null
        }
        return try {
            JSONObject(bytes.toString(Charsets.UTF_8)).also { if (it.optInt("schema") != 1) conflict() }
        } catch (_: org.json.JSONException) { conflict() }
    }
    fun write(name: String, value: JSONObject) {
        value.put("schema", 1)
        val bytes = value.toString().toByteArray(Charsets.UTF_8)
        if (bytes.size > 16384) conflict()
        val target = file(name)
        val output = target.startWrite()
        try {
            output.write(bytes)
            output.fd.sync()
            target.finishWrite(output)
        } catch (error: Exception) {
            target.failWrite(output)
            throw error
        }
    }
    fun fresh(attempt: String) {
        val name = "publication-$attempt.json"
        if (read(name) == null) write(name, JSONObject().put("phase", "fresh"))
    }
    private fun conflict(): Nothing =
        throw MediaProblem("publication_conflict", "Журнал сохранения повреждён. Рабочая копия удерживается.")
}
