package com.carriez.flutter_hbb

import android.os.Build
import android.os.SystemClock
import android.view.InputDevice
import android.view.MotionEvent
import kotlin.math.abs
import kotlin.math.min

/**
 * Makes keyboard-cover trackpads (seen on Huawei MatePad / HarmonyOS) usable for remote control.
 *
 * Those trackpads report SOURCE_MOUSE but TOOL_TYPE_FINGER:
 *  - pointer movement arrives as HOVER_MOVE with tool FINGER (absolute x/y, no relative axes);
 *  - two-finger scrolling arrives as a DOWN/MOVE/UP touch stream with tool FINGER, no buttons
 *    and no gesture classification;
 *  - a light tap arrives as the same kind of short finger stream;
 *  - physical clicks already arrive with tool MOUSE.
 * Flutter maps TOOL_TYPE_FINGER to PointerDeviceKind.touch, and RustDesk ignores touch-kind
 * hovers, so the remote cursor never moves. This class
 *  - relabels FINGER as MOUSE on those events, so Flutter sees a mouse;
 *  - turns button-less finger streams into ACTION_SCROLL wheel steps;
 *  - turns a short button-less tap into a click (1 finger = left, 2 fingers = right).
 * Touchscreen events, real mouse events (tool MOUSE) and touchpad gestures the platform has
 * already classified (Android 13+ CLASSIFICATION_TWO_FINGER_SWIPE / PINCH / ...) are passed
 * through untouched.
 */
class TrackpadFix(density: Float, private val note: (String) -> Unit) {
    companion object {
        // Finger travel (dp) per wheel step. RustDesk sends one wheel notch per scroll event.
        private const val SCROLL_STEP_DP = 16f
        // At most this many wheel steps per input event (guards against huge jumps after a stall).
        private const val MAX_STEPS_PER_EVENT = 5
        // true: fingers down = content down (Android/macOS "natural" scrolling).
        private const val NATURAL_SCROLL = true
        // A finger stream shorter and smaller than this is a tap: 1 finger = left, 2 = right click.
        private const val TAP_MAX_MS = 300L
        private const val TAP_MAX_TRAVEL_DP = 8f
        private const val NO_DEVICE = Int.MIN_VALUE
    }

    private val scrollStepPx = SCROLL_STEP_DP * density
    private val tapMaxTravelPx = TAP_MAX_TRAVEL_DP * density

    private enum class Mode { NONE, SCROLL, RELABEL }
    private enum class Axis { NONE, V, H }

    private var mode = Mode.NONE
    private var streamDevice = NO_DEVICE
    private var axis = Axis.NONE
    private var lastFocusX = 0f
    private var lastFocusY = 0f
    private var accX = 0f
    private var accY = 0f
    private var startFocusX = 0f
    private var startFocusY = 0f
    private var maxTravel = 0f
    private var maxPointers = 0
    private var scrolled = false
    private var lastHoverX = Float.NaN
    private var lastHoverY = Float.NaN

    private fun isPointerSource(ev: MotionEvent): Boolean {
        val src = ev.source
        return (src and InputDevice.SOURCE_MOUSE) == InputDevice.SOURCE_MOUSE &&
            (src and InputDevice.SOURCE_TOUCHSCREEN) != InputDevice.SOURCE_TOUCHSCREEN
    }

    private fun isUnclassified(ev: MotionEvent): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.Q ||
            ev.classification == MotionEvent.CLASSIFICATION_NONE

    private fun isTrackpadFinger(ev: MotionEvent): Boolean {
        if (!isPointerSource(ev) || !isUnclassified(ev)) return false
        for (i in 0 until ev.pointerCount) {
            if (ev.getToolType(i) == MotionEvent.TOOL_TYPE_FINGER) return true
        }
        return false
    }

    /** Remember where the pointer is, so synthesized clicks and scrolls land there. */
    private fun trackPointer(ev: MotionEvent) {
        if (isPointerSource(ev) && ev.actionMasked != MotionEvent.ACTION_HOVER_EXIT) {
            lastHoverX = ev.x
            lastHoverY = ev.y
        }
    }

    /** Generic motion (hover). Returns null when the event should be passed on unchanged. */
    fun handleGeneric(ev: MotionEvent, passOn: (MotionEvent) -> Boolean): Boolean? {
        trackPointer(ev)
        if (!isTrackpadFinger(ev)) return null
        return dispatchRelabelled(ev, passOn)
    }

    /**
     * Touch stream. Returns null when the event should be passed on unchanged.
     * [passTouch] dispatches a touch event; [passGeneric] dispatches a generic (scroll) event.
     */
    fun handleTouch(
        ev: MotionEvent,
        passTouch: (MotionEvent) -> Boolean,
        passGeneric: (MotionEvent) -> Boolean
    ): Boolean? {
        val action = ev.actionMasked
        if (action == MotionEvent.ACTION_DOWN) {
            if (mode != Mode.NONE && ev.deviceId != streamDevice) {
                // Another device (e.g. the touchscreen) starts while a trackpad stream is active:
                // leave the trackpad state alone.
                return null
            }
            mode = when {
                !isTrackpadFinger(ev) -> Mode.NONE
                ev.buttonState == 0 -> Mode.SCROLL
                else -> Mode.RELABEL
            }
            streamDevice = if (mode == Mode.NONE) NO_DEVICE else ev.deviceId
            if (mode == Mode.SCROLL) {
                resetFocus(ev)
                accX = 0f
                accY = 0f
                axis = Axis.NONE
                startFocusX = lastFocusX
                startFocusY = lastFocusY
                maxTravel = 0f
                maxPointers = 1
                scrolled = false
            }
        } else if (mode != Mode.NONE && ev.deviceId != streamDevice) {
            return null
        }
        val current = mode
        if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL) {
            mode = Mode.NONE
            streamDevice = NO_DEVICE
        }
        return when (current) {
            Mode.SCROLL -> {
                handleScroll(ev, passGeneric)
                if (action == MotionEvent.ACTION_UP && isTap(ev)) {
                    sendClick(ev, if (maxPointers >= 2) MotionEvent.BUTTON_SECONDARY else MotionEvent.BUTTON_PRIMARY, passTouch)
                }
                true
            }
            Mode.RELABEL -> {
                trackPointer(ev)
                dispatchRelabelled(ev, passTouch)
            }
            Mode.NONE -> {
                trackPointer(ev)
                // A trackpad finger event whose DOWN we did not see (e.g. the stream started
                // before this activity got focus): drop it instead of handing Flutter an
                // orphan MOVE/UP.
                if (isTrackpadFinger(ev)) true else null
            }
        }
    }

    private fun handleScroll(ev: MotionEvent, passGeneric: (MotionEvent) -> Boolean) {
        when (ev.actionMasked) {
            MotionEvent.ACTION_POINTER_DOWN, MotionEvent.ACTION_POINTER_UP -> {
                if (ev.pointerCount > maxPointers) maxPointers = ev.pointerCount
                // Finger count changes move the average point; don't count that as scrolling.
                val oldX = lastFocusX
                val oldY = lastFocusY
                resetFocus(ev, skipIndex = if (ev.actionMasked == MotionEvent.ACTION_POINTER_UP) ev.actionIndex else -1)
                // Shift the tap reference too, so the jump doesn't count as travel.
                startFocusX += lastFocusX - oldX
                startFocusY += lastFocusY - oldY
            }
            MotionEvent.ACTION_MOVE -> {
                val (fx, fy) = focus(ev, -1)
                accX += fx - lastFocusX
                accY += fy - lastFocusY
                lastFocusX = fx
                lastFocusY = fy
                val travel = abs(fx - startFocusX) + abs(fy - startFocusY)
                if (travel > maxTravel) maxTravel = travel
                // Lock the stream to the axis that first reaches a full step, so sideways drift
                // during a vertical scroll doesn't send horizontal wheel steps (and vice versa).
                if (axis == Axis.NONE) {
                    if (abs(accY) >= scrollStepPx && abs(accY) >= abs(accX)) axis = Axis.V
                    else if (abs(accX) >= scrollStepPx) axis = Axis.H
                }
                val sign = if (NATURAL_SCROLL) 1f else -1f
                when (axis) {
                    Axis.V -> {
                        accX = 0f
                        val steps = takeSteps(accY)
                        accY -= steps * scrollStepPx
                        repeat(min(abs(steps), MAX_STEPS_PER_EVENT)) {
                            sendScroll(ev, 0f, sign * if (steps > 0) 1f else -1f, passGeneric)
                        }
                    }
                    Axis.H -> {
                        accY = 0f
                        val steps = takeSteps(accX)
                        accX -= steps * scrollStepPx
                        // AXIS_HSCROLL positive = scroll right; natural: fingers right = content right.
                        repeat(min(abs(steps), MAX_STEPS_PER_EVENT)) {
                            sendScroll(ev, -sign * if (steps > 0) 1f else -1f, 0f, passGeneric)
                        }
                    }
                    Axis.NONE -> {}
                }
            }
        }
    }

    /** Whole wheel steps contained in [acc], with sign. */
    private fun takeSteps(acc: Float): Int = (acc / scrollStepPx).toInt()

    private fun isTap(ev: MotionEvent): Boolean =
        !scrolled && maxTravel <= tapMaxTravelPx && ev.eventTime - ev.downTime <= TAP_MAX_MS

    private fun sendClick(src: MotionEvent, button: Int, passTouch: (MotionEvent) -> Boolean) {
        val x = if (lastHoverX.isNaN()) src.x else lastHoverX
        val y = if (lastHoverY.isNaN()) src.y else lastHoverY
        note("trackpad tap -> ${if (button == MotionEvent.BUTTON_SECONDARY) "right" else "left"} click")
        val down = SystemClock.uptimeMillis()
        for ((action, buttons) in listOf(MotionEvent.ACTION_DOWN to button, MotionEvent.ACTION_UP to 0)) {
            val props = arrayOf(MotionEvent.PointerProperties().apply {
                id = 0
                toolType = MotionEvent.TOOL_TYPE_MOUSE
            })
            val coords = arrayOf(MotionEvent.PointerCoords().apply {
                this.x = x
                this.y = y
                pressure = if (action == MotionEvent.ACTION_DOWN) 1f else 0f
            })
            val e = MotionEvent.obtain(
                down, SystemClock.uptimeMillis(), action, 1, props, coords,
                src.metaState, buttons, 1f, 1f, src.deviceId, 0, InputDevice.SOURCE_MOUSE, 0
            )
            try {
                passTouch(e)
            } finally {
                e.recycle()
            }
        }
    }

    private fun sendScroll(src: MotionEvent, h: Float, v: Float, passGeneric: (MotionEvent) -> Boolean) {
        val props = arrayOf(MotionEvent.PointerProperties().apply {
            id = 0
            toolType = MotionEvent.TOOL_TYPE_MOUSE
        })
        val x = if (lastHoverX.isNaN()) src.x else lastHoverX
        val y = if (lastHoverY.isNaN()) src.y else lastHoverY
        val coords = arrayOf(MotionEvent.PointerCoords().apply {
            this.x = x
            this.y = y
            setAxisValue(MotionEvent.AXIS_VSCROLL, v)
            setAxisValue(MotionEvent.AXIS_HSCROLL, h)
        })
        val now = SystemClock.uptimeMillis()
        val scroll = MotionEvent.obtain(
            now, now, MotionEvent.ACTION_SCROLL, 1, props, coords,
            src.metaState, 0, 1f, 1f, src.deviceId, 0, InputDevice.SOURCE_MOUSE, 0
        )
        scrolled = true
        note("trackpad scroll h=${h.toInt()} v=${v.toInt()}")
        try {
            passGeneric(scroll)
        } finally {
            scroll.recycle()
        }
    }

    private fun dispatchRelabelled(ev: MotionEvent, pass: (MotionEvent) -> Boolean): Boolean {
        val n = ev.pointerCount
        val props = Array(n) { i ->
            MotionEvent.PointerProperties().also {
                ev.getPointerProperties(i, it)
                if (it.toolType == MotionEvent.TOOL_TYPE_FINGER) it.toolType = MotionEvent.TOOL_TYPE_MOUSE
            }
        }
        val coords = Array(n) { i -> MotionEvent.PointerCoords().also { ev.getPointerCoords(i, it) } }
        val copy = MotionEvent.obtain(
            ev.downTime, ev.eventTime, ev.action, n, props, coords,
            ev.metaState, ev.buttonState, ev.xPrecision, ev.yPrecision,
            ev.deviceId, ev.edgeFlags, ev.source, ev.flags
        )
        return try {
            pass(copy)
        } finally {
            copy.recycle()
        }
    }

    private fun resetFocus(ev: MotionEvent, skipIndex: Int = -1) {
        val (fx, fy) = focus(ev, skipIndex)
        lastFocusX = fx
        lastFocusY = fy
    }

    private fun focus(ev: MotionEvent, skipIndex: Int): Pair<Float, Float> {
        var sx = 0f
        var sy = 0f
        var c = 0
        for (i in 0 until ev.pointerCount) {
            if (i == skipIndex) continue
            sx += ev.getX(i)
            sy += ev.getY(i)
            c++
        }
        return if (c == 0) Pair(ev.x, ev.y) else Pair(sx / c, sy / c)
    }
}
