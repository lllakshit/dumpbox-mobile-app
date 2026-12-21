import 'dart:convert';
import 'dart:io';

import 'package:dumpbox/src/agents/agents_models.dart';
import 'package:dumpbox/src/agents/ui/agents_screen.dart';
import 'package:dumpbox/src/api.dart';
import 'package:dumpbox/src/local_store.dart';
import 'package:dumpbox/src/planner/planner_engine.dart';
import 'package:dumpbox/src/planner/planner_models.dart';
import 'package:dumpbox/src/planner/recurrence.dart';
import 'package:dumpbox/src/sync_engine.dart';
import 'package:dumpbox/src/ui/browse_screen.dart';
import 'package:dumpbox/src/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _long = 'A very long agent update title that keeps going so that it must wrap or be cut on a small phone screen';

/// The /v1/agents API as the web app's server answers it, plus the planner calls the screens make.
class _Server {
  final calls = <String>[];
  final sent = <String, List<Map<String, dynamic>>>{};
  late final String today = todayLocal();
  bool approved = false;
  bool conflictOnce = false;
  int jobVersion = 3;

  http.Response _json(Object body, [int status = 200]) => http.Response.bytes(utf8.encode(jsonEncode(body)), status, headers: {'content-type': 'application/json'});

  Map<String, dynamic> get _job => {
        'id': 'j1',
        'name': 'Startup grants',
        'query_prompt': 'New government grants for early-stage startups in India',
        'schedule_cron': '30 7 * * 1-5',
        'timezone': 'Asia/Kolkata',
        'is_active': true,
        'last_summary': 'Knows about the Startup India seed fund.',
        'last_run_at': '2026-12-20T02:00:00Z',
        'next_run_at': '2026-12-22T02:00:00Z',
        'run_requested_at': null,
        'running_since': null,
        'version': jobVersion,
        'created_at': '2026-12-01T00:00:00Z',
        'updated_at': '2026-12-20T02:00:00Z',
      };

  List<Map<String, dynamic>> get _briefs => [
        {
          'id': 'b1',
          'job_id': 'j1',
          'run_id': 'r1',
          'title': _long,
          'summary_md': '**Two grants** opened this week.\n- Seed fund round 4 <b>closes</b> 10 Jan\n- State scheme',
          'sources': [
            {'url': 'https://example.gov/grants', 'title': 'Grants portal'},
            {'url': 'javascript:alert(1)', 'title': 'Bad link'},
          ],
          'is_read': false,
          'created_at': '2026-12-21T02:30:00Z',
          'proposals': [
            {
              'id': 'p1',
              'brief_id': 'b1',
              'kind': 'event',
              'title': 'Seed fund deadline',
              'payload': {'date': '2027-01-10', 'notes': 'Apply before noon'},
              'status': approved ? 'approved' : 'pending',
              'created_at': '2026-12-21T02:30:00Z',
            },
          ],
        },
      ];

  Future<http.Response> handle(http.Request req) async {
    final path = req.url.path;
    final key = '${req.method} $path';
    calls.add(key);
    final body = req.body.isEmpty ? <String, dynamic>{} : jsonDecode(req.body) as Map<String, dynamic>;
    if (req.method != 'GET') sent.putIfAbsent(key, () => []).add(body);

    if (key == 'GET /v1/agents/jobs') {
      return _json({
        'jobs': [
          _job,
          {'id': 'j2', 'name': 'Rent prices', 'query_prompt': 'Rent in Goa', 'schedule_cron': '0 */6 * * *', 'timezone': 'Asia/Kolkata', 'is_active': false, 'version': 1, 'new_field': 1},
        ],
      });
    }
    if (key == 'GET /v1/agents/briefs') return _json({'briefs': _briefs});
    if (key == 'GET /v1/agents/digest') {
      return _json({
        'today': today,
        'digest': {'id': 'd1', 'digest_date': today, 'headline': 'Two grants opened; one deadline to approve', 'is_read': false, 'brief_ids': ['b1'], 'proposal_ids': ['p1']},
        'unread_briefs': 1,
        'pending_proposals': 1,
      });
    }
    if (key == 'POST /v1/agents/digest') return _json({'ok': true});
    if (key == 'POST /v1/agents/proposals/p1/approve') {
      approved = true;
      return _json({'proposal': {..._briefs.first['proposals'][0] as Map<String, dynamic>, 'status': 'approved'}, 'entry': {'id': 'e9'}, 'created': true});
    }
    if (key == 'PATCH /v1/agents/jobs/j1') {
      if (conflictOnce) {
        conflictOnce = false;
        jobVersion = 4;
        return _json({'error': {'code': 'conflict', 'message': 'Changed elsewhere'}}, 409);
      }
      return _json({'job': {..._job, ...body, 'version': jobVersion + 1}});
    }
    if (key == 'POST /v1/agents/jobs') {
      if ((body['schedule_cron'] as String).startsWith('*/5')) return _json({'error': {'code': 'bad_request', 'message': 'An agent can run at most once an hour'}}, 400);
      return _json({'job': {..._job, ...body, 'id': 'j3', 'version': 1}}, 201);
    }
    if (key == 'GET /v1/agents/jobs/j1/runs') {
      return _json({
        'runs': [
          {'id': 'r1', 'job_id': 'j1', 'status': 'updated', 'urls_checked': 12, 'urls_new': 3, 'delta_detected': true, 'started_at': '2026-12-21T02:00:00Z'},
          {'id': 'r0', 'job_id': 'j1', 'status': 'mystery', 'urls_checked': 4, 'urls_new': 0, 'delta_detected': false, 'started_at': '2026-12-20T02:00:00Z'},
        ],
      });
    }

    if (path == '/v1/planner/changes') {
      return _json({
        'entries': [
          {'id': 't1', 'kind': 'task', 'title': 'Pay the GST', 'all_day': true, 'start_date': addDays(today, -1), 'version': 1, 'list_id': 'my-tasks'},
          {'id': 't2', 'kind': 'task', 'title': 'Not yet', 'all_day': true, 'start_date': addDays(today, 3), 'version': 1, 'list_id': 'my-tasks'},
          {'id': 'ev1', 'kind': 'event', 'title': 'Investor call', 'all_day': true, 'start_date': today, 'end_date': today, 'version': 1, 'list_id': 'cal'},
          if (approved) {'id': 'e9', 'kind': 'event', 'title': 'Seed fund deadline', 'all_day': true, 'start_date': '2027-01-10', 'version': 1, 'list_id': 'cal'},
        ],
        'lists': [
          {'id': 'my-tasks', 'kind': 'tasks', 'name': 'My Tasks', 'is_default': true},
          {'id': 'cal', 'kind': 'calendar', 'name': 'Calendar', 'is_default': true},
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

class _App {
  _App(this.server, this.api, this.planner, this.sync);
  final _Server server;
  final ApiClient api;
  final PlannerEngine planner;
  final SyncEngine sync;
}

Future<_App> _start(WidgetTester tester, Widget Function(_App app) home) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final server = _Server();
  final api = ApiClient(tokenProvider: () async => 'tok', baseUrl: 'https://x.test', client: MockClient(server.handle));
  late _App app;
  await tester.runAsync(() async {
    sqfliteFfiInit();
    final dir = await Directory.systemTemp.createTemp('agents-ui');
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

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pumpAndSettle();
  }
}

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await _settle(tester);
}

void main() {
  setUpAll(() => initTimeZones('Asia/Kolkata'));

  group('models', () {
    test('a job, with missing optional fields and unknown extra ones', () {
      final j = AgentJob.fromJson({'id': 'j1', 'name': 'Grants', 'query_prompt': 'x', 'schedule_cron': '0 7 * * *', 'is_active': false, 'surprise': {'a': 1}});
      expect(j.timezone, 'Asia/Kolkata');
      expect(j.isActive, isFalse);
      expect(j.version, 1);
      expect(j.lastRunAt, isNull);
      expect(j.runRequestedAt, isNull);
      final full = AgentJob.fromJson({'id': 'j', 'version': 7, 'next_run_at': '2026-12-22T02:00:00Z', 'run_requested_at': '2026-12-21T02:00:00Z', 'last_summary': ''});
      expect(full.version, 7);
      expect(full.nextRunAt!.toUtc(), DateTime.utc(2026, 12, 22, 2));
      expect(full.runRequestedAt, isNotNull);
      expect(full.lastSummary, isNull);
      expect(AgentJob.fromJson(const {}).id, '');
    });

    test('runs: unknown status is shown, never a crash', () {
      expect(AgentRun.fromJson({'id': 'r', 'status': 'quiet', 'urls_checked': 3}).statusLabel, 'Quiet: nothing new');
      final odd = AgentRun.fromJson({'id': 'r', 'status': 'throttled', 'urls_checked': '5', 'urls_new': null});
      expect(odd.statusLabel, 'Throttled');
      expect(odd.urlsChecked, 5);
      expect(odd.urlsNew, 0);
      expect(AgentRun.fromJson(const {}).statusLabel, 'Unknown');
    });

    test('briefs keep only sources with a URL; proposals read their payload defensively', () {
      final b = AgentBrief.fromJson({
        'id': 'b',
        'job_id': 'j',
        'title': 'T',
        'summary_md': 'S',
        'sources': [
          {'url': 'https://a.test', 'title': null},
          {'title': 'no url'},
          'junk',
        ],
        'is_read': 1,
        'proposals': [
          {'id': 'p', 'brief_id': 'b', 'kind': 'meeting', 'title': 'Call', 'payload': {'date': '10/01/2027', 'time': '9am', 'notes': 'n'}},
          {'id': 'q', 'kind': 'event', 'title': 'E', 'payload': null, 'status': 'approved'},
        ],
      });
      expect(b.sources.map((s) => s.url), ['https://a.test']);
      expect(b.isRead, isFalse);
      final p = b.proposals.first;
      expect(p.kind, 'task');
      expect(p.date, isNull);
      expect(p.time, isNull);
      expect(p.notes, 'n');
      expect(p.isPending, isTrue);
      expect(b.proposals.last.isEvent, isTrue);
      expect(b.proposals.last.isPending, isFalse);
      expect(AgentBrief.fromJson({'proposals': 'nope', 'sources': 3}).proposals, isEmpty);
    });

    test('digest: headline only when it is today’s, else counts', () {
      final d = AgentDigest.fromJson({
        'today': '2026-12-21',
        'digest': {'id': 'd', 'digest_date': '2026-12-21', 'headline': 'Two grants', 'is_read': false},
        'unread_briefs': 2,
      });
      expect(digestLine(d, unread: 2, pending: 1), 'Two grants');
      final old = AgentDigest.fromJson({'today': '2026-12-22', 'digest': {'id': 'd', 'digest_date': '2026-12-21', 'headline': 'Two grants'}});
      expect(old.current, isNull);
      expect(digestLine(old, unread: 1, pending: 2), '1 new update, 2 suggestions to approve');
      expect(digestLine(AgentDigest.fromJson({'today': 'x', 'digest': null}), unread: 3, pending: 1), '3 new updates, 1 suggestion to approve');
      expect(digestLine(null, unread: 0, pending: 0), 'Nothing new from your agents');
    });

    test('summary text: bullets, headings and bold; HTML stays as plain text', () {
      final lines = parseSummary('## News\n**Big** change in <b>rules</b>\n\n- one **two** three\n* star bullet');
      expect(lines.length, 4);
      expect(lines[0].heading, isTrue);
      expect(lines[0].text, 'News');
      expect(lines[1].runs.first.bold, isTrue);
      expect(lines[1].text, 'Big change in <b>rules</b>');
      expect(lines[2].bullet, isTrue);
      expect([for (final r in lines[2].runs) (r.text, r.bold)], [('one ', false), ('two', true), (' three', false)]);
      expect(lines[3].bullet, isTrue);
    });
  });

  group('schedules', () {
    test('presets build the same cron as the web', () {
      expect([for (final p in cronPresets) p.cron('07:30')], ['30 7 * * *', '30 7 * * 1-5', '30 7 * * 1', '0 */6 * * *', '0 */12 * * *']);
      expect(cronAt('9:05', '*'), '5 9 * * *');
      expect(cronAt('', '1'), '0 7 * * 1');
      expect(cronTime('30 7 * * 1-5'), '07:30');
      expect(cronTime('0 */6 * * *'), isNull);
      expect(cronPresetIndex('30 7 * * 1-5', '07:30'), 1);
      expect(cronPresetIndex('0 */12 * * *', '07:30'), 4);
      expect(cronPresetIndex('15 3 1 * *', '03:15'), -1);
    });

    test('descriptions', () {
      expect(describeCron('30 7 * * *'), 'Every day at 07:30');
      expect(describeCron('0 9 * * 1-5'), 'Weekdays at 09:00');
      expect(describeCron('0 9 * * 1'), 'Every Mon at 09:00');
      expect(describeCron('0 9 * * 1,3'), 'Mon, Wed at 09:00');
      expect(describeCron('0 */6 * * *'), 'Every 6 hours');
      expect(describeCron('15 3 1 * *'), '15 3 1 * *');
      expect(cronShapeProblem('0 7 * *'), isNotNull);
      expect(cronShapeProblem('0 7 * * *'), isNull);
    });
  });

  group('approve body', () {
    final p = AgentProposal.fromJson({'id': 'p', 'kind': 'event', 'title': 'Seed fund deadline', 'payload': {'date': '2027-01-10'}});

    test('edited values are sent; an empty title keeps the suggested one', () {
      expect(approveBody(p, kind: 'event', title: '  ', date: '2027-01-10', time: '09:30', timeZone: 'Asia/Kolkata'),
          {'kind': 'event', 'title': 'Seed fund deadline', 'date': '2027-01-10', 'time': '09:30', 'time_zone': 'Asia/Kolkata'});
      expect(approveBody(p, kind: 'task', title: ' Apply ', date: null, time: null, timeZone: 'Europe/London'),
          {'kind': 'task', 'title': 'Apply', 'date': null, 'time': null, 'time_zone': 'Europe/London'});
    });

    test('a time without a date is not sent; unknown kinds become tasks', () {
      final b = approveBody(p, kind: 'other', title: 'x', date: '', time: '10:00', timeZone: 'Asia/Kolkata');
      expect(b['kind'], 'task');
      expect(b['date'], isNull);
      expect(b['time'], isNull);
    });
  });

  test('due tasks: today and overdue, open, not subtasks', () {
    Entry t(String id, String date, {bool done = false, String? parent}) => Entry.fromJson({
          'id': id,
          'kind': 'task',
          'title': id,
          'start_date': date,
          'parent_id': parent,
          'completed_at': done ? '2026-12-20T00:00:00Z' : null,
          'created_at': '2026-12-01T00:00:00Z',
        });
    final list = agentsDueTasks([t('late', '2026-12-19'), t('today', '2026-12-21'), t('later', '2026-12-22'), t('done', '2026-12-20', done: true), t('sub', '2026-12-20', parent: 'late')], '2026-12-21');
    expect(list.map((e) => e.id), ['late', 'today']);
  });

  testWidgets('Browse has Agents and Graph cards next to Startup HQ', (tester) async {
    await _start(tester, (a) => BrowseScreen(engine: a.sync, planner: a.planner));
    final hq = tester.getTopLeft(find.text('Startup HQ')).dy;
    final agents = tester.getTopLeft(find.text('Agents')).dy;
    final graph = tester.getTopLeft(find.text('Graph')).dy;
    expect(hq < agents && agents < graph, isTrue);
    expect(graph, lessThan(tester.getTopLeft(find.text('SMART VIEWS')).dy));
    await _tap(tester, find.text('Agents'));
    expect(find.text('Good morning'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Today: digest, approve an edited suggestion, then tasks and events from the planner', (tester) async {
    final app = await _start(tester, (a) => AgentsScreen(api: a.api, planner: a.planner));
    expect(find.text('Two grants opened; one deadline to approve'), findsOneWidget);
    expect(find.textContaining('Nothing goes on your calendar or task list until you approve it.'), findsOneWidget);
    // Shown, so marked seen (once).
    expect(app.server.sent['POST /v1/agents/digest'], [
      {'id': 'd1'},
    ]);
    expect(find.text('Pay the GST'), findsOneWidget);
    expect(find.textContaining('overdue'), findsOneWidget);
    expect(find.text('Not yet'), findsNothing);
    expect(find.text('Investor call'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, 'Seed fund deadline'), 'Apply for the seed fund');
    await _tap(tester, find.text('Approve'));
    expect(app.server.sent['POST /v1/agents/proposals/p1/approve']!.single,
        {'kind': 'event', 'title': 'Apply for the seed fund', 'date': '2027-01-10', 'time': null, 'time_zone': 'Asia/Kolkata'});
    expect(find.text('Added to your calendar'), findsOneWidget);
    // The planner fetched the new entry through its own sync.
    expect(app.planner.byId('e9'), isNotNull);
    expect(find.text('No suggestions waiting.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an event needs a date before it is approved', (tester) async {
    final app = await _start(tester, (a) => AgentsScreen(api: a.api, planner: a.planner));
    await _tap(tester, find.byTooltip('Clear date'));
    await _tap(tester, find.text('Approve'));
    expect(find.text('Pick a date for this event'), findsOneWidget);
    expect(app.server.sent['POST /v1/agents/proposals/p1/approve'], isNull);
  });

  testWidgets('Updates: summary as text, only web links, delete asks first', (tester) async {
    final app = await _start(tester, (a) => AgentsScreen(api: a.api, planner: a.planner, initialTab: 1));
    expect(find.text('Mark all read'), findsOneWidget);
    expect(find.text(_long), findsOneWidget);
    expect(find.textContaining('Startup grants · '), findsOneWidget);
    expect(find.textContaining('<b>closes</b>'), findsOneWidget);
    expect(find.text('Grants portal'), findsOneWidget);
    expect(find.text('Bad link'), findsNothing);

    await _tap(tester, find.text('Mark all read'));
    expect(app.server.sent['PATCH /v1/agents/briefs'], [
      {'is_read': true},
    ]);

    await _tap(tester, find.byTooltip('Delete update'));
    expect(find.textContaining('Tasks already added stay.'), findsOneWidget);
    await _tap(tester, find.text('Cancel'));
    expect(app.server.calls, isNot(contains('DELETE /v1/agents/briefs/b1')));

    await _tap(tester, find.byTooltip('Mark read'));
    expect(app.server.sent['PATCH /v1/agents/briefs/b1'], [
      {'is_read': true},
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Agents: rows, paused badge, run history, and an edit that clashes reloads', (tester) async {
    final app = await _start(tester, (a) => AgentsScreen(api: a.api, planner: a.planner, initialTab: 2));
    expect(find.text('AGENTS (2 OF 20)'), findsOneWidget);
    expect(find.text('Weekdays at 07:30 · Asia/Kolkata'), findsOneWidget);
    expect(find.text('Every 6 hours · Asia/Kolkata'), findsOneWidget);
    expect(find.text('Paused'), findsOneWidget);
    expect(find.textContaining('next not running'), findsOneWidget);
    // Run now is off for the paused agent.
    final runButtons = tester.widgetList<TextButton>(find.ancestor(of: find.text('Run now'), matching: find.byWidgetPredicate((w) => w is TextButton))).toList();
    expect(runButtons.map((b) => b.onPressed != null), [true, false]);

    await _tap(tester, find.text('Run history').first);
    expect(find.text('12 pages checked, 3 new'), findsOneWidget);
    expect(find.textContaining('Mystery'), findsOneWidget);

    await _tap(tester, find.text('Edit').first);
    expect(find.text('Edit agent'), findsOneWidget);
    expect(find.textContaining('Only this instruction and public web pages are sent to the AI.'), findsOneWidget);
    expect(find.text('Weekdays at 07:30 (Asia/Kolkata). Runs start within about 30 minutes of that time.'), findsOneWidget);
    await _tap(tester, find.text('Every 6 hours'));
    app.server.conflictOnce = true;
    await _tap(tester, find.text('Save').first);
    expect(find.textContaining('changed somewhere else'), findsOneWidget);
    // Reloaded: the old schedule is back.
    expect(find.text('Weekdays at 07:30 (Asia/Kolkata). Runs start within about 30 minutes of that time.'), findsOneWidget);
    await _tap(tester, find.text('Every 6 hours'));
    await _tap(tester, find.text('Save').first);
    expect(app.server.sent['PATCH /v1/agents/jobs/j1'], [
      {'name': 'Startup grants', 'query_prompt': 'New government grants for early-stage startups in India', 'schedule_cron': '0 */6 * * *', 'timezone': 'Asia/Kolkata', 'version': 3},
      {'name': 'Startup grants', 'query_prompt': 'New government grants for early-stage startups in India', 'schedule_cron': '0 */6 * * *', 'timezone': 'Asia/Kolkata', 'version': 4},
    ]);
    expect(find.text('Agent saved'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a new agent: the server’s 400 message shows in the editor', (tester) async {
    final app = await _start(tester, (a) => AgentsScreen(api: a.api, planner: a.planner, initialTab: 2));
    await _tap(tester, find.text('New agent'));
    await tester.enterText(find.byKey(const ValueKey('agent-name')), 'Too often');
    await tester.enterText(find.byKey(const ValueKey('agent-prompt')), 'Check prices');
    await _tap(tester, find.text('Custom (cron)'));
    await tester.enterText(find.byKey(const ValueKey('agent-cron')), '*/5 * * * *');
    await _tap(tester, find.text('Create agent'));
    expect(find.text('An agent can run at most once an hour'), findsOneWidget);
    expect(app.server.sent['POST /v1/agents/jobs']!.single, {'name': 'Too often', 'query_prompt': 'Check prices', 'schedule_cron': '*/5 * * * *', 'timezone': 'Asia/Kolkata'});
    expect(tester.takeException(), isNull);
  });
}
