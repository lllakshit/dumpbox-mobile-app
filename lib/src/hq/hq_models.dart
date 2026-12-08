/// Startup HQ: the record types as GET /v1/hq/schema describes them (the server owns the field list), the /v1/hq
/// calls, and how values are shown.
library;

import 'package:intl/intl.dart';

import '../api.dart';
import '../planner/recurrence.dart';
import '../sync_engine.dart';

class HqOption {
  const HqOption(this.value, this.label);
  final String value;
  final String label;

  static List<HqOption> list(Object? v) =>
      ((v as List?) ?? const []).map((o) => HqOption('${(o as Map)['value']}', '${o['label']}')).toList();
}

/// The label for [value], or the value with underscores turned into spaces when the list does not have it.
String optionLabel(List<HqOption> options, Object? value) {
  if (value == null || '$value'.isEmpty) return '';
  for (final o in options) {
    if (o.value == value) return o.label;
  }
  final s = '$value'.replaceAll('_', ' ');
  return s[0].toUpperCase() + s.substring(1);
}

class HqField {
  const HqField({
    required this.key,
    required this.label,
    required this.type,
    this.required = false,
    this.fixed = false,
    this.options = const [],
    this.ref,
    this.max,
    this.min,
    this.defaultValue,
    this.notNull = false,
    this.help,
  });

  final String key;
  final String label;

  /// string | text | select | date | datetime | number | integer | url | urls | currency | ref | image
  final String type;
  final bool required;

  /// Set when the record is made, never changed after.
  final bool fixed;
  final List<HqOption> options;

  /// For type "ref": which resource it points at.
  final String? ref;
  final num? max;
  final num? min;
  final String? defaultValue;

  /// The column has its own default and cannot be emptied.
  final bool notNull;
  final String? help;

  /// Can be left (or made) empty.
  bool get clearable => !required && defaultValue == null && !notNull;

  factory HqField.fromJson(Map<String, dynamic> j) => HqField(
        key: j['key'] as String,
        label: j['label'] as String,
        type: j['type'] as String,
        required: j['required'] == true,
        fixed: j['fixed'] == true,
        options: HqOption.list(j['options']),
        ref: j['ref'] as String?,
        max: j['max'] as num?,
        min: j['min'] as num?,
        defaultValue: j['default'] as String?,
        notNull: j['notNull'] == true,
        help: j['help'] as String?,
      );
}

class HqResource {
  const HqResource({required this.key, required this.label, required this.plural, required this.title, required this.status, required this.summary, required this.fields});

  final String key;
  final String label;
  final String plural;

  /// Field shown as the record's name.
  final String title;

  /// Field shown as a chip.
  final String? status;

  /// Fields shown under the name in lists.
  final List<String> summary;
  final List<HqField> fields;

  HqField? field(String? key) {
    for (final f in fields) {
      if (f.key == key) return f;
    }
    return null;
  }

  factory HqResource.fromJson(Map<String, dynamic> j) => HqResource(
        key: j['key'] as String,
        label: j['label'] as String,
        plural: j['plural'] as String,
        title: j['title'] as String,
        status: j['status'] as String?,
        summary: ((j['summary'] as List?) ?? const []).map((e) => '$e').toList(),
        fields: ((j['fields'] as List?) ?? const []).map((f) => HqField.fromJson(f as Map<String, dynamic>)).toList(),
      );
}

/// Used only when the schema has not been loaded yet (the task editor works offline).
const fallbackTaskStatuses = [
  HqOption('backlog', 'Backlog'),
  HqOption('todo', 'To do'),
  HqOption('in_progress', 'In progress'),
  HqOption('blocked', 'Blocked'),
  HqOption('review', 'Review'),
  HqOption('completed', 'Completed'),
  HqOption('cancelled', 'Cancelled'),
];
const fallbackPriorities = [HqOption('low', 'Low'), HqOption('medium', 'Medium'), HqOption('high', 'High'), HqOption('urgent', 'Urgent')];

class HqSchema {
  const HqSchema({required this.resources, required this.taskStatuses, required this.priorities, required this.linkCategories});
  final Map<String, HqResource> resources;
  final List<HqOption> taskStatuses;
  final List<HqOption> priorities;
  final List<HqOption> linkCategories;

  HqResource of(String key) => resources[key]!;

  factory HqSchema.fromJson(Map<String, dynamic> j) => HqSchema(
        resources: ((j['resources'] as Map?) ?? const {}).map((k, v) => MapEntry('$k', HqResource.fromJson(v as Map<String, dynamic>))),
        taskStatuses: HqOption.list(j['task_statuses']),
        priorities: HqOption.list(j['priorities']),
        linkCategories: HqOption.list(j['link_categories']),
      );
}

/// One record of any type: the schema's fields plus id, version and (below a startup) startup_id.
class HqRecord {
  const HqRecord(this.data);
  final Map<String, dynamic> data;

  String get id => data['id'] as String;
  int get version => (data['version'] as num?)?.toInt() ?? 1;
  String? get startupId => data['startup_id'] as String?;
  Object? operator [](String key) => data[key];
  String text(String key) => data[key] == null ? '' : '${data[key]}';
  int number(String key) => (data[key] as num?)?.toInt() ?? 0;
}

/// A row that points at something: search results, "needs attention", priority tasks and coming milestones.
class HqHit {
  const HqHit({required this.entity, required this.id, required this.startupId, required this.title, this.detail = '', this.dueOn});

  /// startup | project | milestone | task | customer | interaction | opportunity | experiment | decision | metric |
  /// finance | document (then [id] is the capture's id)
  final String entity;
  final String id;
  final String startupId;
  final String title;
  final String detail;
  final String? dueOn;

  factory HqHit.fromJson(Map<String, dynamic> j, {String? entity, String? detail}) => HqHit(
        entity: entity ?? j['entity'] as String? ?? '',
        id: j['id'] as String,
        startupId: j['startup_id'] as String? ?? '',
        title: j['title'] as String? ?? '',
        detail: detail ?? (j['reason'] ?? j['snippet']) as String? ?? '',
        dueOn: j['due_on'] as String?,
      );
}

class HqMoney {
  const HqMoney({required this.currency, this.revenue = 0, this.expense = 0, this.investment = 0, this.monthRevenue = 0, this.monthExpense = 0});
  final String currency;
  final double revenue;
  final double expense;
  final double investment;
  final double monthRevenue;
  final double monthExpense;

  factory HqMoney.fromJson(Map<String, dynamic> j) {
    double n(String k) => (j[k] as num?)?.toDouble() ?? 0;
    return HqMoney(
      currency: j['currency'] as String,
      revenue: n('revenue'),
      expense: n('expense'),
      investment: n('investment'),
      monthRevenue: n('month_revenue'),
      monthExpense: n('month_expense'),
    );
  }
}

/// Totals of money records, one line per currency. Different currencies are never added together.
List<HqMoney> moneyByCurrency(Iterable<HqRecord> records) {
  final sums = <String, Map<String, double>>{};
  for (final r in records) {
    final currency = r.text('currency');
    final m = sums[currency] ??= {'revenue': 0, 'expense': 0, 'investment': 0};
    final kind = r.text('kind');
    if (m.containsKey(kind)) m[kind] = m[kind]! + ((r['amount'] as num?)?.toDouble() ?? 0);
  }
  return [
    for (final c in sums.keys.toList()..sort())
      HqMoney(currency: c, revenue: sums[c]!['revenue']!, expense: sums[c]!['expense']!, investment: sums[c]!['investment']!),
  ];
}

class HqOverview {
  const HqOverview(this.data);
  final Map<String, dynamic> data;

  int count(String group, String key) => (((data[group] as Map?) ?? const {})[key] as num?)?.toInt() ?? 0;

  /// Open opportunity value per currency.
  Map<String, double> get openValue =>
      ((((data['opportunities'] as Map?) ?? const {})['value'] as Map?) ?? const {}).map((k, v) => MapEntry('$k', (v as num).toDouble()));

  List<Map<String, dynamic>> _rows(String key) => ((data[key] as List?) ?? const []).cast<Map<String, dynamic>>();

  List<HqMoney> get money => _rows('money').map(HqMoney.fromJson).toList();
  List<HqHit> get attention => _rows('attention').map(HqHit.fromJson).toList();
  List<HqHit> priorities(HqSchema s) => [
        for (final r in _rows('priorities'))
          HqHit.fromJson(r, entity: 'task', detail: [optionLabel(s.priorities, r['priority']), optionLabel(s.taskStatuses, r['work_status'])].where((x) => x.isNotEmpty).join(' · ')),
      ];
  List<HqHit> get milestones => [
        for (final r in _rows('upcoming_milestones')) HqHit.fromJson(r, entity: 'milestone', detail: optionLabel(const [HqOption('in_progress', 'In progress')], r['status'])),
      ];
}

/// A capture attached to a startup (or to one record in it).
class HqLink {
  const HqLink({required this.id, required this.itemId, required this.category, required this.pinned, required this.item, this.attachedTo});
  final String id;
  final String itemId;
  final String category;
  final bool pinned;

  /// id, type, title, body (first 300 characters), url, link_title, files.
  final Map<String, dynamic> item;

  /// "project", "customer"… when attached to one record rather than the startup itself.
  final String? attachedTo;

  String get type => item['type'] as String? ?? 'note';

  String get name {
    String? pick(Object? v) => v is String && v.trim().isNotEmpty ? v.trim() : null;
    final files = (item['files'] as List?) ?? const [];
    final firstLine = pick(item['body'])?.split('\n').first;
    return pick(item['title']) ??
        pick(item['link_title']) ??
        (files.isEmpty ? null : pick((files.first as Map)['file_name'])) ??
        (firstLine == null ? null : (firstLine.length > 80 ? firstLine.substring(0, 80) : firstLine)) ??
        pick(item['url']) ??
        optionLabel(const [], type);
  }

  factory HqLink.fromJson(Map<String, dynamic> j) {
    String? to;
    for (final k in const ['project', 'customer', 'experiment', 'decision', 'finance', 'entry']) {
      if (j['${k}_id'] != null) to = k == 'entry' ? 'task' : (k == 'finance' ? 'money record' : k);
    }
    return HqLink(
      id: j['id'] as String,
      itemId: j['item_id'] as String,
      category: j['category'] as String? ?? 'note',
      pinned: j['pinned'] == true,
      item: (j['item'] as Map<String, dynamic>?) ?? const {},
      attachedTo: to,
    );
  }
}

/// One line of history, or a comment.
class HqActivity {
  const HqActivity({required this.id, required this.entity, required this.action, required this.summary, required this.at});
  final String id;
  final String entity;

  /// created | status | deleted | restored | comment
  final String action;
  final String summary;
  final DateTime? at;

  factory HqActivity.fromJson(Map<String, dynamic> j) => HqActivity(
        id: j['id'] as String,
        entity: j['entity'] as String? ?? '',
        action: j['action'] as String? ?? '',
        summary: j['summary'] as String? ?? '',
        at: DateTime.tryParse(j['created_at'] as String? ?? '')?.toLocal(),
      );
}

String entityLabel(String entity) => switch (entity) {
      'interaction' => 'Conversation',
      'finance' => 'Money',
      '' => '',
      _ => entity[0].toUpperCase() + entity.substring(1),
    };

/// Which resource holds records of an activity/search entity (tasks and documents are not HQ records).
const resourceOfEntity = {
  'startup': 'startups',
  'project': 'projects',
  'milestone': 'milestones',
  'customer': 'customers',
  'interaction': 'interactions',
  'opportunity': 'opportunities',
  'experiment': 'experiments',
  'decision': 'decisions',
  'metric': 'metrics',
  'finance': 'finance',
};

// ---------------------------------------------------------------------------- showing values

/// "INR 1,25,000" for rupees, "USD 125,000" otherwise.
String formatMoney(num amount, String currency) {
  final f = NumberFormat.decimalPattern(currency == 'INR' ? 'en_IN' : 'en_US')..maximumFractionDigits = 2;
  return '${currency.isEmpty ? '' : '$currency '}${f.format(amount)}';
}

/// A number the way it is typed: no trailing ".0".
String plainNumber(num v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : '$v';

/// "2026-12-01" → "1 Dec 2026".
String hqDay(String? iso) {
  if (iso == null || iso.isEmpty) return '';
  final d = DateTime.tryParse(iso);
  return d == null ? iso : DateFormat('d MMM yyyy').format(d);
}

/// An instant → "8 Dec 2026, 2:30 PM" on this phone's clock.
String hqWhen(String? iso) {
  final d = iso == null ? null : DateTime.tryParse(iso);
  return d == null ? '' : DateFormat('d MMM yyyy, h:mm a').format(d.toLocal());
}

/// How one field of a record reads. References and images are resolved by the screens, not here.
String hqValue(HqField f, HqRecord r) {
  final v = r[f.key];
  if (v == null || (v is String && v.isEmpty) || (v is List && v.isEmpty)) return '';
  return switch (f.type) {
    'select' => optionLabel(f.options, v),
    'date' => hqDay('$v'),
    'datetime' => hqWhen('$v'),
    'number' when (f.key == 'amount' || f.key == 'value') && r.text('currency').isNotEmpty => formatMoney(v as num, r.text('currency')),
    'number' => formatMoney(v as num, ''),
    'urls' => (v as List).join('\n'),
    'ref' || 'image' => '',
    _ => '$v',
  };
}

/// What to call a record in lists, pickers and dialogs.
String hqRecordName(HqResource r, HqRecord x) {
  if (r.key == 'finance') return '${optionLabel(r.field('kind')?.options ?? const [], x['kind'])} · ${formatMoney((x['amount'] as num?) ?? 0, x.text('currency'))}';
  final f = r.field(r.title);
  final line = (f == null ? x.text(r.title) : hqValue(f, x)).split('\n').first.trim();
  return line.isEmpty ? r.label : line;
}

/// Only web links are ever opened.
bool isHttpLink(String raw) {
  final u = Uri.tryParse(raw.trim());
  return u != null && (u.scheme == 'http' || u.scheme == 'https') && u.host.isNotEmpty;
}

// ---------------------------------------------------------------------------- API

extension HqApi on ApiClient {
  Future<HqSchema> hqSchema() async => HqSchema.fromJson(await request('GET', '/v1/hq/schema'));

  /// Every record of a type, following the cursor. [filters]: startup_id, customer_id, metric_id…
  Future<List<HqRecord>> hqList(String resource, [Map<String, String> filters = const {}]) async {
    final out = <HqRecord>[];
    String? cursor;
    for (var page = 0; page < 20; page++) {
      final query = Uri(queryParameters: {...filters, 'cursor': ?cursor}).query;
      final d = await request('GET', '/v1/hq/$resource${query.isEmpty ? '' : '?$query'}');
      out.addAll(((d['records'] as List?) ?? const []).map((r) => HqRecord(r as Map<String, dynamic>)));
      cursor = d['next_cursor'] as String?;
      if (cursor == null) break;
    }
    return out;
  }

  Future<HqRecord> hqRecord(String resource, String id) async => HqRecord((await request('GET', '/v1/hq/$resource/$id'))['record'] as Map<String, dynamic>);

  /// The body carries a phone-made id, so sending it again returns the first record ([created] false).
  Future<({HqRecord record, bool created})> hqCreate(String resource, Map<String, dynamic> body) async {
    final d = await request('POST', '/v1/hq/$resource', body: body);
    return (record: HqRecord(d['record'] as Map<String, dynamic>), created: d['created'] != false);
  }

  /// Saves only the changed fields; a 409 means the record changed since [baseVersion].
  Future<HqRecord> hqUpdate(String resource, String id, Map<String, dynamic> changes, int baseVersion) async =>
      HqRecord((await request('PATCH', '/v1/hq/$resource/$id', body: {...changes, 'base_version': baseVersion}))['record'] as Map<String, dynamic>);

  /// To the bin; [hqRestore] brings it back.
  Future<void> hqDelete(String resource, String id) => request('DELETE', '/v1/hq/$resource/$id');

  Future<void> hqRestore(String resource, String id) => request('PATCH', '/v1/hq/$resource/$id', body: {'deleted': false});

  Future<HqOverview> hqOverview() async {
    final query = Uri(queryParameters: {'today': todayLocal(), 'tz': localZoneName}).query;
    return HqOverview((await request('GET', '/v1/hq/overview?$query'))['overview'] as Map<String, dynamic>);
  }

  Future<List<HqHit>> hqSearch(String q) async {
    final d = await request('GET', '/v1/hq/search?${Uri(queryParameters: {'q': q}).query}');
    return ((d['results'] as List?) ?? const []).map((r) => HqHit.fromJson(r as Map<String, dynamic>)).toList();
  }

  /// Captures attached to a startup; with [target] (e.g. experiment_id) only those on that one record.
  Future<List<HqLink>> hqLinks(String startupId, [Map<String, String> target = const {}]) async {
    final d = await request('GET', '/v1/hq/links?${Uri(queryParameters: {'startup_id': startupId, ...target}).query}');
    return ((d['links'] as List?) ?? const []).map((l) => HqLink.fromJson(l as Map<String, dynamic>)).toList();
  }

  /// Attaches an existing capture. False when it was attached already.
  Future<bool> hqAttach({required String itemId, required String startupId, required String category, Map<String, String> target = const {}}) async =>
      (await request('POST', '/v1/hq/links', body: {'item_id': itemId, 'startup_id': startupId, ...target, 'category': category}))['created'] != false;

  Future<void> hqLinkUpdate(String id, {bool? pinned, String? category}) =>
      request('PATCH', '/v1/hq/links/$id', body: {'pinned': ?pinned, 'category': ?category});

  Future<void> hqDetach(String id) => request('DELETE', '/v1/hq/links/$id');

  /// A startup's history and comments; with [entityId] only those of that one record.
  Future<List<HqActivity>> hqActivity(String startupId, [String? entityId]) async {
    final d = await request('GET', '/v1/hq/activity?${Uri(queryParameters: {'startup_id': startupId, 'entity_id': ?entityId}).query}');
    return ((d['activity'] as List?) ?? const []).map((a) => HqActivity.fromJson(a as Map<String, dynamic>)).toList();
  }

  Future<void> hqComment(String startupId, String text, {String entity = 'startup', String? entityId}) =>
      request('POST', '/v1/hq/activity', body: {'startup_id': startupId, 'entity': entity, 'entity_id': entityId ?? startupId, 'summary': text});
}

/// What was loaded last, kept in memory so screens open with something on them. One per signed-in [ApiClient].
class HqCache {
  /// The capture engine, for screens opened from places that only know the planner (the task editor).
  SyncEngine? sync;
  HqSchema? schema;
  List<HqRecord>? startups;
  HqOverview? overview;
}

final _caches = Expando<HqCache>('hq');
HqCache hqCacheFor(ApiClient api) => _caches[api] ??= HqCache();
