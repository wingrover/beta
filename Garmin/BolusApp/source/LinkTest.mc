import Toybox.Application.Storage;
import Toybox.Lang;
import Toybox.System;
import Toybox.Time;
import Toybox.Timer;
import Toybox.WatchUi;

enum LinkState {
    STATE_READY,
    STATE_ASKING,
    STATE_ANSWERED,
    STATE_MISSED,
    STATE_NOT_SENT,
    STATE_REPLIED_AFTER_ERROR,
    STATE_LATE
}

// A saved whole number, or 0 if there is none yet.
function storedNumber(key as String) as Number {
    var v = Storage.getValue(key);
    return (v instanceof Number) ? (v as Number) : 0;
}

// A whole number from a message, or null if it isn't there.
function wholeNumber(msg as Dictionary, key as String) as Number? {
    var v = msg[key];
    if (v instanceof Number) {
        return v as Number;
    }
    if (v instanceof Long) { // iOS integers are 64-bit
        return (v as Long).toNumber();
    }
    return null;
}

// Asks Beta for its status and counts how often, and how fast, it answers. No dosing.
//
// Every ask carries its own number, n, and Beta sends it back. Only a reply with the open ask's
// number is used, so an old, queued or repeated reply can't pass for an answer.
class LinkTest {
    static const MAX_AGE_S = 600; // older glucose than this is not current

    private const TICK_MS = 500;
    private const LIMIT_MS = 10000;

    // These survive closing the app. current: answered in time, with current glucose.
    var asked as Number;
    var answered as Number;
    var current as Number;
    var slowestMs as Number;
    private var _lastN as Number;

    var state as LinkState = STATE_READY;
    var replyMs as Number = 0;
    var reply as Dictionary? = null; // only an answer that counted
    private var _openN as Number = 0; // the ask still waiting for its reply, 0 if none
    private var _askedAtMs as Number = 0;
    private var _repliedAtMs as Number = 0;
    private var _timer as Timer.Timer;

    function initialize() {
        asked = storedNumber("asked");
        answered = storedNumber("answered");
        current = storedNumber("current");
        slowestMs = storedNumber("slowestMs");
        _lastN = storedNumber("lastN");
        _timer = new Timer.Timer();
    }

    function start() as Void {
        Link.onReply = method(:onReply);
        Link.start();
        _timer.start(method(:onTick), TICK_MS, true);
        ask();
    }

    function ask() as Void {
        if (state == STATE_ASKING) {
            return;
        }
        // At least the clock time, so numbers don't repeat even if the storage is wiped.
        var now = Time.now().value();
        _lastN = (now > _lastN) ? now : _lastN + 1;
        _openN = _lastN;
        state = STATE_ASKING;
        reply = null;
        asked += 1;
        save(); // before sending, so a number is never used twice
        _askedAtMs = System.getTimer();
        Link.send({ "t" => "status", "n" => _openN }, method(:onSendFailed));
        WatchUi.requestUpdate();
    }

    function onTick() as Void {
        if (state == STATE_ASKING && System.getTimer() - _askedAtMs > LIMIT_MS) {
            state = STATE_MISSED;
        }
        WatchUi.requestUpdate(); // the glucose age moves
    }

    function onReply(msg as Dictionary) as Void {
        var n = wholeNumber(msg, "n");
        if (!"status".equals(msg["t"]) || n == null || _openN == 0 || n != _openN) {
            return;
        }
        _openN = 0;
        var now = System.getTimer();
        replyMs = now - _askedAtMs;
        if (replyMs > LIMIT_MS) {
            state = STATE_LATE;
        } else if (state == STATE_NOT_SENT) {
            state = STATE_REPLIED_AFTER_ERROR;
        } else {
            state = STATE_ANSWERED;
            reply = msg;
            _repliedAtMs = now;
            answered += 1;
            if (hasCurrentGlucose(msg)) {
                current += 1;
            }
            if (replyMs > slowestMs) {
                slowestMs = replyMs;
            }
            save();
        }
        WatchUi.requestUpdate();
    }

    function onSendFailed() as Void {
        if (state == STATE_ASKING) {
            state = STATE_NOT_SENT;
            WatchUi.requestUpdate();
        }
    }

    // Keeps _lastN, so numbers go on from where they were.
    function reset() as Void {
        asked = 0;
        answered = 0;
        current = 0;
        slowestMs = 0;
        _openN = 0;
        reply = null;
        state = STATE_READY;
        save();
        WatchUi.requestUpdate();
    }

    // A whole number from the last answer, or null if Beta left it out.
    function value(key as String) as Number? {
        var last = reply;
        return (last == null) ? null : wholeNumber(last, key);
    }

    // Seconds since the glucose reading, counting the time it has been on screen.
    function glucoseAge() as Number? {
        var age = value("age");
        return (age == null) ? null : age + (System.getTimer() - _repliedAtMs) / 1000;
    }

    private function hasCurrentGlucose(msg as Dictionary) as Boolean {
        var age = wholeNumber(msg, "age");
        return wholeNumber(msg, "bg") != null && age != null && age >= 0 && age <= MAX_AGE_S;
    }

    private function save() as Void {
        Storage.setValue("asked", asked);
        Storage.setValue("answered", answered);
        Storage.setValue("current", current);
        Storage.setValue("slowestMs", slowestMs);
        Storage.setValue("lastN", _lastN);
    }
}
