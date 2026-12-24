import 'package:flutter/material.dart';

import '../design/concentric.dart';
import '../services/localization.dart';

/// Consistent title baseline and toolbar spacing for each navigation destination.
class DesktopPageHeader extends StatelessWidget {
  const DesktopPageHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.leading,
    this.trailing,
  });

  final String title;
  final String? subtitle;
  final Widget? leading;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: Concentric.sectionGap),
      child: LayoutBuilder(
        builder: (context, bounds) {
          final stack =
              bounds.maxWidth < 540 ||
              MediaQuery.textScalerOf(context).scale(14) > 18;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (leading != null) ...[leading!, const SizedBox(width: 12)],
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(title, style: text.headlineMedium),
                    ),
                  ),
                  if (trailing != null && !stack) ...[
                    const SizedBox(width: 16),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: bounds.maxWidth * .42,
                      ),
                      child: trailing!,
                    ),
                  ],
                ],
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 8),
                Text(
                  subtitle!,
                  style: text.bodyMedium?.copyWith(color: Concentric.muted),
                ),
              ],
              if (trailing != null && stack) ...[
                const SizedBox(height: 12),
                trailing!,
              ],
            ],
          );
        },
      ),
    );
  }
}

class DesktopSectionHeading extends StatelessWidget {
  const DesktopSectionHeading(this.title, {super.key, this.icon});
  final String title;
  final IconData? icon;
  @override
  Widget build(BuildContext context) {
    final label = Semantics(
      header: true,
      child: Text(title, style: Theme.of(context).textTheme.titleLarge),
    );
    if (icon == null) return label;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 20, color: Concentric.link),
        const SizedBox(width: 8),
        Flexible(child: label),
      ],
    );
  }
}

class DesktopDialogHeader extends StatelessWidget {
  const DesktopDialogHeader(
    this.title, {
    super.key,
    this.trailing,
    this.onClose,
    this.autofocusClose = true,
  });
  final String title;
  final Widget? trailing;
  final VoidCallback? onClose;
  final bool autofocusClose;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                title,
                style: Theme.of(context).dialogTheme.titleTextStyle,
              ),
            ),
          ),
          if (trailing != null) ...[
            Flexible(
              fit: FlexFit.loose,
              child: Align(alignment: Alignment.centerRight, child: trailing!),
            ),
            const SizedBox(width: 8),
          ],
          IconButton(
            autofocus: autofocusClose,
            tooltip: Localization().get('close'),
            onPressed: onClose ?? () => Navigator.of(context).pop(),
            icon: const Icon(Icons.close),
          ),
        ],
      ),
    );
  }
}

/// A single surface for a group of related rows, with separators aligned to labels.
class DesktopGroup extends StatelessWidget {
  const DesktopGroup({super.key, required this.children, this.indent = 16});
  final List<Widget> children;
  final double indent;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Concentric.well,
      borderRadius: Concentric.wellRadius,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) Divider(height: 1, indent: indent, endIndent: 16),
            children[i],
          ],
        ],
      ),
    );
  }
}

class DesktopSettingRow extends StatelessWidget {
  const DesktopSettingRow({
    super.key,
    required this.icon,
    required this.title,
    this.description,
    required this.control,
    this.wide = false,
  });
  final IconData icon;
  final String title;
  final String? description;
  final Widget control;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: LayoutBuilder(
        builder: (context, bounds) {
          final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
          final stack = bounds.maxWidth < (wide ? 640 : 300) * scale;
          final label = Row(
            children: [
              Icon(icon, size: 20),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: text.titleSmall),
                    if (description != null) ...[
                      const SizedBox(height: 2),
                      Text(description!, style: text.bodySmall),
                    ],
                  ],
                ),
              ),
            ],
          );
          if (stack)
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                label,
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.only(left: 32),
                  child: control,
                ),
              ],
            );
          return Row(
            children: [
              Expanded(child: label),
              const SizedBox(width: 16),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: bounds.maxWidth * (wide ? .56 : .4),
                ),
                child: control,
              ),
            ],
          );
        },
      ),
    );
  }
}
