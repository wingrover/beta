import Toybox.Application;
import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Math;
import Toybox.WatchUi;

class BolusApp extends Application.AppBase {
    private var _test as LinkTest;

    function initialize() {
        AppBase.initialize();
        _test = new LinkTest();
    }

    function getInitialView() as [WatchUi.Views] or [WatchUi.Views, WatchUi.InputDelegates] {
        _test.start();
        return [new LinkTestView(_test), new LinkTestDelegate(_test)];
    }
}

class LinkTestView extends WatchUi.View {
    private const OLD_GLUCOSE_S = 600;

    private var _test as LinkTest;

    function initialize(test as LinkTest) {
        View.initialize();
        _test = test;
    }

    function onUpdate(dc as Graphics.Dc) as Void {
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_BLACK);
        dc.clear();

        line(dc, 28, Graphics.FONT_XTINY, Graphics.COLOR_LT_GRAY, "Link test");
        drawGlucose(dc);
        drawAge(dc);
        drawState(dc);
        line(dc, 192, Graphics.FONT_XTINY, Graphics.COLOR_LT_GRAY, "Slowest " + seconds(_test.slowestMs));
        line(dc, 222, Graphics.FONT_TINY, Graphics.COLOR_WHITE,
            _test.answered.toString() + "/" + _test.asked.toString() + " answered");
    }

    private function drawGlucose(dc as Graphics.Dc) as Void {
        var bg = _test.value("bg");
        if (bg == null) {
            line(dc, 82, Graphics.FONT_MEDIUM, Graphics.COLOR_LT_GRAY,
                _test.reply == null ? "--" : "No glucose");
            return;
        }
        // 0.0555 is the factor Beta uses, so both show the same number.
        var text = _test.value("mmol") == 1 ? (bg * 0.0555).format("%.1f") : bg.toString();
        line(dc, 82, Graphics.FONT_NUMBER_MEDIUM, Graphics.COLOR_WHITE, text);

        var width = dc.getTextWidthInPixels(text, Graphics.FONT_NUMBER_MEDIUM);
        drawTrend(dc, dc.getWidth() / 2 + width / 2 + 24, 82);
    }

    private function drawAge(dc as Graphics.Dc) as Void {
        var age = _test.glucoseAge();
        if (age == null) {
            return;
        }
        var text = "Time is ahead";
        if (age >= 3600) {
            text = (age / 3600).toString() + " h ago";
        } else if (age >= 60) {
            text = (age / 60).toString() + " min ago";
        } else if (age >= 0) {
            text = age.toString() + " s ago";
        }
        var isCurrent = age >= 0 && age <= OLD_GLUCOSE_S;
        line(dc, 130, Graphics.FONT_TINY, isCurrent ? Graphics.COLOR_WHITE : Graphics.COLOR_ORANGE, text);
    }

    private function drawState(dc as Graphics.Dc) as Void {
        var left = _test.holdLeft();
        var text = "";
        var color = Graphics.COLOR_WHITE;
        switch (_test.state) {
            case STATE_STARTING:
            case STATE_ASKING:
                text = "Asking...";
                break;
            case STATE_ANSWERED:
                text = "Reply " + seconds(_test.replyMs);
                color = Graphics.COLOR_GREEN;
                break;
            case STATE_MISSED:
                text = "No reply in 10 s";
                color = Graphics.COLOR_RED;
                break;
            case STATE_NOT_SENT:
                text = "Couldn't send";
                color = Graphics.COLOR_RED;
                break;
            case STATE_LATE:
                text = "Late reply, " + _test.lateS.toString() + " s";
                color = Graphics.COLOR_ORANGE;
                break;
            case STATE_HOLDING:
                text = left > 0 ? "Wait " + left.toString() + " s" : "Press START";
                break;
        }
        line(dc, 162, Graphics.FONT_TINY, color, text);
    }

    // Beta sends its own trend names. Anything without a direction draws no arrow.
    private function drawTrend(dc as Graphics.Dc, x as Number, y as Number) as Void {
        var current = _test.reply;
        if (current == null) {
            return;
        }
        var trend = current["trend"];
        var degrees = 0;
        if ("TripleUp".equals(trend) || "DoubleUp".equals(trend) || "SingleUp".equals(trend)) {
            degrees = -90;
        } else if ("FortyFiveUp".equals(trend)) {
            degrees = -45;
        } else if ("FortyFiveDown".equals(trend)) {
            degrees = 45;
        } else if ("SingleDown".equals(trend) || "DoubleDown".equals(trend) || "TripleDown".equals(trend)) {
            degrees = 90;
        } else if (!"Flat".equals(trend)) {
            return;
        }

        var angle = Math.toRadians(degrees);
        var cos = Math.cos(angle);
        var sin = Math.sin(angle);
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.setPenWidth(4);
        dc.drawLine(x - 12 * cos, y - 12 * sin, x + 4 * cos, y + 4 * sin);
        dc.fillPolygon([
            [x + 14 * cos, y + 14 * sin],
            [x + 2 * cos - 8 * sin, y + 2 * sin + 8 * cos],
            [x + 2 * cos + 8 * sin, y + 2 * sin - 8 * cos]
        ]);
    }

    private function seconds(ms as Number) as String {
        return (ms / 1000.0).format("%.1f") + " s";
    }

    private function line(
        dc as Graphics.Dc,
        y as Number,
        font as Graphics.FontDefinition,
        color as Graphics.ColorType,
        text as String
    ) as Void {
        dc.setColor(color, Graphics.COLOR_TRANSPARENT);
        dc.drawText(dc.getWidth() / 2, y, font, text,
            Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
    }
}

class LinkTestDelegate extends WatchUi.BehaviorDelegate {
    private var _test as LinkTest;

    function initialize(test as LinkTest) {
        BehaviorDelegate.initialize();
        _test = test;
    }

    // onKey rather than onSelect, because a tap on the screen also counts as select.
    function onKey(keyEvent as WatchUi.KeyEvent) as Boolean {
        if (keyEvent.getKey() == WatchUi.KEY_ENTER) {
            _test.ask();
            return true;
        }
        return false;
    }

    // Hold UP.
    function onMenu() as Boolean {
        WatchUi.pushView(new WatchUi.Confirmation("Reset counts?"), new ResetDelegate(_test), WatchUi.SLIDE_IMMEDIATE);
        return true;
    }
}

class ResetDelegate extends WatchUi.ConfirmationDelegate {
    private var _test as LinkTest;

    function initialize(test as LinkTest) {
        ConfirmationDelegate.initialize();
        _test = test;
    }

    function onResponse(response as WatchUi.Confirm) as Boolean {
        if (response == WatchUi.CONFIRM_YES) {
            _test.reset();
        }
        return true;
    }
}
