import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Math;
import Toybox.System;
import Toybox.Time;
import Toybox.Time.Gregorian;
import Toybox.WatchUi;

// Draws whatever state the Model is in. It decides nothing.
//
// Positions are for the 955's 260 x 260 round display. `y` is the line the letters stand on.
class Screens extends WatchUi.View {
    private const WHITE = 0xFFFFFF;
    private const GREY = 0xAAAAAA;
    private const DARK = 0x555555;
    private const GREEN = 0x00FF55;
    private const YELLOW = 0xFFAA00;
    private const RED = 0xFF5555;
    private const BLUE = 0x55AAFF;

    private const MIDDLE = 130;
    private const HINT_Y = 236;

    var model as Model;
    private var _buttons as Buttons;
    private var _fonts as Dictionary<Number, Graphics.FontType> = {};
    private var _dc as Graphics.Dc?; // set only while drawing

    function initialize(m as Model, buttons as Buttons) {
        View.initialize();
        model = m;
        _buttons = buttons;
    }

    // Something has covered the app, or it is closing.
    function onHide() as Void {
        _buttons.letGo();
        model.onCovered();
    }

    function onUpdate(dc as Graphics.Dc) as Void {
        _dc = dc;
        dc.setColor(WHITE, Graphics.COLOR_BLACK);
        dc.clear();
        dc.setAntiAlias(true);
        draw();
        model.onShown();
    }

    private function draw() as Void {
        var asked = Words.request(model.grams, model.centiunits);
        switch (model.state) {
            case STATE_ASKING_STATUS:
                text(138, 26, WHITE, "Asking Beta...");
                closeHint();
                break;
            case STATE_NO_PHONE:
                text(84, 26, YELLOW, "No phone");
                text(126, 21, WHITE, "Beta is out of range.");
                text(154, 21, WHITE, "Nothing was sent.");
                text(206, 18, WHITE, "START: try again");
                closeHint();
                break;
            case STATE_BLOCKED:
                drawBlocked(asked);
                break;
            case STATE_CARBS:
                drawGlucose();
                text(152, 78, WHITE, model.grams.toString());
                text(178, 20, GREY, "grams of carbs");
                drawPlusMinus();
                hint("START: next");
                break;
            case STATE_ASKING_OFFER:
                drawGlucose();
                text(130, 26, WHITE, model.grams.toString() + " g");
                text(166, 22, GREY, "Asking Beta...");
                hint("BACK: change it");
                break;
            case STATE_DOSE:
                drawDose();
                break;
            case STATE_CONFIRM:
                drawConfirm();
                break;
            case STATE_SENDING:
                drawWaiting("Sending", "Waiting for Beta.");
                break;
            case STATE_WORKING:
                drawWaiting("Beta has it", "Waiting for the pump.");
                break;
            case STATE_CHECKING:
                text(84, 26, WHITE, "Checking");
                text(126, 21, WHITE, "Asking Beta what");
                text(152, 21, WHITE, "happened to " + asked + ".");
                closeHint();
                break;
            case STATE_DELIVERING:
                ring(DARK, 1, 1);
                ring(BLUE, model.done, model.centiunits);
                text(80, 20, GREY, "Delivering");
                text(140, 62, WHITE, Words.units(model.done));
                text(168, 20, GREY, "of " + asked);
                text(206, 18, RED, "BACK: options");
                break;
            case STATE_STOP_ASK:
                text(78, 28, YELLOW, "Stop it?");
                text(120, 22, WHITE, soFar());
                text(168, 21, RED, "START: stop now");
                text(196, 18, GREY, "BACK: close, keeps going");
                break;
            case STATE_STOPPING:
                text(84, 28, YELLOW, "Stopping...");
                text(126, 22, WHITE, soFar());
                text(162, 19, GREY, "If this takes long,");
                text(184, 19, GREY, "stop it on your phone.");
                closeHint();
                break;
            case STATE_NOT_SURE:
                drawNotSure(asked);
                break;
            case STATE_CANT_TELL:
                text(66, 28, RED, "Not sure");
                text(100, 21, WHITE, "Beta can't tell if");
                text(124, 21, WHITE, asked + (model.centiunits > 0 ? " was given." : " was logged."));
                if (model.done > 0) {
                    text(148, 19, WHITE, "At least " + Words.units(model.done) + " U went in.");
                }
                text(174, 21, YELLOW, "Check your phone.");
                text(206, 18, WHITE, "START: I've checked");
                closeHint();
                break;
            case STATE_ENDED:
                drawEnded(asked);
                break;
        }
    }

    // MARK: Before sending

    private function drawBlocked(asked as String) as Void {
        var why = model.why;
        if ("oldGlucose".equals(why)) {
            drawGlucose();
            text(112, 25, YELLOW, "Glucose is old");
            text(142, 20, WHITE, "No suggested dose.");
            text(166, 20, WHITE, "Use your phone.");
        } else {
            var reason = Words.reason(why, asked, model.grams);
            text(84, 26, YELLOW, "No suggested dose");
            text(126, 21, WHITE, reason[0]);
            text(152, 21, WHITE, reason[1]);
        }
        if (model.canChange) {
            hint("BACK: change it");
        } else {
            closeHint();
        }
    }

    private function drawDose() as Void {
        // Once changed, the number is no longer what Beta suggested, so the line says what that was.
        var isSuggestion = model.centiunits == model.suggested;
        var beta = isSuggestion ? "Beta suggests" : "Beta said " + Words.units(model.suggested);
        drawGlucose();
        text(98, 18, GREY, model.grams.toString() + " g · " + beta);
        text(158, 68, WHITE, Words.units(model.centiunits));
        var isMost = model.centiunits + model.step > model.maxCentiunits;
        text(183, 20, GREY, isMost ? "units, the most" : "units");
        drawPlusMinus();
        var isNothing = model.grams == 0 && model.centiunits == 0;
        hint(isNothing ? "Nothing to give" : "START: next");
    }

    private function drawConfirm() as Void {
        var grams = model.grams.toString() + " g";
        var line = "Log " + grams + " and give";
        if (model.centiunits == 0) {
            line = "Log " + grams + ", no bolus";
        } else if (model.grams == 0) {
            line = "No carbs, give";
        }
        text(58, 19, GREY, line);
        text(128, 70, WHITE, Words.units(model.centiunits));
        text(155, 20, GREY, "units");
        // The filled box is the button to press next.
        step(42, 78, "1. UP", !model.upPressed);
        step(128, 92, "2. START", model.upPressed);
        text(228, 18, GREY, "BACK cancels");
    }

    private function step(x as Number, width as Number, label as String, isNext as Boolean) as Void {
        var dc = _dc as Graphics.Dc;
        dc.setPenWidth(2);
        dc.setColor(isNext ? GREEN : DARK, Graphics.COLOR_TRANSPARENT);
        if (isNext) {
            dc.fillRoundedRectangle(x, 172, width, 30, 6);
        } else {
            dc.drawRoundedRectangle(x, 172, width, 30, 6);
        }
        textAt(x + width / 2, 194, 19, isNext ? Graphics.COLOR_BLACK : GREY, label);
    }

    // The glucose, its trend, its age and the insulin on board, along the top.
    private function drawGlucose() as Void {
        var bg = model.bg;
        var age = model.glucoseAge();
        if (bg == null || age == null) {
            return;
        }
        var isOld = age > Model.MAX_GLUCOSE_AGE_S;
        var color = GREEN;
        if (isOld) {
            color = GREY;
        } else if (bg < 70) {
            color = RED;
        } else if (bg > 180) {
            color = YELLOW;
        }
        var number = Words.glucose(bg, model.isMmol);
        var degrees = isOld ? null : trendAngle(model.trend); // an old arrow would mislead
        if (degrees == null) {
            text(44, 32, color, number);
        } else {
            var width = (_dc as Graphics.Dc).getTextWidthInPixels(number, font(32));
            textAt(MIDDLE - 14, 44, 32, color, number);
            arrow(MIDDLE + width / 2 + 6, 33, degrees, color);
        }
        text(66, 17, GREY, isOld ? Words.age(age) : Words.age(age) + " · " + Words.iob(model.iob));
    }

    // Beta sends its own trend names. Anything without a direction draws no arrow.
    private function trendAngle(trend as String?) as Number? {
        if (trend == null) {
            return null;
        }
        switch (trend) {
            case "TripleUp":
            case "DoubleUp":
            case "SingleUp":
                return -90;
            case "FortyFiveUp":
                return -45;
            case "Flat":
                return 0;
            case "FortyFiveDown":
                return 45;
            case "SingleDown":
            case "DoubleDown":
            case "TripleDown":
                return 90;
        }
        return null;
    }

    private function arrow(x as Number, y as Number, degrees as Number, color as Number) as Void {
        var dc = _dc as Graphics.Dc;
        var angle = Math.toRadians(degrees);
        var cos = Math.cos(angle);
        var sin = Math.sin(angle);
        dc.setColor(color, Graphics.COLOR_TRANSPARENT);
        dc.setPenWidth(3);
        dc.drawLine(x - 9 * cos, y - 9 * sin, x + 3 * cos, y + 3 * sin);
        dc.fillPolygon([
            [x + 10 * cos, y + 10 * sin],
            [x + 1 * cos - 6 * sin, y + 1 * sin + 6 * cos],
            [x + 1 * cos + 6 * sin, y + 1 * sin - 6 * cos]
        ]);
    }

    // Beside the UP and DOWN buttons.
    private function drawPlusMinus() as Void {
        textAt(18, 138, 28, GREEN, "+");
        textAt(31, 204, 28, GREEN, "–");
    }

    // MARK: After sending

    private function drawWaiting(title as String, line as String) as Void {
        text(80, 24, BLUE, title);
        text(134, 48, WHITE, Words.request(model.grams, model.centiunits));
        text(166, 20, WHITE, line);
        text(194, 18, GREY, "Closing won't stop it.");
        closeHint();
    }

    // Hidden for the moment that BACK waits for the message to leave the watch.
    private function closeHint() as Void {
        if (model.canClose()) {
            hint("BACK: close");
        }
    }

    private function drawNotSure(asked as String) as Void {
        text(66, 28, RED, "Not sure");
        if (model.hasHeard) {
            text(104, 21, WHITE, "Beta stopped answering.");
            text(130, 21, WHITE, (model.done > 0) ? atLeast() : asked + " was sent.");
        } else {
            // Not "was sent": the app may have closed after saving the dose and before sending it.
            text(104, 21, WHITE, "Beta hasn't");
            text(130, 21, WHITE, "confirmed " + asked + ".");
        }
        text(166, 20, YELLOW, "Check your phone");
        text(190, 20, YELLOW, "before dosing again.");
        closeHint();
    }

    private function drawEnded(asked as String) as Void {
        var logged = model.grams.toString() + " g logged";
        switch (model.outcome) {
            case "delivered":
                ring(GREEN, 1, 1);
                text(84, 22, GREEN, "Delivered");
                text(142, 60, WHITE, asked);
                if (model.grams > 0) {
                    text(174, 20, GREY, logged);
                }
                drawFinishedAt();
                return;
            case "carbsOnly":
                ring(GREEN, 1, 1);
                text(84, 22, GREEN, "Done");
                text(136, 36, WHITE, logged);
                drawFinishedAt();
                return;
            case "stopped":
            case "endedEarly":
                text(76, 28, YELLOW, "stopped".equals(model.outcome) ? "Stopped" : "Ended early");
                if (model.done > 0) {
                    text(114, 24, WHITE, "At least " + Words.units(model.done));
                    text(142, 24, WHITE, "of " + asked + " given");
                } else { // "at least 0" would read as if none had been given
                    text(114, 24, WHITE, "Amount not known,");
                    text(142, 24, WHITE, "up to " + asked);
                }
                if (model.grams > 0) {
                    text(174, 20, GREY, logged);
                }
                text(200, 19, GREY, "Check your phone.");
                closeHint();
                return;
            case "carbsNotBolus":
                var pumpReason = Words.reason(model.why, asked, model.grams);
                text(64, 25, YELLOW, "Carbs logged,");
                text(90, 25, YELLOW, "bolus not given");
                text(122, 20, WHITE, model.grams.toString() + " g is in Beta.");
                text(150, 19, WHITE, pumpReason[0]);
                text(172, 19, WHITE, pumpReason[1]);
                text(202, 19, GREY, "Check your phone.");
                closeHint();
                return;
        }
        if ("used".equals(model.why)) { // what the offer was used for isn't known, so nothing is said about it
            text(90, 25, YELLOW, "That offer was");
            text(118, 25, YELLOW, "already used.");
            text(158, 21, WHITE, "Check your phone.");
            closeHint();
            return;
        }
        // Refused.
        var reason = Words.reason(model.why, asked, model.grams);
        text(80, 28, YELLOW, "Not given");
        text(120, 21, WHITE, reason[0]);
        text(146, 21, WHITE, reason[1]);
        text(180, 19, GREY, "Nothing was logged.");
        hint("BACK: change it");
    }

    private function drawFinishedAt() as Void {
        var at = model.finishedAt;
        if (at == null) {
            return;
        }
        var time = Gregorian.info(at, Time.FORMAT_SHORT);
        var hour = time.hour as Number;
        if (!System.getDeviceSettings().is24Hour) {
            hour = (hour + 11) % 12 + 1;
        }
        text(202, 19, WHITE, hour.toString() + ":" + (time.min as Number).format("%02d"));
    }

    private function soFar() as String {
        return Words.units(model.done) + " of " + Words.units(model.centiunits) + " U so far";
    }

    // Never just the amount, because more may have gone in than Beta has heard of.
    private function atLeast() as String {
        return "At least " + Words.units(model.done) + " of " + Words.units(model.centiunits) + " U given";
    }

    // MARK: Drawing

    // A ring near the edge, filled clockwise from the top.
    private function ring(color as Number, part as Number, whole as Number) as Void {
        var dc = _dc as Graphics.Dc;
        if (whole <= 0 || part <= 0) {
            return;
        }
        var degrees = 360 * part / whole;
        if (degrees == 0) {
            return; // an arc that ends where it starts is drawn as a whole ring
        }
        dc.setColor(color, Graphics.COLOR_TRANSPARENT);
        dc.setPenWidth(8);
        if (part >= whole) {
            dc.drawCircle(MIDDLE, MIDDLE, 118);
        } else {
            dc.drawArc(MIDDLE, MIDDLE, 118, Graphics.ARC_CLOCKWISE, 90, 90 - degrees);
        }
    }

    private function hint(words as String) as Void {
        text(HINT_Y, 17, GREY, words);
    }

    private function text(y as Number, size as Number, color as Number, words as String) as Void {
        textAt(MIDDLE, y, size, color, words);
    }

    private function textAt(x as Number, y as Number, size as Number, color as Number, words as String) as Void {
        var dc = _dc as Graphics.Dc;
        var f = font(size);
        dc.setColor(color, Graphics.COLOR_TRANSPARENT);
        dc.drawText(x, y - Graphics.getFontAscent(f), f, words, Graphics.TEXT_JUSTIFY_CENTER);
    }

    // The watch's own typeface at any size, made once per size.
    private function font(size as Number) as Graphics.FontType {
        var f = _fonts[size];
        if (f == null) {
            f = Graphics.getVectorFont({ :face => "RobotoCondensedBold", :size => size });
            if (f == null) { // not expected on a 955, but a plain font beats a blank screen
                f = (size > 40) ? Graphics.FONT_NUMBER_MEDIUM : Graphics.FONT_XTINY;
            }
            _fonts[size] = f;
        }
        return f;
    }
}
