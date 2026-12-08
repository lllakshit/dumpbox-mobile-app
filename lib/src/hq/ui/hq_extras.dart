/// Comments, history and documents of one record (or of the startup itself).
library;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../hq_models.dart';
import 'hq_documents.dart';
import 'hq_widgets.dart';

/// Which record types can hold documents, and the link field that says which one.
const hqDocumentTargets = {
  'projects': 'project_id',
  'customers': 'customer_id',
  'experiments': 'experiment_id',
  'decisions': 'decision_id',
  'finance': 'finance_id',
};

/// A comment box with the history under it. With [entityId] null it covers the whole startup.
class HqComments extends StatefulWidget {
  const HqComments({super.key, required this.env, required this.startupId, this.entity = 'startup', this.entityId, this.hint = 'Add a comment'});
  final HqEnv env;
  final String startupId;
  final String entity;
  final String? entityId;
  final String hint;

  @override
  State<HqComments> createState() => HqCommentsState();
}

class HqCommentsState extends State<HqComments> {
  List<HqActivity>? _activity;
  String? _error;
  final _comment = TextEditingController();
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    reload();
  }

  @override
  void dispose() {
    _comment.dispose();
    super.dispose();
  }

  Future<void> reload() async {
    if (_error != null) setState(() => _error = null);
    try {
      final activity = await widget.env.api.hqActivity(widget.startupId, widget.entityId);
      if (mounted) setState(() => _activity = activity);
    } catch (e) {
      if (mounted) setState(() => _error = hqError(e));
    }
  }

  Future<void> _send() async {
    final text = _comment.text.trim();
    if (text.isEmpty || _sending) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _sending = true);
    try {
      await widget.env.api.hqComment(widget.startupId, text, entity: widget.entity, entityId: widget.entityId);
      _comment.clear();
      await reload();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(hqError(e, offline: 'Commenting needs a connection.'))));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: TextField(
            controller: _comment,
            minLines: 1,
            maxLines: 4,
            maxLength: 2000,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(
              hintText: widget.hint,
              counterText: '',
              suffixIcon: IconButton(tooltip: 'Post comment', icon: const Icon(Icons.send), onPressed: _sending ? null : _send),
            ),
          ),
        ),
        if (_error != null) HqNote(_error!, error: true),
        if (_activity == null && _error == null) const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
        if (_activity != null && _activity!.isEmpty) const HqNote('Nothing has happened yet.'),
        for (final a in _activity ?? const <HqActivity>[])
          ListTile(
            dense: true,
            leading: Icon(a.action == 'comment' ? Icons.chat_bubble_outline : Icons.history, size: 20),
            title: Text(a.action == 'comment' ? a.summary : '${entityLabel(a.entity)} ${a.action == 'status' ? 'changed' : a.action}: ${a.summary}'),
            subtitle: a.at == null ? null : Text(DateFormat('d MMM yyyy, h:mm a').format(a.at!)),
          ),
      ]);
}

/// One record's notes and, where the type can hold them, its documents.
class HqExtrasScreen extends StatelessWidget {
  const HqExtrasScreen({super.key, required this.env, required this.startupId, required this.entity, required this.entityId, required this.title, this.linkKey});
  final HqEnv env;
  final String startupId;
  final String entity;
  final String entityId;
  final String title;

  /// The link field for documents on this record; null when it cannot hold any.
  final String? linkKey;

  @override
  Widget build(BuildContext context) {
    final experiment = entity == 'experiment';
    final notes = experiment ? 'Observations' : 'Notes';
    final documents = experiment ? 'Evidence' : 'Documents';
    final comments = ListView(padding: const EdgeInsets.only(top: 12, bottom: 32), children: [
      HqComments(env: env, startupId: startupId, entity: entity, entityId: entityId, hint: experiment ? 'Write down what you saw' : 'Add a note'),
    ]);
    final key = linkKey;
    if (key == null) {
      return Scaffold(appBar: AppBar(title: Text(title)), body: comments);
    }
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(title: Text(title), bottom: TabBar(tabs: [Tab(text: notes), Tab(text: documents)])),
        body: TabBarView(children: [comments, HqDocuments(env: env, startupId: startupId, target: {key: entityId})]),
      ),
    );
  }
}
