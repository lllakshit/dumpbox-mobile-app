import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../api.dart';
import '../../planner/planner_engine.dart';
import '../../planner/ui/entry_editor.dart';
import '../../sync_engine.dart';
import '../hq_models.dart';
import 'hq_documents.dart';
import 'hq_editor.dart';
import 'hq_list.dart';
import 'hq_startup_screen.dart';
import 'hq_widgets.dart';

/// Startup HQ: the whole portfolio at a glance, search, and the way into each startup.
class HqHomeScreen extends StatefulWidget {
  const HqHomeScreen({super.key, required this.api, required this.planner, required this.sync});
  final ApiClient api;
  final PlannerEngine planner;
  final SyncEngine sync;

  @override
  State<HqHomeScreen> createState() => _HqHomeScreenState();
}

class _HqHomeScreenState extends State<HqHomeScreen> {
  late final HqCache _cache = hqCacheFor(widget.api);
  String? _error;
  int _seq = 0;

  bool _searching = false;
  final _search = TextEditingController();
  Timer? _typing;
  List<HqHit>? _hits;
  String? _searchError;
  int _searchSeq = 0;

  HqEnv get env => HqEnv(api: widget.api, planner: widget.planner, sync: widget.sync, schema: _cache.schema!);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _typing?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_seq;
    if (_error != null) setState(() => _error = null);
    try {
      _cache.schema = await widget.api.hqSchema();
      final results = await Future.wait<Object>([widget.api.hqOverview(), widget.api.hqList('startups')]);
      if (!mounted || mine != _seq) return;
      setState(() {
        _cache.overview = results[0] as HqOverview;
        _cache.startups = results[1] as List<HqRecord>;
      });
    } catch (e) {
      if (mounted && mine == _seq) setState(() => _error = hqError(e));
    }
  }

  String _startupName(String id) {
    for (final s in _cache.startups ?? const <HqRecord>[]) {
      if (s.id == id) return s.text('name');
    }
    return '';
  }

  Future<void> _openStartup(HqRecord startup) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => HqStartupScreen(env: env, startup: startup)));
    if (mounted) await _load();
  }

  Future<void> _newStartup() async {
    final r = await openHqEditor(context, env, resource: 'startups');
    if (r == null || !mounted) return;
    unawaited(_load());
    await _openStartup(r.record);
  }

  /// Opens whatever a search result or an overview row points at.
  Future<void> _openHit(HqHit hit) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      switch (hit.entity) {
        case 'task':
          var task = widget.planner.byId(hit.id);
          if (task == null) {
            await widget.planner.sync();
            task = widget.planner.byId(hit.id);
          }
          if (!mounted) return;
          if (task == null) {
            messenger.showSnackBar(const SnackBar(content: Text('That task is not on this phone yet. Connect and try again.')));
            return;
          }
          await openEntryEditor(context, widget.planner, entry: task);
          // Send it first, so the numbers below are right.
          await widget.planner.sync();
        case 'document':
          await openCapture(context, env, hit.id);
        case 'startup':
          final startup = await widget.api.hqRecord('startups', hit.id);
          if (mounted) await _openStartup(startup);
          return;
        default:
          final resource = resourceOfEntity[hit.entity];
          if (resource == null) return;
          final record = await widget.api.hqRecord(resource, hit.id);
          if (!mounted) return;
          if (resource == 'customers' || resource == 'metrics') {
            await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => HqListScreen(env: env, parentResource: resource, parent: record)));
          } else {
            await openHqEditor(context, env, resource: resource, record: record);
          }
      }
      if (mounted) await _load();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(hqError(e))));
    }
  }

  void _onSearch(String v) {
    _typing?.cancel();
    _typing = Timer(const Duration(milliseconds: 350), () => _runSearch(v.trim()));
  }

  Future<void> _runSearch(String q) async {
    final mine = ++_searchSeq;
    if (q.isEmpty) {
      setState(() {
        _hits = null;
        _searchError = null;
      });
      return;
    }
    try {
      final hits = await widget.api.hqSearch(q);
      if (!mounted || mine != _searchSeq) return;
      setState(() {
        _hits = hits;
        _searchError = null;
      });
    } catch (e) {
      if (mounted && mine == _searchSeq) setState(() => _searchError = hqError(e, offline: 'Search needs a connection.'));
    }
  }

  void _toggleSearch() {
    _typing?.cancel();
    _searchSeq++;
    _search.clear();
    setState(() {
      _searching = !_searching;
      _hits = null;
      _searchError = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final ready = _cache.schema != null && _cache.overview != null && _cache.startups != null;
    return Scaffold(
      appBar: AppBar(
        title: _searching
            ? TextField(
                controller: _search,
                autofocus: true,
                onChanged: _onSearch,
                textInputAction: TextInputAction.search,
                inputFormatters: [LengthLimitingTextInputFormatter(100)],
                decoration: const InputDecoration(hintText: 'Search Startup HQ', border: InputBorder.none, enabledBorder: InputBorder.none, focusedBorder: InputBorder.none, filled: false),
              )
            : const Text('Startup HQ'),
        actions: [
          if (ready) IconButton(tooltip: _searching ? 'Close search' : 'Search', icon: Icon(_searching ? Icons.close : Icons.search), onPressed: _toggleSearch),
        ],
      ),
      floatingActionButton: ready && !_searching
          ? FloatingActionButton.extended(heroTag: null, onPressed: _newStartup, icon: const Icon(Icons.add), label: const Text('New startup'))
          : null,
      body: !ready
          ? (_error == null ? const Center(child: CircularProgressIndicator()) : HqLoadError(message: _error!, onRetry: _load))
          : _searching
              ? _results()
              : RefreshIndicator(onRefresh: _load, child: _dashboard()),
    );
  }

  Widget _results() {
    if (_searchError != null) return Align(alignment: Alignment.topLeft, child: HqNote(_searchError!, error: true));
    final hits = _hits;
    if (hits == null) return const Center(child: HqNote('Startups, records, tasks and linked documents.'));
    if (hits.isEmpty) return const Center(child: HqNote('Nothing found.'));
    return ListView.builder(
      itemCount: hits.length,
      itemBuilder: (context, i) {
        final h = hits[i];
        final about = [h.entity == 'document' ? 'Document' : entityLabel(h.entity), if (h.entity != 'startup') _startupName(h.startupId), h.detail.split('\n').first]
            .where((x) => x.isNotEmpty)
            .join(' · ');
        return ListTile(
          title: Text(h.title, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: Text(about, maxLines: 2, overflow: TextOverflow.ellipsis),
          onTap: () => _openHit(h),
        );
      },
    );
  }

  Widget _hit(HqHit h, {bool dated = true}) => ListTile(
        dense: true,
        title: Text(h.title, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Text([h.detail, _startupName(h.startupId)].where((x) => x.isNotEmpty).join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis),
        trailing: dated && h.dueOn != null ? Text(DateFormat('d MMM').format(DateTime.parse(h.dueOn!))) : null,
        onTap: () => _openHit(h),
      );

  Widget _dashboard() {
    final c = Theme.of(context).colorScheme;
    final o = _cache.overview!;
    final startups = _cache.startups!;
    final schema = _cache.schema!;
    final resource = schema.of('startups');
    final attention = o.attention;
    final priorities = o.priorities(schema);
    final milestones = o.milestones;
    final stats = <(String, int, String)>[
      ('Startups', o.count('startups', 'total'), '${o.count('startups', 'active')} active'),
      ('In validation', o.count('startups', 'validation'), ''),
      ('Open projects', o.count('projects', 'open'), ''),
      ('Open tasks', o.count('tasks', 'open'), '${o.count('tasks', 'overdue')} overdue'),
      ('Blocked tasks', o.count('tasks', 'blocked'), ''),
      ('Milestones open', o.count('milestones', 'open'), '${o.count('milestones', 'done')} done'),
      ('Customers', o.count('customers', 'total'), '${o.count('customers', 'won')} won'),
      ('Conversations', o.count('conversations', 'last_30_days'), 'last 30 days'),
      ('Open deals', o.count('opportunities', 'open'), ''),
      ('Experiments running', o.count('experiments', 'running'), '${o.count('experiments', 'passed')} passed'),
    ];
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.only(top: 8, bottom: 96),
      children: [
        if (_error != null) HqNote('$_error Showing what was loaded last.', error: true),
        if (startups.isEmpty) const HqNote('No startups yet. Tap “New startup” to add your first idea or company.'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: LayoutBuilder(builder: (context, box) {
            final columns = (box.maxWidth / 112).floor().clamp(2, 5);
            final width = (box.maxWidth - 8 * (columns - 1)) / columns;
            return Wrap(spacing: 8, runSpacing: 8, children: [
              for (final (label, value, note) in stats)
                SizedBox(
                  width: width,
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('$value', style: Theme.of(context).textTheme.titleLarge),
                        Text(label, style: const TextStyle(fontSize: 12), maxLines: 1, overflow: TextOverflow.ellipsis),
                        Text(note, style: TextStyle(fontSize: 11, color: c.onSurfaceVariant), maxLines: 1, overflow: TextOverflow.ellipsis),
                      ]),
                    ),
                  ),
                ),
            ]);
          }),
        ),
        if (o.openValue.isNotEmpty) HqNote('Open deal value: ${o.openValue.entries.map((e) => formatMoney(e.value, e.key)).join('  ·  ')}'),
        if (o.money.isNotEmpty) ...[
          const HqHeader('Money'),
          for (final m in o.money) HqMoneyCard(money: m, month: true),
        ],
        const HqHeader('Needs attention'),
        if (attention.isEmpty) const HqNote('Nothing needs attention.'),
        for (final h in attention) _hit(h),
        const HqHeader('Priority tasks'),
        if (priorities.isEmpty) const HqNote('No high or urgent tasks open.'),
        for (final h in priorities) _hit(h),
        const HqHeader('Upcoming milestones'),
        if (milestones.isEmpty) const HqNote('No dated milestones ahead.'),
        for (final h in milestones) _hit(h),
        const HqHeader('Portfolio'),
        if (startups.isEmpty) const HqNote('Nothing here yet.'),
        for (final s in startups) HqRecordTile(resource: resource, record: s, onTap: () => _openStartup(s)),
      ],
    );
  }
}
