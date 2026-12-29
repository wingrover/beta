import Toybox.Lang;

// Turns numbers and Beta's short codes into the words on the screen.
module Words {
    // Hundredths of a unit as text, in whole numbers only so that nothing is rounded: 420 is "4.2", 425 is "4.25".
    function units(centiunits as Number) as String {
        if (centiunits == 0) {
            return "0";
        }
        var whole = (centiunits / 100).toString() + ".";
        var part = centiunits % 100;
        return (part % 10 == 0) ? whole + (part / 10).toString() : whole + part.format("%02d");
    }

    // What was asked for: the dose, or the carbs if there is no dose.
    function request(grams as Number, centiunits as Number) as String {
        return (centiunits > 0) ? units(centiunits) + " U" : grams.toString() + " g";
    }

    function glucose(bg as Number, isMmol as Boolean) as String {
        if (!isMmol) {
            return bg.toString();
        }
        // Beta's factor and rounding (0.0555, half up), in whole numbers so both always match.
        var tenths = (bg * 555 + 500) / 1000;
        return (tenths / 10).toString() + "." + (tenths % 10).toString();
    }

    function age(seconds as Number) as String {
        if (seconds >= 3600) {
            return (seconds / 3600).toString() + " h ago";
        }
        return (seconds >= 60) ? (seconds / 60).toString() + " min ago" : seconds.toString() + " s ago";
    }

    // To a tenth of a unit. Beta leaves it out when it isn't sure, and that must not look like 0.
    function iob(centiunits as Number?) as String {
        if (centiunits == null) {
            return "IOB ?";
        }
        var tenths = (centiunits.abs() + 5) / 10;
        var sign = (centiunits < 0 && tenths > 0) ? "-" : "";
        return "IOB " + sign + (tenths / 10).toString() + "." + (tenths % 10).toString();
    }

    // Why Beta said no, as two short lines. `asked` is from request().
    function reason(why as String?, asked as String, grams as Number) as [String, String] {
        if (why == null) {
            return ["Beta didn't", "give a reason."];
        }
        switch (why) {
            case "off":
                return ["Turn on Allow Bolusing", "with Shortcuts in Beta."];
            case "oldGlucose":
                return ["The last glucose is over", "10 minutes old."];
            case "noLoop":
                return ["Beta's loop hasn't", "run lately."];
            case "noData":
                return ["Beta is missing data", "it needs for a dose."];
            case "maxCarbs":
                return [grams.toString() + " g is over", "your max carbs."];
            case "maxBolus":
                return [asked + " is over", "your max bolus."];
            case "maxIOB":
                return [asked + " would go over", "your max IOB."];
            case "recentBolus":
                return ["There was a bolus in", "the last few minutes."];
            case "pumpBusy": // Beta also sends this when the pump turns a dose down
                return ["The pump is busy", "or not ready."];
            case "unconfirmed":
                return ["The pump hasn't confirmed", "its last command."];
            case "expired":
                return ["It took too long, so", "Beta's offer ran out."];
            case "used":
                return ["That offer was", "already used."];
            case "saveFailed":
                return ["Beta couldn't save it", "on your phone."];
            case "badRequest":
                return ["Beta didn't accept", "that amount."];
            case "notSavedOnWatch": // the watch's own reason, never sent by Beta
                return ["The watch couldn't save it,", "so it wasn't sent."];
        }
        return ["Beta gave a reason this", "app doesn't know."];
    }
}
