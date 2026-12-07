import 'dart:convert';

import 'package:dumpbox/src/api.dart';
import 'package:dumpbox/src/tracker/tracker_models.dart';
import 'package:dumpbox/src/tracker/ui/tracker_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// The AI Job Pipeline tab as GET /v1/tracker/schema serves it (trimmed to what the screens use).
const _aiTab = {
  'key': 'ai',
  'name': 'AI Job Pipeline',
  'short': 'AI pipeline',
  'prefix': 'AI',
  'idHeader': 'Job ID',
  'headers': ['Company', 'Role', 'Job URL', 'Source', 'Date Found', 'Date Applied', 'Status', 'Follow-up Date', 'Notes'],
  'dropdowns': {
    'Source': ['Claude', 'ChatGPT', 'LinkedIn', 'Other'],
    'Status': ['Found', 'Shortlisted', 'Applied', 'Interview', 'Rejected'],
  },
  'dates': ['Date Found', 'Date Applied', 'Follow-up Date'],
  'long': ['Notes'],
  'title': 'Company',
  'subtitle': 'Role',
  'url': 'Job URL',
  'status': 'Status',
  'followUp': 'Follow-up Date',
  'firstStatus': 'Found',
};

void main() {
  group('sheet dates', () {
    test('DD-MMM-YYYY both ways', () {
      expect(formatSheetDate(DateTime(2026, 12, 7)), '07-Dec-2026');
      expect(parseSheetDate('07-Dec-2026'), DateTime(2026, 12, 7));
      expect(parseSheetDate('7-dec-2026'), DateTime(2026, 12, 7));
      expect(parseSheetDate('2026-12-07'), DateTime(2026, 12, 7));
      expect(parseSheetDate(''), isNull);
      expect(parseSheetDate('next week'), isNull);
    });

    test('follow-up labels', () {
      expect(followLabel('2026-12-05', '2026-12-07').text, '2 days late');
      expect(followLabel('2026-12-06', '2026-12-07').text, '1 day late');
      expect(followLabel('2026-12-07', '2026-12-07').text, 'Today');
      expect(followLabel('2026-12-08', '2026-12-07').text, 'Tomorrow');
      expect(followLabel('2026-12-20', '2026-12-07').text, '20 Dec');
    });

    test('the editor shows name, role, status and follow-up first, then the sheet order', () {
      final tab = TrackerTab.fromJson(_aiTab);
      expect(tab.editOrder.take(5).toList(), ['Company', 'Role', 'Status', 'Follow-up Date', 'Job URL']);
      expect(tab.editOrder.length, tab.headers.length);
    });
  });

  testWidgets('list → open → Applied fills Date Applied → save sends only the changes', (tester) async {
    var version = 3;
    var row = <String, dynamic>{
      'id': 'r1',
      'tab': 'ai',
      'record_id': 'AI-007',
      'data': {'Company': 'Atlan', 'Role': 'Platform Engineer', 'Source': 'LinkedIn', 'Status': 'Shortlisted', 'Date Found': '01-Dec-2026'},
      'company': 'Atlan',
      'role': 'Platform Engineer',
      'status': 'Shortlisted',
      'follow_up_on': null,
      'version': version,
      'pending_sheet': false,
    };
    Map<String, dynamic>? patched;
    final calls = <String>[];
    final api = ApiClient(
      tokenProvider: () async => 'tok',
      baseUrl: 'https://x.test',
      client: MockClient((req) async {
        final p = req.url.path;
        calls.add('${req.method} $p${req.url.queryParameters.containsKey('due') ? '?due' : ''}');
        if (p == '/v1/tracker/schema') {
          return http.Response(jsonEncode({'tabs': [_aiTab], 'closed_statuses': ['Rejected'], 'date_format': 'DD-MMM-YYYY'}), 200);
        }
        if (p == '/v1/tracker/summary') {
          return http.Response(jsonEncode({
            'today': '2026-12-07',
            'tabs': [
              {'tab': 'ai', 'total': 1, 'by_status': {'Shortlisted': 1}, 'due': 0, 'overdue': 0, 'pending_sheet': 0},
            ],
            'sheet': {'connected': true, 'last_push_at': null, 'last_pull_at': null},
          }), 200);
        }
        if (p == '/v1/tracker/rows' && req.method == 'GET') return http.Response(jsonEncode({'rows': [row], 'today': '2026-12-07'}), 200);
        if (p == '/v1/tracker/rows/r1' && req.method == 'PATCH') {
          patched = jsonDecode(req.body) as Map<String, dynamic>;
          final data = {...(row['data'] as Map), ...(patched!['data'] as Map)};
          version++;
          row = {...row, 'data': data, 'status': data['Status'], 'version': version, 'pending_sheet': true};
          return http.Response(jsonEncode({'row': row}), 200);
        }
        return http.Response('{}', 404);
      }),
    );
    // A phone screen (360 x 800): also fails the test on any layout overflow.
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: TrackerScreen(api: api, hub: TrackerHub(), active: true)));
    await tester.pumpAndSettle();

    // Nothing due, so it opens on the first tab (not the empty follow-ups list).
    expect(find.text('AI Job Pipeline'), findsOneWidget);
    expect(find.text('Atlan'), findsOneWidget);
    expect(find.text('Shortlisted'), findsOneWidget);
    expect(calls.where((c) => c.endsWith('?due')), isEmpty);

    await tester.tap(find.text('Atlan'));
    await tester.pumpAndSettle();
    expect(find.text('AI-007'), findsOneWidget);
    expect(find.text('Pick a date'), findsNWidgets(2)); // Date Applied and Follow-up Date are empty

    // Status → Applied: Date Applied is filled with today, visible before saving.
    await tester.tap(find.text('Shortlisted').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Applied').last);
    await tester.pumpAndSettle();
    final today = formatSheetDate(DateTime.now());
    expect(find.text(today), findsOneWidget);

    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(patched, {
      'data': {'Status': 'Applied', 'Date Applied': today},
      'base_version': 3,
    });
    // Back on the list, the row shows the new status and that it waits for the sheet.
    expect(find.text('Applied'), findsOneWidget);
    expect(find.text('↻ to sheet'), findsOneWidget);
  });

  testWidgets('seven bottom-bar entries fit a small phone', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        bottomNavigationBar: NavigationBar(destinations: const [
          NavigationDestination(icon: Icon(Icons.chat_bubble_outline), label: 'Feed'),
          NavigationDestination(icon: Icon(Icons.calendar_month_outlined), label: 'Planner'),
          NavigationDestination(icon: Icon(Icons.mail_outline), label: 'Email'),
          NavigationDestination(icon: Icon(Icons.work_outline), label: 'Jobs'),
          NavigationDestination(icon: Icon(Icons.search), label: 'Search'),
          NavigationDestination(icon: Icon(Icons.folder_outlined), label: 'Browse'),
          NavigationDestination(icon: Icon(Icons.settings_outlined), label: 'Settings'),
        ]),
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Settings'), findsOneWidget);
  });
}
