import Toybox.Application.Storage;
import Toybox.Lang;
import Toybox.Test;
import Toybox.WatchUi;

// Run with `Garmin/build.sh test`. None of this is in the app for the watch.

// A Model with a clock the test moves, and a record of everything it sent.
(:simulator)
class Bench {
    var now as Number = 1000;
    var sent as Array<Dictionary> = [];
    var buzzes as Array<Symbol> = [];
    var closed as Boolean = false;
    var model as Model;

    // Starts with nothing saved, as on a first run.
    function initialize() {
        Storage.clearValues();
        model = new Model(method(:clock), method(:send), method(:buzz));
    }

    function clock() as Number {
        return now;
    }

    function send(msg as Dictionary) as Void {
        sent.add(msg);
    }

    function buzz(kind as Symbol) as Void {
        buzzes.add(kind);
    }

    function close() as Void {
        closed = true;
    }

    // Closes the app and opens it again. What was saved stays.
    function reopen() as Void {
        sent = [];
        buzzes = [];
        model = new Model(method(:clock), method(:send), method(:buzz));
        model.start();
    }

    function press(key as Symbol) as Void {
        model.onShown();
        if (!model.onButton(key)) {
            closed = true;
        }
    }

    // Lets time pass, half a second at a time as the app does.
    function wait(ms as Number) as Void {
        var end = now + ms;
        while (now < end) {
            now = (end - now > 500) ? now + 500 : end;
            model.onTick(now);
        }
    }

    function count(type as String) as Number {
        var n = 0;
        for (var i = 0; i < sent.size(); i++) {
            if (type.equals(sent[i]["t"])) {
                n += 1;
            }
        }
        return n;
    }

    function last() as Dictionary {
        return sent[sent.size() - 1];
    }

    // A good status, for the ask that is open. The test can change it before replying.
    function status() as Dictionary {
        return {
            "t" => "status", "n" => last()["n"], "bg" => 140, "trend" => "Flat", "age" => 120, "mmol" => 1,
            "iob" => 120, "step" => 5, "maxcu" => 1000, "maxg" => 100, "ok" => 1
        };
    }

    function replyOffer(id as String, g as Number, cu as Number) as Void {
        model.onReply({ "t" => "offer", "id" => id, "g" => g, "cu" => cu, "ttl" => 60 });
    }

    function replyResult(id as String, s as String, dose as Number) as Void {
        model.onReply({ "t" => "result", "id" => id, "s" => s, "g" => 45, "cu" => 420, "done" => dose });
    }

    // To the carbs screen, with 45 g chosen.
    function toCarbs() as Void {
        model.start();
        model.onReply(status());
        for (var i = 0; i < 9; i++) {
            press(:up);
        }
    }

    // To the dose screen, with 4.2 U offered for 45 g as offer "A".
    function toDose() as Void {
        toCarbs();
        press(:start);
        replyOffer("A", 45, 420);
        model.onShown();
    }

    function toConfirm() as Void {
        toDose();
        press(:start);
        model.onShown();
    }

    // Sends the dose.
    function toSending() as Void {
        toConfirm();
        press(:up);
        press(:start);
    }

    function toDelivering() as Void {
        toSending();
        model.onSent(last());
        replyResult("A", "delivering", 180);
    }

    function toStopAsk() as Void {
        toDelivering();
        press(:back);
    }

    function expectState(expected as BolusState) as Void {
        Test.assertEqualMessage(model.state as Number, expected as Number, "state is " + model.state + ", expected " + expected);
    }

    function expectCount(type as String, expected as Number) as Void {
        var n = count(type);
        Test.assertEqualMessage(n, expected, type + " sent " + n + " times, expected " + expected);
    }

    function savedId() as String? {
        var saved = Storage.getValue("dose") as Dictionary?;
        return (saved == null) ? null : saved["id"] as String?;
    }
}

// MARK: Confirming

(:test, :simulator)
function confirmNeedsUpThenStart(logger as Test.Logger) as Boolean {
    var startAlone = new Bench();
    startAlone.toConfirm();
    startAlone.press(:start);
    startAlone.press(:start);
    startAlone.expectCount("give", 0);

    var upTwice = new Bench();
    upTwice.toConfirm();
    upTwice.press(:up);
    upTwice.press(:up);
    upTwice.expectCount("give", 0);

    var startThenUp = new Bench();
    startThenUp.toConfirm();
    startThenUp.press(:start);
    startThenUp.press(:up);
    startThenUp.expectCount("give", 0);
    startThenUp.expectState(STATE_CONFIRM);

    var right = new Bench();
    right.toConfirm();
    right.press(:up);
    right.press(:start);
    right.expectCount("give", 1);
    var give = right.last();
    Test.assert("A".equals(give["id"]) && give["g"] == 45 && give["cu"] == 420);
    return true;
}

(:test, :simulator)
function confirmTimesOut(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toConfirm();
    b.press(:up);
    b.wait(9999);
    b.expectState(STATE_CONFIRM);
    b.wait(1);
    b.expectState(STATE_DOSE);
    b.press(:start);
    b.expectState(STATE_CONFIRM);
    b.press(:start);
    b.expectCount("give", 0);
    b.press(:up);
    b.press(:start);
    b.expectCount("give", 1);
    return true;
}

// The clock is also checked when a button is pressed, in case the ticks are late.
(:test, :simulator)
function lateStartDoesNotSend(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toConfirm();
    b.press(:up);
    b.now += 10000;
    b.press(:start);
    b.expectCount("give", 0);
    b.expectState(STATE_DOSE);

    // A late UP was meant for the confirm screen, so it doesn't change the dose either.
    b.press(:start);
    b.now += 10000;
    b.press(:up);
    b.expectState(STATE_DOSE);
    Test.assertEqual(b.model.centiunits, 420);
    return true;
}

// Beta uses this to tell whether the message was held up on its way.
(:test, :simulator)
function giveSaysHowLongTheOfferWaited(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toCarbs();
    b.press(:start);
    b.wait(4000); // waiting for the offer doesn't count
    b.replyOffer("A", 45, 420);
    b.wait(7900);
    b.press(:start);
    b.press(:up);
    b.press(:start);
    b.expectCount("give", 1);
    Test.assertEqual(b.last()["w"], 7);

    // A new offer starts the count again.
    var second = new Bench();
    second.toDose();
    second.wait(60000);
    second.replyOffer("B", 45, 420);
    second.wait(2000);
    second.press(:start);
    second.press(:up);
    second.press(:start);
    Test.assertEqual(second.last()["id"], "B");
    Test.assertEqual(second.last()["w"], 2);
    return true;
}

(:test, :simulator)
function giveIsSentOnce(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toConfirm();
    b.press(:up);
    for (var i = 0; i < 5; i++) {
        b.press(:start);
    }
    b.expectCount("give", 1);
    return true;
}

// Everything that could tempt it to send again.
(:test, :simulator)
function nothingSendsGiveAgain(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toSending();
    var give = b.last();
    b.model.onSendFailed(give);
    b.expectState(STATE_SENDING);
    b.replyOffer("A", 45, 420); // the same offer, delivered twice
    b.wait(20000);
    b.press(:up);
    b.press(:start);
    b.replyResult("A", "delivering", 100);
    b.press(:up);
    b.press(:start);
    b.wait(40000);
    b.press(:up);
    b.press(:start);
    b.expectCount("give", 1);
    b.reopen();
    b.wait(60000);
    b.press(:up);
    b.press(:start);
    b.expectCount("give", 0);
    b.expectCount("offer", 0);
    return true;
}

(:test, :simulator)
function leavingConfirmClearsTheUp(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toConfirm();
    b.press(:up);
    b.press(:back);
    b.expectState(STATE_DOSE);
    b.press(:start);
    b.press(:start);
    b.expectCount("give", 0);

    // DOWN between the two isn't UP then START.
    b.press(:up);
    b.press(:down);
    b.press(:start);
    b.expectCount("give", 0);
    b.expectState(STATE_CONFIRM);
    return true;
}

// A press can only be about what was on screen when it was made.
(:test, :simulator)
function pressesWaitForTheScreen(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toCarbs();
    b.press(:start);
    b.replyOffer("A", 45, 420);
    b.model.onButton(:start); // the offer hasn't been drawn
    b.expectState(STATE_DOSE);
    b.model.onShown();
    b.model.onButton(:up);
    b.model.onButton(:start); // the changed dose hasn't been drawn
    b.expectState(STATE_DOSE);
    b.model.onShown();
    b.model.onButton(:start);
    b.expectState(STATE_CONFIRM);
    b.model.onButton(:up);
    b.model.onButton(:start);
    b.expectState(STATE_CONFIRM);
    Test.assert(!b.model.upPressed);
    b.expectCount("give", 0);
    b.model.onShown();
    b.model.onButton(:up);
    b.model.onButton(:start);
    b.expectCount("give", 1);
    return true;
}

// Such as a call or a notification.
(:test, :simulator)
function beingCoveredCancelsConfirm(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toConfirm();
    b.press(:up);
    b.model.onCovered();
    b.expectState(STATE_DOSE);
    b.press(:start);
    b.press(:start);
    b.expectCount("give", 0);

    var delivering = new Bench();
    delivering.toDelivering();
    delivering.model.onCovered();
    delivering.expectState(STATE_DELIVERING);
    return true;
}

(:test, :simulator)
function sendsExactlyTheDoseOnScreen(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toDose();
    b.press(:down);
    b.press(:down);
    b.press(:down);
    b.press(:start);
    Test.assertEqual(b.model.centiunits, 405);
    b.press(:up); // on the confirm screen UP must not change the dose
    Test.assertEqual(b.model.centiunits, 405);
    b.press(:start);
    Test.assertEqual(b.last()["cu"], 405);
    Test.assertEqual(b.model.centiunits, 405);
    b.replyResult("A", "delivering", 100); // carries another dose size; the screen keeps the one sent
    Test.assertEqual(b.model.centiunits, 405);
    return true;
}

(:test, :simulator)
function savesTheDoseBeforeSending(logger as Test.Logger) as Boolean {
    var b = new SavedWhenSentBench();
    b.toSending();
    Test.assert(b.wasSaved);
    var saved = Storage.getValue("dose") as Dictionary;
    Test.assert("A".equals(saved["id"]) && saved["g"] == 45 && saved["cu"] == 420);
    return true;
}

// Looks at what is saved at the moment `give` is sent.
(:simulator)
class SavedWhenSentBench extends Bench {
    var wasSaved as Boolean = false;

    function initialize() {
        Bench.initialize();
    }

    function send(msg as Dictionary) as Void {
        if ("give".equals(msg["t"])) {
            wasSaved = "A".equals(savedId());
        }
        Bench.send(msg);
    }
}

(:simulator)
class FullStorageModel extends Model {
    function initialize(b as Bench) {
        Model.initialize(b.method(:clock), b.method(:send), b.method(:buzz));
    }

    function store(key as String, value as Storage.ValueType) as Boolean {
        return !"dose".equals(key) && Model.store(key, value);
    }
}

(:test, :simulator)
function notSentIfItCannotBeSaved(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.model = new FullStorageModel(b);
    b.toSending();
    b.expectCount("give", 0);
    b.expectState(STATE_ENDED);
    Test.assertEqual(b.model.outcome, "refused");
    Test.assertEqual(b.model.why, "notSavedOnWatch");
    return true;
}

(:test, :simulator)
function nothingToGiveCannotBeConfirmed(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.model.start();
    b.model.onReply(b.status());
    b.press(:start);
    b.replyOffer("A", 0, 0);
    b.press(:start);
    b.expectState(STATE_DOSE);

    // Carbs alone can be.
    var carbs = new Bench();
    carbs.toCarbs();
    carbs.press(:start);
    carbs.replyOffer("A", 45, 0);
    carbs.press(:start);
    carbs.expectState(STATE_CONFIRM);
    carbs.press(:up);
    carbs.press(:start);
    Test.assertEqual(carbs.last()["cu"], 0);
    carbs.model.onReply({ "t" => "result", "id" => "A", "s" => "carbsOnly", "g" => 45, "cu" => 0, "done" => 0 });
    carbs.expectState(STATE_ENDED);
    return true;
}

// MARK: Choosing

(:test, :simulator)
function gramsStayInRange(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.model.start();
    var status = b.status();
    status["maxg"] = 17;
    b.model.onReply(status);
    b.press(:down);
    Test.assertEqual(b.model.grams, 0);
    b.press(:up);
    Test.assertEqual(b.model.grams, 5);
    for (var i = 0; i < 5; i++) {
        b.press(:up);
    }
    Test.assertEqual(b.model.grams, 15);
    b.press(:down);
    Test.assertEqual(b.model.grams, 10);
    return true;
}

(:test, :simulator)
function unitsUseTheStep(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.model.start();
    var status = b.status();
    status["step"] = 10;
    status["maxcu"] = 45;
    b.model.onReply(status);
    b.press(:start);
    b.replyOffer("A", 0, 20);
    b.press(:up);
    Test.assertEqual(b.model.centiunits, 30);
    b.press(:up);
    b.press(:up);
    b.press(:up);
    Test.assertEqual(b.model.centiunits, 40);
    for (var i = 0; i < 9; i++) {
        b.press(:down);
    }
    Test.assertEqual(b.model.centiunits, 0);
    return true;
}

// Beta doesn't cut its suggestion to max bolus, so the watch starts at the most it can ask for.
(:test, :simulator)
function suggestionOverMaxStartsAtMax(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toCarbs();
    b.press(:start);
    b.replyOffer("A", 45, 1235);
    Test.assertEqual(b.model.centiunits, 1000);
    Test.assertEqual(b.model.suggested, 1235);
    return true;
}

(:test, :simulator)
function changingGramsDropsTheOffer(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toDose();
    b.press(:back);
    b.expectState(STATE_CARBS);
    b.press(:up);
    b.press(:start);
    b.expectCount("offer", 2);
    Test.assertEqual(b.last()["g"], 50);
    b.expectState(STATE_ASKING_OFFER);
    b.replyOffer("A", 45, 420); // the old offer again
    b.expectState(STATE_ASKING_OFFER);
    b.replyOffer("B", 50, 460);
    b.expectState(STATE_DOSE);
    b.press(:start);
    b.press(:up);
    b.press(:start);
    Test.assert("B".equals(b.last()["id"]) && b.last()["g"] == 50 && b.last()["cu"] == 460);
    return true;
}

(:test, :simulator)
function offerRunsOut(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toDose();
    b.wait(59999);
    b.expectState(STATE_DOSE);
    b.wait(1);
    b.expectState(STATE_ASKING_OFFER);
    b.expectCount("offer", 2);
    b.press(:start);
    b.press(:up);
    b.press(:start);
    b.expectCount("give", 0);
    b.replyOffer("B", 45, 380);
    b.expectState(STATE_DOSE);
    Test.assertEqual(b.model.centiunits, 380);
    return true;
}

(:test, :simulator)
function offerRunsOutDuringConfirm(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toDose();
    b.wait(55000);
    b.press(:start);
    b.press(:up);
    b.now += 5000;
    b.press(:start);
    b.expectCount("give", 0);
    b.expectState(STATE_ASKING_OFFER);
    b.replyOffer("B", 45, 380);
    b.press(:start);
    b.press(:start); // the earlier UP doesn't count for the new offer
    b.expectCount("give", 0);
    return true;
}

(:test, :simulator)
function offerRepliesOutOfTurnAreIgnored(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toCarbs();
    b.replyOffer("X", 45, 900); // nothing was asked
    b.model.onReply({ "t" => "no", "why" => "off" });
    b.expectState(STATE_CARBS);
    b.press(:start);
    b.replyOffer("A", 45, 420);
    b.replyOffer("X", 45, 900); // a second answer
    b.model.onReply({ "t" => "no", "why" => "off" });
    b.expectState(STATE_DOSE);
    Test.assertEqual(b.model.centiunits, 420);
    return true;
}

(:test, :simulator)
function betaSaysNoToAnOffer(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toCarbs();
    b.press(:start);
    b.model.onReply({ "t" => "no", "why" => "maxCarbs" });
    b.expectState(STATE_BLOCKED);
    Test.assertEqual(b.model.why, "maxCarbs");
    b.press(:back);
    b.expectState(STATE_ASKING_STATUS);
    b.model.onReply(b.status());
    b.expectState(STATE_CARBS);
    Test.assertEqual(b.model.grams, 45);
    return true;
}

// MARK: Status

(:test, :simulator)
function onlyTheOpenStatusCounts(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.model.start();
    var old = b.status();
    old["n"] = (old["n"] as Number) - 1;
    b.model.onReply(old);
    b.expectState(STATE_ASKING_STATUS);
    var noNumber = b.status();
    noNumber.remove("n");
    b.model.onReply(noNumber);
    b.expectState(STATE_ASKING_STATUS);
    var asLong = b.status();
    asLong["n"] = (asLong["n"] as Number).toLong(); // as iOS sends it
    asLong["step"] = 5l;
    b.model.onReply(asLong);
    b.expectState(STATE_CARBS);

    var before = b.sent[0]["n"] as Number;
    b.reopen();
    Test.assert((b.last()["n"] as Number) > before);
    return true;
}

(:test, :simulator)
function silenceOrSendErrorIsNoPhone(logger as Test.Logger) as Boolean {
    var silent = new Bench();
    silent.model.start();
    silent.wait(9999);
    silent.expectState(STATE_ASKING_STATUS);
    silent.wait(1);
    silent.expectState(STATE_NO_PHONE);
    silent.model.onReply(silent.status()); // too late
    silent.expectState(STATE_NO_PHONE);

    var error = new Bench();
    error.model.start();
    error.model.onSendFailed(error.last());
    error.expectState(STATE_NO_PHONE);

    var offer = new Bench();
    offer.toCarbs();
    offer.press(:start);
    offer.wait(10000);
    offer.expectState(STATE_NO_PHONE);
    offer.replyOffer("A", 45, 420);
    offer.expectState(STATE_NO_PHONE);

    // The error is for a status that has since been answered.
    var late = new Bench();
    late.model.start();
    var ask = late.last();
    late.model.onReply(late.status());
    late.model.onSendFailed(ask);
    late.expectState(STATE_CARBS);
    return true;
}

(:test, :simulator)
function noPhoneCanTryAgain(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toCarbs();
    b.press(:start);
    b.wait(10000);
    b.expectState(STATE_NO_PHONE);
    b.press(:start);
    b.expectState(STATE_ASKING_STATUS);
    b.expectCount("status", 2);
    b.replyOffer("A", 45, 420); // the answer to the offer that was given up on
    b.expectState(STATE_ASKING_STATUS);
    b.model.onReply(b.status());
    b.expectState(STATE_CARBS);
    Test.assertEqual(b.model.grams, 45);
    b.expectCount("give", 0);

    var closing = new Bench();
    closing.model.start();
    closing.wait(10000);
    closing.press(:up);
    closing.expectState(STATE_NO_PHONE);
    closing.press(:back);
    Test.assert(closing.closed);
    return true;
}

(:test, :simulator)
function missingFiguresMeanNoDosing(logger as Test.Logger) as Boolean {
    var keys = ["bg", "age", "step", "maxcu", "maxg", "ok"];
    for (var i = 0; i < keys.size(); i++) {
        var b = new Bench();
        b.model.start();
        var status = b.status();
        status.remove(keys[i]);
        b.model.onReply(status);
        Test.assertEqualMessage(b.model.state as Number, STATE_BLOCKED as Number, "without " + keys[i]);
    }
    var zero = new Bench();
    zero.model.start();
    var noStep = zero.status();
    noStep["step"] = 0;
    zero.model.onReply(noStep);
    zero.expectState(STATE_BLOCKED);
    zero.press(:start);
    zero.expectCount("offer", 0);
    return true;
}

(:test, :simulator)
function absurdFiguresAreMissing(logger as Test.Logger) as Boolean {
    var bad = [
        ["maxcu", -1], ["maxcu", 50000], ["maxg", -5], ["maxg", 99999], ["step", -5], ["step", 5000],
        ["bg", -3], ["bg", 40000], ["age", -20]
    ] as Array<Array>;
    for (var i = 0; i < bad.size(); i++) {
        var b = new Bench();
        b.model.start();
        var status = b.status();
        status[bad[i][0]] = bad[i][1];
        b.model.onReply(status);
        var label = bad[i][0] + " " + bad[i][1];
        Test.assertEqualMessage(b.model.state as Number, STATE_BLOCKED as Number, label);
        Test.assertEqualMessage(b.model.why, "noData", label);
    }

    var iob = new Bench();
    iob.model.start();
    var odd = iob.status();
    odd["iob"] = 123456;
    iob.model.onReply(odd);
    iob.expectState(STATE_CARBS);
    Test.assert(iob.model.iob == null);

    var doses = [-5, 50000];
    for (var i = 0; i < doses.size(); i++) {
        var offer = new Bench();
        offer.toCarbs();
        offer.press(:start);
        offer.replyOffer("A", 45, doses[i]);
        offer.expectState(STATE_BLOCKED);
        Test.assertEqual(offer.model.why, "noData");
        Test.assertEqual(offer.model.suggested, 0);
    }

    var result = new Bench();
    result.toDelivering();
    result.replyResult("A", "endedEarly", -50);
    Test.assertEqual(result.model.done, 180);
    return true;
}

(:test, :simulator)
function glucoseGrowsOldOnScreen(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.model.start();
    var status = b.status();
    status["age"] = 590;
    b.model.onReply(status);
    b.wait(10999);
    b.expectState(STATE_CARBS);
    Test.assertEqual(b.model.glucoseAge(), 600);
    b.wait(1);
    b.expectState(STATE_BLOCKED);
    Test.assertEqual(b.model.why, "oldGlucose");

    // Also with a dose one press from being sent.
    var confirming = new Bench();
    confirming.model.start();
    var nearly = confirming.status();
    nearly["age"] = 595;
    confirming.model.onReply(nearly);
    confirming.press(:up);
    confirming.press(:start);
    confirming.replyOffer("A", 5, 50);
    confirming.press(:start);
    confirming.press(:up);
    confirming.now += 6000;
    confirming.press(:start);
    confirming.expectCount("give", 0);
    confirming.expectState(STATE_BLOCKED);
    return true;
}

// MARK: After sending

(:test, :simulator)
function silenceIsNotSure(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toSending();
    b.wait(9999);
    b.expectState(STATE_SENDING);
    b.wait(1);
    b.expectState(STATE_NOT_SURE);
    b.press(:start);
    b.press(:up);
    b.press(:start);
    b.expectState(STATE_NOT_SURE);
    b.expectCount("offer", 1);
    Test.assertEqual(b.savedId(), "A");
    var asked = b.count("outcome");
    b.wait(15000);
    Test.assertEqual(b.count("outcome"), asked + 3);

    // Closing and opening doesn't unlock it.
    b.press(:back);
    Test.assert(b.closed);
    b.reopen();
    b.expectState(STATE_CHECKING);
    b.wait(60000);
    b.expectState(STATE_NOT_SURE);
    b.press(:start);
    b.expectState(STATE_NOT_SURE);
    b.expectCount("offer", 0);
    b.expectCount("status", 0);
    Test.assertEqual(b.savedId(), "A");
    return true;
}

// The pump can take over 10 s to accept a dose. Asking first means "Not sure" isn't shown for a dose Beta has.
(:test, :simulator)
function sendingAsksOnceBeforeNotSure(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toSending();
    b.wait(4999);
    b.expectCount("outcome", 0);
    b.wait(1);
    b.expectCount("outcome", 1);
    Test.assertEqual(b.last()["id"], "A");
    b.wait(4999);
    b.expectCount("outcome", 1);
    b.expectState(STATE_SENDING);
    b.replyResult("A", "working", 0);
    b.expectState(STATE_WORKING);
    b.wait(20000);
    b.expectState(STATE_WORKING);
    b.replyResult("A", "delivering", 0);
    b.expectState(STATE_DELIVERING);
    b.expectCount("give", 1);
    return true;
}

(:test, :simulator)
function reopenAsksFirst(logger as Test.Logger) as Boolean {
    var answers = ["notFound", "unknown"];
    for (var i = 0; i < answers.size(); i++) {
        var b = new Bench();
        b.toSending();
        b.reopen();
        Test.assertEqual(b.sent.size(), 1);
        Test.assert("outcome".equals(b.sent[0]["t"]) && "A".equals(b.sent[0]["id"]));
        Test.assertEqual(b.model.centiunits, 420);
        Test.assertEqual(b.model.grams, 45);

        b.model.onReply({ "t" => "result", "id" => "A", "s" => answers[i] });
        b.expectState(STATE_CANT_TELL);
        b.press(:up);
        b.expectState(STATE_CANT_TELL);
        b.wait(20000);
        b.expectState(STATE_CANT_TELL);
        Test.assertEqual(b.savedId(), "A");
        b.expectCount("status", 0);
        b.press(:start);
        Test.assert(b.savedId() == null);
        b.expectState(STATE_ASKING_STATUS);
        Test.assertEqual(b.model.grams, 0);
        b.model.onReply(b.status());
        b.expectState(STATE_CARBS);
    }
    return true;
}

// START may already be on its way down when Beta's "don't know" arrives.
(:test, :simulator)
function unlockNeedsTheScreenToHaveBeenSeen(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toSending();
    b.replyResult("A", "unknown", 0);
    b.model.onButton(:start);
    b.expectState(STATE_CANT_TELL);
    Test.assertEqual(b.savedId(), "A");
    b.press(:start);
    b.expectState(STATE_ASKING_STATUS);
    return true;
}

// Closed and reopened at every stage after sending: the dose is always asked about first.
(:test, :simulator)
function reopenAtEveryStage(logger as Test.Logger) as Boolean {
    var stages = ["working", "delivering", "unknown", "notFound"];
    for (var i = 0; i < stages.size(); i++) {
        var b = new Bench();
        b.toSending();
        b.replyResult("A", stages[i], 0);
        b.model.onShown();
        b.reopen();
        Test.assertEqualMessage(b.sent[0]["t"], "outcome", stages[i]);
        b.expectState(STATE_CHECKING);
        b.replyResult("A", "delivered", 420);
        b.expectState(STATE_ENDED);
        Test.assert(b.model.finishedAt == null); // it may have ended long ago
    }

    var stopping = new Bench();
    stopping.toStopAsk();
    stopping.press(:start);
    stopping.reopen();
    stopping.expectCount("outcome", 1);

    // Before sending there is nothing to ask about.
    var confirming = new Bench();
    confirming.toConfirm();
    confirming.press(:up);
    confirming.reopen();
    confirming.expectCount("outcome", 0);
    confirming.expectCount("status", 1);
    return true;
}

(:test, :simulator)
function resultIsKeptUntilShown(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toDelivering();
    b.replyResult("A", "delivered", 420);
    Test.assertEqual(b.savedId(), "A");
    b.model.onShown();
    Test.assert(b.savedId() == null);
    b.reopen();
    b.expectCount("status", 1);
    return true;
}

(:test, :simulator)
function finalResultsStay(logger as Test.Logger) as Boolean {
    var finals = ["delivered", "stopped", "endedEarly", "carbsOnly", "refused", "carbsNotBolus"];
    for (var i = 0; i < finals.size(); i++) {
        var b = new Bench();
        b.toDelivering();
        b.replyResult("A", finals[i], 180);
        b.expectState(STATE_ENDED);
        b.replyResult("A", "delivering", 200); // late, before it has been drawn
        b.model.onShown();
        b.replyResult("A", "working", 0);
        b.replyResult("A", "unknown", 0);
        b.replyResult("A", finals[i], 180);
        b.wait(60000);
        b.expectState(STATE_ENDED);
        Test.assertEqual(b.model.outcome, finals[i]);
        Test.assertEqualMessage(b.buzzes.size(), 1, finals[i] + " buzzes once");
        Test.assert(b.buzzes[0] == ((finals[i].equals("delivered") || finals[i].equals("carbsOnly")) ? :done : :warning));
        b.expectCount("outcome", 0);
    }
    return true;
}

(:test, :simulator)
function unknownCanBecomeCertain(logger as Test.Logger) as Boolean {
    var finals = ["delivered", "stopped", "endedEarly", "carbsOnly", "refused", "carbsNotBolus"];
    for (var i = 0; i < finals.size(); i++) {
        var b = new Bench();
        b.toDelivering();
        b.replyResult("A", "unknown", 200);
        b.expectState(STATE_CANT_TELL);
        b.replyResult("A", "delivering", 220); // late: Beta has already lost track of it
        b.replyResult("A", "working", 0);
        b.expectState(STATE_CANT_TELL);
        var asked = b.count("outcome");
        b.wait(10000);
        Test.assertEqual(b.count("outcome"), asked + 2);
        b.replyResult("A", finals[i], 420);
        b.expectState(STATE_ENDED);
        Test.assertEqual(b.model.outcome, finals[i]);
    }
    return true;
}

(:test, :simulator)
function otherDosesAreIgnored(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.replyResult("A", "delivered", 420); // nothing was sent
    b.toSending();
    b.replyResult("B", "delivered", 420);
    b.expectState(STATE_SENDING);
    b.model.onReply({ "t" => "result", "s" => "delivered" });
    b.expectState(STATE_SENDING);

    // Once acknowledged, the old dose is no longer followed.
    b.replyResult("A", "unknown", 0);
    b.press(:start);
    b.replyResult("A", "delivered", 420);
    b.expectState(STATE_ASKING_STATUS);
    return true;
}

(:test, :simulator)
function quietDeliveryIsAskedAbout(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toDelivering();
    b.wait(9999);
    b.expectCount("outcome", 0);
    b.wait(1);
    b.expectCount("outcome", 1);
    b.wait(5000);
    b.expectCount("outcome", 2);
    b.replyResult("A", "delivering", 250);
    b.expectState(STATE_DELIVERING);
    b.wait(9999);
    b.expectCount("outcome", 2);
    b.wait(20000);
    b.expectState(STATE_DELIVERING);
    b.wait(1);
    b.expectState(STATE_NOT_SURE);
    b.replyResult("A", "delivering", 300);
    b.expectState(STATE_DELIVERING);
    return true;
}

// `done` is the least given, so an older message can't lower it.
(:test, :simulator)
function givenNeverGoesDown(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toDelivering();
    b.replyResult("A", "delivering", 300);
    b.replyResult("A", "delivering", 180);
    Test.assertEqual(b.model.done, 300);
    b.replyResult("A", "working", 0);
    b.expectState(STATE_DELIVERING);
    b.replyResult("A", "delivering", 9000);
    Test.assertEqual(b.model.done, 420);
    b.replyResult("A", "unknown", 100);
    Test.assertEqual(b.model.done, 420);
    return true;
}

// An ending comes from the pump's own record, so its amount replaces the estimates before it.
(:test, :simulator)
function anEndingSaysHowMuch(logger as Test.Logger) as Boolean {
    var finals = ["stopped", "endedEarly", "delivered"];
    for (var i = 0; i < finals.size(); i++) {
        var b = new Bench();
        b.toDelivering();
        b.replyResult("A", "delivering", 300);
        b.replyResult("A", finals[i], 180);
        Test.assertEqual(b.model.done, 180);

        var over = new Bench();
        over.toDelivering();
        over.replyResult("A", finals[i], 900);
        Test.assertEqual(over.model.done, 420);

        var missing = new Bench();
        missing.toDelivering();
        missing.model.onReply({ "t" => "result", "id" => "A", "s" => finals[i] });
        Test.assertEqual(missing.model.done, 180);
    }
    return true;
}

// The message has to leave the watch, or closing the app could cancel it.
(:test, :simulator)
function backWaitsForTheMessageToLeave(logger as Test.Logger) as Boolean {
    var give = new Bench();
    give.toSending();
    var sentGive = give.last();
    give.press(:back);
    Test.assert(!give.closed);
    give.expectState(STATE_SENDING);
    give.model.onSent({ "t" => "offer", "g" => 45 }); // an older message
    give.press(:back);
    Test.assert(!give.closed);
    give.model.onSent(sentGive);
    give.press(:back);
    Test.assert(give.closed);

    var failed = new Bench();
    failed.toSending();
    failed.model.onSendFailed(failed.last());
    failed.press(:back);
    Test.assert(failed.closed);

    var stop = new Bench();
    stop.toStopAsk();
    stop.press(:start);
    stop.model.onSent(sentGive);
    stop.wait(2999);
    stop.press(:back);
    Test.assert(!stop.closed);
    stop.expectState(STATE_STOPPING);
    stop.wait(1);
    stop.press(:back);
    Test.assert(stop.closed);

    // The same rule on every other screen it can lead to.
    var screens = [STATE_NOT_SURE, STATE_CANT_TELL, STATE_ENDED] as Array<BolusState>;
    for (var i = 0; i < screens.size(); i++) {
        var b = new Bench();
        b.toDelivering();
        b.wait(29000);
        b.press(:back);
        b.press(:start);
        if (screens[i] == STATE_NOT_SURE) {
            b.wait(1000);
        } else {
            b.replyResult("A", screens[i] == STATE_ENDED ? "stopped" : "unknown", 200);
        }
        b.expectState(screens[i]);
        b.press(:back);
        Test.assert(!b.closed);
        b.model.onSent({ "t" => "stop", "id" => "A" });
        b.press(:back);
        Test.assert(b.closed);
    }
    return true;
}

(:test, :simulator)
function backAsksBeforeStopping(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toStopAsk();
    b.expectState(STATE_STOP_ASK);
    b.expectCount("stop", 0);
    b.replyResult("A", "delivering", 200); // news doesn't answer the question
    b.expectState(STATE_STOP_ASK);
    b.press(:start);
    b.press(:start);
    b.expectState(STATE_STOPPING);
    b.expectCount("stop", 1);
    Test.assertEqual(b.last()["id"], "A");
    b.replyResult("A", "delivered", 420); // it finished first
    b.expectState(STATE_ENDED);
    return true;
}

// BACK on "Stop it?" leaves the app, and the dose carries on.
(:test, :simulator)
function backTwiceLeavesTheDoseRunning(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toStopAsk();
    Test.assert(!b.closed);
    b.press(:back);
    Test.assert(b.closed);
    b.expectCount("stop", 0);
    Test.assertEqual(b.savedId(), "A");
    b.reopen();
    b.expectState(STATE_CHECKING);
    return true;
}

(:test, :simulator)
function stopItGoesAwayByItself(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toStopAsk();
    b.wait(5000);
    b.replyResult("A", "delivering", 200); // doesn't start the 10 s again
    b.wait(4999);
    b.expectState(STATE_STOP_ASK);
    b.wait(1);
    b.expectState(STATE_DELIVERING);
    b.expectCount("stop", 0);
    Test.assert(!b.closed);
    Test.assertEqual(b.savedId(), "A");
    return true;
}

// Beta can take over 10 s to answer a stop, and reports of the dose still arrive meanwhile.
(:test, :simulator)
function stoppingStaysUntilTheStopHasHadTime(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toStopAsk();
    b.press(:start);
    b.replyResult("A", "delivering", 200); // was already on its way
    b.expectState(STATE_STOPPING);
    Test.assertEqual(b.model.done, 200);
    b.wait(9500);
    b.expectCount("outcome", 0);
    b.wait(500);
    b.expectCount("outcome", 1);
    b.replyResult("A", "working", 0);
    b.replyResult("A", "delivering", 210);
    b.wait(4999);
    b.replyResult("A", "delivering", 220);
    b.expectState(STATE_STOPPING);
    b.wait(1);
    b.expectState(STATE_STOPPING); // time alone doesn't mean that it is still going in
    b.replyResult("A", "delivering", 220);
    b.expectState(STATE_DELIVERING);

    // So it can be stopped again.
    b.press(:back);
    b.press(:start);
    b.expectCount("stop", 2);
    b.replyResult("A", "stopped", 230);
    b.expectState(STATE_ENDED);

    var lost = new Bench();
    lost.toStopAsk();
    lost.press(:start);
    lost.replyResult("A", "unknown", 200);
    lost.expectState(STATE_CANT_TELL);

    var silent = new Bench();
    silent.toStopAsk();
    silent.press(:start);
    silent.wait(30000);
    silent.expectState(STATE_NOT_SURE);
    return true;
}

// A dose that goes quiet: Beta looks in the pump's history, gives up, and finds it there later.
(:test, :simulator)
function quietThenUnknownThenEnded(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toDelivering();
    b.wait(10000);
    b.replyResult("A", "delivering", 180);
    b.wait(2000);
    b.replyResult("A", "unknown", 180);
    b.expectState(STATE_CANT_TELL);
    var asked = b.count("outcome");
    b.wait(180000); // minutes later it is still asking
    b.expectState(STATE_CANT_TELL);
    Test.assertEqual(b.count("outcome"), asked + 36);
    b.replyResult("A", "endedEarly", 250);
    b.expectState(STATE_ENDED);
    Test.assertEqual(b.model.done, 250);
    return true;
}

// The watch's millisecond clock goes past the largest number after 25 days and carries on from the smallest.
(:test, :simulator)
function longRunningWatchStillAsks(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.now = -2147483647;
    b.toSending();
    b.wait(15000);
    b.expectState(STATE_NOT_SURE);
    b.expectCount("outcome", 3);

    var crossing = new Bench();
    crossing.now = 2147483000;
    crossing.toConfirm();
    crossing.press(:up);
    crossing.now = crossing.now + 9000;
    crossing.model.onTick(crossing.now);
    crossing.expectState(STATE_CONFIRM);
    crossing.now = crossing.now + 1000;
    crossing.press(:start);
    crossing.expectState(STATE_DOSE);
    crossing.expectCount("give", 0);
    return true;
}

(:test, :simulator)
function refusedGoesBackToTheCarbs(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toSending();
    b.model.onReply({ "t" => "result", "id" => "A", "s" => "refused", "g" => 45, "cu" => 420, "done" => 0, "why" => "maxIOB" });
    Test.assertEqual(b.model.why, "maxIOB");
    b.press(:back);
    b.expectState(STATE_ASKING_STATUS);
    b.model.onReply(b.status());
    b.expectState(STATE_CARBS);
    Test.assertEqual(b.model.grams, 45);
    b.press(:start);
    b.expectCount("offer", 2);
    b.expectCount("give", 1);

    // A used offer may have given something, so that one doesn't invite another go.
    var used = new Bench();
    used.toSending();
    used.model.onSent(used.last());
    used.model.onReply({ "t" => "result", "id" => "A", "s" => "refused", "why" => "used" });
    used.press(:back);
    Test.assert(used.closed);
    return true;
}

(:test, :simulator)
function nonsenseIsIgnored(logger as Test.Logger) as Boolean {
    var b = new Bench();
    var nonsense = [
        {}, { "t" => 5 }, { "t" => "hello" }, { "t" => "status" }, { "t" => "offer" }, { "t" => "offer", "id" => "Z", "g" => "45", "cu" => 420, "ttl" => 60 },
        { "t" => "result" },
        { "t" => "result", "id" => "A" }, { "t" => "result", "id" => "A", "s" => 1 },
        { "t" => "result", "id" => "A", "s" => "exploded" }
    ] as Array<Dictionary>;
    b.toCarbs();
    b.press(:start);
    for (var i = 0; i < nonsense.size(); i++) {
        b.model.onReply(nonsense[i]);
    }
    b.expectState(STATE_ASKING_OFFER);
    b.replyOffer("A", 45, 420);
    b.press(:start);
    b.press(:up);
    b.press(:start);
    for (var i = 0; i < nonsense.size(); i++) {
        b.model.onReply(nonsense[i]);
    }
    b.expectState(STATE_SENDING);
    b.model.onReply({ "t" => "result", "id" => "A", "s" => "delivering", "done" => "x" });
    b.expectState(STATE_DELIVERING);
    Test.assertEqual(b.model.done, 0);
    return true;
}

// An answer to the open ask that can't be used is missing data. It is never shown.
(:test, :simulator)
function unusableOffersAreMissingData(logger as Test.Logger) as Boolean {
    var offers = [
        { "t" => "offer", "id" => "Z", "g" => 45, "cu" => "9", "ttl" => 60 },
        { "t" => "offer", "id" => "Z", "g" => 45, "cu" => 420.5, "ttl" => 60 },
        { "t" => "offer", "id" => "Z", "g" => 45, "cu" => 420 },
        { "t" => "offer", "id" => "Z", "g" => 45, "cu" => 420, "ttl" => -1 },
        { "t" => "offer", "id" => 7, "g" => 45, "cu" => 420, "ttl" => 60 },
        { "t" => "offer", "id" => "Z", "g" => 45, "cu" => 99999999999l, "ttl" => 60 }
    ] as Array<Dictionary>;
    for (var i = 0; i < offers.size(); i++) {
        var b = new Bench();
        b.toCarbs();
        b.press(:start);
        b.model.onReply(offers[i]);
        b.expectState(STATE_BLOCKED);
        Test.assertEqual(b.model.why, "noData");
    }
    return true;
}

// MARK: Buttons and touch

(:simulator)
function keyEvent(key as WatchUi.Key) as WatchUi.KeyEvent {
    return new WatchUi.KeyEvent(key, WatchUi.PRESS_TYPE_ACTION);
}

(:simulator)
function click(buttons as Buttons, key as WatchUi.Key) as Void {
    buttons.onKeyPressed(keyEvent(key));
    buttons.onKey(keyEvent(key));
    buttons.onKeyReleased(keyEvent(key));
}

(:test, :simulator)
function touchDoesNothing(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toConfirm();
    b.press(:up);
    var buttons = new Buttons(b.model, b.method(:close));
    click(buttons, WatchUi.KEY_UP);
    var tap = new WatchUi.ClickEvent(130, 130, WatchUi.CLICK_TYPE_TAP);
    Test.assert(buttons.onTap(tap));
    Test.assert(buttons.onHold(tap));
    Test.assert(buttons.onRelease(tap));
    Test.assert(buttons.onSwipe(new WatchUi.SwipeEvent(WatchUi.SWIPE_UP)));
    // A swipe right reaches the app as BACK, but without the button having gone down.
    Test.assert(buttons.onKey(keyEvent(WatchUi.KEY_ESC)));
    b.expectState(STATE_CONFIRM);
    b.expectCount("give", 0);
    Test.assert(!b.closed);
    return true;
}

(:test, :simulator)
function holdingRepeatsWhileChoosing(logger as Test.Logger) as Boolean {
    var keys = [WatchUi.KEY_UP, WatchUi.KEY_DOWN] as Array<WatchUi.Key>;
    for (var k = 0; k < keys.size(); k++) {
        var b = new Bench();
        b.toCarbs();
        var buttons = new Buttons(b.model, b.method(:close));
        buttons.onKeyPressed(keyEvent(keys[k]));
        if (keys[k] == WatchUi.KEY_UP) {
            buttons.onKey(keyEvent(WatchUi.KEY_MENU)); // what the watch sends for a long UP
        }
        var changed = (b.model.grams - 45).abs();
        Test.assertEqual(changed, 5);
        for (var i = 0; i < 6; i++) {
            buttons.onHoldTick();
        }
        changed = (b.model.grams - 45).abs();
        Test.assertEqual(changed, 5 + 5 * (6 - Buttons.TICKS_BEFORE_REPEAT));
        buttons.onKeyReleased(keyEvent(keys[k]));
        buttons.onHoldTick();
        Test.assertEqual((b.model.grams - 45).abs(), changed);
    }
    return true;
}

(:test, :simulator)
function holdingUpOnConfirmIsOneUp(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.toConfirm();
    var buttons = new Buttons(b.model, b.method(:close));
    buttons.onKeyPressed(keyEvent(WatchUi.KEY_UP));
    buttons.onKey(keyEvent(WatchUi.KEY_MENU));
    for (var i = 0; i < 100; i++) {
        buttons.onHoldTick();
    }
    b.wait(10000); // back to the dose, with UP still down
    b.expectState(STATE_DOSE);
    for (var i = 0; i < 10; i++) {
        buttons.onHoldTick();
    }
    Test.assertEqual(b.model.centiunits, 420);
    Test.assert(!b.model.upPressed);
    return true;
}

// Something pressing on both sides of the watch is not a person confirming.
(:test, :simulator)
function squeezingBothButtonsDoesNotSend(logger as Test.Logger) as Boolean {
    var upFirst = new Bench();
    upFirst.toConfirm();
    var a = new Buttons(upFirst.model, upFirst.method(:close));
    a.onKeyPressed(keyEvent(WatchUi.KEY_UP));
    a.onKeyPressed(keyEvent(WatchUi.KEY_ENTER));
    a.onKey(keyEvent(WatchUi.KEY_ENTER));
    a.onKeyReleased(keyEvent(WatchUi.KEY_UP));
    a.onKeyReleased(keyEvent(WatchUi.KEY_ENTER));
    upFirst.expectCount("give", 0);

    var startFirst = new Bench();
    startFirst.toConfirm();
    var c = new Buttons(startFirst.model, startFirst.method(:close));
    c.onKeyPressed(keyEvent(WatchUi.KEY_ENTER));
    c.onKeyPressed(keyEvent(WatchUi.KEY_UP));
    c.onKeyReleased(keyEvent(WatchUi.KEY_ENTER));
    c.onKey(keyEvent(WatchUi.KEY_ENTER));
    startFirst.expectCount("give", 0);

    // One after the other works.
    click(a, WatchUi.KEY_UP);
    click(a, WatchUi.KEY_ENTER);
    upFirst.expectCount("give", 1);
    return true;
}

// A swipe right arrives as a finished press of BACK, with no sign of the button going down. Nor does anything else
// count without that, even before the first real press.
(:test, :simulator)
function onlyRealPressesCount(logger as Test.Logger) as Boolean {
    var keys = [WatchUi.KEY_ESC, WatchUi.KEY_UP, WatchUi.KEY_DOWN, WatchUi.KEY_ENTER] as Array<WatchUi.Key>;
    var b = new Bench();
    b.toDose();
    var buttons = new Buttons(b.model, b.method(:close));
    for (var i = 0; i < keys.size(); i++) {
        Test.assert(buttons.onKey(keyEvent(keys[i])));
        b.expectState(STATE_DOSE);
        Test.assertEqual(b.model.centiunits, 420);
    }
    Test.assert(!b.closed);
    return true;
}

(:test, :simulator)
function aLongHoldEnds(logger as Test.Logger) as Boolean {
    var b = new Bench();
    b.model.start();
    var status = b.status();
    status["maxg"] = 1000;
    b.model.onReply(status);
    var buttons = new Buttons(b.model, b.method(:close));
    buttons.onKeyPressed(keyEvent(WatchUi.KEY_UP));
    for (var i = 0; i < 100; i++) {
        buttons.onHoldTick();
    }
    var seconds = 10;
    var most = 5 + 5 * (seconds * 1000 / Buttons.TICK_MS - Buttons.TICKS_BEFORE_REPEAT);
    Test.assertEqual(b.model.grams, most);
    // UP is still down, so START doesn't count yet.
    buttons.onKeyPressed(keyEvent(WatchUi.KEY_ENTER));
    b.expectCount("offer", 0);

    // The watch may call a long UP the menu button when it is let go.
    var menu = new Bench();
    menu.toCarbs();
    var other = new Buttons(menu.model, menu.method(:close));
    other.onKeyPressed(keyEvent(WatchUi.KEY_UP));
    other.onKeyReleased(keyEvent(WatchUi.KEY_MENU));
    for (var i = 0; i < 10; i++) {
        other.onHoldTick();
    }
    Test.assertEqual(menu.model.grams, 50);
    return true;
}

// MARK: Words

(:test, :simulator)
function numbersReadCorrectly(logger as Test.Logger) as Boolean {
    Test.assertEqual(Words.units(420), "4.2");
    Test.assertEqual(Words.units(425), "4.25");
    Test.assertEqual(Words.units(405), "4.05");
    Test.assertEqual(Words.units(5), "0.05");
    Test.assertEqual(Words.units(1000), "10.0");
    Test.assertEqual(Words.units(0), "0");
    Test.assertEqual(Words.glucose(140, true), "7.8");
    Test.assertEqual(Words.glucose(140, false), "140");
    Test.assertEqual(Words.iob(124), "IOB 1.2");
    Test.assertEqual(Words.iob(-60), "IOB -0.6");
    Test.assertEqual(Words.iob(null), "IOB ?");
    Test.assertEqual(Words.age(59), "59 s ago");
    Test.assertEqual(Words.age(125), "2 min ago");
    return true;
}

(:test, :simulator)
function everyReasonHasItsOwnWords(logger as Test.Logger) as Boolean {
    var whys = [
        "off", "oldGlucose", "noLoop", "noData", "maxCarbs", "maxBolus", "maxIOB", "recentBolus", "pumpBusy",
        "unconfirmed", "expired", "used", "saveFailed", "badRequest", "notSavedOnWatch", "somethingNew", null
    ] as Array<String?>;
    var seen = {} as Dictionary<String, String?>;
    for (var i = 0; i < whys.size(); i++) {
        var lines = Words.reason(whys[i], "4.2 U", 45);
        var text = lines[0] + " " + lines[1];
        Test.assertMessage(!seen.hasKey(text), "same words twice: " + text);
        seen.put(text, whys[i]);
    }
    return true;
}
