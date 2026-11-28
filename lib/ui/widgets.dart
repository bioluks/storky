import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api/stork_api.dart';
import 'format.dart';
import 'theme.dart';

/// Loads data with [loader] and renders it with [builder]; shows a spinner,
/// a retryable error and supports pull-to-refresh via [AsyncViewState.reload].
class AsyncView<T> extends StatefulWidget {
  const AsyncView({super.key, required this.loader, required this.builder, this.autoRefresh});

  final Future<T> Function() loader;
  final Widget Function(BuildContext context, T data, Future<void> Function() reload) builder;

  /// Optional periodic refresh while the view is visible.
  final Duration? autoRefresh;

  @override
  State<AsyncView<T>> createState() => AsyncViewState<T>();
}

class AsyncViewState<T> extends State<AsyncView<T>> {
  T? _data;
  Object? _error;
  bool _loading = true;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    reload();
    if (widget.autoRefresh != null) {
      _timer = Timer.periodic(widget.autoRefresh!, (_) => reload(silent: true));
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> reload({bool silent = false}) async {
    if (!silent && mounted) setState(() => _loading = _data == null);
    try {
      final d = await widget.loader();
      if (!mounted) return;
      setState(() {
        _data = d;
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _data == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_data == null) {
      return ErrorView(error: _error, onRetry: reload);
    }
    return Column(
      children: [
        if (_error != null)
          MaterialBanner(
            content: Text('Refresh failed: $_error'),
            actions: [TextButton(onPressed: reload, child: const Text('Retry'))],
          ),
        Expanded(child: widget.builder(context, _data as T, reload)),
      ],
    );
  }
}

class ErrorView extends StatelessWidget {
  const ErrorView({super.key, required this.error, this.onRetry});
  final Object? error;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final forbidden = error is ApiException && (error as ApiException).isForbidden;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(forbidden ? Icons.lock_outline : Icons.cloud_off_outlined,
                size: 48, color: Theme.of(context).colorScheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text(forbidden ? 'Not allowed for this account' : '$error', textAlign: TextAlign.center),
            if (onRetry != null && !forbidden) ...[
              const SizedBox(height: 16),
              OutlinedButton.icon(onPressed: onRetry, icon: const Icon(Icons.refresh), label: const Text('Retry')),
            ],
          ],
        ),
      ),
    );
  }
}

class EmptyView extends StatelessWidget {
  const EmptyView({super.key, required this.text, this.icon = Icons.inbox_outlined});
  final String text;
  final IconData icon;

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 44, color: Theme.of(context).colorScheme.onSurfaceVariant),
            const SizedBox(height: 10),
            Text(text, textAlign: TextAlign.center, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ]),
        ),
      );
}

/// Infinite-scroll list backed by Stork's `start`/`limit` pagination.
class PagedList extends StatefulWidget {
  const PagedList({
    super.key,
    required this.fetch,
    required this.itemBuilder,
    this.pageSize = 50,
    this.emptyText = 'Nothing here',
    this.header,
    this.separated = true,
  });

  final Future<ApiPage> Function(int start, int limit) fetch;
  final Widget Function(BuildContext context, Json item) itemBuilder;
  final int pageSize;
  final String emptyText;
  final Widget? header;
  final bool separated;

  @override
  State<PagedList> createState() => PagedListState();
}

class PagedListState extends State<PagedList> {
  final List<Json> _items = [];
  int _total = -1;
  bool _loading = false;
  Object? _error;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    refresh();
  }

  Future<void> refresh() async {
    _generation++;
    setState(() {
      _items.clear();
      _total = -1;
      _error = null;
      _loading = false;
    });
    await _more();
  }

  Future<void> _more() async {
    if (_loading || (_total >= 0 && _items.length >= _total)) return;
    final gen = _generation;
    setState(() => _loading = true);
    try {
      final p = await widget.fetch(_items.length, widget.pageSize);
      if (!mounted || gen != _generation) return;
      setState(() {
        _items.addAll(p.items);
        _total = p.items.isEmpty ? _items.length : p.total;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || gen != _generation) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_items.isEmpty) {
      if (_loading || _total < 0 && _error == null) {
        return Column(children: [
          if (widget.header != null) widget.header!,
          const Expanded(child: Center(child: CircularProgressIndicator())),
        ]);
      }
      return RefreshIndicator(
        onRefresh: refresh,
        child: ListView(children: [
          if (widget.header != null) widget.header!,
          SizedBox(
            height: 320,
            child: _error != null ? ErrorView(error: _error, onRetry: refresh) : EmptyView(text: widget.emptyText),
          ),
        ]),
      );
    }
    final hasHeader = widget.header != null;
    final more = _total < 0 || _items.length < _total;
    final count = _items.length + (hasHeader ? 1 : 0) + (more || _error != null ? 1 : 0);
    return RefreshIndicator(
      onRefresh: refresh,
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (n.metrics.extentAfter < 600) _more();
          return false;
        },
        child: ListView.builder(
          itemCount: count,
          itemBuilder: (context, i) {
            if (hasHeader) {
              if (i == 0) return widget.header!;
              i--;
            }
            if (i >= _items.length) {
              if (_error != null) {
                return ListTile(
                  leading: const Icon(Icons.error_outline),
                  title: Text('$_error'),
                  trailing: TextButton(onPressed: _more, child: const Text('Retry')),
                );
              }
              if (!_loading) WidgetsBinding.instance.addPostFrameCallback((_) => _more());
              return const Padding(
                padding: EdgeInsets.all(20),
                child: Center(child: SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 2.5))),
              );
            }
            final tile = widget.itemBuilder(context, _items[i]);
            return widget.separated && i > 0
                ? Column(mainAxisSize: MainAxisSize.min, children: [const Divider(indent: 16), tile])
                : tile;
          },
        ),
      ),
    );
  }
}

/// Search field with debounce, used at the top of list screens.
class SearchField extends StatefulWidget {
  const SearchField({super.key, required this.onChanged, this.hint = 'Search', this.initial = '', this.trailing});
  final ValueChanged<String> onChanged;
  final String hint;
  final String initial;
  final Widget? trailing;

  @override
  State<SearchField> createState() => _SearchFieldState();
}

class _SearchFieldState extends State<SearchField> {
  late final _ctl = TextEditingController(text: widget.initial);
  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    _ctl.dispose();
    super.dispose();
  }

  void _changed(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () => widget.onChanged(v.trim()));
    setState(() {});
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
        child: TextField(
          controller: _ctl,
          onChanged: _changed,
          textInputAction: TextInputAction.search,
          autocorrect: false,
          decoration: InputDecoration(
            hintText: widget.hint,
            prefixIcon: const Icon(Icons.search),
            suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: [
              if (_ctl.text.isNotEmpty)
                IconButton(
                  icon: const Icon(Icons.clear),
                  tooltip: 'Clear',
                  onPressed: () {
                    _ctl.clear();
                    _changed('');
                  },
                ),
              ?widget.trailing,
            ]),
          ),
        ),
      );
}

/// Rounded status pill.
class StatusChip extends StatelessWidget {
  const StatusChip(this.label, {super.key, required this.color, this.icon});
  final String label;
  final Color color;
  final IconData? icon;

  factory StatusChip.ok(BuildContext c, String label) =>
      StatusChip(label, color: StatusColors.of(c).ok, icon: Icons.check_circle);
  factory StatusChip.warn(BuildContext c, String label) =>
      StatusChip(label, color: StatusColors.of(c).warn, icon: Icons.warning_amber_rounded);
  factory StatusChip.error(BuildContext c, String label) =>
      StatusChip(label, color: StatusColors.of(c).error, icon: Icons.error);
  factory StatusChip.muted(BuildContext c, String label) =>
      StatusChip(label, color: StatusColors.of(c).muted);

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[Icon(icon, size: 14, color: color), const SizedBox(width: 4)],
          Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color)),
        ]),
      );
}

/// Utilization bar with percentage, colored like the Stork dashboard.
class UtilizationBar extends StatelessWidget {
  const UtilizationBar(this.percent, {super.key, this.label, this.compact = false});
  final num? percent;
  final String? label;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final p = (percent ?? 0).clamp(0, 100).toDouble();
    final color = StatusColors.of(context).utilization(p);
    final bar = ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: LinearProgressIndicator(
        value: p / 100,
        minHeight: compact ? 5 : 8,
        color: color,
        backgroundColor: Theme.of(context).colorScheme.surfaceContainerHigh,
      ),
    );
    if (compact) return bar;
    return Row(children: [
      if (label != null) ...[Expanded(flex: 3, child: Text(label!, overflow: TextOverflow.ellipsis)), const SizedBox(width: 8)],
      Expanded(flex: 4, child: bar),
      const SizedBox(width: 8),
      SizedBox(
        width: 54,
        child: Text(Fmt.percent(percent), textAlign: TextAlign.end,
            style: TextStyle(fontWeight: FontWeight.w600, color: color, fontFeatures: const [FontFeature.tabularFigures()])),
      ),
    ]);
  }
}

/// Card with a title row used for grouping details.
class SectionCard extends StatelessWidget {
  const SectionCard({super.key, required this.title, required this.children, this.trailing, this.padding = true});
  final String title;
  final List<Widget> children;
  final Widget? trailing;
  final bool padding;

  @override
  Widget build(BuildContext context) => Card(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
            child: Row(children: [
              Expanded(child: Text(title, style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700))),
              ?trailing,
            ]),
          ),
          const Divider(),
          if (padding)
            Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 12), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children))
          else
            ...children,
        ]),
      );
}

/// Label/value row for detail screens; long-press copies the value.
class KV extends StatelessWidget {
  const KV(this.label, this.value, {super.key, this.mono = false, this.child});
  final String label;
  final String? value;
  final bool mono;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return InkWell(
      onLongPress: value == null || value!.isEmpty ? null : () => copyToClipboard(context, value!),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(
            width: 130,
            child: Text(label, style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant, height: 1.6)),
          ),
          Expanded(
            child: child ??
                SelectableText(
                  (value == null || value!.isEmpty) ? '–' : value!,
                  style: mono ? monoStyle.copyWith(color: t.colorScheme.onSurface) : t.textTheme.bodyMedium,
                ),
          ),
        ]),
      ),
    );
  }
}

void copyToClipboard(BuildContext context, String text) {
  Clipboard.setData(ClipboardData(text: text));
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(const SnackBar(content: Text('Copied to clipboard'), duration: Duration(seconds: 2)));
}

void showError(BuildContext context, Object e) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text('$e'),
      backgroundColor: Theme.of(context).colorScheme.error,
      duration: const Duration(seconds: 6),
    ));
}

void showInfo(BuildContext context, String msg) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(msg)));
}

Future<bool> confirm(BuildContext context, {required String title, required String message, String action = 'Delete', bool destructive = true}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(
          style: destructive ? FilledButton.styleFrom(backgroundColor: Theme.of(c).colorScheme.error) : null,
          onPressed: () => Navigator.pop(c, true),
          child: Text(action),
        ),
      ],
    ),
  );
  return r ?? false;
}

/// Runs [action] showing a blocking progress overlay; reports errors.
Future<T?> runBusy<T>(BuildContext context, Future<T> Function() action, {String? success}) async {
  final nav = Navigator.of(context, rootNavigator: true);
  final messenger = ScaffoldMessenger.of(context);
  final errColor = Theme.of(context).colorScheme.error;
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const PopScope(canPop: false, child: Center(child: CircularProgressIndicator())),
  );
  try {
    final r = await action();
    nav.pop();
    if (success != null) messenger.showSnackBar(SnackBar(content: Text(success)));
    return r;
  } catch (e) {
    nav.pop();
    messenger.showSnackBar(SnackBar(content: Text('$e'), backgroundColor: errColor, duration: const Duration(seconds: 6)));
    return null;
  }
}

/// Small header text for list sections.
class SectionHeader extends StatelessWidget {
  const SectionHeader(this.text, {super.key, this.trailing});
  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 12, 8),
        child: Row(children: [
          Expanded(
            child: Text(text.toUpperCase(),
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    letterSpacing: 0.8, fontWeight: FontWeight.w700, color: Theme.of(context).colorScheme.primary)),
          ),
          ?trailing,
        ]),
      );
}

/// Pretty-printed, selectable, horizontally scrollable JSON / text block.
class CodeBlock extends StatelessWidget {
  const CodeBlock(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainer,
          borderRadius: BorderRadius.circular(8),
        ),
        padding: const EdgeInsets.all(12),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SelectableText(text, style: monoStyle.copyWith(fontSize: 12)),
        ),
      );
}

/// Constrains content width on tablets/desktop for readability.
class ContentWidth extends StatelessWidget {
  const ContentWidth({super.key, required this.child, this.max = 900});
  final Widget child;
  final double max;

  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(constraints: BoxConstraints(maxWidth: max), child: child),
      );
}
