package com.carriez.flutter_hbb

import android.os.Build
import android.view.InputDevice
import android.view.MotionEvent

/**
 * Rewrites trackpad MotionEvents before they reach Flutter.
 *
 * Flutter must see the events so its hit testing, overlays and gesture
 * recognizers decide whether a gesture belongs to local UI or the remote
 * canvas. The Android Activity only identifies the input and changes the
 * event kind where Flutter needs a different one.
 */
internal class TouchpadEvents {
    companion object {
        private const val PAN_POINTER_ID = 30
        private const val CANDIDATE_POINTER_ID = 31
        private const val PAD_POINTER_ID = 29
    }

    private var panActive = false
    private var panDeviceId = 0
    private var panDown: MotionEvent? = null

    private var candidateActive = false
    private var candidateDeviceId = 0
    private var candidateDown: MotionEvent? = null

    fun dispatchGeneric(
        event: MotionEvent,
        dispatch: (MotionEvent) -> Boolean
    ): Boolean? {
        if (panActive || candidateActive) return null
        if (event.actionMasked != MotionEvent.ACTION_HOVER_MOVE ||
            event.source != InputDevice.SOURCE_MOUSE ||
            event.buttonState != 0 ||
            event.pointerCount != 1 ||
            event.getToolType(0) != MotionEvent.TOOL_TYPE_FINGER ||
            classification(event) != MotionEvent.CLASSIFICATION_NONE
        ) return null

        val hover = rewrite(event, MotionEvent.TOOL_TYPE_MOUSE, event.getPointerId(0))
        return try {
            dispatch(hover)
        } finally {
            hover.recycle()
        }
    }

    fun dispatchTouch(
        event: MotionEvent,
        dispatch: (MotionEvent) -> Boolean
    ): Boolean? {
        val action = event.actionMasked

        if (panActive) {
            if (event.deviceId == panDeviceId && event.pointerCount == 1 && event.buttonState == 0 &&
                action != MotionEvent.ACTION_DOWN
            ) {
                val normalized = rewrite(
                    event, MotionEvent.TOOL_TYPE_MOUSE, PAN_POINTER_ID
                )
                try {
                    val handled = dispatch(normalized)
                    if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL) {
                        endPan()
                    }
                    return handled
                } finally {
                    normalized.recycle()
                }
            }
            cancelPan(dispatch, event.eventTime)
        }

        if (candidateActive) {
            if (event.deviceId == candidateDeviceId && event.pointerCount == 1) {
                if (action == MotionEvent.ACTION_DOWN) {
                    cancelCandidate(dispatch, event.eventTime)
                } else if (action == MotionEvent.ACTION_CANCEL) {
                    val normalized = rewrite(
                        event, MotionEvent.TOOL_TYPE_UNKNOWN, CANDIDATE_POINTER_ID
                    )
                    try {
                        val handled = dispatch(normalized)
                        endCandidate()
                        return handled
                    } finally {
                        normalized.recycle()
                    }
                } else if (event.buttonState != 0) {
                    val down = candidateDown
                    if (down != null) {
                        val cancel = rewrite(down, MotionEvent.TOOL_TYPE_UNKNOWN,
                            CANDIDATE_POINTER_ID, MotionEvent.ACTION_CANCEL, event.eventTime)
                        try {
                            dispatch(cancel)
                        } finally {
                            cancel.recycle()
                        }
                        val replay = rewrite(
                            down, MotionEvent.TOOL_TYPE_FINGER, PAD_POINTER_ID
                        )
                        endCandidate()
                        try {
                            dispatch(replay)
                        } finally {
                            replay.recycle()
                        }
                    } else {
                        endCandidate()
                    }
                    val normalized = rewrite(
                        event, MotionEvent.TOOL_TYPE_FINGER, PAD_POINTER_ID
                    )
                    try {
                        return dispatch(normalized)
                    } finally {
                        normalized.recycle()
                    }
                } else if (action == MotionEvent.ACTION_MOVE ||
                    action == MotionEvent.ACTION_UP
                ) {
                    val normalized = rewrite(
                        event, MotionEvent.TOOL_TYPE_UNKNOWN, CANDIDATE_POINTER_ID
                    )
                    try {
                        val handled = dispatch(normalized)
                        if (action == MotionEvent.ACTION_UP ||
                            action == MotionEvent.ACTION_CANCEL
                        ) {
                            endCandidate()
                        }
                        return handled
                    } finally {
                        normalized.recycle()
                    }
                }
            } else {
                cancelCandidate(dispatch, event.eventTime)
            }
        }

        if (action == MotionEvent.ACTION_DOWN && event.pointerCount == 1) {
            if (isClassifiedSwipe(event)) {
                beginPan(event)
                val normalized = rewrite(
                    event, MotionEvent.TOOL_TYPE_MOUSE, PAN_POINTER_ID
                )
                try {
                    return dispatch(normalized)
                } finally {
                    normalized.recycle()
                }
            }
            if (isButtonlessCandidate(event)) {
                beginCandidate(event)
                val normalized = rewrite(
                    event, MotionEvent.TOOL_TYPE_UNKNOWN, CANDIDATE_POINTER_ID
                )
                try {
                    return dispatch(normalized)
                } finally {
                    normalized.recycle()
                }
            }
        }
        if (event.pointerCount == 1 &&
            event.isFromSource(InputDevice.SOURCE_MOUSE) &&
            !event.isFromSource(InputDevice.SOURCE_TOUCHSCREEN) &&
            event.getToolType(0) == MotionEvent.TOOL_TYPE_FINGER
        ) {
            val normalized = rewrite(event, MotionEvent.TOOL_TYPE_FINGER, PAD_POINTER_ID)
            try {
                return dispatch(normalized)
            } finally {
                normalized.recycle()
            }
        }
        return null
    }

    private fun isClassifiedSwipe(event: MotionEvent): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) return false
        if (!event.isFromSource(InputDevice.SOURCE_MOUSE) ||
            event.isFromSource(InputDevice.SOURCE_TOUCHSCREEN) ||
            event.pointerCount != 1 ||
            event.getToolType(0) != MotionEvent.TOOL_TYPE_FINGER ||
            event.buttonState != 0
        ) return false
        return event.classification == MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE
    }

    private fun isButtonlessCandidate(event: MotionEvent): Boolean {
        if (!event.isFromSource(InputDevice.SOURCE_MOUSE) ||
            event.isFromSource(InputDevice.SOURCE_TOUCHSCREEN) ||
            event.pointerCount != 1 ||
            event.getToolType(0) != MotionEvent.TOOL_TYPE_FINGER ||
            event.buttonState != 0
        ) return false
        return classification(event) == MotionEvent.CLASSIFICATION_NONE
    }

    private fun classification(event: MotionEvent): Int {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            return MotionEvent.CLASSIFICATION_NONE
        }
        return event.classification
    }

    private fun beginPan(event: MotionEvent) {
        endPan()
        panActive = true
        panDeviceId = event.deviceId
        panDown = MotionEvent.obtain(event)
    }

    private fun endPan() {
        panActive = false
        panDown?.recycle()
        panDown = null
    }

    private fun cancelPan(dispatch: (MotionEvent) -> Boolean, eventTime: Long) {
        val down = panDown
        if (panActive && down != null) {
            val cancel = rewrite(down, MotionEvent.TOOL_TYPE_MOUSE, PAN_POINTER_ID,
                MotionEvent.ACTION_CANCEL, eventTime)
            try {
                dispatch(cancel)
            } finally {
                cancel.recycle()
            }
        }
        endPan()
    }

    private fun beginCandidate(event: MotionEvent) {
        endCandidate()
        candidateActive = true
        candidateDeviceId = event.deviceId
        candidateDown = MotionEvent.obtain(event)
    }

    private fun endCandidate() {
        candidateActive = false
        candidateDown?.recycle()
        candidateDown = null
    }

    private fun cancelCandidate(dispatch: (MotionEvent) -> Boolean, eventTime: Long) {
        val down = candidateDown
        if (candidateActive && down != null) {
            val cancel = rewrite(down, MotionEvent.TOOL_TYPE_UNKNOWN, CANDIDATE_POINTER_ID,
                MotionEvent.ACTION_CANCEL, eventTime)
            try {
                dispatch(cancel)
            } finally {
                cancel.recycle()
            }
        }
        endCandidate()
    }

    private fun rewrite(
        event: MotionEvent,
        newToolType: Int,
        pointerId: Int,
        action: Int = event.actionMasked,
        eventTime: Long = event.eventTime
    ): MotionEvent {
        val pointer = MotionEvent.PointerProperties().apply {
            event.getPointerProperties(0, this)
            id = pointerId
            toolType = newToolType
        }
        val coordinates = MotionEvent.PointerCoords().apply {
            event.getPointerCoords(0, this)
        }
        return MotionEvent.obtain(
            event.downTime,
            eventTime,
            action,
            1,
            arrayOf(pointer),
            arrayOf(coordinates),
            event.metaState,
            event.buttonState,
            event.xPrecision,
            event.yPrecision,
            event.deviceId,
            event.edgeFlags,
            event.source,
            event.flags
        )
    }
}
