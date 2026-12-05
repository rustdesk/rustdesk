package com.carriez.flutter_hbb

import android.os.Build
import android.view.InputDevice
import android.view.MotionEvent

internal fun normalizeTouchpadPress(event: MotionEvent): MotionEvent? {
    if (event.source != InputDevice.SOURCE_MOUSE ||
        event.pointerCount != 1 ||
        event.getToolType(0) != MotionEvent.TOOL_TYPE_FINGER ||
        event.device?.supportsSource(InputDevice.SOURCE_TOUCHPAD) != true
    ) return null

    val twoFingerPan = Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE &&
        event.classification == MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE
    if (twoFingerPan && event.buttonState != 0) return null
    if (!twoFingerPan && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
        event.classification != MotionEvent.CLASSIFICATION_NONE
    ) return null

    val action = when (event.actionMasked) {
        MotionEvent.ACTION_DOWN, MotionEvent.ACTION_MOVE ->
            // Flutter treats a buttonless mouse sequence as a trackpad pan.
            if (event.buttonState != 0 || twoFingerPan) event.actionMasked else return null
        MotionEvent.ACTION_UP ->
            if (event.buttonState == 0) event.actionMasked else return null
        // Release the remote button only if Android interrupts a press.
        MotionEvent.ACTION_CANCEL ->
            if (twoFingerPan) MotionEvent.ACTION_CANCEL else MotionEvent.ACTION_UP
        else -> return null
    }

    // Flutter uses the tool type to distinguish mouse events from touch input.
    val pointer = MotionEvent.PointerProperties().apply {
        event.getPointerProperties(0, this)
        toolType = MotionEvent.TOOL_TYPE_MOUSE
    }
    val coordinates = MotionEvent.PointerCoords().apply {
        event.getPointerCoords(0, this)
    }
    return MotionEvent.obtain(
        event.downTime, event.eventTime, action, 1,
        arrayOf(pointer), arrayOf(coordinates), event.metaState,
        if (action == MotionEvent.ACTION_UP) 0 else event.buttonState,
        event.xPrecision, event.yPrecision, event.deviceId, event.edgeFlags,
        event.source, event.flags
    )
}
