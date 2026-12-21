/// A small force-directed layout for the graph (no library): repulsion between nodes, springs along links, a pull
/// to the centre and velocity damping, cooling until it settles. The rules follow d3-force (what the web graph
/// uses), so the two look alike. Above [exactLimit] nodes, repulsion from far-away nodes is taken from a grid of
/// buckets (each acts as one heavy node at its centre of mass); nearby nodes are still exact.
library;

import 'dart:math' as math;
import 'dart:typed_data';

class ForceParams {
  const ForceParams({this.center = 0.08, this.repel = 60, this.linkStrength = 0.6, this.linkDistance = 40});

  /// Pull towards (0, 0).
  final double center;

  /// How hard nodes push each other away.
  final double repel;

  /// Spring stiffness along links (0–1).
  final double linkStrength;

  /// Spring rest length.
  final double linkDistance;
}

class ForceSimulation {
  /// [initial] positions by node index (null or missing = placed on a spiral around the centre).
  ForceSimulation({required this.count, required List<(int, int)> links, this.params = const ForceParams(), List<(double, double)?>? initial})
      : x = Float64List(count),
        y = Float64List(count),
        vx = Float64List(count),
        vy = Float64List(count) {
    final deg = List<int>.filled(count, 0);
    final ls = <(int, int)>[
      for (final (a, b) in links)
        if (a != b && a >= 0 && b >= 0 && a < count && b < count) (a, b),
    ];
    for (final (a, b) in ls) {
      deg[a]++;
      deg[b]++;
    }
    _src = Int32List(ls.length);
    _dst = Int32List(ls.length);
    _bias = Float64List(ls.length);
    for (var i = 0; i < ls.length; i++) {
      final (a, b) = ls[i];
      _src[i] = a;
      _dst[i] = b;
      _bias[i] = deg[a] / (deg[a] + deg[b]);
    }
    // The same spiral d3 starts from: even spacing, nothing on top of anything else.
    final golden = math.pi * (3 - math.sqrt(5));
    for (var i = 0; i < count; i++) {
      final p = initial != null && i < initial.length ? initial[i] : null;
      if (p != null && p.$1.isFinite && p.$2.isFinite) {
        x[i] = p.$1;
        y[i] = p.$2;
      } else {
        final r = 10 * math.sqrt(0.5 + i);
        final a = i * golden;
        x[i] = r * math.cos(a);
        y[i] = r * math.sin(a);
      }
    }
  }

  final int count;
  final Float64List x;
  final Float64List y;
  final Float64List vx;
  final Float64List vy;
  late final Int32List _src;
  late final Int32List _dst;
  late final Float64List _bias;

  /// The forces in use; change them with [setParams].
  ForceParams params;

  static const exactLimit = 300;
  static const maxTicks = 300;
  static const alphaMin = 0.001;

  /// Fraction of speed lost each tick.
  static const velocityDecay = 0.4;

  /// Cools from 1 to [alphaMin] in about [maxTicks] ticks.
  static final alphaDecay = 1 - math.pow(alphaMin, 1 / maxTicks).toDouble();

  /// No single tick moves a node further than this (keeps a bad setting from throwing nodes away).
  static const maxStep = 50.0;

  double alpha = 1;
  int ticks = 0;

  bool get settled => alpha < alphaMin || ticks >= maxTicks;

  /// New forces; the layout warms up again from where it is.
  void setParams(ForceParams p) {
    params = p;
    reheat();
  }

  void reheat([double to = 1]) {
    alpha = math.max(alpha, to);
    ticks = 0;
  }

  /// Runs until settled (or [max] ticks); returns how many ran.
  int run([int max = maxTicks]) {
    var n = 0;
    while (!settled && n < max) {
      tick();
      n++;
    }
    return n;
  }

  void tick() {
    if (settled) return;
    alpha += (0 - alpha) * alphaDecay;
    ticks++;
    _links();
    _repel();
    _gravity();
    final keep = 1 - velocityDecay;
    for (var i = 0; i < count; i++) {
      var dx = vx[i] * keep;
      var dy = vy[i] * keep;
      if (!dx.isFinite || !dy.isFinite) dx = dy = 0;
      final s = math.sqrt(dx * dx + dy * dy);
      if (s > maxStep) {
        dx *= maxStep / s;
        dy *= maxStep / s;
      }
      vx[i] = dx;
      vy[i] = dy;
      x[i] += dx;
      y[i] += dy;
    }
  }

  /// Largest speed in the last tick.
  double get maxSpeed {
    var m = 0.0;
    for (var i = 0; i < count; i++) {
      m = math.max(m, math.sqrt(vx[i] * vx[i] + vy[i] * vy[i]));
    }
    return m;
  }

  /// Tiny, repeatable nudge so two nodes on the same spot can push apart.
  double _jiggle(int i) => ((i * 9301 + 49297) % 233280) / 233280 * 1e-6 + 1e-7;

  void _links() {
    final dist = params.linkDistance;
    final k = params.linkStrength;
    if (k == 0) return;
    for (var e = 0; e < _src.length; e++) {
      final s = _src[e];
      final t = _dst[e];
      var dx = x[t] + vx[t] - x[s] - vx[s];
      var dy = y[t] + vy[t] - y[s] - vy[s];
      if (dx == 0) dx = _jiggle(e);
      if (dy == 0) dy = _jiggle(e + 1);
      var l = math.sqrt(dx * dx + dy * dy);
      l = (l - dist) / l * alpha * k;
      dx *= l;
      dy *= l;
      final b = _bias[e];
      vx[t] -= dx * b;
      vy[t] -= dy * b;
      vx[s] += dx * (1 - b);
      vy[s] += dy * (1 - b);
    }
  }

  /// Pushes node [i] away from a mass of [weight] at (px, py).
  void _push(int i, double px, double py, double weight, double strength) {
    var dx = px - x[i];
    var dy = py - y[i];
    if (dx == 0) dx = _jiggle(i);
    if (dy == 0) dy = _jiggle(i + 7);
    var l = dx * dx + dy * dy;
    // Closer than one unit counts as one unit (no infinite push).
    if (l < 1) l = math.sqrt(l);
    final w = strength * weight * alpha / l;
    vx[i] += dx * w;
    vy[i] += dy * w;
  }

  void _repel() {
    final strength = -params.repel;
    if (strength == 0 || count < 2) return;
    if (count <= exactLimit) {
      for (var i = 0; i < count; i++) {
        for (var j = 0; j < count; j++) {
          if (i != j) _push(i, x[j], y[j], 1, strength);
        }
      }
      return;
    }
    // Buckets over the current extent.
    var minX = double.infinity, minY = double.infinity, maxX = -double.infinity, maxY = -double.infinity;
    for (var i = 0; i < count; i++) {
      minX = math.min(minX, x[i]);
      maxX = math.max(maxX, x[i]);
      minY = math.min(minY, y[i]);
      maxY = math.max(maxY, y[i]);
    }
    final side = math.min(24, math.max(2, math.sqrt(count / 4).ceil()));
    final extent = math.max(maxX - minX, maxY - minY) + 1e-6;
    final cell = extent / side;
    final cellOf = Int32List(count);
    final cellCount = Int32List(side * side);
    final sumX = Float64List(side * side);
    final sumY = Float64List(side * side);
    for (var i = 0; i < count; i++) {
      final cx = ((x[i] - minX) / cell).floor().clamp(0, side - 1);
      final cy = ((y[i] - minY) / cell).floor().clamp(0, side - 1);
      final c = cy * side + cx;
      cellOf[i] = c;
      cellCount[c]++;
      sumX[c] += x[i];
      sumY[c] += y[i];
    }
    // Members of each bucket, one after another.
    final start = Int32List(side * side + 1);
    for (var c = 0; c < side * side; c++) {
      start[c + 1] = start[c] + cellCount[c];
    }
    final fill = Int32List.fromList(start.sublist(0, side * side));
    final members = Int32List(count);
    for (var i = 0; i < count; i++) {
      members[fill[cellOf[i]]++] = i;
    }
    for (var i = 0; i < count; i++) {
      final ci = cellOf[i];
      final cx = ci % side;
      final cy = ci ~/ side;
      for (var c = 0; c < side * side; c++) {
        final n = cellCount[c];
        if (n == 0) continue;
        final ox = c % side;
        final oy = c ~/ side;
        if ((ox - cx).abs() <= 1 && (oy - cy).abs() <= 1) {
          for (var m = start[c]; m < start[c + 1]; m++) {
            final j = members[m];
            if (j != i) _push(i, x[j], y[j], 1, strength);
          }
        } else {
          _push(i, sumX[c] / n, sumY[c] / n, n.toDouble(), strength);
        }
      }
    }
  }

  void _gravity() {
    final g = params.center * alpha;
    if (g == 0) return;
    for (var i = 0; i < count; i++) {
      vx[i] -= x[i] * g;
      vy[i] -= y[i] * g;
    }
  }

  /// Smallest box around every node: (left, top, right, bottom), or null with no nodes.
  (double, double, double, double)? bounds([Iterable<int>? only]) {
    var l = double.infinity, t = double.infinity, r = -double.infinity, b = -double.infinity;
    for (final i in only ?? Iterable<int>.generate(count)) {
      l = math.min(l, x[i]);
      r = math.max(r, x[i]);
      t = math.min(t, y[i]);
      b = math.max(b, y[i]);
    }
    return l.isFinite ? (l, t, r, b) : null;
  }

  /// The node at scene point (px, py) within [radius] (+ [slop]) of its centre, nearest first; -1 when none.
  int hit(double px, double py, double Function(int i) radius, {double slop = 0, Iterable<int>? among}) {
    var best = -1;
    var bestD = double.infinity;
    for (final i in among ?? Iterable<int>.generate(count)) {
      final dx = x[i] - px;
      final dy = y[i] - py;
      final d = math.sqrt(dx * dx + dy * dy);
      final reach = radius(i) + slop;
      if (d <= reach && d < bestD) {
        best = i;
        bestD = d;
      }
    }
    return best;
  }
}
