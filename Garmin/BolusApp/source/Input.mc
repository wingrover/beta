import Toybox.Lang;
import Toybox.Timer;
import Toybox.WatchUi;

// Turns the watch's real buttons into :up, :down, :start and :back. Touch does nothing at all.
//
// A swipe right reaches an app as a finished press of BACK, but without the button going down first. So only
// onKeyPressed counts, and onKey, which comes for both, is ignored.
class Buttons extends WatchUi.InputDelegate {
    static const TICK_MS = 150;
    static const TICKS_BEFORE_REPEAT = 3;
    static const MOST_TICKS = 66; // about 10 s, in case the watch never says that the button was let go

    var model as Model;
    private var _close as Method() as Void;
    private var _timer as Timer.Timer = new Timer.Timer();
    private var _held as WatchUi.Key? = null; // the button that is down
    private var _isRepeating as Boolean = false;
    private var _heldState as BolusState = STATE_CARBS;
    private var _ticks as Number = 0;

    function initialize(m as Model, close as Method() as Void) {
        InputDelegate.initialize();
        model = m;
        _close = close;
    }

    function onKeyPressed(event as WatchUi.KeyEvent) as Boolean {
        var key = event.getKey();
        var name = nameOf(key);
        if (name == null) {
            return key == WatchUi.KEY_MENU; // a long UP, which is already being handled
        }
        var wasSqueezed = _held != null && _held != key;
        letGo();
        // Two buttons down together is something leaning on the watch, not a person confirming.
        // BACK is let through, because it never sends a dose.
        if (wasSqueezed && name != :back) {
            return true;
        }
        _held = key;
        press(name);
        if ((name == :up || name == :down) && model.isChoosing()) {
            _isRepeating = true;
            _heldState = model.state;
            _ticks = 0;
            _timer.start(method(:onHoldTick), TICK_MS, true);
        }
        return true;
    }

    function onKeyReleased(event as WatchUi.KeyEvent) as Boolean {
        var key = event.getKey();
        // A long UP is the 955's menu button, so its release may come under that name.
        var isHeldUp = key == WatchUi.KEY_MENU && _held == WatchUi.KEY_UP;
        if (key == _held || isHeldUp) {
            letGo();
        }
        return isOurs(key);
    }

    // Saying "handled" stops the watch from acting on it as well.
    function onKey(event as WatchUi.KeyEvent) as Boolean {
        return isOurs(event.getKey());
    }

    private function isOurs(key as WatchUi.Key) as Boolean {
        return nameOf(key) != null || key == WatchUi.KEY_MENU;
    }

    // Holding UP or DOWN goes on changing the number, but only on the screen where the hold began.
    function onHoldTick() as Void {
        if (!_isRepeating) {
            return;
        }
        if (model.state != _heldState) {
            letGo();
            return;
        }
        _ticks += 1;
        if (_ticks > TICKS_BEFORE_REPEAT) {
            press(_held == WatchUi.KEY_UP ? :up : :down);
        }
        if (_ticks >= MOST_TICKS) {
            _isRepeating = false; // the button still counts as down
            _timer.stop();
        }
    }

    // Also called when something covers the app, because the release then goes elsewhere.
    function letGo() as Void {
        _held = null;
        _isRepeating = false;
        _timer.stop();
    }

    private function press(name as Symbol) as Void {
        if (!model.onButton(name)) {
            _close.invoke();
        }
        WatchUi.requestUpdate();
    }

    private function nameOf(key as WatchUi.Key) as Symbol? {
        switch (key) {
            case WatchUi.KEY_UP:
                return :up;
            case WatchUi.KEY_DOWN:
                return :down;
            case WatchUi.KEY_ENTER:
                return :start;
            case WatchUi.KEY_ESC:
                return :back;
        }
        return null; // such as the light button, which the watch handles
    }

    // Saying "handled" stops the watch from turning touch into a button press.
    function onTap(event as WatchUi.ClickEvent) as Boolean {
        return true;
    }

    function onHold(event as WatchUi.ClickEvent) as Boolean {
        return true;
    }

    function onRelease(event as WatchUi.ClickEvent) as Boolean {
        return true;
    }

    function onSwipe(event as WatchUi.SwipeEvent) as Boolean {
        return true;
    }

    function onDrag(event as WatchUi.DragEvent) as Boolean {
        return true;
    }

    function onFlick(event as WatchUi.FlickEvent) as Boolean {
        return true;
    }
}
