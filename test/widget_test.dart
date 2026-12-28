import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:mobile_pos/main.dart';
import 'package:mobile_pos/screens/login_screen.dart';
import 'package:mobile_pos/services/api_service.dart';
import 'package:mobile_pos/services/session_service.dart';

void main() {
  setUp(() {
    ApiService.resetForTesting();
    SharedPreferences.setMockInitialValues({});
    SessionService.tokenReaderOverride = () async => null;
  });

  tearDown(() {
    SessionService.resetTestOverrides();
  });

  testWidgets('MyApp redirects to LoginScreen when unauthenticated',
      (WidgetTester tester) async {
    await tester.pumpWidget(const ProviderScope(child: MyApp()));
    await tester.pumpAndSettle();

    expect(find.byType(LoginScreen), findsOneWidget);
  });
}
