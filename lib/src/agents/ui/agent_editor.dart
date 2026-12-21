import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../api.dart';
import '../../planner/recurrence.dart';
import '../../planner/ui/planner_widgets.dart' show fmtTime;
import '../agents_models.dart';

/// Opens the editor for a new agent ([job] null) or an existing one. True when something was saved.
Future<bool> openAgentEditor(BuildContext context, ApiClient api, {AgentJob? job}) async =>
    await Navigator.of(context).push<bool>(MaterialPageRoute(fullscreenDialog: job == null, builder: (_) => AgentEditor(api: api, job: job))) ?? false;

const agentPrivacyNote =
    'Only this instruction and public web pages are sent to the AI. Your notes, tasks, calendar, email and other data never are. '
    'E-mail addresses and phone or ID numbers typed here are removed before sending.';

class AgentEditor extends StatefulWidget {
  const AgentEditor({super.key, required this.api, this.job});
  final ApiClient api;
  final AgentJob? job;

  @override
  State<AgentEditor> createState() => _AgentEditorState();
}

class _AgentEditorState extends State<AgentEditor> {
  final _name = TextEditingController();
  final _prompt = TextEditingController();
  final _cron = TextEditingController();
  final _zone = TextEditingController();
  late AgentJob? _job = widget.job;
  String _time = '07:00';

  /// Index into [cronPresets], or -1 for a typed cron.
  int _preset = 0;
  bool _saving = false;
  String? _error;

  bool get _isNew => _job == null;

  @override
  void initState() {
    super.initState();
    _loadFrom(_job);
    _cron.addListener(_rebuild);
    _zone.addListener(_rebuild);
  }

  void _rebuild() => setState(() {});

  void _loadFrom(AgentJob? j) {
    _name.text = j?.name ?? '';
    _prompt.text = j?.queryPrompt ?? '';
    final cron = j?.scheduleCron ?? '0 7 * * *';
    _cron.text = cron;
    _zone.text = j?.timezone ?? defaultAgentZone();
    _time = cronTime(cron) ?? '07:00';
    _preset = cronPresetIndex(cron, _time);
  }

  @override
  void dispose() {
    _name.dispose();
    _prompt.dispose();
    _cron.dispose();
    _zone.dispose();
    super.dispose();
  }

  void _choosePreset(int i) {
    setState(() {
      _preset = i;
      if (i >= 0) _cron.text = cronPresets[i].cron(_time);
    });
  }

  Future<void> _pickTime() async {
    final m = minutesOf(_time);
    final t = await showTimePicker(context: context, initialTime: TimeOfDay(hour: m ~/ 60, minute: m % 60));
    if (t == null || !mounted) return;
    setState(() {
      _time = timeFromMinutes(t.hour * 60 + t.minute);
      if (_preset >= 0) _cron.text = cronPresets[_preset].cron(_time);
    });
  }

  String? _check() {
    if (_name.text.trim().isEmpty || _prompt.text.trim().length < 3) return 'Give the agent a name and an instruction';
    if (_zone.text.trim().isEmpty) return 'Add a time zone, e.g. Asia/Kolkata';
    return cronShapeProblem(_cron.text);
  }

  Future<void> _save() async {
    if (_saving) return;
    final problem = _check();
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() {
      _saving = true;
      _error = null;
    });
    final fields = {
      'name': _name.text.trim(),
      'query_prompt': _prompt.text.trim(),
      'schedule_cron': _cron.text.trim(),
      'timezone': _zone.text.trim(),
    };
    try {
      if (_isNew) {
        await widget.api.agentCreate(name: fields['name']!, queryPrompt: fields['query_prompt']!, scheduleCron: fields['schedule_cron']!, timezone: fields['timezone']!);
        messenger.showSnackBar(const SnackBar(content: Text('Agent created. It runs at its next scheduled time.')));
      } else {
        await widget.api.agentUpdate(_job!.id, fields, version: _job!.version);
        messenger.showSnackBar(const SnackBar(content: Text('Agent saved')));
      }
      nav.pop(true);
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.status == 409 && !_isNew) {
        await _reloadAfterClash(e);
      } else {
        setState(() => _error = agentError(e, offline: 'Saving needs a connection.'));
      }
    } catch (e) {
      if (mounted) setState(() => _error = agentError(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Changed on the web or another phone since this opened: show the latest, overwrite nothing unseen.
  Future<void> _reloadAfterClash(ApiException e) async {
    try {
      final jobs = await widget.api.agentJobs();
      if (!mounted) return;
      final fresh = jobs.where((j) => j.id == _job!.id).firstOrNull;
      if (fresh == null) {
        setState(() => _error = 'This agent was deleted somewhere else.');
        return;
      }
      setState(() {
        _job = fresh;
        _loadFrom(fresh);
        _error = 'This agent changed somewhere else. The latest is shown; make your change again.';
      });
    } catch (_) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final timed = _preset >= 0 && cronPresets[_preset].usesTime;
    final cron = _cron.text.trim();
    final shape = cronShapeProblem(cron);
    final about = shape ?? '${describeCron(cron)} (${_zone.text.trim()}). Runs start within about 30 minutes of that time.';
    return Scaffold(
      appBar: AppBar(
        title: Text(_isNew ? 'New agent' : 'Edit agent'),
        actions: [TextButton(onPressed: _saving ? null : _save, child: Text(_saving ? 'Saving…' : (_isNew ? 'Create' : 'Save')))],
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (_error != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(_error!, style: TextStyle(color: c.error))),
            TextField(
              key: const ValueKey('agent-name'),
              controller: _name,
              maxLength: 120,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Name', hintText: 'Startup grants', counterText: ''),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('agent-prompt'),
              controller: _prompt,
              maxLength: 2000,
              maxLengthEnforcement: MaxLengthEnforcement.enforced,
              minLines: 3,
              maxLines: 8,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'What should it watch?',
                hintText: 'New government grants for early-stage startups in India, with deadlines',
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: c.surfaceContainerHighest, borderRadius: BorderRadius.circular(14)),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(Icons.lock_outline, size: 18, color: c.onSurfaceVariant),
                const SizedBox(width: 8),
                Expanded(child: Text(agentPrivacyNote, style: TextStyle(fontSize: 12, color: c.onSurfaceVariant))),
              ]),
            ),
            const SizedBox(height: 16),
            Text('How often', style: TextStyle(fontSize: 12, color: c.onSurfaceVariant)),
            const SizedBox(height: 6),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (var i = 0; i < cronPresets.length; i++)
                ChoiceChip(label: Text(cronPresets[i].label), selected: _preset == i, onSelected: _saving ? null : (_) => _choosePreset(i)),
              ChoiceChip(label: const Text('Custom (cron)'), selected: _preset < 0, onSelected: _saving ? null : (_) => _choosePreset(-1)),
            ]),
            const SizedBox(height: 8),
            if (_preset < 0)
              TextField(
                key: const ValueKey('agent-cron'),
                controller: _cron,
                maxLength: 100,
                autocorrect: false,
                style: const TextStyle(fontFamily: 'monospace'),
                decoration: const InputDecoration(labelText: 'Cron (min hour day month weekday)', hintText: '0 7 * * 1-5', counterText: ''),
              )
            else if (timed)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.schedule),
                title: const Text('At'),
                trailing: Text(fmtTime(_time), style: const TextStyle(fontWeight: FontWeight.w600)),
                onTap: _saving ? null : _pickTime,
              ),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('agent-zone'),
              controller: _zone,
              maxLength: 64,
              autocorrect: false,
              decoration: const InputDecoration(labelText: 'Time zone', hintText: 'Asia/Kolkata', counterText: ''),
            ),
            const SizedBox(height: 8),
            Text(about, style: TextStyle(fontSize: 12, color: shape == null ? c.onSurfaceVariant : c.error)),
            const SizedBox(height: 20),
            FilledButton(onPressed: _saving ? null : _save, child: Text(_isNew ? 'Create agent' : 'Save')),
          ]),
        ),
      ),
    );
  }
}
