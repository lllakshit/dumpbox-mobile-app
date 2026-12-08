import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../api.dart';
import '../../planner/planner_engine.dart';
import '../../sync_engine.dart';
import '../hq_models.dart';

/// What every Startup HQ screen needs.
class HqEnv {
  const HqEnv({required this.api, required this.planner, required this.sync, required this.schema});
  final ApiClient api;
  final PlannerEngine planner;

  /// Captures: documents are ordinary captures attached to a startup.
  final SyncEngine sync;
  final HqSchema schema;
}

String hqError(Object e, {String offline = 'Startup HQ needs a connection.'}) =>
    e is ApiException ? (e.isOffline ? offline : e.message) : 'Something went wrong';

void hqSnack(BuildContext context, String message) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));

Future<void> openHttpLink(BuildContext context, String raw) async {
  final messenger = ScaffoldMessenger.of(context);
  if (!isHttpLink(raw)) {
    messenger.showSnackBar(const SnackBar(content: Text('Only http and https links can be opened')));
    return;
  }
  try {
    await launchUrl(Uri.parse(raw.trim()), mode: LaunchMode.externalApplication);
  } catch (_) {
    messenger.showSnackBar(const SnackBar(content: Text('Could not open the link')));
  }
}

/// The same small upper-case heading the Browse screen uses.
class HqHeader extends StatelessWidget {
  const HqHeader(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 6),
        child: Text(
          text.toUpperCase(),
          style: TextStyle(fontSize: 12, letterSpacing: 0.8, fontWeight: FontWeight.w600, color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      );
}

/// A muted line: empty states and explanations.
class HqNote extends StatelessWidget {
  const HqNote(this.text, {super.key, this.error = false});
  final String text;
  final bool error;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Text(text, style: TextStyle(color: error ? c.error : c.onSurfaceVariant)),
    );
  }
}

/// Nothing could be loaded: why, and a way to try again.
class HqLoadError extends StatelessWidget {
  const HqLoadError({super.key, required this.message, required this.onRetry});
  final String message;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) => ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          const SizedBox(height: 80),
          Padding(padding: const EdgeInsets.symmetric(horizontal: 32), child: Text(message, textAlign: TextAlign.center)),
          Center(child: TextButton(onPressed: onRetry, child: const Text('Try again'))),
        ],
      );
}

/// A small tinted chip: stage, status, priority.
class HqChip extends StatelessWidget {
  const HqChip(this.text, {super.key, this.value});
  final String text;

  /// The stored value, to pick the colour.
  final String? value;

  static const _good = {'active', 'done', 'completed', 'passed', 'won', 'accepted', 'running', 'revenue', 'investment'};
  static const _bad = {'blocked', 'failed', 'lost', 'not_interested', 'rejected', 'cancelled', 'dropped', 'urgent', 'expense'};

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final color = _good.contains(value) ? const Color(0xFF2E8B57) : (_bad.contains(value) ? c.error : c.onSurfaceVariant);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(6)),
      child: Text(text, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: color, fontWeight: FontWeight.w600)),
    );
  }
}

/// One money line per currency; currencies are never mixed.
class HqMoneyCard extends StatelessWidget {
  const HqMoneyCard({super.key, required this.money, this.month = false});
  final HqMoney money;

  /// Also show this month's revenue and expense.
  final bool month;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    Widget part(String label, double v) => Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(label, style: TextStyle(fontSize: 12, color: c.onSurfaceVariant)),
          Text(formatMoney(v, money.currency), style: const TextStyle(fontWeight: FontWeight.w600)),
        ]);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: SizedBox(
            width: double.infinity,
            child: Wrap(spacing: 20, runSpacing: 8, children: [
              part('Revenue', money.revenue),
              part('Expense', money.expense),
              part('Investment', money.investment),
              if (month) part('Revenue this month', money.monthRevenue),
              if (month) part('Expense this month', money.monthExpense),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Every filled field of a record, read-only. Links open (http/https only).
class HqFieldList extends StatelessWidget {
  const HqFieldList({super.key, required this.resource, required this.record, this.skip = const {}});
  final HqResource resource;
  final HqRecord record;

  /// Fields already shown above.
  final Set<String> skip;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (final f in resource.fields)
        if (!skip.contains(f.key) && hqValue(f, record).isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
            child: SizedBox(
              width: double.infinity,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(f.label, style: TextStyle(fontSize: 12, color: c.onSurfaceVariant)),
                if (f.type == 'url' || f.type == 'urls')
                  for (final link in hqValue(f, record).split('\n'))
                    InkWell(
                      onTap: () => openHttpLink(context, link),
                      child: Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: Text(link, style: TextStyle(color: c.primary))),
                    )
                else
                  SelectableText(hqValue(f, record)),
              ]),
            ),
          ),
    ]);
  }
}
