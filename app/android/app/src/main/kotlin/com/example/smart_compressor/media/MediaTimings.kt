package com.example.smart_compressor.media

/** Non-overlapping measured phases; copy+SHA is one pass, never counted twice. */
internal class MediaTimings(private val clock: () -> Long = System::nanoTime) {
    private val nanos = linkedMapOf<String, Long>()
    private val passes = linkedMapOf<String, Int>()
    private val children = java.util.ArrayDeque<Long>()
    fun <T> measure(phase: String, action: () -> T): T {
        val start = clock()
        children.addLast(0L)
        try { return action() }
        finally {
            val elapsed = clock() - start
            add(phase, elapsed - children.removeLast())
            if (children.isNotEmpty()) children.addLast(children.removeLast() + elapsed)
        }
    }
    fun add(phase: String, elapsed: Long) {
        nanos[phase] = (nanos[phase] ?: 0) + elapsed
        passes[phase] = (passes[phase] ?: 0) + 1
    }
    fun report(): Map<String, Any> = mapOf(
        "milliseconds" to nanos.mapValues { it.value / 1_000_000.0 },
        "passes" to passes.toMap(),
    )
}
