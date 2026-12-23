package dev.v57.swiftui

import android.app.Activity
import android.content.ClipData
import android.content.ClipDescription
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Point
import android.net.Uri
import android.view.DragEvent
import android.view.View
import android.view.ViewGroup
import java.io.File
import kotlin.concurrent.thread

/**
 * Drags with the system's drag and drop: within the app, to other apps (its files, links and text) and from them. The
 * drop targets under the finger go to SwiftUI, which knows what each takes (AndroidDrag.swift).
 */
internal class DragAndDrop(private val host: HostView) {
    /** A drag this window started. */
    private var isOwn = false
    private var x = 0f
    private var y = 0f

    /** Starts dragging `node`'s picture. `items`: what other apps can take. Null when it couldn't. */
    fun start(node: EffectNode, items: List<String>): String? {
        val data = items.mapNotNull(::clip).firstOrNull()
        var flags = 0
        if (data != null) flags = View.DRAG_FLAG_GLOBAL or View.DRAG_FLAG_GLOBAL_URI_READ
        val started = runCatching {
            node.startDragAndDrop(data ?: ClipData.newPlainText("", ""), Lifted(node, node.dragPoint), this, flags)
        }.getOrDefault(false)
        isOwn = started
        return if (started) "1" else null
    }

    private fun clip(item: String): ClipData? = when {
        item.startsWith("text:") || item.startsWith("url:") -> ClipData.newPlainText("", Uri.decode(item.substringAfter(':')))
        else -> Uri.parse(item).path?.let(::File)?.takeIf { it.isFile }?.let { file ->
            ClipData.newUri(host.context.contentResolver, file.name, SharedFiles.uri(host.context, file))
        }
    }

    /** The view on a card, as it is on the window. */
    private class Lifted(private val node: EffectNode, private val touch: FloatArray) : View.DragShadowBuilder(node) {
        override fun onProvideShadowMetrics(size: Point, touchPoint: Point) {
            size.set(maxOf(node.width, 1), maxOf(node.height, 1))
            touchPoint.set(touch[0].toInt().coerceIn(0, size.x), touch[1].toInt().coerceIn(0, size.y))
        }

        override fun onDrawShadow(canvas: Canvas) {
            val ground = Paint(Paint.ANTI_ALIAS_FLAG)
            ground.color = (node.rootView.background as? android.graphics.drawable.ColorDrawable)?.color ?: 0
            val radius = 10 * node.resources.displayMetrics.density
            if (ground.alpha > 0) canvas.drawRoundRect(0f, 0f, node.width.toFloat(), node.height.toFloat(), radius, radius, ground)
            node.draw(canvas)
        }
    }

    fun event(event: DragEvent): Boolean {
        when (event.action) {
            DragEvent.ACTION_DRAG_STARTED -> {
                isOwn = event.localState != null
                if (!isOwn) {
                    val description: ClipDescription = event.clipDescription ?: return false
                    val types = (0 until description.mimeTypeCount).map(description::getMimeType)
                    host.event(-1, Events.DRAG_ENTERED, text = types.joinToString("\n"))
                }
            }
            DragEvent.ACTION_DRAG_LOCATION -> {
                x = event.x; y = event.y
                move()
                host.removeCallbacks(scroll)
                host.postOnAnimation(scroll)
            }
            DragEvent.ACTION_DRAG_EXITED -> {
                host.removeCallbacks(scroll)
                host.event(-1, Events.DRAG_MOVED, text = "")
            }
            DragEvent.ACTION_DROP -> {
                host.removeCallbacks(scroll)
                x = event.x; y = event.y
                val targets = targets()
                if (isOwn) {
                    host.event(-1, Events.DROPPED, text = targets)
                } else {
                    receive(event, targets)
                }
                return targets.isNotEmpty()
            }
            DragEvent.ACTION_DRAG_ENDED -> {
                host.removeCallbacks(scroll)
                host.event(-1, Events.DRAG_ENDED, if (event.result) 1.0 else 0.0)
                isOwn = false
            }
        }
        return true
    }

    private fun move() = host.event(-1, Events.DRAG_MOVED, text = targets())

    // MARK: Dropped by another app

    private fun receive(event: DragEvent, targets: String) {
        val clip = event.clipData ?: return
        val context = host.context.applicationContext
        val items = (0 until clip.itemCount).map(clip::getItemAt)
        val texts = items.filter { it.uri?.scheme != "content" }
            .mapNotNull { it.coerceToText(context)?.toString() }.filter { it.isNotEmpty() }.map { "text:" + Uri.encode(it) }
        val documents = items.mapNotNull { it.uri }.filter { it.scheme == "content" }
        if (documents.isEmpty()) return host.event(-1, Events.DROPPED, text = (listOf(targets) + texts).joinToString("\n"))
        val permission = (host.context as? Activity)?.requestDragAndDropPermissions(event)
        thread(name = "SwiftUI drop") {
            val files = documents.mapNotNull { uri ->
                runCatching {
                    context.contentResolver.openInputStream(uri)!!.use { Documents.copy(context, it, Documents.name(context, uri), null) }
                }.onFailure { Documents.failed("open", uri, it) }.getOrNull()
            }
            host.post {
                permission?.release()
                // The drag has ended for the window by now: its items come with the drop.
                host.event(-1, Events.DROPPED, text = (listOf(targets) + files.map { Uri.fromFile(it).toString() } + texts).joinToString("\n"))
            }
        }
    }

    // MARK: What is under the finger

    /** "node,x,y;…": the drop targets there, innermost first. */
    private fun targets(): String {
        val found = ArrayList<String>()
        visit(host, floatArrayOf(x, y)) { node, point ->
            if (node is EffectNode && node.takesDrops) found += "${node.nodeId},${point[0] / host.density},${point[1] / host.density}"
        }
        return found.joinToString(";")
    }

    /** Calls `body` with the nodes containing `point`, topmost and innermost first. */
    private fun visit(view: ViewGroup, point: FloatArray, body: (NodeView, FloatArray) -> Unit) {
        for (i in view.childCount - 1 downTo 0) {
            val child = view.getChildAt(i) as? NodeView ?: continue
            if (child.visibility != View.VISIBLE || child.alpha == 0f) continue
            val local = floatArrayOf(point[0] + view.scrollX - child.left, point[1] + view.scrollY - child.top)
            if (!child.matrix.isIdentity) {
                val inverse = android.graphics.Matrix()
                if (child.matrix.invert(inverse)) inverse.mapPoints(local)
            }
            val inside = local[0] >= 0 && local[1] >= 0 && local[0] < child.width && local[1] < child.height
            // Content can extend past a node's frame, but not out of a scroll view.
            if (inside || child !is ScrollNode) visit(child, local, body)
            if (inside) body(child, local)
        }
    }

    /** Near a scroll view's edge the drag scrolls it, for as long as it stays there. */
    private val scroll = object : Runnable {
        override fun run() {
            val edge = 44 * host.density
            var moved = false
            visit(host, floatArrayOf(x, y)) { node, point ->
                if (moved || node !is ScrollNode) return@visit
                fun step(at: Float, length: Int): Int = when {
                    length < edge * 3 -> 0
                    at < edge -> -((1 - at / edge) * 8 * host.density).toInt()
                    at > length - edge -> ((1 - (length - at) / edge) * 8 * host.density).toInt()
                    else -> 0
                }
                moved = node.scrollForDrag(step(point[0], node.width), step(point[1], node.height))
            }
            if (!moved) return
            move()
            host.postOnAnimation(this)
        }
    }
}
