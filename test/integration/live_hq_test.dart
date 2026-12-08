// Runs the phone's Startup HQ code against a running DumpBox API and Supabase.
// Skipped unless the same variables as live_api_test.dart are set.
import 'dart:convert';
import 'dart:io';

import 'package:dumpbox/src/api.dart';
import 'package:dumpbox/src/hq/hq_models.dart';
import 'package:dumpbox/src/planner/planner_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final env = Platform.environment;
final apiBase = env['DUMPBOX_API'];
final sbUrl = env['SUPABASE_URL'];
final pub = env['SUPABASE_PUBLISHABLE_KEY'];
final secret = env['SUPABASE_SECRET_KEY'];

Future<String> _token() async {
  final email = 'flutter-hq-${DateTime.now().microsecondsSinceEpoch}@test.dev';
  const password = 'flutter-test-password-123';
  final created = await http.post(
    Uri.parse('$sbUrl/auth/v1/admin/users'),
    headers: {'apikey': secret!, 'authorization': 'Bearer $secret', 'content-type': 'application/json'},
    body: jsonEncode({'email': email, 'password': password, 'email_confirm': true}),
  );
  expect(created.statusCode, lessThan(300), reason: created.body);
  final res = await http.post(
    Uri.parse('$sbUrl/auth/v1/token?grant_type=password'),
    headers: {'apikey': pub!, 'content-type': 'application/json'},
    body: jsonEncode({'email': email, 'password': password}),
  );
  return (jsonDecode(res.body) as Map<String, dynamic>)['access_token'] as String;
}

/// Field types the phone's editor knows how to draw.
const _drawn = {'string', 'text', 'select', 'ref', 'date', 'datetime', 'number', 'integer', 'currency', 'url', 'urls', 'image'};

void main() {
  final skip = (apiBase == null || sbUrl == null || pub == null || secret == null) ? 'live API env not set' : null;
  sqfliteFfiInit();

  test('Startup HQ: every record type, documents, notes and tasks through the real API', () async {
    final token = await _token();
    final api = ApiClient(tokenProvider: () async => token, baseUrl: apiBase);

    final schema = await api.hqSchema();
    for (final r in schema.resources.values) {
      for (final f in r.fields) {
        expect(_drawn, contains(f.type), reason: '${r.key}.${f.key}');
      }
    }

    // One of every record type, filling only what the server says is required.
    const order = ['startups', 'projects', 'milestones', 'customers', 'interactions', 'opportunities', 'experiments', 'decisions', 'metrics', 'metric-values', 'finance'];
    expect(schema.resources.keys.toSet(), order.toSet(), reason: 'a record type the phone test does not know');
    final made = <String, HqRecord>{};
    for (final key in order) {
      final r = schema.of(key);
      final body = <String, dynamic>{
        if (key != 'startups' && key != 'interactions' && key != 'metric-values') 'startup_id': made['startups']!.id,
        for (final f in r.fields)
          if (f.required && f.key != 'startup_id')
            f.key: switch (f.type) {
              'ref' => made[f.ref!]!.id,
              'number' || 'integer' => 5,
              'date' => '2026-12-09',
              'datetime' => DateTime.now().toUtc().toIso8601String(),
              'select' => f.defaultValue ?? f.options.first.value,
              _ => 'Phone ${r.label}',
            },
      };
      made[key] = (await api.hqCreate(key, body)).record;
      final listed = await api.hqList(key, {if (key != 'startups') 'startup_id': made['startups']!.id});
      expect(listed.map((x) => x.id), contains(made[key]!.id), reason: key);
      expect((await api.hqRecord(key, made[key]!.id)).id, made[key]!.id, reason: key);
    }

    final startup = made['startups']!;
    final renamed = await api.hqUpdate('startups', startup.id, {'name': 'Phone venture', 'status': 'active'}, startup.version);
    expect(renamed.text('status'), 'active');
    await expectLater(api.hqUpdate('startups', startup.id, {'name': 'stale'}, startup.version), throwsA(isA<ApiException>()));

    final overview = await api.hqOverview();
    expect(overview.count('startups', 'total'), 1);
    expect(overview.count('customers', 'total'), 1);
    expect(overview.money.single.currency, 'INR');
    overview.attention;
    overview.priorities(schema);
    expect(await api.hqSearch('Phone venture'), isNotEmpty);

    final item = await api.createItem({'type': 'note', 'body': 'Phone evidence', 'source': 'android'});
    final target = {'experiment_id': made['experiments']!.id};
    expect(await api.hqAttach(itemId: item.id, startupId: startup.id, category: schema.linkCategories.first.value, target: target), isTrue);
    final link = (await api.hqLinks(startup.id, target)).single;
    expect(link.itemId, item.id);
    expect(link.attachedTo, isNotNull);
    await api.hqLinkUpdate(link.id, pinned: true);
    expect((await api.hqLinks(startup.id)).single.pinned, isTrue);
    await api.hqDetach(link.id);
    expect(await api.hqLinks(startup.id), isEmpty);

    await api.hqComment(startup.id, 'Seen on the phone', entity: 'customer', entityId: made['customers']!.id);
    final notes = await api.hqActivity(startup.id, made['customers']!.id);
    expect(notes.map((a) => a.summary), contains('Seen on the phone'));

    // A task made on the phone travels through the planner's own sync.
    final dir = await Directory.systemTemp.createTemp('dumpbox-live-hq');
    final planner = PlannerEngine(store: await PlannerStore.open('${dir.path}/p.db', factory: databaseFactoryFfiNoIsolate), api: api);
    await planner.init();
    await planner.sync();
    final task = await planner.create({'kind': 'task', 'title': 'Phone task', 'startup_id': startup.id, 'project_id': made['projects']!.id, 'priority': 'high'});
    await planner.sync();
    final synced = planner.byId(task.id)!;
    expect(synced.version, greaterThan(0), reason: planner.failureFor(task.id) ?? planner.lastError);
    expect(synced.startupId, startup.id);
    expect(synced.workStatus, 'todo');
    await planner.toggleDone(synced);
    await planner.sync();
    expect(planner.byId(task.id)!.workStatus, 'completed');

    await api.hqDelete('startups', startup.id);
    expect(await api.hqList('customers'), isEmpty);
    await api.hqRestore('startups', startup.id);
    expect(await api.hqList('customers'), hasLength(1));

    planner.dispose();
    await dir.delete(recursive: true);
  }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));
}
