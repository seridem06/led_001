import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:letrero_led/main.dart';

void main() {
  testWidgets('La app del letrero se construye', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const LetreroApp());
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(LedScreen), findsOneWidget);
  });
}