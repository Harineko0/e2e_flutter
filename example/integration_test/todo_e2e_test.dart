import 'package:e2e_example/main.dart' as app;
import 'package:e2e_flutter/e2e_flutter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'e2e_config.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  group('todos', () {
    // A plain integration test: the agent is not involved.
    testWidgets('adds and completes todos with finders', (tester) async {
      app.main();
      await tester.pumpAndSettle();
      for (final title in ['Buy milk', 'Walk the dog']) {
        await tester.enterText(find.byType(TextField), title);
        await tester.tap(find.widgetWithText(ElevatedButton, 'Add'));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.widgetWithText(CheckboxListTile, 'Buy milk'));
      await tester.pumpAndSettle();

      expect(find.text('1 remaining'), findsOneWidget);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.byType(CheckboxListTile), findsOneWidget);
    });

    // The same flow, with the agent doing the steps a finder would have to spell out.
    testWidgets(
      'the Done filter shows only completed todos',
      skip: model == null,
      (tester) async {
        app.main();
        await tester.pumpAndSettle();
        final agent = Agent(tester, e2e);

        await agent.act('add todos "Buy milk" and "Walk the dog"');
        await agent.act('complete "Buy milk"');
        // On a phone the soft keyboard stays up after typing and can cover the
        // list; a judgment only sees what is on screen.
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();
        await agent.waitFor(
          '"Buy milk" is completed and "Walk the dog" is open',
        );

        await tester.tap(find.text('Done'));
        await tester.pumpAndSettle();

        expect(find.byType(CheckboxListTile), findsOneWidget);
        await agent.assertThat('the only todo listed is "Buy milk"');
        final data = await agent.extract(
          'every todo title',
          schema: z.object({'titles': z.array(z.string())}),
        );
        expect(data['titles'], ['Buy milk']);
      },
    );
  });
}
