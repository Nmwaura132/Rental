import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../core/constants.dart';
import '../../core/theme/kasa_fonts.dart';
import '../../core/theme/kasa_tokens.dart';
import '../../core/utils/api_error.dart';
import '../../core/utils/currency.dart';
import '../../core/widgets/kasa_layout.dart';
import '../../core/widgets/kasa_primitives.dart';
import 'record_payment_post.dart';

// Pesalink first: it is how tenants who pay by bank usually send rent.
const _kenyanBanks = [
  'Pesalink', 'KCB', 'Equity Bank', 'Co-operative Bank', 'NCBA', 'Absa Kenya',
  'Standard Chartered', 'DTB', 'I&M Bank', 'Family Bank', 'Stanbic',
  'Prime Bank', 'HF Group', 'GT Bank', 'Other',
];

/// Records a payment the landlord has confirmed, or fixes how one was paid.
///
/// Three uses, one form:
/// - against a bill ([bill]);
/// - against a tenant ([tenancy]), which clears what they owe and keeps the
///   rest for the next bill — the way to record rent paid before its bill;
/// - fixing a recorded payment's method or reference ([payment]). The amount
///   can't change, and the tenant isn't texted.
///
/// M-Pesa comes first because that is how tenants pay the paybill: with no
/// notification from the bank, this is the only way the payment reaches Kasa.
class RecordPaymentScreen extends ConsumerStatefulWidget {
  const RecordPaymentScreen({super.key, this.bill, this.tenancy, this.payment, required this.onDone})
      : assert((bill == null ? 0 : 1) + (tenancy == null ? 0 : 1) + (payment == null ? 0 : 1) == 1);

  final Map<String, dynamic>? bill;

  /// `id`, `unit_number`, `tenant_name` and `balance` (what they owe now).
  final Map<String, dynamic>? tenancy;

  /// A recorded payment, or money paid ahead (`is_credit: true`), with its
  /// `id`, `amount`, `method` and reference fields.
  final Map<String, dynamic>? payment;
  final VoidCallback onDone;

  @override
  ConsumerState<RecordPaymentScreen> createState() => _RecordPaymentScreenState();
}

class _RecordPaymentScreenState extends ConsumerState<RecordPaymentScreen> {
  late String _method = '${widget.payment?['method'] ?? 'mpesa'}';
  late final Map<String, dynamic> _subject = widget.bill ?? widget.tenancy ?? widget.payment!;
  late final double _balance = toDouble(_subject['balance']);
  late final _amount = TextEditingController(text: _balance > 0 ? _balance.toStringAsFixed(0) : '');
  late final _code = TextEditingController(text: _field('mpesa_receipt_number'));
  late String? _bankName = _kenyanBanks.contains(_field('bank_name')) ? _field('bank_name') : null;
  late final _bankAccount = TextEditingController(text: _field('bank_account'));
  late final _bankReference = TextEditingController(text: _field('bank_reference'));
  late final _bankBranch = TextEditingController(text: _field('bank_branch'));
  bool _busy = false;
  String? _amountError;
  String? _referenceError;
  String? _error;

  String _field(String key) => '${widget.payment?[key] ?? ''}';

  @override
  void initState() {
    super.initState();
    _amount.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    for (final c in [_amount, _code, _bankAccount, _bankReference, _bankBranch]) {
      c.dispose();
    }
    super.dispose();
  }

  bool get _fixing => widget.payment != null;
  bool get _ahead => widget.tenancy != null;
  bool get _isMpesa => _method == 'mpesa';
  bool get _isBank => _method == 'bank';
  double? get _entered => double.tryParse(_amount.text.replaceAll(',', ''));
  String get _firstName => '${_subject['tenant_name'] ?? ''}'.split(' ').first;

  String get _path {
    final p = widget.payment;
    if (p == null) return '/api/v1/payments/record/';
    return p['is_credit'] == true
        ? '/api/v1/payments/credits/${p['id']}/correct/'
        : '/api/v1/payments/${p['id']}/correct/';
  }

  Future<void> _save() async {
    final amount = _fixing ? toDouble(_subject['amount']) : _entered;
    final reference = (_isBank ? _bankReference : _code).text.trim();
    setState(() {
      _error = null;
      _amountError = amount == null || amount <= 0 ? 'Enter the amount paid.' : null;
      _referenceError = !_isMpesa && !_isBank || reference.isNotEmpty
          ? null
          : _isMpesa
              ? 'Enter the code from the M-Pesa message.'
              : 'Enter the reference from the bank or Pesalink message.';
    });
    if (_amountError != null || _referenceError != null) return;

    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final data = {
        if (widget.bill != null) 'invoice': widget.bill!['id'],
        if (_ahead) 'tenancy': widget.tenancy!['id'],
        'method': _method,
        if (!_fixing) 'amount': amount,
        if (_isMpesa) 'mpesa_receipt_number': reference,
        if (_isBank) ...{
          if (_bankName != null) 'bank_name': _bankName,
          if (_bankAccount.text.trim().isNotEmpty) 'bank_account': _bankAccount.text.trim(),
          'bank_reference': reference,
          if (_bankBranch.text.trim().isNotEmpty) 'bank_branch': _bankBranch.text.trim(),
        },
      };
      final dio = ref.read(dioProvider);
      if (_fixing) {
        await dio.post(_path, data: data);
      } else if (await postPayment(context, dio, data) == PaymentOutcome.cancelled) {
        if (mounted) setState(() => _busy = false);
        return;
      }
      widget.onDone();
      if (mounted) Navigator.pop(context);
      messenger.showSnackBar(SnackBar(
        content: Text(_fixing ? 'Payment updated.' : 'Payment recorded. Receipt sent by text.'),
      ));
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = apiError(e);
        });
      }
    }
  }

  /// What happens to money beyond what's owed, said before it is saved.
  String? get _overNote {
    final over = (_entered ?? 0) - _balance;
    if (_fixing || over <= 0) return null;
    if (_ahead) return '${formatCurrency(over)} will be kept for their next bill.';
    if (_isMpesa) return '${formatCurrency(over)} over this bill goes to their other bills, then stays as credit.';
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final figure = KasaFont.sans(fontSize: 14, fontWeight: FontWeight.w600, color: cs.onSurface);
    return Scaffold(
      appBar: AppBar(title: Text(_fixing ? 'Fix how it was paid' : 'Record payment')),
      body: Column(children: [
        Expanded(
          child: ListView(padding: const EdgeInsets.all(16), children: [
            KasaCard(
              child: Column(children: [
                if (_subject['unit_number'] != null)
                  KasaKeyValue('House', Text('${_subject['unit_number']}', style: figure)),
                if (_subject['tenant_name'] != null)
                  KasaKeyValue('Tenant', Text('${_subject['tenant_name']}', style: figure)),
                if (_fixing)
                  KasaKeyValue('Amount', Text(formatCurrency(toDouble(_subject['amount'])), style: figure),
                      strong: true)
                else
                  KasaKeyValue(_ahead ? 'Owed now' : 'Owed on this bill', Text(formatCurrency(_balance), style: figure),
                      strong: true),
              ]),
            ),
            const SizedBox(height: 24),
            const _Heading('How did they pay?'),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: [
                for (final (value, label) in const [
                  ('mpesa', 'M-Pesa'),
                  ('bank', 'Bank / Pesalink'),
                  ('cash', 'Cash'),
                ]) ...[
                  KasaFilterPill(
                    label: label,
                    selected: _method == value,
                    onTap: () => setState(() {
                      _method = value;
                      _referenceError = null;
                      _error = null;
                    }),
                  ),
                  const SizedBox(width: 8),
                ],
              ]),
            ),
            if (!_fixing) ...[
              const SizedBox(height: 24),
              const _Heading('Amount paid (${AppConstants.currency})'),
              TextField(
                controller: _amount,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9,.]'))],
                decoration: InputDecoration(
                  errorText: _amountError,
                  helperText: _overNote,
                  helperMaxLines: 2,
                ),
              ),
            ],
            if (_isMpesa) ...[
              const SizedBox(height: 24),
              const _Heading('M-Pesa code'),
              TextField(
                controller: _code,
                textCapitalization: TextCapitalization.characters,
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9]'))],
                decoration: InputDecoration(
                  hintText: 'e.g. SIR4K7X2QP',
                  helperText: 'On your M-Pesa statement or the tenant\'s message.',
                  helperMaxLines: 2,
                  errorText: _referenceError,
                ),
              ),
            ],
            if (_isBank) ...[
              const SizedBox(height: 24),
              DropdownButtonFormField<String>(
                initialValue: _bankName,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Sent by'),
                items: [for (final b in _kenyanBanks) DropdownMenuItem(value: b, child: Text(b))],
                onChanged: (v) => setState(() => _bankName = v),
              ),
              const SizedBox(height: 24),
              const _Heading('Reference'),
              TextField(
                controller: _bankReference,
                textCapitalization: TextCapitalization.characters,
                decoration: InputDecoration(
                  hintText: 'e.g. FT25001234567',
                  helperText: 'From the bank or Pesalink message, or the slip.',
                  helperMaxLines: 2,
                  errorText: _referenceError,
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _bankAccount,
                decoration: const InputDecoration(labelText: 'Sender account or phone (optional)'),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _bankBranch,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Branch (optional)'),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 16),
              KasaNotice(icon: Icons.error_outline, title: _error!, tone: KasaNoticeTone.bad),
            ],
            const SizedBox(height: 16),
            Text(
              _fixing
                  ? 'The amount stays the same. The change is kept on record, and $_firstName isn\'t texted.'
                  : '$_firstName gets a text receipt as soon as you save.',
              style: KasaFont.sans(fontSize: 13, color: cs.kasaTextSub),
            ),
          ]),
        ),
        KasaActionBar(children: [
          KasaButton(label: _fixing ? 'Save change' : 'Record payment', isLoading: _busy, onTap: _busy ? null : _save),
        ]),
      ]),
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(text,
            style: KasaFont.sans(fontSize: 14, fontWeight: FontWeight.w600, color: Theme.of(context).colorScheme.onSurface)),
      );
}
