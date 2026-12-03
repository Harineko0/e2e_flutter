# e2e_flutter

[English README](README.md)

npm パッケージ [`e2e`](https://www.npmjs.com/package/e2e)（v0.25.0）を Flutter 向けに Dart へ移植したものです。
自然言語でゴールを書くとエージェントがアプリを操作します。結果は同じテストの中でロケータとアサーションで確かめます。
対象プラットフォームは Android と iOS です。

```dart
// integration_test/billing_e2e_test.dart
import 'package:e2e_flutter/e2e_flutter.dart';

import 'e2e_config.dart';

void main() {
  useConfig(config);

  test('a member upgrades to Pro', (f) async {
    final Fixtures(:app, :agent, :screen) = f;
    await app.open('/settings/billing');

    await agent.act('upgrade the workspace to the Pro plan');
    await agent.assertThat('the invoice preview shows a prorated amount');

    await expect(screen.getByRole('status')).toContainText('Pro');
  });
}
```

## 仕組み

元の `e2e` は、ホスト側のランナーが [agent-device](https://github.com/callstack/agent-device) を通じて外部からシミュレータや実機を操作します。
この移植では、アプリと同じプロセスで動く `integration_test` の上でテストを実行します。

- 画面: Flutter のセマンティクスツリーを、元のパッケージと同じ `#n42 button "Add" [disabled]` 形式のノードツリーに変換します。ロールの語彙（`button`、`textbox`、`checkbox` など）も同じです。
- 操作: `WidgetTester` で座標をタップ・ドラッグし、`EditableText` に直接入力します。ジェスチャーはヒットテストを通るので、実際のタッチと同じ経路を通ります。
- モデル呼び出し: デバイス上から HTTP で LLM API を直接呼びます。

## セットアップ

```yaml
# pubspec.yaml
dev_dependencies:
  integration_test:
    sdk: flutter
  e2e_flutter: ^0.1.0

flutter:
  assets:
    - .e2e/cache/entries.json   # リプレイキャッシュ（後述）。最初は {} を置く
```

設定は `e2e.config.ts` の代わりに Dart で書きます。

```dart
// integration_test/e2e_config.dart
import 'package:e2e_flutter/e2e_flutter.dart';
import 'package:my_app/app.dart';

// デバイスはホストの環境変数を読めないので、キーは dart-define で渡す
const vertexKey = String.fromEnvironment('VERTEX_API_KEY');

final config = defineConfig(E2EConfig(
  targets: [
    Target(
      app: TargetApp(
        builder: () => const MyApp(),     // または main: app.main
        bundleId: 'com.example.app',
        linkBase: 'myapp://',             // app.open('/orders/42') → myapp://orders/42
        clearState: () async { /* SharedPreferences などを消す */ },
      ),
    ),
  ],
  agents: {
    'default': AgentConfig(
      model: vertex('gemini-3.5-flash', apiKey: vertexKey, thinkingLevel: 'low'),
      context: '"Add" creates a todo from the "New todo" field.',
    ),
  },
  secrets: {'apiKey': const String.fromEnvironment('API_KEY')},
  credentials: {'admin': CredentialConfig(username: 'ada@example.test', password: const String.fromEnvironment('ADMIN_PASSWORD'))},
));
```

ドライバ（キャッシュとレポートをホストに書き戻すもの）:

```dart
// test_driver/integration_test.dart
import 'package:e2e_flutter/driver.dart';

Future<void> main() => e2eDriver();
```

## 実行

```bash
# 素早く回す
flutter test integration_test -d <device> --dart-define=VERTEX_API_KEY=$VERTEX_API_KEY

# キャッシュとレポートをホストに書き戻す（.e2e/cache/entries.json と .e2e/report.json）
flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/todo_e2e_test.dart -d <device> \
  --dart-define=VERTEX_API_KEY=$VERTEX_API_KEY
```

| `e2e` CLI | この移植 |
| --- | --- |
| `--grep checkout` | `flutter test --plain-name checkout` |
| `--tag smoke` | `--dart-define=E2E_TAG=smoke` |
| `--target ios` | `--dart-define=E2E_TARGET=ios`（未指定時はデバイスのプラットフォームに合うターゲット） |
| `--strict-cache` | `--dart-define=E2E_STRICT_CACHE=true` または `CacheConfig(strict: true)` |
| `CI=1` | `--dart-define=CI=true`（未指定時の retries が 1、キャッシュが read-only になる） |
| `--debug` | `--dart-define=E2E_DEBUG=true`（モデル呼び出しごとの時間・トークン数・推論トークン数と、各アクションの時間を出力） |

`example/` に、同梱の Todo アプリを対象にした動くサンプルがあります。

- `todo_e2e_test.dart` はロケータのみのテストと、API キーがあるときだけ動くエージェントのテストです。
- `offline_agent_test.dart` は API キーなしで、スクリプト化したモデルを使ってエージェントとキャッシュを一通り動かします。

## API 対応表

| npm `e2e` | `e2e_flutter` |
| --- | --- |
| `import { test, expect } from 'e2e'` | `import 'package:e2e_flutter/e2e_flutter.dart'`（`flutter_test` の `test`/`expect` とは同時に import しない） |
| `test('t', async ({ app, agent, screen }) => {})` | `test('t', (f) async { final Fixtures(:app, :agent, :screen) = f; })` |
| `test('t', { retries: 2 }, fn)` | `test('t', retries: 2, (f) async {})`（オプションは名前付き引数） |
| `describe('g', { tags: ['x'] }, () => {})` | `describe('g', tags: ['x'], () {})` |
| `beforeEach` / `afterEach` / `beforeAll` / `afterAll` | 同名 |
| `test.skip` / `test.fixme` / `test.fail` / `test.slow` / `test.setTimeout` / `test.todo` / `test.skipIf` / `test.runIf` / `test.each` | 同名（`test.skip('t', fn)` でも実行中の `test.skip(cond, reason)` でも使える） |
| `test.extend({ ws: async ({}, use) => {} })` | `test.extend({'ws': Fixture<Ws>((f, use) async {})})`。取得は `f.get<Ws>('ws')` |
| `agent.act(goal, { params, maxSteps, onAction })` | `agent.act(goal, params: {...}, maxSteps: 10, onAction: (e) {})` |
| `agent.assert(stmt, { vision: true, explore: true })` | `agent.assertThat(stmt, vision: true, explore: true)`（Dart では `assert` が予約語） |
| `agent.waitFor` / `agent.extract(…, { schema: z.object(…) })` | `agent.waitFor` / `agent.extract(…, schema: z.object({...}))` |
| `screen.getByRole('button', 'Sign in')` | `screen.getByRole('button', name: 'Sign in')` |
| `getByLabel` / `getByText` / `getByPlaceholder` / `getByDisplayValue` / `getByTestId` | 同名。`getByTestId` は `Semantics(identifier:)` を読む |
| `.filter({ hasText, has })` / `.first()` / `.nth()` / `.or()` | 同名（名前付き引数） |
| `tap` `doubleTap` `longPress` `fill` `pressSequentially` `clear` `press` `check` `uncheck` `focus` `blur` `dragTo` `scrollIntoView` `swipe` | 同名 |
| `textContent` `inputValue` `getAttribute` `isVisible` `isEnabled` `isChecked` `boundingBox` `count` `all` `allTextContents` `waitFor` | 同名 |
| `screen.tapAt({ x: '50%', y: 120 })` / `screen.swipe({ direction: 'up' })` / `scrollUntilVisible` / `tree` / `debug` | `screen.tapAt(ScreenPoint('50%', 120))` / `screen.swipe(direction: ScrollDirection.up)` / 同名 |
| `expect(locator).toBeVisible()` ほか全ロケータマッチャー | 同名（`toHaveScreenshot` を除く） |
| `expect(value).toEqual()` ほか値マッチャー、`.not`、`expect.poll`、`expect.soft`、`expect(fn).toPass()` | 同名 |
| `expect.any(Number)` / `expect.objectContaining` … | `expect.any<int>()` / `expect.objectContaining` … |
| `secrets.get('name')` / `credentials.user('admin').password` / `unique(v)` | 同名 |
| `AgentError` / `isAgentError` / エラーコード | 同名・同じコード（`AgentErrorCode.assertionFailed == 'ASSERTION_FAILED'`） |
| `defineTool({ description, inputSchema, execute })`（`e2e/agent`） | `defineTool(description:, inputSchema: z.object({...}), execute: (input, ctx) async {})` |
| AI SDK のモデル (`gateway(...)`, `openai(...)`) | `anthropic(...)`, `openai(...)`, `google(...)`（Gemini API）, `vertex(...)`（Vertex AI。サービスアカウントに紐付けた API キー）, `openrouter(...)`, `openaiCompatible(baseUrl: ...)`。`LanguageModel` を実装すれば任意のプロバイダを使える。Gemini 3 は `thinkingLevel: 'low'` で 1 ターンが速くなる |
| Zod / Standard Schema | `z.object`, `z.string`, `z.number`, `z.integer`, `z.boolean`, `z.array`, `z.enumOf`, `.optional()`, `.nullable()`, `.describe()`, `.transform()` |
| `device.setAppearance('dark')` / `device.openLink(url)` | 同名（加えて `device.setTextScale`, `device.setLocale`） |

## エージェント

元の実装からそのまま移植したもの:

- ポリシー文とプロンプト: `BASE_RULES`、判定・抽出のリクエスト文、修復プロトコル。
- 観測形式: 最初は画面全体、以降は `added` / `changed` / `removed` の差分。大半が変わったときは全体を送り直す。
- ツール群: `tap`, `double_tap`, `long_press`, `type`, `press`, `check`, `scroll`, `scroll_to`, `back`, `dismiss_keyboard`, `screenshot`, `tap_at`, `drag_at`, `type_secret`, `observe`, `complete_step`。
- ループガード: 連続失敗 3 回で警告、5 回で判定を強制する。同一呼び出しの繰り返しも検出する。予算の終盤は `complete_step` を強制する。
- 判定の 3 値（`holds` / `fails` / `inconclusive`）、`waitFor` が画面の変化時にだけ判定すること、`extract` の `found` / `missing` プロトコル。
- エラーコードと終了ステータス（`passed` / `failed` / `blocked`）。

`Secret` 型の param は、モデルには名前しか見えません。値はランナーが `type_secret` で入力し、観測・ログ・レポートでは `<secret:name>` に置き換えます。

## リプレイキャッシュ

`agent.act` が成功すると、その操作を「ロール・名前・テスト ID」で記述して記録します。ノード ID は再起動すると変わるためです。
テストが通った時点でエントリが書き込まれます。次回の実行では、開始画面（`<bundleId> / <画面タイトル>`）が一致すればモデルを呼ばずにリプレイします。
途中で対象が見つからない場合は、そこまでの経緯を添えてエージェントに引き継ぎます（`strict` 指定時は `REPLAY_STALE` で失敗）。

- デバイスでは、アセットに含めた `.e2e/cache/entries.json` を読みます。新しいエントリは `flutter drive` の `e2eDriver()` がホストのこのファイルにマージします。このファイルをコミットすれば、CI でモデル呼び出しなしにリプレイできます。
- ホストの `flutter test` では、同じファイルを直接読み書きします。
- `CacheConfig(store: ...)` に `CacheStore` を実装したものを渡せば、保存先を差し替えられます。

## 実機・エミュレータでの注意

- ソフトウェアキーボードに隠れたノードは、元の実装と同じく `[hidden]` として扱います。小さい画面でキーボードが出たままだとリストが隠れ、`agent.assertThat` や `agent.waitFor` が「見えない」と判定します。確認の前に `device.dismissKeyboard()` を呼んでください。
- モデルへの HTTP 接続は使い回しますが、4 秒使われなかった接続は閉じます。エミュレータの NAT は、使われていない接続を通知なしに切るためです。
- 応答のないリクエストは `stallTimeout`（既定 20 秒）で打ち切り、新しい接続で 1 回だけ再送します。
- 429（レート制限）や 5xx は、2 秒後と 4 秒後の最大 2 回まで再試行します。

## 元の実装との違い・未移植の機能

エンジンがプロセス内で動くことによる制約:

- アプリの外は操作できません。システムダイアログ、権限プロンプト、他アプリ、ホーム画面、ネットワーク切り替えなどです（`device.setNetwork` などは `UNSUPPORTED_CAPABILITY`）。
- `launchArguments` と `permissions` はありません。`app.open()` は新しいウィジェットツリーでアプリを起動し直します。永続データは `TargetApp.clearState` で消してください。
- 動画録画（`app.startRecording`）と `toHaveScreenshot` は未対応です。スクリーンショットとビジョン入力は対応しています。
- `selectOption`, `setInputFiles`, `hover`, `secondaryTap` は、元のモバイルエンジンと同じく未対応です。

Dart の言語仕様による違い:

- `agent.assert` は `agent.assertThat` になりました。
- 位置引数とオプション引数のオーバーロードは名前付き引数にしました。
- `test.for` はありません（`test.each` の本体は常に `(row, f)` を受け取ります）。
- `test.extend` のフィクスチャは、名前を参照したかどうかに関係なく宣言順にすべてセットアップされます。

ランナーの違い:

- `flutter_test` の上で動きます。1 つのファイルのテストは 1 台のデバイスで順に実行されます。
- `serial` と `parallel` は受け付けますが効果はありません。`test.only` も CI で拒否するだけで、他のテストを絞り込みません。
- リトライは `testWidgets(retry:)` で実行し、試行ごとにアプリを起動し直します。

移植していないもの（Flutter のテスト実行では対象外のもの）:

- CLI（`init`, `doctor`, `explore`, `bug-bash`）
- MCP サーバー
- Web エンジンとデスクトップエンジン
- 各種レポーター（JUnit、CTRF、HTML、GitHub）
- テレメトリ
- OAuth サブスクリプションログイン

レポートは `.e2e/report.json`（ステップごとの結果）と、各ステップのコンソールログ（`[e2e] ✓ agent.act ...`）として出力します。

## ライセンス

Apache License 2.0（[LICENSE](LICENSE)、[NOTICE](NOTICE)）。エージェントのポリシー文とプロンプト、画面の表現形式、API の形は [`e2e`](https://github.com/e2e-inc/e2e)（Copyright 2026 TesterArmy, Inc.、Apache License 2.0）に由来します。本パッケージは独立した移植で、`e2e` の作者とは関係ありません。
