import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import '../../core/utils/currency.dart';

enum PaymentOutcome { recorded, cancelled }

/// Records a payment the landlord entered by hand.
///
/// WHY the question: money beyond what the tenant owes is kept as credit and
/// the receipt promises it off their next bill. The server refuses it until
/// the landlord says what the extra is, so a deposit already marked paid can't
/// slip in a second time. Any other refusal is thrown as it came.
Future<PaymentOutcome> postPayment(BuildContext context, Dio dio, Map<String, dynamic> data) async {
  const path = '/api/v1/payments/record/';
  try {
    await dio.post(path, data: data);
    return PaymentOutcome.recorded;
  } on DioException catch (e) {
    final body = e.response?.data;
    if (body is! Map || body['code'] != 'extra_not_confirmed' || !context.mounted) rethrow;
    final owed = num.parse('${body['owed']}');
    final extra = num.parse('${body['extra']}');
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('More than they owe'),
        content: Text('${body['error']}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          if (owed > 0)
            TextButton(
              onPressed: () => Navigator.pop(context, 'owed'),
              child: Text('Record ${formatCurrency(owed)} only'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(context, 'keep'),
            child: Text('Keep ${formatCurrency(extra)} as credit'),
          ),
        ],
      ),
    );
    if (choice == null) return PaymentOutcome.cancelled;
    await dio.post(path, data: choice == 'owed' ? {...data, 'amount': owed} : {...data, 'keep_extra': true});
    return PaymentOutcome.recorded;
  }
}
