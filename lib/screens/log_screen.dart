import 'package:material_ui/material_ui.dart';

import '../api/stork_api.dart';
import '../core/session.dart';
import '../ui/nav.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'daemons_screen.dart' show DaemonDetailScreen, storkInt;

/// Tail of a Kea log file (`GET /logs/{id}`), like the web UI log viewer.
class LogScreen extends StatefulWidget {
  const LogScreen({super.key, required this.id, required this.title});
  final int id;
  final String title;

  @override
  State<LogScreen> createState() => _LogScreenState();
}

class _LogScreenState extends State<LogScreen> {
  static const _chunk = 4000;
  int _maxLength = _chunk;
  final _view = GlobalKey<AsyncViewState<Json>>();
  final _scroll = ScrollController();
  List<String> _lines = const [];

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _setLength(int v) {
    setState(() => _maxLength = v);
    _view.currentState?.reload();
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: Text(widget.title, overflow: TextOverflow.ellipsis),
          actions: [
            IconButton(
              tooltip: 'Fetch fewer logs',
              icon: const Icon(Icons.remove),
              onPressed: _maxLength > _chunk ? () => _setLength(_maxLength - _chunk) : null,
            ),
            IconButton(tooltip: 'Fetch more logs', icon: const Icon(Icons.add), onPressed: () => _setLength(_maxLength + _chunk)),
            IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: () => _view.currentState?.reload()),
            IconButton(tooltip: 'Copy', icon: const Icon(Icons.copy), onPressed: () => copyToClipboard(context, _lines.join('\n'))),
          ],
        ),
        body: AsyncView<Json>(
          key: _view,
          loader: () async {
            final j = await context.api.getObj('/logs/${widget.id}', {'maxLength': _maxLength});
            _lines = ((j['contents'] as List?) ?? const []).map((e) => '$e').toList();
            _scrollToEnd();
            return j;
          },
          builder: (context, j, reload) {
            final t = Theme.of(context);
            final err = j['error'] as String?;
            final daemonId = storkInt(j['daemonId']);
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              ListTile(
                dense: true,
                leading: const Icon(Icons.article_outlined),
                title: Text('Log ${j['logTargetOutput'] ?? ''}', style: monoStyle),
                subtitle: Text('from ${j['daemonLabel'] ?? 'daemon'} · last ${_maxLength ~/ 1000} kB'),
                trailing: daemonId > 0 ? const Icon(Icons.chevron_right) : null,
                onTap: daemonId > 0 ? () => context.push(DaemonDetailScreen(id: daemonId)) : null,
              ),
              if (err != null && err.isNotEmpty)
                MaterialBanner(
                  leading: Icon(Icons.error_outline, color: StatusColors.of(context).error),
                  content: Text('Failed to fetch log file contents: $err'),
                  actions: [TextButton(onPressed: reload, child: const Text('Retry'))],
                ),
              Expanded(
                child: Container(
                  color: t.colorScheme.surfaceContainer,
                  child: RefreshIndicator(
                    onRefresh: reload,
                    child: _lines.isEmpty
                        ? ListView(children: const [SizedBox(height: 240, child: EmptyView(text: '(empty)'))])
                        : Scrollbar(
                            controller: _scroll,
                            child: SingleChildScrollView(
                              controller: _scroll,
                              physics: const AlwaysScrollableScrollPhysics(),
                              padding: const EdgeInsets.all(12),
                              child: SelectableText.rich(TextSpan(children: _spans(context))),
                            ),
                          ),
                  ),
                ),
              ),
            ]);
          },
        ),
      );

  static final _sev = RegExp(r'(FATAL|ERROR|WARN|INFO|DEBUG)');

  /// Colors severity keywords like the web UI.
  List<TextSpan> _spans(BuildContext context) {
    final c = StatusColors.of(context);
    final base = monoStyle.copyWith(fontSize: 12, color: Theme.of(context).colorScheme.onSurface);
    final out = <TextSpan>[];
    // The first line of a tail is usually cut mid-line; the web UI drops it.
    final lines = _lines.length > 1 ? _lines.sublist(1) : _lines;
    for (final line in lines) {
      var last = 0;
      for (final m in _sev.allMatches(line)) {
        if (m.start > last) out.add(TextSpan(text: line.substring(last, m.start), style: base));
        final color = switch (m[0]) {
          'ERROR' || 'FATAL' => c.error,
          'WARN' => c.warn,
          'INFO' => Theme.of(context).colorScheme.primary,
          _ => c.muted,
        };
        out.add(TextSpan(text: m[0], style: base.copyWith(color: color, fontWeight: FontWeight.w700)));
        last = m.end;
      }
      out.add(TextSpan(text: '${line.substring(last)}\n', style: base));
    }
    return out;
  }
}
