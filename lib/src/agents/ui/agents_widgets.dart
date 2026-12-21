import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../api.dart';
import '../../hq/hq_models.dart' show isHttpLink;
import '../../hq/ui/hq_widgets.dart' show HqChip, openHttpLink;
import '../../planner/planner_engine.dart';
import '../../planner/recurrence.dart';
import '../../planner/ui/planner_widgets.dart' show confirm, fmtTime;
import '../agents_models.dart';

/// "21 Dec, 9:30 AM" (with the year when it is not this one); "—" when there is none.
String agentWhen(DateTime? d) {
  if (d == null) return '—';
  final l = d.toLocal();
  return DateFormat(l.year == DateTime.now().year ? 'd MMM, h:mm a' : 'd MMM yyyy, h:mm a').format(l);
}

String agentDay(String date) {
  final d = DateTime.tryParse(date);
  return d == null ? date : DateFormat('EEE d MMM yyyy').format(d);
}

void agentSnack(ScaffoldMessengerState messenger, String text) => messenger.showSnackBar(SnackBar(content: Text(text)));

/// An agent's summary as text: bullets, headings and bold. Never HTML, and links are not made clickable here (the
/// source chips below open them).
class AgentSummary extends StatelessWidget {
  const AgentSummary(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final base = TextStyle(color: c.onSurface.withValues(alpha: 0.85), height: 1.35);
    final lines = parseSummary(text);
    if (lines.isEmpty) return const SizedBox.shrink();
    Widget rich(SummaryLine l, {bool heading = false}) => Text.rich(
          TextSpan(children: [
            for (final r in l.runs) TextSpan(text: r.text, style: r.bold || heading ? const TextStyle(fontWeight: FontWeight.w600) : null),
          ]),
          style: base,
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (final l in lines)
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: l.bullet
              ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Padding(padding: const EdgeInsets.only(right: 8), child: Text('•', style: base.copyWith(color: c.onSurfaceVariant))),
                  Expanded(child: rich(l)),
                ])
              : rich(l, heading: l.heading),
        ),
    ]);
  }
}

/// One suggested task or event. The person can fix the type, title, date and time; nothing is added before Approve.
class ProposalCard extends StatefulWidget {
  const ProposalCard({super.key, required this.api, required this.planner, required this.proposal, required this.onChanged, this.from});
  final ApiClient api;
  final PlannerEngine planner;
  final AgentProposal proposal;

  /// Called after approve or dismiss (reload).
  final VoidCallback onChanged;

  /// "From “…” · agent name", when shown away from its update.
  final String? from;

  @override
  State<ProposalCard> createState() => _ProposalCardState();
}

class _ProposalCardState extends State<ProposalCard> {
  late String _kind = widget.proposal.kind;
  late final _title = TextEditingController(text: widget.proposal.title);
  late String? _date = widget.proposal.date;
  late String? _time = widget.proposal.time;
  bool _busy = false;
  String? _error;

  AgentProposal get p => widget.proposal;

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final initial = _date == null ? now : (DateTime.tryParse(_date!) ?? now);
    final d = await showDatePicker(context: context, initialDate: initial, firstDate: DateTime(now.year - 5), lastDate: DateTime(now.year + 10));
    if (d != null && mounted) {
      setState(() {
        _date = makeDate(d.year, d.month, d.day);
        _error = null;
      });
    }
  }

  Future<void> _pickTime() async {
    final m = _time == null ? 9 * 60 : minutesOf(_time!);
    final t = await showTimePicker(context: context, initialTime: TimeOfDay(hour: m ~/ 60, minute: m % 60));
    if (t != null && mounted) setState(() => _time = timeFromMinutes(t.hour * 60 + t.minute));
  }

  Future<void> _decide(bool approve) async {
    if (_busy) return;
    if (approve && _kind == 'event' && _date == null) {
      setState(() => _error = 'Pick a date for this event');
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (approve) {
        await widget.api.agentApprove(p.id, approveBody(p, kind: _kind, title: _title.text, date: _date, time: _time, timeZone: defaultAgentZone()));
        // Bring the new entry onto this phone, through the planner's own sync.
        await widget.planner.sync();
        agentSnack(messenger, _kind == 'event' ? 'Added to your calendar' : 'Added to your tasks');
      } else {
        await widget.api.agentDismiss(p.id);
        agentSnack(messenger, 'Dismissed');
      }
      widget.onChanged();
    } catch (e) {
      if (mounted) setState(() => _error = agentError(e, offline: 'Approving needs a connection.'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    if (!p.isPending) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Text('${p.status == 'approved' ? '✓ Added' : (p.status == 'dismissed' ? 'Dismissed' : optionText(p.status))}: ${p.title}',
            style: TextStyle(fontSize: 12, color: c.onSurfaceVariant)),
      );
    }
    final small = TextStyle(fontSize: 12, color: c.onSurfaceVariant);
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: c.surfaceContainerLowest, borderRadius: BorderRadius.circular(14), border: Border.all(color: c.outlineVariant)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (widget.from != null) Padding(padding: const EdgeInsets.only(bottom: 6), child: Text(widget.from!, style: small, maxLines: 2, overflow: TextOverflow.ellipsis)),
        Align(
          alignment: Alignment.centerLeft,
          child: SegmentedButton<String>(
            showSelectedIcon: false,
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
            segments: const [
              ButtonSegment(value: 'task', label: Text('Task'), icon: Icon(Icons.check_circle_outline, size: 18)),
              ButtonSegment(value: 'event', label: Text('Event'), icon: Icon(Icons.event, size: 18)),
            ],
            selected: {_kind},
            onSelectionChanged: _busy ? null : (s) => setState(() => _kind = s.first),
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _title,
          enabled: !_busy,
          maxLength: 300,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(labelText: 'Title', isDense: true, counterText: ''),
        ),
        const SizedBox(height: 4),
        Wrap(spacing: 6, runSpacing: 0, crossAxisAlignment: WrapCrossAlignment.center, children: [
          ActionChip(
            avatar: const Icon(Icons.calendar_today, size: 16),
            label: Text(_date == null ? 'Add date' : agentDay(_date!)),
            onPressed: _busy ? null : _pickDate,
          ),
          if (_date != null)
            ActionChip(
              avatar: const Icon(Icons.schedule, size: 16),
              label: Text(_time == null ? 'Add time' : fmtTime(_time!)),
              onPressed: _busy ? null : _pickTime,
            ),
          if (_time != null) IconButton(tooltip: 'Clear time', visualDensity: VisualDensity.compact, icon: const Icon(Icons.close, size: 18), onPressed: _busy ? null : () => setState(() => _time = null)),
          if (_date != null && _time == null)
            IconButton(
              tooltip: 'Clear date',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.close, size: 18),
              onPressed: _busy ? null : () => setState(() => _date = null),
            ),
        ]),
        if (p.notes != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text(p.notes!, style: small)),
        if (_error != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(_error!, style: TextStyle(color: c.error))),
        const SizedBox(height: 6),
        // Side by side when they fit, stacked on a narrow screen or with large text.
        OverflowBar(alignment: MainAxisAlignment.end, overflowAlignment: OverflowBarAlignment.end, spacing: 8, overflowSpacing: 4, children: [
          TextButton(onPressed: _busy ? null : () => _decide(false), child: const Text('Dismiss')),
          FilledButton.icon(
            onPressed: _busy ? null : () => _decide(true),
            icon: _busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.check, size: 18),
            label: const Text('Approve'),
          ),
        ]),
      ]),
    );
  }
}

String optionText(String v) => v.isEmpty ? '' : v[0].toUpperCase() + v.substring(1).replaceAll('_', ' ');

/// One update: what changed, where it was read, and what it suggests.
class BriefCard extends StatelessWidget {
  const BriefCard({super.key, required this.api, required this.planner, required this.brief, required this.agentName, required this.onChanged});
  final ApiClient api;
  final PlannerEngine planner;
  final AgentBrief brief;
  final String agentName;
  final VoidCallback onChanged;

  Future<void> _toggleRead(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await api.agentMarkBrief(brief.id, !brief.isRead);
      onChanged();
    } catch (e) {
      agentSnack(messenger, agentError(e));
    }
  }

  Future<void> _delete(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final ok = await confirm(context, 'Delete this update?', '“${brief.title}” and its pending suggestions go. Tasks already added stay.', 'Delete');
    if (!ok) return;
    try {
      await api.agentDeleteBrief(brief.id);
      agentSnack(messenger, 'Update deleted');
      onChanged();
    } catch (e) {
      agentSnack(messenger, agentError(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final sources = brief.sources.where((s) => isHttpLink(s.url)).toList();
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      child: Card(
        shape: brief.isRead ? null : RoundedRectangleBorder(borderRadius: BorderRadius.circular(18), side: BorderSide(color: c.primary.withValues(alpha: 0.5))),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 4, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (!brief.isRead)
                Padding(
                  padding: const EdgeInsets.only(top: 14, right: 8),
                  child: Semantics(label: 'Unread', child: Container(width: 8, height: 8, decoration: BoxDecoration(color: c.primary, shape: BoxShape.circle))),
                ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(brief.title.isEmpty ? 'Update' : brief.title, style: const TextStyle(fontWeight: FontWeight.w600)),
                    Text('$agentName · ${agentWhen(brief.createdAt)}', style: TextStyle(fontSize: 12, color: c.onSurfaceVariant)),
                  ]),
                ),
              ),
              IconButton(
                tooltip: brief.isRead ? 'Mark unread' : 'Mark read',
                icon: Icon(brief.isRead ? Icons.mark_email_unread_outlined : Icons.mark_email_read_outlined),
                onPressed: () => _toggleRead(context),
              ),
              IconButton(tooltip: 'Delete update', icon: const Icon(Icons.delete_outline), onPressed: () => _delete(context)),
            ]),
            Padding(
              padding: const EdgeInsets.only(right: 10, top: 6),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                AgentSummary(brief.summaryMd),
                if (sources.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Wrap(spacing: 6, runSpacing: 6, children: [
                      for (final s in sources)
                        ActionChip(
                          avatar: const Icon(Icons.open_in_new, size: 14),
                          label: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 220),
                            child: Text(s.title ?? Uri.parse(s.url.trim()).host, maxLines: 1, overflow: TextOverflow.ellipsis),
                          ),
                          tooltip: s.url,
                          onPressed: () => openHttpLink(context, s.url),
                        ),
                    ]),
                  ),
                if (brief.proposals.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text('SUGGESTIONS', style: TextStyle(fontSize: 11, letterSpacing: 0.8, fontWeight: FontWeight.w600, color: c.onSurfaceVariant)),
                  for (final p in brief.proposals) ProposalCard(key: ValueKey('proposal-${p.id}'), api: api, planner: planner, proposal: p, onChanged: onChanged),
                ],
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

/// The small "Paused" badge.
class PausedBadge extends StatelessWidget {
  const PausedBadge({super.key});
  @override
  Widget build(BuildContext context) => const HqChip('Paused', value: 'paused');
}
