import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/api/api_client.dart';
import '../../core/theme/kasa_tokens.dart';
import '../../core/utils/api_error.dart';
import '../../core/widgets/kasa_primitives.dart';

/// Every text Kasa sent to the landlord's tenants, newest first, word for
/// word: welcomes, bills, receipts, reminders and the landlord's own messages.
///
/// WHY: a text is the tenant's record of what they were told. When someone
/// says "the receipt said…", this is where the landlord checks what it said.
class SentMessagesScreen extends ConsumerStatefulWidget {
  const SentMessagesScreen({super.key});

  @override
  ConsumerState<SentMessagesScreen> createState() => _SentMessagesScreenState();
}

class _SentMessagesScreenState extends ConsumerState<SentMessagesScreen> {
  final _items = <Map<String, dynamic>>[];
  final _search = TextEditingController();
  String? _next = '/api/v1/notifications/sent/';
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadMore();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _loadMore() async {
    final next = _next;
    if (next == null || _loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await ref.read(dioProvider).get(next);
      setState(() {
        _items.addAll((res.data['results'] as List).cast<Map<String, dynamic>>());
        _next = res.data['next'] as String?;
      });
    } catch (e) {
      setState(() => _error = apiError(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _refresh() async {
    setState(() {
      _items.clear();
      _next = '/api/v1/notifications/sent/';
    });
    await _loadMore();
  }

  List<Map<String, dynamic>> get _shown {
    final q = _search.text.trim().toLowerCase();
    if (q.isEmpty) return _items;
    return _items
        .where((m) => '${m['tenant_name']} ${m['unit_number']} ${m['message']}'.toLowerCase().contains(q))
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final shown = _shown;
    return Scaffold(
      appBar: AppBar(title: const Text('Messages sent')),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextField(
              controller: _search,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                labelText: 'Search by tenant, house or words',
                prefixIcon: Icon(Icons.search),
                isDense: true,
              ),
            ),
            const SizedBox(height: 12),
            for (final m in shown) ...[
              _MessageCard(message: m),
              const SizedBox(height: 8),
            ],
            if (!_loading && _error == null && shown.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 32),
                child: Center(child: Text('No messages found.')),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_next != null)
              // Search only covers what is loaded, so older texts stay one tap away.
              TextButton(onPressed: _loadMore, child: const Text('Load older messages')),
          ],
        ),
      ),
    );
  }
}

class _MessageCard extends StatelessWidget {
  const _MessageCard({required this.message});

  final Map<String, dynamic> message;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final when = DateTime.tryParse('${message['created_at']}')?.toLocal();
    final status = '${message['status']}';
    final (label, color) = switch (status) {
      'sent' => ('Sent', cs.primary),
      'failed' => ('Not delivered', cs.error),
      _ => ('Waiting to send', cs.kasaTextSub),
    };
    final house = message['unit_number'] == null ? '' : ' · ${message['unit_number']}';
    return KasaCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Expanded(
              child: Text('${message['tenant_name']}$house', style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
            Text(label, style: TextStyle(fontSize: 12, color: color, fontWeight: FontWeight.w600)),
          ]),
          if (when != null)
            Text(
                [
                  DateFormat('d MMM yyyy, HH:mm').format(when),
                  if ('${message['sent_to'] ?? ''}'.isNotEmpty) 'to ${message['sent_to']}',
                ].join(' · '),
                style: TextStyle(fontSize: 12, color: cs.kasaTextSub)),
          const SizedBox(height: 8),
          SelectableText('${message['message']}'),
        ],
      ),
    );
  }
}
