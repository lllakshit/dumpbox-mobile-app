import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:dumpbox/src/api.dart';
import 'package:dumpbox/src/graph/force_layout.dart';
import 'package:dumpbox/src/graph/graph_models.dart';
import 'package:dumpbox/src/graph/ui/graph_screen.dart';
import 'package:dumpbox/src/local_store.dart';
import 'package:dumpbox/src/planner/planner_engine.dart';
import 'package:dumpbox/src/planner/recurrence.dart';
import 'package:dumpbox/src/sync_engine.dart';
import 'package:dumpbox/src/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Map<String, dynamic> _graphJson() => {
      'nodes': [
        {'id': 'item:n1', 'type': 'note', 'label': 'Pitch deck notes', 'at': '2026-12-01T00:00:00Z'},
        {'id': 'item:n2', 'type': 'note', 'label': 'Investor list', 'archived': true},
        {'id': 'item:a1', 'type': 'attachment', 'label': 'deck.pdf'},
        {'id': 'tag:t1', 'type': 'tag', 'label': '#fundraise', 'color': '#ff0000'},
        {'id': 'entry:k1', 'type': 'task', 'label': 'Send the deck', 'done': true, 'date': '2026-12-20'},
        {'id': 'entry:e1', 'type': 'event', 'label': 'Investor call', 'date': '2026-12-22'},
        {'id': 'brief:b1', 'type': 'brief', 'label': 'Two grants opened', 'unread': true},
        {'id': 'ghost:Roadmap', 'type': 'ghost', 'label': 'Roadmap'},
        {'id': 'item:lonely', 'type': 'note', 'label': 'Lonely note'},
        {'id': 'x:1', 'type': 'hologram', 'label': 'From the future'},
        {'id': 'item:n1', 'type': 'note', 'label': 'Duplicate id'},
        {'type': 'note', 'label': 'No id'},
      ],
      'links': [
        {'source': 'item:n1', 'target': 'tag:t1', 'relation': 'tagged'},
        {'source': 'item:n1', 'target': 'ghost:Roadmap', 'relation': 'mentions'},
        {'source': 'item:a1', 'target': 'item:n1', 'relation': 'attached_to'},
        {'source': 'entry:k1', 'target': 'item:n1', 'relation': 'spawned_from'},
        {'source': 'entry:e1', 'target': 'brief:b1', 'relation': 'spawned_from'},
        {'source': 'item:n2', 'target': 'tag:t1', 'relation': 'tagged'},
        {'source': 'x:1', 'target': 'item:n2', 'relation': 'teleported'},
        {'source': 'item:n1', 'target': 'item:missing', 'relation': 'mentions'},
        {'source': 'item:n1', 'target': 'item:n1', 'relation': 'mentions'},
        {'source': 'item:n1'},
      ],
      'truncated': true,
      'extra': 'ignored',
    };

Set<String> _ids(GraphViewData v) => {for (final n in v.nodes) n.id};

void main() {
  setUpAll(() => initTimeZones('Asia/Kolkata'));

  group('parsing', () {
    test('unknown types and fields, duplicates and broken rows never crash', () {
      final d = GraphData.fromJson(_graphJson());
      expect(d.nodes.length, 10);
      expect(d.truncated, isTrue);
      final odd = d.nodes.firstWhere((n) => n.id == 'x:1');
      expect(odd.type, GraphNodeType.other);
      expect(d.nodes.firstWhere((n) => n.id == 'item:n1').label, 'Pitch deck notes');
      expect(d.links.length, 9);
      expect(d.links.firstWhere((l) => l.source == 'x:1').relation, 'teleported');
      final tag = d.nodes.firstWhere((n) => n.type == GraphNodeType.tag);
      expect(tag.rawId, 't1');
      expect(tag.argb, 0xFFFF0000);
      expect(GraphNode.fromJson({'id': 'tag:x', 'type': 'tag', 'color': 'red'}).argb, graphColors[GraphNodeType.tag]);
      expect(GraphNode.fromJson({'id': 'ghost:a:b', 'type': 'ghost'}).rawId, 'a:b');
      expect(GraphData.fromJson(const {}).nodes, isEmpty);
      expect(GraphData.fromJson({'nodes': 'nope', 'links': 7}).links, isEmpty);
    });

    test('settings survive a round trip; bad or out-of-range values fall back', () {
      const s = GraphSettings(showTags: false, existingOnly: true, hidden: {GraphNodeType.brief}, labelZoom: 2.2, arrows: true, repel: 120);
      final back = GraphSettings.decode(s.encode());
      expect(back.showTags, isFalse);
      expect(back.existingOnly, isTrue);
      expect(back.hidden, {GraphNodeType.brief});
      expect(back.labelZoom, 2.2);
      expect(back.arrows, isTrue);
      expect(back.repel, 120);
      final bad = GraphSettings.decode(jsonEncode({'repel': 99999, 'center': 'x', 'hidden': ['nope', 'tag'], 'arrows': 'yes'}));
      expect(bad.repel, 400);
      expect(bad.center, 0.08);
      expect(bad.hidden, {GraphNodeType.tag});
      expect(bad.arrows, isFalse);
      expect(GraphSettings.decode('{not json').repel, 60);
      expect(GraphSettings.decode(null).showOrphans, isTrue);
    });
  });

  group('filters', () {
    final data = GraphData.fromJson(_graphJson());

    test('everything on: links only between shown nodes, no self links', () {
      final v = buildGraphView(data, const GraphSettings());
      expect(v.nodes.length, 10);
      expect(v.links.length, 7);
      expect(v.degree[v.index['item:n1']!], 4);
      expect(v.degree[v.index['item:lonely']!], 0);
      expect(v.neighbours[v.index['entry:e1']!], {v.index['brief:b1']!});
    });

    test('orphans off hides nodes left without links after the other filters', () {
      final v = buildGraphView(data, const GraphSettings(showOrphans: false));
      expect(_ids(v), isNot(contains('item:lonely')));
      expect(_ids(v), contains('item:n1'));
      // With briefs hidden, the event has nothing left to link to.
      final w = buildGraphView(data, const GraphSettings(showOrphans: false, hidden: {GraphNodeType.brief}));
      expect(_ids(w), isNot(contains('entry:e1')));
    });

    test('existing / active only hides ghosts, archived captures and done tasks', () {
      final v = buildGraphView(data, const GraphSettings(existingOnly: true));
      expect(_ids(v).intersection({'ghost:Roadmap', 'item:n2', 'entry:k1'}), isEmpty);
      expect(v.degree[v.index['item:n1']!], 2);
    });

    test('group toggles, and the Tags / Attachments switches', () {
      final v = buildGraphView(data, const GraphSettings(hidden: {GraphNodeType.note}));
      expect(v.nodes.where((n) => n.type == GraphNodeType.note), isEmpty);
      expect(v.links.length, 1);
      final noTags = buildGraphView(data, const GraphSettings(showTags: false, showAttachments: false));
      expect(noTags.nodes.where((n) => n.type == GraphNodeType.tag || n.type == GraphNodeType.attachment), isEmpty);
      expect(const GraphSettings().withGroup(GraphNodeType.task, false).withGroup(GraphNodeType.task, true).hidden, isEmpty);
    });

    test('search matches labels in any case', () {
      final v = buildGraphView(data, const GraphSettings());
      expect(graphSearch(v, '  '), isNull);
      expect(graphSearch(v, 'INVESTOR')!.map((i) => v.nodes[i].id), ['item:n2', 'entry:e1']);
      expect(graphSearch(v, 'zzz'), isEmpty);
    });
  });

  group('force layout', () {
    bool allFinite(ForceSimulation s) => [for (var i = 0; i < s.count; i++) s.x[i].isFinite && s.y[i].isFinite].every((b) => b);

    test('a small graph settles within 300 ticks, linked nodes near the link distance', () {
      // Two triangles joined by one link, plus a loose node.
      final s = ForceSimulation(count: 7, links: const [(0, 1), (1, 2), (2, 0), (3, 4), (4, 5), (5, 3), (2, 3)]);
      final ran = s.run(10000);
      expect(ran, lessThanOrEqualTo(ForceSimulation.maxTicks));
      expect(s.settled, isTrue);
      expect(allFinite(s), isTrue);
      expect(s.maxSpeed, lessThan(0.5));
      final d01 = math.sqrt(math.pow(s.x[0] - s.x[1], 2) + math.pow(s.y[0] - s.y[1], 2));
      expect(d01, inInclusiveRange(10, 120));
      // Nothing sits on anything else.
      for (var i = 0; i < 7; i++) {
        for (var j = i + 1; j < 7; j++) {
          expect(math.sqrt(math.pow(s.x[i] - s.x[j], 2) + math.pow(s.y[i] - s.y[j], 2)), greaterThan(1));
        }
      }
    });

    test('1,500 nodes (bucketed repulsion) stay finite and settle', () {
      const n = 1500;
      final rnd = math.Random(7);
      final links = [for (var i = 1; i < n; i++) (i, rnd.nextInt(i))];
      final s = ForceSimulation(count: n, links: links);
      s.run();
      expect(s.settled, isTrue);
      expect(allFinite(s), isTrue);
      final b = s.bounds()!;
      expect(b.$3 - b.$1, lessThan(1e5));
    });

    test('extreme forces and stacked nodes do not blow up', () {
      final s = ForceSimulation(
        count: 4,
        links: const [(0, 1), (1, 1), (0, 9)],
        params: const ForceParams(center: 0.5, repel: 400, linkStrength: 1, linkDistance: 200),
        initial: const [(0, 0), (0, 0), (0, 0), (double.nan, 1)],
      );
      s.run();
      expect(allFinite(s), isTrue);
      expect(s.x[0] == s.x[1] && s.y[0] == s.y[1], isFalse);
    });

    test('changing a force reheats; hit testing finds the nearest node within reach', () {
      final s = ForceSimulation(count: 3, links: const [(0, 1)], initial: const [(0, 0), (30, 0), (100, 100)]);
      s.run();
      s.setParams(const ForceParams(repel: 200));
      expect(s.settled, isFalse);
      s.run();
      expect(s.settled, isTrue);
      final h = ForceSimulation(count: 2, links: const [], initial: const [(0, 0), (10, 0)]);
      expect(h.hit(7, 0, (_) => 4), 1);
      expect(h.hit(2, 0, (_) => 4), 0);
      expect(h.hit(50, 50, (_) => 4), -1);
      expect(h.hit(50, 50, (_) => 4, slop: 100), 1);
    });
  });

  testWidgets('graph screen: draws, a tap through pan/zoom selects a node and shows its card', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final calls = <String>[];
    final api = ApiClient(
      tokenProvider: () async => 'tok',
      baseUrl: 'https://x.test',
      client: MockClient((req) async {
        calls.add('${req.method} ${req.url.path}');
        final path = req.url.path;
        Object body = {'error': {'code': 'not_found', 'message': 'Not found'}};
        var status = 404;
        if (path == '/v1/graph') {
          body = _graphJson();
          status = 200;
        } else if (path == '/v1/planner/changes') {
          body = {'entries': <Object>[], 'lists': <Object>[], 'next_since': 'x', 'has_more': false};
          status = 200;
        } else if (path == '/v1/me') {
          body = {'user': {}};
          status = 200;
        }
        return http.Response.bytes(utf8.encode(jsonEncode(body)), status, headers: {'content-type': 'application/json'});
      }),
    );
    late PlannerEngine planner;
    late SyncEngine sync;
    await tester.runAsync(() async {
      sqfliteFfiInit();
      final dir = await Directory.systemTemp.createTemp('graph-ui');
      planner = PlannerEngine(store: await PlannerStore.open('${dir.path}/p.db', factory: databaseFactoryFfiNoIsolate), api: api);
      sync = SyncEngine(store: await LocalStore.open(path: '${dir.path}/i.db', factory: databaseFactoryFfiNoIsolate), api: api, filesDir: dir, source: 'android');
      await planner.init();
    });
    await tester.pumpWidget(MaterialApp(theme: AppTheme.light(), home: GraphScreen(api: api, planner: planner, sync: sync)));
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pumpAndSettle();
    }
    expect(calls, contains('GET /v1/graph'));
    expect(find.text('Showing your 1,500 most recent captures.'), findsOneWidget);

    final painter = tester.widget<CustomPaint>(find.byKey(const ValueKey('graph-canvas'))).painter! as GraphPainter;
    expect(painter.sim.settled, isTrue);
    final i = painter.view.index['item:n1']!;
    // Layout point → scene (layout 0,0 is the middle of the view) → screen through the viewer's transform.
    final box = tester.getRect(find.byType(InteractiveViewer));
    final scene = Offset(box.width / 2 + painter.sim.x[i], box.height / 2 + painter.sim.y[i]);
    final screen = box.topLeft + MatrixUtils.transformPoint(painter.transform.value, scene);
    await tester.tapAt(screen);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('graph-peek')), findsOneWidget);
    expect(find.text('Notes & dumps · 4 links'), findsOneWidget);
    // Neighbour chips select another node.
    await tester.tap(find.widgetWithText(ActionChip, '#fundraise'));
    await tester.pumpAndSettle();
    expect(find.text('Tags · 2 links'), findsOneWidget);
    expect(find.text('Show items'), findsOneWidget);

    // Settings: a group toggle is live and saved on the phone.
    await tester.tap(find.byTooltip('Graph settings'));
    await tester.pumpAndSettle();
    expect(find.text('FILTERS'), findsOneWidget);
    await tester.tap(find.text('Existing / active only'));
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    for (var k = 0; k < 2; k++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();
    }
    final saved = await tester.runAsync(() => planner.store.meta('graph_settings'));
    expect(GraphSettings.decode(saved).existingOnly, isTrue);
    final after = tester.widget<CustomPaint>(find.byKey(const ValueKey('graph-canvas'))).painter! as GraphPainter;
    expect(after.view.index.containsKey('ghost:Roadmap'), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an empty graph explains how to link notes', (tester) async {
    final api = ApiClient(
      tokenProvider: () async => 'tok',
      baseUrl: 'https://x.test',
      client: MockClient((req) async => http.Response(jsonEncode(req.url.path == '/v1/graph' ? {'nodes': <Object>[], 'links': <Object>[], 'truncated': false} : {}), 200)),
    );
    late PlannerEngine planner;
    late SyncEngine sync;
    await tester.runAsync(() async {
      sqfliteFfiInit();
      final dir = await Directory.systemTemp.createTemp('graph-empty');
      planner = PlannerEngine(store: await PlannerStore.open('${dir.path}/p.db', factory: databaseFactoryFfiNoIsolate), api: api);
      sync = SyncEngine(store: await LocalStore.open(path: '${dir.path}/i.db', factory: databaseFactoryFfiNoIsolate), api: api, filesDir: dir, source: 'android');
      await planner.init();
    });
    await tester.pumpWidget(MaterialApp(theme: AppTheme.light(), home: GraphScreen(api: api, planner: planner, sync: sync)));
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pumpAndSettle();
    }
    expect(find.textContaining('[[a note title]]'), findsOneWidget);
  });
}
