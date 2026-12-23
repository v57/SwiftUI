package dev.v57.swiftui

import android.graphics.Canvas
import android.view.MotionEvent
import android.view.VelocityTracker
import android.view.ViewConfiguration
import android.widget.EdgeEffect
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.OverScroller
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * A SwiftUI scroll view: children are the content (frames relative to the content origin),
 * scrolled with `scrollTo`; touch dragging, flinging (OverScroller), the platform overscroll
 * effect (stretch) and native scrollbars. The offset is reported to Swift (lazy stacks, scroll
 * geometry) as it changes.
 */
class ScrollNode(host: HostView, id: Int) : NodeView(host, id, KIND_SCROLL) {
    private var horizontal = false
    private var vertical = true
    private var contentWidth = 0
    private var contentHeight = 0
    private var originX = 0
    private var originY = 0
    private var scrollEnabled = true
    private var requestID = 0
    private var appliedAnchor = false

    private val scroller = OverScroller(context)
    private val config = ViewConfiguration.get(context)
    private val touchSlop = config.scaledTouchSlop
    private val minFling = config.scaledMinimumFlingVelocity
    private val maxFling = config.scaledMaximumFlingVelocity
    private var velocity: VelocityTracker? = null
    private var dragging = false
    private var lastX = 0f
    private var lastY = 0f
    private var downX = 0f
    private var downY = 0f
    private val edgeTop = EdgeEffect(context)
    private val edgeBottom = EdgeEffect(context)
    private val edgeLeft = EdgeEffect(context)
    private val edgeRight = EdgeEffect(context)
    private var phase = PHASE_IDLE
    private var snaps = false
    private var dismissesKeyboard = false
    private var settles = false

    init {
        isScrollContainer = true
        scrollBarStyle = SCROLLBARS_INSIDE_OVERLAY
        isVerticalScrollBarEnabled = true
        isHorizontalScrollBarEnabled = false
        // The viewport clips through the outline: clipChildren would clip every child to its own
        // bounds (Android's semantics), cutting off content drawn outside a child's frame.
        clipChildren = false
        outlineProvider = android.view.ViewOutlineProvider.BOUNDS
        clipToOutline = true
        setWillNotDraw(false)
        overScrollMode = OVER_SCROLL_IF_CONTENT_SCROLLS
    }

    override fun applyContent(r: Reader) {
        val d = host.density
        val axes = r.u8()
        horizontal = axes and 1 != 0
        vertical = axes and 2 != 0
        contentWidth = (r.f32() * d).roundToInt(); contentHeight = (r.f32() * d).roundToInt()
        originX = (r.f32() * d).roundToInt(); originY = (r.f32() * d).roundToInt()
        isVerticalScrollBarEnabled = r.bool() && vertical
        isHorizontalScrollBarEnabled = r.bool() && horizontal
        scrollEnabled = r.bool()
        clipToOutline = r.bool()
        val request = r.i32()
        val hasRequest = r.bool()
        val requestX = r.f32(); val requestY = r.f32()
        val hasAnchor = r.bool()
        val anchorX = r.f32(); val anchorY = r.f32()
        r.u8(); r.u8() // bounce behaviors: Android overscroll follows the content size
        val behavior = r.u8()
        snaps = behavior and 1 != 0
        dismissesKeyboard = behavior and 2 != 0
        if (request != requestID && hasRequest) {
            requestID = request
            scroller.forceFinished(true)
            val x = (requestX * d).roundToInt(); val y = (requestY * d).roundToInt()
            scrollToClamped(x, y)
            // Swift takes a request as done: the content that got shorter since cut it short, and a lazy stack left its
            // first rows out as scrolled past.
            if (scrollX != x || scrollY != y) host.scrolled(this)
        } else if (!appliedAnchor && hasAnchor && width > 0 && height > 0 && documentWidth > 0 && documentHeight > 0) {
            appliedAnchor = true
            scrollToClamped((maxX * anchorX).roundToInt(), (maxY * anchorY).roundToInt())
        } else {
            // The content may have shrunk.
            scrollToClamped(scrollX, scrollY)
        }
        awakenScrollBars()
    }

    private val documentWidth get() = max(contentWidth + originX, if (horizontal) 0 else width)
    private val documentHeight get() = max(contentHeight + originY, if (vertical) 0 else height)
    private val maxX get() = if (horizontal) max(0, documentWidth - width) else 0
    private val maxY get() = if (vertical) max(0, documentHeight - height) else 0

    private fun scrollToClamped(x: Int, y: Int) = scrollTo(x.coerceIn(0, maxX), y.coerceIn(0, maxY))

    /** A drag held near an edge; whether there was further to go. */
    fun scrollForDrag(dx: Int, dy: Int): Boolean {
        val x = scrollX; val y = scrollY
        if (scrollEnabled) scrollToClamped(x + dx, y + dy)
        return scrollX != x || scrollY != y
    }

    // A screen reader turns the page.
    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
        super.onInitializeAccessibilityNodeInfo(info)
        if (!scrollEnabled || maxX == 0 && maxY == 0) return
        info.isScrollable = true
        info.className = if (maxY > 0) "android.widget.ScrollView" else "android.widget.HorizontalScrollView"
        if (scrollY < maxY || scrollX < maxX) info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_FORWARD)
        if (scrollY > 0 || scrollX > 0) info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_BACKWARD)
    }

    override fun performAccessibilityAction(action: Int, arguments: android.os.Bundle?): Boolean {
        val page = when (action) {
            AccessibilityNodeInfo.ACTION_SCROLL_FORWARD -> 1
            AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD -> -1
            else -> return super.performAccessibilityAction(action, arguments)
        }
        return if (maxY > 0) scrollForDrag(0, page * height * 9 / 10) else scrollForDrag(page * width * 9 / 10, 0)
    }

    override fun onScrollChanged(l: Int, t: Int, oldl: Int, oldt: Int) {
        super.onScrollChanged(l, t, oldl, oldt)
        host.scrolled(this)
    }

    private fun setPhase(value: Int) {
        // A touch that becomes a scroll no longer hovers what's under it.
        if (value == PHASE_INTERACTING) { host.endHover(); dismissKeyboard() }
        if (value == phase) return
        phase = value
        host.event(nodeId, Events.SCROLL_PHASE, value.toDouble())
    }

    // Scrollbars
    override fun computeVerticalScrollRange() = max(documentHeight, height)
    override fun computeVerticalScrollOffset() = scrollY
    override fun computeVerticalScrollExtent() = height
    override fun computeHorizontalScrollRange() = max(documentWidth, width)
    override fun computeHorizontalScrollOffset() = scrollX
    override fun computeHorizontalScrollExtent() = width

    private fun canScroll() = scrollEnabled && (maxX > 0 || maxY > 0 || overScrollMode == OVER_SCROLL_ALWAYS)

    override fun onInterceptTouchEvent(event: MotionEvent): Boolean {
        if (!scrollEnabled) return false
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                lastX = event.x; lastY = event.y; downX = event.x; downY = event.y
                dragging = !scroller.isFinished
                if (dragging) {
                    scroller.forceFinished(true)
                    parent?.requestDisallowInterceptTouchEvent(true)
                    setPhase(PHASE_INTERACTING)
                }
                velocity?.clear()
                trackVelocity(event)
            }
            MotionEvent.ACTION_MOVE -> {
                trackVelocity(event)
                val dx = abs(event.x - downX)
                val dy = abs(event.y - downY)
                if (!dragging && ((vertical && maxY > 0 && dy > touchSlop && dy > dx) || (horizontal && maxX > 0 && dx > touchSlop && dx > dy))) {
                    dragging = true
                    lastX = event.x; lastY = event.y
                    parent?.requestDisallowInterceptTouchEvent(true)
                    setPhase(PHASE_INTERACTING)
                }
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> if (dragging) endDrag(event.actionMasked == MotionEvent.ACTION_UP)
        }
        return dragging
    }

    private fun trackVelocity(event: MotionEvent) {
        val tracker = velocity ?: VelocityTracker.obtain().also { velocity = it }
        tracker.addMovement(event)
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (!canScroll()) return false
        trackVelocity(event)
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                lastX = event.x; lastY = event.y; downX = event.x; downY = event.y
                if (!scroller.isFinished) scroller.forceFinished(true)
                return true
            }
            MotionEvent.ACTION_MOVE -> {
                if (!dragging) {
                    val dx = abs(event.x - downX); val dy = abs(event.y - downY)
                    if (dx > touchSlop || dy > touchSlop) {
                        dragging = true
                        parent?.requestDisallowInterceptTouchEvent(true)
                        setPhase(PHASE_INTERACTING)
                    }
                }
                if (dragging) {
                    val dx = if (horizontal) (lastX - event.x).roundToInt() else 0
                    val dy = if (vertical) (lastY - event.y).roundToInt() else 0
                    lastX = event.x; lastY = event.y
                    dragBy(dx, dy, event)
                }
            }
            MotionEvent.ACTION_UP -> if (dragging) endDrag(true) else tapAround(event)
            MotionEvent.ACTION_CANCEL -> if (dragging) endDrag(false)
        }
        return true
    }

    /**
     * A tap no content took goes to the gesture around the scroll view, as in SwiftUI (a tap on a terminal's text raises
     * its keyboard): the touch was this view's from the start, in case it became a scroll.
     */
    private fun tapAround(event: MotionEvent) {
        val point = floatArrayOf(event.x, event.y)
        var child: android.view.View = this
        while (true) {
            val parent = child.parent as? android.view.ViewGroup ?: return
            if (!child.matrix.isIdentity) child.matrix.mapPoints(point)
            point[0] += child.left - parent.scrollX; point[1] += child.top - parent.scrollY
            if (parent is EffectNode && parent.takesTaps) {
                for (action in intArrayOf(MotionEvent.ACTION_DOWN, MotionEvent.ACTION_UP)) {
                    val copy = MotionEvent.obtain(event.downTime, event.eventTime, action, point[0], point[1], event.metaState)
                    parent.onTouchEvent(copy)
                    copy.recycle()
                }
                return
            }
            child = parent
        }
    }

    /** Scrolls a text field that took the keyboard, or its caret, into view (`View.requestRectangleOnScreen`). */
    override fun requestChildRectangleOnScreen(child: android.view.View, rectangle: android.graphics.Rect, immediate: Boolean): Boolean {
        val margin = (REVEAL_MARGIN * host.density).roundToInt()
        fun shift(start: Int, end: Int, scroll: Int, extent: Int) = when {
            start - margin < scroll || end - start + 2 * margin > extent -> start - margin - scroll
            end + margin > scroll + extent -> end + margin - scroll - extent
            else -> 0
        }
        val left = rectangle.left + child.left - child.scrollX
        val top = rectangle.top + child.top - child.scrollY
        val x = scrollX; val y = scrollY
        scrollToClamped(
            if (horizontal) x + shift(left, left + rectangle.width(), x, width) else x,
            if (vertical) y + shift(top, top + rectangle.height(), y, height) else y)
        return x != scrollX || y != scrollY
    }

    private fun dragBy(dx: Int, dy: Int, event: MotionEvent) {
        var x = scrollX + dx
        var y = scrollY + dy
        // Pulling past an edge stretches it (consumed by the edge effect first when releasing).
        if (vertical) {
            if (y < 0) { edgeTop.onPullDistance(-y.toFloat() / height, event.x / width); y = 0 }
            else if (y > maxY) { edgeBottom.onPullDistance((y - maxY).toFloat() / height, 1 - event.x / width); y = maxY }
        }
        if (horizontal) {
            if (x < 0) { edgeLeft.onPullDistance(-x.toFloat() / width, 1 - event.y / height); x = 0 }
            else if (x > maxX) { edgeRight.onPullDistance((x - maxX).toFloat() / width, event.y / height); x = maxX }
        }
        scrollTo(x, y)
        awakenScrollBars()
        postInvalidateOnAnimation()
    }

    private fun endDrag(fling: Boolean) {
        dragging = false
        edgeTop.onRelease(); edgeBottom.onRelease(); edgeLeft.onRelease(); edgeRight.onRelease()
        val tracker = velocity
        var flung = false
        if (fling && tracker != null) {
            tracker.computeCurrentVelocity(1000, maxFling.toFloat())
            val vx = if (horizontal) -tracker.xVelocity.toInt() else 0
            val vy = if (vertical) -tracker.yVelocity.toInt() else 0
            if (abs(vx) > minFling || abs(vy) > minFling) {
                scroller.fling(scrollX, scrollY, vx, vy, 0, maxX, 0, maxY, 0, 0)
                flung = true
                setPhase(PHASE_DECELERATING)
                postInvalidateOnAnimation()
            }
        }
        velocity?.recycle()
        velocity = null
        if (snaps) {
            val x = if (flung) scroller.finalX else scrollX
            val y = if (flung) scroller.finalY else scrollY
            settles = false
            host.event(nodeId, Events.SCROLL_REST, x / host.density.toDouble(), y / host.density.toDouble())
            if (settles) return
        }
        if (!flung) setPhase(PHASE_IDLE)
    }

    /** Glides to where Swift lets the scroll view rest (`scrollTargetBehavior`), in dp. */
    fun settle(x: Float, y: Float) {
        val toX = (x * host.density).roundToInt().coerceIn(0, maxX)
        val toY = (y * host.density).roundToInt().coerceIn(0, maxY)
        if (toX == scrollX && toY == scrollY) return
        settles = true
        scroller.forceFinished(true)
        scroller.startScroll(scrollX, scrollY, toX - scrollX, toY - scrollY, SETTLE_MILLISECONDS)
        setPhase(PHASE_DECELERATING)
        postInvalidateOnAnimation()
    }

    /** A drag puts the keyboard away with the field's focus, as `scrollDismissesKeyboard` asks. */
    private fun dismissKeyboard() {
        if (!dismissesKeyboard) return
        val field = host.findFocus() as? android.widget.EditText ?: return
        // A long text scrolls under its own keyboard.
        if (generateSequence(field.parent) { it.parent }.any { it === this } && field.isInputMethodTarget && field.lineCount > 1) return
        field.clearFocus()
        context.getSystemService(android.view.inputmethod.InputMethodManager::class.java).hideSoftInputFromWindow(field.windowToken, 0)
    }

    override fun computeScroll() {
        if (scroller.computeScrollOffset()) {
            val x = scroller.currX; val y = scroller.currY
            if (x != scrollX || y != scrollY) scrollToClamped(x, y)
            if (scroller.isOverScrolled || (x <= 0 || x >= maxX) && (y <= 0 || y >= maxY) && scroller.isFinished) {
                // Hitting an edge mid-fling: absorb the remaining velocity into the edge effect.
                val v = scroller.currVelocity.toInt()
                if (vertical && y <= 0 && v > 0) edgeTop.onAbsorb(v)
                if (vertical && y >= maxY && maxY > 0 && v > 0) edgeBottom.onAbsorb(v)
            }
            postInvalidateOnAnimation()
        } else if (phase == PHASE_DECELERATING) {
            setPhase(PHASE_IDLE)
        }
    }

    override fun draw(canvas: Canvas) {
        super.draw(canvas)
        var invalidate = false
        fun drawEdge(edge: EdgeEffect, rotation: Float, tx: Float, ty: Float, w: Int, h: Int) {
            if (edge.isFinished) return
            val save = canvas.save()
            canvas.translate(tx, ty)
            canvas.rotate(rotation)
            edge.setSize(w, h)
            if (edge.draw(canvas)) invalidate = true
            canvas.restoreToCount(save)
        }
        drawEdge(edgeTop, 0f, scrollX.toFloat(), scrollY.toFloat(), width, height)
        drawEdge(edgeBottom, 180f, (scrollX + width).toFloat(), (scrollY + height).toFloat(), width, height)
        drawEdge(edgeLeft, 270f, scrollX.toFloat(), (scrollY + height).toFloat(), height, width)
        drawEdge(edgeRight, 90f, (scrollX + width).toFloat(), scrollY.toFloat(), height, width)
        if (invalidate) postInvalidateOnAnimation()
    }

    override fun frameSizeChanged() {
        post { scrollToClamped(scrollX, scrollY) }
    }

    companion object {
        const val PHASE_IDLE = 0
        const val PHASE_INTERACTING = 2
        const val PHASE_DECELERATING = 3
        const val SETTLE_MILLISECONDS = 300
        /** Space kept around a field scrolled into view, in points. */
        const val REVEAL_MARGIN = 16f
    }
}
