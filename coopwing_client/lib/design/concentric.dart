import 'package:flutter/material.dart';

/// Concentric with a muted apricot accent. Dimensions are logical pixels.
abstract final class Concentric {
  // Keep the Windows caption in sync (windows/runner/win32_window.cpp).
  static const canvas = Color(0xFFF4F1EC);
  static const surface = Color(0xFFFBFAF7);
  static const well = Color(0xFFF1EEE8);
  static const track = Color(0xFFEAE6DF);
  static const ink = Color(0xFF302B27);
  static const body = Color(0xFF504942);
  static const muted = Color(0xFF6A625B);
  static const line = Color(0x24302010);
  static const softLine = Color(0x12302010);
  // Larger illustrated surfaces need less chroma than small action buttons.
  static const room = Color(0xFFF1D6BE);
  static const roomHover = Color(0xFFEECBAB);
  static const roomPressed = Color(0xFFE6B993);
  static const orange = Color(0xFFE5AB82);
  static const hover = Color(0xFFEDBC99);
  static const pressed = Color(0xFFD69569);
  static const link = Color(0xFF94522F);
  static const onSelected = Color(0xFF7D4528);
  static const selected = Color(0xFFF2E3D6);
  static const selectedLine = Color(0xFFDBB79E);
  static const disabled = Color(0xFFEAE6DF);
  static const disabledInk = Color(0xFF948A7F);
  static const ok = Color(0xFF396A52);
  static const warning = Color(0xFF805B29);
  static const scrim = Color(0x26302B27);
  static const danger = Color(0xFF914C44);
  static const errorTint = Color(0xFFF5EAE6);
  static const live = Color(0xFF46638C);
  static const font = 'Segoe UI Variable Text';
  static const mono = 'Cascadia Mono';
  static const fallbacks = [
    'Segoe UI',
    'Microsoft YaHei UI',
    'Microsoft JhengHei UI',
  ];
  static const shellRadius = BorderRadius.only(bottomLeft: Radius.circular(20));
  static const pageWidth = 1152.0;
  static const sectionGap = 24.0;
  static const dialogPadding = EdgeInsets.all(24);
  static const dialogRadius = BorderRadius.all(Radius.circular(16));
  static double pageInset(double width) => width < 600
      ? 20
      : width < 880
      ? 24
      : 32;
  static const gap = 12.0;
  static const inset = 8.0;
  static const panelRadius = BorderRadius.all(Radius.circular(20));
  static const wellRadius = BorderRadius.all(Radius.circular(12));
  static const controlRadius = BorderRadius.all(Radius.circular(8));
  static const microRadius = BorderRadius.all(Radius.circular(4));
  static const transition = Duration(milliseconds: 160);
  static const expand = Duration(milliseconds: 220);
  static const curve = Cubic(.2, .8, .2, 1);

  static const panel = BoxDecoration(
    color: surface,
    borderRadius: shellRadius,
    boxShadow: [
      BoxShadow(color: Color(0x0C302010), spreadRadius: 1),
      BoxShadow(color: Color(0x0A302010), offset: Offset(0, 1), blurRadius: 2),
      BoxShadow(
        color: Color(0x24302010),
        offset: Offset(0, 10),
        blurRadius: 28,
        spreadRadius: -14,
      ),
    ],
  );

  static Color tint(Color color) => switch (color) {
    ok => const Color(0xFFE9F0E9),
    warning => const Color(0xFFF5EEDC),
    danger => errorTint,
    live => const Color(0xFFEBEFF5),
    _ => track,
  };

  static const scheme = ColorScheme.light(
    primary: link,
    onPrimary: surface,
    primaryContainer: selected,
    onPrimaryContainer: onSelected,
    secondary: body,
    onSecondary: surface,
    secondaryContainer: track,
    onSecondaryContainer: body,
    tertiary: warning,
    onTertiary: surface,
    tertiaryContainer: Color(0xFFF5EEDC),
    onTertiaryContainer: warning,
    surface: surface,
    onSurface: ink,
    onSurfaceVariant: muted,
    surfaceContainerLowest: surface,
    surfaceContainerLow: well,
    surfaceContainer: well,
    surfaceContainerHigh: track,
    surfaceContainerHighest: track,
    surfaceTint: Colors.transparent,
    outline: Color(0xFF8C8174),
    outlineVariant: line,
    error: danger,
    errorContainer: errorTint,
    onErrorContainer: danger,
    inverseSurface: ink,
    onInverseSurface: surface,
    inversePrimary: hover,
  );

  static ButtonStyle _button({bool primary = false, bool outline = false}) {
    return ButtonStyle(
      animationDuration: transition,
      minimumSize: const WidgetStatePropertyAll(Size(32, 32)),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      ),
      shape: const WidgetStatePropertyAll(
        RoundedRectangleBorder(borderRadius: controlRadius),
      ),
      iconSize: const WidgetStatePropertyAll(17),
      textStyle: const WidgetStatePropertyAll(
        TextStyle(
          fontFamily: font,
          fontFamilyFallback: fallbacks,
          fontSize: 13.5,
          fontWeight: FontWeight.w600,
          height: 1.35,
        ),
      ),
      overlayColor: const WidgetStatePropertyAll(Colors.transparent),
      backgroundColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled))
          return primary ? disabled : Colors.transparent;
        if (states.contains(WidgetState.pressed))
          return primary ? pressed : selected;
        if (states.contains(WidgetState.hovered))
          return primary ? hover : const Color(0xFFF6EDE5);
        return primary
            ? orange
            : outline
            ? surface
            : Colors.transparent;
      }),
      foregroundColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) return disabledInk;
        if (primary) return ink;
        if (states.contains(WidgetState.hovered)) return onSelected;
        return outline ? ink : link;
      }),
      side: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.focused))
          return const BorderSide(color: link, width: 2);
        if (!outline) return BorderSide.none;
        return BorderSide(
          color: states.contains(WidgetState.hovered) ? selectedLine : line,
        );
      }),
      elevation: WidgetStateProperty.resolveWith(
        (states) =>
            primary &&
                states.contains(WidgetState.hovered) &&
                !states.contains(WidgetState.disabled)
            ? 2.0
            : 0.0,
      ),
      shadowColor: const WidgetStatePropertyAll(Color(0x4089593B)),
    );
  }

  static final dangerAction = _button(primary: true).copyWith(
    foregroundColor: WidgetStateProperty.resolveWith(
      (states) =>
          states.contains(WidgetState.disabled) ? disabledInk : Colors.white,
    ),
    backgroundColor: WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.disabled)) return disabled;
      if (states.contains(WidgetState.pressed)) return const Color(0xff71362e);
      if (states.contains(WidgetState.hovered)) return const Color(0xffa34e43);
      return danger;
    }),
    side: WidgetStateProperty.resolveWith(
      (s) => s.contains(WidgetState.focused)
          ? const BorderSide(color: ink, width: 2)
          : BorderSide.none,
    ),
  );

  static ThemeData theme() {
    const border = OutlineInputBorder(
      borderRadius: controlRadius,
      borderSide: BorderSide(color: line),
    );
    const focus = OutlineInputBorder(
      borderRadius: controlRadius,
      borderSide: BorderSide(color: link, width: 2),
    );
    const error = OutlineInputBorder(
      borderRadius: controlRadius,
      borderSide: BorderSide(color: danger),
    );
    const heading = TextStyle(
      fontSize: 26,
      height: 1.3,
      fontWeight: FontWeight.w700,
      letterSpacing: -.4,
    );
    const section = TextStyle(
      fontSize: 15,
      height: 1.35,
      fontWeight: FontWeight.w600,
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      fontFamily: font,
      fontFamilyFallback: fallbacks,
      scaffoldBackgroundColor: canvas,
      canvasColor: surface,
      splashFactory: NoSplash.splashFactory,
      hoverColor: const Color(0x18A96339),
      focusColor: const Color(0x32A96339),
      highlightColor: const Color(0x24A96339),
      visualDensity: VisualDensity.standard,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      iconTheme: const IconThemeData(size: 20, color: body),
      textTheme: const TextTheme(
        displaySmall: TextStyle(
          fontSize: 32,
          height: 1.25,
          fontWeight: FontWeight.w700,
          letterSpacing: -.6,
        ),
        headlineMedium: heading,
        headlineSmall: TextStyle(
          fontSize: 19,
          height: 1.45,
          fontWeight: FontWeight.w700,
        ),
        titleLarge: TextStyle(
          fontSize: 17,
          height: 1.4,
          fontWeight: FontWeight.w600,
        ),
        titleMedium: section,
        titleSmall: TextStyle(
          fontSize: 14,
          height: 1.4,
          fontWeight: FontWeight.w600,
        ),
        bodyLarge: TextStyle(fontSize: 14, height: 1.5),
        bodyMedium: TextStyle(fontSize: 14, height: 1.5),
        bodySmall: TextStyle(fontSize: 13, height: 1.4, color: muted),
        labelLarge: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
      ),
      cardTheme: const CardThemeData(
        color: surface,
        margin: EdgeInsets.zero,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: wellRadius),
      ),
      dialogTheme: const DialogThemeData(
        elevation: 4,
        shadowColor: Color(0x44302010),
        barrierColor: scrim,
        insetPadding: EdgeInsets.all(20),
        actionsPadding: EdgeInsets.fromLTRB(24, 8, 24, 20),
        titleTextStyle: TextStyle(
          fontFamily: font,
          fontFamilyFallback: fallbacks,
          fontSize: 19,
          height: 1.4,
          fontWeight: FontWeight.w600,
          color: ink,
        ),
        contentTextStyle: TextStyle(
          fontFamily: font,
          fontFamilyFallback: fallbacks,
          fontSize: 14,
          height: 1.5,
          color: body,
        ),
        backgroundColor: surface,
        shape: RoundedRectangleBorder(borderRadius: dialogRadius),
      ),
      snackBarTheme: const SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        elevation: 2,
        backgroundColor: ink,
        actionTextColor: hover,
        contentTextStyle: TextStyle(
          fontFamily: font,
          fontFamilyFallback: fallbacks,
          fontSize: 14,
          height: 1.5,
          color: surface,
        ),
        shape: RoundedRectangleBorder(borderRadius: wellRadius),
      ),
      popupMenuTheme: const PopupMenuThemeData(
        color: surface,
        shape: RoundedRectangleBorder(borderRadius: wellRadius),
      ),
      dividerTheme: const DividerThemeData(
        color: softLine,
        thickness: 1,
        space: 16,
      ),
      filledButtonTheme: FilledButtonThemeData(style: _button(primary: true)),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: _button(primary: true),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: _button(outline: true),
      ),
      textButtonTheme: TextButtonThemeData(style: _button()),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          minimumSize: const Size.square(32),
          padding: const EdgeInsets.all(6),
          iconSize: 20,
          shape: const RoundedRectangleBorder(borderRadius: controlRadius),
          hoverColor: selected,
          focusColor: selectedLine,
        ),
      ),
      inputDecorationTheme: const InputDecorationThemeData(
        filled: true,
        fillColor: surface,
        isDense: true,
        contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        border: border,
        enabledBorder: border,
        focusedBorder: focus,
        disabledBorder: border,
        errorBorder: error,
        focusedErrorBorder: error,
        helperMaxLines: 3,
        errorMaxLines: 3,
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          animationDuration: transition,
          visualDensity: VisualDensity.compact,
          minimumSize: const WidgetStatePropertyAll(Size(48, 40)),
          shape: const WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: controlRadius),
          ),
          side: const WidgetStatePropertyAll(BorderSide(color: line)),
          backgroundColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.selected) ? selected : surface,
          ),
          foregroundColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.disabled)
                ? disabledInk
                : s.contains(WidgetState.selected)
                ? onSelected
                : body,
          ),
        ),
      ),
      checkboxTheme: const CheckboxThemeData(
        shape: RoundedRectangleBorder(borderRadius: microRadius),
        visualDensity: VisualDensity.compact,
        splashRadius: 16,
      ),
      scrollbarTheme: const ScrollbarThemeData(
        thickness: WidgetStatePropertyAll(6),
        radius: Radius.circular(4),
        crossAxisMargin: 3,
        mainAxisMargin: 12,
      ),
      chipTheme: const ChipThemeData(
        backgroundColor: well,
        selectedColor: selected,
        side: BorderSide(color: line),
        shape: RoundedRectangleBorder(borderRadius: controlRadius),
        labelStyle: TextStyle(
          fontFamily: font,
          fontFamilyFallback: fallbacks,
          fontSize: 12,
          color: body,
          fontWeight: FontWeight.w600,
        ),
        padding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      ),
      switchTheme: SwitchThemeData(
        splashRadius: 16,
        thumbColor: const WidgetStatePropertyAll(surface),
        trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
        trackColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.disabled)
              ? disabled
              : s.contains(WidgetState.selected)
              ? link
              : const Color(0xFFCFC7BE),
        ),
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: link,
        linearTrackColor: track,
      ),
      listTileTheme: const ListTileThemeData(
        contentPadding: EdgeInsets.symmetric(horizontal: 12),
        horizontalTitleGap: 12,
        minLeadingWidth: 20,
        minTileHeight: 42,
        shape: RoundedRectangleBorder(borderRadius: wellRadius),
        iconColor: body,
      ),
      expansionTileTheme: const ExpansionTileThemeData(
        shape: RoundedRectangleBorder(borderRadius: wellRadius),
        collapsedShape: RoundedRectangleBorder(borderRadius: wellRadius),
      ),
      tooltipTheme: const TooltipThemeData(
        waitDuration: Duration(milliseconds: 450),
        decoration: BoxDecoration(color: ink, borderRadius: controlRadius),
      ),
    );
  }
}
