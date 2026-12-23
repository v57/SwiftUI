package dev.v57.swiftui

import android.media.MediaDataSource
import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer

/**
 * An MP4 in pieces (a header, then a `moof` and its media per piece, as cameras and live streams record it) that says
 * neither how long it is nor where its pieces start. The system's player refuses one ("no duration"), so this reads the
 * pieces' own times and hands the player the same file with an index (`sidx`) after the header: with it the player
 * knows the length and can seek.
 */
internal class FragmentedMovie private constructor(private val file: RandomAccessFile, private val at: Long, private val index: ByteArray) :
    MediaDataSource() {

    override fun getSize(): Long = file.length() + index.size
    override fun close() = file.close()

    @Synchronized
    override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
        if (position >= getSize()) return -1
        if (size == 0) return 0
        if (position in at until at + index.size) {
            val start = (position - at).toInt()
            val count = minOf(size, index.size - start)
            index.copyInto(buffer, offset, start, start + count)
            return count
        }
        val isBefore = position < at
        file.seek(if (isBefore) position else position - index.size)
        return file.read(buffer, offset, if (isBefore) minOf(size.toLong(), at - position).toInt() else size)
    }

    private class Box(val type: String, val start: Long, val body: Long, val end: Long)
    private class Piece(val start: Long, var end: Long, val time: Long, val duration: Long)

    companion object {
        /** The file with an index, when it is in pieces without one; null for every other file, which the player reads itself. */
        fun open(path: String): FragmentedMovie? {
            val file = runCatching { RandomAccessFile(File(path), "r") }.getOrNull() ?: return null
            val movie = runCatching { index(file) }.getOrNull()
            if (movie == null) file.close()
            return movie
        }

        private fun index(file: RandomAccessFile): FragmentedMovie? {
            val top = boxes(file, 0, file.length(), stopAt = "mdat")
            val moov = top.firstOrNull { it.type == "moov" } ?: return null
            if (top.any { it.type == "sidx" }) return null
            val movie = boxes(file, moov.body, moov.end)
            val extends = movie.firstOrNull { it.type == "mvex" } ?: return null

            // Everything after the header, piece by piece; a last one still being written is left out
            val pieces = mutableListOf<Piece>()
            var track = 0
            var timescale = 0L
            var sampleDuration = 0L
            var position = moov.end
            while (true) {
                val box = box(file, position, file.length()) ?: break
                if (box.type == "moof") {
                    val parts = boxes(file, box.body, box.end).filter { it.type == "traf" }.map { boxes(file, it.body, it.end) }
                    if (track == 0) {
                        track = parts.firstNotNullOf { part -> part.firstOrNull { it.type == "tfhd" } }.let { int(file, it.body + 4) }
                        timescale = timescale(file, movie, track)
                        sampleDuration = boxes(file, extends.body, extends.end)
                            .firstOrNull { it.type == "trex" && int(file, it.body + 4) == track }?.let { unsigned(file, it.body + 12) } ?: 0
                    }
                    val part = parts.firstOrNull { part -> part.any { it.type == "tfhd" && int(file, it.body + 4) == track } }
                    if (part != null) pieces += piece(file, box, part, sampleDuration, pieces.lastOrNull()) ?: return null
                }
                // Whatever follows a piece's header up to the next one is its media
                pieces.lastOrNull()?.end = box.end
                position = box.end
            }
            if (pieces.isEmpty() || timescale <= 0 || pieces.size > 0xFFFF) return null
            return FragmentedMovie(file, pieces[0].start, sidx(track, timescale, pieces))
        }

        /** A piece's time and length; null when it points at its media by its place in the file, which the index moves. */
        private fun piece(file: RandomAccessFile, moof: Box, part: List<Box>, movieDuration: Long, last: Piece?): Piece? {
            val header = part.first { it.type == "tfhd" }
            val flags = int(file, header.body)
            if (flags and 0x1 != 0) return null
            var at = header.body + 8
            if (flags and 0x2 != 0) at += 4
            val each = if (flags and 0x8 != 0) unsigned(file, at) else movieDuration
            val time = part.firstOrNull { it.type == "tfdt" }?.let { box ->
                if (int(file, box.body) ushr 24 == 1) long(file, box.body + 4) else unsigned(file, box.body + 4)
            } ?: last?.let { it.time + it.duration } ?: 0
            var duration = 0L
            for (run in part) {
                if (run.type != "trun") continue
                val runFlags = int(file, run.body)
                val count = int(file, run.body + 4)
                if (runFlags and 0x100 == 0) { duration += each * count; continue }
                val fields = (runFlags and 0xF00).countOneBits()
                val first = run.body + 8 + (if (runFlags and 0x1 != 0) 4 else 0) + (if (runFlags and 0x4 != 0) 4 else 0)
                file.seek(first)
                val samples = ByteArray(count * fields * 4).also(file::readFully)
                val values = ByteBuffer.wrap(samples)
                for (sample in 0 until count) duration += values.getInt(sample * fields * 4).toLong() and 0xFFFFFFFF
            }
            return Piece(moof.start, moof.end, time, duration)
        }

        private fun timescale(file: RandomAccessFile, movie: List<Box>, track: Int): Long {
            for (box in movie) {
                if (box.type != "trak") continue
                val parts = boxes(file, box.body, box.end)
                val header = parts.first { it.type == "tkhd" }
                val isLong = int(file, header.body) ushr 24 == 1
                if (int(file, header.body + if (isLong) 20 else 12) != track) continue
                val media = parts.first { it.type == "mdia" }
                val times = boxes(file, media.body, media.end).first { it.type == "mdhd" }
                return unsigned(file, times.body + if (int(file, times.body) ushr 24 == 1) 20 else 12)
            }
            return 0
        }

        /** The index: a piece's size and length each, starting right after it. */
        private fun sidx(track: Int, timescale: Long, pieces: List<Piece>): ByteArray {
            val data = ByteBuffer.allocate(8 + 4 + 8 + 16 + 4 + pieces.size * 12)
            data.putInt(data.capacity()).put("sidx".toByteArray()).putInt(1 shl 24)
            data.putInt(track).putInt(timescale.toInt()).putLong(pieces[0].time).putLong(0)
            data.putShort(0).putShort(pieces.size.toShort())
            pieces.forEachIndexed { index, piece ->
                // To the next piece's start, so a gap between two keeps the later ones in their place
                val duration = pieces.getOrNull(index + 1)?.let { maxOf(it.time - piece.time, 0) } ?: piece.duration
                data.putInt((piece.end - piece.start).toInt()).putInt(duration.toInt()).putInt(0x90000000.toInt())
            }
            return data.array()
        }

        // MARK: Boxes

        private fun boxes(file: RandomAccessFile, from: Long, to: Long, stopAt: String? = null): List<Box> {
            val found = mutableListOf<Box>()
            var position = from
            while (true) {
                val box = box(file, position, to) ?: return found
                found += box
                if (box.type == stopAt) return found
                position = box.end
            }
        }

        private fun box(file: RandomAccessFile, at: Long, limit: Long): Box? {
            if (at + 8 > limit) return null
            var size = unsigned(file, at)
            val type = ByteArray(4).also(file::readFully).toString(Charsets.ISO_8859_1)
            var header = 8
            if (size == 1L) { size = long(file, at + 8); header = 16 }
            if (size == 0L) size = limit - at
            return if (size < header || at + size > limit) null else Box(type, at, at + header, at + size)
        }

        private fun int(file: RandomAccessFile, at: Long): Int { file.seek(at); return file.readInt() }
        private fun unsigned(file: RandomAccessFile, at: Long): Long = int(file, at).toLong() and 0xFFFFFFFF
        private fun long(file: RandomAccessFile, at: Long): Long { file.seek(at); return file.readLong() }
    }
}
