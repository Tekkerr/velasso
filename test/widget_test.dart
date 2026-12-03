import 'package:flutter_test/flutter_test.dart';
import 'package:velasso/data/repositories/velasso_repository.dart';
import 'package:velasso/data/services/supabase_service.dart';
import 'package:velasso/main.dart';

void main() {
  testWidgets('VelassoApp renders Daylight Atlas map screen and switches tabs', (tester) async {
    final repo = VelassoRepository(supabaseService: SupabaseService());

    await tester.pumpWidget(
      VelassoApp(
        repository: repo,
        enableNativeMap: false,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('VELASSO'), findsOneWidget);
    expect(find.text('Игроки'), findsOneWidget);
    expect(find.text('Сообщества'), findsOneWidget);
    expect(find.text('Импорт .FIT / .GPX'), findsOneWidget);

    await tester.tap(find.text('Заезды'));
    await tester.pumpAndSettle();
    expect(find.text('Заезды и телеметрия'), findsOneWidget);

    await tester.tap(find.text('Профиль'));
    await tester.pumpAndSettle();
    expect(find.text('Профиль, клубы и рейтинг'), findsOneWidget);
  });
}
