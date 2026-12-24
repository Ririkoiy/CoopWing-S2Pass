import 'package:flutter/material.dart';

import '../design/concentric.dart';

/// All shell destinations share the same origin, including short pages.
class ContentColumnPage extends StatelessWidget {
  const ContentColumnPage({
    super.key,
    required this.child,
    this.fillViewport = false,
  });

  final Widget child;
  final bool fillViewport;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: LayoutBuilder(
        builder: (context, bounds) {
          final inset = Concentric.pageInset(bounds.maxWidth);
          final padding = EdgeInsets.fromLTRB(
            inset,
            Concentric.inset,
            inset,
            24,
          );
          final viewport = bounds.deflate(padding);
          return SingleChildScrollView(
            padding: padding,
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: fillViewport && viewport.hasBoundedHeight
                      ? viewport.maxHeight
                      : 0,
                  maxWidth: Concentric.pageWidth,
                ),
                child: SizedBox(width: double.infinity, child: child),
              ),
            ),
          );
        },
      ),
    );
  }
}
