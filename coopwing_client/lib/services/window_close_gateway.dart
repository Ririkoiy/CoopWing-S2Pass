import 'package:flutter/services.dart';

abstract class WindowCloseGateway {
  void setCloseRequestHandler(Future<void> Function()? handler);

  Future<void> closeNow();

  Future<void> cancelClose();
}

class MethodChannelWindowCloseGateway implements WindowCloseGateway {
  MethodChannelWindowCloseGateway._();

  static final MethodChannelWindowCloseGateway instance =
      MethodChannelWindowCloseGateway._();

  static const MethodChannel _channel = MethodChannel('coopwing/window_close');

  Future<void> Function()? _handler;

  void initialize() {
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'closeRequested') return;
      final handler = _handler;
      if (handler == null) {
        await closeNow();
        return;
      }
      await handler();
    });
  }

  @override
  void setCloseRequestHandler(Future<void> Function()? handler) {
    _handler = handler;
  }

  @override
  Future<void> closeNow() => _channel.invokeMethod<void>('closeNow');

  @override
  Future<void> cancelClose() => _channel.invokeMethod<void>('cancelClose');
}
