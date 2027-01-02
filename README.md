<div align="center">
  <img src="Resources/AppIcon.png" width="96" height="96" alt="Arch" />
  <h1>Arch</h1>
  <p>Swift・SwiftUI・AppKit・WebKit で構築された、軽量な macOS ネイティブ Arc 風ブラウザ</p>
  <p>
    <img src="https://img.shields.io/badge/macOS-15.0%2B-000000?logo=apple&logoColor=white" alt="macOS 15.0+" />
    <img src="https://img.shields.io/badge/Swift-6.0-F05138?logo=swift&logoColor=white" alt="Swift 6.0" />
    <img src="https://img.shields.io/badge/Engine-WebKit-006CFF?logo=safari&logoColor=white" alt="WebKit" />
    <img src="https://img.shields.io/badge/Package%20Manager-SwiftPM-F05138?logo=swift&logoColor=white" alt="SwiftPM" />
  </p>
  <p>
    <strong>日本語</strong> | <a href="README.en.md">English</a> | <a href="README.zh.md">中文</a>
  </p>
</div>

---

Arch は、Arc に着想を得た操作感と WebKit の軽量さ・省電力性を両立する macOS ネイティブブラウザです。拡張機能に頼ることなく、広告・トラッカーブロック、ページの配色調整（ダーク / ライト）、オンデバイス翻訳、Bitwarden 連携・パスキー対応などを標準で備えています。

## 主な機能

- **Arc 風 UI と縦型サイドバー**
  - スペースごとのグラデーションテーマに合わせたフレームレスウィンドウ
  - 折りたたみ可能な縦型サイドバー（`⌘S`）に、共有 Favorites グリッド、Pinned タブ・フォルダ（`⌘⇧F`）、Today タブ（一括クリア対応 `⌘⇧K`）を集約
  - 履歴（`⌘Y`）・スペース管理（`⌘⇧L`）・アクティビティログを備えた Library ドロワー
  - ドラッグ＆ドロップによるタブ・フォルダ整理と、音声再生状態を考慮したタブ休止による省電力設計
- **分割表示とタブの整理**
  - 2 つのタブを左右に並べる分割表示（`⌘E`）。幅はドラッグで調整、操作する側の切り替えは `⌘⇧E`
  - 休止したタブは、戻る / 進む履歴とスクロール位置ごと復元
  - 一定時間見ていないフローのタブを履歴のアーカイブへ自動で移動（既定 24 時間、設定で変更・オフ可）。タブやスペースの削除は「元に戻す」に対応
- **スペースごとのプロファイル分離**
  - 各スペースに独立した `WKWebsiteDataStore(forIdentifier:)` を割り当て、Cookie・ログインセッション・ストレージを完全に分離
- **コマンドバー（`⌘T` / `⌘L`）**
  - URL の直接入力、検索サジェスト、スペース横断でのタブ切り替え、`>` プレフィックスによる組み込みアクション実行に対応
- **組み込み広告・トラッカーブロッカー**
  - WebKit ネイティブの `WKContentRuleList` とコスメティックフィルタ（CSS 非表示）を併用し、軽量かつ高速に遮断
  - EasyList・EasyPrivacy・Fanboy Annoyances および日本向け補足リスト（`japan-ads` / `japan-trackers`）をビルド時変換して同梱（合計 111,396 件のネットワーク遮断ルール、40,933 件のグローバルコスメティックセレクタ、27,673 件のドメイン別セレクタ）
  - YouTube 向けルール、サイト単位の一時停止 / 再開（`⌘⇧B`）、uBlock / ABP 形式のカスタムフィルタ（`||domain.com^`、`##.selector`、`domain.com##.selector`）に対応
- **ページの配色（ダーク / ライト）**
  - ダークは明るい背景を暗く、暗い文字を明るく変え（元から暗い部分は暗いまま）、ライトは明るいまま白と文字の強さを和らげる（「ダイナミック」は色を 1 つずつ変換し、鮮やかな色と写真を保つ）。「自動」は macOS の外観に合わせて切り替え
  - 明るさ・コントラスト・セピア・グレースケール・方式（Dynamic / Filter）・カスタム CSS をリロードなしでリアルタイム反映
  - グローバル設定とサイト別の上書き設定、ショートカットによる即時切替（`⌘⇧D`）に対応
- **オンデバイス翻訳（`⌘⌥T`）**
  - Apple の `NaturalLanguage` / `Translation` フレームワークを利用し、ページ内容を端末内で翻訳
  - 日本語・英語・中国語（簡体字 / 繁体字）・韓国語・フランス語・ドイツ語・スペイン語・イタリア語・ポルトガル語の 10 言語をターゲットに指定可能。リロードなしで即座に原文へ復元
- **Bitwarden 連携とパスキー（WebAuthn）**
  - 公式 Bitwarden CLI（`bw`）と連携し、保管庫の検索・自動入力・TOTP 生成に対応
  - Keychain・Touch ID 連携と、自動消去・マスク属性付きセキュアクリップボード（`org.nspasteboard.ConcealedType` / `TransientType`）を採用
  - `SwiftCBOR` による正準 CBOR エンコーディングを用いたネイティブ WebAuthn / パスキー対応
- **ページ内検索・DRM ハンドオフ・詳細設定**
  - ページ内検索（`⌘F` / `⌘G` / `⌘⇧G`）、戻る/進むスナップショット、オーバーレイスクロールバー
  - Safari で開く DRM ハンドオフ（`⌘⇧O`）
  - 設定ウィンドウ（`⌘,`）の 7 カテゴリ（外観 / 翻訳 / 省電力 / ページの配色 / 広告ブロック / パスワード / 実験的機能）

## 動作環境

- **OS**: macOS 15.0 (Sequoia) 以降
- **開発ツール**: Swift 6 ツールチェーン（Xcode 16+ または Command Line Tools）
  - Command Line Tools のみの環境でも `Package.swift` が自動で `swift-testing` パッケージへフォールバックします
- **任意**:
  - [Bitwarden CLI](https://bitwarden.com/help/cli/)（`brew install bitwarden-cli`）— パスワード管理・パスキー連携を利用する場合
  - [uv](https://docs.astral.sh/uv/)（Python 3.11+）— メンテナンス / 診断スクリプトの実行・テストに利用

## ビルド・起動

### SwiftPM で直接起動

```bash
swift run
```

### アプリバンドル（`.app`）の作成とインストール

`dist/Arch.app` にリリースビルドをパッケージ化します。

```bash
./scripts/bundle_app.sh release
open dist/Arch.app
```

`/Applications/Arch.app` に直接インストールする場合は `--install` を付けます。

```bash
./scripts/bundle_app.sh release --install
```

コード署名に独自の証明書を使う場合は環境変数 `ARCH_CODESIGN_IDENTITY` を指定してください（未指定かつ `Arch Local Signing` がない場合は ad-hoc 署名されます）。

## テスト

日常の検証はローカル検証スクリプト（`./scripts/verify.sh`）を使用します。テストの 3 層構成や GitHub Actions（`main` push 限定）との役割分担は [docs/local-ci-guide.md](docs/local-ci-guide.md) を参照してください。

```bash
# 日常検証（Pure 並列 + Integration 直列 + Python テスト）
./scripts/verify.sh

# 作業中: 名前に当たるテストだけ
./scripts/verify.sh --only URLResolver

# Pure ユニットテストのみを高速実行
./scripts/verify.sh --unit

# 重いテスト（同梱 15 万件 AdBlock / YouTube レイアウト監査）も含む完全検証
./scripts/verify.sh --full
```

SwiftPM や pytest を直接実行する場合:

```bash
swift test
ARCH_SKIP_SLOW_TESTS=1 swift test
uv run pytest
```

## 画面文言の更新

翻訳表は [Sources/ArchCore/Resources](Sources/ArchCore/Resources) の各言語の `Localizable.strings` を直接編集します。生成コマンドは不要です。

- `L10n.tr("残り \(count) 件")` の日本語は Swift が原文です。英訳を付ける場合は `en.lproj` に `"残り %@ 件" = "%@ remaining";` を追加します。原文を変更したら既存の英訳のキーも更新します。英訳がない場合は日本語を表示します。
- 何度も使う文言や変更の多い文言には `L10n.string("menu.back")` のような固定キーを使い、`ja.lproj` と `en.lproj` の両方に登録します。
- 変更後は `./scripts/verify.sh --only LocalizationTests` で日英のキーと埋め込み値を確認します。

## ショートカット一覧

| ショートカット | 動作 |
| :--- | :--- |
| `⌘,` | 設定を開く |
| `⌘T` | コマンドバーを開く（新規タブ） |
| `⌘L` | コマンドバーを開く（現在の URL を編集） |
| `⌘D` | アクティブなタブをピン留め / 解除 |
| `⌘⇧F` | 新規フォルダを作成 |
| `⌘W` | Today タブを閉じる / Pinned タブを休止 |
| `⌘S` | 縦型サイドバーの表示 / 非表示 |
| `⌘Y` | Library: 履歴ドロワーの表示 / 非表示 |
| `⌘⇧L` | Library: スペースドロワーの表示 / 非表示 |
| `⌘F` / `⌘G` / `⌘⇧G` | ページ内検索 / 次を検索 / 前を検索 |
| `⌘R` | 再読み込み / 読み込み停止 |
| `⌘+`（`⌘=`）/ `⌘-` / `⌘0` | 拡大 / 縮小 / 標準サイズ |
| `⌘[` / `⌘]` | 戻る / 進む |
| `⌘E` / `⌘⇧E` | 分割表示を開く・閉じる / もう一方の面へ移動 |
| `⌘⌥↑` / `⌘⌥↓` | 前 / 次のタブ |
| `⌘⌥←` / `⌘⌥→` | 前 / 次のスペース |
| `⌘⇧N` | 新規スペースを作成 |
| `⌘⇧K` | Today タブをすべてクリア |
| `⌘⇧C` | 現在の URL をコピー |
| `⌘⇧O` | 現在のページを Safari で開く（DRM ハンドオフ） |
| `⌘⇧D` | ページの配色のクイック切替（オフ → 自動 → ライト → ダーク） |
| `⌘⇧B` | 現在のサイトで広告ブロックを切替 |
| `⌘⌥T` | 現在のページをオンデバイス翻訳 / 原文表示 |
| `⌘⇧T` | 閉じたタブを復元 |
| `⌘1`–`⌘9` | 現在のスペース内のタブを切替 |
| `⌃1`–`⌃9` | スペースを切替 |

## メンテナンススクリプト

### 広告ブロックフィルタリストの再変換

[easylist.to](https://easylist.to/) から取得した上流リストと `scripts/adblock/*.txt` を WebKit 向け JSON へ変換します。

```bash
python3 scripts/convert_adblock_lists.py \
  --source easylist=path/to/easylist.txt \
  --source easyprivacy=path/to/easyprivacy.txt \
  --source annoyances=path/to/fanboy-annoyance.txt \
  --source japan-ads=scripts/adblock/japan-ads.txt \
  --source japan-trackers=scripts/adblock/japan-trackers.txt \
  --out Sources/ArchCore/Resources/AdBlock
```

### スリープ時バッテリー消費の分析

`pmset -g log` と Arch の BehaviorLog（JSONL）を突合して省電力性能を確認できます。

```bash
uv run scripts/analyze_battery.py
```

## ディレクトリ構成

```text
arch/
├── Sources/
│   ├── Arch/              # エントリポイント・AppDelegate・メニュー/ショートカット
│   ├── ArchCore/
│   │   ├── Engine/        # WebKit・広告ブロック・ページの配色・翻訳・Bitwarden・WebAuthn
│   │   ├── Models/        # データモデル・URL 解決・拡張設定
│   │   ├── Resources/     # 変換済み AdBlock ルール JSON / レポート
│   │   ├── State/         # BrowserStore（状態管理・永続化・省電力・BehaviorLog）
│   │   └── Views/         # SwiftUI ビュー（サイドバー・コマンドバー・設定・ドロワー）
│   └── ArchObjCBridge/    # Objective-C ブリッジ
├── Tests/ArchCoreTests/   # ユニットテスト・WebKit 統合テスト
├── Resources/             # アプリアイコン (AppIcon.icns / AppIcon.png)
├── scripts/               # バンドル作成・AdBlock 変換・バッテリー分析スクリプト
└── Package.swift          # SwiftPM 定義
```
