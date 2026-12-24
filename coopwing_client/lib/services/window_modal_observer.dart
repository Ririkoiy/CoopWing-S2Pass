import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// The Windows caption is outside Flutter's surface. Mirror the effective
/// barrier opacity until each route's reverse transition has also finished.
class WindowModalObserver extends NavigatorObserver {
  WindowModalObserver({Future<void> Function(int)? apply})
    : _apply = apply ?? _send;
  static const _channel = MethodChannel('coopwing/window_close');
  final Future<void> Function(int) _apply;
  final _dialogs = <DialogRoute<dynamic>>{};
  int _alpha = 0;

  static Future<void> _send(int alpha) async {
    if (defaultTargetPlatform != TargetPlatform.windows) return;
    try {
      await _channel.invokeMethod<void>('setCaptionShade', alpha);
    } on MissingPluginException {
      // Widget tests and older embedders do not have a custom native caption.
    }
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is! DialogRoute || !_dialogs.add(route)) return;
    final animation = route.animation!;
    animation.addListener(_sync);
    _sync();
    unawaited(
      route.completed.then((_) {
        animation.removeListener(_sync);
        _dialogs.remove(route);
        _sync();
      }),
    );
  }

  void _sync() {
    double uncovered = 1;
    for (final route in _dialogs) {
      final opacity = route.barrierColor?.a ?? 0;
      uncovered *= 1 - opacity * Curves.ease.transform(route.animation!.value);
    }
    final next = ((1 - uncovered) * 255).round();
    if (next == _alpha) return;
    _alpha = next;
    unawaited(_apply(next));
  }
}
