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

    test.skipIf(model == null)('the Done filter shows only completed todos', (
      f,
    ) async {
      final Fixtures(:agent, :screen, :device) = f;
      await agent.act('add todos "Buy milk" and "Walk the dog"');
      await agent.act('complete "Buy milk"');
      // On a phone the soft keyboard stays up after typing and can cover the
      // list; a judgment only sees what is on screen.
      await device.dismissKeyboard();
      await agent.waitFor('"Buy milk" is completed and "Walk the dog" is open');

      await screen.getByText('Done').tap();

      await expect(screen.getByTestId('todo')).toHaveCount(1);
      await agent.assertThat('the only todo listed is "Buy milk"');
      final data = await agent.extract(
        'every todo title',
        schema: z.object({'titles': z.array(z.string())}),
      );
      expect(data['titles']).toEqual(['Buy milk']);
    });
  });
}
