import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../../api.dart';
import '../../models.dart';
import '../../planner/ui/planner_widgets.dart' show confirm;
import '../../ui/item_card.dart';
import '../hq_models.dart';
import 'hq_widgets.dart';

const _typeIcons = {
  'note': Icons.notes,
  'link': Icons.link,
  'image': Icons.image_outlined,
  'file': Icons.description_outlined,
  'location': Icons.place_outlined,
  'voice': Icons.mic_none,
};

String captureName(Item i) {
  String? pick(String? v) => v != null && v.trim().isNotEmpty ? v.trim().split('\n').first : null;
  return pick(i.title) ?? pick(i.link?.title) ?? (i.files.isEmpty ? null : pick(i.files.first.fileName)) ?? pick(i.body) ?? pick(i.url) ?? pick(i.location?.label) ?? i.type.label;
}

/// Shows one capture, from the phone's copy when it has it.
Future<void> openCapture(BuildContext context, HqEnv env, String itemId) async {
  final nav = Navigator.of(context);
  final messenger = ScaffoldMessenger.of(context);
  try {
    final item = env.sync.byId(itemId) ?? await env.api.itemFrom('GET', '/v1/items/$itemId');
    await nav.push(MaterialPageRoute<void>(
      builder: (_) => Scaffold(
        appBar: AppBar(title: Text(captureName(item))),
        body: ListView(padding: const EdgeInsets.all(12), children: [ItemCard(item: item)]),
      ),
    ));
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(hqError(e, offline: 'Opening this needs a connection.'))));
  }
}

/// Pick one of your captures, found with the app's search (on this phone when offline).
Future<Item?> pickCapture(BuildContext context, HqEnv env, {Set<ItemType>? types}) =>
    Navigator.of(context).push<Item>(MaterialPageRoute(fullscreenDialog: true, builder: (_) => _CapturePicker(env: env, types: types)));

class _CapturePicker extends StatefulWidget {
  const _CapturePicker({required this.env, this.types});
  final HqEnv env;
  final Set<ItemType>? types;

  @override
  State<_CapturePicker> createState() => _CapturePickerState();
}

class _CapturePickerState extends State<_CapturePicker> {
  final _q = TextEditingController();
  Timer? _debounce;
  List<Item>? _found;
  bool _busy = false;
  bool _offline = false;
  String? _error;
  int _seq = 0;

  bool _fits(Item i) => !i.isLocalOnly && (widget.types == null || widget.types!.contains(i.type));

  @override
  void dispose() {
    _debounce?.cancel();
    _q.dispose();
    super.dispose();
  }

  void _changed(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), _run);
  }

  Future<void> _run() async {
    final q = _q.text.trim();
    final mine = ++_seq;
    if (q.isEmpty) {
      setState(() {
        _found = null;
        _busy = _offline = false;
        _error = null;
      });
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final hits = await widget.env.api.search({
        'q': q,
        if (widget.types != null) 'type': widget.types!.map((t) => t.name).join(','),
        'limit': '30',
      });
      if (!mounted || mine != _seq) return;
      setState(() {
        _found = hits.map((h) => h.item).toList();
        _offline = false;
      });
    } on ApiException catch (e) {
      if (!mounted || mine != _seq) return;
      setState(() {
        if (e.isOffline) {
          _found = widget.env.sync.searchLocal(q).where(_fits).toList();
          _offline = true;
        } else {
          _error = e.message;
        }
      });
    } finally {
      if (mounted && mine == _seq) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = _found ?? widget.env.sync.allItems.where(_fits).take(30).toList();
    return Scaffold(
      appBar: AppBar(title: const Text('Choose a capture')),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: TextField(
            controller: _q,
            onChanged: _changed,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hintText: 'Search your captures',
              suffixIcon: _busy ? const Padding(padding: EdgeInsets.all(14), child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))) : null,
            ),
          ),
        ),
        if (_offline) const HqNote('Offline: showing matches saved on this phone.'),
        if (_error != null) HqNote(_error!, error: true),
        Expanded(
          child: items.isEmpty
              ? Center(child: HqNote(_found == null ? 'Type to search your captures.' : 'Nothing found.'))
              : ListView.builder(
                  itemCount: items.length,
                  itemBuilder: (context, i) {
                    final item = items[i];
                    return ListTile(
                      leading: Icon(_typeIcons[item.type.name]),
                      title: Text(captureName(item), maxLines: 2, overflow: TextOverflow.ellipsis),
                      subtitle: Text(DateFormat('d MMM yyyy').format(item.createdAt.toLocal())),
                      onTap: () => Navigator.pop(context, item),
                    );
                  },
                ),
        ),
      ]),
    );
  }
}

Future<String?> _pickCategory(BuildContext context, HqSchema schema, String current) => showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (c) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.7),
          child: ListView(shrinkWrap: true, children: [
            const ListTile(title: Text('File it as', style: TextStyle(fontWeight: FontWeight.w600))),
            for (final o in schema.linkCategories)
              ListTile(title: Text(o.label), trailing: o.value == current ? const Icon(Icons.check) : null, onTap: () => Navigator.pop(c, o.value)),
          ]),
        ),
      ),
    );

/// The captures attached to a startup, or (with [target]) to one record in it. Attaching never copies; detaching keeps
/// the capture.
class HqDocuments extends StatefulWidget {
  const HqDocuments({super.key, required this.env, required this.startupId, this.target = const {}});
  final HqEnv env;
  final String startupId;

  /// e.g. {'experiment_id': id}
  final Map<String, String> target;

  @override
  State<HqDocuments> createState() => _HqDocumentsState();
}

class _HqDocumentsState extends State<HqDocuments> with AutomaticKeepAliveClientMixin {
  List<HqLink>? _links;
  String? _error;
  int _seq = 0;

  HqEnv get env => widget.env;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final mine = ++_seq;
    if (_error != null) setState(() => _error = null);
    try {
      final links = await env.api.hqLinks(widget.startupId, widget.target);
      if (mounted && mine == _seq) setState(() => _links = links);
    } catch (e) {
      if (mounted && mine == _seq) setState(() => _error = hqError(e));
    }
  }

  Future<void> _change(Future<void> Function() call) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await call();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(hqError(e))));
    }
    if (mounted) await _load();
  }

  Future<void> _add() async {
    final what = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(leading: const Icon(Icons.add_link), title: const Text('Link a capture'), onTap: () => Navigator.pop(c, 'link')),
          ListTile(leading: const Icon(Icons.note_add_outlined), title: const Text('New note'), onTap: () => Navigator.pop(c, 'note')),
        ]),
      ),
    );
    if (what == null || !mounted) return;
    if (what == 'note') {
      await Navigator.of(context).push(MaterialPageRoute<void>(fullscreenDialog: true, builder: (_) => _NewNote(env: env, startupId: widget.startupId, target: widget.target)));
      if (mounted) await _load();
      return;
    }
    final item = await pickCapture(context, env);
    if (item == null || !mounted) return;
    final category = await _pickCategory(context, env.schema, 'note');
    if (category == null || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    await _change(() async {
      final created = await env.api.hqAttach(itemId: item.id, startupId: widget.startupId, category: category, target: widget.target);
      messenger.showSnackBar(SnackBar(content: Text(created ? 'Linked' : 'Already linked here')));
    });
  }

  Future<void> _menu(HqLink link, String action) async {
    if (action == 'category') {
      final category = await _pickCategory(context, env.schema, link.category);
      if (category != null && category != link.category) await _change(() => env.api.hqLinkUpdate(link.id, category: category));
    } else if (await confirm(context, 'Detach “${link.name}”?', 'The capture itself stays in your DumpBox.', 'Detach')) {
      await _change(() => env.api.hqDetach(link.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final links = _links;
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(heroTag: null, onPressed: _add, icon: const Icon(Icons.add), label: const Text('Add document')),
      body: RefreshIndicator(
        onRefresh: _load,
        child: links == null && _error != null
            ? HqLoadError(message: _error!, onRetry: _load)
            : ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.only(top: 4, bottom: 96),
                children: [
                  if (_error != null) HqNote(_error!, error: true),
                  if (links == null) const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator())),
                  if (links != null && links.isEmpty) const HqNote('No documents yet. Link a note, file, photo or link from your DumpBox, or write a new note.'),
                  for (final l in links ?? const <HqLink>[])
                    ListTile(
                      contentPadding: const EdgeInsets.only(left: 16, right: 4),
                      leading: Icon(_typeIcons[l.type] ?? Icons.notes),
                      title: Text(l.name, maxLines: 2, overflow: TextOverflow.ellipsis),
                      subtitle: Text('${optionLabel(env.schema.linkCategories, l.category)}${l.attachedTo == null || widget.target.isNotEmpty ? '' : ' · on a ${l.attachedTo}'}'),
                      onTap: () => openCapture(context, env, l.itemId),
                      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                        IconButton(
                          tooltip: l.pinned ? 'Unpin' : 'Pin',
                          icon: Icon(l.pinned ? Icons.push_pin : Icons.push_pin_outlined),
                          onPressed: () => _change(() => env.api.hqLinkUpdate(l.id, pinned: !l.pinned)),
                        ),
                        PopupMenuButton<String>(
                          tooltip: 'More',
                          onSelected: (v) => _menu(l, v),
                          itemBuilder: (_) => const [
                            PopupMenuItem(value: 'category', child: Text('Change category')),
                            PopupMenuItem(value: 'detach', child: Text('Detach')),
                          ],
                        ),
                      ]),
                    ),
                ],
              ),
      ),
    );
  }
}

/// A new note, saved as an ordinary capture and attached. Stays open (with the text) until both are done.
class _NewNote extends StatefulWidget {
  const _NewNote({required this.env, required this.startupId, required this.target});
  final HqEnv env;
  final String startupId;
  final Map<String, String> target;

  @override
  State<_NewNote> createState() => _NewNoteState();
}

class _NewNoteState extends State<_NewNote> {
  final _title = TextEditingController();
  final _body = TextEditingController();
  final String _id = const Uuid().v4();
  String _category = 'note';
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    _body.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final title = _title.text.trim().isEmpty ? null : _title.text.trim();
    final body = _body.text.trim().isEmpty ? null : _body.text;
    if (title == null && body == null) {
      setState(() => _error = 'Write something first');
      return;
    }
    final env = widget.env;
    final nav = Navigator.of(context);
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final item = await env.api.createItem({'id': _id, 'type': 'note', 'title': title, 'body': body, 'source': env.sync.source});
      // An earlier try may already have saved it with different text.
      if (item.title != title || item.body != body) await env.api.request('PATCH', '/v1/items/$_id', body: {'title': title, 'body': body});
      await env.api.hqAttach(itemId: _id, startupId: widget.startupId, category: _category, target: widget.target);
      env.sync.nudge();
      nav.pop();
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = hqError(e, offline: 'Saving needs a connection.');
          _saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('New note'), actions: [TextButton(onPressed: _saving ? null : _save, child: Text(_saving ? 'Saving…' : 'Save'))]),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          if (_error != null) Padding(padding: const EdgeInsets.only(bottom: 12), child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
          TextField(controller: _title, textCapitalization: TextCapitalization.sentences, decoration: const InputDecoration(labelText: 'Title (optional)')),
          const SizedBox(height: 12),
          TextField(controller: _body, autofocus: true, minLines: 6, maxLines: 16, textCapitalization: TextCapitalization.sentences, decoration: const InputDecoration(labelText: 'Note', alignLabelWithHint: true)),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            initialValue: _category,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Category'),
            items: [for (final o in widget.env.schema.linkCategories) DropdownMenuItem(value: o.value, child: Text(o.label))],
            onChanged: (v) => _category = v ?? 'note',
          ),
        ],
      ),
    );
  }
}
