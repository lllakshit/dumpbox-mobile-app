import 'package:flutter/material.dart';

import '../../planner/planner_models.dart';
import '../../planner/ui/entry_editor.dart';
import '../../planner/ui/planner_widgets.dart';
import '../hq_models.dart';
import 'hq_widgets.dart';

/// A startup's tasks by status. They are ordinary planner tasks, read from and changed through the planner, so they
/// work offline, ring their reminders and show in the Planner tab.
class HqTasks extends StatefulWidget {
  const HqTasks({super.key, required this.env, required this.startup});
  final HqEnv env;
  final HqRecord startup;

  @override
  State<HqTasks> createState() => _HqTasksState();
}

class _HqTasksState extends State<HqTasks> with AutomaticKeepAliveClientMixin {
  /// Project names, when they could be loaded.
  Map<String, String> _projects = const {};
  final Set<String> _open = {};

  HqEnv get env => widget.env;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final synced = env.planner.sync();
    try {
      final list = await env.api.hqList('projects', {'startup_id': widget.startup.id});
      if (mounted) setState(() => _projects = {for (final p in list) p.id: p.text('name')});
    } catch (_) {
      // tasks still show, without project names
    }
    await synced;
  }

  String _statusOf(Entry t) => t.workStatus ?? (t.isDone ? 'completed' : 'todo');

  int _order(Entry a, Entry b) {
    const rank = {'urgent': 0, 'high': 1, 'medium': 2, 'low': 3};
    final p = (rank[a.priority] ?? 4).compareTo(rank[b.priority] ?? 4);
    if (p != 0) return p;
    String due(Entry e) => e.startDate ?? e.startAt?.toIso8601String() ?? '9999';
    final d = due(a).compareTo(due(b));
    return d != 0 ? d : a.position.compareTo(b.position);
  }

  Future<void> _toggle(Entry t) async {
    final messenger = ScaffoldMessenger.of(context);
    await env.planner.toggleDone(t);
    messenger.showSnackBar(SnackBar(content: Text(t.isDone ? 'Marked not done' : (t.repeats ? 'Done. Next one scheduled.' : 'Done'))));
  }

  Widget _tile(Entry t) {
    final c = Theme.of(context).colorScheme;
    final muted = TextStyle(fontSize: 12, color: c.onSurfaceVariant);
    final due = dueLabel(t);
    final failure = env.planner.failureFor(t.id);
    final project = _projects[t.projectId];
    return InkWell(
      onTap: () => openEntryEditor(context, env.planner, entry: t),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 16, 4),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          IconButton(
            tooltip: t.isDone ? 'Mark not done' : 'Mark done',
            onPressed: () => _toggle(t),
            icon: Icon(t.isDone ? Icons.check_circle : Icons.radio_button_unchecked, color: hexColor(env.planner.colorOf(t))),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 12, bottom: 4),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(t.title, style: TextStyle(decoration: t.isDone ? TextDecoration.lineThrough : null, color: t.isDone ? c.onSurfaceVariant : null)),
                if (failure != null) Text(failure, style: TextStyle(fontSize: 12, color: c.error)),
                Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  if (due.isNotEmpty) Text(due, style: isOverdue(t) ? muted.copyWith(color: c.error) : muted),
                  if (t.repeats) Icon(Icons.repeat, size: 14, color: c.onSurfaceVariant),
                  if (t.priority != null) HqChip(optionLabel(env.schema.priorities, t.priority), value: t.priority),
                  if (project != null) Text(project, style: muted),
                  for (final l in t.labels) Text('#$l', style: muted.copyWith(color: c.primary)),
                ]),
              ]),
            ),
          ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final id = widget.startup.id;
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        heroTag: null,
        onPressed: () => openEntryEditor(context, env.planner, draft: {'kind': 'task', 'startup_id': id}),
        icon: const Icon(Icons.add_task),
        label: const Text('New task'),
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: QuickAddField(engine: env.planner, kind: 'task', hint: 'Add a task for this startup', extra: {'startup_id': id}),
        ),
        Expanded(
          child: ListenableBuilder(
            listenable: env.planner,
            builder: (context, _) {
              final tasks = env.planner.entries.where((e) => e.isTask && e.startupId == id).toList();
              return RefreshIndicator(
                onRefresh: _refresh,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.only(bottom: 96),
                  children: [
                    if (!env.planner.online) const HqNote('Offline: changes to tasks are kept and sent later.'),
                    if (tasks.isEmpty) const HqNote('No tasks yet.'),
                    for (final s in env.schema.taskStatuses) ..._group(s, tasks.where((t) => _statusOf(t) == s.value).toList()..sort(_order)),
                  ],
                ),
              );
            },
          ),
        ),
      ]),
    );
  }

  /// Finished and cancelled tasks start folded.
  List<Widget> _group(HqOption status, List<Entry> tasks) {
    if (tasks.isEmpty) return const [];
    if (status.value != 'completed' && status.value != 'cancelled') {
      return [HqHeader('${status.label} (${tasks.length})'), for (final t in tasks) _tile(t)];
    }
    final shown = _open.contains(status.value);
    return [
      ListTile(
        title: Text('${status.label} (${tasks.length})', style: const TextStyle(fontWeight: FontWeight.w600)),
        trailing: Icon(shown ? Icons.expand_less : Icons.expand_more),
        onTap: () => setState(() => shown ? _open.remove(status.value) : _open.add(status.value)),
      ),
      if (shown)
        for (final t in tasks) _tile(t),
    ];
  }
}
