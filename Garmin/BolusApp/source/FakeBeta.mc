import Toybox.Application.Storage;
import Toybox.Lang;
import Toybox.System;
import Toybox.Timer;
import Toybox.WatchUi;

// Answers in place of Link and the phone, in the simulator build only. It can't reach a phone or a pump.
//
// First it shows every screen in turn, for `Garmin/build.sh screens`. After the last one it goes on as a pretend Beta
// that takes any dose, so the buttons can be tried by hand. All its numbers are made up.
(:simulator)
class FakeBeta {
    private const SCREEN_MS = 1200;

    private var _screenNames as Array<String> = [
        "01-asking", "02-carbs", "03-asking-dose", "04-dose", "05-dose-changed", "06-dose-over-max", "07-confirm",
        "08-confirm-after-up", "09-confirm-two-decimals", "10-confirm-carbs-only", "11-correction",
        "12-confirm-correction", "13-nothing-to-give", "14-sending", "15-working", "16-delivering", "17-stop-it",
        "18-stopping", "19-delivered", "20-delivered-correction", "21-carbs-only-done", "22-stopped", "23-ended-early",
        "24-old-glucose", "25-no-phone", "26-not-sure", "27-not-sure-after-start", "28-cant-tell",
        "29-cant-tell-some-given", "30-checking-after-reopening", "31-stopped-amount-unknown",
        "32-delivering-just-begun",
        "40-no-dose-off", "41-no-dose-noLoop", "42-no-dose-noData", "43-no-dose-pumpBusy", "44-no-dose-unconfirmed",
        "45-no-dose-maxCarbs", "46-no-dose-saveFailed", "47-no-dose-somethingNew",
        "50-refused-maxIOB", "51-refused-maxBolus", "52-refused-recentBolus", "53-refused-expired",
        "54-refused-used", "55-refused-badRequest", "56-refused-notSavedOnWatch",
        "60-carbs-not-bolus-pumpBusy", "61-carbs-not-bolus-recentBolus", "62-carbs-not-bolus-expired",
        "70-mgdl-high-falling", "71-low-no-iob"
    ];
    private var _next as Number = 0;
    private var _isLive as Boolean = false;

    private var _model as Model;
    private var _screens as Screens;
    private var _buttons as Buttons;
    private var _timer as Timer.Timer = new Timer.Timer();
    private var _now as Number = 0;

    // What it answers with. The number, carbs or id asked about is added as it is sent.
    private var _status as Dictionary = {};
    private var _suggestion as Number = 420;
    private var _no as String? = null; // refuses an offer, for this reason
    private var _result as Dictionary? = null; // the answer to give, outcome and stop. null is silence
    private var _dose as Number = 0;
    private var _done as Number = 0;

    function initialize() {
        System.println("PRETEND BETA"); // build.sh looks for this text to be sure none of this is in the real app
        _model = newModel();
        _buttons = new Buttons(_model, method(:close));
        _screens = new Screens(_model, _buttons);
    }

    function start() as [WatchUi.Views, WatchUi.InputDelegates] {
        _timer.start(method(:showNext), SCREEN_MS, true);
        return [_screens, _buttons];
    }

    private function newModel() as Model {
        return new Model(method(:clock), method(:answer), method(:buzz));
    }

    function clock() as Number {
        return _isLive ? System.getTimer() : _now;
    }

    function buzz(kind as Symbol) as Void {
        if (_isLive) {
            System.println("BUZZ " + (kind == :done ? "done" : "warning"));
        }
    }

    function close() as Void {
        System.println("CLOSED");
        System.exit();
    }

    // Stands in for sending to the phone, and replies at once.
    function answer(msg as Dictionary) as Void {
        if (_isLive) {
            System.println("SENT " + msg);
        }
        _model.onSent(msg);
        var type = msg["t"];
        if ("status".equals(type)) {
            if (_status.size() > 0) {
                _status["n"] = msg["n"];
                _model.onReply(_status);
            }
        } else if ("offer".equals(type)) {
            if (_no != null) {
                _model.onReply({ "t" => "no", "why" => _no });
            } else if (_suggestion >= 0) {
                _model.onReply({ "t" => "offer", "id" => "A", "g" => msg["g"], "cu" => _suggestion, "ttl" => 60 });
            }
        } else {
            if (_isLive) {
                followLiveDose(msg);
            }
            var result = _result;
            if (result != null) {
                result["t"] = "result";
                result["id"] = msg["id"];
                _model.onReply(result);
            }
        }
    }

    // MARK: Every screen in turn

    function showNext() as Void {
        if (_next == _screenNames.size()) {
            System.println("SCREENS DONE");
            goLive();
            return;
        }
        var name = _screenNames[_next];
        _next += 1;
        reset();
        setUp(name);
        WatchUi.requestUpdate();
        System.println("SCREEN " + name);
    }

    private function reset() as Void {
        Storage.clearValues();
        _now = 0;
        _suggestion = 420;
        _no = null;
        _result = null;
        _status = {
            "t" => "status", "bg" => 140, "trend" => "FortyFiveUp", "age" => 120, "mmol" => 1, "iob" => 120,
            "step" => 5, "maxcu" => 1000, "maxg" => 100, "ok" => 1
        };
        useNewModel();
    }

    private function useNewModel() as Void {
        _model = newModel();
        _screens.model = _model;
        _buttons.model = _model;
    }

    private function setUp(name as String) as Void {
        var number = name.substring(0, 2).toNumber();
        var why = afterLastDash(name);
        if (number >= 60 && number < 70) {
            sendDose({ "s" => "carbsNotBolus", "why" => why });
            return;
        }
        if (number >= 50 && number < 60) {
            sendDose({ "s" => "refused", "why" => why });
            return;
        }
        if (number >= 45 && number < 50) {
            _no = why;
            openWithCarbs(9);
            press(:start);
            return;
        }
        if (number >= 40 && number < 45) {
            _status["ok"] = 0;
            _status["why"] = why;
            _model.start();
            return;
        }
        switch (number) {
            case 1:
                _status = {};
                _model.start();
                break;
            case 2:
                openWithCarbs(9);
                break;
            case 3:
                _suggestion = -1;
                toDose(9);
                break;
            case 4:
                toDose(9);
                break;
            case 5:
                toDose(9);
                press(:up);
                break;
            case 6:
                _suggestion = 1235;
                toDose(20);
                break;
            case 7:
                toDose(9);
                press(:start);
                break;
            case 8:
                toDose(9);
                press(:start);
                press(:up);
                break;
            case 9:
                _suggestion = 1885;
                _status["maxcu"] = 2500;
                toDose(20);
                press(:start);
                break;
            case 10:
                _suggestion = 0;
                toDose(9);
                press(:start);
                break;
            case 11:
            case 12:
                _status["bg"] = 205;
                _status["trend"] = "Flat";
                _status["iob"] = 80;
                _suggestion = 150;
                toDose(0);
                if (number == 12) {
                    press(:start);
                }
                break;
            case 13:
                _suggestion = 0;
                toDose(0);
                break;
            case 14:
                sendDose(null);
                break;
            case 15:
                sendDose({ "s" => "working" });
                break;
            case 16:
            case 17:
            case 18:
                sendDose({ "s" => "delivering", "done" => 180 });
                if (number > 16) {
                    press(:back);
                }
                if (number == 18) {
                    _result = null;
                    press(:start);
                }
                break;
            case 19:
                sendDose({ "s" => "delivered", "done" => 420 });
                break;
            case 20:
                toDose(0);
                confirm({ "s" => "delivered", "done" => 420 });
                break;
            case 21:
                _suggestion = 0;
                sendDose({ "s" => "carbsOnly" });
                break;
            case 22:
                sendDose({ "s" => "stopped", "done" => 180 });
                break;
            case 23:
                sendDose({ "s" => "endedEarly", "done" => 180 });
                break;
            case 24:
                _status["age"] = 1080;
                _model.start();
                break;
            case 25:
                _status = {};
                _model.start();
                pass(10000);
                break;
            case 26:
                sendDose(null);
                pass(10000);
                break;
            case 27:
                sendDose({ "s" => "delivering", "done" => 180 });
                _result = null;
                pass(30000);
                break;
            case 28:
                sendDose({ "s" => "unknown", "done" => 0 });
                break;
            case 29:
                sendDose({ "s" => "unknown", "done" => 180 });
                break;
            case 30:
                sendDose(null);
                useNewModel();
                _model.start();
                break;
            case 31:
                sendDose({ "s" => "stopped", "done" => 0 });
                break;
            case 32:
                _suggestion = 1000;
                sendDose({ "s" => "delivering", "done" => 2 });
                break;
            case 70:
                _status["bg"] = 253;
                _status["mmol"] = 0;
                _status["trend"] = "SingleDown";
                _status["iob"] = 1240;
                _status["age"] = 540;
                openWithCarbs(20);
                break;
            case 71:
                _status["bg"] = 65;
                _status["trend"] = "FortyFiveDown";
                _status.remove("iob");
                openWithCarbs(3);
                break;
        }
    }

    private function openWithCarbs(presses as Number) as Void {
        _model.start();
        for (var i = 0; i < presses; i++) {
            press(:up);
        }
    }

    private function toDose(presses as Number) as Void {
        openWithCarbs(presses);
        press(:start);
    }

    private function confirm(result as Dictionary?) as Void {
        _result = result;
        press(:start);
        press(:up);
        press(:start);
    }

    private function sendDose(result as Dictionary?) as Void {
        toDose(9);
        confirm(result);
    }

    private function press(key as Symbol) as Void {
        _model.onShown(); // as if the screen before had been drawn
        _model.onButton(key);
    }

    private function pass(ms as Number) as Void {
        _now += ms;
        _model.onTick(_now);
    }

    private function afterLastDash(name as String) as String {
        var rest = name;
        var dash = rest.find("-");
        while (dash != null) {
            rest = rest.substring(dash + 1, rest.length()) as String;
            dash = rest.find("-");
        }
        return rest;
    }

    // MARK: Trying it by hand

    private function goLive() as Void {
        reset();
        _isLive = true;
        _model.start();
        _timer.stop();
        _timer.start(method(:liveTick), 500, true);
        WatchUi.requestUpdate();
        System.println("LIVE");
    }

    private function followLiveDose(msg as Dictionary) as Void {
        var type = msg["t"];
        if ("give".equals(type)) {
            _dose = msg["cu"] as Number;
            _done = 0;
            _result = { "s" => (_dose > 0) ? "delivering" : "carbsOnly", "done" => 0 };
        } else if ("stop".equals(type)) {
            _result = { "s" => "stopped", "done" => _done };
        }
    }

    // A quarter of a unit goes in every half second.
    function liveTick() as Void {
        _model.onTick(clock());
        var result = _result;
        if (result != null && "delivering".equals(result["s"])) {
            _done += 25;
            _result = (_done < _dose) ? { "s" => "delivering", "done" => _done } : { "s" => "delivered", "done" => _dose };
            var news = _result as Dictionary;
            news["t"] = "result";
            news["id"] = "A";
            _model.onReply(news);
        }
        WatchUi.requestUpdate();
    }
}
