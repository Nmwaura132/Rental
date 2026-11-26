import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../core/theme/kasa_fonts.dart';
import '../../core/theme/kasa_tokens.dart';
import '../../core/utils/api_error.dart';
import 'payment_methods_screen.dart';

/// Lets the landlord choose where one tenant pays: the usual paybill, or
/// another of their accounts, such as the bank account a Pesalink payer sends
/// to. The tenant's bills and reminders then give that account.
///
/// Returns true when it was changed.
Future<bool> pickPayWay(BuildContext context, WidgetRef ref, {required int tenancyId, int? current}) async {
  final accounts = (await ref.read(paymentAccountsProvider.future))
      .cast<Map<String, dynamic>>()
      .where((a) => a['kind'] != 'cash')
      .toList();
  if (!context.mounted) return false;

  // `-1` stands for "the usual way", since a closed sheet also returns null.
  final picked = await showModalBottomSheet<int>(
    context: context,
    useRootNavigator: true,
    builder: (ctx) {
      final cs = Theme.of(ctx).colorScheme;
      Widget option(int value, String title, String subtitle) => ListTile(
            onTap: () => Navigator.pop(ctx, value),
            title: Text(title),
            subtitle: Text(subtitle),
            selected: value == (current ?? -1),
            trailing: value == (current ?? -1) ? Icon(Icons.check_rounded, color: cs.primary) : null,
          );
      return SafeArea(
        child: ListView(shrinkWrap: true, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 4),
            child: Text('Where does this tenant pay?',
                style: KasaFont.sans(fontSize: 16, fontWeight: FontWeight.w700, color: cs.onSurface)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text('Their bills and reminders will tell them to pay here.',
                style: KasaFont.sans(fontSize: 13, color: cs.kasaTextSub)),
          ),
          option(-1, 'The usual way', 'Your paybill, like everyone else'),
          for (final a in accounts)
            option(a['id'] as int, '${a['bank_name'] ?? ''}'.isNotEmpty ? '${a['bank_name']}' : 'Paybill',
                describeAccount(a)),
          if (!accounts.any((a) => a['kind'] == 'bank'))
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
              child: Text('To offer a bank account, add it under More > How tenants pay.',
                  style: KasaFont.sans(fontSize: 13, color: cs.kasaTextSub)),
            ),
        ]),
      );
    },
  );
  if (picked == null || picked == (current ?? -1) || !context.mounted) return false;

  final messenger = ScaffoldMessenger.of(context);
  try {
    await ref.read(dioProvider).patch('/api/v1/tenants/tenancies/$tenancyId/',
        data: {'pay_account': picked == -1 ? null : picked});
    messenger.showSnackBar(const SnackBar(content: Text('Saved. Their next bill will say where to pay.')));
    return true;
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(apiError(e))));
    return false;
  }
}
