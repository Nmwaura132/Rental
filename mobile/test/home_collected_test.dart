import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rental_manager/core/api/api_client.dart';
import 'package:rental_manager/core/providers/user_role_provider.dart';
import 'package:rental_manager/features/dashboard/dashboard_screen.dart';

import 'support/kasa_test_fonts.dart';

class _Offline implements HttpClientAdapter {
  @override
  void close({bool force = false}) {}
  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<List<int>>? s, Future<void>? c) async =>
      throw DioException(requestOptions: o, type: DioExceptionType.connectionError);
}

const _home = <String, dynamic>{
  'total_units': 4,
  'occupied_units': 4,
  'overdue_amount_kes': '0',
  'overdue_invoices': 0,
  'expected_this_month_kes': '106600.00',
  'collected_against_expected_kes': '81100.00',
  'collected_months': [
    {'month': '2026-11-01', 'expected': '106600.00', 'collected': '81100.00'},
    {'month': '2026-10-01', 'expected': '76500.00', 'collected': '76500.00'},
    {'month': '2026-09-01', 'expected': '0', 'collected': '0'},
  ],
};

Future<void> _pump(WidgetTester tester, {double textScale = 1.0, Size size = const Size(390, 844)}) async {
  tester.view.physicalSize = Size(size.width * 3, size.height * 3);
  tester.view.devicePixelRatio = 3;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(() {
    tester.view.reset();
    tester.platformDispatcher.clearAllTestValues();
  });
  FlutterSecureStorage.setMockInitialValues({'user_name': 'Peter'});
  await tester.pumpWidget(ProviderScope(
    overrides: [
      dioProvider.overrideWithValue(Dio()..httpClientAdapter = _Offline()),
      userRoleProvider.overrideWith((ref) async => 'landlord'),
      dashboardProvider.overrideWith((ref) async => _home),
    ],
    child: const MaterialApp(home: DashboardScreen()),
  ));
  await tester.pumpAndSettle();
}

Future<void> _swipe(WidgetTester tester) async {
  await tester.drag(find.byType(PageView), const Offset(-500, 0));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadKasaFonts);

  testWidgets('it opens on this month', (tester) async {
    await _pump(tester);
    expect(find.text('Collected · November'), findsOneWidget);
  });

  testWidgets('a swipe shows the month before', (tester) async {
    await _pump(tester);
    await _swipe(tester);
    expect(find.text('KES 76,500'), findsOneWidget);
  });

  testWidgets('a month with no bills says so', (tester) async {
    await _pump(tester);
    await _swipe(tester);
    await _swipe(tester);
    expect(find.text('No bills raised for September'), findsOneWidget);
  });

  testWidgets('after the months it offers to see more', (tester) async {
    await _pump(tester);
    for (var i = 0; i < 3; i++) {
      await _swipe(tester);
    }
    expect(find.text('See more months'), findsOneWidget);
  });

  testWidgets('it fits a narrow phone with large text', (tester) async {
    await _pump(tester, textScale: 1.3, size: const Size(320, 700));
    expect(tester.takeException(), isNull);
  });
}
