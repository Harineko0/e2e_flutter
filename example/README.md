# e2e_flutter example

A todo app (`lib/todo_app.dart`) with end-to-end tests in `integration_test/`:

- `todo_e2e_test.dart`: a locator-only test, and an agent test that runs when a model key is set.
- `offline_agent_test.dart`: the agent loop and the replay cache with a scripted model. It needs no API key.
- `e2e_config.dart`: the config. It picks Gemini on Vertex AI, the Gemini API, or Claude, depending on which key you
  pass.

```dart
import 'package:e2e_flutter/e2e_flutter.dart';

import 'e2e_config.dart';

void main() {
  useConfig(config);

  describe('todos', () {
    beforeEach((f) async {
      await f.app.open();
    });

    test('adds and completes todos with locators', (f) async {
      final Fixtures(:screen) = f;
      for (final title in ['Buy milk', 'Walk the dog']) {
        await screen.getByLabel('New todo').fill(title);
        await screen.getByRole('button', name: 'Add').tap();
      }
      await screen.getByRole('checkbox', name: 'Buy milk').check();

      await expect(screen.getByRole('status')).toHaveText('1 remaining');
      await screen.getByText('Done').tap();
      await expect(screen.getByTestId('todo')).toHaveCount(1);
    });

    test.skipIf(model == null)('the Done filter shows only completed todos', (f) async {
      final Fixtures(:agent, :screen, :device) = f;
      await agent.act('add todos "Buy milk" and "Walk the dog"');
      await agent.act('complete "Buy milk"');
      await device.dismissKeyboard();
      await agent.waitFor('"Buy milk" is completed and "Walk the dog" is open');

      await screen.getByText('Done').tap();

      await expect(screen.getByTestId('todo')).toHaveCount(1);
      await agent.assertThat('the only todo listed is "Buy milk"');
    });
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
