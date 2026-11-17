# SelectTrans

選択したテキストをショートカットで翻訳できる、macOS向けのオープンソース・メニューバーアプリです。英語と日本語の相互翻訳に対応し、ネイティブSwiftUIで動作します。

SelectTransは独立したオープンソースプロジェクトであり、特定の商用翻訳サービスとは提携していません。

## 機能

- **ランチャーモード**: メニューバー常駐・Dock 非表示・Cmd+Tab 非表示（`.accessory`）
- **グローバルショートカット**: 既定 `Control + J`（設定でリバインド可）
- **どのアプリでも翻訳**: テキスト選択 → ショートカット → カーソル付近にポップアップ
- **方向自動判定**: 日本語を含めば JA→EN、それ以外は EN→JA（ローカル判定・APIコスト0）
- **翻訳 / 添削タブ**: ポップアップ上でモード切替
- **翻訳エンジン**: Gemini、ローカルQwen 1.5B MLX、Apple Foundation Modelsを設定から選択
- **ローカル履歴**: 翻訳を端末内の月別Markdownへ保存
- **画像翻訳**: 選択範囲をスクリーンショットして、macOS VisionによるオンデバイスOCRを実行
- **読み上げ**: macOSの音声合成で翻訳結果を再生

## ビルド & 起動

macOS 26とフル版Xcodeが必要です。Metal Toolchainが未導入の場合は、
`xcodebuild -downloadComponent MetalToolchain` で取得してください。
`.app` 作成にはPython 3.9以降も使用します。SwiftPMのリソース読み込み先を
署名可能な `Contents/Resources` に合わせて再コンパイルし、依存パッケージのリソースも同梱します。
`.app` 作成時に、SwiftPMが解決したMLXと同じソースからXcodeでMetalライブラリを生成・同梱します。
初回ビルドはMLXのコンパイルに時間がかかります。

```bash
swift run                 # 開発中（ターミナルにログ）
bash scripts/make-app.sh  # .app バンドル化（推奨：権限が安定）
open SelectTrans.app
```

リソース同梱の回帰テストは `python3 scripts/tests/test_app_resources.py` で実行できます。
テスト用の署名済みアプリを作成し、ビルドフォルダを隠してもリソースを読み込めることを確認します。

`swift run` でQwenを使う場合は、先に `.app` を作成してから同梱ライブラリを
`.build/debug/mlx.metallib` へコピーしてください。SwiftPM単独ではMetalシェーダーを生成できません。

### Qwen実モデルの検証

通常の `swift test` はモデル不要です。実モデルでロードと生成まで確認する場合は次を実行します。
モデルフォルダのパスは端末の配置に合わせて指定してください。

```bash
swift test
bash scripts/make-app.sh
cp SelectTrans.app/Contents/MacOS/mlx.metallib \
  .build/debug/SelectTransPackageTests.xctest/Contents/MacOS/mlx.metallib
SELECTTRANS_QWEN_INTEGRATION=1 \
SELECTTRANS_QWEN_MODEL_PATH="/absolute/path/to/Qwen-model" \
  swift test --skip-build --filter QwenMLXTranslationEngineTests.loadsTheDownloadedModelAndGeneratesText
```

メニューバーに「翻」が出れば起動成功。

> **旧名称 `NaniMini` からのアップグレード**: バンドルID(`com.ryo.nanimini`→`com.ryo.selecttrans`)が変わったため、TCCがアクセシビリティ権限を新規アプリとして扱います。`SelectTrans.app`で改めてアクセシビリティ権限を許可してください。`scripts/make-app.sh`が使う自己署名証明書名も`NaniMini Self-Signed`→`SelectTrans Self-Signed`に変わったため、未作成なら初回セットアップの手順で作成してください（既存の`NaniMini Self-Signed`証明書をそのまま使い続けたい場合は`SELECTTRANS_SIGN_IDENTITY="NaniMini Self-Signed"`を指定してビルドすれば新規作成は不要です）。翻訳履歴(`NaniMini/history`)・Qwenモデル(`NaniMini/Models`)は初回起動時に`SelectTrans/`配下へ自動移行されます。Gemini APIキー(Keychain)は`com.ryo.nanimini`保存分を初回読み取り時に自動移行します。

## 初回セットアップ

1. **アクセシビリティ権限**: System Settings → プライバシーとセキュリティ → アクセシビリティ で SelectTrans を許可（疑似 Cmd+C で選択テキスト取得に必要）
2. **Gemini API キー**: メニューバー「翻」→ 設定 → Gemini に貼り付け（https://aistudio.google.com/apikey ）
3. **Qwen（任意）**: 設定で保存先を選んでから「Qwenをダウンロード」を押すと、約869MBのMLXモデルを取得します。既定の保存先は `~/Library/Application Support/SelectTrans/Models/` です。取得時だけネットワークを使用し、翻訳時はローカル処理です。
4. **Apple Foundation Models（任意）**: macOS 26、対応Mac、Apple Intelligenceを有効にすると利用できます。

Geminiの翻訳・添削モデルは、設定画面を開くとAPIから一覧を自動取得します。
新しいモデルもアプリの更新なしで選べます。「モデル一覧を更新」で手動取得もできます。
テキスト生成向けのGeminiモデルを表示し、使用中のモデルは自動で変更しません。
取得失敗時は前回の一覧と現在の選択を保持します。APIキーを変更した場合は別の一覧として扱い、
一覧のキャッシュにはAPIキー自体を保存しません。

## 使い方

テキスト選択 → `Control + J` → ポップアップに訳。`翻訳`/`添削` 切替、`コピー`、`Esc` で閉じる。

### ログイン時の自動起動

メニューバー →「翻訳の設定…」→「一般」の「ログイン時に起動」でON/OFFを切り替えます。この項目は「保存」を押さず、その場でmacOSのログイン項目へ反映されます。初回起動時に自動でONにはしません。現在のmacOSの登録状態を表示し、システム設定から戻ったときや設定ウインドウを開き直したときに読み直します。

承認待ちと表示された場合は「ログイン項目の設定を開く」からSelectTransを許可してください。スイッチをOFFにすると承認待ちの登録も解除できます。登録・解除の失敗は設定画面に表示します。

ビルド済みの`SelectTrans.app`を継続して使う場所（例: `/Applications`）に置いてから設定してください。`swift run`による単体実行からは利用できません。ログイン時起動の実機確認は、ONでmacOSのログイン項目に登録されること、OFFで解除されることを確認し、それぞれログアウト・ログイン後の起動有無も確認します。

## データとプライバシー

SelectTransは翻訳処理のため、次のデータを扱います。

- **選択テキスト**: アクセシビリティ権限を使って疑似`Cmd+C`を送信し、macOSのクリップボードから読み取ります。Gemini選択時のみ翻訳・添削内容をGemini APIへ送信します。
- **スクリーンショット**: 画像翻訳を実行した場合だけ、一時PNGを作成します。OCRはmacOS Visionでオンデバイス処理し、一時ファイルは処理後に削除します。
- **Gemini APIキー**: macOS Keychainに保存します。ソースコードや平文設定ファイルには保存しません。
- **既存のNotion／保留履歴**: この変更は既存のNotionページや端末内の旧保留キューを変更・削除しません。必要な移行は別途、明示操作として扱います。
- **Qwenモデル**: 明示的にダウンロード操作をした場合だけHugging Faceの `mlx-community/Qwen2.5-1.5B-Instruct-4bit` から、固定リビジョンを指定して取得します。選択した保存先（既定は `~/Library/Application Support/SelectTrans/Models/`）に保存し、翻訳テキストはHugging Faceへ送信しません。
- **翻訳履歴**: `~/Library/Application Support/SelectTrans/history/YYYY-MM.md`に平文で保存します。所有者のみが読める権限を設定しますが、機密文を扱う場合は注意してください。
- **解析・テレメトリー**: SelectTrans独自のアクセス解析や利用状況送信は実装していません。

GeminiまたはQwenダウンロード時に送信するデータの取扱いは、それぞれのサービスの規約とプライバシーポリシーに従います。

## 設計メモ

| レイヤー | ファイル |
|---|---|
| 起動・常駐 | `main.swift` / `AppDelegate.swift` |
| ショートカット | `Shortcuts.swift` |
| テキスト取得 | `Core/TextGrabber.swift` |
| 方向判定 | `Core/LangDetector.swift` |
| LLM | `Translation/GeminiClient.swift` / `LocalTranslationEngines.swift` / `Translator.swift` |
| UI | `UI/PopupPanel.swift` / `PopupView.swift` / `SettingsView.swift` |
| 保存 | `Storage/KeychainStore.swift` / `MarkdownHistoryStore.swift` / `QwenModelDownloader.swift` |

## ライセンス

[MIT License](LICENSE)
