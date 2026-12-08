import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../../api.dart';
import '../../models.dart';
import '../../planner/recurrence.dart';
import '../../planner/ui/planner_widgets.dart' show confirm;
import '../hq_models.dart';
import 'hq_documents.dart' show pickCapture;
import 'hq_extras.dart';
import 'hq_widgets.dart';

class HqEditorResult {
  const HqEditorResult(this.record, {this.deleted = false});
  final HqRecord record;
  final bool deleted;
}

/// Opens the editor for [record], or a blank one of type [resource]. [fixed] holds the parent ids of a new record
/// (startup_id, customer_id, metric_id). Returns null when nothing changed. After a delete an "Undo" is offered, and
/// [onRestored] is called if it is used.
Future<HqEditorResult?> openHqEditor(
  BuildContext context,
  HqEnv env, {
  required String resource,
  HqRecord? record,
  Map<String, dynamic> fixed = const {},
  String? title,
  VoidCallback? onRestored,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final result = await Navigator.of(context).push<HqEditorResult>(
    MaterialPageRoute(
      fullscreenDialog: record == null,
      builder: (_) => HqEditor(env: env, resource: env.schema.of(resource), record: record, fixed: fixed, title: title),
    ),
  );
  if (result != null && result.deleted) {
    messenger.showSnackBar(SnackBar(
      content: Text('${env.schema.of(resource).label} deleted'),
      // Goes away by itself: left up it would cover the "New …" button.
      persist: false,
      duration: const Duration(seconds: 8),
      action: SnackBarAction(
        label: 'Undo',
        onPressed: () async {
          try {
            await env.api.hqRestore(resource, result.record.id);
            if (resource == 'startups') env.planner.sync();
            onRestored?.call();
          } catch (e) {
            messenger.showSnackBar(SnackBar(content: Text(hqError(e, offline: 'Undo needs a connection.'))));
          }
        },
      ),
    ));
  }
  return result;
}

const _textTypes = {'string', 'text', 'url', 'urls', 'number', 'integer', 'currency'};

/// One form for every record type, built from the server's field list. Saving sends only the changed fields with the
/// version they were read at.
class HqEditor extends StatefulWidget {
  const HqEditor({super.key, required this.env, required this.resource, this.record, this.fixed = const {}, this.title});
  final HqEnv env;
  final HqResource resource;
  final HqRecord? record;
  final Map<String, dynamic> fixed;
  final String? title;

  @override
  State<HqEditor> createState() => _HqEditorState();
}

class _HqEditorState extends State<HqEditor> {
  late HqRecord? _record = widget.record;
  Map<String, String> _base = {};
  final _values = <String, String>{};
  final _text = <String, TextEditingController>{};
  final _refs = <String, List<HqRecord>>{};
  final _refFailed = <String>{};
  final _scroll = ScrollController();

  /// Made once, so pressing Save again after a lost connection cannot make a second record.
  final String _newId = const Uuid().v4();
  bool _saving = false;
  String? _error;

  HqResource get resource => widget.resource;
  bool get _isNew => _record == null;

  /// Parents are set when a record is made and never change, so they are not in the form.
  late final List<HqField> _fields = resource.fields.where((f) => !f.fixed).toList();

  @override
  void initState() {
    super.initState();
    _loadFrom(widget.record);
    _loadRefs();
  }

  @override
  void dispose() {
    for (final c in _text.values) {
      c.dispose();
    }
    _scroll.dispose();
    super.dispose();
  }

  String _stringOf(HqField f, Object? v) {
    if (v == null) return '';
    if (v is num) return plainNumber(v);
    if (v is List) return v.join('\n');
    return '$v';
  }

  void _loadFrom(HqRecord? record) {
    _base = {};
    for (final f in _fields) {
      var s = record == null ? (f.defaultValue ?? '') : _stringOf(f, record[f.key]);
      if (record == null && s.isEmpty && f.notNull) {
        // "Today" and "now" by this phone's clock, not the server's.
        if (f.type == 'date') s = todayLocal();
        if (f.type == 'datetime') s = DateTime.now().toUtc().toIso8601String();
      }
      _base[f.key] = _values[f.key] = s;
      if (_textTypes.contains(f.type)) (_text[f.key] ??= TextEditingController()).text = s;
    }
  }

  /// The choices for "Project", "Customer", "Blocked by"…: records of the same startup.
  Future<void> _loadRefs() async {
    final startupId = (widget.fixed['startup_id'] as String?) ?? widget.record?.startupId;
    final wanted = {for (final f in _fields) if (f.type == 'ref' && f.ref != 'startups') f.ref!};
    for (final ref in wanted) {
      try {
        final list = await widget.env.api.hqList(ref, {'startup_id': ?startupId});
        if (mounted) setState(() => _refs[ref] = list);
      } catch (_) {
        if (mounted) setState(() => _refFailed.add(ref));
      }
    }
  }

  void _readText() {
    for (final e in _text.entries) {
      _values[e.key] = e.value.text;
    }
  }

  List<String> _lines(String s) => s.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).toList();

  /// The value as the API takes it; null clears.
  Object? _json(HqField f, String s) {
    final t = s.trim();
    if (f.type == 'urls') return _lines(t);
    if (t.isEmpty) return null;
    return switch (f.type) {
      'number' => num.parse(t.replaceAll(',', '')),
      'integer' => int.parse(t),
      'currency' => t.toUpperCase(),
      _ => t,
    };
  }

  bool _same(HqField f, String a, String b) {
    final x = a.trim();
    final y = b.trim();
    if (x == y) return true;
    switch (f.type) {
      case 'number' || 'integer':
        final n = num.tryParse(x.replaceAll(',', ''));
        return n != null && n == num.tryParse(y);
      case 'datetime':
        final d = DateTime.tryParse(x);
        final e = DateTime.tryParse(y);
        return d != null && e != null && d.isAtSameMomentAs(e);
      case 'currency':
        return x.toUpperCase() == y.toUpperCase();
      case 'urls':
        return _lines(x).join('\n') == _lines(y).join('\n');
      default:
        return false;
    }
  }

  Map<String, dynamic> _changes() => {
        for (final f in _fields)
          if (!_same(f, _values[f.key] ?? '', _base[f.key] ?? '') && !((_values[f.key] ?? '').trim().isEmpty && !f.clearable && !f.required))
            f.key: _json(f, _values[f.key] ?? ''),
      };

  Map<String, dynamic> _newBody() => {
        'id': _newId,
        ...widget.fixed,
        for (final f in _fields)
          if ((_values[f.key] ?? '').trim().isNotEmpty) f.key: _json(f, _values[f.key]!),
      };

  /// The same rules the server applies, said in words next to the form.
  String? _problem() {
    for (final f in _fields) {
      final s = (_values[f.key] ?? '').trim();
      if (s.isEmpty) {
        if (f.required) return '${f.label} is needed';
        continue;
      }
      switch (f.type) {
        case 'number':
          final n = num.tryParse(s.replaceAll(',', ''));
          if (n == null || !n.isFinite || n.abs() > 999999999999) return '${f.label} must be a number';
          if (f.min != null && n < f.min!) return '${f.label} must be at least ${f.min}';
        case 'integer':
          final n = int.tryParse(s);
          final lo = f.min ?? 0;
          final hi = f.max ?? 1000000;
          if (n == null || n < lo || n > hi) return '${f.label} must be a whole number from $lo to $hi';
        case 'url':
          if (!isHttpLink(s) || s.contains(RegExp(r'\s')) || s.length > 500) return '${f.label} must be a link starting with http:// or https://';
        case 'urls':
          final links = _lines(s);
          if (links.length > 10) return '${f.label}: at most 10';
          if (links.any((l) => !isHttpLink(l) || l.contains(RegExp(r'\s')) || l.length > 500)) return '${f.label}: every line must start with http:// or https://';
        case 'currency':
          if (!RegExp(r'^[A-Za-z]{3}$').hasMatch(s)) return 'Use a three-letter currency, like INR';
        case 'text':
          if (utf8.encode(s).length > 20000) return '${f.label} is too long';
      }
    }
    return null;
  }

  void _show(String message) {
    setState(() => _error = message);
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<void> _save() async {
    _readText();
    final problem = _problem();
    if (problem != null) return _show(problem);
    final nav = Navigator.of(context);
    if (!_isNew && _changes().isEmpty) return nav.pop();
    setState(() {
      _saving = true;
      _error = null;
    });
    final api = widget.env.api;
    try {
      HqRecord saved;
      if (_isNew) {
        final r = await api.hqCreate(resource.key, _newBody());
        saved = r.record;
        if (!r.created) {
          // An earlier try had reached the server: send whatever was changed since.
          _base = {for (final f in _fields) f.key: _stringOf(f, r.record[f.key])};
          final more = _changes();
          if (more.isNotEmpty) saved = await api.hqUpdate(resource.key, r.record.id, more, r.record.version);
        }
      } else {
        saved = await api.hqUpdate(resource.key, _record!.id, _changes(), _record!.version);
      }
      nav.pop(HqEditorResult(saved));
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.status == 409 && !_isNew) {
        // Changed on the web or another phone since this opened: show the latest and overwrite nothing unseen.
        try {
          final fresh = await api.hqRecord(resource.key, _record!.id);
          if (!mounted) return;
          setState(() {
            _record = fresh;
            _loadFrom(fresh);
          });
          _show('This changed somewhere else. The latest is shown; make your change again.');
        } catch (_) {
          if (mounted) _show(e.message);
        }
      } else {
        _show(hqError(e, offline: 'Saving needs a connection.'));
      }
    } catch (e) {
      if (mounted) _show(hqError(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _delete() async {
    final record = _record!;
    final name = hqRecordName(resource, record);
    final also = switch (resource.key) {
      'startups' => 'Its projects, tasks, customers, money and everything else in it are deleted too.',
      'customers' => 'Its conversations are deleted too.',
      'metrics' => 'Its readings are deleted too.',
      _ => null,
    };
    if (!await confirm(context, 'Delete “${name.length > 60 ? '${name.substring(0, 60)}…' : name}”?', also, 'Delete') || !mounted) return;
    final nav = Navigator.of(context);
    setState(() => _saving = true);
    try {
      await widget.env.api.hqDelete(resource.key, record.id);
      // Its tasks went to the bin with it.
      if (resource.key == 'startups') widget.env.planner.sync();
      nav.pop(HqEditorResult(record, deleted: true));
    } catch (e) {
      if (mounted) _show(hqError(e, offline: 'Deleting needs a connection.'));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _set(String key, String value) => setState(() => _values[key] = value);

  Future<void> _pickDate(HqField f) async {
    final current = DateTime.tryParse(_values[f.key] ?? '') ?? DateTime.now();
    final d = await showDatePicker(context: context, initialDate: current, firstDate: DateTime(2000), lastDate: DateTime(2100), helpText: f.label);
    if (d != null) _set(f.key, makeDate(d.year, d.month, d.day));
  }

  Future<void> _pickDateTime(HqField f) async {
    final current = DateTime.tryParse(_values[f.key] ?? '')?.toLocal() ?? DateTime.now();
    final d = await showDatePicker(context: context, initialDate: current, firstDate: DateTime(2000), lastDate: DateTime(2100), helpText: f.label);
    if (d == null || !mounted) return;
    final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(current));
    if (t == null) return;
    _set(f.key, DateTime(d.year, d.month, d.day, t.hour, t.minute).toUtc().toIso8601String());
  }

  Widget _picker(HqField f, String label, String shown, String hint, IconData icon, VoidCallback onTap) {
    final v = _values[f.key] ?? '';
    return InkWell(
      onTap: onTap,
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          suffixIcon: v.isEmpty || !f.clearable ? Icon(icon) : IconButton(tooltip: 'Clear ${f.label}', icon: const Icon(Icons.clear), onPressed: () => _set(f.key, '')),
        ),
        child: Text(v.isEmpty ? hint : shown, style: v.isEmpty ? TextStyle(color: Theme.of(context).hintColor) : null),
      ),
    );
  }

  Widget _dropdown(HqField f, String label, List<DropdownMenuItem<String>> items, {String? helper}) => DropdownButtonFormField<String>(
        // A new key when the record or the choices are reloaded, so the field shows the fresh value.
        key: ValueKey('${f.key}-${_record?.version}-${items.length}'),
        initialValue: _values[f.key] ?? '',
        isExpanded: true,
        decoration: InputDecoration(labelText: label, helperText: helper),
        items: items,
        onChanged: (x) => _set(f.key, x ?? ''),
      );

  DropdownMenuItem<String> _item(String value, String text) => DropdownMenuItem(value: value, child: Text(text, overflow: TextOverflow.ellipsis));

  Widget _field(HqField f) {
    final label = f.required ? '${f.label} *' : f.label;
    final v = _values[f.key] ?? '';
    switch (f.type) {
      case 'select':
        return _dropdown(f, label, [
          if (f.clearable || v.isEmpty) _item('', '—'),
          if (v.isNotEmpty && !f.options.any((o) => o.value == v)) _item(v, optionLabel(f.options, v)),
          for (final o in f.options) _item(o.value, o.label),
        ]);
      case 'ref':
        final target = widget.env.schema.of(f.ref!);
        final list = _refs[f.ref]?.where((r) => r.id != _record?.id).toList();
        return _dropdown(
          f,
          label,
          [
            _item('', '—'),
            if (v.isNotEmpty && !(list?.any((r) => r.id == v) ?? false)) _item(v, list == null ? 'Current ${target.label.toLowerCase()}' : '(no longer there)'),
            for (final r in list ?? const <HqRecord>[]) _item(r.id, hqRecordName(target, r)),
          ],
          helper: _refFailed.contains(f.ref) ? 'Could not load the choices' : null,
        );
      case 'date':
        return _picker(f, label, hqDay(v), 'Pick a date', Icons.event, () => _pickDate(f));
      case 'datetime':
        return _picker(f, label, hqWhen(v), 'Pick date and time', Icons.schedule, () => _pickDateTime(f));
      case 'image':
        final item = v.isEmpty ? null : widget.env.sync.byId(v);
        final name = item?.title ?? (item == null || item.files.isEmpty ? 'Picture chosen' : item.files.first.fileName);
        return _picker(f, label, name, 'Choose from your pictures', Icons.image_outlined, () async {
          final picked = await pickCapture(context, widget.env, types: {ItemType.image});
          if (picked != null) _set(f.key, picked.id);
        });
    }
    final long = f.type == 'text' || f.type == 'urls';
    final isUrl = f.type == 'url';
    final c = _text[f.key]!;
    return TextField(
      key: ValueKey('hq-${f.key}'),
      controller: c,
      autofocus: _isNew && f.required && v.isEmpty && f == _fields.firstWhere((x) => x.required && _textTypes.contains(x.type), orElse: () => f),
      minLines: long ? 2 : 1,
      maxLines: long ? 8 : 1,
      keyboardType: switch (f.type) {
        'number' => const TextInputType.numberWithOptions(decimal: true, signed: true),
        'integer' => TextInputType.number,
        'url' => TextInputType.url,
        'text' || 'urls' => TextInputType.multiline,
        _ => f.key == 'email' ? TextInputType.emailAddress : (f.key == 'phone' ? TextInputType.phone : TextInputType.text),
      },
      textCapitalization: f.type == 'currency'
          ? TextCapitalization.characters
          : ((f.type == 'string' && f.key != 'email') || f.type == 'text' ? TextCapitalization.sentences : TextCapitalization.none),
      inputFormatters: [
        if (f.type == 'string') LengthLimitingTextInputFormatter(f.max?.toInt() ?? 200),
        if (f.type == 'currency') LengthLimitingTextInputFormatter(3),
      ],
      decoration: InputDecoration(
        labelText: label,
        helperText: f.help,
        suffixIcon: isUrl
            ? IconButton(
                tooltip: 'Open link',
                icon: const Icon(Icons.open_in_new),
                onPressed: () {
                  if (c.text.trim().isNotEmpty) openHttpLink(context, c.text);
                },
              )
            : null,
      ),
    );
  }

  /// Notes (and documents) of a saved record. Startups have theirs on their own screen.
  Widget? _extras() {
    final record = _record;
    final startupId = record?.startupId;
    final entity = {for (final x in resourceOfEntity.entries) x.value: x.key}[resource.key];
    if (record == null || startupId == null || entity == null || entity == 'startup') return null;
    final linkKey = hqDocumentTargets[resource.key];
    final experiment = entity == 'experiment';
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.forum_outlined),
        title: Text(experiment ? 'Observations & evidence' : (linkKey == null ? 'Notes & history' : 'Notes & documents')),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => HqExtrasScreen(env: widget.env, startupId: startupId, entity: entity, entityId: record.id, linkKey: linkKey, title: hqRecordName(resource, record)),
        )),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final noun = resource.label.toLowerCase();
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title ?? (_isNew ? 'New $noun' : 'Edit $noun')),
        actions: [
          if (!_isNew) IconButton(tooltip: 'Delete', icon: const Icon(Icons.delete_outline), onPressed: _saving ? null : _delete),
          TextButton(onPressed: _saving ? null : _save, child: Text(_saving ? 'Saving…' : 'Save')),
        ],
      ),
      body: SafeArea(
        // A Column, not a lazy list: every field keeps its state while scrolled out of view.
        child: SingleChildScrollView(
          controller: _scroll,
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            for (final f in _fields) Padding(padding: const EdgeInsets.only(top: 12), child: _field(f)),
            ?_extras(),
          ]),
        ),
      ),
    );
  }
}
