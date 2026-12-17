import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/theme/kasa_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:dio/dio.dart';
import '../../core/api/api_client.dart';
import '../../core/providers/user_role_provider.dart';
import '../../core/api/pagination.dart';
import '../../core/constants.dart';
import '../../core/theme/kasa_tokens.dart';
import '../../core/utils/api_error.dart';
import '../../core/utils/kra.dart';
import '../../core/utils/phone.dart';
import '../../core/widgets/kasa_layout.dart';
import '../../core/widgets/kasa_primitives.dart';
import '../../shared/widgets/shimmer_loading.dart';
import '../payments/record_payment_post.dart';
import 'deposit_settlement_screen.dart';
import 'tenant_removal.dart';
import '../../core/utils/text.dart';

final tenanciesProvider =
    FutureProvider.autoDispose<List<dynamic>>((ref) async {
  final dio = ref.read(dioProvider);
  return fetchAllPages(dio, '/api/v1/tenants/tenancies/');
});

// Returns display status: 'active', 'ending', 'past'
String _tenancyDisplayStatus(Map<String, dynamic> tenancy) {
  final status = tenancy['status'] as String? ?? '';
  if (status != 'active') return 'past';
  final endStr = tenancy['end_date'] as String?;
  if (endStr != null) {
    try {
      final end = DateTime.parse(endStr);
      final diff = end.difference(DateTime.now()).inDays;
      if (diff <= 60) return 'ending';
    } catch (_) {}
  }
  return 'active';
}

/// The landlord's written notice ending a tenancy. The agreement lets either
/// party give one month's notice, and the tenant is told the reason, so it is
/// required. The server works out when the tenant must be out; it is never
/// chosen here.
Future<void> giveNoticeAsLandlord(
  BuildContext context,
  WidgetRef ref,
  Map<String, dynamic> tenancy,
) async {
  final reason = TextEditingController();
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Give notice to the tenant?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'The tenant is sent this in writing and must vacate by the end '
            'of next month, as your agreement says. This cannot be undone in '
            'the app.',
          ),
          const SizedBox(height: 12),
          TextField(
            controller: reason,
            maxLines: 3,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              labelText: 'Reason (the tenant will see this)',
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () {
            if (reason.text.trim().isNotEmpty) Navigator.pop(ctx, true);
          },
          child: const Text('Give notice'),
        ),
      ],
    ),
  );
  final text = reason.text.trim();
  reason.dispose();
  if (confirmed != true || !context.mounted) return;

  final messenger = ScaffoldMessenger.of(context);
  final errorColor = Theme.of(context).colorScheme.error;
  try {
    final res = await ref.read(dioProvider).post(
      '/api/v1/tenants/tenancies/${tenancy['id']}/give-notice/',
      data: {'reason': text},
    );
    ref.invalidate(tenanciesProvider);
    messenger.showSnackBar(SnackBar(
      content: Text(res.data['message']?.toString() ?? 'Notice given.'),
      backgroundColor: Colors.green,
    ));
  } catch (e) {
    messenger.showSnackBar(SnackBar(
      content: Text(apiError(e)),
      backgroundColor: errorColor,
    ));
  }
}

/// Runs add-tenant, then add-tenancy, for one specific unit.
///
/// WHY this is a function rather than a route: /tenants is a branch of the
/// bottom-nav shell, and pushing a branch route from inside another branch does
/// not open it — go_router resolves it back to the current branch's root, so
/// the button appeared to do nothing but return to the property list. Showing
/// the dialogs directly keeps the landlord on the unit they started from.
Future<void> startTenancyForUnit(
  BuildContext context,
  WidgetRef ref,
  int unitId,
) async {
  // WHY a route and not showDialog: _AddTenantForm is a page body, not a
  // dialog — it expects the Scaffold to supply the Material ancestor its
  // TextFields need. Handing it to showDialog produced "No Material widget
  // found" across the whole form.
  final createdTenantId =
      await Navigator.of(context, rootNavigator: true).push<int>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (ctx) => Scaffold(
        appBar: AppBar(
          title: const Text('Add Tenant'),
          leading: IconButton(
            icon: const Icon(Icons.close),
            onPressed: () => Navigator.of(ctx).pop(),
          ),
        ),
        body: _AddTenantForm(
          onDone: () => ref.invalidate(tenanciesProvider),
          forUnitId: unitId,
        ),
      ),
    ),
  );
  if (createdTenantId == null || !context.mounted) return;

  await showDialog(
    context: context,
    barrierDismissible: false,
    builder: (_) => _AddTenancyDialog(
      onDone: () => ref.invalidate(tenanciesProvider),
      initialTenantId: createdTenantId,
      initialUnitId: unitId,
    ),
  );
}

class TenantsScreen extends ConsumerStatefulWidget {
  const TenantsScreen({super.key});

  @override
  ConsumerState<TenantsScreen> createState() => _TenantsScreenState();
}

class _TenantsScreenState extends ConsumerState<TenantsScreen> {
  String _filter = 'all';

  static const _filters = [
    ('all', 'ALL'),
    ('active', 'Active'),
    ('ending', 'Ending'),
    ('past', 'Past'),
  ];

  List<Map<String, dynamic>> _applyFilter(List<dynamic> all) {
    final list = all.cast<Map<String, dynamic>>();
    if (_filter == 'all') return list;
    return list.where((l) => _tenancyDisplayStatus(l) == _filter).toList();
  }

  @override
  Widget build(BuildContext context) {
    final tenancies = ref.watch(tenanciesProvider);
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      backgroundColor: cs.kasaBg,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 16, 16),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Tenants',
                      style: KasaFont.sans(
                        fontSize: 32,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.96,
                        color: cs.onSurface,
                        height: 1,
                      ),
                    ),
                  ),
                  KasaButton(
                    label: 'ADD',
                    variant: KasaButtonVariant.primary,
                    fullWidth: false,
                    leading: Icon(Icons.add, size: 16, color: cs.onPrimary),
                    onTap: () => _showOptions(context),
                  ),
                ],
              ),
            ),
          ),
          // Filter chips row
          SizedBox(
            height: 40,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 0),
              children: _filters.map((f) {
                final isSelected = _filter == f.$1;
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: GestureDetector(
                    onTap: () => setState(() => _filter = f.$1),
                    child: KasaChip(
                      label: f.$2,
                      variant: isSelected
                          ? KasaChipVariant.secondary
                          : KasaChipVariant.neutral,
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 10),
          Expanded(
            child: KasaContentSwitcher(
              child: tenancies.when(
                loading: () => const SkeletonList(),
                error: (e, _) => Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.cloud_off_outlined,
                          size: 56, color: cs.kasaTextSub),
                      const SizedBox(height: 12),
                      Text(apiError(e),
                          style: KasaFont.sans(color: cs.kasaTextSub)),
                      const SizedBox(height: 16),
                      KasaButton(
                        label: 'Retry',
                        variant: KasaButtonVariant.ghost,
                        leading:
                            Icon(Icons.refresh, size: 16, color: cs.secondary),
                        onTap: () => ref.invalidate(tenanciesProvider),
                      ),
                    ],
                  ),
                ),
                data: (raw) {
                  final list = _applyFilter(raw);
                  return list.isEmpty
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.people_outline,
                                  size: 64, color: cs.kasaTextSub),
                              const SizedBox(height: 12),
                              Text(
                                  raw.isEmpty
                                      ? 'No tenants yet.'
                                      : 'No results.',
                                  style: KasaFont.sans(
                                      fontWeight: FontWeight.w600,
                                      color: cs.kasaTextSub)),
                              const SizedBox(height: 4),
                              Text(
                                  raw.isEmpty
                                      ? 'Tap ADD to register a tenant.'
                                      : 'Try a different filter.',
                                  style: KasaFont.sans(
                                      fontSize: 12, color: cs.kasaTextSub)),
                            ],
                          ),
                        )
                      : RefreshIndicator(
                          onRefresh: () =>
                              ref.refresh(tenanciesProvider.future),
                          child: ListView.builder(
                            padding: const EdgeInsets.fromLTRB(20, 4, 20, 100),
                            itemCount: list.length,
                            itemBuilder: (_, i) {
                              final tenancy = list[i];
                              final name = tenancy['tenant_name'] as String? ??
                                  'Unknown';
                              final apiStatus =
                                  tenancy['status'] as String? ?? 'unknown';
                              final displayStatus =
                                  _tenancyDisplayStatus(tenancy);
                              final property =
                                  tenancy['property_name'] as String? ?? '';
                              final unit =
                                  tenancy['unit_number'] as String? ?? '';
                              final phone = tenancy['tenant_phone'] as String?;
                              final rent = tenancy['rent_amount'];
                              final endDate = tenancy['end_date'] as String?;
                              final noticeDate = DateTime.tryParse(
                                  tenancy['notice_effective_date']
                                          ?.toString() ??
                                      '');

                              // Design: overdue→primary, ending→tertiary, active→secondary
                              final chipVariant = displayStatus == 'ending'
                                  ? KasaChipVariant.tertiary
                                  : displayStatus == 'past'
                                      ? KasaChipVariant.neutral
                                      : KasaChipVariant.secondary;
                              final chipLabel = displayStatus == 'ending'
                                  ? 'Ending'
                                  : displayStatus == 'past'
                                      ? sentenceCase(apiStatus)
                                      : 'Active';

                              return Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: KasaCard(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 14, vertical: 12),
                                  onTap: null,
                                  child: Row(
                                    children: [
                                      KasaAvatar(
                                        name: name,
                                        size: 48,
                                        accent: KasaCardAccent.secondary,
                                      ),
                                      const SizedBox(width: 14),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Row(
                                              children: [
                                                Expanded(
                                                  child: Text(
                                                    name,
                                                    style: KasaFont.sans(
                                                      fontSize: 14,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                      color: cs.onSurface,
                                                      letterSpacing: -0.14,
                                                    ),
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                  ),
                                                ),
                                                const SizedBox(width: 6),
                                                KasaChip(
                                                  label: chipLabel,
                                                  variant: chipVariant,
                                                  small: true,
                                                ),
                                              ],
                                            ),
                                            if (property.isNotEmpty ||
                                                unit.isNotEmpty) ...[
                                              const SizedBox(height: 2),
                                              Text(
                                                'Unit $unit · $property',
                                                style: KasaFont.sans(
                                                  fontSize: 11,
                                                  color: cs.kasaTextSub,
                                                  fontWeight: FontWeight.w500,
                                                ),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ],
                                            if (rent != null ||
                                                endDate != null) ...[
                                              const SizedBox(height: 6),
                                              Row(
                                                children: [
                                                  if (endDate != null) ...[
                                                    Text(
                                                      'Tenancy: $endDate',
                                                      style: KasaFont.sans(
                                                        fontSize: 10,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                        color: cs.kasaTextSub,
                                                      ),
                                                    ),
                                                    Text(
                                                      '  |  ',
                                                      style: TextStyle(
                                                          color: cs.kasaTextSub,
                                                          fontSize: 10),
                                                    ),
                                                  ],
                                                  if (rent != null)
                                                    Text(
                                                      'KES ${rent.toString().replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+(?!\d))'), (m) => '${m[1]},')}',
                                                      style: KasaFont.sans(
                                                        fontSize: 10,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                        color: cs.kasaTextSub,
                                                      ),
                                                    ),
                                                ],
                                              ),
                                            ],
                                            if (phone != null) ...[
                                              const SizedBox(height: 2),
                                              Text(
                                                phone,
                                                style:
                                                    KasaFont.mono(
                                                  fontSize: 11,
                                                  color: cs.kasaTextSub,
                                                ),
                                              ),
                                            ],
                                            if (noticeDate != null &&
                                                apiStatus == 'active') ...[
                                              const SizedBox(height: 6),
                                              KasaChip(
                                                label:
                                                    'Notice · out by ${DateFormat('d MMM').format(noticeDate)}',
                                                variant:
                                                    KasaChipVariant.tertiary,
                                                small: true,
                                              ),
                                            ],
                                          ],
                                        ),
                                      ),
                                      // Ended tenancies keep a menu for the
                                      // one thing left to do: settle the deposit.
                                      if (apiStatus == 'active' ||
                                          apiStatus == 'terminated')
                                        PopupMenuButton<String>(
                                          icon: Icon(Icons.more_vert,
                                              size: 20, color: cs.kasaTextSub),
                                          onSelected: (action) async {
                                            if (action == 'delete_tenant') {
                                              if (await deleteTenant(context, ref, tenancy['tenant'] as int)) {
                                                ref.invalidate(tenanciesProvider);
                                              }
                                              return;
                                            }
                                            if (action == 'settle_deposit') {
                                              await Navigator.of(context,
                                                      rootNavigator: true)
                                                  .push(
                                                MaterialPageRoute(
                                                  builder: (_) =>
                                                      DepositSettlementScreen(
                                                    tenancyId:
                                                        tenancy['id'] as int,
                                                    tenantName:
                                                        tenancy['tenant_name']
                                                                ?.toString() ??
                                                            'Tenant',
                                                  ),
                                                ),
                                              );
                                              ref.invalidate(tenanciesProvider);
                                              return;
                                            }
                                            if (action == 'give_notice') {
                                              await giveNoticeAsLandlord(
                                                  context, ref, tenancy);
                                              return;
                                            }
                                            if (action == 'send_tenancy') {
                                              try {
                                                ScaffoldMessenger.of(context)
                                                    .showSnackBar(const SnackBar(
                                                        content: Text(
                                                            'Generating tenancy PDF…')));
                                                final resp = await ref
                                                    .read(dioProvider)
                                                    .post(
                                                      '/api/v1/tenants/tenancies/${tenancy['id']}/send-tenancy/',
                                                    );
                                                if (context.mounted) {
                                                  ScaffoldMessenger.of(context)
                                                      .showSnackBar(SnackBar(
                                                    content: Text(
                                                        resp.data['message'] ??
                                                            'Done'),
                                                    backgroundColor:
                                                        Colors.green,
                                                  ));
                                                }
                                              } catch (e) {
                                                if (context.mounted) {
                                                  ScaffoldMessenger.of(context)
                                                      .showSnackBar(SnackBar(
                                                    content: Text(apiError(e)),
                                                    backgroundColor: cs.error,
                                                  ));
                                                }
                                              }
                                            } else if (action == 'terminate') {
                                              final confirmed =
                                                  await showDialog<bool>(
                                                context: context,
                                                useRootNavigator: true,
                                                builder: (ctx) => AlertDialog(
                                                  title: const Text(
                                                      'Terminate Tenancy'),
                                                  content: Text(
                                                      'Terminate the tenancy for $name? '
                                                      'The unit will be marked vacant.'),
                                                  actions: [
                                                    TextButton(
                                                      onPressed: () =>
                                                          Navigator.pop(
                                                              ctx, false),
                                                      child:
                                                          const Text('Cancel'),
                                                    ),
                                                    ElevatedButton(
                                                      style: ElevatedButton
                                                          .styleFrom(
                                                        backgroundColor:
                                                            Theme.of(ctx)
                                                                .colorScheme
                                                                .error,
                                                        foregroundColor:
                                                            Colors.white,
                                                      ),
                                                      onPressed: () =>
                                                          Navigator.pop(
                                                              ctx, true),
                                                      child: const Text(
                                                          'Terminate'),
                                                    ),
                                                  ],
                                                ),
                                              );
                                              if (confirmed == true &&
                                                  context.mounted) {
                                                try {
                                                  await ref
                                                      .read(dioProvider)
                                                      .patch(
                                                    '/api/v1/tenants/tenancies/${tenancy['id']}/',
                                                    data: {
                                                      'status': 'terminated'
                                                    },
                                                  );
                                                  ref.invalidate(
                                                      tenanciesProvider);
                                                } catch (e) {
                                                  if (context.mounted) {
                                                    ScaffoldMessenger.of(
                                                            context)
                                                        .showSnackBar(SnackBar(
                                                      content:
                                                          Text(apiError(e)),
                                                      backgroundColor: cs.error,
                                                    ));
                                                  }
                                                }
                                              }
                                            }
                                          },
                                          itemBuilder: (_) => [
                                            if (apiStatus == 'terminated' ||
                                                noticeDate != null)
                                              PopupMenuItem(
                                                value: 'settle_deposit',
                                                child: ListTile(
                                                  leading: Icon(
                                                      Icons
                                                          .account_balance_wallet_outlined,
                                                      color: cs.primary),
                                                  title: const Text(
                                                      'Settle deposit'),
                                                ),
                                              ),
                                            if (apiStatus == 'active')
                                              PopupMenuItem(
                                                value: 'send_tenancy',
                                                child: ListTile(
                                                  leading: Icon(
                                                      Icons
                                                          .picture_as_pdf_outlined,
                                                      color: cs.secondary),
                                                  title: const Text(
                                                      'Send Tenancy Agreement'),
                                                ),
                                              ),
                                            if (apiStatus == 'active' &&
                                                noticeDate == null)
                                              PopupMenuItem(
                                                value: 'give_notice',
                                                child: ListTile(
                                                  leading: Icon(
                                                      Icons.event_busy_outlined,
                                                      color: cs.tertiary),
                                                  title:
                                                      const Text('Give notice'),
                                                ),
                                              ),
                                            if (apiStatus == 'active')
                                              PopupMenuItem(
                                                value: 'terminate',
                                                child: ListTile(
                                                  leading: Icon(
                                                      Icons.cancel_outlined,
                                                      color: cs.error),
                                                  title: Text('Terminate',
                                                      style: TextStyle(
                                                          color: cs.error)),
                                                ),
                                              ),
                                            if (ref.read(userRoleProvider).valueOrNull == 'landlord')
                                              PopupMenuItem(
                                                value: 'delete_tenant',
                                                child: ListTile(
                                                  leading: Icon(Icons.delete_outline, color: cs.error),
                                                  title: Text('Delete tenant', style: TextStyle(color: cs.error)),
                                                ),
                                              ),
                                          ],
                                        ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                        );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showOptions(BuildContext context) async {
    // Await the options sheet — it returns which action the user chose.
    final cs = Theme.of(context).colorScheme;
    final action = await showModalBottomSheet<String>(
      context: context,
      useRootNavigator: true,
      backgroundColor: cs.kasaBg,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (sheetCtx) {
        final scs = Theme.of(sheetCtx).colorScheme;
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 12),
              Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                    color: scs.outlineVariant,
                    borderRadius: BorderRadius.circular(2)),
              ),
              const SizedBox(height: 16),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Text(
                  'Add tenant',
                  style: KasaFont.sans(
                    fontSize: 22,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.5,
                    color: scs.onSurface,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                child: KasaCard(
                  padding: EdgeInsets.zero,
                  child: Column(
                    children: [
                      ListTile(
                        leading: Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: scs.secondaryContainer,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                                color: scs.kasaStroke, width: KasaBorders.card),
                          ),
                          child: Icon(Icons.person_add,
                              size: 20, color: scs.onSecondaryContainer),
                        ),
                        title: Text('Add Tenant',
                            style:
                                KasaFont.sans(fontWeight: FontWeight.w600)),
                        subtitle: Text('Register a new tenant account',
                            style: KasaFont.sans(
                                fontSize: 12, color: scs.kasaTextSub)),
                        trailing:
                            Icon(Icons.chevron_right, color: scs.kasaTextSub),
                        onTap: () => Navigator.pop(sheetCtx, 'addTenant'),
                      ),
                      Divider(height: 1, color: scs.kasaStroke, thickness: 2),
                      ListTile(
                        leading: Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: scs.tertiaryContainer,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                                color: scs.kasaStroke, width: KasaBorders.card),
                          ),
                          child: Icon(Icons.assignment,
                              size: 20, color: scs.onTertiaryContainer),
                        ),
                        title: Text('New Tenancy',
                            style:
                                KasaFont.sans(fontWeight: FontWeight.w600)),
                        subtitle: Text('Assign a unit to an existing tenant',
                            style: KasaFont.sans(
                                fontSize: 12, color: scs.kasaTextSub)),
                        trailing:
                            Icon(Icons.chevron_right, color: scs.kasaTextSub),
                        onTap: () => Navigator.pop(sheetCtx, 'newTenancy'),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
            ],
          ),
        );
      },
    );

    if (action == null || !context.mounted) return;

    // Wait for the options sheet close animation (~300ms) to fully complete
    // before pushing the next modal. Without this delay, the new sheet is
    // pushed while the previous one is still animating out — causing the barrier
    // to appear (dark overlay) but the sheet content to fail to render.
    await Future.delayed(const Duration(milliseconds: 350));
    if (!context.mounted) return;

    if (action == 'addTenant') {
      Navigator.of(context, rootNavigator: true).push(
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (ctx) => Scaffold(
            appBar: AppBar(
              title: const Text('Add Tenant'),
              leading: IconButton(
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.of(ctx).pop(),
              ),
            ),
            body: _AddTenantForm(
              onDone: () => ref.invalidate(tenanciesProvider),
            ),
          ),
        ),
      );
    } else if (action == 'newTenancy') {
      showDialog(
        context: context,
        useRootNavigator: true,
        barrierDismissible: false,
        builder: (_) => _AddTenancyDialog(
          onDone: () => ref.invalidate(tenanciesProvider),
        ),
      );
    }
  }
}

// ─── Add Tenant Dialog ────────────────────────────────────────────────────────

/// The building's fixed monthly extras, such as a service charge: what a
/// move-in bill adds to the rent. Metered water waits for a reading.
Future<List<Map<String, dynamic>>> _fixedExtras(WidgetRef ref, Object? propertyId) async {
  if (propertyId == null) return const [];
  final rows = await fetchAllPages(
    ref.read(dioProvider),
    '/api/v1/properties/charges/',
    queryParameters: {'property': propertyId, 'is_active': 'true'},
  );
  return rows.cast<Map<String, dynamic>>().where((c) => c['billing_method'] == 'flat').toList();
}

num _extrasTotal(List<Map<String, dynamic>> extras) =>
    extras.fold<num>(0, (sum, c) => sum + (num.tryParse('${c['unit_price']}') ?? 0));

String _kes(num amount) => 'KES ${NumberFormat('#,###').format(amount)}';

/// What the tenant paid to move in. Recorded once the tenancy exists, through
/// the same endpoint as any other payment, so it is split over the move-in
/// bill the same way and the tenant gets the usual receipt by text.
class _MoveInPayment {
  String method = 'mpesa';
  final amount = TextEditingController();
  final reference = TextEditingController();

  void dispose() {
    amount.dispose();
    reference.dispose();
  }

  num get entered => num.tryParse(amount.text.replaceAll(',', '')) ?? 0;

  /// Checked before anything is saved: a tenancy created and then a payment
  /// refused would leave the landlord half done.
  String? get problem {
    if (entered <= 0) return null;
    final code = reference.text.trim().toUpperCase();
    if (method == 'mpesa' && !RegExp(r'^[A-Z0-9]{8,12}$').hasMatch(code)) {
      return 'Enter the M-Pesa code from the message, like SIR4K7X2QP.';
    }
    if (method == 'bank' && code.isEmpty) return 'Enter the reference from the bank or Pesalink message.';
    return null;
  }

  /// Null when recorded or there was nothing to record; otherwise why not.
  Future<String?> record(BuildContext context, Dio dio, int tenancyId) async {
    if (entered <= 0) return null;
    final code = reference.text.trim().toUpperCase();
    try {
      final outcome = await postPayment(context, dio, {
        'tenancy': tenancyId,
        'method': method,
        'amount': entered,
        if (method == 'mpesa') 'mpesa_receipt_number': code,
        if (method == 'bank') 'bank_reference': code,
      });
      return outcome == PaymentOutcome.cancelled ? 'you cancelled it.' : null;
    } catch (e) {
      return apiError(e);
    }
  }
}

/// The "what did they pay" fields, the same on both move-in forms.
class _MoveInPaymentFields extends StatelessWidget {
  const _MoveInPaymentFields({required this.payment, required this.onChanged, this.error});

  final _MoveInPayment payment;
  final VoidCallback onChanged;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final isBank = payment.method == 'bank';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 12),
        const Text('Payment received', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final (value, label) in const [('mpesa', 'M-Pesa'), ('bank', 'Bank / Pesalink'), ('cash', 'Cash')])
            KasaFilterPill(
              label: label,
              selected: payment.method == value,
              onTap: () {
                payment.method = value;
                onChanged();
              },
            ),
        ]),
        const SizedBox(height: 8),
        TextField(
          controller: payment.amount,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9,.]'))],
          onChanged: (_) => onChanged(),
          decoration: const InputDecoration(
            labelText: 'Amount received (KES)',
            helperText: 'Leave empty if they have not paid yet.',
            isDense: true,
          ),
        ),
        if (payment.method != 'cash') ...[
          const SizedBox(height: 8),
          TextField(
            controller: payment.reference,
            textCapitalization: TextCapitalization.characters,
            inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9]'))],
            onChanged: (_) => onChanged(),
            decoration: InputDecoration(
              labelText: isBank ? 'Bank or Pesalink reference' : 'M-Pesa code',
              hintText: isBank ? 'e.g. FT25001234567' : 'e.g. SIR4K7X2QP',
              errorText: error,
              isDense: true,
            ),
          ),
        ],
        const SizedBox(height: 4),
        Text(
          'They get a welcome text, then a receipt for what you enter here.',
          style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.kasaTextSub),
        ),
      ],
    );
  }
}

String _addedMessage({required String? paymentError, required bool paid}) {
  if (paymentError != null) {
    return 'Tenant added and welcomed, but the payment was not recorded: $paymentError '
        'Record it from Money.';
  }
  return paid
      ? 'Tenant added. Welcome and receipt sent by text.'
      : 'Tenant added and welcomed by text. Their move-in bill is in Money.';
}

class _AddTenantForm extends ConsumerStatefulWidget {
  const _AddTenantForm({required this.onDone, this.forUnitId});

  /// Set when started from a vacant unit. On success the tenancy step opens
  /// straight away with this tenant and unit already chosen, instead of making
  /// the landlord re-enter what they just filled in.
  final int? forUnitId;
  final VoidCallback onDone;

  @override
  ConsumerState<_AddTenantForm> createState() => _AddTenantFormState();
}

class _AddTenantFormState extends ConsumerState<_AddTenantForm> {
  final _formKey = GlobalKey<FormState>();
  final _firstCtrl = TextEditingController();
  final _lastCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _secondPhoneCtrl = TextEditingController();
  final _idCtrl = TextEditingController();
  final _kraCtrl = TextEditingController();
  final _occupationCtrl = TextEditingController();
  final _kinNameCtrl = TextEditingController();
  final _kinPhoneCtrl = TextEditingController();
  bool _loading = false;
  String? _occupationType;
  XFile? _idFrontPhoto;
  XFile? _idBackPhoto;
  // Tenants from outside Kenya have a passport, not a national ID.
  bool _hasPassport = false;
  final _picker = ImagePicker();

  // Set only when the landlord started from a vacant unit, in which case this
  // form also opens the tenancy — the unit, rent and deposit are already known,
  // so asking for them again on a second screen was pure repetition.
  DateTime _startDate = DateTime.now();

  /// Started before this month: being entered into Kasa, not moving in.
  bool get _alreadyLiving =>
      _startDate.isBefore(DateTime(DateTime.now().year, DateTime.now().month));
  bool _depositPaid = false;
  final _payment = _MoveInPayment();
  String? _paymentError;
  List<Map<String, dynamic>> _extras = const [];
  Map<String, dynamic>? _unit;
  final _uiDate = DateFormat('dd MMM yyyy');
  final _apiDateFmt = DateFormat('yyyy-MM-dd');

  @override
  void initState() {
    super.initState();
    if (widget.forUnitId != null) _loadUnit();
  }

  Future<void> _loadUnit() async {
    try {
      final res = await ref
          .read(dioProvider)
          .get('/api/v1/properties/units/${widget.forUnitId}/');
      if (mounted) setState(() => _unit = Map<String, dynamic>.from(res.data));
      final extras = await _fixedExtras(ref, _unit?['property']);
      if (mounted) setState(() => _extras = extras);
    } catch (_) {
      // Falling back to the two-step flow is handled at submit time.
    }
  }

  static const _occupationTypes = [
    'Employed',
    'Self-employed',
    'Student',
    'Business Owner',
    'Other',
  ];

  @override
  void dispose() {
    _firstCtrl.dispose();
    _lastCtrl.dispose();
    _phoneCtrl.dispose();
    _secondPhoneCtrl.dispose();
    _idCtrl.dispose();
    _kraCtrl.dispose();
    _occupationCtrl.dispose();
    _kinNameCtrl.dispose();
    _kinPhoneCtrl.dispose();
    _payment.dispose();
    super.dispose();
  }

  String _normalizePhone(String phone) => normalizeKenyanPhone(phone);

  /// The register endpoint answers with a message and a phone number, not an
  /// id, so read the list back rather than guessing at it.
  Future<int?> _findCreatedTenant(String phone) async {
    try {
      final rows = await fetchAllPages(
        ref.read(dioProvider),
        '/api/v1/auth/tenants/',
      );
      for (final r in rows.cast<Map<String, dynamic>>()) {
        if (r['phone_number'] == phone) return r['id'] as int?;
      }
    } catch (_) {
      // Fall through: the tenant exists either way, the landlord just has to
      // start the tenancy manually.
    }
    return null;
  }

  /// Opens the tenancy on the unit the landlord started from. Returns the
  /// message to show, or null if it could not be created.
  Future<String?> _openTenancy(int tenantId) async {
    final rent = _unit!['rent_amount'];
    final deposit = _unit!['deposit_amount'];
    final dio = ref.read(dioProvider);
    final int tenancyId;
    try {
      final res = await dio.post('/api/v1/tenants/tenancies/', data: {
        'tenant': tenantId,
        'unit': widget.forUnitId,
        'start_date': _apiDateFmt.format(_startDate),
        'rent_amount': rent,
        'deposit_amount': deposit,
        'deposit_paid': _depositPaid,
      });
      tenancyId = res.data['id'] as int;
    } catch (_) {
      return null;
    }
    if (_alreadyLiving) return 'Tenant added. Their bills start with next month.';
    if (!mounted) return null;
    final error = await _payment.record(context, dio, tenancyId);
    return _addedMessage(paymentError: error, paid: _payment.entered > 0);
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _paymentError = _alreadyLiving ? null : _payment.problem);
    if (_paymentError != null) return;
    setState(() => _loading = true);
    try {
      final dio = ref.read(dioProvider);
      // Build occupation string: type + detail if provided
      final occupationDetail = _occupationCtrl.text.trim();
      final occupation = _occupationType != null
          ? (occupationDetail.isNotEmpty
              ? '$_occupationType – $occupationDetail'
              : _occupationType)
          : occupationDetail.isNotEmpty
              ? occupationDetail
              : null;

      await dio.post('/api/v1/auth/register/', data: {
        'first_name': _firstCtrl.text.trim(),
        'last_name': _lastCtrl.text.trim(),
        'phone_number': _normalizePhone(_phoneCtrl.text.trim()),
        if (_secondPhoneCtrl.text.trim().isNotEmpty)
          'second_phone_number': _normalizePhone(_secondPhoneCtrl.text.trim()),
        'role': 'tenant',
        if (_idCtrl.text.trim().isNotEmpty)
          _hasPassport ? 'passport_number' : 'national_id': _idCtrl.text.trim(),
        if (normalizeKraPin(_kraCtrl.text) != null)
          'kra_pin': normalizeKraPin(_kraCtrl.text),
        if (occupation != null) 'occupation': occupation,
        if (_kinNameCtrl.text.trim().isNotEmpty)
          'next_of_kin_name': _kinNameCtrl.text.trim(),
        if (_kinPhoneCtrl.text.trim().isNotEmpty)
          'next_of_kin_phone': _normalizePhone(_kinPhoneCtrl.text.trim()),
      });

      // Upload ID photos if captured
      final phone = _normalizePhone(_phoneCtrl.text.trim());
      for (final entry in [
        ('front', _idFrontPhoto),
        ('back', _idBackPhoto),
      ]) {
        final side = entry.$1;
        final file = entry.$2;
        if (file != null) {
          try {
            await dio.post(
              '/api/v1/auth/upload-id/',
              data: FormData.fromMap({
                'side': side,
                'tenant_phone': phone,
                'photo': await MultipartFile.fromFile(
                  file.path,
                  filename: 'id_$side.jpg',
                ),
              }),
              options: Options(contentType: 'multipart/form-data'),
            );
          } catch (_) {
            // Non-fatal — tenant is created, photo can be uploaded later
          }
        }
      }

      widget.onDone();

      final createdId =
          widget.forUnitId == null ? null : await _findCreatedTenant(phone);

      // Started from a vacant unit, and we know the unit's terms: open the
      // tenancy here rather than sending the landlord to a second screen that
      // would only ask for what this one already has. The backend raises the
      // move-in invoice from it.
      String? billed;
      if (createdId != null && _unit != null) {
        billed = await _openTenancy(createdId);
      }
      if (!mounted) return;

      final messenger = ScaffoldMessenger.of(context);
      // A null id, or a unit we could not read, leaves the caller to run the
      // tenancy step by hand — that is what it falls back to.
      Navigator.pop(context, billed == null ? createdId : null);
      messenger.showSnackBar(SnackBar(
        content: Text(billed ?? 'Tenant registered successfully.'),
        backgroundColor: Colors.green,
      ));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(apiError(e)),
          backgroundColor: Theme.of(context).colorScheme.error,
        ));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _pickId(String side) async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.camera_alt),
              title: const Text('Take Photo'),
              onTap: () => Navigator.pop(ctx, ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library),
              title: const Text('Choose from Gallery'),
              onTap: () => Navigator.pop(ctx, ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
    if (source == null) return;
    final file = await _picker.pickImage(source: source, imageQuality: 85);
    if (file == null) return;
    setState(() {
      if (side == 'front') {
        _idFrontPhoto = file;
      } else {
        _idBackPhoto = file;
      }
    });
  }

  Widget _sectionLabel(String text) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 6),
      child: Text(
        text,
        style: KasaFont.sans(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.04,
          color: cs.kasaTextSub,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Scrollable form
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
            child: Form(
              key: _formKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // ── Personal Info ──────────────────────────────
                  _sectionLabel('Personal Information'),
                  Row(
                    children: [
                      Expanded(
                        child: TextFormField(
                          controller: _firstCtrl,
                          decoration: const InputDecoration(
                              labelText: 'First Name *', isDense: true),
                          textCapitalization: TextCapitalization.words,
                          validator: (v) => v!.isEmpty ? 'Required' : null,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextFormField(
                          controller: _lastCtrl,
                          decoration: const InputDecoration(
                              labelText: 'Last Name *', isDense: true),
                          textCapitalization: TextCapitalization.words,
                          validator: (v) => v!.isEmpty ? 'Required' : null,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _phoneCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Phone Number *',
                      hintText: '712 345 678',
                      prefixIcon: Icon(Icons.phone),
                      prefixText: '+254 ',
                      isDense: true,
                    ),
                    keyboardType: TextInputType.phone,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(12),
                    ],
                    validator: validateKenyanPhone,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _secondPhoneCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Second phone number',
                      helperText: 'Optional. Gets a copy of every bill, receipt and reminder.',
                      helperMaxLines: 2,
                      prefixIcon: Icon(Icons.phone_outlined),
                      prefixText: '+254 ',
                      isDense: true,
                    ),
                    keyboardType: TextInputType.phone,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(12),
                    ],
                    validator: (v) => (v ?? '').trim().isEmpty ? null : validateKenyanPhone(v),
                  ),

                  // ── Identity ───────────────────────────────────
                  _sectionLabel('Identity'),
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(value: false, label: Text('National ID')),
                      ButtonSegment(value: true, label: Text('Passport')),
                    ],
                    selected: {_hasPassport},
                    onSelectionChanged: (s) => setState(() {
                      _hasPassport = s.first;
                      _idCtrl.clear();
                      _idBackPhoto = null;
                    }),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    key: ValueKey(_hasPassport),
                    controller: _idCtrl,
                    decoration: InputDecoration(
                      labelText: _hasPassport ? 'Passport Number' : 'National ID Number',
                      hintText: _hasPassport ? 'e.g. AK1234567' : 'e.g. 12345678',
                      prefixIcon: const Icon(Icons.badge_outlined),
                      isDense: true,
                    ),
                    keyboardType: _hasPassport ? TextInputType.text : TextInputType.number,
                    textCapitalization:
                        _hasPassport ? TextCapitalization.characters : TextCapitalization.none,
                    inputFormatters: _hasPassport ? const [UpperCaseTextFormatter()] : null,
                    validator: (v) {
                      final value = (v ?? '').replaceAll(' ', '');
                      if (!_hasPassport || value.isEmpty) return null;
                      return RegExp(r'^[A-Z0-9]{6,12}$').hasMatch(value)
                          ? null
                          : 'Use the 6 to 12 letters and digits on the passport';
                    },
                  ),
                  const SizedBox(height: 12),

                  // WHY collected here: eRITS ties each registered property
                  // to the PIN of whoever occupies it, and a monthly filing
                  // missing tenant PINs is the thing KRA rejects. Asking at
                  // move-in is far easier than chasing it on the 19th.
                  TextFormField(
                    controller: _kraCtrl,
                    textCapitalization: TextCapitalization.characters,
                    inputFormatters: const [UpperCaseTextFormatter()],
                    decoration: const InputDecoration(
                      labelText: 'KRA PIN',
                      hintText: 'e.g. A012345678Z',
                      helperText: 'Needed for your monthly rental tax filing',
                      prefixIcon: Icon(Icons.receipt_long_outlined),
                      isDense: true,
                    ),
                    validator: validateKraPin,
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                          child: _IdPhotoTile(
                        label: _hasPassport ? 'Passport photo page' : 'ID Front',
                        file: _idFrontPhoto,
                        onTap: () => _pickId('front'),
                      )),
                      // A passport's details are all on its photo page.
                      if (!_hasPassport) ...[
                        const SizedBox(width: 10),
                        Expanded(
                            child: _IdPhotoTile(
                          label: 'ID Back',
                          file: _idBackPhoto,
                          onTap: () => _pickId('back'),
                        )),
                      ],
                    ],
                  ),

                  // ── Occupation ─────────────────────────────────
                  _sectionLabel('Occupation'),
                  DropdownButtonFormField<String>(
                    decoration:
                        const InputDecoration(labelText: 'Type', isDense: true),
                    initialValue: _occupationType,
                    hint: const Text('Select…'),
                    isExpanded: true,
                    items: _occupationTypes
                        .map((o) => DropdownMenuItem(value: o, child: Text(o)))
                        .toList(),
                    onChanged: (v) => setState(() => _occupationType = v),
                  ),
                  const SizedBox(height: 10),
                  TextFormField(
                    controller: _occupationCtrl,
                    decoration: InputDecoration(
                      labelText: _occupationType == 'Student'
                          ? 'School / Institution'
                          : 'Employer / Business Name',
                      isDense: true,
                    ),
                    textCapitalization: TextCapitalization.words,
                  ),

                  // ── Next of Kin ────────────────────────────────
                  _sectionLabel('Next of Kin'),
                  TextFormField(
                    controller: _kinNameCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Full Name',
                      prefixIcon: Icon(Icons.person_outline),
                      isDense: true,
                    ),
                    textCapitalization: TextCapitalization.words,
                  ),
                  const SizedBox(height: 10),
                  TextFormField(
                    controller: _kinPhoneCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Phone Number',
                      hintText: '712 345 678',
                      prefixIcon: Icon(Icons.phone_outlined),
                      prefixText: '+254 ',
                      isDense: true,
                    ),
                    keyboardType: TextInputType.phone,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(12),
                    ],
                  ),

                  const SizedBox(height: 6),
                  const Text(
                    'They sign in with a code sent to this number. No password to share.',
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                  const SizedBox(height: 4),
                  if (widget.forUnitId != null) ...[
                    _sectionLabel('Tenancy'),
                    if (_unit != null && !_alreadyLiving)
                      _MoveInSummary(
                        unit: _unit!,
                        depositPaid: _depositPaid,
                        extras: _extras,
                        received: _payment.entered,
                      ),
                    const SizedBox(height: 8),
                    InkWell(
                      onTap: () async {
                        final picked = await showDatePicker(
                          context: context,
                          initialDate: _startDate,
                          firstDate: DateTime(2000),
                          lastDate:
                              DateTime.now().add(const Duration(days: 365)),
                        );
                        if (picked != null) {
                          setState(() => _startDate = picked);
                        }
                      },
                      child: InputDecorator(
                        decoration: const InputDecoration(
                          labelText: 'Move-in date',
                          prefixIcon: Icon(Icons.event),
                          isDense: true,
                        ),
                        child: Text(_uiDate.format(_startDate)),
                      ),
                    ),
                    // The server bills a move-in only from this month on; say
                    // so, or entering a long-standing tenant looks like it will
                    // charge them a deposit.
                    if (_alreadyLiving)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          'Already living here: no move-in bill or welcome text. '
                          'Their bills start with the next month.',
                          style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.kasaTextSub),
                        ),
                      ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: _depositPaid,
                      onChanged: (v) => setState(() => _depositPaid = v),
                      title: const Text('Deposit already paid'),
                      subtitle: Text(
                        '${_kes(num.tryParse('${_unit?['deposit_amount']}') ?? 0)}, handed over before today. '
                        'Leave off if it is part of the payment below',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    // Only a landlord can record money, and only a move-in has
                    // a bill for it to go against.
                    if (!_alreadyLiving && ref.watch(userRoleProvider).valueOrNull == 'landlord')
                      _MoveInPaymentFields(
                        payment: _payment,
                        error: _paymentError,
                        onChanged: () => setState(() => _paymentError = null),
                      ),
                    const SizedBox(height: 4),
                  ],
                ],
              ),
            ),
          ),
        ),

        // Actions
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: _loading ? null : () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
              const SizedBox(width: 8),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size(120, 48),
                ),
                onPressed: _loading ? null : _submit,
                child: _loading
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Text('Register Tenant'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ─── Add Tenancy Dialog ─────────────────────────────────────────────────────────

class _AddTenancyDialog extends ConsumerStatefulWidget {
  const _AddTenancyDialog({
    required this.onDone,
    this.initialTenantId,
    this.initialUnitId,
  });
  final VoidCallback onDone;

  /// Set when arriving from a unit: the tenant just created, the unit they are
  /// moving into, and that unit's rent and deposit. Without these the landlord
  /// would re-pick, from scratch, everything they just told us.
  final int? initialTenantId;
  final int? initialUnitId;

  @override
  ConsumerState<_AddTenancyDialog> createState() => _AddTenancyDialogState();
}

class _AddTenancyDialogState extends ConsumerState<_AddTenancyDialog> {
  // Data loaded on init
  List<Map<String, dynamic>> _tenants = [];
  List<Map<String, dynamic>> _properties = [];
  bool _initialLoading = true;
  String? _loadError;

  // Maps for fast lookup
  final Map<int, Map<String, dynamic>> _propertiesMap = {};
  final Map<int, Map<String, dynamic>> _unitsMap = {};

  // Selections
  int? _selectedTenantId;
  int? _selectedPropertyId;
  int? _selectedUnitId;
  List<Map<String, dynamic>> _vacantUnits = [];

  // Form fields
  DateTime _startDate = DateTime.now();
  DateTime? _endDate;
  final _rentCtrl = TextEditingController();
  final _depositCtrl = TextEditingController();
  bool _depositPaid = false;
  final _payment = _MoveInPayment();
  String? _paymentError;
  final _notesCtrl = TextEditingController();
  bool _submitting = false;

  /// Started before this month: entered into Kasa, not moving in, so no
  /// move-in bill and no first rent to mark paid.
  bool get _alreadyLiving =>
      _startDate.isBefore(DateTime(DateTime.now().year, DateTime.now().month));

  final _fmt = DateFormat('dd MMM yyyy');
  final _apiDate = DateFormat('yyyy-MM-dd');

  @override
  void initState() {
    super.initState();
    _selectedTenantId = widget.initialTenantId;
    Future.microtask(_loadInitialData);
  }

  /// The property dropdown gates the unit dropdown, so arriving with only a
  /// unit means finding its property first. Reusing the two change handlers
  /// keeps this on exactly the path a manual selection takes — including
  /// filling rent and deposit from the unit.
  void _applyInitialUnit() {
    final unitId = widget.initialUnitId;
    if (unitId == null) return;
    for (final property in _properties) {
      final units =
          (property['units'] as List? ?? []).cast<Map<String, dynamic>>();
      if (units.any((u) => u['id'] == unitId)) {
        _onPropertyChanged(property['id'] as int);
        _onUnitChanged(unitId);
        return;
      }
    }
  }

  @override
  void dispose() {
    _rentCtrl.dispose();
    _depositCtrl.dispose();
    _notesCtrl.dispose();
    _payment.dispose();
    super.dispose();
  }

  Future<void> _loadInitialData() async {
    try {
      final dio = ref.read(dioProvider);
      final results = await Future.wait([
        fetchAllPages(dio, '/api/v1/auth/tenants/'),
        fetchAllPages(dio, '/api/v1/properties/'),
      ]);
      if (!mounted) return;

      final tenantList = results[0];
      final propList = results[1];
      setState(() {
        _tenants = tenantList.cast<Map<String, dynamic>>();
        _properties = propList.cast<Map<String, dynamic>>();
        for (final p in _properties) {
          _propertiesMap[p['id'] as int] = p;
        }
        _initialLoading = false;
      });
      _applyInitialUnit();
    } catch (e) {
      if (mounted) {
        setState(() {
          _loadError = e.toString();
          _initialLoading = false;
        });
      }
    }
  }

  void _onPropertyChanged(int? id) {
    final property = _propertiesMap[id];
    final vacantUnits = (property?['units'] as List<dynamic>? ?? [])
        .cast<Map<String, dynamic>>()
        .where((u) => u['status'] == 'vacant')
        .toList();
    _unitsMap.clear();
    for (final u in vacantUnits) {
      _unitsMap[u['id'] as int] = u;
    }
    setState(() {
      _selectedPropertyId = id;
      _selectedUnitId = null;
      _vacantUnits = vacantUnits;
      _rentCtrl.clear();
      _depositCtrl.clear();
    });
  }

  void _onUnitChanged(int? id) {
    final unit = _unitsMap[id];
    setState(() {
      _selectedUnitId = id;
      if (unit != null) {
        _rentCtrl.text = unit['rent_amount'].toString();
        _depositCtrl.text = unit['deposit_amount'].toString();
      }
    });
  }

  Future<void> _pickDate({required bool isStart}) async {
    final initial = isStart ? _startDate : (_endDate ?? _startDate);
    final first = isStart ? DateTime(2000) : _startDate;
    final last = DateTime(2035);
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: first,
      lastDate: last,
    );
    if (picked != null && mounted) {
      setState(() {
        if (isStart) {
          _startDate = picked;
        } else {
          _endDate = picked;
        }
      });
    }
  }

  Future<void> _submit() async {
    if (_selectedTenantId == null || _selectedUnitId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please select a tenant and unit.')),
      );
      return;
    }
    final rent = double.tryParse(_rentCtrl.text.replaceAll(',', ''));
    final deposit = double.tryParse(_depositCtrl.text.replaceAll(',', ''));
    if (rent == null || deposit == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter valid rent and deposit amounts.')),
      );
      return;
    }

    setState(() => _paymentError = _alreadyLiving ? null : _payment.problem);
    if (_paymentError != null) return;

    setState(() => _submitting = true);
    try {
      final dio = ref.read(dioProvider);
      final res = await dio.post('/api/v1/tenants/tenancies/', data: {
        'tenant': _selectedTenantId,
        'unit': _selectedUnitId,
        'start_date': _apiDate.format(_startDate),
        if (_endDate != null) 'end_date': _apiDate.format(_endDate!),
        'rent_amount': rent,
        'deposit_amount': deposit,
        'deposit_paid': _depositPaid,
        'notes': _notesCtrl.text.trim(),
      });
      if (!mounted) return;
      final paymentError =
          _alreadyLiving ? null : await _payment.record(context, dio, res.data['id'] as int);
      widget.onDone();
      if (mounted) {
        final messenger = ScaffoldMessenger.of(context);
        Navigator.pop(context);
        messenger.showSnackBar(SnackBar(
          content: Text(_alreadyLiving
              ? 'Tenancy created. Their bills start with next month.'
              : _addedMessage(paymentError: paymentError, paid: _payment.entered > 0)),
          backgroundColor: paymentError == null ? Colors.green : Theme.of(context).colorScheme.error,
        ));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(apiError(e)),
          backgroundColor: Theme.of(context).colorScheme.error,
        ));
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('New Tenancy'),
      content: _initialLoading
          ? const SizedBox(
              height: 100,
              child: Center(child: CircularProgressIndicator()),
            )
          : _loadError != null
              ? Text('Error loading data: $_loadError')
              : SizedBox(
                  width: double.maxFinite,
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Tenant picker
                        DropdownButtonFormField<int>(
                          isExpanded: true,
                          decoration:
                              const InputDecoration(labelText: 'Tenant *'),
                          initialValue: _selectedTenantId,
                          hint: _tenants.isEmpty
                              ? const Text('No tenants — add one first',
                                  overflow: TextOverflow.ellipsis)
                              : const Text('Select tenant',
                                  overflow: TextOverflow.ellipsis),
                          items: _tenants
                              .map((t) => DropdownMenuItem<int>(
                                    value: t['id'] as int,
                                    child: Text(
                                        '${t['first_name']} ${t['last_name']}',
                                        overflow: TextOverflow.ellipsis),
                                  ))
                              .toList(),
                          onChanged: (v) =>
                              setState(() => _selectedTenantId = v),
                        ),
                        const SizedBox(height: 12),

                        // Property picker
                        DropdownButtonFormField<int>(
                          isExpanded: true,
                          decoration:
                              const InputDecoration(labelText: 'Property *'),
                          initialValue: _selectedPropertyId,
                          hint: _properties.isEmpty
                              ? const Text('No properties — add one first',
                                  overflow: TextOverflow.ellipsis)
                              : const Text('Select property',
                                  overflow: TextOverflow.ellipsis),
                          items: _properties
                              .map((p) => DropdownMenuItem<int>(
                                    value: p['id'] as int,
                                    child: Text(p['name'] as String,
                                        overflow: TextOverflow.ellipsis),
                                  ))
                              .toList(),
                          onChanged: _onPropertyChanged,
                        ),
                        const SizedBox(height: 12),

                        // Unit picker (only shown after property selected)
                        if (_selectedPropertyId != null)
                          DropdownButtonFormField<int>(
                            isExpanded: true,
                            decoration: const InputDecoration(
                                labelText: 'Vacant Unit *'),
                            initialValue: _selectedUnitId,
                            hint: _vacantUnits.isEmpty
                                ? const Text('No vacant units',
                                    overflow: TextOverflow.ellipsis)
                                : const Text('Select unit',
                                    overflow: TextOverflow.ellipsis),
                            items: _vacantUnits
                                .map((u) => DropdownMenuItem<int>(
                                      value: u['id'] as int,
                                      child: Text(
                                          'Unit ${u['unit_number']} — ${_unitTypeLabel(u['unit_type'])}',
                                          overflow: TextOverflow.ellipsis),
                                    ))
                                .toList(),
                            onChanged:
                                _vacantUnits.isEmpty ? null : _onUnitChanged,
                          ),
                        const SizedBox(height: 12),

                        // Rent & Deposit
                        Row(
                          children: [
                            Expanded(
                              child: TextFormField(
                                controller: _rentCtrl,
                                decoration: const InputDecoration(
                                    labelText:
                                        'Rent (${AppConstants.currency})',
                                    prefixText: '${AppConstants.currency} '),
                                keyboardType: TextInputType.number,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextFormField(
                                controller: _depositCtrl,
                                decoration: const InputDecoration(
                                    labelText:
                                        'Deposit (${AppConstants.currency})',
                                    prefixText: '${AppConstants.currency} '),
                                keyboardType: TextInputType.number,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),

                        // Start date
                        InkWell(
                          onTap: () => _pickDate(isStart: true),
                          child: InputDecorator(
                            decoration: const InputDecoration(
                                labelText: 'Start Date *',
                                suffixIcon: Icon(Icons.calendar_today)),
                            child: Text(_fmt.format(_startDate)),
                          ),
                        ),
                        const SizedBox(height: 12),

                        // End date (optional)
                        InkWell(
                          onTap: () => _pickDate(isStart: false),
                          child: InputDecorator(
                            decoration: const InputDecoration(
                                labelText: 'End Date (optional)',
                                suffixIcon: Icon(Icons.calendar_today)),
                            child: Text(_endDate != null
                                ? _fmt.format(_endDate!)
                                : 'Open-ended'),
                          ),
                        ),
                        const SizedBox(height: 4),

                        // Deposit paid
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Deposit already paid'),
                          value: _depositPaid,
                          onChanged: (v) =>
                              setState(() => _depositPaid = v ?? false),
                          controlAffinity: ListTileControlAffinity.leading,
                        ),
                        if (!_alreadyLiving && ref.watch(userRoleProvider).valueOrNull == 'landlord')
                          _MoveInPaymentFields(
                            payment: _payment,
                            error: _paymentError,
                            onChanged: () => setState(() => _paymentError = null),
                          ),
                      ],
                    ),
                  ),
                ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: (_submitting || _initialLoading) ? null : _submit,
          child: _submitting
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('Create Tenancy'),
        ),
      ],
    );
  }

  String _unitTypeLabel(dynamic type) {
    const labels = {
      'bedsitter': 'Bedsitter',
      '1bed': '1 Bed',
      '2bed': '2 Bed',
      '3bed': '3 Bed',
      'studio': 'Studio',
      'commercial': 'Commercial',
    };
    return labels[type] ?? type.toString();
  }
}

// ─── ID Photo Tile ────────────────────────────────────────────────────────────

class _IdPhotoTile extends StatelessWidget {
  const _IdPhotoTile({
    required this.label,
    required this.file,
    required this.onTap,
  });
  final String label;
  final XFile? file;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasPhoto = file != null;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 90,
        decoration: BoxDecoration(
          color: hasPhoto
              ? theme.colorScheme.primaryContainer.withValues(alpha: 0.3)
              : theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: hasPhoto
                ? theme.colorScheme.primary
                : theme.colorScheme.outline.withValues(alpha: 0.4),
            width: hasPhoto ? 1.5 : 1,
          ),
        ),
        child: hasPhoto
            ? ClipRRect(
                borderRadius: BorderRadius.circular(9),
                child: Image.network(
                  file!.path,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) =>
                      _placeholder(theme, label, true),
                ),
              )
            : _placeholder(theme, label, false),
      ),
    );
  }

  Widget _placeholder(ThemeData theme, String label, bool captured) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(
          captured ? Icons.check_circle_outline : Icons.add_a_photo_outlined,
          color:
              captured ? theme.colorScheme.primary : theme.colorScheme.outline,
          size: 28,
        ),
        const SizedBox(height: 4),
        Text(
          captured ? 'Captured' : label,
          style: TextStyle(
            fontSize: 11,
            color: captured
                ? theme.colorScheme.primary
                : theme.colorScheme.outline,
          ),
        ),
      ],
    );
  }
}

/// What the tenant will be billed to move in. Shown before the landlord
/// commits, so the figures are never a surprise on either side.
class _MoveInSummary extends StatelessWidget {
  const _MoveInSummary({
    required this.unit,
    required this.depositPaid,
    required this.extras,
    required this.received,
  });

  final Map<String, dynamic> unit;
  final bool depositPaid;
  final List<Map<String, dynamic>> extras;

  /// Entered in the payment section below, before it is recorded.
  final num received;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final money = NumberFormat('#,###');
    final rent = num.tryParse('${unit['rent_amount']}') ?? 0;
    final deposit = num.tryParse('${unit['deposit_amount']}') ?? 0;
    final billed = rent + (depositPaid ? 0 : deposit) + _extrasTotal(extras);
    final left = billed - received;

    Widget row(String label, String value, {bool strong = false}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  color: strong ? cs.onSurface : cs.kasaTextSub,
                  fontWeight: strong ? FontWeight.w700 : FontWeight.w400,
                ),
              ),
              Text(
                value,
                style: KasaFont.sans(
                  fontSize: strong ? 14 : 12,
                  fontWeight: strong ? FontWeight.w600 : FontWeight.w500,
                  color: cs.onSurface,
                ),
              ),
            ],
          ),
        );

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: cs.kasaElev,
        borderRadius: BorderRadius.circular(KasaRadius.sm),
        border: Border.all(color: cs.kasaStroke, width: KasaBorders.card),
      ),
      child: Column(
        children: [
          row('Unit ${unit['unit_number']} — first month rent', 'KES ${money.format(rent)}'),
          row('Security deposit', depositPaid ? 'Paid' : 'KES ${money.format(deposit)}'),
          for (final charge in extras)
            row('${charge['name']}', 'KES ${money.format(num.tryParse('${charge['unit_price']}') ?? 0)}'),
          if (received > 0) row('Received', '- KES ${money.format(received)}'),
          const Divider(height: 14),
          if (left < 0)
            row('Kept for next bill', 'KES ${money.format(-left)}', strong: true)
          else
            row(left == 0 ? 'Nothing left to pay' : 'Left to pay', 'KES ${money.format(left)}', strong: true),
        ],
      ),
    );
  }
}
