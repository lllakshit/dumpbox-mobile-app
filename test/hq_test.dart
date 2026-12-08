import 'dart:convert';
import 'dart:io';

import 'package:dumpbox/src/api.dart';
import 'package:dumpbox/src/hq/hq_models.dart';
import 'package:dumpbox/src/hq/ui/hq_editor.dart';
import 'package:dumpbox/src/hq/ui/hq_home_screen.dart';
import 'package:dumpbox/src/hq/ui/hq_list.dart';
import 'package:dumpbox/src/hq/ui/hq_widgets.dart';
import 'package:dumpbox/src/local_store.dart';
import 'package:dumpbox/src/planner/planner_engine.dart';
import 'package:dumpbox/src/planner/planner_models.dart';
import 'package:dumpbox/src/planner/recurrence.dart';
import 'package:dumpbox/src/planner/ui/entry_editor.dart';
import 'package:dumpbox/src/sync_engine.dart';
import 'package:dumpbox/src/ui/browse_screen.dart';
import 'package:dumpbox/src/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// ---------------------------------------------------------------- GET /v1/hq/schema, as the server builds it

String _label(String v) => v == 'mvp' ? 'MVP' : (v == 'prd' ? 'PRD' : (v[0].toUpperCase() + v.substring(1)).replaceAll('_', ' '));
List<Map<String, String>> _options(String values) => [for (final v in values.split(' ')) {'value': v, 'label': _label(v)}];

Map<String, dynamic> _field(String key, String label, String type, [Map<String, dynamic> more = const {}]) => {'key': key, 'label': label, 'type': type, ...more};
Map<String, dynamic> _line(String key, String label) => _field(key, label, 'string', {'max': 200});
Map<String, dynamic> _text(String key, String label) => _field(key, label, 'text');
Map<String, dynamic> _date(String key, String label, [Map<String, dynamic> more = const {}]) => _field(key, label, 'date', more);
Map<String, dynamic> _select(String key, String label, String values, String def) => _field(key, label, 'select', {'options': _options(values), 'default': def});
Map<String, dynamic> _ref(String key, String label, String ref, [Map<String, dynamic> more = const {}]) => _field(key, label, 'ref', {'ref': ref, ...more});

const _required = {'required': true};
const _parent = {'required': true, 'fixed': true};
const _priorities = 'low medium high urgent';
const _pipeline = 'identified researching contacted responded discovery_scheduled discovery_completed proposal_sent negotiation won lost not_interested';

Map<String, dynamic> _resource(String key, String label, String plural, String title, String? status, List<String> summary, List<Map<String, dynamic>> fields) =>
    {'key': key, 'label': label, 'plural': plural, 'title': title, 'status': ?status, 'summary': summary, 'fields': fields};

final _startupId = _ref('startup_id', 'Startup', 'startups', _parent);
final _project = _ref('project_id', 'Project', 'projects');
final _customer = _ref('customer_id', 'Customer', 'customers');

final Map<String, dynamic> _schema = {
  'resources': {
    for (final r in [
      _resource('startups', 'Startup', 'Startups', 'name', 'status', ['stage', 'priority', 'industry'], [
        {..._line('name', 'Name'), ..._required},
        _select('stage', 'Stage', 'idea research validation prototype mvp pilot early_revenue growth', 'idea'),
        _select('status', 'Status', 'not_started active paused archived', 'not_started'),
        _select('priority', 'Priority', _priorities, 'medium'),
        _text('description', 'Description'),
        _line('industry', 'Industry'),
        _field('website', 'Website', 'url'),
        _field('github_links', 'GitHub links', 'urls', {'help': 'One per line'}),
        _field('logo_item_id', 'Logo', 'image'),
      ]),
      _resource('projects', 'Project', 'Projects', 'name', 'status', ['priority', 'target_on'], [
        _startupId,
        {..._line('name', 'Name'), ..._required},
        _select('status', 'Status', 'planned active blocked completed cancelled', 'planned'),
        _select('priority', 'Priority', _priorities, 'medium'),
        _text('description', 'Description'),
        _date('start_on', 'Start date'),
        _date('target_on', 'Target date'),
        _field('github_url', 'GitHub link', 'url'),
      ]),
      _resource('milestones', 'Milestone', 'Milestones', 'title', 'status', ['due_on', 'horizon'], [
        _startupId,
        {..._line('title', 'Title'), ..._required},
        _select('status', 'Status', 'planned in_progress done dropped', 'planned'),
        _date('due_on', 'Target date'),
        _field('horizon', 'Horizon', 'select', {
          'options': [
            {'value': 'short', 'label': 'Short term'},
            {'value': 'medium', 'label': 'Medium term'},
            {'value': 'long', 'label': 'Long term'},
          ],
        }),
        _project,
        _ref('depends_on_id', 'Blocked by', 'milestones'),
      ]),
      _resource('customers', 'Customer', 'Customers', 'name', 'stage', ['company', 'role', 'next_follow_up_on'], [
        _startupId,
        {..._line('name', 'Name'), ..._required},
        _select('stage', 'Pipeline stage', _pipeline, 'identified'),
        _line('company', 'Company'),
        _line('role', 'Role'),
        _date('next_follow_up_on', 'Next follow-up'),
        _text('notes', 'Notes'),
      ]),
      _resource('interactions', 'Conversation', 'Conversations', 'summary', 'type', ['happened_at'], [
        {..._customer, ..._parent},
        _select('type', 'Type', 'call meeting email message demo other', 'call'),
        _field('happened_at', 'When', 'datetime', {'notNull': true}),
        {..._text('summary', 'What was said'), ..._required},
      ]),
      _resource('opportunities', 'Opportunity', 'Opportunities', 'title', 'stage', ['value', 'expected_close_on', 'next_action'], [
        _startupId,
        {..._line('title', 'Title'), ..._required},
        _customer,
        _select('stage', 'Stage', _pipeline, 'identified'),
        _field('value', 'Value', 'number', {'min': 0}),
        _field('currency', 'Currency', 'currency', {'default': 'INR'}),
        _field('probability', 'Probability %', 'integer', {'min': 0, 'max': 100}),
        _date('expected_close_on', 'Expected close'),
        _line('next_action', 'Next action'),
      ]),
      _resource('experiments', 'Experiment', 'Experiments', 'title', 'status', ['segment', 'end_on'], [
        _startupId,
        {..._line('title', 'Title'), ..._required},
        _select('status', 'Status', 'planned running completed passed failed inconclusive cancelled', 'planned'),
        _project,
        _text('hypothesis', 'Hypothesis'),
        _line('segment', 'Customer segment'),
        _date('end_on', 'End date'),
      ]),
      _resource('decisions', 'Decision', 'Decisions', 'title', 'status', ['decided_on', 'review_on'], [
        _startupId,
        {..._line('title', 'Title'), ..._required},
        _select('status', 'Status', 'proposed accepted rejected superseded under_review', 'proposed'),
        _text('reasoning', 'Reasoning'),
        _date('decided_on', 'Decision date'),
        _ref('experiment_id', 'Evidence (experiment)', 'experiments'),
        _ref('superseded_by_id', 'Replaced by', 'decisions'),
      ]),
      _resource('metrics', 'Metric', 'Metrics', 'name', null, ['unit', 'target'], [
        _startupId,
        {..._line('name', 'Name'), ..._required},
        _line('unit', 'Unit'),
        _field('target', 'Target', 'number'),
      ]),
      _resource('metric-values', 'Reading', 'Readings', 'value', null, ['recorded_on', 'note'], [
        _ref('metric_id', 'Metric', 'metrics', _parent),
        _field('value', 'Value', 'number', _required),
        _date('recorded_on', 'Date', {'notNull': true}),
        _line('note', 'Note'),
      ]),
      _resource('finance', 'Money record', 'Money', 'category', 'kind', ['amount', 'happened_on'], [
        _startupId,
        {..._select('kind', 'Type', 'revenue expense investment', 'expense'), ..._required},
        _field('amount', 'Amount', 'number', {'required': true, 'min': 0.01}),
        _field('currency', 'Currency', 'currency', {'default': 'INR'}),
        _date('happened_on', 'Date', {'notNull': true}),
        _line('category', 'Category'),
        _customer,
        _ref('opportunity_id', 'Opportunity', 'opportunities'),
      ]),
    ])
      r['key'] as String: r,
  },
  'task_statuses': [
    for (final (v, l) in [('backlog', 'Backlog'), ('todo', 'To do'), ('in_progress', 'In progress'), ('blocked', 'Blocked'), ('review', 'Review'), ('completed', 'Completed'), ('cancelled', 'Cancelled')])
      {'value': v, 'label': l},
  ],
  'priorities': _options(_priorities),
  'link_categories': _options('note business_plan prd architecture market_research other'),
};

// ---------------------------------------------------------------- a fake server

const _long = 'A very long name that has to wrap on a small phone without pushing anything off the screen at all';

class _Server {
  final calls = <String>[];

  /// Bodies sent, by "METHOD /path".
  final sent = <String, List<Map<String, dynamic>>>{};
  var conflictOnce = false;

  Map<String, dynamic> startup = {
    'id': 's1',
    'name': 'Green India',
    'stage': 'validation',
    'status': 'active',
    'priority': 'high',
    'website': 'https://example.com',
    'description': _long,
    'version': 2,
    'open_tasks': 1,
    'done_tasks': 0,
    'open_projects': 1,
  };
  Map<String, dynamic> project = {'id': 'p1', 'startup_id': 's1', 'name': 'Website', 'status': 'active', 'priority': 'high', 'target_on': '2026-12-31', 'version': 4, 'tasks_total': 3, 'tasks_done': 1};

  Map<String, List<Map<String, dynamic>>> get records => {
        'startups': [startup],
        'projects': [project],
        'customers': [
          {'id': 'c1', 'startup_id': 's1', 'name': 'Asha', 'company': _long, 'stage': 'discovery_completed', 'version': 1, 'last_interaction_at': '2026-12-01T10:00:00Z'},
        ],
        'finance': [
          {'id': 'f1', 'startup_id': 's1', 'kind': 'revenue', 'amount': 150000, 'currency': 'INR', 'happened_on': '2026-12-01', 'version': 1},
          {'id': 'f2', 'startup_id': 's1', 'kind': 'revenue', 'amount': 200, 'currency': 'USD', 'happened_on': '2026-12-02', 'version': 1},
          {'id': 'f3', 'startup_id': 's1', 'kind': 'expense', 'amount': 500, 'currency': 'INR', 'happened_on': '2026-12-03', 'version': 1},
        ],
        'metrics': [
          {'id': 'm1', 'startup_id': 's1', 'name': 'Weekly users', 'unit': 'people', 'target': 500, 'version': 1, 'latest': {'value': 42, 'recorded_on': '2026-12-01'}, 'previous': {'value': 30, 'recorded_on': '2026-11-24'}, 'readings': 2},
        ],
        'milestones': [
          {'id': 'ms1', 'startup_id': 's1', 'title': _long, 'status': 'planned', 'horizon': 'short', 'due_on': '2026-12-20', 'version': 1},
          {'id': 'ms2', 'startup_id': 's1', 'title': 'Later', 'status': 'planned', 'version': 1},
        ],
      };

  http.Response _json(Object body, [int status = 200]) => http.Response.bytes(utf8.encode(jsonEncode(body)), status, headers: {'content-type': 'application/json'});

  Future<http.Response> handle(http.Request req) async {
    final path = req.url.path;
    final key = '${req.method} $path';
    calls.add(key);
    final body = req.body.isEmpty ? <String, dynamic>{} : jsonDecode(req.body) as Map<String, dynamic>;
    if (req.method != 'GET') (sent[key] ??= []).add(body);

    if (path == '/v1/hq/schema') return _json(_schema);
    if (path == '/v1/hq/overview') {
      return _json({
        'today': req.url.queryParameters['today']!,
        'overview': {
          'startups': {'total': 1, 'active': 1, 'validation': 1},
          'projects': {'total': 1, 'open': 1},
          'tasks': {'open': 12345, 'overdue': 2, 'blocked': 1, 'completed': 0},
          'milestones': {'open': 2, 'done': 0},
          'experiments': {'total': 0, 'running': 0, 'passed': 0, 'failed': 0},
          'customers': {'total': 1, 'won': 0},
          'conversations': {'total': 1, 'last_30_days': 1},
          'opportunities': {'open': 2, 'value': {'INR': 2500000, 'USD': 900}},
          'money': [
            {'currency': 'INR', 'revenue': 150000, 'expense': 500, 'investment': 0, 'month_revenue': 150000, 'month_expense': 500},
            {'currency': 'USD', 'revenue': 200, 'expense': 0, 'investment': 0, 'month_revenue': 200, 'month_expense': 0},
          ],
          'attention': [
            {'entity': 'customer', 'id': 'c1', 'startup_id': 's1', 'title': _long, 'reason': 'Follow-up due', 'due_on': '2026-12-01'},
          ],
          'priorities': [
            {'id': 't9', 'startup_id': 's1', 'title': _long, 'priority': 'urgent', 'work_status': 'blocked', 'due_on': null},
          ],
          'upcoming_milestones': [
            {'id': 'ms1', 'startup_id': 's1', 'title': 'Pilot live', 'status': 'planned', 'due_on': '2026-12-20'},
          ],
          'activity': <Object>[],
        },
      });
    }
    if (path == '/v1/hq/activity') {
      return _json({
        'activity': [
          {'id': 'a1', 'startup_id': 's1', 'entity': 'startup', 'entity_id': 's1', 'action': 'comment', 'summary': 'Met the mentor', 'created_at': '2026-12-01T10:00:00Z'},
        ],
      });
    }
    if (path == '/v1/hq/links' && req.method == 'GET') {
      return _json({
        'links': [
          {'id': 'l1', 'item_id': 'i1', 'category': 'prd', 'pinned': false, 'item': {'id': 'i1', 'type': 'note', 'title': _long, 'files': <Object>[]}},
        ],
      });
    }
    if (path.startsWith('/v1/hq/links/')) return req.method == 'DELETE' ? http.Response('', 204) : _json({'link': {}});

    final parts = path.split('/');
    if (path.startsWith('/v1/hq/') && parts.length == 4) {
      final resource = parts[3];
      if (req.method == 'GET') return _json({'records': records[resource] ?? <Object>[], 'next_cursor': null});
      return _json({'record': {...body, 'version': 1}, 'created': true}, 201);
    }
    if (path.startsWith('/v1/hq/') && parts.length == 5) {
      final found = (records[parts[3]] ?? const []).where((r) => r['id'] == parts[4]).firstOrNull;
      if (found == null) return _json({'error': {'code': 'not_found', 'message': 'Not found'}}, 404);
      if (req.method == 'GET') return _json({'record': found});
      if (conflictOnce) {
        conflictOnce = false;
        project = {...project, 'name': 'Renamed on the web', 'version': 5};
        return _json({'error': {'code': 'conflict', 'message': 'Changed elsewhere'}}, 409);
      }
      return _json({'record': {...found, ...body, 'version': (found['version'] as int) + 1}});
    }

    if (path == '/v1/planner/parse') return _json({'entry': {'kind': 'task', 'title': body['text']}});
    if (path == '/v1/planner/entries') return _json({'entry': {...body, 'version': 1, 'work_status': 'todo', 'list_id': 'startup-list'}}, 201);
    if (path.startsWith('/v1/planner/entries/')) return _json({'entry': {'id': parts.last, 'kind': 'task', 'title': body['title'] ?? 'x', 'version': 4}});
    if (path == '/v1/planner/changes') {
      return _json({
        'entries': <Object>[],
        'lists': [
          {'id': 'my-tasks', 'kind': 'tasks', 'name': 'My Tasks', 'is_default': true},
        ],
        'next_since': 'x',
        'has_more': false,
      });
    }
    if (path == '/v1/me') return _json({'user': {}});
    if (path == '/v1/collections') return _json({'collections': <Object>[]});
    if (path == '/v1/tags') return _json({'tags': <Object>[]});
    return _json({'error': {'code': 'not_found', 'message': 'Not found'}}, 404);
  }
}

// ---------------------------------------------------------------- helpers

class _App {
  _App(this.server, this.api, this.planner, this.sync);
  final _Server server;
  final ApiClient api;
  final PlannerEngine planner;
  final SyncEngine sync;

  HqEnv get env => HqEnv(api: api, planner: planner, sync: sync, schema: HqSchema.fromJson(jsonDecode(jsonEncode(_schema)) as Map<String, dynamic>));
}

/// A 360 x 800 phone with the app's theme. Any layout overflow fails the test.
Future<_App> _start(WidgetTester tester, Widget Function(_App app) home) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final server = _Server();
  final api = ApiClient(tokenProvider: () async => 'tok', baseUrl: 'https://x.test', client: MockClient(server.handle));
  late _App app;
  await tester.runAsync(() async {
    sqfliteFfiInit();
    final dir = await Directory.systemTemp.createTemp('hq-ui');
    final planner = PlannerEngine(store: await PlannerStore.open('${dir.path}/p.db', factory: databaseFactoryFfiNoIsolate), api: api);
    final sync = SyncEngine(store: await LocalStore.open(path: '${dir.path}/i.db', factory: databaseFactoryFfiNoIsolate), api: api, filesDir: dir, source: 'android');
    await planner.init();
    await planner.sync();
    app = _App(server, api, planner, sync);
  });
  await tester.pumpWidget(MaterialApp(theme: AppTheme.light(), home: home(app)));
  await _settle(tester);
  return app;
}

/// Database work finishes on the real clock, screens on the test's.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pumpAndSettle();
  }
}

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.tap(f);
  await _settle(tester);
}

Future<void> _tab(WidgetTester tester, String name) async {
  final tab = find.widgetWithText(Tab, name);
  await tester.ensureVisible(tab);
  await tester.pumpAndSettle();
  await _tap(tester, tab);
}

Future<void> _scrollTo(WidgetTester tester, Finder f) async {
  await tester.scrollUntilVisible(f, 200, scrollable: find.byType(Scrollable).first);
  await tester.pumpAndSettle();
}

Future<void> _openStartup(WidgetTester tester) async {
  // The name is also part of other rows' second line; the portfolio row has it alone.
  await _scrollTo(tester, find.widgetWithText(HqRecordTile, 'Green India'));
  await _tap(tester, find.widgetWithText(HqRecordTile, 'Green India'));
}

void main() {
  setUpAll(() {
    initTimeZones('Asia/Kolkata');
    // A tap that lands on something else is a failure, not a warning.
    WidgetController.hitTestWarningShouldBeFatal = true;
  });

  testWidgets('Browse has the Startup HQ card first and it opens the overview', (tester) async {
    await _start(tester, (a) => BrowseScreen(engine: a.sync, planner: a.planner));
    expect(tester.getTopLeft(find.text('Startup HQ')).dy, lessThan(tester.getTopLeft(find.text('SMART VIEWS')).dy));
    await _tap(tester, find.text('Startup HQ'));
    expect(find.text('Open tasks'), findsOneWidget);
    expect(find.text('12345'), findsOneWidget);
  });

  testWidgets('overview → startup → a new record sends what the schema form holds', (tester) async {
    final app = await _start(tester, (a) => HqHomeScreen(api: a.api, planner: a.planner, sync: a.sync));
    // Currencies stay apart.
    expect(find.textContaining('INR 25,00,000  ·  USD 900'), findsOneWidget);
    await _scrollTo(tester, find.text('NEEDS ATTENTION'));
    await _openStartup(tester);
    expect(find.text('Edit startup'), findsOneWidget);

    await _tab(tester, 'Projects');
    expect(find.text('Website'), findsOneWidget);
    expect(find.text('1/3 tasks done'), findsOneWidget);
    await _tap(tester, find.text('New project'));
    await _tap(tester, find.text('Save'));
    expect(find.text('Name is needed'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('hq-name')), 'Launch');
    await _tap(tester, find.text('Save'));

    final body = app.server.sent['POST /v1/hq/projects']!.single;
    expect(body.remove('id'), matches(RegExp(r'^[0-9a-f-]{36}$')));
    expect(body, {'startup_id': 's1', 'name': 'Launch', 'status': 'planned', 'priority': 'medium'});
    expect(tester.takeException(), isNull);
  });

  testWidgets('editing sends only changed fields with base_version, and a clash reloads', (tester) async {
    final app = await _start(tester, (a) => HqHomeScreen(api: a.api, planner: a.planner, sync: a.sync));
    await _openStartup(tester);
    await _tab(tester, 'Projects');

    // Nothing changed: nothing is sent.
    await _tap(tester, find.text('Website'));
    await _tap(tester, find.text('Save'));
    expect(app.server.sent['PATCH /v1/hq/projects/p1'], isNull);

    await _tap(tester, find.text('Website'));
    await tester.enterText(find.byKey(const ValueKey('hq-name')), 'New website');
    app.server.conflictOnce = true;
    await _tap(tester, find.text('Save'));
    expect(find.textContaining('changed somewhere else'), findsOneWidget);
    expect(find.text('Renamed on the web'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('hq-name')), 'New website');
    await _tap(tester, find.text('Save'));
    expect(app.server.sent['PATCH /v1/hq/projects/p1'], [
      {'name': 'New website', 'base_version': 4},
      {'name': 'New website', 'base_version': 5},
    ]);

    // Deleting asks first.
    await _tap(tester, find.text('Renamed on the web'));
    await _tap(tester, find.byTooltip('Delete'));
    await _tap(tester, find.text('Cancel'));
    expect(app.server.calls, isNot(contains('DELETE /v1/hq/projects/p1')));
  });

  testWidgets('one record has its own notes and documents', (tester) async {
    final app = await _start(tester, (a) => HqHomeScreen(api: a.api, planner: a.planner, sync: a.sync));
    await _openStartup(tester);
    await _tab(tester, 'Projects');
    await _tap(tester, find.text('Website'));
    await tester.drag(find.byType(SingleChildScrollView).first, const Offset(0, -2000));
    await _settle(tester);
    await _tap(tester, find.text('Notes & documents'));
    await tester.enterText(find.byType(TextField).last, 'Pilot site picked');
    await _tap(tester, find.byTooltip('Post comment'));
    expect(app.server.sent['POST /v1/hq/activity']!.single, {'startup_id': 's1', 'entity': 'project', 'entity_id': 'p1', 'summary': 'Pilot site picked'});
    await _tab(tester, 'Documents');
    expect(find.text('Add document'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a task added from a startup carries startup_id and leaves the list to the server', (tester) async {
    final app = await _start(tester, (a) => HqHomeScreen(api: a.api, planner: a.planner, sync: a.sync));
    await _openStartup(tester);
    await _tab(tester, 'Tasks');
    expect(find.text('No tasks yet.'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'Call the supplier');
    await _tap(tester, find.byTooltip('Add'));
    final quick = app.server.sent['POST /v1/planner/entries']!.single;
    expect(quick['startup_id'], 's1');
    expect(quick['kind'], 'task');
    expect(quick.containsKey('list_id'), isFalse);
    expect(find.text('TO DO (1)'), findsOneWidget);

    // The "Added task" message leaves on its own, so the button is free again.
    await tester.pump(const Duration(seconds: 5));
    await _settle(tester);
    await _tap(tester, find.text('New task'));
    await tester.enterText(find.byType(TextField).first, 'Send the deck');
    await _tap(tester, find.text('Save'));
    final full = app.server.sent['POST /v1/planner/entries']!.last;
    expect(full['title'], 'Send the deck');
    expect(full['startup_id'], 's1');
    expect(full.containsKey('list_id'), isFalse);
    expect(app.planner.entries.where((e) => e.startupId == 's1'), hasLength(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('saving an ordinary task sends no Startup HQ fields; picking them sends only those', (tester) async {
    final task = Entry.fromJson({'id': 't1', 'kind': 'task', 'title': 'Pay rent', 'list_id': 'my-tasks', 'version': 3});
    final app = await _start(
      tester,
      (a) => Scaffold(body: Builder(builder: (c) => TextButton(onPressed: () => openEntryEditor(c, a.planner, entry: a.planner.byId('t1') ?? task), child: const Text('open')))),
    );
    const hq = ['startup_id', 'project_id', 'work_status', 'priority', 'planned_start', 'labels'];

    await _tap(tester, find.text('open'));
    await _tap(tester, find.text('Save'));
    final plain = app.server.sent['PATCH /v1/planner/entries/t1']!.single;
    expect(plain.keys.where(hq.contains), isEmpty);
    expect(plain['completed'], false);

    await _tap(tester, find.text('open'));
    await _scrollTo(tester, find.text('Labels'));
    await tester.enterText(find.widgetWithText(TextField, 'Labels'), 'home, bills');
    await _tap(tester, find.text('Save'));
    final tagged = app.server.sent['PATCH /v1/planner/entries/t1']!.last;
    expect(tagged.keys.where(hq.contains).toList(), ['labels']);
    expect(tagged['labels'], ['home', 'bills']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a startup task: only the picked status is sent, and "Cancelled" ticks nothing', (tester) async {
    final task = Entry.fromJson({
      'id': 't2', 'kind': 'task', 'title': 'Weekly review', 'list_id': 'my-tasks', 'version': 3,
      'startup_id': 's1', 'project_id': 'p1', 'work_status': 'in_progress', 'priority': 'high',
      'start_date': '2026-12-09', 'all_day': true, 'rrule': 'FREQ=WEEKLY',
    });
    final app = await _start(
      tester,
      (a) => Scaffold(body: Builder(builder: (c) => TextButton(onPressed: () => openEntryEditor(c, a.planner, entry: task), child: const Text('open')))),
    );
    await _tap(tester, find.text('open'));
    await _scrollTo(tester, find.text('Labels'));
    expect(find.text('Green India'), findsOneWidget);
    expect(find.text('Website'), findsOneWidget);
    await tester.ensureVisible(find.text('In progress'));
    await _settle(tester);
    await _tap(tester, find.text('In progress'));
    await _tap(tester, find.text('Cancelled').last);
    await _tap(tester, find.text('Save'));
    final patch = app.server.sent['PATCH /v1/planner/entries/t2']!.single;
    expect(patch['work_status'], 'cancelled');
    expect(patch.containsKey('completed'), isFalse);
    expect(patch.keys.where(['startup_id', 'project_id', 'priority', 'planned_start', 'labels'].contains), isEmpty);
    expect(tester.takeException(), isNull);
  });

  test('a startup task follows the server rules for status and done', () {
    final task = Entry.fromJson({'id': 't', 'kind': 'task', 'title': 'x', 'startup_id': 's1', 'project_id': 'p1', 'work_status': 'in_progress', 'rrule': 'FREQ=DAILY', 'start_date': '2026-12-09', 'version': 1});
    final done = task.applyPatch({'completed': true});
    expect(done.workStatus, 'completed');
    expect(done.repeats, isTrue); // the server hands the repeat to the next copy
    expect(done.applyPatch({'completed': false}).workStatus, 'todo');
    expect(task.applyPatch({'work_status': 'completed'}).isDone, isTrue);
    final dropped = task.applyPatch({'work_status': 'cancelled'});
    expect(dropped.isDone, isTrue);
    expect(dropped.repeats, isFalse);
    expect(task.applyPatch({'startup_id': 's2'}).projectId, isNull);
    expect(task.applyPatch({'startup_id': null}).workStatus, isNull);
    final personal = Entry.fromJson({'id': 'u', 'kind': 'task', 'title': 'y', 'version': 1}).applyPatch({'completed': true});
    expect(personal.workStatus, isNull);
    expect(personal.isDone, isTrue);
    expect(Entry.fromJson(task.toJson()).toJson(), task.toJson());
  });

  testWidgets('every section of a startup opens and fits a small phone', (tester) async {
    final app = await _start(tester, (a) => HqHomeScreen(api: a.api, planner: a.planner, sync: a.sync));
    await _openStartup(tester);
    await _scrollTo(tester, find.text('Met the mentor'));

    for (final (tab, shows) in [
      ('Projects', 'New project'),
      ('Tasks', 'New task'),
      ('Customers', 'Asha'),
      ('Opportunities', 'No opportunities yet.'),
      ('Experiments', 'No experiments yet.'),
      ('Documents', 'Add document'),
      ('Decisions', 'No decisions yet.'),
      ('Roadmap', 'SHORT TERM'),
      ('Metrics', 'Weekly users'),
      ('Money', 'New money record'),
    ]) {
      await _tab(tester, tab);
      expect(find.text(shows), findsOneWidget, reason: tab);
      expect(tester.takeException(), isNull, reason: tab);
    }
    // One total per currency, never added together.
    expect(find.byType(HqMoneyCard), findsNWidgets(2));

    await _tab(tester, 'Documents');
    await _tap(tester, find.byTooltip('Pin'));
    expect(app.server.sent['PATCH /v1/hq/links/l1']!.single, {'pinned': true});
    await _tap(tester, find.byTooltip('More'));
    await _tap(tester, find.text('Detach'));
    expect(app.server.calls, isNot(contains('DELETE /v1/hq/links/l1')));
    await _tap(tester, find.widgetWithText(FilledButton, 'Detach'));
    expect(app.server.calls, contains('DELETE /v1/hq/links/l1'));

    await _tab(tester, 'Customers');
    await _tap(tester, find.text('Asha'));
    await _tap(tester, find.widgetWithText(FloatingActionButton, 'Log a conversation'));
    await tester.enterText(find.byKey(const ValueKey('hq-summary')), 'Wants a pilot');
    await _tap(tester, find.text('Save'));
    final talk = app.server.sent['POST /v1/hq/interactions']!.single;
    expect(talk.keys.toSet(), {'id', 'customer_id', 'type', 'happened_at', 'summary'});
    expect(talk['customer_id'], 'c1');
    expect(tester.takeException(), isNull);
  });

  testWidgets('the one editor draws every record type, new and filled', (tester) async {
    late _App app;
    app = await _start(tester, (a) => const SizedBox());
    final env = app.env;
    for (final resource in env.schema.resources.values) {
      final filled = HqRecord({
        'id': 'x',
        'version': 1,
        for (final f in resource.fields)
          f.key: switch (f.type) {
            'number' || 'integer' => 12,
            'date' => '2026-12-09',
            'datetime' => '2026-12-09T10:00:00Z',
            'urls' => ['https://example.com/$_long'.replaceAll(' ', '-')],
            'url' => 'https://example.com',
            'currency' => 'INR',
            'select' => f.options.last.value,
            'ref' || 'image' => 'gone',
            _ => _long,
          },
      });
      for (final record in [null, filled]) {
        await tester.pumpWidget(MaterialApp(key: ValueKey('${resource.key}-${record == null}'), theme: AppTheme.light(), home: HqEditor(env: env, resource: resource, record: record)));
        await _settle(tester);
        expect(find.text('Save'), findsOneWidget, reason: resource.key);
        await tester.drag(find.byType(SingleChildScrollView).first, const Offset(0, -3000));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: resource.key);
      }
    }
  });

  test('only web links count as links', () {
    expect(isHttpLink('https://example.com/a'), isTrue);
    for (final bad in ['javascript:alert(1)', 'file:///etc/passwd', 'intent://x', 'example.com', 'https://']) {
      expect(isHttpLink(bad), isFalse, reason: bad);
    }
  });
}
