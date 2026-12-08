import 'package:flutter/material.dart';

import '../hq_models.dart';
import 'hq_editor.dart';
import 'hq_widgets.dart';

/// Records of one type under one parent ({startup_id: …}, {customer_id: …} or {metric_id: …}), for every type.
/// The schema says what each row shows; the few differences between types are in this file: money totals, the roadmap
/// grouped by horizon, and customers and metrics opening their own conversations / readings.
class HqRecordList extends StatefulWidget {
  const HqRecordList({super.key, required this.env, required this.resource, required this.parent, this.header = const [], this.addLabel, this.emptyText});
  final HqEnv env;
  final String resource;
  final Map<String, String> parent;

  /// Shown above the records (the parent's own details).
  final List<Widget> header;
  final String? addLabel;
  final String? emptyText;

  @override
  State<HqRecordList> createState() => _HqRecordListState();
}

class _HqRecordListState extends State<HqRecordList> with AutomaticKeepAliveClientMixin {
  List<HqRecord>? _records;
  String? _error;
  int _seq = 0;

  HqResource get resource => widget.env.schema.of(widget.resource);

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// Dated things by their date; everything else stays newest first, as the server sends it.
  void _sort(List<HqRecord> list) {
    final by = switch (widget.resource) {
      'interactions' => 'happened_at',
      'metric-values' => 'recorded_on',
      'finance' => 'happened_on',
      'milestones' => 'due_on',
      _ => null,
    };
    if (by == null) return;
    final soonestFirst = widget.resource == 'milestones';
    list.sort((a, b) {
      final x = a.text(by);
      final y = b.text(by);
      if (x.isEmpty || y.isEmpty) return x.isEmpty == y.isEmpty ? 0 : (x.isEmpty ? 1 : -1);
      return soonestFirst ? x.compareTo(y) : y.compareTo(x);
    });
  }

  Future<void> _load() async {
    final mine = ++_seq;
    if (_error != null) setState(() => _error = null);
    try {
      final list = await widget.env.api.hqList(widget.resource, widget.parent);
      if (!mounted || mine != _seq) return;
      _sort(list);
      setState(() => _records = list);
    } catch (e) {
      if (mounted && mine == _seq) setState(() => _error = hqError(e));
    }
  }

  Future<void> _edit(HqRecord? record) async {
    final r = await openHqEditor(
      context,
      widget.env,
      resource: widget.resource,
      record: record,
      fixed: record == null ? widget.parent : const {},
      title: record == null ? widget.addLabel : null,
      onRestored: () {
        if (mounted) _load();
      },
    );
    // Reload even after "nothing saved": a clash may have shown a newer copy.
    if (mounted && (r != null || record != null)) await _load();
  }

  Future<void> _open(HqRecord record) async {
    if (widget.resource == 'customers' || widget.resource == 'metrics') {
      await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => HqListScreen(env: widget.env, parentResource: widget.resource, parent: record)));
      if (mounted) await _load();
    } else {
      await _edit(record);
    }
  }

  Future<void> _addReading(HqRecord metric) async {
    final r = await openHqEditor(context, widget.env, resource: 'metric-values', fixed: {'metric_id': metric.id}, title: 'Add a reading');
    if (r != null && mounted) await _load();
  }

  Widget _tile(HqRecord r) => HqRecordTile(
        resource: resource,
        record: r,
        onTap: () => _open(r),
        trailing: widget.resource == 'metrics' ? IconButton(tooltip: 'Add a reading', icon: const Icon(Icons.add_chart), onPressed: () => _addReading(r)) : null,
      );

  List<Widget> _rows(List<HqRecord> records) {
    if (widget.resource != 'milestones') return [for (final r in records) _tile(r)];
    final horizons = [...?resource.field('horizon')?.options, const HqOption('', 'No horizon')];
    return [
      for (final h in horizons)
        if (records.any((r) => r.text('horizon') == h.value)) ...[
          HqHeader(h.label),
          for (final r in records)
            if (r.text('horizon') == h.value) _tile(r),
        ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final records = _records;
    final label = widget.addLabel ?? 'New ${resource.label.toLowerCase()}';
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(heroTag: null, onPressed: () => _edit(null), icon: const Icon(Icons.add), label: Text(label)),
      body: RefreshIndicator(
        onRefresh: _load,
        child: records == null && _error != null
            ? HqLoadError(message: _error!, onRetry: _load)
            : ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.only(top: 4, bottom: 96),
                children: [
                  ...widget.header,
                  if (_error != null) HqNote(_error!, error: true),
                  if (records == null)
                    const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()))
                  else ...[
                    if (widget.resource == 'finance')
                      for (final m in moneyByCurrency(records)) HqMoneyCard(money: m),
                    if (records.isEmpty) HqNote(widget.emptyText ?? 'No ${resource.plural.toLowerCase()} yet.'),
                    ..._rows(records),
                  ],
                ],
              ),
      ),
    );
  }
}

/// A record in a list: name, the schema's summary fields, what the server counted for it, and its status.
class HqRecordTile extends StatelessWidget {
  const HqRecordTile({super.key, required this.resource, required this.record, required this.onTap, this.trailing});
  final HqResource resource;
  final HqRecord record;
  final VoidCallback onTap;
  final Widget? trailing;

  String get _summary {
    final money = resource.key == 'finance';
    // Where the list is already a log by date, the date needs no label.
    final bare = money || resource.key == 'interactions' || resource.key == 'metric-values';
    final parts = <String>[];
    for (final key in money ? const ['category', 'happened_on', 'note'] : resource.summary) {
      final f = resource.field(key);
      if (f == null) continue;
      final v = hqValue(f, record).split('\n').first;
      if (v.isEmpty) continue;
      if (!bare && (f.type == 'date' || f.key == 'target')) {
        parts.add('${f.label} $v');
      } else if (f.key == 'priority') {
        parts.add('$v priority');
      } else {
        parts.add(v);
      }
    }
    return parts.join(' · ');
  }

  /// Numbers the server adds to lists.
  String get _counted {
    switch (resource.key) {
      case 'startups':
        return record['open_tasks'] == null ? '' : '${record.number('open_tasks')} open tasks · ${record.number('open_projects')} open projects';
      case 'projects':
        return record.number('tasks_total') == 0 ? '' : '${record.number('tasks_done')}/${record.number('tasks_total')} tasks done';
      case 'metrics':
        final latest = record['latest'] as Map?;
        if (latest == null) return record['readings'] == null ? '' : 'No readings yet';
        final unit = record.text('unit').isEmpty ? '' : ' ${record.text('unit')}';
        final previous = record['previous'] as Map?;
        return 'Latest ${formatMoney(latest['value'] as num, '')}$unit on ${hqDay(latest['recorded_on'] as String?)}'
            '${previous == null ? '' : ' (before: ${formatMoney(previous['value'] as num, '')})'}';
      case 'customers':
        final last = record.text('last_interaction_at');
        return last.isEmpty ? '' : 'Last conversation ${hqWhen(last)}';
      case 'opportunities':
        return record['probability'] == null ? '' : '${record.number('probability')}% likely';
      default:
        return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final muted = text.bodySmall?.copyWith(color: c.onSurfaceVariant);
    final summary = _summary;
    final counted = _counted;
    final statusKey = resource.key == 'finance' ? null : resource.status;
    final status = statusKey == null ? '' : record.text(statusKey);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 10, trailing == null ? 16 : 4, 10),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(hqRecordName(resource, record), style: text.titleSmall, maxLines: 2, overflow: TextOverflow.ellipsis),
              if (summary.isNotEmpty) Text(summary, style: muted, maxLines: 2, overflow: TextOverflow.ellipsis),
              if (counted.isNotEmpty) Text(counted, style: muted, maxLines: 2, overflow: TextOverflow.ellipsis),
              if (status.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: HqChip(optionLabel(resource.field(statusKey)?.options ?? const [], status), value: status)),
            ]),
          ),
          ?trailing,
        ]),
      ),
    );
  }
}

/// A customer with its conversations, or a metric with its readings.
class HqListScreen extends StatefulWidget {
  const HqListScreen({super.key, required this.env, required this.parentResource, required this.parent});
  final HqEnv env;

  /// customers | metrics
  final String parentResource;
  final HqRecord parent;

  @override
  State<HqListScreen> createState() => _HqListScreenState();
}

class _HqListScreenState extends State<HqListScreen> {
  late HqRecord _parent = widget.parent;

  Future<void> _reloadParent() async {
    try {
      final fresh = await widget.env.api.hqRecord(widget.parentResource, _parent.id);
      if (mounted) setState(() => _parent = fresh);
    } catch (_) {
      // what is on screen stays
    }
  }

  Future<void> _edit() async {
    final nav = Navigator.of(context);
    final r = await openHqEditor(context, widget.env, resource: widget.parentResource, record: _parent);
    if (!mounted) return;
    if (r == null) {
      await _reloadParent();
    } else if (r.deleted) {
      nav.pop();
    } else {
      setState(() => _parent = r.record);
    }
  }

  @override
  Widget build(BuildContext context) {
    final resource = widget.env.schema.of(widget.parentResource);
    final customer = widget.parentResource == 'customers';
    final child = customer ? 'interactions' : 'metric-values';
    return Scaffold(
      appBar: AppBar(
        title: Text(hqRecordName(resource, _parent)),
        actions: [IconButton(tooltip: 'Edit ${resource.label.toLowerCase()}', icon: const Icon(Icons.edit_outlined), onPressed: _edit)],
      ),
      body: HqRecordList(
        env: widget.env,
        resource: child,
        parent: {customer ? 'customer_id' : 'metric_id': _parent.id},
        header: [HqFieldList(resource: resource, record: _parent), HqHeader(widget.env.schema.of(child).plural)],
        addLabel: customer ? 'Log a conversation' : 'Add a reading',
        emptyText: customer ? 'No conversations logged yet.' : 'No readings yet.',
      ),
    );
  }
}
