# e2e_flutter

[English README](README.md)

Flutter アプリ（Android / iOS）のためのエージェント型 E2E テストです。
`testWidgets` の中で LLM エージェントを使えます。
自然言語でゴールを書くとエージェントがアプリを操作し、結果はいつものファインダーとマッチャーで確かめます。

```dart
import 'package:e2e_flutter/e2e_flutter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:my_app/main.dart' as app;

import 'e2e_config.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the Done filter shows only completed todos', (tester) async {
    app.main();
    await tester.pumpAndSettle();
    final agent = Agent(tester, e2e);

    await agent.act('add todos "Buy milk" and "Walk the dog"');
    await agent.act('complete "Buy milk"');
    await agent.waitFor('"Buy milk" is completed and "Walk the dog" is open');

    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();

    expect(find.byType(CheckboxListTile), findsOneWidget);
    await agent.assertThat('the only todo listed is "Buy milk"');
  });
}
```

テストランナー、アプリの起動、ファインダー、ジェスチャー、`expect` はすべて `flutter_test` と `integration_test` のものです。
`e2e_flutter` が足すのは `Agent` だけなので、既存のテスト資産にそのまま乗せられます。
既存のテストにエージェントのステップを 1 行足すことも、両方を混ぜた新しいテストを書くこともできます。

エージェントは npm パッケージ [`e2e`](https://www.npmjs.com/package/e2e)（v0.25.0）の `agent` を Dart に移植したものです。
`act` / `assert` / `waitFor` / `extract` の API、エージェントのプロンプト、画面の形式、リプレイキャッシュを引き継いでいます。
独立した移植であり、`e2e` の作者とは関係がありません。

## 仕組み

エージェントはアプリと同じプロセスで、テストが持っている `WidgetTester` の上で動きます。

- 画面: Flutter のセマンティクスツリーを、元のパッケージと同じ `#n42 button "Add" [disabled]` 形式のノードツリーに変換します。ロールの語彙（`button`、`textbox`、`checkbox` など）も同じです。
- 操作: `WidgetTester` で座標をタップ・ドラッグし、`EditableText` に直接入力します。ジェスチャーはヒットテストを通るので、実際のタッチと同じ経路を通ります。
- モデル呼び出し: デバイス上から HTTPS で LLM API を直接呼びます。

| ステップ | API | モデル呼び出し |
| --- | --- | --- |
| ゴール | `agent.act` | あり（リプレイキャッシュが再生できれば無し） |
| 判定 | `agent.assertThat`、`agent.waitFor`、`agent.extract` | あり |
| それ以外 | `flutter_test` の `find`、`tester.tap`、`expect` など | 無し |

## セットアップ

```yaml
# pubspec.yaml
dev_dependencies:
  flutter_test:
    sdk: flutter
  integration_test:
    sdk: flutter
  e2e_flutter: ^0.2.0

flutter:
  assets:
    - .e2e/cache/entries.json   # リプレイキャッシュ（後述）。最初は {} を置く
```

Flutter 3.35 以降が必要です。

`E2EConfig` には、すべてのエージェントが共有するもの（モデル、リプレイキャッシュ、シークレット）を書きます。

```dart
// integration_test/e2e_config.dart
import 'package:e2e_flutter/e2e_flutter.dart';

// デバイスはホストの環境変数を読めないので、キーは dart-define で渡す
const vertexKey = String.fromEnvironment('VERTEX_API_KEY');

final e2e = E2EConfig(
  identity: 'com.example.app', // リプレイキャッシュのキーに入る
  agents: {
    'default': AgentConfig(
      model: vertex('gemini-3.5-flash', apiKey: vertexKey, thinkingLevel: 'low'),
      context: '"Add" creates a todo from the "New todo" field.',
    ),
  },
  secrets: {'apiKey': const String.fromEnvironment('API_KEY')},
  credentials: {
    'admin': CredentialConfig(username: 'ada@example.test', password: const String.fromEnvironment('ADMIN_PASSWORD')),
  },
);
```

エージェントは、アプリを画面に出したあとでテストの中で作ります。
アプリの起動方法は問いません。エージェントは tester が pump したものを読みます。

```dart
final agent = Agent(tester, e2e);                    // 'default' エージェント
final admin = Agent(tester, e2e, name: 'admin');     // agents の別のエントリ
final scoped = Agent(tester, e2e, context: 'The user is on the free plan.');
```

### モデル

| プロバイダ | ファクトリ |
| --- | --- |
| Anthropic | `anthropic('claude-sonnet-5-5', apiKey: ...)` |
| OpenAI | `openai('gpt-5.5-mini', apiKey: ...)` |
| Gemini API | `google('gemini-3.5-flash', apiKey: ..., thinkingLevel: 'low')` |
| Vertex AI 上の Gemini | `vertex('gemini-3.5-flash', apiKey: ...)`。API キーはサービスアカウントに紐づける必要があります |
| OpenRouter | `openrouter('anthropic/claude-sonnet-5.5', apiKey: ...)` |
| OpenAI 互換サーバー | `openaiCompatible('llama3.3', baseUrl: Uri.parse('http://10.0.2.2:11434/v1'))` |
| その他 | `LanguageModel` を実装する |

`AgentConfig(judge: ...)` で判定用に別のモデルを指定できます。
Gemini 3 では `thinkingLevel: 'low'` にすると 1 ターンがかなり速くなります。

### ドライバ

リプレイキャッシュとステップのレポートをプロジェクトに書き戻すには、ドライバ経由で実行します。

```dart
// test_driver/integration_test.dart
import 'package:e2e_flutter/driver.dart';

Future<void> main() => e2eDriver();
```

## 実行

```bash
# 手早く回すとき
flutter test integration_test -d <device> --dart-define=VERTEX_API_KEY=$VERTEX_API_KEY

# .e2e/cache/entries.json と .e2e/report.json をプロジェクトに書き戻すとき
flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/todo_e2e_test.dart -d <device> \
  --dart-define=VERTEX_API_KEY=$VERTEX_API_KEY
```

| フラグ | 効果 |
| --- | --- |
| `--dart-define=CI=true` | `CacheConfig(mode:)` を指定していなければ、キャッシュを読み取り専用にする |
| `--dart-define=E2E_STRICT_CACHE=true` | 再生できなくなった記録を `REPLAY_STALE` で失敗させる（`CacheConfig(strict: true)` と同じ） |
| `--dart-define=E2E_DEBUG=true` | モデル呼び出しごとの時間とトークン数、操作ごとの時間を出力する |

ステップごとにコンソールへ 1 行出力します（`[e2e] ✓ agent.act add the todo "Buy milk" 2140ms (modelCalls: 1, ...)`）。

[`example/`](example) に todo アプリの動く構成があります。
`todo_e2e_test.dart` にはファインダーだけのテストと、キーがあるときに動くエージェントのテストがあります。
`offline_agent_test.dart` は API キーなしで、台本どおりに答えるモデルを使ってエージェントとキャッシュを動かします。

## テストの書き方

### ゴール

`agent.act` は 1 つのゴールを受け取り、必要な操作をします。
ゴールに届けば `ActResult` を返し、失敗すれば `AgentError` を投げます。
ゴールは 1 つずつに分け、結果はあとで確かめてください。

```dart
await agent.act('open the Pro plan');
await agent.act('set the seats to {seats}', params: {'seats': 3});
expect(find.text('3 seats'), findsOneWidget);
```

ステップの成功とキャッシュ保存を Flutter 側で検証するには、`verify` を渡します。

```dart
await agent.act(
  'set the seats to {seats}',
  params: {'seats': 3},
  verify: () => find.text('3 seats').evaluate().length == 1,
);
```

同期・非同期のコールバックを渡せます。検証にはステップの残り時間を使います。特定のボタンへの操作が条件なら、`onBeforeAction` と `onAction` で集めた証跡も確認してください。
`false` を返すと、モデルまたは executor の成功判定後は `ASSERTION_FAILED`、再生完了後は `REPLAY_STALE` になります。再生完了後に検証が失敗すると、その時点でステップが終了します。
検証は記録の保存やキャッシュヒットの報告より先に実行されます。既存のキャッシュキーは引き続き利用でき、再生時に現在の検証が適用されます。実行済みの操作はアプリに反映されたままです。

実行ごとに変わる値は `unique()` に包むと、キャッシュがそのステップを再生できます。
シークレットはハンドルとして渡します。モデルが見るのは名前だけで、値はエージェントが入力します。

```dart
await agent.act('sign up with {email} and {password}', params: {
  'email': unique('ada+${DateTime.now().millisecondsSinceEpoch}@example.test'),
  'password': credentials.user('admin').password,
});
```

### 判定

ファインダーでは書きにくいことを判定に任せます。

```dart
await agent.assertThat('the dashboard shows a trial badge');
await agent.assertThat('the chart trends upward', vision: true);
await agent.waitFor('a download link appears', timeout: const Duration(minutes: 2));

final data = await agent.extract('every todo title', schema: z.object({'titles': z.array(z.string())}));
expect(data['titles'], contains('Buy milk'));
```

判定は `holds`、`fails`、`inconclusive` のどれかで答えます。
判定が見るのは今の画面だけで、それまでのステップは見ません。

### flutter_test と混ぜる

エージェントと tester は同じウィジェットツリーを操作するので、ステップは自由に混ぜられます。

```dart
await tester.enterText(find.byKey(const Key('email')), 'ada@example.test');
await agent.act('finish signing in');
await tester.pumpAndSettle();
expect(find.byType(HomePage), findsOneWidget);
```

`Semantics(identifier: ...)` はエージェントの画面に `testid="..."` として出て、記録したステップはそれで再生されます。
エージェントから見た画面は `await agent.tree()` で出力できます。

## API の対応

| npm `e2e` | `e2e_flutter` |
| --- | --- |
| `test('t', async ({ agent }) => {})` | `testWidgets('t', (tester) async { final agent = Agent(tester, e2e); })` |
| `agent.act(goal, { params, maxSteps, onAction })` | `agent.act(goal, params: {...}, maxSteps: 10, onAction: (e) {})` |
| `agent.assert(stmt, { vision, explore })` | `agent.assertThat(stmt, vision: true, explore: true)`（Dart では `assert` が予約語のため） |
| `agent.waitFor(cond, { timeout, interval })` | `agent.waitFor(cond, timeout: ..., interval: ...)` |
| `agent.extract(…, { schema: z.object(…) })` | `agent.extract(…, schema: z.object({...}))` |
| `{ agent: 'name' }` オプション | 呼び出しごとの `agent: 'name'`、または `Agent(tester, e2e, name: 'name')` |
| `e2e.config.ts` の `agents` / `cache` / `secrets` / `credentials` | `E2EConfig(agents:, cache:, secrets:, credentials:)` |
| `secrets`、`credentials`、`unique`、`AgentError`、エラーコード | 同じ名前・同じコード |
| `defineTool`（`e2e/agent`） | `defineTool(description:, inputSchema: z.object({...}), execute: (input, ctx) async {})` |
| Zod / Standard Schema | `z.object`, `z.string`, `z.number`, `z.integer`, `z.boolean`, `z.array`, `z.enumOf`, `.optional()`, `.nullable()`, `.describe()`, `.transform()` |
| `test`、`describe`、フック、フィクスチャ、`app`、`device`、`screen`、`expect` | `flutter_test` と `integration_test` の `testWidgets`、`group`、`setUp`、`find`、`tester`、`expect` |

## リプレイキャッシュ

`agent.act` のステップが通ると、行った操作をロール・名前・テスト ID で記録します（ノード ID は再起動をまたいで残らないため）。
次の実行で同じ画面（`<identity> / <画面タイトル>`）から始まれば、モデルを呼ばずに再生します。
記録した対象が見つからなければ、再生が止まったところからエージェントが引き継ぎます。
`strict` にすると、引き継がずに `REPLAY_STALE` で失敗します。

- デバイスでは `.e2e/cache/entries.json` アセットから読みます。新しいエントリは `e2eDriver()` がホスト側でこのファイルにマージします。コミットしておけば、CI はモデルなしで再生できます。
- ホストの `flutter test` では同じファイルを直接読み書きします。
- 別の場所に置くには、独自の `CacheStore` を `CacheConfig(store: ...)` に渡します。

## デバイスとエミュレータ

- ソフトキーボードの下にあるノードは、元のパッケージと同じく `[hidden]` になります。小さい画面ではキーボードがリスト全体を隠し、判定が「見えない」と答えることがあります。確かめる前にフォーカスを外してください（`FocusManager.instance.primaryFocus?.unfocus()`）。
- モデルへの接続は使い回しますが、4 秒アイドルになった接続は閉じます。エミュレータの NAT はアイドル接続をリセットなしで落とすためです。
- `stallTimeout`（既定 20 秒）以内に応答がないリクエストは打ち切り、新しい接続で 1 回だけ送り直します。
- レート制限（429）と 5xx は、ステップの期限内で 2 秒後・4 秒後・8 秒後の最大 3 回再試行します。

## `e2e` との違い

- 移植したのはエージェントだけです。テストランナー、フィクスチャ、ロケータ、`expect` は `flutter_test` のものを使います。
- エージェントはアプリと同じプロセスで動くので、アプリの外（システムダイアログ、権限ダイアログ、他のアプリ、ホーム画面）は操作できません。
- 画面録画には対応していません。スクリーンショットとビジョン入力には対応しています。
- `agent.assert` は `agent.assertThat` です。オプションのオブジェクトは名前付き引数になります。
- `agent.act(..., verify: ...)` を使うと、成功判定やキャッシュ更新の前に Flutter 側の検証を行えます。

移植していないもの: CLI（`init`、`doctor`、`explore`、`bug-bash`）、MCP サーバー、Web とデスクトップのエンジン、レポーター、テレメトリ、OAuth サブスクリプションログイン。

## コントリビュート

[CONTRIBUTING.md](CONTRIBUTING.md) を参照してください。

## ライセンス

Apache License 2.0。[LICENSE](LICENSE) と [NOTICE](NOTICE) を参照してください。
このパッケージの一部（エージェントのポリシーとプロンプト、画面の形式、API の形）は [`e2e`](https://github.com/e2e-inc/e2e)（Copyright 2026 TesterArmy, Inc.、Apache License 2.0）に由来します。
