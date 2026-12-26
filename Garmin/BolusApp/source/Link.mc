import Toybox.Communications;
import Toybox.Lang;

// Messages to and from Beta on the phone. The simulator build has FakeBeta instead.
(:realPhone)
module Link {
    typedef MessageHandler as Method(msg as Dictionary) as Void;

    // Called with every dictionary Beta sends. Set it before calling start().
    var onReply as MessageHandler? = null;

    var _receiver as Receiver? = null;

    // Messages that were queued while the app was closed are delivered as soon as this runs.
    function start() as Void {
        var receiver = new Receiver();
        _receiver = receiver;
        receiver.listen();
    }

    // Sends once, and never again. Then calls onSent, or onFail if the watch couldn't hand the message over.
    function send(msg as Dictionary, onSent as MessageHandler, onFail as MessageHandler) as Void {
        Communications.transmit(msg as Communications.TransmitType, {}, new SendListener(msg, onSent, onFail));
    }

    class Receiver {
        function initialize() {
        }

        function listen() as Void {
            Communications.registerForPhoneAppMessages(method(:received));
        }

        function received(msg as Communications.PhoneAppMessage) as Void {
            var data = msg.data;
            var handler = onReply;
            if (handler != null && data instanceof Dictionary) {
                handler.invoke(data as Dictionary);
            }
        }
    }

    class SendListener extends Communications.ConnectionListener {
        private var _msg as Dictionary;
        private var _onSent as MessageHandler;
        private var _onFail as MessageHandler;

        function initialize(msg as Dictionary, onSent as MessageHandler, onFail as MessageHandler) {
            ConnectionListener.initialize();
            _msg = msg;
            _onSent = onSent;
            _onFail = onFail;
        }

        // The message left the watch. That does not mean Beta has read it.
        function onComplete() as Void {
            _onSent.invoke(_msg);
        }

        function onError() as Void {
            _onFail.invoke(_msg);
        }
    }
}
