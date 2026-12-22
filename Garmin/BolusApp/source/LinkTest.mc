import Toybox.Application.Storage;
import Toybox.Lang;
import Toybox.System;
import Toybox.Time;
import Toybox.Timer;
import Toybox.WatchUi;

enum LinkState {
    STATE_STARTING,
    STATE_ASKING,
    STATE_ANSWERED,
    STATE_MISSED,
    STATE_NOT_SENT,
    STATE_LATE,
    STATE_HOLDING
}

// A saved whole number, or 0 if there is none yet.
function storedNumber(key as String) as Number {
    var v = Storage.getValue(key);
    return (v instanceof Number) ? (v as Number) : 0;
}

// Asks Beta for its status and counts how often, and how fast, it answers. No dosing.
//
// Status messages carry no id, so a late answer to one ask could look like a quick answer to
// the next. After an unanswered ask, the next one is therefore held back until the late answer
// arrives or HOLD_S has passed. The hold is stored, so reopening the app doesn't skip it.
class LinkTest {
    private const TICK_MS = 500;
    private const LIMIT_MS = 10000;
    private const HOLD_S = 30;

    // Everything below survives closing the app.
    var asked as Number;
    var answered as Number;
    var slowestMs as Number;
    private var _openAskAt as Number; // clock time of an ask still without an answer, 0 if none

    var state as LinkState = STATE_STARTING;
    var replyMs as Number = 0;
    var lateS as Number = 0;
    var reply as Dictionary? = null; // only an answer that counted
    private var _askedAtMs as Number = 0;
    private var _repliedAtMs as Number = 0;
    private var _timer as Timer.Timer;

    function initialize() {
        asked = storedNumber("asked");
        answered = storedNumber("answered");
        slowestMs = storedNumber("slowestMs");
        _openAskAt = storedNumber("openAskAt");
        _timer = new Timer.Timer();
    }

    function start() as Void {
        Link.onReply = method(:onReply);
        Link.start();
        // The first ask waits for the first tick, so answers queued from last time arrive
        // before it and are not counted.
        _timer.start(method(:onTick), TICK_MS, true);
    }

    function ask() as Void {
        if (state == STATE_ASKING) {
            return;
        }
        reply = null;
        if (holdLeft() > 0) {
            state = STATE_HOLDING;
        } else {
            state = STATE_ASKING;
            asked += 1;
            _openAskAt = Time.now().value();
            _askedAtMs = System.getTimer();
            save();
            Link.send({ "t" => "status" }, method(:onSendFailed));
        }
        WatchUi.requestUpdate();
    }

    function onTick() as Void {
        if (state == STATE_STARTING) {
            ask();
        } else if (state == STATE_ASKING && System.getTimer() - _askedAtMs > LIMIT_MS) {
            state = STATE_MISSED;
        }
        WatchUi.requestUpdate(); // the ages and the countdown move
    }

    function onReply(msg as Dictionary) as Void {
        if (!"status".equals(msg["t"])) {
            return;
        }
        var now = System.getTimer();
        var tookMs = now - _askedAtMs;
        if (state == STATE_ASKING && tookMs <= LIMIT_MS) {
            state = STATE_ANSWERED;
            answered += 1;
            replyMs = tookMs;
            if (tookMs > slowestMs) {
                slowestMs = tookMs;
            }
            reply = msg;
            _repliedAtMs = now;
        } else if (_openAskAt != 0 && state != STATE_STARTING) {
            state = STATE_LATE;
            lateS = Time.now().value() - _openAskAt;
        }
        _openAskAt = 0;
        save();
        WatchUi.requestUpdate();
    }

    function onSendFailed() as Void {
        if (state == STATE_ASKING) {
            state = STATE_NOT_SENT;
            WatchUi.requestUpdate();
        }
    }

    // Leaves the hold in place, so an answer still on its way can't count in the new run.
    function reset() as Void {
        asked = 0;
        answered = 0;
        slowestMs = 0;
        reply = null;
        state = STATE_HOLDING;
        save();
        WatchUi.requestUpdate();
    }

    // Seconds until the next ask is allowed, 0 if it is allowed now.
    function holdLeft() as Number {
        if (_openAskAt == 0) {
            return 0;
        }
        var waited = Time.now().value() - _openAskAt;
        return (waited < 0 || waited >= HOLD_S) ? 0 : HOLD_S - waited;
    }

    // A whole number from the last answer, or null if Beta left it out.
    function value(key as String) as Number? {
        var current = reply;
        if (current == null) {
            return null;
        }
        var v = current[key];
        if (v instanceof Number) {
            return v as Number;
        }
        if (v instanceof Long) { // iOS integers are 64-bit
            return (v as Long).toNumber();
        }
        return null;
    }

    // Seconds since the glucose reading, counting the time it has been on screen.
    function glucoseAge() as Number? {
        var age = value("age");
        return age == null ? null : age + (System.getTimer() - _repliedAtMs) / 1000;
    }

    private function save() as Void {
        Storage.setValue("asked", asked);
        Storage.setValue("answered", answered);
        Storage.setValue("slowestMs", slowestMs);
        Storage.setValue("openAskAt", _openAskAt);
    }
}
