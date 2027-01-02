package com.carriez.flutter_hbb

import android.os.Build
import android.view.InputDevice
import android.view.MotionEvent

internal fun normalizeTouchpadHover(event: MotionEvent): MotionEvent? {
    if (event.actionMasked != MotionEvent.ACTION_HOVER_MOVE ||
        event.source != InputDevice.SOURCE_MOUSE ||
        event.buttonState != 0 ||
        event.pointerCount != 1 ||
        event.getToolType(0) != MotionEvent.TOOL_TYPE_FINGER
    ) return null

    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
        event.classification != MotionEvent.CLASSIFICATION_NONE
    ) return null

    // Flutter uses the tool type to distinguish mouse hover from touch input.
    val pointer = MotionEvent.PointerProperties().apply {
        event.getPointerProperties(0, this)
        toolType = MotionEvent.TOOL_TYPE_MOUSE
    }
    val coordinates = MotionEvent.PointerCoords().apply {
        event.getPointerCoords(0, this)
    }
    return MotionEvent.obtain(
        event.downTime, event.eventTime, event.action, 1,
        arrayOf(pointer), arrayOf(coordinates), event.metaState, event.buttonState,
        event.xPrecision, event.yPrecision, event.deviceId, event.edgeFlags,
        event.source, event.flags
    )
}
