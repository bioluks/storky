import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

bool isDesktopPlatform(TargetPlatform platform) => switch (platform) {
  TargetPlatform.macOS || TargetPlatform.windows || TargetPlatform.linux => true,
  _ => false,
};

bool isDesktop(BuildContext context) => isDesktopPlatform(Theme.of(context).platform);

/// Uses the available content width, excluding the desktop sidebar.
bool useDesktopColumns(BuildContext context, BoxConstraints constraints) =>
    isDesktop(context) && constraints.maxWidth >= 650;

class DesktopToolbarAction extends StatelessWidget {
  const DesktopToolbarAction({super.key, required this.icon, required this.label, required this.onPressed});

  final IconData icon;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(right: 12),
    child: Center(child: FilledButton.tonalIcon(
      onPressed: onPressed,
      icon: Icon(icon, size: 16),
      label: Text(label),
    )),
  );
}

/// Use the platform scrollbar only while scrolling, with no hover expansion.
class DesktopScrollBehavior extends MaterialScrollBehavior {
  const DesktopScrollBehavior();

  @override
  Widget buildScrollbar(BuildContext context, Widget child, ScrollableDetails details) {
    if (!isDesktop(context) || details.direction == AxisDirection.left ||
        details.direction == AxisDirection.right) {
      return super.buildScrollbar(context, child, details);
    }
    return Scrollbar(controller: details.controller, interactive: false, thickness: 5, child: child);
  }
}

/// A compact, lazily rendered table row. Headers and data use the same flex grid.
class DesktopColumns extends StatelessWidget {
  const DesktopColumns({super.key, required this.widths, required this.cells, this.onOpen});

  final List<int> widths;
  final List<Widget> cells;
  final VoidCallback? onOpen;

  factory DesktopColumns.header(List<int> widths, List<String> labels) =>
      DesktopColumns(widths: widths, cells: [for (final label in labels) Text(label)]);
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final header = onOpen == null;
    final row = ConstrainedBox(
      constraints: BoxConstraints(minHeight: header ? 34 : 42),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        child: DefaultTextStyle(
          style: (header ? theme.textTheme.labelMedium : theme.textTheme.bodySmall)!.copyWith(
            color: header ? colors.onSurfaceVariant : colors.onSurface,
            fontWeight: header ? FontWeight.w600 : null,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          child: Row(children: [
            for (var i = 0; i < cells.length; i++)
              Expanded(flex: widths[i], child: Padding(
                padding: const EdgeInsets.only(right: 10),
                child: Align(alignment: Alignment.centerLeft, child: cells[i]),
              )),
            SizedBox(width: 14, child: header ? null : const Icon(Icons.chevron_right, size: 14)),
          ]),
        ),
      ),
    );
    return Material(
      color: header ? colors.surfaceContainer : colors.surface,
      child: header ? row : InkWell(onTap: onOpen, child: row),
    );
  }
}

Widget desktopCell(Object? value, {bool mono = false, String empty = '—'}) {
  final text = value?.toString();
  if (text == null || text.isEmpty) return Text(empty);
  return Tooltip(message: text, child: Text(text, style: mono ? const TextStyle(fontFamily: 'monospace') : null));
}

/// A window-centered dialog on desktop, the existing sheet on touch devices.
Future<T?> showAdaptivePanel<T>(BuildContext context, Widget content) {
  if (!isDesktop(context)) {
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => content,
    );
  }
  return showDialog<T>(
    context: context,
    useRootNavigator: false,
    builder: (context) => Dialog(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: clampDouble(MediaQuery.sizeOf(context).height - 72, 120, 560)),
        child: SizedBox(width: 480, child: Padding(padding: const EdgeInsets.only(top: 16), child: content)),
      ),
    ),
  );
}
