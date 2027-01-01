import 'package:flutter_test/flutter_test.dart';

import 'package:goosh/main.dart';

void main() {
  testWidgets('App renders without crashing', (WidgetTester tester) async {
    await tester.pumpWidget(const GooshApp());
    expect(find.text('Goosh'), findsOneWidget);
  });
}
