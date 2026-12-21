import android.os.Build;
import android.view.InputDevice;
import android.view.MotionEvent;
import com.carriez.flutter_hbb.TouchpadHoverKt;
import com.carriez.flutter_hbb.TouchpadPressKt;

/** Runs on Android with a touchpad that advertises SOURCE_TOUCHPAD connected. */
public final class TouchpadRegression {
    public static void main(String[] args) {
        verifyMouseEvent(-1, MotionEvent.ACTION_HOVER_MOVE, 0);
        System.out.println("PASS single-finger hover without a declared touchpad");

        int touchpad = findTouchpad();
        verifyMouseEvent(touchpad, MotionEvent.ACTION_DOWN, MotionEvent.BUTTON_PRIMARY);
        verifyMouseEvent(touchpad, MotionEvent.ACTION_UP, 0);
        System.out.println("PASS tap-to-click");

        verifyMouseEvent(touchpad, MotionEvent.ACTION_DOWN, MotionEvent.BUTTON_PRIMARY);
        verifyMouseEvent(touchpad, MotionEvent.ACTION_MOVE, MotionEvent.BUTTON_PRIMARY);
        verifyMouseEvent(touchpad, MotionEvent.ACTION_UP, 0);
        System.out.println("PASS tap-to-drag and release");

        verifyMouseEvent(touchpad, MotionEvent.ACTION_CANCEL, 0);
        System.out.println("PASS canceled touchpad input stays canceled");

        verifyMouseEvent(touchpad, MotionEvent.ACTION_UP, MotionEvent.BUTTON_BACK);
        verifyMouseEvent(touchpad, MotionEvent.ACTION_UP, MotionEvent.BUTTON_SECONDARY);
        System.out.println("PASS primary release preserves other held buttons");

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.VANILLA_ICE_CREAM) {
            int swipe = MotionEvent.CLASSIFICATION_TWO_FINGER_SWIPE;
            verifyMouseEvent(touchpad, MotionEvent.ACTION_DOWN, 0, swipe, 31, 73);
            verifyMouseEvent(touchpad, MotionEvent.ACTION_MOVE, 0, swipe, 45, 73);
            verifyMouseEvent(touchpad, MotionEvent.ACTION_MOVE, 0, swipe, 45, 58);
            verifyMouseEvent(touchpad, MotionEvent.ACTION_UP, 0, swipe, 45, 58);
            System.out.println("PASS two-finger pan preserves horizontal and vertical movement");
        }
    }

    private static int findTouchpad() {
        for (int id : InputDevice.getDeviceIds()) {
            InputDevice device = InputDevice.getDevice(id);
            if (device != null && device.supportsSource(InputDevice.SOURCE_TOUCHPAD)) {
                return id;
            }
        }
        throw new AssertionError("Connect a touchpad that advertises SOURCE_TOUCHPAD");
    }

    private static void verifyMouseEvent(int deviceId, int action, int buttons) {
        verifyMouseEvent(deviceId, action, buttons, MotionEvent.CLASSIFICATION_NONE,
                action == MotionEvent.ACTION_MOVE ? 45 : 31, 73);
    }

    private static void verifyMouseEvent(int deviceId, int action, int buttons,
            int classification, float x, float y) {
        MotionEvent.PointerProperties pointer = new MotionEvent.PointerProperties();
        pointer.id = 0;
        pointer.toolType = MotionEvent.TOOL_TYPE_FINGER;
        MotionEvent.PointerCoords coords = new MotionEvent.PointerCoords();
        coords.x = x;
        coords.y = y;
        MotionEvent.PointerProperties[] pointers = {pointer};
        MotionEvent.PointerCoords[] coordinates = {coords};
        MotionEvent original = classification == MotionEvent.CLASSIFICATION_NONE
                ? MotionEvent.obtain(100, 120, action, 1, pointers, coordinates,
                        0, buttons, 1, 1, deviceId, 0, InputDevice.SOURCE_MOUSE, 0)
                : MotionEvent.obtain(100, 120, action, 1, pointers, coordinates,
                        0, buttons, 1, 1, deviceId, 0, InputDevice.SOURCE_MOUSE, 0, 0,
                        classification);
        MotionEvent normalized = action == MotionEvent.ACTION_HOVER_MOVE
                ? TouchpadHoverKt.normalizeTouchpadHover(original)
                : TouchpadPressKt.normalizeTouchpadPress(original);
        try {
            MotionEvent dispatched = normalized == null ? original : normalized;
            if (dispatched.getToolType(0) != MotionEvent.TOOL_TYPE_MOUSE
                    || dispatched.getActionMasked() != action
                    || dispatched.getButtonState() != buttons
                    || dispatched.getX() != coords.x
                    || dispatched.getY() != coords.y) {
                throw new AssertionError("Unexpected dispatched mouse event for action " + action
                        + ", classification " + classification);
            }
        } finally {
            if (normalized != null) {
                normalized.recycle();
            }
            original.recycle();
        }
    }
}
