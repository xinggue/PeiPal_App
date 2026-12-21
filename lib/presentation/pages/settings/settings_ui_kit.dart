import 'package:flutter/material.dart';

const TextStyle settingsTileTitleStyle = TextStyle(fontWeight: FontWeight.w600);

class SettingsGroupLabel extends StatelessWidget {
  final String text;

  const SettingsGroupLabel(this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 14, 4, 6),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }
}

class SettingsGroupCard extends StatelessWidget {
  final List<Widget> children;

  const SettingsGroupCard({super.key, required this.children});

  @override
  Widget build(BuildContext context) {
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: Theme.of(context).dividerColor.withValues(alpha: 0.15),
        ),
      ),
      child: Column(children: children),
    );
  }
}

class InlineCodeSpec {
  final String text;
  final bool mono;
  final bool highlighted;
  final bool muted;

  const InlineCodeSpec(
    this.text, {
    this.mono = false,
    this.highlighted = false,
    this.muted = false,
  });
}

class InlineCodeRow extends StatelessWidget {
  final List<InlineCodeSpec> badges;

  const InlineCodeRow({super.key, required this.badges});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          for (final b in badges) InlineCodePill(spec: b),
        ],
      ),
    );
  }
}

class InlineCodePill extends StatelessWidget {
  final InlineCodeSpec spec;

  const InlineCodePill({super.key, required this.spec});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final Color bg;
    final Color border;
    final Color fg;

    if (spec.highlighted) {
      bg = scheme.primary.withValues(alpha: 0.10);
      border = scheme.primary.withValues(alpha: 0.25);
      fg = scheme.primary;
    } else if (spec.muted) {
      bg = scheme.surfaceContainerHighest.withValues(alpha: 0.45);
      border = scheme.outlineVariant.withValues(alpha: 0.45);
      fg = scheme.onSurfaceVariant.withValues(alpha: 0.8);
    } else {
      bg = scheme.surfaceContainerHighest.withValues(alpha: 0.65);
      border = scheme.outlineVariant.withValues(alpha: 0.6);
      fg = scheme.onSurfaceVariant;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: border, width: 0.8),
      ),
      child: Text(
        spec.text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 11.5,
          height: 1.25,
          fontFamily: spec.mono ? 'monospace' : null,
          fontWeight: spec.highlighted ? FontWeight.w600 : FontWeight.w500,
          color: fg,
        ),
      ),
    );
  }
}
