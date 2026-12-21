/// Graph: every capture, tag, task, event and agent update, and how they connect (GET /v1/graph). What is shown
/// (filters, groups) and the settings saved on the phone. Same rules as the web app (src/components/graph).
library;

import 'dart:convert';
import 'dart:math' as math;

import '../api.dart';

enum GraphNodeType { note, attachment, tag, task, event, brief, ghost, other }

GraphNodeType graphNodeType(Object? v) => switch (v) {
      'note' => GraphNodeType.note,
      'attachment' => GraphNodeType.attachment,
      'tag' => GraphNodeType.tag,
      'task' => GraphNodeType.task,
      'event' => GraphNodeType.event,
      'brief' => GraphNodeType.brief,
      'ghost' => GraphNodeType.ghost,
      _ => GraphNodeType.other,
    };

/// Group names, in the order the settings list them.
const graphGroupNames = <GraphNodeType, String>{
  GraphNodeType.note: 'Notes & dumps',
  GraphNodeType.tag: 'Tags',
  GraphNodeType.event: 'Events',
  GraphNodeType.task: 'Tasks',
  GraphNodeType.brief: 'Agent updates',
  GraphNodeType.attachment: 'Attachments',
  GraphNodeType.ghost: 'Not written yet',
  GraphNodeType.other: 'Other',
};

/// ARGB colours by type. A tag with its own colour uses that instead.
const graphColors = <GraphNodeType, int>{
  GraphNodeType.note: 0xFF4C8DF6,
  GraphNodeType.tag: 0xFF3FB950,
  GraphNodeType.event: 0xFFF59E0B,
  GraphNodeType.task: 0xFF14B8A6,
  GraphNodeType.brief: 0xFFF472B6,
  GraphNodeType.attachment: 0xFF9CA3AF,
  GraphNodeType.ghost: 0xFF6B7280,
  GraphNodeType.other: 0xFF9CA3AF,
};

/// "#3fb950" / "3fb950" → ARGB; null when it is not a colour.
int? parseHexColor(String? hex) {
  if (hex == null) return null;
  final h = hex.trim().replaceFirst('#', '');
  if (!RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(h)) return null;
  return 0xFF000000 | int.parse(h, radix: 16);
}

class GraphNode {
  const GraphNode({
    required this.id,
    required this.type,
    required this.label,
    this.subtype,
    this.archived = false,
    this.done = false,
    this.unread = false,
    this.date,
    this.color,
    this.at,
  });

  /// `item:<uuid>`, `tag:<uuid>`, `entry:<uuid>`, `brief:<uuid>` or `ghost:<label>`.
  final String id;
  final GraphNodeType type;
  final String label;
  final String? subtype;
  final bool archived;
  final bool done;
  final bool unread;
  final String? date;
  final String? color;
  final String? at;

  /// The id after the prefix: the capture, tag, planner entry or brief id.
  String get rawId => id.substring(id.indexOf(':') + 1);

  int get argb => (type == GraphNodeType.tag ? parseHexColor(color) : null) ?? graphColors[type]!;

  GraphNode copyWith({bool? done}) =>
      GraphNode(id: id, type: type, label: label, subtype: subtype, archived: archived, done: done ?? this.done, unread: unread, date: date, color: color, at: at);

  factory GraphNode.fromJson(Map<String, dynamic> j) => GraphNode(
        id: '${j['id']}',
        type: graphNodeType(j['type']),
        label: j['label'] is String ? j['label'] as String : '',
        subtype: j['subtype'] is String ? j['subtype'] as String : null,
        archived: j['archived'] == true,
        done: j['done'] == true,
        unread: j['unread'] == true,
        date: j['date'] is String && (j['date'] as String).isNotEmpty ? j['date'] as String : null,
        color: j['color'] is String ? j['color'] as String : null,
        at: j['at'] is String ? j['at'] as String : null,
      );
}

class GraphLink {
  const GraphLink(this.source, this.target, this.relation);
  final String source;
  final String target;

  /// mentions | tagged | spawned_from | attached_to
  final String relation;
}

class GraphData {
  const GraphData({required this.nodes, required this.links, this.truncated = false});
  final List<GraphNode> nodes;
  final List<GraphLink> links;

  /// Only the 1,500 most recent captures were sent.
  final bool truncated;

  /// Bad rows (no id, a link without both ends) are left out; one id is kept once.
  factory GraphData.fromJson(Map<String, dynamic> j) {
    final seen = <String>{};
    final nodes = <GraphNode>[];
    for (final n in j['nodes'] is List ? j['nodes'] as List : const []) {
      if (n is! Map || n['id'] == null) continue;
      final node = GraphNode.fromJson(n.map((k, v) => MapEntry('$k', v)));
      if (node.id.isEmpty || !seen.add(node.id)) continue;
      nodes.add(node);
    }
    final links = <GraphLink>[
      for (final l in j['links'] is List ? j['links'] as List : const [])
        if (l is Map && l['source'] is String && l['target'] is String) GraphLink(l['source'] as String, l['target'] as String, '${l['relation'] ?? ''}'),
    ];
    return GraphData(nodes: nodes, links: links, truncated: j['truncated'] == true);
  }

  GraphData replace(GraphNode node) => GraphData(nodes: [for (final n in nodes) n.id == node.id ? node : n], links: links, truncated: truncated);

  Map<GraphNodeType, int> get counts {
    final c = <GraphNodeType, int>{};
    for (final n in nodes) {
      c[n.type] = (c[n.type] ?? 0) + 1;
    }
    return c;
  }
}

// ---------------------------------------------------------------------------- settings

class GraphSettings {
  const GraphSettings({
    this.showTags = true,
    this.showAttachments = true,
    this.existingOnly = false,
    this.showOrphans = true,
    this.hidden = const {},
    this.labelZoom = 1.6,
    this.arrows = false,
    this.sizeByLinks = true,
    this.center = 0.08,
    this.repel = 60,
    this.linkStrength = 0.6,
    this.linkDistance = 40,
  });

  final bool showTags;
  final bool showAttachments;

  /// Hides ghosts, archived captures and done tasks.
  final bool existingOnly;

  /// Nodes with no links (after the filters).
  final bool showOrphans;

  /// Groups switched off.
  final Set<GraphNodeType> hidden;

  /// Labels show from this zoom up.
  final double labelZoom;
  final bool arrows;
  final bool sizeByLinks;
  final double center;
  final double repel;
  final double linkStrength;
  final double linkDistance;

  static const labelZoomRange = (0.5, 4.0);
  static const centerRange = (0.0, 0.5);
  static const repelRange = (0.0, 400.0);
  static const linkStrengthRange = (0.0, 1.0);
  static const linkDistanceRange = (5.0, 200.0);

  GraphSettings copyWith({
    bool? showTags,
    bool? showAttachments,
    bool? existingOnly,
    bool? showOrphans,
    Set<GraphNodeType>? hidden,
    double? labelZoom,
    bool? arrows,
    bool? sizeByLinks,
    double? center,
    double? repel,
    double? linkStrength,
    double? linkDistance,
  }) =>
      GraphSettings(
        showTags: showTags ?? this.showTags,
        showAttachments: showAttachments ?? this.showAttachments,
        existingOnly: existingOnly ?? this.existingOnly,
        showOrphans: showOrphans ?? this.showOrphans,
        hidden: hidden ?? this.hidden,
        labelZoom: labelZoom ?? this.labelZoom,
        arrows: arrows ?? this.arrows,
        sizeByLinks: sizeByLinks ?? this.sizeByLinks,
        center: center ?? this.center,
        repel: repel ?? this.repel,
        linkStrength: linkStrength ?? this.linkStrength,
        linkDistance: linkDistance ?? this.linkDistance,
      );

  GraphSettings withGroup(GraphNodeType t, bool on) => copyWith(hidden: on ? ({...hidden}..remove(t)) : {...hidden, t});

  Map<String, dynamic> toJson() => {
        'show_tags': showTags,
        'show_attachments': showAttachments,
        'existing_only': existingOnly,
        'show_orphans': showOrphans,
        'hidden': [for (final t in hidden) t.name],
        'label_zoom': labelZoom,
        'arrows': arrows,
        'size_by_links': sizeByLinks,
        'center': center,
        'repel': repel,
        'link_strength': linkStrength,
        'link_distance': linkDistance,
      };

  /// Anything missing, unreadable or out of range falls back to the default.
  factory GraphSettings.fromJson(Object? raw) {
    const d = GraphSettings();
    if (raw is! Map) return d;
    bool b(String k, bool def) => raw[k] is bool ? raw[k] as bool : def;
    double n(String k, double def, (double, double) range) {
      final v = raw[k];
      if (v is! num || !v.isFinite) return def;
      return v.toDouble().clamp(range.$1, range.$2);
    }

    final hidden = <GraphNodeType>{
      for (final h in (raw['hidden'] is List ? raw['hidden'] as List : const []))
        for (final t in GraphNodeType.values)
          if (t.name == h) t,
    };
    return GraphSettings(
      showTags: b('show_tags', d.showTags),
      showAttachments: b('show_attachments', d.showAttachments),
      existingOnly: b('existing_only', d.existingOnly),
      showOrphans: b('show_orphans', d.showOrphans),
      hidden: hidden,
      labelZoom: n('label_zoom', d.labelZoom, labelZoomRange),
      arrows: b('arrows', d.arrows),
      sizeByLinks: b('size_by_links', d.sizeByLinks),
      center: n('center', d.center, centerRange),
      repel: n('repel', d.repel, repelRange),
      linkStrength: n('link_strength', d.linkStrength, linkStrengthRange),
      linkDistance: n('link_distance', d.linkDistance, linkDistanceRange),
    );
  }

  String encode() => jsonEncode(toJson());

  static GraphSettings decode(String? s) {
    if (s == null || s.isEmpty) return const GraphSettings();
    try {
      return GraphSettings.fromJson(jsonDecode(s));
    } on FormatException {
      return const GraphSettings();
    }
  }

  /// The forces differ (changing one reheats the layout).
  bool forcesDiffer(GraphSettings o) => center != o.center || repel != o.repel || linkStrength != o.linkStrength || linkDistance != o.linkDistance;
}

// ---------------------------------------------------------------------------- what is shown

/// The shown nodes, links between them as index pairs, and each node's link count.
class GraphViewData {
  GraphViewData(this.nodes, this.links) {
    for (var i = 0; i < nodes.length; i++) {
      index[nodes[i].id] = i;
    }
    degree = List.filled(nodes.length, 0);
    neighbours = List.generate(nodes.length, (_) => <int>{});
    for (final (a, b) in links) {
      degree[a]++;
      degree[b]++;
      neighbours[a].add(b);
      neighbours[b].add(a);
    }
  }

  final List<GraphNode> nodes;
  final List<(int, int)> links;
  final Map<String, int> index = {};
  late final List<int> degree;
  late final List<Set<int>> neighbours;
}

/// Groups and filters first, then the links between what is left, then orphans.
GraphViewData buildGraphView(GraphData data, GraphSettings s) {
  bool keep(GraphNode n) {
    if (s.hidden.contains(n.type)) return false;
    if (n.type == GraphNodeType.tag && !s.showTags) return false;
    if (n.type == GraphNodeType.attachment && !s.showAttachments) return false;
    if (s.existingOnly && (n.type == GraphNodeType.ghost || n.archived || n.done)) return false;
    return true;
  }

  final shown = data.nodes.where(keep).toList();
  final ids = {for (final n in shown) n.id};
  final raw = data.links.where((l) => l.source != l.target && ids.contains(l.source) && ids.contains(l.target)).toList();
  final degree = <String, int>{};
  for (final l in raw) {
    degree[l.source] = (degree[l.source] ?? 0) + 1;
    degree[l.target] = (degree[l.target] ?? 0) + 1;
  }
  final nodes = s.showOrphans ? shown : shown.where((n) => (degree[n.id] ?? 0) > 0).toList();
  final index = {for (var i = 0; i < nodes.length; i++) nodes[i].id: i};
  final links = <(int, int)>[
    for (final l in raw)
      if (index.containsKey(l.source) && index.containsKey(l.target)) (index[l.source]!, index[l.target]!),
  ];
  return GraphViewData(nodes, links);
}

/// Indexes of nodes whose label contains [query] (any case), in order. Empty query → null (no search).
List<int>? graphSearch(GraphViewData v, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return null;
  return [
    for (var i = 0; i < v.nodes.length; i++)
      if (v.nodes[i].label.toLowerCase().contains(q)) i,
  ];
}

/// Node radius in scene units.
double graphNodeRadius(int degree, {required bool sizeByLinks}) => 3 + (sizeByLinks ? math.sqrt(degree) * 1.8 : 1);

extension GraphApi on ApiClient {
  Future<GraphData> graph() async => GraphData.fromJson(await request('GET', '/v1/graph'));
}
