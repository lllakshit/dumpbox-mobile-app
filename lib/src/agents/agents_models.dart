/// Agents: scheduled web monitors (jobs), their runs, the updates they write (briefs) with suggested tasks and
/// events (proposals), the morning digest, and the /v1/agents calls. Same rules as the web app
/// (src/lib/client/agents.ts and src/lib/agents/cron.ts). Every field is read defensively: a value the server adds
/// later, or leaves out, never stops a screen from opening.
library;

import '../api.dart';
import '../planner/recurrence.dart';

String _str(Object? v) => v == null ? '' : '$v';
String? _opt(Object? v) => v is String && v.isNotEmpty ? v : null;
bool _bool(Object? v) => v == true;
int _int(Object? v) => v is num ? v.toInt() : (v is String ? int.tryParse(v) ?? 0 : 0);
Map<String, dynamic> _map(Object? v) => v is Map ? v.map((k, x) => MapEntry('$k', x)) : const {};
List<Map<String, dynamic>> _maps(Object? v) => v is List ? v.whereType<Map>().map(_map).toList() : const [];
List<String> _strings(Object? v) => v is List ? v.map((e) => '$e').toList() : const [];

/// An instant from the API, on this phone's clock.
DateTime? agentInstant(Object? v) => v is String && v.isNotEmpty ? DateTime.tryParse(v)?.toLocal() : null;

class AgentJob {
  const AgentJob({
    required this.id,
    required this.name,
    required this.queryPrompt,
    required this.scheduleCron,
    required this.timezone,
    required this.isActive,
    this.lastSummary,
    this.lastRunAt,
    this.nextRunAt,
    this.runRequestedAt,
    this.runningSince,
    this.version = 1,
    this.createdAt,
    this.updatedAt,
  });

  final String id;
  final String name;
  final String queryPrompt;
  final String scheduleCron;
  final String timezone;
  final bool isActive;

  /// What the agent already knows; sent with the next run so it reports only what changed.
  final String? lastSummary;
  final DateTime? lastRunAt;
  final DateTime? nextRunAt;

  /// Set by "Run now" until the runner picks it up.
  final DateTime? runRequestedAt;
  final DateTime? runningSince;
  final int version;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  factory AgentJob.fromJson(Map<String, dynamic> j) => AgentJob(
        id: _str(j['id']),
        name: _str(j['name']),
        queryPrompt: _str(j['query_prompt']),
        scheduleCron: _str(j['schedule_cron']),
        timezone: _opt(j['timezone']) ?? 'Asia/Kolkata',
        isActive: j['is_active'] != false,
        lastSummary: _opt(j['last_summary']),
        lastRunAt: agentInstant(j['last_run_at']),
        nextRunAt: agentInstant(j['next_run_at']),
        runRequestedAt: agentInstant(j['run_requested_at']),
        runningSince: agentInstant(j['running_since']),
        version: j['version'] == null ? 1 : _int(j['version']),
        createdAt: agentInstant(j['created_at']),
        updatedAt: agentInstant(j['updated_at']),
      );
}

class AgentRun {
  const AgentRun({
    required this.id,
    required this.jobId,
    required this.status,
    this.urlsChecked = 0,
    this.urlsNew = 0,
    this.deltaDetected = false,
    this.errorMessage,
    this.startedAt,
    this.finishedAt,
  });

  final String id;
  final String jobId;

  /// running | quiet | updated | failed (anything else is shown as it is)
  final String status;
  final int urlsChecked;
  final int urlsNew;
  final bool deltaDetected;
  final String? errorMessage;
  final DateTime? startedAt;
  final DateTime? finishedAt;

  String get statusLabel => switch (status) {
        'quiet' => 'Quiet: nothing new',
        'updated' => 'Update',
        'failed' => 'Failed',
        'running' => 'Running',
        '' => 'Unknown',
        _ => status[0].toUpperCase() + status.substring(1),
      };

  factory AgentRun.fromJson(Map<String, dynamic> j) => AgentRun(
        id: _str(j['id']),
        jobId: _str(j['job_id']),
        status: _str(j['status']),
        urlsChecked: _int(j['urls_checked']),
        urlsNew: _int(j['urls_new']),
        deltaDetected: _bool(j['delta_detected']),
        errorMessage: _opt(j['error_message']),
        startedAt: agentInstant(j['started_at']),
        finishedAt: agentInstant(j['finished_at']),
      );
}

/// A task or event an agent suggests. Nothing is added to the planner until it is approved.
class AgentProposal {
  const AgentProposal({
    required this.id,
    required this.briefId,
    required this.kind,
    required this.title,
    this.date,
    this.time,
    this.notes,
    required this.status,
    this.decidedAt,
    this.resultEntryId,
    this.createdAt,
  });

  final String id;
  final String briefId;

  /// task | event (anything else is treated as a task)
  final String kind;
  final String title;

  /// "YYYY-MM-DD"
  final String? date;

  /// "HH:MM"
  final String? time;
  final String? notes;

  /// pending | approved | dismissed
  final String status;
  final DateTime? decidedAt;
  final String? resultEntryId;
  final DateTime? createdAt;

  bool get isEvent => kind == 'event';
  bool get isPending => status == 'pending';

  static final _datePattern = RegExp(r'^\d{4}-\d{2}-\d{2}$');
  static final _timePattern = RegExp(r'^\d{2}:\d{2}$');

  factory AgentProposal.fromJson(Map<String, dynamic> j) {
    final p = _map(j['payload']);
    final date = _opt(p['date']);
    final time = _opt(p['time']);
    return AgentProposal(
      id: _str(j['id']),
      briefId: _str(j['brief_id']),
      kind: j['kind'] == 'event' ? 'event' : 'task',
      title: _str(j['title']),
      // Only well-formed values reach the date and time pickers.
      date: date != null && _datePattern.hasMatch(date) ? date : null,
      time: time != null && _timePattern.hasMatch(time) ? time : null,
      notes: _opt(p['notes']),
      status: _opt(j['status']) ?? 'pending',
      decidedAt: agentInstant(j['decided_at']),
      resultEntryId: _opt(j['result_entry_id']),
      createdAt: agentInstant(j['created_at']),
    );
  }
}

class AgentSource {
  const AgentSource(this.url, this.title);
  final String url;
  final String? title;
}

/// One update an agent wrote because something changed.
class AgentBrief {
  const AgentBrief({
    required this.id,
    required this.jobId,
    this.runId,
    required this.title,
    required this.summaryMd,
    this.sources = const [],
    required this.isRead,
    this.createdAt,
    this.proposals = const [],
  });

  final String id;
  final String jobId;
  final String? runId;
  final String title;
  final String summaryMd;
  final List<AgentSource> sources;
  final bool isRead;
  final DateTime? createdAt;
  final List<AgentProposal> proposals;

  factory AgentBrief.fromJson(Map<String, dynamic> j) => AgentBrief(
        id: _str(j['id']),
        jobId: _str(j['job_id']),
        runId: _opt(j['run_id']),
        title: _str(j['title']),
        summaryMd: _str(j['summary_md']),
        sources: [
          for (final s in _maps(j['sources']))
            if (_opt(s['url']) != null) AgentSource(s['url'] as String, _opt(s['title'])),
        ],
        isRead: _bool(j['is_read']),
        createdAt: agentInstant(j['created_at']),
        proposals: _maps(j['proposals']).map(AgentProposal.fromJson).toList(),
      );
}

class AgentDigestEntry {
  const AgentDigestEntry({required this.id, required this.digestDate, required this.headline, required this.isRead, this.briefIds = const [], this.proposalIds = const []});
  final String id;
  final String digestDate;
  final String headline;
  final bool isRead;
  final List<String> briefIds;
  final List<String> proposalIds;

  factory AgentDigestEntry.fromJson(Map<String, dynamic> j) => AgentDigestEntry(
        id: _str(j['id']),
        digestDate: _str(j['digest_date']),
        headline: _str(j['headline']),
        isRead: _bool(j['is_read']),
        briefIds: _strings(j['brief_ids']),
        proposalIds: _strings(j['proposal_ids']),
      );
}

class AgentDigest {
  const AgentDigest({required this.today, this.digest, this.unreadBriefs = 0, this.pendingProposals = 0});

  /// "YYYY-MM-DD" in the zone that was asked for.
  final String today;
  final AgentDigestEntry? digest;
  final int unreadBriefs;
  final int pendingProposals;

  /// Today's digest, when the morning one has been written.
  AgentDigestEntry? get current => digest != null && digest!.digestDate == today ? digest : null;

  factory AgentDigest.fromJson(Map<String, dynamic> j) {
    final d = j['digest'];
    return AgentDigest(
      today: _str(j['today']),
      digest: d is Map ? AgentDigestEntry.fromJson(_map(d)) : null,
      unreadBriefs: _int(j['unread_briefs']),
      pendingProposals: _int(j['pending_proposals']),
    );
  }
}

String _plural(int n, String one) => '$n $one${n == 1 ? '' : 's'}';

/// The digest card's line: today's headline, or what is waiting.
String digestLine(AgentDigest? d, {required int unread, required int pending}) {
  final today = d?.current;
  if (today != null && today.headline.trim().isNotEmpty) return today.headline.trim();
  if (unread == 0 && pending == 0) return 'Nothing new from your agents';
  return '${_plural(unread, 'new update')}, ${_plural(pending, 'suggestion')} to approve';
}

/// The zone new agents and approvals use: the phone's, unless it is not known (then India).
String defaultAgentZone() {
  final z = localZoneName;
  return z.isEmpty || z == 'UTC' ? 'Asia/Kolkata' : z;
}

// ---------------------------------------------------------------------------- approving

/// What POST /v1/agents/proposals/{id}/approve is sent. An empty title keeps the suggested one; a time needs a date.
Map<String, dynamic> approveBody(AgentProposal p, {required String kind, required String title, String? date, String? time, required String timeZone}) {
  final d = date == null || date.isEmpty ? null : date;
  final t = d == null || time == null || time.isEmpty ? null : time;
  return {
    'kind': kind == 'event' ? 'event' : 'task',
    'title': title.trim().isEmpty ? p.title : title.trim(),
    'date': d,
    'time': t,
    'time_zone': timeZone,
  };
}

// ---------------------------------------------------------------------------- schedules (five-field cron)

class CronPreset {
  const CronPreset(this.label, {this.days, this.everyHours});
  final String label;

  /// Day-of-week field of the timed presets ("*", "1-5", "1").
  final String? days;

  /// For "every N hours" (these ignore the time).
  final int? everyHours;

  bool get usesTime => days != null;

  String cron(String time) => days != null ? cronAt(time, days!) : '0 */${everyHours ?? 6} * * *';
}

/// The ready-made schedules; anything else is typed as a custom cron.
const cronPresets = <CronPreset>[
  CronPreset('Every day', days: '*'),
  CronPreset('Weekdays', days: '1-5'),
  CronPreset('Every Monday', days: '1'),
  CronPreset('Every 6 hours', everyHours: 6),
  CronPreset('Every 12 hours', everyHours: 12),
];

/// "07:30" + "1-5" → "30 7 * * 1-5". A missing or broken time reads as 07:00.
String cronAt(String time, String days) {
  final m = RegExp(r'^(\d{1,2}):(\d{1,2})$').firstMatch(time.trim());
  final h = m == null ? 7 : int.parse(m.group(1)!).clamp(0, 23);
  final min = m == null ? 0 : int.parse(m.group(2)!).clamp(0, 59);
  return '$min $h * * $days';
}

/// The time a "M H …" schedule runs at, as "HH:MM"; null when it is not one.
String? cronTime(String cron) {
  final m = RegExp(r'^(\d{1,2}) (\d{1,2}) ').firstMatch(cron.trim());
  if (m == null) return null;
  final min = int.parse(m.group(1)!);
  final h = int.parse(m.group(2)!);
  if (min > 59 || h > 23) return null;
  return '${h.toString().padLeft(2, '0')}:${min.toString().padLeft(2, '0')}';
}

/// Which preset [cron] is at [time], or -1 for a custom schedule.
int cronPresetIndex(String cron, String time) => cronPresets.indexWhere((p) => p.cron(time) == cron.trim());

/// A short description of common schedules. Falls back to the cron text.
String describeCron(String expr) {
  final e = expr.trim();
  final every = RegExp(r'^0 \*/(\d{1,2}) \* \* \*$').firstMatch(e);
  if (every != null) return 'Every ${every.group(1)} hours';
  final m = RegExp(r'^(\d{1,2}) (\d{1,2}) \* \* (\*|[0-7](?:[,-][0-7])*)$').firstMatch(e);
  if (m == null) return e;
  final time = '${m.group(2)!.padLeft(2, '0')}:${m.group(1)!.padLeft(2, '0')}';
  final days = m.group(3)!;
  if (days == '*') return 'Every day at $time';
  if (days == '1-5') return 'Weekdays at $time';
  const names = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  if (RegExp(r'^[0-7]$').hasMatch(days)) return 'Every ${names[int.parse(days)]} at $time';
  return '${days.split(',').map((d) => int.tryParse(d) != null && int.parse(d) < 8 ? names[int.parse(d)] : d).join(', ')} at $time';
}

/// A quick check before sending: five parts. The server checks the rest (at most once an hour, valid values) and its
/// message is shown as it is.
String? cronShapeProblem(String expr) {
  if (expr.trim().split(RegExp(r'\s+')).length != 5) return 'A schedule has 5 parts: minute hour day month weekday';
  return null;
}

// ---------------------------------------------------------------------------- summaries (text, never HTML)

/// One piece of a summary line: plain or bold.
class SummaryRun {
  const SummaryRun(this.text, {this.bold = false});
  final String text;
  final bool bold;
}

class SummaryLine {
  const SummaryLine(this.runs, {this.bullet = false, this.heading = false});
  final List<SummaryRun> runs;
  final bool bullet;
  final bool heading;

  String get text => runs.map((r) => r.text).join();
}

/// Agent replies are markdown-ish text: "- " bullets, "# " headings and **bold**. Everything else stays as typed.
List<SummaryLine> parseSummary(String md) {
  final out = <SummaryLine>[];
  final bold = RegExp(r'\*\*([^*]+)\*\*');
  for (final raw in md.split('\n')) {
    var l = raw.trim();
    if (l.isEmpty) continue;
    var bullet = false;
    var heading = false;
    final b = RegExp(r'^[-*•]\s+').firstMatch(l);
    if (b != null) {
      bullet = true;
      l = l.substring(b.end);
    } else {
      final h = RegExp(r'^#{1,4}\s+').firstMatch(l);
      if (h != null) {
        heading = true;
        l = l.substring(h.end);
      }
    }
    final runs = <SummaryRun>[];
    var at = 0;
    for (final m in bold.allMatches(l)) {
      if (m.start > at) runs.add(SummaryRun(l.substring(at, m.start)));
      runs.add(SummaryRun(m.group(1)!, bold: true));
      at = m.end;
    }
    if (at < l.length) runs.add(SummaryRun(l.substring(at)));
    out.add(SummaryLine(runs, bullet: bullet, heading: heading));
  }
  return out;
}

// ---------------------------------------------------------------------------- API

extension AgentsApi on ApiClient {
  Future<List<AgentJob>> agentJobs() async => _maps((await request('GET', '/v1/agents/jobs'))['jobs']).map(AgentJob.fromJson).toList();

  /// 400 with a message when the schedule is invalid, runs more than once an hour, or there are 20 agents already.
  Future<AgentJob> agentCreate({required String name, required String queryPrompt, required String scheduleCron, required String timezone}) async =>
      AgentJob.fromJson(_map((await request('POST', '/v1/agents/jobs', body: {
        'name': name,
        'query_prompt': queryPrompt,
        'schedule_cron': scheduleCron,
        'timezone': timezone,
      }))['job']));

  /// [patch]: any of name, query_prompt, schedule_cron, timezone, is_active, reset_summary. A 409 means [version]
  /// is stale.
  Future<AgentJob> agentUpdate(String id, Map<String, dynamic> patch, {int? version}) async =>
      AgentJob.fromJson(_map((await request('PATCH', '/v1/agents/jobs/$id', body: {...patch, 'version': ?version}))['job']));

  Future<void> agentDelete(String id) => request('DELETE', '/v1/agents/jobs/$id');

  /// Runs within about 30 minutes. 400 when paused.
  Future<AgentJob> agentRunNow(String id) async => AgentJob.fromJson(_map((await request('POST', '/v1/agents/jobs/$id/run'))['job']));

  Future<List<AgentRun>> agentRuns(String id) async => _maps((await request('GET', '/v1/agents/jobs/$id/runs'))['runs']).map(AgentRun.fromJson).toList();

  Future<List<AgentBrief>> agentBriefs({bool unread = false}) async =>
      _maps((await request('GET', '/v1/agents/briefs${unread ? '?unread=1' : ''}'))['briefs']).map(AgentBrief.fromJson).toList();

  Future<void> agentMarkBrief(String id, bool isRead) => request('PATCH', '/v1/agents/briefs/$id', body: {'is_read': isRead});

  /// How many were marked.
  Future<int> agentMarkAllRead() async => _int((await request('PATCH', '/v1/agents/briefs', body: {'is_read': true}))['updated']);

  Future<void> agentDeleteBrief(String id) => request('DELETE', '/v1/agents/briefs/$id');

  /// [body] from [approveBody]. Approving twice is safe; [created] is false the second time.
  Future<({AgentProposal proposal, String? entryId, bool created})> agentApprove(String id, Map<String, dynamic> body) async {
    final d = await request('POST', '/v1/agents/proposals/$id/approve', body: body);
    return (proposal: AgentProposal.fromJson(_map(d['proposal'])), entryId: _opt(_map(d['entry'])['id']), created: d['created'] != false);
  }

  /// 409 when it was approved already.
  Future<AgentProposal> agentDismiss(String id) async => AgentProposal.fromJson(_map((await request('POST', '/v1/agents/proposals/$id/dismiss'))['proposal']));

  Future<AgentDigest> agentDigest(String tz) async => AgentDigest.fromJson(await request('GET', '/v1/agents/digest?${Uri(queryParameters: {'tz': tz}).query}'));

  Future<void> agentDigestSeen(String id) => request('POST', '/v1/agents/digest', body: {'id': id});
}

/// The API's message, or a plain one when offline.
String agentError(Object e, {String offline = 'Agents need a connection.'}) =>
    e is ApiException ? (e.isOffline ? offline : e.message) : 'Something went wrong';
