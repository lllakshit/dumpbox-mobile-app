import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';

import '../api.dart';

/// One tab of the job-search sheet, as GET /v1/tracker/schema describes it (the server owns the column list).
class TrackerTab {
  const TrackerTab({
    required this.key,
    required this.name,
    required this.short,
    required this.prefix,
    required this.idHeader,
    required this.headers,
    required this.dropdowns,
    required this.dates,
    required this.long,
    required this.title,
    required this.subtitle,
    required this.url,
    required this.status,
    required this.followUp,
    required this.firstStatus,
  });

  final String key;
  final String name;
  final String short;
  final String prefix;
  final String idHeader;
  final List<String> headers;
  final Map<String, List<String>> dropdowns;
  final List<String> dates;
  final List<String> long;
  final String title;
  final String subtitle;
  final String? url;
  final String status;
  final String followUp;
  final String firstStatus;

  List<String> get statuses => dropdowns[status] ?? const [];

  /// Fields in the order the editor shows them: name, role, status, follow-up, then the sheet's order.
  List<String> get editOrder {
    final first = [title, subtitle, status, followUp];
    return [...first, ...headers.where((h) => !first.contains(h))];
  }

  factory TrackerTab.fromJson(Map<String, dynamic> j) {
    List<String> strings(Object? v) => ((v as List?) ?? const []).map((e) => '$e').toList();
    return TrackerTab(
      key: j['key'] as String,
      name: j['name'] as String,
      short: j['short'] as String? ?? j['name'] as String,
      prefix: j['prefix'] as String,
      idHeader: j['idHeader'] as String,
      headers: strings(j['headers']),
      dropdowns: ((j['dropdowns'] as Map?) ?? const {}).map((k, v) => MapEntry('$k', strings(v))),
      dates: strings(j['dates']),
      long: strings(j['long']),
      title: j['title'] as String,
      subtitle: j['subtitle'] as String,
      url: j['url'] as String?,
      status: j['status'] as String,
      followUp: j['followUp'] as String,
      firstStatus: j['firstStatus'] as String,
    );
  }
}

class TrackerSchema {
  const TrackerSchema({required this.tabs, required this.closed});
  final List<TrackerTab> tabs;
  final Set<String> closed;

  TrackerTab? tab(String key) {
    for (final t in tabs) {
      if (t.key == key) return t;
    }
    return null;
  }

  factory TrackerSchema.fromJson(Map<String, dynamic> j) => TrackerSchema(
        tabs: ((j['tabs'] as List?) ?? const []).map((t) => TrackerTab.fromJson(t as Map<String, dynamic>)).toList(),
        closed: ((j['closed_statuses'] as List?) ?? const []).map((e) => '$e').toSet(),
      );
}

/// One row of one tab. [data] holds the sheet's cells by header, dates as DD-MMM-YYYY.
class TrackerRow {
  const TrackerRow({
    required this.id,
    required this.tab,
    required this.recordId,
    required this.data,
    required this.company,
    required this.role,
    required this.status,
    required this.followUpOn,
    required this.version,
    required this.pendingSheet,
  });

  final String id;
  final String tab;
  final String recordId;
  final Map<String, String> data;
  final String company;
  final String role;
  final String status;

  /// YYYY-MM-DD or null.
  final String? followUpOn;
  final int version;

  /// Changed in DumpBox and not written to the sheet yet.
  final bool pendingSheet;

  factory TrackerRow.fromJson(Map<String, dynamic> j) => TrackerRow(
        id: j['id'] as String,
        tab: j['tab'] as String,
        recordId: j['record_id'] as String,
        data: ((j['data'] as Map?) ?? const {}).map((k, v) => MapEntry('$k', v == null ? '' : '$v')),
        company: j['company'] as String? ?? '',
        role: j['role'] as String? ?? '',
        status: j['status'] as String? ?? '',
        followUpOn: j['follow_up_on'] as String?,
        version: (j['version'] as num?)?.toInt() ?? 1,
        pendingSheet: j['pending_sheet'] as bool? ?? false,
      );
}

class TabSummary {
  const TabSummary({required this.tab, required this.total, required this.due, required this.overdue, required this.byStatus});
  final String tab;
  final int total;
  final int due;
  final int overdue;
  final Map<String, int> byStatus;

  factory TabSummary.fromJson(Map<String, dynamic> j) => TabSummary(
        tab: j['tab'] as String,
        total: (j['total'] as num?)?.toInt() ?? 0,
        due: (j['due'] as num?)?.toInt() ?? 0,
        overdue: (j['overdue'] as num?)?.toInt() ?? 0,
        byStatus: ((j['by_status'] as Map?) ?? const {}).map((k, v) => MapEntry('$k', (v as num).toInt())),
      );
}

class TrackerSummary {
  const TrackerSummary({required this.tabs, required this.connected, required this.lastPushAt, required this.lastPullAt});
  final List<TabSummary> tabs;
  final bool connected;
  final DateTime? lastPushAt;
  final DateTime? lastPullAt;

  int get due => tabs.fold(0, (s, t) => s + t.due);
  int get total => tabs.fold(0, (s, t) => s + t.total);
  TabSummary? of(String tab) {
    for (final t in tabs) {
      if (t.tab == tab) return t;
    }
    return null;
  }

  factory TrackerSummary.fromJson(Map<String, dynamic> j) {
    final sheet = (j['sheet'] as Map?) ?? const {};
    DateTime? at(Object? v) => v is String ? DateTime.tryParse(v)?.toLocal() : null;
    return TrackerSummary(
      tabs: ((j['tabs'] as List?) ?? const []).map((t) => TabSummary.fromJson(t as Map<String, dynamic>)).toList(),
      connected: sheet['connected'] as bool? ?? false,
      lastPushAt: at(sheet['last_push_at']),
      lastPullAt: at(sheet['last_pull_at']),
    );
  }
}

/// Today on this phone, YYYY-MM-DD: follow-ups are due by the person's own calendar.
String trackerToday([DateTime? now]) => DateFormat('yyyy-MM-dd').format(now ?? DateTime.now());

final _sheetDate = DateFormat('dd-MMM-yyyy', 'en_US');

/// DateTime → the sheet's DD-MMM-YYYY (07-Dec-2026).
String formatSheetDate(DateTime d) => _sheetDate.format(d);

/// The sheet's DD-MMM-YYYY (or YYYY-MM-DD) → DateTime; null when empty or not a date.
DateTime? parseSheetDate(String v) {
  final s = v.trim();
  if (s.isEmpty) return null;
  final iso = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(s);
  if (iso != null) return DateTime(int.parse(iso[1]!), int.parse(iso[2]!), int.parse(iso[3]!));
  final m = RegExp(r'^(\d{1,2})-([A-Za-z]{3})-(\d{4})$').firstMatch(s);
  if (m == null) return null;
  const months = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
  final mon = months.indexOf(m[2]!.toLowerCase());
  if (mon < 0) return null;
  return DateTime(int.parse(m[3]!), mon + 1, int.parse(m[1]!));
}

/// "Today", "Tomorrow", "3 days late" or "12 Dec", plus how urgent it is.
({String text, bool late, bool soon}) followLabel(String iso, String today) {
  final d = DateTime.parse(iso);
  final t = DateTime.parse(today);
  final days = DateTime.utc(d.year, d.month, d.day).difference(DateTime.utc(t.year, t.month, t.day)).inDays;
  if (days < 0) return (text: '${-days} day${days == -1 ? '' : 's'} late', late: true, soon: false);
  if (days == 0) return (text: 'Today', late: false, soon: true);
  if (days == 1) return (text: 'Tomorrow', late: false, soon: true);
  return (text: DateFormat('d MMM').format(d), late: false, soon: days <= 7);
}

String agoLabel(DateTime? at, [DateTime? now]) {
  if (at == null) return 'never';
  final s = (now ?? DateTime.now()).difference(at).inSeconds;
  if (s < 60) return 'just now';
  if (s < 3600) return '${(s / 60).round()} min ago';
  if (s < 86400) return '${(s / 3600).round()} h ago';
  return DateFormat('d MMM').format(at);
}

const _good = {'Interview', 'Final Interview', 'Offer', 'Won', 'Replied', 'Meeting', 'Assessment', 'Negotiation', 'Proposal', 'Proposal Sent', 'Qualified', 'Shortlisted'};
const _bad = {'Rejected', 'Lost', 'Withdrawn', 'Closed', 'No Response'};

/// Chip colour: 1 moving forward, -1 ended, 0 neither (same split as the web).
int statusTone(String status) => _good.contains(status) ? 1 : (_bad.contains(status) ? -1 : 0);

extension TrackerApi on ApiClient {
  Future<TrackerSchema> trackerSchema() async => TrackerSchema.fromJson(await request('GET', '/v1/tracker/schema'));

  /// One tab's rows, or every follow-up due (any tab) when [tab] is null.
  Future<List<TrackerRow>> trackerRows({String? tab, String query = '', String status = ''}) async {
    final params = <String, String>{
      if (tab == null) 'due': '1',
      'tab': ?tab,
      'today': trackerToday(),
      if (query.trim().isNotEmpty) 'q': query.trim(),
      if (status.isNotEmpty && tab != null) 'status': status,
    };
    final d = await request('GET', '/v1/tracker/rows?${Uri(queryParameters: params).query}');
    return ((d['rows'] as List?) ?? const []).map((r) => TrackerRow.fromJson(r as Map<String, dynamic>)).toList();
  }

  Future<TrackerRow> trackerRow(String id) async =>
      TrackerRow.fromJson((await request('GET', '/v1/tracker/rows/$id'))['row'] as Map<String, dynamic>);

  /// A new row. When the same link or company + role already exists the server updates that row and names it.
  Future<({TrackerRow row, String? duplicateOf})> createTrackerRow(String tab, Map<String, String> data) async {
    final d = await request('POST', '/v1/tracker/rows', body: {'tab': tab, 'data': data});
    return (row: TrackerRow.fromJson(d['row'] as Map<String, dynamic>), duplicateOf: d['duplicate_of'] as String?);
  }

  /// Saves only the changed cells; a 409 means someone (or the sheet) changed the row since [baseVersion].
  Future<TrackerRow> updateTrackerRow(String id, Map<String, String> data, int baseVersion) async =>
      TrackerRow.fromJson((await request('PATCH', '/v1/tracker/rows/$id', body: {'data': data, 'base_version': baseVersion}))['row'] as Map<String, dynamic>);

  Future<TrackerSummary> trackerSummary() async => TrackerSummary.fromJson(await request('GET', '/v1/tracker/summary?today=${trackerToday()}'));
}

/// Tells the Jobs screens that a row changed elsewhere (a live event, the sheet script, or the app coming back).
class TrackerHub extends ChangeNotifier {
  void changed() => notifyListeners();
}
