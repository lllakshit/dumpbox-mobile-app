import 'dart:async';

import 'package:flutter/material.dart';

import '../../api.dart';
import '../../hq/ui/hq_widgets.dart' show HqHeader, HqLoadError, HqNote;
import '../../planner/planner_engine.dart';
import '../../planner/planner_models.dart';
import '../../planner/recurrence.dart';
import '../../planner/ui/entry_editor.dart';
import '../../planner/ui/planner_widgets.dart' show OccurrenceTile, confirm, dueLabel, hexColor;
import '../agents_models.dart';
import 'agent_editor.dart';
import 'agents_widgets.dart';

/// Open tasks due today or earlier (not subtasks), soonest first.
List<Entry> agentsDueTasks(Iterable<Entry> entries, String today) {
  String? due(Entry t) => t.startDate ?? (t.startAt != null ? toWall(t.startAt!).date : null);
  final out = [
    for (final e in entries)
      if (e.isTask && !e.isDone && !e.isDeleted && e.parentId == null && due(e) != null && due(e)!.compareTo(today) <= 0) e,
  ];
  out.sort((a, b) => (a.startAt?.toIso8601String() ?? '${a.startDate}T99').compareTo(b.startAt?.toIso8601String() ?? '${b.startDate}T99'));
  return out;
}

/// Agents: scheduled web monitors, the updates they write, and the morning approval loop (Today).
class AgentsScreen extends StatefulWidget {
  const AgentsScreen({super.key, required this.api, required this.planner, this.initialTab = 0});
  final ApiClient api;
  final PlannerEngine planner;

  /// 0 Today, 1 Updates, 2 Agents.
  final int initialTab;

  @override
  State<AgentsScreen> createState() => _AgentsScreenState();
}

class _AgentsScreenState extends State<AgentsScreen> with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 3, vsync: this, initialIndex: widget.initialTab.clamp(0, 2));
  List<AgentJob>? _jobs;
  List<AgentBrief>? _briefs;
  AgentDigest? _digest;
  String? _error;
  int _seq = 0;
  final Set<String> _seen = {};

  ApiClient get api => widget.api;

  @override
  void initState() {
    super.initState();
    _tabs.addListener(_markDigestSeen);
    _load();
  }

  @override
  void dispose() {
    _tabs.removeListener(_markDigestSeen);
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_seq;
    if (_error != null) setState(() => _error = null);
    try {
      final r = await Future.wait<Object>([api.agentJobs(), api.agentBriefs(), api.agentDigest(defaultAgentZone())]);
      if (!mounted || mine != _seq) return;
      setState(() {
        _jobs = r[0] as List<AgentJob>;
        _briefs = r[1] as List<AgentBrief>;
        _digest = r[2] as AgentDigest;
      });
      _markDigestSeen();
    } catch (e) {
      if (mounted && mine == _seq) setState(() => _error = agentError(e));
    }
  }

  /// Seeing the digest on the Today tab counts as reading it.
  void _markDigestSeen() {
    final d = _digest?.digest;
    if (_tabs.index != 0 || d == null || d.isRead || d.id.isEmpty || !_seen.add(d.id)) return;
    unawaited(api.agentDigestSeen(d.id).catchError((Object _) {}));
  }

  Future<void> _changed() async {
    await _load();
  }

  String _jobName(String id) => _jobs?.where((j) => j.id == id).firstOrNull?.name ?? 'Agent';

  Future<void> _newAgent() async {
    if (await openAgentEditor(context, api) && mounted) {
      _tabs.animateTo(2);
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final ready = _jobs != null && _briefs != null;
    final pending = [for (final b in _briefs ?? const <AgentBrief>[]) ...b.proposals.where((p) => p.isPending)];
    final unread = (_briefs ?? const <AgentBrief>[]).where((b) => !b.isRead).toList();
    Tab tab(String name, int n) => Tab(text: n > 0 ? '$name · $n' : name);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Agents'),
        actions: [IconButton(tooltip: 'Reload', icon: const Icon(Icons.refresh), onPressed: _load)],
        bottom: TabBar(controller: _tabs, tabs: [tab('Today', pending.length), tab('Updates', unread.length), tab('Agents', _jobs?.length ?? 0)]),
      ),
      floatingActionButton: ready ? FloatingActionButton.extended(heroTag: null, onPressed: _newAgent, icon: const Icon(Icons.add), label: const Text('New agent')) : null,
      body: !ready
          ? (_error == null ? const Center(child: CircularProgressIndicator()) : HqLoadError(message: _error!, onRetry: _load))
          : TabBarView(controller: _tabs, children: [
              _wrap(_today(pending, unread)),
              _wrap(_updates(unread)),
              _wrap(_agents()),
            ]),
    );
  }

  Widget _wrap(List<Widget> children) => RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.only(top: 8, bottom: 96),
          children: [
            if (_error != null) HqNote('$_error Showing what was loaded last.', error: true),
            ...children,
          ],
        ),
      );

  // ---------------------------------------------------------------- Today

  List<Widget> _today(List<AgentProposal> pending, List<AgentBrief> unread) {
    final c = Theme.of(context).colorScheme;
    final briefs = _briefs!;
    return [
      ListenableBuilder(
        listenable: widget.planner,
        builder: (context, _) {
          final today = todayLocal();
          final due = agentsDueTasks(widget.planner.entries, today);
          final events = widget.planner.occurrencesIn(today, today).where((o) => o.entry.isEvent).toList();
          String n(int v, String one) => '$v $one${v == 1 ? '' : 's'}';
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 0),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(color: c.primary.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(12)),
                      child: Icon(Icons.notifications_none, color: c.primary),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        const Text('Good morning', style: TextStyle(fontWeight: FontWeight.w600)),
                        const SizedBox(height: 2),
                        Text(digestLine(_digest, unread: unread.length, pending: pending.length)),
                        Text('${n(due.length, 'task')} due, ${n(events.length, 'event')} today', style: TextStyle(fontSize: 12, color: c.onSurfaceVariant)),
                        const SizedBox(height: 6),
                        Text(
                          'The digest is written every morning at 08:00 IST. Nothing goes on your calendar or task list until you approve it.',
                          style: TextStyle(fontSize: 12, color: c.onSurfaceVariant),
                        ),
                      ]),
                    ),
                  ]),
                ),
              ),
            ),
            HqHeader('Suggestions to approve (${pending.length})'),
            if (pending.isEmpty) const HqNote('No suggestions waiting.'),
            for (final p in pending)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: ProposalCard(
                  key: ValueKey('today-${p.id}'),
                  api: api,
                  planner: widget.planner,
                  proposal: p,
                  onChanged: _changed,
                  from: () {
                    final b = briefs.where((x) => x.id == p.briefId).firstOrNull;
                    return b == null ? null : 'From “${b.title}” · ${_jobName(b.jobId)}';
                  }(),
                ),
              ),
            Row(children: [
              Expanded(child: HqHeader('New updates (${unread.length})')),
              if (unread.isNotEmpty) Padding(padding: const EdgeInsets.only(right: 8, top: 8), child: TextButton(onPressed: () => _tabs.animateTo(1), child: const Text('Open all'))),
            ]),
            if (unread.isEmpty) HqNote(_jobs!.isEmpty ? 'No agents yet. Create one to watch the web for you.' : 'All caught up. Quiet days write nothing.'),
            for (final b in unread.take(5))
              ListTile(
                leading: Icon(Icons.circle, size: 10, color: c.primary),
                title: Text(b.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                subtitle: Text('${_jobName(b.jobId)} · ${agentWhen(b.createdAt)}', maxLines: 1, overflow: TextOverflow.ellipsis),
                onTap: () => _tabs.animateTo(1),
              ),
            HqHeader('Tasks due (${due.length})'),
            if (due.isEmpty) const HqNote('Nothing due.'),
            for (final t in due.take(20)) _taskRow(t, today),
            HqHeader("Today's events (${events.length})"),
            if (events.isEmpty) const HqNote('No events today.'),
            for (final o in events.take(20)) Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: OccurrenceTile(engine: widget.planner, o: o)),
          ]);
        },
      ),
    ];
  }

  Widget _taskRow(Entry t, String today) {
    final c = Theme.of(context).colorScheme;
    final overdue = (t.startDate ?? (t.startAt == null ? today : toWall(t.startAt!).date)).compareTo(today) < 0;
    return ListTile(
      dense: true,
      leading: IconButton(
        tooltip: 'Mark done',
        icon: Icon(Icons.radio_button_unchecked, color: hexColor(widget.planner.colorOf(t))),
        onPressed: () async {
          final messenger = ScaffoldMessenger.of(context);
          await widget.planner.toggleDone(t);
          agentSnack(messenger, 'Done: ${t.title}');
        },
      ),
      title: Text(t.title, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text(overdue ? '${dueLabel(t)} · overdue' : dueLabel(t), style: TextStyle(color: overdue ? c.error : null)),
      onTap: () => openEntryEditor(context, widget.planner, entry: t),
    );
  }

  // ---------------------------------------------------------------- Updates

  List<Widget> _updates(List<AgentBrief> unread) {
    final briefs = _briefs!;
    return [
      Row(children: [
        Expanded(child: HqHeader('Updates (${briefs.length})')),
        Padding(
          padding: const EdgeInsets.only(right: 8, top: 8),
          child: TextButton.icon(
            onPressed: unread.isEmpty
                ? null
                : () async {
                    final messenger = ScaffoldMessenger.of(context);
                    try {
                      await api.agentMarkAllRead();
                      await _load();
                    } catch (e) {
                      agentSnack(messenger, agentError(e));
                    }
                  },
            icon: const Icon(Icons.done_all, size: 18),
            label: const Text('Mark all read'),
          ),
        ),
      ]),
      if (briefs.isEmpty) const HqNote('No updates yet. Agents only write one when something really changed.'),
      for (final b in briefs) BriefCard(key: ValueKey('brief-${b.id}'), api: api, planner: widget.planner, brief: b, agentName: _jobName(b.jobId), onChanged: _changed),
    ];
  }

  // ---------------------------------------------------------------- Agents

  List<Widget> _agents() {
    final jobs = _jobs!;
    return [
      HqHeader('Agents (${jobs.length} of 20)'),
      if (jobs.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('An agent searches the web on a schedule and tells you only when something really changed: a new grant, a price change, a deadline.'),
                const SizedBox(height: 10),
                FilledButton.icon(onPressed: _newAgent, icon: const Icon(Icons.add), label: const Text('Create your first agent')),
              ]),
            ),
          ),
        ),
      for (final j in jobs) _JobCard(key: ValueKey('job-${j.id}-${j.version}'), api: api, job: j, onChanged: _changed),
    ];
  }
}

/// One agent: what it watches, when it runs, and what you can do with it.
class _JobCard extends StatefulWidget {
  const _JobCard({super.key, required this.api, required this.job, required this.onChanged});
  final ApiClient api;
  final AgentJob job;
  final Future<void> Function() onChanged;

  @override
  State<_JobCard> createState() => _JobCardState();
}

class _JobCardState extends State<_JobCard> {
  List<AgentRun>? _runs;
  String? _runsError;
  bool _busy = false;

  AgentJob get job => widget.job;

  Future<void> _act(Future<Object?> Function() fn, String done) async {
    if (_busy) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      await fn();
      agentSnack(messenger, done);
    } on ApiException catch (e) {
      agentSnack(messenger, e.status == 409 ? 'This agent changed somewhere else. The latest is shown.' : agentError(e));
    } catch (e) {
      agentSnack(messenger, agentError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    await widget.onChanged();
  }

  Future<void> _loadRuns() async {
    try {
      final r = await widget.api.agentRuns(job.id);
      if (mounted) setState(() => _runs = r);
    } catch (e) {
      if (mounted) setState(() => _runsError = agentError(e));
    }
  }

  Future<void> _edit() async {
    if (await openAgentEditor(context, widget.api, job: job)) await widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final small = TextStyle(fontSize: 12, color: c.onSurfaceVariant);
    final next = !job.isActive ? 'not running' : (job.runRequestedAt != null ? 'soon (asked to run now)' : agentWhen(job.nextRunAt));
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text(job.name.isEmpty ? 'Agent' : job.name, style: const TextStyle(fontWeight: FontWeight.w600))),
              if (!job.isActive) const PausedBadge(),
            ]),
            const SizedBox(height: 4),
            Text(job.queryPrompt, maxLines: 3, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 6),
            Text('${describeCron(job.scheduleCron)} · ${job.timezone}', style: small),
            Text('Last run ${agentWhen(job.lastRunAt)} · next $next', style: small),
            const SizedBox(height: 4),
            Wrap(spacing: 0, runSpacing: 0, children: [
              TextButton.icon(
                onPressed: _busy || !job.isActive || job.runRequestedAt != null ? null : () => _act(() => widget.api.agentRunNow(job.id), 'It will run within about 30 minutes'),
                icon: const Icon(Icons.play_arrow, size: 18),
                label: const Text('Run now'),
              ),
              TextButton.icon(
                onPressed: _busy ? null : () => _act(() => widget.api.agentUpdate(job.id, {'is_active': !job.isActive}), job.isActive ? 'Paused' : 'Resumed'),
                icon: Icon(job.isActive ? Icons.pause : Icons.play_circle_outline, size: 18),
                label: Text(job.isActive ? 'Pause' : 'Resume'),
              ),
              TextButton.icon(onPressed: _busy ? null : _edit, icon: const Icon(Icons.edit_outlined, size: 18), label: const Text('Edit')),
              TextButton.icon(
                onPressed: _busy
                    ? null
                    : () async {
                        if (await confirm(context, 'Reset memory?', 'Forget what this agent already knows? Its next run reports everything it finds again.', 'Reset')) {
                          await _act(() => widget.api.agentUpdate(job.id, {'reset_summary': true}), 'Memory cleared');
                        }
                      },
                icon: const Icon(Icons.restart_alt, size: 18),
                label: const Text('Reset memory'),
              ),
              TextButton.icon(
                onPressed: _busy
                    ? null
                    : () async {
                        if (await confirm(context, 'Delete this agent?', 'Delete “${job.name}” with its history, updates and pending suggestions? Tasks already added stay.', 'Delete')) {
                          await _act(() => widget.api.agentDelete(job.id), 'Agent deleted');
                        }
                      },
                style: TextButton.styleFrom(foregroundColor: c.error),
                icon: const Icon(Icons.delete_outline, size: 18),
                label: const Text('Delete'),
              ),
            ]),
            if (job.lastSummary != null)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                shape: const Border(),
                collapsedShape: const Border(),
                title: Text('What it knows so far', style: small),
                children: [Align(alignment: Alignment.centerLeft, child: Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(job.lastSummary!)))],
              ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              shape: const Border(),
              collapsedShape: const Border(),
              title: Text('Run history', style: small),
              onExpansionChanged: (open) {
                if (open) {
                  setState(() => _runsError = null);
                  _loadRuns();
                }
              },
              children: [
                if (_runsError != null)
                  Align(alignment: Alignment.centerLeft, child: Text(_runsError!, style: TextStyle(color: c.error)))
                else if (_runs == null)
                  const Padding(padding: EdgeInsets.all(8), child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)))
                else if (_runs!.isEmpty)
                  Align(alignment: Alignment.centerLeft, child: Padding(padding: const EdgeInsets.only(bottom: 8), child: Text('No runs yet.', style: small)))
                else
                  for (final r in _runs!) _runRow(r, small, c),
              ],
            ),
          ]),
        ),
      ),
    );
  }

  Widget _runRow(AgentRun r, TextStyle small, ColorScheme c) {
    final tone = switch (r.status) {
      'updated' => c.primary,
      'failed' => c.error,
      'running' => const Color(0xFFD97706),
      _ => c.onSurfaceVariant,
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text.rich(TextSpan(children: [
          TextSpan(text: '${agentWhen(r.startedAt)}  ', style: small),
          TextSpan(text: r.statusLabel, style: TextStyle(fontSize: 12, color: tone, fontWeight: FontWeight.w600)),
        ])),
        Text('${r.urlsChecked} pages checked, ${r.urlsNew} new', style: small),
        if (r.errorMessage != null) Text(r.errorMessage!, style: TextStyle(fontSize: 12, color: c.error)),
      ]),
    );
  }
}
