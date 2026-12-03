# e2e_flutter example

A todo app (`lib/todo_app.dart`) with end-to-end tests in `integration_test/`:

- `todo_e2e_test.dart`: a plain `testWidgets` test with finders, and the same flow with agent steps, which runs
  when a model key is set.
- `offline_agent_test.dart`: the agent loop and the replay cache with a scripted model. It needs no API key.
- `e2e_config.dart`: the config. It picks Gemini on Vertex AI, the Gemini API, or Claude, depending on which key you
  pass.

```dart
import 'package:e2e_example/main.dart' as app;
import 'package:e2e_flutter/e2e_flutter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'e2e_config.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the Done filter shows only completed todos', skip: model == null, (tester) async {
    app.main();
    await tester.pumpAndSettle();
    final agent = Agent(tester, e2e);

    await agent.act('add todos "Buy milk" and "Walk the dog"');
    await agent.act('complete "Buy milk"');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await agent.waitFor('"Buy milk" is completed and "Walk the dog" is open');

    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();

    expect(find.byType(CheckboxListTile), findsOneWidget);
    await agent.assertThat('the only todo listed is "Buy milk"');
  });
}
```

## Run

```bash
flutter test integration_test/offline_agent_test.dart -d <device>
flutter test integration_test/todo_e2e_test.dart -d <device> --dart-define=VERTEX_API_KEY=$VERTEX_API_KEY
```

To record the replay cache into `.e2e/cache/entries.json`, run through the driver:

```bash
flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/todo_e2e_test.dart -d <device> --dart-define=VERTEX_API_KEY=$VERTEX_API_KEY
```
