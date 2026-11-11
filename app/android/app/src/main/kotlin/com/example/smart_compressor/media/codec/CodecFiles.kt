package com.example.smart_compressor.media.codec

import android.content.Context
import java.io.File

internal fun Context.compressCacheDir() = File(cacheDir, "codec-scratch").apply { mkdirs() }

internal fun Context.resolveOutput(
    outputDir: String?,
    outputName: String?,
    sourcePath: String,
    ext: String,
): File {
    val directory = requireNotNull(outputDir).let(::File).canonicalFile
    val name = requireNotNull(outputName)
    require(name.matches(Regex("[a-z0-9_-]{1,80}"))) { "Недопустимое имя результата" }
    require(directory.path.startsWith(filesDir.canonicalPath + File.separator) && directory.isDirectory) {
        "Рабочий каталог недоступен"
    }
    val output = File(directory, "$name.$ext")
    require(output.canonicalPath != File(sourcePath).canonicalPath && !output.exists()) {
        "Файл результата уже существует"
    }
    return output
}
