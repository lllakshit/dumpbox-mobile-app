import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../agents/ui/agents_screen.dart';
import '../../api.dart';
import '../../hq/ui/hq_documents.dart' show captureName;
import '../../models.dart';
import '../../planner/planner_engine.dart';
import '../../planner/ui/entry_editor.dart';
import '../../planner/ui/planner_screen.dart' show PlannerScope;
import '../../sync_engine.dart';
import '../../ui/feed_screen.dart';
import '../../ui/item_actions.dart';
import '../../ui/item_card.dart';
import '../force_layout.dart';
import '../graph_models.dart';

const _settingsKey = 'graph_settings';

String _graphError(Object e) => e is ApiException ? (e.isOffline ? 'The graph needs a connection.' : e.message) : 'Could not load the graph';

/// Graph: every capture, tag, task, event and agent update, and how they connect. Pan and pinch to move around; tap
/// a dot to see it and its neighbours.
class GraphScreen extends StatefulWidget {
  const GraphScreen({super.key, required this.api, required this.planner, required this.sync});
  final ApiClient api;
  final PlannerEngine planner;

  /// Captures: opening a note, and a tag's items.
  final SyncEngine sync;

  @override
  State<GraphScreen> createState() => _GraphScreenState();
}

class _GraphScreenState extends State<GraphScreen> with SingleTickerProviderStateMixin {
  static const minScale = 0.05;
  static const maxScale = 8.0;

  GraphData? _data;
  String? _error;
  int _seq = 0;
  GraphSettings _settings = const GraphSettings();
  bool _settingsLoaded = false;
  Timer? _saveTimer;

  GraphViewData? _view;
  ForceSimulation? _sim;

  /// Last known spot of every node, so a filter change or reload does not reshuffle the picture.
  final Map<String, (double, double)> _positions = {};
  String? _selected;
  String _query = '';
  List<int>? _hits;
  bool _fitPending = true;

  final _transform = TransformationController();
  final _frame = ValueNotifier<int>(0);
  late final Ticker _ticker = createTicker(_onTick);
  Size _viewport = Size.zero;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      final saved = await widget.planner.store.meta(_settingsKey);
      if (mounted) _settings = GraphSettings.decode(saved);
    } catch (_) {
      // Defaults are fine.
    }
    _settingsLoaded = true;
    if (mounted) await _load();
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    if (_settingsLoaded) _flushSettings();
    _ticker.dispose();
    _transform.dispose();
    _frame.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_seq;
    setState(() => _error = null);
    try {
      final d = await widget.api.graph();
      if (!mounted || mine != _seq) return;
      setState(() {
        _data = d;
        _fitPending = true;
        if (_selected != null && !d.nodes.any((n) => n.id == _selected)) _selected = null;
        _rebuild();
      });
    } catch (e) {
      if (mounted && mine == _seq) setState(() => _error = _graphError(e));
    }
  }

  ForceParams get _params => ForceParams(center: _settings.center, repel: _settings.repel, linkStrength: _settings.linkStrength, linkDistance: _settings.linkDistance);

  /// New view from the data and filters; positions carry over by node id.
  void _rebuild() {
    _remember();
    final data = _data;
    if (data == null) return;
    final v = buildGraphView(data, _settings);
    _view = v;
    _sim = ForceSimulation(count: v.nodes.length, links: v.links, params: _params, initial: [for (final n in v.nodes) _positions[n.id]]);
    // Everything already has a place (a filter change, a reload): only settle gently.
    if (_sim!.count > 0 && v.nodes.every((n) => _positions.containsKey(n.id))) _sim!.alpha = 0.3;
    _hits = graphSearch(v, _query);
    _kick();
  }

  void _remember() {
    final v = _view;
    final s = _sim;
    if (v == null || s == null) return;
    for (var i = 0; i < v.nodes.length; i++) {
      _positions[v.nodes[i].id] = (s.x[i], s.y[i]);
    }
  }

  void _kick() {
    if (_sim != null && !_sim!.settled && !_ticker.isActive) _ticker.start();
    _frame.value++;
  }

  void _onTick(Duration _) {
    final s = _sim;
    if (s == null) return;
    // Small graphs can afford two steps per frame.
    s.tick();
    if (s.count < 400) s.tick();
    if (s.settled) {
      _ticker.stop();
      _remember();
      if (_fitPending) {
        _fitPending = false;
        _fit();
      }
    }
    _frame.value++;
  }

  // ---------------------------------------------------------------- settings

  void _setSettings(GraphSettings next) {
    final old = _settings;
    setState(() {
      _settings = next;
      if (old.forcesDiffer(next) && _sim != null) {
        _sim!.setParams(_params);
        _kick();
      }
      final filtersChanged = old.showTags != next.showTags ||
          old.showAttachments != next.showAttachments ||
          old.existingOnly != next.existingOnly ||
          old.showOrphans != next.showOrphans ||
          old.hidden.length != next.hidden.length ||
          !old.hidden.containsAll(next.hidden);
      if (filtersChanged) {
        _rebuild();
        if (_selected != null && !(_view?.index.containsKey(_selected) ?? false)) _selected = null;
      }
    });
    _frame.value++;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 400), _flushSettings);
  }

  void _flushSettings() {
    widget.planner.store.setMeta(_settingsKey, _settings.encode()).catchError((Object _) {});
  }

  void _setQuery(String q) {
    setState(() {
      _query = q;
      _hits = _view == null ? null : graphSearch(_view!, q);
    });
    final first = _hits?.firstOrNull;
    if (first != null) _centerOn(first, zoom: 2.5);
    _frame.value++;
  }

  // ---------------------------------------------------------------- view moves

  Offset get _origin => Offset(_viewport.width / 2, _viewport.height / 2);

  double get _scale => _transform.value.getMaxScaleOnAxis();

  void _setView(double scale, Offset sceneCenter) {
    final s = scale.clamp(minScale, maxScale);
    final tx = _viewport.width / 2 - sceneCenter.dx * s;
    final ty = _viewport.height / 2 - sceneCenter.dy * s;
    _transform.value = Matrix4(s, 0, 0, 0, 0, s, 0, 0, 0, 0, 1, 0, tx, ty, 0, 1);
  }

  /// Everything in view, with a margin.
  void _fit() {
    final s = _sim;
    if (s == null || s.count == 0 || _viewport.isEmpty) return;
    final b = s.bounds()!;
    final w = math.max(b.$3 - b.$1, 1.0) + 80;
    final h = math.max(b.$4 - b.$2, 1.0) + 80;
    final scale = math.min(_viewport.width / w, _viewport.height / h);
    _setView(scale, _origin + Offset((b.$1 + b.$3) / 2, (b.$2 + b.$4) / 2));
  }

  void _centerOn(int i, {double? zoom}) {
    final s = _sim;
    if (s == null || i >= s.count || _viewport.isEmpty) return;
    _setView(zoom == null ? _scale : math.max(_scale, zoom), _origin + Offset(s.x[i], s.y[i]));
  }

  double _radius(int i) => graphNodeRadius(_view!.degree[i], sizeByLinks: _settings.sizeByLinks);

  void _onTap(TapUpDetails d) {
    final v = _view;
    final s = _sim;
    if (v == null || s == null) return;
    // Screen → scene (undoing pan and zoom) → layout coordinates (the layout's 0,0 is the middle of the view).
    final scene = _transform.toScene(d.localPosition) - _origin;
    final i = s.hit(scene.dx, scene.dy, _radius, slop: 14 / _scale);
    setState(() => _selected = i < 0 ? null : v.nodes[i].id);
    _frame.value++;
  }

  void _select(String id) {
    final i = _view?.index[id];
    if (i == null) return;
    setState(() => _selected = id);
    _centerOn(i);
    _frame.value++;
  }

  // ---------------------------------------------------------------- opening things

  Future<void> _openItem(String id) async {
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final item = widget.sync.byId(id) ?? await widget.api.itemFrom('GET', '/v1/items/$id');
      await nav.push(MaterialPageRoute<void>(builder: (_) => _ItemPage(engine: widget.sync, planner: widget.planner, item: item)));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e is ApiException && e.isOffline ? 'Opening this needs a connection.' : _graphError(e))));
    }
  }

  void _openTag(GraphNode n) {
    final name = n.label.startsWith('#') ? n.label.substring(1) : n.label;
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => FeedScreen(engine: widget.sync, view: TagView(n.rawId, name))));
  }

  void _openAgents() => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => AgentsScreen(api: widget.api, planner: widget.planner, initialTab: 1)));

  Future<void> _openEntry(GraphNode n) async {
    final messenger = ScaffoldMessenger.of(context);
    var e = widget.planner.byId(n.rawId);
    if (e == null) {
      await widget.planner.sync();
      e = widget.planner.byId(n.rawId);
    }
    if (!mounted) return;
    if (e == null) {
      messenger.showSnackBar(const SnackBar(content: Text('That is not on this phone yet. Connect and try again.')));
      return;
    }
    await openEntryEditor(context, widget.planner, entry: e);
  }

  Future<void> _toggleTask(GraphNode n) async {
    final e = widget.planner.byId(n.rawId);
    if (e == null) return;
    final messenger = ScaffoldMessenger.of(context);
    await widget.planner.toggleDone(e);
    if (!mounted) return;
    final done = !e.isDone;
    setState(() {
      _data = _data?.replace(n.copyWith(done: done));
      _rebuild();
    });
    messenger.showSnackBar(SnackBar(content: Text(done ? 'Task done' : 'Task reopened')));
  }

  // ---------------------------------------------------------------- building

  Future<void> _openSettings() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      // The graph stays visible above, so changes show as they are made.
      barrierColor: Colors.black12,
      builder: (_) => _GraphSettingsSheet(
        settings: _settings,
        query: _query,
        counts: _data?.counts ?? const {},
        hits: () => _hits?.length,
        onSettings: _setSettings,
        onQuery: _setQuery,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Graph'),
        actions: [
          IconButton(tooltip: 'Fit', icon: const Icon(Icons.fit_screen_outlined), onPressed: data == null ? null : _fit),
          IconButton(tooltip: 'Reload', icon: const Icon(Icons.refresh), onPressed: _load),
          IconButton(tooltip: 'Graph settings', icon: const Icon(Icons.tune), onPressed: data == null ? null : _openSettings),
        ],
      ),
      body: data == null
          ? (_error == null
              ? const Center(child: CircularProgressIndicator())
              : Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Text(_error!, textAlign: TextAlign.center),
                      TextButton(onPressed: _load, child: const Text('Try again')),
                    ]),
                  ),
                ))
          : data.nodes.isEmpty
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'Nothing to show yet. Captures, tags, tasks and agent updates appear here. Link notes by writing [[a note title]].',
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              : _graph(data),
    );
  }

  Widget _graph(GraphData data) {
    final c = Theme.of(context).colorScheme;
    final v = _view!;
    final sel = _selected == null ? null : v.index[_selected];
    return LayoutBuilder(builder: (context, box) {
      final size = Size(box.maxWidth, box.maxHeight);
      if (size != _viewport) {
        final first = _viewport.isEmpty;
        _viewport = size;
        if (first) WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _fit() : null);
      }
      return Stack(children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: _onTap,
            child: InteractiveViewer(
              transformationController: _transform,
              minScale: minScale,
              maxScale: maxScale,
              boundaryMargin: const EdgeInsets.all(double.infinity),
              child: SizedBox.fromSize(
                size: size,
                child: CustomPaint(
                  key: const ValueKey('graph-canvas'),
                  painter: GraphPainter(
                    view: v,
                    sim: _sim!,
                    settings: _settings,
                    selected: sel,
                    hits: _hits?.toSet(),
                    transform: _transform,
                    repaint: Listenable.merge([_transform, _frame]),
                    text: c.onSurface,
                    line: c.onSurfaceVariant.withValues(alpha: 0.35),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (v.nodes.isEmpty) const Center(child: Text('Nothing matches these filters.')),
        if (data.truncated)
          Positioned(
            left: 12,
            top: 8,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(8), border: Border.all(color: c.outlineVariant)),
              child: Text('Showing your 1,500 most recent captures.', style: TextStyle(fontSize: 12, color: c.onSurfaceVariant)),
            ),
          ),
        if (_query.trim().isNotEmpty)
          Positioned(
            right: 12,
            top: 8,
            child: InputChip(
              label: Text('“${_query.trim()}” · ${_hits?.length ?? 0}'),
              onDeleted: () => _setQuery(''),
              deleteButtonTooltipMessage: 'Clear search',
            ),
          ),
        if (sel != null) Positioned(left: 12, right: 12, bottom: 12, child: SafeArea(top: false, child: _peek(v, sel))),
      ]);
    });
  }

  Widget _peek(GraphViewData v, int i) {
    final c = Theme.of(context).colorScheme;
    final n = v.nodes[i];
    final entry = n.type == GraphNodeType.task || n.type == GraphNodeType.event ? widget.planner.byId(n.rawId) : null;
    final done = entry?.isDone ?? n.done;
    final near = v.neighbours[i].take(12).toList();
    final about = [
      graphGroupNames[n.type]!,
      if (n.subtype != null && n.subtype!.isNotEmpty && n.subtype != 'note') n.subtype!,
      '${v.degree[i]} link${v.degree[i] == 1 ? '' : 's'}',
      if (n.date != null) n.date!,
      if (done) 'done',
      if (n.archived) 'archived',
    ].join(' · ');
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: math.max(160, _viewport.height * 0.5)),
      child: Card(
        key: const ValueKey('graph-peek'),
        elevation: 3,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(14, 10, 6, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(
                padding: const EdgeInsets.only(top: 5, right: 8),
                child: Container(
                  width: 12,
                  height: 12,
                  decoration: BoxDecoration(
                    color: n.type == GraphNodeType.ghost ? null : Color(n.argb),
                    border: n.type == GraphNodeType.ghost ? Border.all(color: Color(n.argb), width: 1.5) : null,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(n.label.isEmpty ? '(untitled)' : n.label, style: const TextStyle(fontWeight: FontWeight.w600), maxLines: 3, overflow: TextOverflow.ellipsis),
                  Text(about, style: TextStyle(fontSize: 12, color: c.onSurfaceVariant)),
                ]),
              ),
              IconButton(tooltip: 'Close', visualDensity: VisualDensity.compact, icon: const Icon(Icons.close), onPressed: () => setState(() => _selected = null)),
            ]),
            Padding(
              padding: const EdgeInsets.only(right: 8, top: 4),
              child: Wrap(spacing: 8, runSpacing: 4, children: [
                if (n.type == GraphNodeType.note || n.type == GraphNodeType.attachment)
                  FilledButton.tonal(onPressed: () => _openItem(n.rawId), child: const Text('Open')),
                if (n.type == GraphNodeType.tag) FilledButton.tonal(onPressed: () => _openTag(n), child: const Text('Show items')),
                if (n.type == GraphNodeType.brief) FilledButton.tonal(onPressed: _openAgents, child: const Text('Open update')),
                if (n.type == GraphNodeType.task || n.type == GraphNodeType.event) FilledButton.tonal(onPressed: () => _openEntry(n), child: const Text('Open')),
                if (n.type == GraphNodeType.task && entry != null)
                  FilledButton.icon(onPressed: () => _toggleTask(n), icon: Icon(done ? Icons.undo : Icons.check, size: 18), label: Text(done ? 'Reopen' : 'Mark done')),
              ]),
            ),
            if (near.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8, right: 8),
                child: Wrap(spacing: 6, runSpacing: 6, children: [
                  for (final j in near)
                    ActionChip(
                      avatar: CircleAvatar(backgroundColor: Color(v.nodes[j].argb), radius: 5),
                      label: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 160),
                        child: Text(v.nodes[j].label.isEmpty ? '(untitled)' : v.nodes[j].label, maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      onPressed: () => _select(v.nodes[j].id),
                    ),
                ]),
              ),
          ]),
        ),
      ),
    );
  }
}

/// Draws links, then dots, then labels, in layout coordinates centred on the view. Only what is on screen is drawn.
class GraphPainter extends CustomPainter {
  GraphPainter({
    required this.view,
    required this.sim,
    required this.settings,
    required this.selected,
    required this.hits,
    required this.transform,
    required Listenable repaint,
    required this.text,
    required this.line,
  }) : super(repaint: repaint);

  final GraphViewData view;
  final ForceSimulation sim;
  final GraphSettings settings;
  final int? selected;
  final Set<int>? hits;
  final TransformationController transform;
  final Color text;
  final Color line;

  static const maxLabels = 250;

  bool _lit(int i) {
    if (hits != null) return hits!.contains(i);
    final f = selected;
    return f == null || i == f || view.neighbours[f].contains(i);
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (sim.count == 0) return;
    final scale = transform.value.getMaxScaleOnAxis();
    final origin = Offset(size.width / 2, size.height / 2);
    // What the screen shows, in layout coordinates (plus a margin so edges do not pop in).
    final visible = MatrixUtils.inverseTransformRect(transform.value, Offset.zero & size).shift(-origin).inflate(40 / scale);
    canvas.save();
    canvas.translate(origin.dx, origin.dy);
    double r(int i) => graphNodeRadius(view.degree[i], sizeByLinks: settings.sizeByLinks);

    final calm = Path();
    final strong = Path();
    final arrows = Path();
    final focus = selected;
    for (final (a, b) in view.links) {
      final ax = sim.x[a], ay = sim.y[a], bx = sim.x[b], by = sim.y[b];
      if (!visible.overlaps(Rect.fromPoints(Offset(ax, ay), Offset(bx, by)))) continue;
      final hot = focus != null && (a == focus || b == focus);
      (hot ? strong : calm)
        ..moveTo(ax, ay)
        ..lineTo(bx, by);
      if (settings.arrows) {
        final dx = bx - ax, dy = by - ay;
        final l = math.sqrt(dx * dx + dy * dy);
        if (l > r(b) + 4) {
          final ux = dx / l, uy = dy / l;
          final tipX = bx - ux * r(b), tipY = by - uy * r(b);
          const len = 4.0, half = 2.0;
          arrows
            ..moveTo(tipX, tipY)
            ..lineTo(tipX - ux * len - uy * half, tipY - uy * len + ux * half)
            ..lineTo(tipX - ux * len + uy * half, tipY - uy * len - ux * half)
            ..close();
        }
      }
    }
    final dimLinks = focus != null || hits != null;
    canvas.drawPath(calm, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1 / scale
      ..color = dimLinks ? line.withValues(alpha: line.a * 0.3) : line);
    canvas.drawPath(strong, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2 / scale
      ..color = line.withValues(alpha: math.min(1, line.a * 2.2)));
    if (settings.arrows) canvas.drawPath(arrows, Paint()..color = line.withValues(alpha: math.min(1, line.a * 2)));

    final fill = Paint();
    final ring = Paint()..style = PaintingStyle.stroke;
    var labels = 0;
    final showAll = scale >= settings.labelZoom;
    for (var i = 0; i < sim.count; i++) {
      final p = Offset(sim.x[i], sim.y[i]);
      final rad = r(i);
      if (!visible.inflate(rad).contains(p)) continue;
      final n = view.nodes[i];
      final lit = _lit(i);
      final alpha = !lit ? 0.15 : (n.done || n.archived ? 0.55 : 1.0);
      final color = Color(n.argb).withValues(alpha: alpha);
      if (n.type == GraphNodeType.ghost) {
        ring
          ..color = color
          ..strokeWidth = math.max(1 / scale, 0.6);
        canvas.drawCircle(p, rad, ring);
      } else {
        canvas.drawCircle(p, rad, fill..color = color);
      }
      if (i == selected) {
        ring
          ..color = text
          ..strokeWidth = 2 / scale;
        canvas.drawCircle(p, rad + 1.5 / scale, ring);
      }
      final wantLabel = lit && (showAll || i == selected || (hits?.contains(i) ?? false));
      if (wantLabel && labels < maxLabels && n.label.isNotEmpty) {
        labels++;
        final label = n.label.length > 40 ? '${n.label.substring(0, 39)}…' : n.label;
        final tp = TextPainter(
          text: TextSpan(text: label, style: TextStyle(color: text.withValues(alpha: 0.85), fontSize: 11 / scale)),
          textDirection: TextDirection.ltr,
          maxLines: 1,
        )..layout();
        tp.paint(canvas, Offset(p.dx - tp.width / 2, p.dy + rad + 2 / scale));
        tp.dispose();
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(GraphPainter old) =>
      old.view != view || old.sim != sim || old.settings != settings || old.selected != selected || old.hits != hits || old.text != text || old.line != line;
}

/// Filters, groups, display and forces. Every control applies at once and is saved on the phone.
class _GraphSettingsSheet extends StatefulWidget {
  const _GraphSettingsSheet({required this.settings, required this.query, required this.counts, required this.hits, required this.onSettings, required this.onQuery});
  final GraphSettings settings;
  final String query;
  final Map<GraphNodeType, int> counts;
  final int? Function() hits;
  final ValueChanged<GraphSettings> onSettings;
  final ValueChanged<String> onQuery;

  @override
  State<_GraphSettingsSheet> createState() => _GraphSettingsSheetState();
}

class _GraphSettingsSheetState extends State<_GraphSettingsSheet> {
  late GraphSettings _s = widget.settings;
  late final _q = TextEditingController(text: widget.query);

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  void _set(GraphSettings s) {
    setState(() => _s = s);
    widget.onSettings(s);
  }

  Widget _header(String t) {
    final c = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(t.toUpperCase(), style: TextStyle(fontSize: 12, letterSpacing: 0.8, fontWeight: FontWeight.w600, color: c.onSurfaceVariant)),
    );
  }

  Widget _switch(String label, bool on, ValueChanged<bool> set) => SwitchListTile(dense: true, title: Text(label), value: on, onChanged: set);

  Widget _slider(String label, double value, (double, double) range, double step, ValueChanged<double> set, {String Function(double)? show}) {
    final divisions = ((range.$2 - range.$1) / step).round();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: Text(label)),
          Text(show?.call(value) ?? value.toStringAsFixed(step < 1 ? 2 : 0), style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ]),
        Slider(value: value.clamp(range.$1, range.$2), min: range.$1, max: range.$2, divisions: divisions, label: label, onChanged: (v) => set(double.parse(v.toStringAsFixed(2)))),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final hits = widget.hits();
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.55,
      minChildSize: 0.3,
      maxChildSize: 0.92,
      builder: (context, scroll) => ListView(
        controller: scroll,
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(children: [
              const Expanded(child: Text('Graph settings', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16))),
              TextButton(onPressed: () => _set(const GraphSettings()), child: const Text('Reset settings')),
            ]),
          ),
          _header('Filters'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              key: const ValueKey('graph-search'),
              controller: _q,
              textInputAction: TextInputAction.search,
              onChanged: (v) {
                widget.onQuery(v);
                setState(() {});
              },
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: 'Search nodes',
                isDense: true,
                helperText: _q.text.trim().isEmpty ? null : '${hits ?? 0} match${hits == 1 ? '' : 'es'}',
                suffixIcon: _q.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear search',
                        icon: const Icon(Icons.close),
                        onPressed: () {
                          _q.clear();
                          widget.onQuery('');
                          setState(() {});
                        },
                      ),
              ),
            ),
          ),
          _switch('Tags', _s.showTags, (v) => _set(_s.copyWith(showTags: v))),
          _switch('Attachments', _s.showAttachments, (v) => _set(_s.copyWith(showAttachments: v))),
          _switch('Existing / active only', _s.existingOnly, (v) => _set(_s.copyWith(existingOnly: v))),
          _switch('Orphans', _s.showOrphans, (v) => _set(_s.copyWith(showOrphans: v))),
          _header('Groups'),
          for (final t in graphGroupNames.keys)
            if (t != GraphNodeType.other || (widget.counts[t] ?? 0) > 0)
              CheckboxListTile(
                dense: true,
                secondary: Container(
                  width: 12,
                  height: 12,
                  decoration: BoxDecoration(
                    color: t == GraphNodeType.ghost ? null : Color(graphColors[t]!),
                    border: t == GraphNodeType.ghost ? Border.all(color: Color(graphColors[t]!), width: 1.5) : null,
                    shape: BoxShape.circle,
                  ),
                ),
                title: Text('${graphGroupNames[t]}  ${widget.counts[t] ?? 0}'),
                value: !_s.hidden.contains(t),
                onChanged: (v) => _set(_s.withGroup(t, v ?? true)),
              ),
          _header('Display'),
          _slider('Label zoom', _s.labelZoom, GraphSettings.labelZoomRange, 0.1, (v) => _set(_s.copyWith(labelZoom: v)), show: (v) => '${v.toStringAsFixed(1)}×'),
          _switch('Arrows', _s.arrows, (v) => _set(_s.copyWith(arrows: v))),
          _switch('Size by links', _s.sizeByLinks, (v) => _set(_s.copyWith(sizeByLinks: v))),
          _header('Forces'),
          _slider('Center force', _s.center, GraphSettings.centerRange, 0.01, (v) => _set(_s.copyWith(center: v))),
          _slider('Repel force', _s.repel, GraphSettings.repelRange, 5, (v) => _set(_s.copyWith(repel: v))),
          _slider('Link force', _s.linkStrength, GraphSettings.linkStrengthRange, 0.05, (v) => _set(_s.copyWith(linkStrength: v))),
          _slider('Link distance', _s.linkDistance, GraphSettings.linkDistanceRange, 5, (v) => _set(_s.copyWith(linkDistance: v))),
        ],
      ),
    );
  }
}

/// One capture, with its usual actions (edit, tags, star, archive…).
class _ItemPage extends StatelessWidget {
  const _ItemPage({required this.engine, required this.planner, required this.item});
  final SyncEngine engine;
  final PlannerEngine planner;
  final Item item;

  @override
  Widget build(BuildContext context) => PlannerScope(
        engine: planner,
        child: ListenableBuilder(
          listenable: engine,
          builder: (context, _) {
            final it = engine.byId(item.id) ?? item;
            return Scaffold(
              appBar: AppBar(
                title: Text(captureName(it)),
                actions: [IconButton(tooltip: 'Actions', icon: const Icon(Icons.more_vert), onPressed: () => showItemActions(context, engine, it))],
              ),
              body: ListView(padding: const EdgeInsets.all(12), children: [ItemCard(item: it, onTap: () => showItemActions(context, engine, it))]),
            );
          },
        ),
      );
}
