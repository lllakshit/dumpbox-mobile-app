import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../api.dart';
import '../tracker_models.dart';

/// Opens the editor for [row], or a blank one for a new row in [tab]. Returns the saved row, or null when nothing was saved.
Future<TrackerRow?> openTrackerEditor(BuildContext context, {required ApiClient api, required TrackerTab tab, TrackerRow? row}) {
  return Navigator.of(context).push<TrackerRow>(
    MaterialPageRoute(builder: (_) => TrackerEditor(api: api, tab: tab, row: row), fullscreenDialog: row == null),
  );
}

/// Every column of the tab in one form, built from the sheet's columns: dropdowns use the sheet's options, dates use a
/// picker and are stored as DD-MMM-YYYY, long fields get several lines. Saving sends only the changed cells.
class TrackerEditor extends StatefulWidget {
  const TrackerEditor({super.key, required this.api, required this.tab, this.row});
  final ApiClient api;
  final TrackerTab tab;
  final TrackerRow? row;

  @override
  State<TrackerEditor> createState() => _TrackerEditorState();
}

class _TrackerEditorState extends State<TrackerEditor> {
  late TrackerRow? _row = widget.row;
  late Map<String, String> _base;
  late Map<String, String> _values;
  final _text = <String, TextEditingController>{};
  bool _saving = false;
  String? _error;

  TrackerTab get tab => widget.tab;
  bool get _isNew => _row == null;

  @override
  void initState() {
    super.initState();
    _loadFrom(widget.row);
  }

  void _loadFrom(TrackerRow? row) {
    _base = {for (final h in tab.headers) h: row?.data[h] ?? ''};
    _values = {..._base};
    // A new row shows its starting status; it is sent only if changed (the server sets the same default, and an
    // opportunity that already exists keeps its own status).
    if (row == null) _base[tab.status] = _values[tab.status] = tab.firstStatus;
    for (final h in tab.headers) {
      if (tab.dropdowns.containsKey(h) || tab.dates.contains(h)) continue;
      (_text[h] ??= TextEditingController()).text = _values[h] ?? '';
    }
  }

  @override
  void dispose() {
    for (final c in _text.values) {
      c.dispose();
    }
    super.dispose();
  }

  Map<String, String> _changes() {
    for (final e in _text.entries) {
      _values[e.key] = e.value.text;
    }
    return {
      for (final h in tab.headers)
        if ((_values[h] ?? '').trim() != (_base[h] ?? '').trim()) h: (_values[h] ?? '').trim(),
    };
  }

  void _set(String h, String v) {
    setState(() {
      _values[h] = v;
      // Choosing "Applied" is the confirmation: fill today's Date Applied when empty (still editable before saving).
      if (h == tab.status && v == 'Applied' && tab.headers.contains('Date Applied') && (_values['Date Applied'] ?? '').isEmpty) {
        _values['Date Applied'] = formatSheetDate(DateTime.now());
      }
    });
  }

  Future<void> _save() async {
    final changes = _changes();
    final messenger = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    if (_isNew && (changes[tab.title] ?? '').isEmpty) {
      setState(() => _error = '${tab.title} is needed');
      return;
    }
    if (!_isNew && changes.isEmpty) {
      nav.pop();
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      if (_isNew) {
        final r = await widget.api.createTrackerRow(tab.key, changes);
        messenger.showSnackBar(SnackBar(
          content: Text(r.duplicateOf != null ? 'Already there as ${r.duplicateOf} · filled its empty fields' : 'Added ${r.row.recordId} · goes to the sheet on its next run'),
        ));
        nav.pop(r.row);
      } else {
        final saved = await widget.api.updateTrackerRow(_row!.id, changes, _row!.version);
        messenger.showSnackBar(const SnackBar(content: Text('Saved · goes to the sheet on its next run')));
        nav.pop(saved);
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.status == 409 && !_isNew) {
        // Changed elsewhere (the sheet, the web) since this opened: show the latest and keep nothing silently.
        try {
          final fresh = await widget.api.trackerRow(_row!.id);
          if (!mounted) return;
          setState(() {
            _row = fresh;
            _loadFrom(fresh);
            _error = 'This row changed in the sheet or on another device. The latest is shown; make your change again.';
          });
        } catch (_) {
          setState(() => _error = e.message);
        }
      } else {
        setState(() => _error = e.isOffline ? 'Saving needs a connection.' : e.message);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _pickDate(String h) async {
    final current = parseSheetDate(_values[h] ?? '') ?? DateTime.now();
    final picked = await showDatePicker(context: context, initialDate: current, firstDate: DateTime(2015), lastDate: DateTime(2040), helpText: h);
    if (picked != null) _set(h, formatSheetDate(picked));
  }

  Widget _field(String h) {
    final label = h == tab.title ? '$h *' : h;
    final options = tab.dropdowns[h];
    if (options != null) {
      final v = _values[h] ?? '';
      final offList = v.isNotEmpty && !options.contains(v);
      return DropdownButtonFormField<String>(
        // A new key when the row is reloaded after a clash, so the field shows the fresh value.
        key: ValueKey('$h-${_row?.version}'),
        initialValue: v,
        isExpanded: true,
        decoration: InputDecoration(labelText: label),
        items: [
          const DropdownMenuItem(value: '', child: Text('—')),
          if (offList) DropdownMenuItem(value: v, child: Text('$v (from the sheet)')),
          for (final o in options) DropdownMenuItem(value: o, child: Text(o)),
        ],
        onChanged: (x) => _set(h, x ?? ''),
      );
    }
    if (tab.dates.contains(h)) {
      final v = _values[h] ?? '';
      return InkWell(
        onTap: () => _pickDate(h),
        child: InputDecorator(
          decoration: InputDecoration(
            labelText: label,
            suffixIcon: v.isEmpty
                ? const Icon(Icons.event)
                : IconButton(tooltip: 'Clear $h', icon: const Icon(Icons.clear), onPressed: () => _set(h, '')),
          ),
          child: Text(v.isEmpty ? 'Pick a date' : v, style: v.isEmpty ? TextStyle(color: Theme.of(context).hintColor) : null),
        ),
      );
    }
    final isUrl = h == tab.url || h.endsWith('URL') || h == 'Website' || h == 'LinkedIn';
    final long = tab.long.contains(h);
    final c = _text[h]!;
    return TextField(
      key: ValueKey('text-$h'),
      controller: c,
      minLines: long ? 2 : 1,
      maxLines: long ? 6 : 1,
      keyboardType: isUrl ? TextInputType.url : (h == 'Email' ? TextInputType.emailAddress : TextInputType.text),
      textCapitalization: isUrl || h == 'Email' ? TextCapitalization.none : TextCapitalization.sentences,
      decoration: InputDecoration(
        labelText: label,
        suffixIcon: isUrl
            ? IconButton(
                tooltip: 'Open link',
                icon: const Icon(Icons.open_in_new),
                onPressed: () {
                  final raw = c.text.trim();
                  if (raw.isEmpty) return;
                  final uri = Uri.tryParse(raw.contains('://') ? raw : 'https://$raw');
                  if (uri != null) launchUrl(uri, mode: LaunchMode.externalApplication);
                },
              )
            : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final row = _row;
    return Scaffold(
      appBar: AppBar(
        title: Text(row == null ? 'New · ${tab.short}' : row.recordId),
        actions: [
          TextButton(onPressed: _saving ? null : _save, child: Text(_saving ? 'Saving…' : 'Save')),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            Text(
              row == null
                  ? 'Gets the next ${tab.prefix} number. Status starts at ${tab.firstStatus}; it never turns Applied by itself.'
                  : '${tab.name}${row.pendingSheet ? ' · waiting for the sheet script' : ''}',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
            for (final h in tab.editOrder) Padding(padding: const EdgeInsets.only(top: 12), child: _field(h)),
          ],
        ),
      ),
    );
  }
}
