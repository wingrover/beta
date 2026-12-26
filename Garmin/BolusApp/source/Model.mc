import Toybox.Application.Storage;
import Toybox.Lang;
import Toybox.Time;

enum BolusState {
    STATE_ASKING_STATUS,
    STATE_BLOCKED, // Beta says no dosing, for the reason in `why`
    STATE_NO_PHONE,
    STATE_CARBS,
    STATE_ASKING_OFFER,
    STATE_DOSE,
    STATE_CONFIRM,
    // From here on a dose has been sent.
    STATE_SENDING, // Beta hasn't answered yet
    STATE_WORKING, // Beta has it, but hasn't said that the pump does
    STATE_DELIVERING,
    STATE_STOP_ASK, // "Stop it?"
    STATE_STOPPING,
    STATE_CHECKING, // the app was reopened with a dose unsettled
    STATE_NOT_SURE, // Beta has gone silent
    STATE_CANT_TELL, // Beta answered that it doesn't know
    STATE_ENDED // settled: `outcome` says how
}

// Every decision the app makes. It draws nothing, and is given its clock, its way to send and its buzzer, so that
// the rules can be tested without a watch or a phone.
//
// Beta decides what is safe. This asks, shows the answer, and makes sure that a dose is sent only after UP then
// START, and only once.
class Model {
    // How long to wait for Beta to answer. Beta ignores a dose that was held up for longer than this, because by then
    // the watch says "Not sure": `longestHoldUp` in WatchBolusMessage.swift. Change both together.
    static const ANSWER_LIMIT_MS = 10000;
    static const CONFIRM_LIMIT_MS = 10000;
    static const SILENCE_LIMIT_MS = 30000;
    static const ASK_AGAIN_MS = 5000;
    static const STOP_ASK_LIMIT_MS = 10000;
    static const STOP_LIMIT_MS = 15000;
    static const LEAVING_LIMIT_MS = 3000;
    static const MAX_OFFER_S = 60;
    static const MAX_GLUCOSE_AGE_S = 600;
    static const GRAMS_STEP = 5;

    // Far above anything real: 100 U, a step of 10 U, 1 kg of carbs. A figure beyond these is a fault, so it counts as
    // missing. Beta checks the user's own limits.
    static const MOST_CENTIUNITS = 10000;
    static const MOST_STEP = 1000;
    static const MOST_GRAMS = 1000;

    var state as BolusState = STATE_ASKING_STATUS;

    // The carbs and dose on screen. The same two are confirmed, sent and shown afterwards.
    var grams as Number = 0;
    var centiunits as Number = 0;

    // From Beta's status. `null` for anything it left out.
    var bg as Number? = null;
    var trend as String? = null;
    var isMmol as Boolean = false;
    var iob as Number? = null;
    var step as Number = 0;
    var maxCentiunits as Number = 0;
    var maxGrams as Number = 0;

    var suggested as Number = 0; // what Beta suggested, before any change
    var upPressed as Boolean = false; // the first half of confirming

    var done as Number = 0; // the least that has gone in, in hundredths
    var hasHeard as Boolean = false; // whether Beta has said anything about this dose
    var outcome as String = ""; // Beta's `s` for a settled dose
    var why as String? = null;
    var finishedAt as Time.Moment? = null; // null if it ended while the watch wasn't following it
    var canChange as Boolean = false; // whether BACK on a "no" goes back to the carbs, rather than closing

    private var _clock as Method() as Number;
    private var _send as Method(msg as Dictionary) as Void;
    private var _buzz as Method(kind as Symbol) as Void;

    private var _askedAtMs as Number = 0; // when the open status or offer was asked for
    private var _openN as Number = 0; // the open status ask, 0 if none
    private var _statusAtMs as Number = 0;
    private var _ageAtStatus as Number? = null;

    private var _offerId as String? = null; // an offer that can still be used
    private var _offerAtMs as Number = 0;
    private var _offerLifeMs as Number = 0;
    private var _confirmAtMs as Number = 0;

    private var _sentId as String? = null; // the dose that isn't settled yet; also saved, as "dose"
    private var _newsAtMs as Number = 0; // when it was sent, or Beta last said something about it
    private var _outcomeAskedAtMs as Number = 0;
    private var _stopAskAtMs as Number = 0; // when "Stop it?" appeared
    private var _stopAtMs as Number = 0; // when START was pressed on it
    private var _leaving as String? = null; // a "give" or "stop" that may not have left the watch yet
    private var _leavingAtMs as Number = 0;
    private var _isShown as Boolean = false; // whether what is on screen now has been drawn

    function initialize(
        clock as Method() as Number,
        send as Method(msg as Dictionary) as Void,
        buzz as Method(kind as Symbol) as Void
    ) {
        _clock = clock;
        _send = send;
        _buzz = buzz;
    }

    // Call once, when the app opens. A dose left unsettled comes before anything else.
    function start() as Void {
        var saved = Storage.getValue("dose");
        if (saved instanceof Dictionary && saved["id"] instanceof String) {
            _sentId = saved["id"] as String;
            grams = orZero(wholeNumber(saved, "g"));
            centiunits = orZero(wholeNumber(saved, "cu"));
            _newsAtMs = _clock.invoke();
            setState(STATE_CHECKING);
            askOutcome(_newsAtMs);
        } else {
            askStatus();
        }
    }

    // MARK: Buttons

    // `key` is :up, :down, :start or :back. Returns false if the app should close. It never closes while a dose
    // or a stop may still be waiting to leave the watch.
    function onButton(key as Symbol) as Boolean {
        return staysOpen(key) || !canClose();
    }

    // Does what the button is for. Returns false if the button asks to close the app.
    private function staysOpen(key as Symbol) as Boolean {
        var seen = state;
        onTick(_clock.invoke());
        if (state != seen) {
            return true; // time ran out, so the press was meant for a screen that has gone
        }
        switch (state) {
            case STATE_CARBS:
                return onCarbsButton(key);
            case STATE_DOSE:
                onDoseButton(key);
                return true;
            case STATE_CONFIRM:
                onConfirmButton(key);
                return true;
            case STATE_ASKING_OFFER:
                if (key == :back) {
                    setState(STATE_CARBS);
                }
                return true;
            case STATE_DELIVERING:
                if (key == :back) {
                    _stopAskAtMs = _clock.invoke();
                    setState(STATE_STOP_ASK);
                }
                return true;
            case STATE_STOP_ASK:
                // BACK closes the app, and the dose carries on.
                if (key == :start) {
                    _stopAtMs = _clock.invoke();
                    setState(STATE_STOPPING);
                    sendBeforeClosing({ "t" => "stop", "id" => _sentId });
                }
                break;
            case STATE_NO_PHONE:
                if (key == :start) {
                    askStatus();
                }
                break;
            case STATE_CANT_TELL:
                // START says "I've checked", so it only counts once the screen has asked for that.
                if (key == :start && _isShown) {
                    forgetDose();
                    grams = 0;
                    askStatus();
                    return true;
                }
                break;
            case STATE_BLOCKED:
            case STATE_ENDED:
                if (key == :back && canChange && _isShown) {
                    forgetDose();
                    askStatus();
                    return true;
                }
                break;
        }
        return key != :back;
    }

    private function onCarbsButton(key as Symbol) as Boolean {
        if (key == :up && grams + GRAMS_STEP <= maxGrams) {
            grams += GRAMS_STEP;
        } else if (key == :down && grams >= GRAMS_STEP) {
            grams -= GRAMS_STEP;
        } else if (key == :start) {
            askOffer();
        }
        return key != :back;
    }

    private function onDoseButton(key as Symbol) as Void {
        if (key == :up && centiunits + step <= maxCentiunits) {
            centiunits += step;
            _isShown = false;
        } else if (key == :down && centiunits >= step) {
            centiunits -= step;
            _isShown = false;
        } else if (key == :start && _isShown && (grams > 0 || centiunits > 0)) {
            _confirmAtMs = _clock.invoke();
            setState(STATE_CONFIRM);
        } else if (key == :back) {
            setState(STATE_CARBS);
        }
    }

    private function onConfirmButton(key as Symbol) as Void {
        if (key == :back) {
            setState(STATE_DOSE);
        } else if (!_isShown) {
            return; // pressed before the dose to confirm was on screen
        } else if (key == :start) {
            if (upPressed) {
                give();
            }
        } else {
            upPressed = (key == :up);
        }
    }

    // Whether UP and DOWN change a number now, so holding them should repeat.
    function isChoosing() as Boolean {
        return state == STATE_CARBS || state == STATE_DOSE;
    }

    // MARK: Asking Beta

    private function askStatus() as Void {
        // Each ask is numbered, so that an old or repeated answer can't pass for this one's.
        // At least the clock time, so numbers don't repeat even if the storage is wiped.
        var lastN = Storage.getValue("lastN");
        var n = Time.now().value();
        if (lastN instanceof Number && lastN >= n) {
            n = lastN + 1;
        }
        store("lastN", n);
        _openN = n;
        _askedAtMs = _clock.invoke();
        setState(STATE_ASKING_STATUS);
        _send.invoke({ "t" => "status", "n" => n });
    }

    private function askOffer() as Void {
        _askedAtMs = _clock.invoke();
        setState(STATE_ASKING_OFFER);
        _send.invoke({ "t" => "offer", "g" => grams });
    }

    private function askOutcome(nowMs as Number) as Void {
        _outcomeAskedAtMs = nowMs;
        _send.invoke({ "t" => "outcome", "id" => _sentId });
    }

    // The only place that sends a dose. Reached only by UP then START on the confirm screen.
    private function give() as Void {
        var id = _offerId;
        if (id == null) {
            return;
        }
        _offerId = null; // used, whatever happens next
        done = 0;
        hasHeard = false;
        // Saved first. If the app closes at any point after this, it asks what happened instead of forgetting.
        if (!store("dose", { "id" => id, "g" => grams, "cu" => centiunits })) {
            endDose("refused", "notSavedOnWatch");
            return;
        }
        _sentId = id;
        _newsAtMs = _clock.invoke();
        _outcomeAskedAtMs = _newsAtMs; // so the first ask comes ASK_AGAIN_MS from now
        setState(STATE_SENDING);
        // Beta uses this to tell whether the message was held up on its way.
        var waited = (_clock.invoke() - _offerAtMs) / 1000;
        sendBeforeClosing({ "t" => "give", "id" => id, "g" => grams, "cu" => centiunits, "w" => waited });
    }

    // Closing the app might cancel a message that hasn't left the watch, so BACK waits for it, but not for long.
    private function sendBeforeClosing(msg as Dictionary) as Void {
        _leaving = msg["t"] as String;
        _leavingAtMs = _clock.invoke();
        _send.invoke(msg);
    }

    function canClose() as Boolean {
        return _leaving == null || _clock.invoke() - _leavingAtMs >= LEAVING_LIMIT_MS;
    }

    // The message left the watch. That doesn't mean Beta has read it.
    function onSent(msg as Dictionary) as Void {
        var type = msg["t"];
        if (type instanceof String && type.equals(_leaving)) {
            _leaving = null;
        }
    }

    // The watch couldn't hand a message over. For a status or an offer, that means no phone. For a dose it proves
    // nothing, because it may have got through all the same, so that is left to run out of time like any silence.
    function onSendFailed(msg as Dictionary) as Void {
        onSent(msg); // it is no longer waiting to leave
        var type = msg["t"];
        var isOpenStatus = "status".equals(type) && state == STATE_ASKING_STATUS && msg["n"] == _openN;
        var isOpenOffer = "offer".equals(type) && state == STATE_ASKING_OFFER && msg["g"] == grams;
        if (isOpenStatus || isOpenOffer) {
            setState(STATE_NO_PHONE);
        }
    }

    // Something has covered the app, such as a call. Confirming has to start again afterwards.
    function onCovered() as Void {
        if (state == STATE_CONFIRM) {
            setState(STATE_DOSE);
        }
    }

    // MARK: Time

    // Call often. Everything that runs out does so here.
    function onTick(nowMs as Number) as Void {
        switch (state) {
            case STATE_ASKING_STATUS:
                if (nowMs - _askedAtMs >= ANSWER_LIMIT_MS) {
                    setState(STATE_NO_PHONE);
                }
                break;
            case STATE_CARBS:
            case STATE_ASKING_OFFER:
            case STATE_DOSE:
            case STATE_CONFIRM:
                whileChoosing(nowMs);
                break;
            case STATE_SENDING:
            case STATE_CHECKING:
                whileWaiting(nowMs, ANSWER_LIMIT_MS);
                break;
            case STATE_STOP_ASK:
                if (nowMs - _stopAskAtMs >= STOP_ASK_LIMIT_MS) {
                    setState(STATE_DELIVERING);
                }
                whileWaiting(nowMs, SILENCE_LIMIT_MS);
                break;
            case STATE_WORKING:
            case STATE_DELIVERING:
            case STATE_STOPPING:
                whileWaiting(nowMs, SILENCE_LIMIT_MS);
                break;
            case STATE_NOT_SURE:
            case STATE_CANT_TELL:
                askOutcomeIfDue(nowMs);
                break;
        }
    }

    private function whileChoosing(nowMs as Number) as Void {
        var age = glucoseAge();
        if (age == null || age > MAX_GLUCOSE_AGE_S) {
            block("oldGlucose", false);
        } else if (state == STATE_ASKING_OFFER) {
            if (nowMs - _askedAtMs >= ANSWER_LIMIT_MS) {
                setState(STATE_NO_PHONE);
            }
        } else if (state != STATE_CARBS && nowMs - _offerAtMs >= _offerLifeMs) {
            askOffer();
        } else if (state == STATE_CONFIRM && nowMs - _confirmAtMs >= CONFIRM_LIMIT_MS) {
            setState(STATE_DOSE);
        }
    }

    // A dose has been sent, and Beta is expected to say something about it within `limitMs`.
    private function whileWaiting(nowMs as Number, limitMs as Number) as Void {
        var silentMs = nowMs - _newsAtMs;
        if (silentMs >= limitMs) {
            setState(STATE_NOT_SURE);
        }
        // CHECKING has already asked, so it asks again without waiting for the silence to grow. SENDING asks once before
        // its time runs out, because the pump can take longer than that to accept a dose Beta already has.
        if (silentMs >= ANSWER_LIMIT_MS || state == STATE_CHECKING || state == STATE_SENDING) {
            askOutcomeIfDue(nowMs);
        }
    }

    // Asking what happened is harmless, however often.
    private function askOutcomeIfDue(nowMs as Number) as Void {
        if (nowMs - _outcomeAskedAtMs >= ASK_AGAIN_MS) {
            askOutcome(nowMs);
        }
    }

    // Seconds since the glucose reading, counting the time it has been on screen.
    function glucoseAge() as Number? {
        var age = _ageAtStatus;
        return (age == null) ? null : age + (_clock.invoke() - _statusAtMs) / 1000;
    }

    // MARK: Replies

    // Anything that isn't an answer to what is open is ignored. So is anything malformed.
    function onReply(msg as Dictionary) as Void {
        onTick(_clock.invoke()); // so an answer that comes too late finds its ask already closed
        var type = msg["t"];
        if ("status".equals(type)) {
            onStatus(msg);
        } else if ("offer".equals(type)) {
            onOffer(msg);
        } else if ("no".equals(type)) {
            if (state == STATE_ASKING_OFFER) {
                block(text(msg, "why"), true);
            }
        } else if ("result".equals(type)) {
            onResult(msg);
        }
    }

    private function onStatus(msg as Dictionary) as Void {
        var n = wholeNumber(msg, "n");
        if (state != STATE_ASKING_STATUS || n == null || n != _openN) {
            return;
        }
        _statusAtMs = _clock.invoke();
        _ageAtStatus = numberUpTo(msg, "age", 7 * 24 * 3600);
        bg = numberUpTo(msg, "bg", 1000); // mg/dL
        trend = text(msg, "trend");
        isMmol = wholeNumber(msg, "mmol") == 1;
        iob = wholeNumber(msg, "iob"); // can be below 0
        if (iob != null && iob.abs() > MOST_CENTIUNITS) {
            iob = null;
        }
        step = orZero(numberUpTo(msg, "step", MOST_STEP));
        var maxDose = numberUpTo(msg, "maxcu", MOST_CENTIUNITS);
        var maxCarbs = numberUpTo(msg, "maxg", MOST_GRAMS);

        if (wholeNumber(msg, "ok") != 1) {
            block(text(msg, "why"), false);
            return;
        }
        var age = _ageAtStatus;
        if (bg == null || age == null || step == 0 || maxDose == null || maxCarbs == null) {
            block("noData", false);
            return;
        }
        if (age > MAX_GLUCOSE_AGE_S) {
            block("oldGlucose", false);
            return;
        }
        maxCentiunits = maxDose;
        maxGrams = maxCarbs;
        // Carbs kept from before a "no" must still be within the limit.
        if (grams > maxGrams) {
            grams = maxGrams - maxGrams % GRAMS_STEP;
        }
        setState(STATE_CARBS);
    }

    private function onOffer(msg as Dictionary) as Void {
        var id = text(msg, "id");
        var dose = numberUpTo(msg, "cu", MOST_CENTIUNITS);
        var life = wholeNumber(msg, "ttl");
        if (state != STATE_ASKING_OFFER || wholeNumber(msg, "g") != grams) {
            return;
        }
        if (id == null || dose == null || life == null || life <= 0) {
            block("noData", true);
            return;
        }
        _offerId = id;
        _offerAtMs = _clock.invoke();
        _offerLifeMs = 1000 * (life < MAX_OFFER_S ? life : MAX_OFFER_S);
        suggested = dose;
        // Beta's suggestion can be more than max bolus. Start at the most that can be asked for.
        var start = (dose < maxCentiunits) ? dose : maxCentiunits;
        centiunits = start - start % step;
        setState(STATE_DOSE);
    }

    private function onResult(msg as Dictionary) as Void {
        var id = text(msg, "id");
        if (id == null || !id.equals(_sentId) || state == STATE_ENDED) {
            return;
        }
        var result = text(msg, "s");
        if (result == null) {
            return;
        }
        switch (result) {
            case "working":
            case "delivering":
                // Once Beta has said it doesn't know, only an ending is news. This is an older message.
                if (state != STATE_CANT_TELL) {
                    noteNews(msg);
                    onProgress(result);
                }
                break;
            case "unknown":
            case "notFound":
                noteNews(msg);
                setState(STATE_CANT_TELL);
                break;
            case "delivered":
            case "stopped":
            case "endedEarly":
            case "carbsOnly":
            case "refused":
            case "carbsNotBolus":
                noteEnding(msg);
                endDose(result, text(msg, "why"));
                break;
        }
    }

    private function noteNews(msg as Dictionary) as Void {
        _newsAtMs = _clock.invoke();
        hasHeard = true;
        // `done` is the least that has gone in so far, so an older message can't lower it.
        var given = givenIn(msg);
        if (given != null && given > done) {
            done = given;
        }
    }

    // An ending has the last word on how much went in, even if that is less than was reported on the way.
    private function noteEnding(msg as Dictionary) as Void {
        hasHeard = true;
        var given = givenIn(msg);
        if (given != null) {
            done = given;
        }
    }

    // Never more than the dose.
    private function givenIn(msg as Dictionary) as Number? {
        var given = numberUpTo(msg, "done", MOST_CENTIUNITS);
        return (given != null && given > centiunits) ? centiunits : given;
    }

    private function onProgress(result as String) as Void {
        var isWaitingForNews = state == STATE_SENDING || state == STATE_CHECKING || state == STATE_NOT_SURE;
        if ("delivering".equals(result)) {
            // "Stop it?" stays up until it is answered. "Stopping..." stays until the pump has had time to stop: until
            // then, Beta may just be reporting what went in before that. After that, it hasn't stopped.
            var isStopping = state == STATE_STOPPING && _newsAtMs - _stopAtMs < STOP_LIMIT_MS;
            if (state != STATE_STOP_ASK && !isStopping) {
                setState(STATE_DELIVERING);
            }
        } else if (isWaitingForNews) {
            setState(STATE_WORKING);
        }
    }

    // MARK: Changing state

    private function endDose(result as String, reason as String?) as Void {
        // If the watch wasn't following the dose, it can't say when it ended.
        var wasFollowing = state != STATE_CHECKING && state != STATE_NOT_SURE && state != STATE_CANT_TELL;
        finishedAt = wasFollowing ? Time.now() : null;
        outcome = result;
        why = reason;
        // A used offer may have given something, so that one doesn't invite another go.
        canChange = "refused".equals(result) && !"used".equals(reason);
        setState(STATE_ENDED);
    }

    private function block(reason as String?, isAboutOffer as Boolean) as Void {
        why = reason;
        canChange = isAboutOffer;
        setState(STATE_BLOCKED);
    }

    // Every change of screen goes through here, so that nothing is left over from the one before.
    private function setState(next as BolusState) as Void {
        if (next != STATE_DOSE && next != STATE_CONFIRM) {
            _offerId = null;
        }
        upPressed = false;
        if (next == state) {
            return;
        }
        state = next;
        _isShown = false;
        if (next == STATE_ENDED && ("delivered".equals(outcome) || "carbsOnly".equals(outcome))) {
            _buzz.invoke(:done);
        } else if (next == STATE_ENDED || next == STATE_BLOCKED || next == STATE_NO_PHONE
            || next == STATE_NOT_SURE || next == STATE_CANT_TELL) {
            _buzz.invoke(:warning);
        }
    }

    // Call after drawing. A settled dose is forgotten only once its result has been on screen.
    function onShown() as Void {
        _isShown = true;
        if (state == STATE_ENDED) {
            forgetDose();
        }
    }

    private function forgetDose() as Void {
        if (_sentId != null) {
            _sentId = null;
            Storage.deleteValue("dose");
        }
    }

    // Returns false if it couldn't be saved, such as when the watch is full.
    function store(key as String, value as Storage.ValueType) as Boolean {
        try {
            Storage.setValue(key, value);
            return true;
        } catch (e) {
            return false;
        }
    }

    // MARK: Reading messages

    // A whole number, or null if it isn't there or is something else.
    private function wholeNumber(msg as Dictionary, key as String) as Number? {
        var v = msg[key];
        if (v instanceof Number) {
            return v as Number;
        }
        // iOS integers are 64-bit. One that doesn't fit in 32 would change value.
        if (v instanceof Long && (v as Long).toNumber().toLong() == v) {
            return (v as Long).toNumber();
        }
        return null;
    }

    // A whole number from 0 to `most`. Anything outside that is a fault, and counts as missing.
    private function numberUpTo(msg as Dictionary, key as String, most as Number) as Number? {
        var number = wholeNumber(msg, key);
        return (number != null && number >= 0 && number <= most) ? number : null;
    }

    private function text(msg as Dictionary, key as String) as String? {
        var v = msg[key];
        return (v instanceof String) ? v as String : null;
    }

    private function orZero(number as Number?) as Number {
        return (number == null) ? 0 : number;
    }
}
