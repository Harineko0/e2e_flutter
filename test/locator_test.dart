import 'package:e2e_flutter/e2e_flutter.dart';

import 'support/todo_app.dart';

void main() {
  useConfig(
    defineConfig(
      E2EConfig(
        targets: [
          Target(
            app: TargetApp(builder: () => const TodoApp(), bundleId: 'com.example.todos'),
          ),
        ],
        cache: CacheConfig(mode: CacheMode.off),
        secrets: {'apiKey': 'sk-test-123456'},
        assertionTimeout: const Duration(seconds: 2),
        actionTimeout: const Duration(seconds: 3),
      ),
    ),
  );

  describe('locators', () {
    beforeEach((f) async {
      await f.app.open();
    });

    test('fills, taps, and counts', (f) async {
      final Fixtures(:screen) = f;
      await screen.getByLabel('New todo').fill('Buy milk');
      await screen.getByRole('button', name: 'Add').tap();
      await screen.getByPlaceholder('What needs doing?').fill('Walk the dog');
      await screen.getByRole('textbox').press('Enter');

      await expect(screen.getByTestId('todo')).toHaveCount(2);
      await expect(screen.getByRole('status')).toHaveText('2 remaining');
      await expect(screen.getByTestId('todo')).toHaveText(['Buy milk', 'Walk the dog']);
      expect(await screen.getByTestId('todo').allTextContents()).toEqual(['Buy milk', 'Walk the dog']);
    });

    test('checks a row and filters', (f) async {
      final Fixtures(:screen) = f;
      for (final title in ['Buy milk', 'Walk the dog']) {
        await screen.getByLabel('New todo').fill(title);
        await screen.getByRole('button', name: 'Add').tap();
      }
      final row = screen.getByRole('checkbox').filter(hasText: 'Buy milk');
      await row.check();
      await expect(row).toBeChecked();
      await expect(screen.getByRole('checkbox', name: 'Walk the dog')).not.toBeChecked();
      await expect(screen.getByRole('status')).toContainText('1 remaining');

      await screen.getByText('Done').tap();
      await expect(screen.getByTestId('todo')).toHaveCount(1);
      await expect(screen.getByText('Walk the dog')).toBeHidden();
      await expect(screen.getByText('Done')).toBeVisible();
    });

    test('an ambiguous locator fails fast', (f) async {
      final Fixtures(:screen) = f;
      for (final title in ['A', 'B']) {
        await screen.getByLabel('New todo').fill(title);
        await screen.getByRole('button', name: 'Add').tap();
      }
      Object? error;
      try {
        await screen.getByRole('checkbox').tap();
      } catch (e) {
        error = e;
      }
      expect(isAgentError(error, AgentErrorCode.locatorAmbiguous)).toBe(true);
      await screen.getByRole('checkbox').first().tap();
      await expect(screen.getByRole('checkbox').first()).toBeChecked();
      await expect(screen.getByRole('checkbox').last()).toBeChecked(checked: false);
    });

    test('a missing locator fails with LOCATOR_NOT_FOUND', (f) async {
      Object? error;
      try {
        await f.screen.getByRole('button', name: 'Delete').tap(timeout: const Duration(milliseconds: 300));
      } catch (e) {
        error = e;
      }
      expect(error).toMatchObject(expect.anything());
      expect((error as AgentError).code).toBe(AgentErrorCode.locatorNotFound);
    });

    test('navigates with a route and back', (f) async {
      final Fixtures(:screen, :app) = f;
      await screen.getByRole('button', name: 'About').tap();
      await expect(screen.getByText('Version 1.2.3')).toBeVisible();
      await expect(screen.getByRole('heading', name: 'About')).toBeVisible();
      await app.back();
      await expect(screen.getByRole('button', name: 'Add')).toBeVisible();
    });

    test('reads the tree as the agent does', (f) async {
      final tree = await f.screen.tree();
      expect(tree).toContain('textbox "New todo"');
      expect(tree).toContain('testid="new-todo"');
      expect(tree).toMatch(RegExp(r'#n\d+ button "Add"'));
    });

    test('disabled controls wait, then fail', (f) async {
      final Fixtures(:screen) = f;
      await screen.getByRole('button', name: 'Save').tap();
      await expect(screen.getByText('Saving…')).toBeVisible();
      await expect(screen.getByRole('button', name: 'Save')).toBeDisabled();
      await expect(screen.getByText('Saving…')).toBeHidden(timeout: const Duration(seconds: 3));
      await expect(screen.getByRole('button', name: 'Save')).toBeEnabled();
    });
  });

  describe('expect', () {
    test('value matchers', (f) async {
      expect(1 + 1).toBe(2);
      expect({
        'a': 1,
        'b': [1, 2],
      }).toEqual({
        'a': 1,
        'b': [1, 2],
      });
      expect({'a': 1, 'b': 2}).toMatchObject({'a': 1});
      expect([1, 2, 3]).toContain(2);
      expect('hello').toMatch(RegExp('^h'));
      expect(0.1 + 0.2).toBeCloseTo(0.3);
      expect({
        'user': {'name': 'Ada'},
      }).toHaveProperty('user.name', 'Ada');
      expect({'id': 7, 'name': 'x'}).toEqual({'id': expect.any<int>(), 'name': expect.stringContaining('x')});
      expect(null).toBeNull();
      expect('').toBeFalsy();
      expect(3).not.toBe(4);
      final parsed = expect({
        'titles': ['a'],
      }).toMatchSchema(z.object({'titles': z.array(z.string())}));
      expect(parsed['titles']).toEqual(['a']);
      Object? error;
      try {
        expect(1, 'the count').toBe(2);
      } catch (e) {
        error = e;
      }
      expect('$error').toContain('the count');
    });

    test('poll and toPass retry', (f) async {
      var reads = 0;
      await expect.poll(() => ++reads).toBeGreaterThan(2);
      var tries = 0;
      await expect(() async {
        tries += 1;
        expect(tries).toBeGreaterThanOrEqual(3);
      }).toPass(timeout: const Duration(seconds: 5));
    });

    test.fail('soft failures fail the test at the end', (f) async {
      expect.soft(1).toBe(2);
      expect(true).toBe(true);
    });
  });

  describe('test api', () {
    final withData = test.extend({
      'todos': Fixture<List<String>>((f, use) async {
        await f.app.open();
        for (final title in ['One', 'Two']) {
          await f.screen.getByLabel('New todo').fill(title);
          await f.screen.getByRole('button', name: 'Add').tap();
        }
        await use(['One', 'Two']);
      }),
    });

    withData('a fixture sets up data', (f) async {
      final todos = f.get<List<String>>('todos');
      await expect(f.screen.getByTestId('todo')).toHaveCount(todos.length);
    });

    test.each([
      {'title': 'Alpha'},
      {'title': 'Beta'},
    ])(r'adds $title', (row, f) async {
      await f.app.open();
      await f.screen.getByLabel('New todo').fill(row['title']!);
      await f.screen.getByRole('button', name: 'Add').tap();
      await expect(f.screen.getByText(row['title']!)).toBeVisible();
    });

    test('skips at run time', (f) async {
      test.skip(f.platform != 'nothing', 'never runs here');
      throw StateError('unreachable');
    });

    test('secrets fill and stay redacted', (f) async {
      await f.app.open();
      final secret = secrets.get('apiKey');
      await f.screen.getByLabel('New todo').fill(secret);
      await f.screen.getByRole('button', name: 'Add').tap();
      final tree = await f.screen.tree();
      expect(tree).toContain('<secret:apiKey>');
      expect(tree).not.toContain('sk-test-123456');
    });
  });
}
