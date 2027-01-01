# ローカル検証・CI 運用ガイド

Arch は macOS ネイティブ（AppKit / WebKit）アプリであるため、GitHub Actions の共有 `macos-15` ランナーではジョブ開始前のキュー待ちが 10〜25 分以上に及ぶことがあります。

そのため本リポジトリでは **日常の品質検証をローカル中心** とし、**GitHub Actions は最低限の安全網** として運用します。

---

## 役割分担

| 検証環境 | トリガー / タイミング | 実行内容 |
| :--- | :--- | :--- |
| **ローカル** (`./scripts/verify.sh`) | 開発中 / PR 作成前 / マージ前 / インストール時 | Swift ビルド、テスト（`unit` / `fast` / `full`）、Python スクリプトテスト、Release `.app` ビルド・`/Applications/Arch.app` 差し替え |
| **GitHub Actions: `CI`** (`.github/workflows/ci.yml`, `macos-15`) | `main` への `push`、または手動実行（`workflow_dispatch`）のみ | クリーン環境でのビルド、フルテスト、`Release bundle` 生成の最終確認 |
| **GitHub Actions: `Python Tests`** (`.github/workflows/python-tests.yml`, `ubuntu-latest`) | `scripts/**` 等を変更する PR / `main` push | `uv run pytest`（Ubuntu ランナーで十数秒で完了） |

> [!NOTE]
> PR 作成・更新時には `macos-15` の `CI` は自動起動しません。PR をマージする前に、必ずローカルで `./scripts/verify.sh` を通してください。

---

## テストの 3 層構造

テストは実行時間と共有状態の有無で 3 層に分けています。実行の振り分けは `scripts/run_ci_tests.sh` に集約しています。

1. **Pure（ユニットテスト・並列実行）**
   - 対象スイート: `AdBlockEngineTests`（同梱 15 万件を使わない軽量検証）、`AdjustmentSliderTests`、`DarkModeTests`、`LocalizationTests`、`MediaCompatibilityTests`、`ScriptEngineTests`、`SearchSuggestionTests`、`SettingsDecodingTests`、`ThemedContextMenuTests`、`URLResolverTests`、`UpdateCheckServiceTests`、`WebAuthnAndCBORTests`
   - AppKit ウィンドウや WebKit ストアなどの共有状態を触らないため `--parallel` で高速実行できます。
2. **Integration（結合テスト・直列実行）**
   - 対象スイート: `BackForwardSnapshotTests`、`BrowserDiagnosticsTests`、`BrowserStoreTests`、`ClipboardImagePasteTests`、`DownloadManagerTests`、`FaviconTests`、`ManagedWebTabTests`、`PowerAndBehaviorLogTests`、`RenderingPipelineTests`、`SecureClipboardTests`、`SidebarInteractionTests`、`MiniPlayerVisibilityTests`、`AdBlockRuleStoreTests`
   - `NSWindow` / `WKWebView` / クリップボード / `WKContentRuleListStore` 等を扱うため `--no-parallel` で直列実行します。
3. **Heavy / Scale（重量テスト・明示実行 / `main` CI）**
   - 対象スイート: `AdBlockBundledRulesTests`（同梱 15 万件ルールの規模・決定性・WebKit フルコンパイル）、`YouTubeLayoutAuditTests`（実 `WKWebView` レイアウト監査）
   - `ARCH_SKIP_SLOW_TESTS=1`（`--fast`）ではスキップされます。
4. **Live / 手動 QA（オプトイン専用）**
   - `ARCH_RUN_LIVE_YOUTUBE=1`: 実際の YouTube ページに対するレイアウト監査
   - `ARCH_VIDEO_QA=<mp4 path or https URL>`: 実ウィンドウ・Space 遷移を伴う動画全画面 QA

---

## 日常の開発フロー

参考所要時間（Apple M4、テストはビルド済み。他のビルドが同時に走る負荷の高い状態での実測）:

| コマンド | 対象 | 実測目安 |
| :--- | :--- | :--- |
| `./scripts/verify.sh --only <名前>` | 名前に当たるテストだけ | 差分ビルド + テスト時間（数十秒以内） |
| `./scripts/verify.sh --unit` | Pure（並列）+ Python | テスト部分 約 10 秒 |
| `./scripts/verify.sh`（`--fast`） | Pure + Integration + Python | テスト部分 約 30〜40 秒 |
| `./scripts/verify.sh --full` | Pure + Integration + Heavy + Python | テスト部分 約 50〜65 秒 |

### 直列グループのプロセス分割

直列グループは CPU より WebKit とタイマーの待ちが大半なので、`run_ci_tests.sh` がローカル（Command Line Tools 環境）では 4 つのプロセスに分けて、Pure と同時に実行します。各プロセスの中は直列のままです。

| 名前 | スイート |
| :--- | :--- |
| `color` | `PageColorFrame` / `DarkColor` / `LightColor` / `DarkModeRendering` |
| `tabs` | `FavoriteWarmup` / `ManagedWebTab` / `YouTubeLayoutAudit` |
| `adblock` | `AdBlockRuleStore` / `AdBlockBundledRules` |
| `rest` | 上記と Pure 以外のすべて（新しいスイートは自動的にここへ入る） |

- 出力は要約だけ表示します。失敗したプロセスは全文を表示し、全ログは `.build/test-logs/` に残ります。
- 1 件も実行されなかったプロセスは失敗扱いです。
- 不安定な失敗が分割のせいか切り分けるときは `ARCH_TEST_SHARDS=0 ./scripts/verify.sh` で従来の順次実行にします。
- CI（Xcode 環境）は分割せず、`swift test` で順に実行します。

### 時間がかかりやすいところ

- **新しい worktree の初回ビルド**が最も重く、数分かかります（依存の取得と、swift-testing・swift-syntax のビルドを含む）。2 回目以降の差分ビルドは 10 秒前後です。
- **複数の worktree で同時にビルド・テストする**と互いに CPU を取り合い、どれも遅くなります。
- SwiftUI の大きな `body` は型検査が急に遅くなります（1 か所で 20 秒を超えた例あり）。遅くなったら次で場所を調べ、関数に分けてください。

```bash
swift build -Xswiftc -Xfrontend -Xswiftc -warn-long-function-bodies=500
```

### 1. 実装中の高速ループ（Pure ユニットのみ）

ロジック変更のたびに数秒で確認できます。

```bash
./scripts/verify.sh --unit
```

特定のスイートやテストだけ回す場合（名前は正規表現。当たるテストが無ければ失敗します）:

```bash
./scripts/verify.sh --only AdBlockEngineTests
```

### 2. コミット前・PR 作成前（デフォルト: `fast`）

Pure（並列）+ Integration（直列）+ Python テストをまとめて実行します。

```bash
./scripts/verify.sh
```

### 3. `main` マージ前・AdBlock や WebKit まわりを変更したとき（`full`）

Heavy 層（同梱 15 万件 AdBlock ルール・WebKit フルコンパイル・YouTube レイアウト監査）も含めて全テストを通します。

```bash
./scripts/verify.sh --full
```

### 4. 実機ビルド・`/Applications/Arch.app` への差し替え

全テスト通過後に Release ビルドを作成し、`/Applications/Arch.app` を更新します。

```bash
./scripts/verify.sh --install
```

HEAD が最新の origin/main を含まない場合、インストールは中断します。古いブランチで上書きすると main の修正が巻き戻るためです（#186）。意図して入れる場合は `ARCH_ALLOW_STALE_INSTALL=1` を付けます。入っているアプリのビルド元は次で確認できます。

```bash
defaults read /Applications/Arch.app/Contents/Info ArchGitCommit
```

`dist/Arch.app` だけ作りたい場合は `--release` を使います（確認後は `rm -rf dist` で掃除してください）。

---

## 任意の補助設定

### GitHub Actions を PR ブランチから手動で回したい場合

クリーンな `macos-15` 環境での確認が欲しいときは、`workflow_dispatch` で任意ブランチを指定して実行できます。

```bash
gh workflow run ci.yml --ref <branch-name>
# 高速スイートのみ・Release bundle なしで試す場合
gh workflow run ci.yml --ref <branch-name> -f test_mode=fast -f build_release_bundle=false
```

### テストを追加するときのルール

- **共有状態（`NSWindow` / `WKWebView` / クリップボード / デフォルトの `WKContentRuleListStore` 等）を触らない純粋なテスト**
  - 既存の Pure スイートに追加するか、新規スイート名を `scripts/run_ci_tests.sh` の `pure_suites` に 1 行追加してください。
- **AppKit / WebKit / 共有状態を触るテスト**
  - `@Suite(..., .serialized)` を付けて追加してください。`scripts/run_ci_tests.sh` の変更は不要で、自動的に直列グループ（`rest`）で実行されます。
  - 直列グループは複数プロセスに分かれます。クリップボードやキーウィンドウのように Mac 全体で共有するものを触るスイートは、`rest` 以外に移さないでください。
- **同梱 15 万件の AdBlock リストや重い実コンパイルを伴うテスト**
  - `AdBlockBundledRulesTests` や `YouTubeLayoutAuditTests` など、`TestTiers.isHeavyEnabled` でガードされた Heavy スイートに追加してください。
- **カスタムフィルタやホワイトリスト等のロジック検証**
  - `AdBlockSettings(blockAds: false, blockTrackers: false, blockAnnoyances: false, ...)` を使い、同梱リストのロードを避けて Pure 層で高速に検証してください。
