import Toybox.Application;
import Toybox.Attention;
import Toybox.Lang;
import Toybox.System;
import Toybox.Timer;
import Toybox.WatchUi;

// Joins the parts together: Model decides, Screens draws it, Buttons feeds it, and Link talks to Beta.
class BolusApp extends Application.AppBase {
    (:realPhone)
    private var _timer as Timer.Timer = new Timer.Timer();
    private var _model as Model?;

    function initialize() {
        AppBase.initialize();
    }

    (:realPhone)
    function getInitialView() as [WatchUi.Views] or [WatchUi.Views, WatchUi.InputDelegates] {
        var model = new Model(method(:clock), method(:send), method(:buzz));
        _model = model;
        var buttons = new Buttons(model, method(:close));
        model.start();
        Link.onReply = method(:onReply);
        Link.start(); // after the model, so that anything already waiting finds it ready
        _timer.start(method(:onTick), 500, true);
        return [new Screens(model, buttons), buttons];
    }

    // The simulator build: a pretend Beta that shows every screen in turn.
    (:simulator)
    function getInitialView() as [WatchUi.Views] or [WatchUi.Views, WatchUi.InputDelegates] {
        var fake = new FakeBeta();
        return fake.start();
    }

    // Milliseconds since the watch started. Setting the watch's time doesn't change it.
    function clock() as Number {
        return System.getTimer();
    }

    (:realPhone)
    function send(msg as Dictionary) as Void {
        Link.send(msg, method(:onSent), method(:onSendFailed));
    }

    function onReply(msg as Dictionary) as Void {
        (_model as Model).onReply(msg);
        WatchUi.requestUpdate();
    }

    function onSent(msg as Dictionary) as Void {
        (_model as Model).onSent(msg);
        WatchUi.requestUpdate();
    }

    function onSendFailed(msg as Dictionary) as Void {
        (_model as Model).onSendFailed(msg);
        WatchUi.requestUpdate();
    }

    function onTick() as Void {
        (_model as Model).onTick(clock());
        WatchUi.requestUpdate(); // the glucose age moves
    }

    // One long buzz when it has all gone in. Three short ones when something needs reading.
    function buzz(kind as Symbol) as Void {
        var pattern = [new Attention.VibeProfile(100, 800)];
        if (kind == :warning) {
            var short = new Attention.VibeProfile(100, 200);
            var gap = new Attention.VibeProfile(0, 150);
            pattern = [short, gap, short, gap, short];
        }
        Attention.vibrate(pattern);
    }

    function close() as Void {
        System.exit();
    }
}
