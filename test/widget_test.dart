import 'package:flutter_test/flutter_test.dart';
import 'package:practical_work_10_3/main.dart';

void main() {
  testWidgets('Migration app displays main interface', (tester) async {
    await tester.pumpWidget(const MigrationApp());

    expect(find.text('SQLite Migration Manager'), findsOneWidget);
  });
}
