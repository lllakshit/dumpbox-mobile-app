import 'package:flutter/material.dart';

import '../../ui/image_viewer.dart';
import '../hq_models.dart';
import 'hq_documents.dart';
import 'hq_editor.dart';
import 'hq_extras.dart';
import 'hq_list.dart';
import 'hq_tasks.dart';
import 'hq_widgets.dart';

const _sections = ['Overview', 'Projects', 'Tasks', 'Customers', 'Opportunities', 'Experiments', 'Documents', 'Decisions', 'Roadmap', 'Metrics', 'Money'];

/// One startup and everything in it.
class HqStartupScreen extends StatefulWidget {
  const HqStartupScreen({super.key, required this.env, required this.startup});
  final HqEnv env;
  final HqRecord startup;

  @override
  State<HqStartupScreen> createState() => _HqStartupScreenState();
}

class _HqStartupScreenState extends State<HqStartupScreen> {
  late HqRecord _startup = widget.startup;

  @override
  Widget build(BuildContext context) {
    final env = widget.env;
    final parent = {'startup_id': _startup.id};
    Widget list(String resource) => HqRecordList(env: env, resource: resource, parent: parent);
    return DefaultTabController(
      length: _sections.length,
      child: Scaffold(
        appBar: AppBar(
          title: Text(_startup.text('name')),
          bottom: TabBar(isScrollable: true, tabAlignment: TabAlignment.start, tabs: [for (final s in _sections) Tab(text: s)]),
        ),
        body: TabBarView(children: [
          _OverviewSection(env: env, startup: _startup, onChanged: (s) => setState(() => _startup = s)),
          list('projects'),
          HqTasks(env: env, startup: _startup),
          list('customers'),
          list('opportunities'),
          list('experiments'),
          HqDocuments(env: env, startupId: _startup.id),
          list('decisions'),
          list('milestones'),
          list('metrics'),
          HqRecordList(env: env, resource: 'finance', parent: parent, addLabel: 'New money record', emptyText: 'No money recorded yet.'),
        ]),
      ),
    );
  }
}

/// The startup's own fields, plus its history and your comments.
class _OverviewSection extends StatefulWidget {
  const _OverviewSection({required this.env, required this.startup, required this.onChanged});
  final HqEnv env;
  final HqRecord startup;
  final ValueChanged<HqRecord> onChanged;

  @override
  State<_OverviewSection> createState() => _OverviewSectionState();
}

class _OverviewSectionState extends State<_OverviewSection> with AutomaticKeepAliveClientMixin {
  final _comments = GlobalKey<HqCommentsState>();
  String? _error;

  HqEnv get env => widget.env;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_error != null) setState(() => _error = null);
    try {
      final fresh = await env.api.hqRecord('startups', widget.startup.id);
      if (!mounted) return;
      widget.onChanged(fresh);
      await _comments.currentState?.reload();
    } catch (e) {
      if (mounted) setState(() => _error = hqError(e));
    }
  }

  Future<void> _edit() async {
    final nav = Navigator.of(context);
    final r = await openHqEditor(context, env, resource: 'startups', record: widget.startup);
    if (!mounted) return;
    if (r != null && r.deleted) {
      nav.pop();
    } else {
      if (r != null) widget.onChanged(r.record);
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final c = Theme.of(context).colorScheme;
    final s = widget.startup;
    final resource = env.schema.of('startups');
    final logoId = s.text('logo_item_id');
    final logo = logoId.isEmpty ? null : env.sync.byId(logoId)?.files.where((f) => f.isImage).firstOrNull;
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          if (_error != null) HqNote(_error!, error: true),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (logo != null) ...[
                ClipRRect(borderRadius: BorderRadius.circular(12), child: SizedBox(width: 56, height: 56, child: FileImageView(file: logo, fit: BoxFit.contain))),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(s.text('name'), style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 6),
                  Wrap(spacing: 6, runSpacing: 4, children: [
                    for (final key in const ['stage', 'status', 'priority'])
                      if (s.text(key).isNotEmpty)
                        HqChip(
                          key == 'priority' ? '${optionLabel(resource.field(key)?.options ?? const [], s[key])} priority' : optionLabel(resource.field(key)?.options ?? const [], s[key]),
                          value: s.text(key),
                        ),
                  ]),
                  if (s['open_tasks'] != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      '${s.number('open_tasks')} open tasks · ${s.number('done_tasks')} done · ${s.number('open_projects')} open projects',
                      style: TextStyle(fontSize: 12, color: c.onSurfaceVariant),
                    ),
                  ],
                ]),
              ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Align(alignment: Alignment.centerLeft, child: OutlinedButton.icon(onPressed: _edit, icon: const Icon(Icons.edit_outlined), label: const Text('Edit startup'))),
          ),
          HqFieldList(resource: resource, record: s, skip: const {'name', 'stage', 'status', 'priority'}),
          const HqHeader('Comments & history'),
          HqComments(key: _comments, env: env, startupId: s.id),
        ],
      ),
    );
  }
}
