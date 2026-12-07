import 'dart:async';

import 'package:flutter/material.dart';

import '../../api.dart';
import '../tracker_models.dart';
import 'tracker_editor.dart';

/// The Jobs tab: the job-search sheet's five tabs plus every follow-up that is due, same data as the web's
/// Applications section. Edits here reach the sheet on the sheet script's next run; sheet edits arrive through [hub].
class TrackerScreen extends StatefulWidget {
  const TrackerScreen({super.key, required this.api, required this.hub, required this.active});
  final ApiClient api;
  final TrackerHub hub;

  /// True while this tab is the one on screen (the bottom bar keeps every tab alive).
  final bool active;

  @override
  State<TrackerScreen> createState() => _TrackerScreenState();
}

/// Scope "due" is the follow-ups list; any other value is a tab key.
const _due = 'due';

class _TrackerScreenState extends State<TrackerScreen> with WidgetsBindingObserver {
  TrackerSchema? _schema;
  TrackerSummary? _summary;
  String _scope = _due;
  String _status = '';
  String _query = '';
  bool _searching = false;
  final _search = TextEditingController();
  Timer? _typing;
  Timer? _poll;
  Timer? _nudge;

  List<TrackerRow>? _rows;
  bool _loading = false;
  String? _error;
  int _seq = 0;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.hub.addListener(_onHub);
    _poll = Timer.periodic(const Duration(seconds: 20), (_) {
      if (mounted && widget.active && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) _refresh();
    });
    if (widget.active) _start();
  }

  @override
  void didUpdateWidget(TrackerScreen old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) _started ? _refresh() : _start();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.hub.removeListener(_onHub);
    _poll?.cancel();
    _typing?.cancel();
    _nudge?.cancel();
    _search.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && widget.active && _started) _refresh();
  }

  void _onHub() {
    _nudge?.cancel();
    _nudge = Timer(const Duration(milliseconds: 400), () {
      if (mounted && widget.active && _started) _refresh();
    });
  }

  String _fail(Object e) => e is ApiException ? (e.isOffline ? 'Jobs need a connection.' : e.message) : 'Something went wrong';

  /// First open: the sheet's columns, then the counts; opens on the first tab when nothing is due.
  Future<void> _start() async {
    _started = true;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final schema = await widget.api.trackerSchema();
      final summary = await widget.api.trackerSummary();
      if (!mounted) return;
      setState(() {
        _schema = schema;
        _summary = summary;
        if (summary.due == 0 && schema.tabs.isNotEmpty) _scope = schema.tabs.first.key;
      });
      await _reload();
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = _fail(e);
          _loading = false;
          _started = false;
        });
      }
    }
  }

  Future<void> _loadSummary() async {
    try {
      final s = await widget.api.trackerSummary();
      if (mounted) setState(() => _summary = s);
    } catch (_) {
      // counts are a nice-to-have
    }
  }

  Future<List<TrackerRow>> _fetch() => widget.api.trackerRows(tab: _scope == _due ? null : _scope, query: _query, status: _status);

  Future<void> _reload() async {
    if (_schema == null) return _start();
    final mine = ++_seq;
    setState(() {
      _loading = true;
      _error = null;
    });
    unawaited(_loadSummary());
    try {
      final rows = await _fetch();
      if (mounted && mine == _seq) setState(() => _rows = rows);
    } catch (e) {
      if (mounted && mine == _seq) setState(() => _error = _fail(e));
    } finally {
      if (mounted && mine == _seq) setState(() => _loading = false);
    }
  }

  /// Background check: never shows an error, never replaces a newer load.
  Future<void> _refresh() async {
    if (_schema == null) return;
    final at = _seq;
    unawaited(_loadSummary());
    try {
      final rows = await _fetch();
      if (mounted && at == _seq) {
        setState(() {
          _rows = rows;
          _error = null;
        });
      }
    } catch (_) {
      // a failed background check changes nothing
    }
  }

  void _setScope(String s) {
    if (s == _scope) return;
    setState(() {
      _scope = s;
      _status = '';
      _rows = null;
    });
    _reload();
  }

  void _onSearch(String v) {
    _typing?.cancel();
    _typing = Timer(const Duration(milliseconds: 350), () {
      if (_query == v.trim()) return;
      _query = v.trim();
      _reload();
    });
  }

  Future<void> _open(TrackerRow row) async {
    final tab = _schema?.tab(row.tab);
    if (tab == null) return;
    final saved = await openTrackerEditor(context, api: widget.api, tab: tab, row: row);
    if (saved != null && mounted) _reload();
  }

  Future<void> _create() async {
    final schema = _schema;
    if (schema == null || schema.tabs.isEmpty) return;
    var tab = schema.tab(_scope);
    if (tab == null) {
      tab = await showModalBottomSheet<TrackerTab>(
        context: context,
        showDragHandle: true,
        builder: (context) => SafeArea(
          child: ListView(shrinkWrap: true, children: [
            const ListTile(title: Text('Add to which tab?')),
            for (final t in schema.tabs) ListTile(title: Text(t.name), subtitle: Text('${t.prefix}-###'), onTap: () => Navigator.pop(context, t)),
          ]),
        ),
      );
      if (tab == null || !mounted) return;
    }
    final saved = await openTrackerEditor(context, api: widget.api, tab: tab);
    if (saved == null || !mounted) return;
    if (saved.tab != _scope && _scope != _due) {
      _setScope(saved.tab);
    } else {
      _reload();
    }
  }

  String get _title {
    if (_scope == _due) return 'Follow-ups';
    return _schema?.tab(_scope)?.name ?? 'Jobs';
  }

  @override
  Widget build(BuildContext context) {
    final schema = _schema;
    final tab = schema?.tab(_scope);
    return Scaffold(
      appBar: AppBar(
        title: _searching
            ? TextField(
                controller: _search,
                autofocus: true,
                onChanged: _onSearch,
                textInputAction: TextInputAction.search,
                decoration: const InputDecoration(hintText: 'Search company, role, notes', border: InputBorder.none, filled: false),
              )
            : Text(_title),
        actions: [
          IconButton(
            tooltip: _searching ? 'Close search' : 'Search jobs',
            icon: Icon(_searching ? Icons.close : Icons.search),
            onPressed: () {
              setState(() => _searching = !_searching);
              if (!_searching && _query.isNotEmpty) {
                _search.clear();
                _query = '';
                _reload();
              }
            },
          ),
        ],
        bottom: schema == null
            ? null
            : PreferredSize(
                preferredSize: const Size.fromHeight(52),
                child: _ScopeStrip(schema: schema, summary: _summary, scope: _scope, onPick: _setScope),
              ),
      ),
      floatingActionButton: schema == null ? null : FloatingActionButton(tooltip: 'New', onPressed: _create, child: const Icon(Icons.add)),
      body: RefreshIndicator(
        onRefresh: _reload,
        child: Builder(builder: (context) {
          if (_error != null && _rows == null) {
            return ListView(children: [
              const SizedBox(height: 80),
              Center(child: Text(_error!, textAlign: TextAlign.center)),
              Center(child: TextButton(onPressed: _reload, child: const Text('Try again'))),
            ]);
          }
          final rows = _rows;
          final header = <Widget>[
            _SheetLine(summary: _summary),
            if (tab != null) _StatusFilter(tab: tab, summary: _summary?.of(tab.key), value: _status, onPick: (s) {
              setState(() => _status = s);
              _reload();
            }),
          ];
          if (rows == null || rows.isEmpty) {
            return ListView(physics: const AlwaysScrollableScrollPhysics(), children: [
              ...header,
              const SizedBox(height: 60),
              Center(
                child: _loading || rows == null
                    ? const CircularProgressIndicator()
                    : Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 32),
                        child: Text(
                          _query.isNotEmpty || _status.isNotEmpty
                              ? 'Nothing matches.'
                              : _scope == _due
                                  ? 'No follow-ups due. Rows with a Follow-up Date of today or earlier show here.'
                                  : (_summary?.total ?? 0) == 0 && !(_summary?.connected ?? false)
                                      ? 'Nothing here yet. Connect your sheet once from a computer: DumpBox on the web → Settings → Applications → Make sync key → Copy script.'
                                      : 'Nothing in this tab yet.',
                          textAlign: TextAlign.center,
                        ),
                      ),
              ),
            ]);
          }
          final today = trackerToday();
          return ListView.separated(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.only(bottom: 88),
            itemCount: rows.length + header.length,
            separatorBuilder: (_, i) => i < header.length ? const SizedBox.shrink() : const Divider(height: 1),
            itemBuilder: (context, i) {
              if (i < header.length) return header[i];
              final r = rows[i - header.length];
              return TrackerRowTile(row: r, tab: schema?.tab(r.tab), today: today, showTab: _scope == _due, onTap: () => _open(r));
            },
          );
        }),
      ),
    );
  }
}

/// Follow-ups, then the five sheet tabs, each with its count.
class _ScopeStrip extends StatelessWidget {
  const _ScopeStrip({required this.schema, required this.summary, required this.scope, required this.onPick});
  final TrackerSchema schema;
  final TrackerSummary? summary;
  final String scope;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    Widget chip(String key, String label, int? count, {bool alert = false}) {
      final c = Theme.of(context).colorScheme;
      return Padding(
        padding: const EdgeInsets.only(right: 6),
        child: ChoiceChip(
          selected: scope == key,
          onSelected: (_) => onPick(key),
          label: Text(count == null ? label : '$label  $count'),
          labelStyle: alert && scope != key ? TextStyle(color: c.error, fontWeight: FontWeight.w600) : null,
          showCheckmark: false,
        ),
      );
    }

    final due = summary?.due;
    return SizedBox(
      height: 52,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        children: [
          chip(_due, 'Follow-ups', due, alert: (due ?? 0) > 0),
          for (final t in schema.tabs) chip(t.key, t.short, summary?.of(t.key)?.total),
        ],
      ),
    );
  }
}

/// "Sheet: last change from the sheet 3 min ago · last write 1 min ago", or how to connect it.
class _SheetLine extends StatelessWidget {
  const _SheetLine({required this.summary});
  final TrackerSummary? summary;

  @override
  Widget build(BuildContext context) {
    final s = summary;
    if (s == null) return const SizedBox.shrink();
    final style = Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    final text = s.connected
        ? 'Sheet: from sheet ${agoLabel(s.lastPushAt)} · to sheet ${agoLabel(s.lastPullAt)}'
        : 'Sheet not connected yet (web → Settings → Applications)';
    return Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 4), child: Text(text, style: style));
  }
}

class _StatusFilter extends StatelessWidget {
  const _StatusFilter({required this.tab, required this.summary, required this.value, required this.onPick});
  final TrackerTab tab;
  final TabSummary? summary;
  final String value;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    final counts = summary?.byStatus ?? const <String, int>{};
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      child: Row(children: [
        Text('Status', style: Theme.of(context).textTheme.bodyMedium),
        const SizedBox(width: 12),
        Expanded(
          child: DropdownButton<String>(
            isExpanded: true,
            value: value,
            underline: const SizedBox.shrink(),
            onChanged: (v) => onPick(v ?? ''),
            items: [
              DropdownMenuItem(value: '', child: Text('All${summary == null ? '' : ' (${summary!.total})'}')),
              for (final s in tab.statuses) DropdownMenuItem(value: s, child: Text(counts[s] == null ? s : '$s (${counts[s]})')),
            ],
          ),
        ),
      ]),
    );
  }
}

/// One row: ID, company and role, status chip, follow-up label, and a marker while it waits for the sheet.
class TrackerRowTile extends StatelessWidget {
  const TrackerRowTile({super.key, required this.row, required this.tab, required this.today, required this.onTap, this.showTab = false});
  final TrackerRow row;
  final TrackerTab? tab;
  final String today;
  final bool showTab;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final tone = statusTone(row.status);
    final toneColor = tone > 0 ? const Color(0xFF2E8B57) : (tone < 0 ? c.error : c.onSurfaceVariant);
    final follow = row.followUpOn == null ? null : followLabel(row.followUpOn!, today);
    final title = row.company.isNotEmpty ? row.company : (row.data[tab?.title] ?? '');
    final subtitle = row.role.isNotEmpty ? row.role : (row.data[tab?.subtitle] ?? '');
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text(row.recordId, style: text.labelSmall?.copyWith(color: c.onSurfaceVariant, fontFeatures: const [FontFeature.tabularFigures()])),
            if (showTab && tab != null) ...[
              const SizedBox(width: 6),
              Text('· ${tab!.short}', style: text.labelSmall?.copyWith(color: c.onSurfaceVariant)),
            ],
            const Spacer(),
            if (row.pendingSheet) Text('↻ to sheet', style: text.labelSmall?.copyWith(color: c.primary)),
          ]),
          const SizedBox(height: 2),
          Text(title.isEmpty ? '(no name)' : title, style: text.titleSmall, maxLines: 1, overflow: TextOverflow.ellipsis),
          if (subtitle.isNotEmpty) Text(subtitle, style: text.bodyMedium?.copyWith(color: c.onSurfaceVariant), maxLines: 1, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
            if (row.status.isNotEmpty)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(color: toneColor.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(6)),
                child: Text(row.status, style: text.labelSmall?.copyWith(color: toneColor, fontWeight: FontWeight.w600)),
              ),
            if (follow != null)
              Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.event, size: 14, color: follow.late ? c.error : (follow.soon ? const Color(0xFFD18A1F) : c.onSurfaceVariant)),
                const SizedBox(width: 3),
                Text(
                  follow.text,
                  style: text.labelSmall?.copyWith(color: follow.late ? c.error : (follow.soon ? const Color(0xFFD18A1F) : c.onSurfaceVariant)),
                ),
              ]),
          ]),
        ]),
      ),
    );
  }
}
