# MyComputerAgent (mca)

<p align="center">
  <a href="README.md"><b>English</b></a> •
  <a href="README.ja.md"><b>日本語</b></a> •
  <a href="README.ko.md"><b>한국어</b></a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-26.0%2B-black?logo=apple" alt="macOS" />
  <img src="https://img.shields.io/badge/Swift-6.2-F05138?logo=swift&logoColor=white" alt="Swift" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="License: MIT" /></a>
  <a href="SECURITY.md"><img src="https://img.shields.io/badge/Security-Zero--Trust%20Privacy-success" alt="Zero-Trust Privacy" /></a>
  <a href="https://github.com/buddypia/my-computer-agent/actions/workflows/ci.yml"><img src="https://github.com/buddypia/my-computer-agent/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
</p>

> **公式サポート言語**: 本アプリケーションは、UI表示・音声認識エンジン・AI推論回答のすべてのレイヤーにおいて、英語（English）・日本語・韓国語（한국어）を公式にネイティブサポートしています。
>
> この README は概要です。詳しい使い方は[日本語マニュアル](docs/manual/MANUAL.ja.md)、設計や CLI など最新の全内容は[英語版 README](README.md) を参照してください。

やってほしいことを Mac に話すと、その通りに操作します。MyComputerAgent は、あなたが見ている画面を見て、「これ」「ここ」が何を指すかを理解し、開いているアプリのマウスとキーボードを代わりに動かします。会議では一緒に聞いて、質問されたときの返答の案を出し、専門用語を説明し、議事メモを残します。

他アプリケーションのアクセシビリティツリー（AXUIElement）の読み取り、CoreAudioプロセスタップによるシステム音声出力の取得、ハードウェアエコーキャンセレーション（AEC）、キーボードのフォーカスを奪わずフルスクリーンアプリの前面に出るパネルといった、ブラウザやElectronでは実現できない機能を使うため、ネイティブSwiftで作られています。

---

## 主な機能

| | |
|---|---|
| **代わりに操作する** | ⌃⌥V を押して「15時で大丈夫と返信して」「これを金曜に移して」「このエラーはどういう意味？」のように話します。⌥Space なら文字で頼めます。どのアプリでも使え、途中で言い直すことも、いつでも止めることもできます。送信・削除・インストール・許可・コマンド実行の前には確認し、支払いは必ずボタンで確認します。 |
| **会議を助ける** | ⌃⌥M を押すと、マイクからあなたの声を、Mac で再生される音から相手の声を聞き取ります。質問されると返答の案を出し、専門用語を調べ、終わると決定事項とやることをまとめます。通話にボットは参加しません。 |
| **見る (Sees)** | OSイベント（フォーカス変更、ウィンドウタイトル変更、入力休止）をトリガーに、アクティブウィンドウのアクセシビリティツリーを読み取ります。Canvas描画型アプリではオンデバイスのVision OCRに自動フォールバック。高負荷なフレームレート監視（定期ポーリング）は一切行いません。 |
| **ほかのツールから動かす (Acts)** | CoreGraphicsイベント合成とアクセシビリティAPI（AXUIElement）を連携させたネイティブGUI操作（クリック、テキスト入力、キー押下、AppleScript実行）。画面のどれを操作するかは Gemini Decision 2（TypeSafe のキーだけなら Jev、どちらもなければローカルの意味一致）が決めます。内蔵Copilot、CLI（`mca act`）、外部MCPエージェントから安全に実行できます。 |
| **聴く (Hears)** | ハードウェアAEC付きマイク入力と、仮想オーディオドライバを介さないCoreAudioプロセスタップによるシステム音声出力を独立してキャプチャ。「あなた」と「相手」の2チャンネルを明確に分離して扱います。**起動時は何もキャプチャしません。**話しかけて操作している間と、会議を聞いている間だけマイクが開き、終わると閉じます。常時キャプチャは ✨ ▸ 設定 ▸ 一般 ▸ オーディオ から切り替え可能です。 |
| **書き起こす (Transcribes)** | 「話しかけて操作」と会議アシスタントは、常に Mac の中で音声を文字にします。音声入力と常時キャプチャは2つのエンジンに対応：完全なローカルプライバシーを保証するAppleオンデバイス `SpeechAnalyzer`、または高度な文脈理解と同音異義語の補正・不要なフィラー除去を行う **Gemini Helium 音声バッチ認識**。Appleエンジン使用時は音声データが端末外へ送信されることはありません。 |
| **話す (Talks)** | ✨ ▸ **その他の機能** にある、もう2つの音声機能。マイクボタンは**ディクテーション（音声入力）**：Mac上で文字起こしされ、テキスト入力と同じチャットモデルに送信されます。隣の波形ボタンは**Live会話**：1つのソケット上でGeminiが音声を直接聞き取り、音声で回答。最新情報が必要な場合は自動でWeb検索も実行します。いずれのモードでも、認識された発話内容は作業中ディスプレイの下部に大きな字幕としてリアルタイム描画されます。 |
| **覚える (Remembers)** | SQLite + FTS5 全文検索、およびオンデバイスのクエリ拡張機能を搭載。完全一致だけでなく文脈の意味による検索が可能です。 |
| **助言する (Advises)** | オンデバイスモデルがすべてのスキャンを一次判定（トリアージ）し、原則として沈黙を保ちます。ゲートを通過した重要なイベントのみがクラウドモデルに送られます。チャットで「**画面を見守る (Watch my screen)**」を有効にすると、タイマー周期で画面そのものの画像も分析し、誤り・エラー・リスク・効率的な手順を発見した時のみ発言します（既定はオフ、アプリ起動時も必ずオフで始まります）。 |
| **見せる (Shows)** | ✨ メニューから開くチャットウィンドウ。回答と自発的な助言が単一スレッドに整理されます。メニューバーのポップオーバーに加え、フルスクリーンアプリの前面にも常時表示でき、エディタからフォーカスを奪わず、クリックスルーも可能なフローティング `NSPanel` オーバーレイも利用できます。 |
| **共有する (Shares)** | 記録されたコンテキストおよびGUI操作ツール群（`computer`, `click_element`, `run_applescript`, `inspect_ui_elements`, `typesafe_act`）を、MCP（Model Context Protocol）サーバーとして外部エージェント（Claude Code、Codex等）に標準入出力経由で提供します。Macやブラウザを操作するツールは、`config.json` に `"mcpAllowDangerousTools": true` を設定するか、画面とマウス・キーボードだけを許可する `mca mcp --computer-use` で起動しない限り MCP 経由では拒否されます。`computer` はスクリーンショットを返せるので、Cursor の Computer Use のように、クライアントが見て・操作して・確かめられます。 |

---

## 動作要件

- macOS 26 以降、Apple Silicon 搭載 Mac
- Xcode 26.6+ / Swift 6.2+
- 課金を有効にした [Gemini の API キー](https://aistudio.google.com/api-keys)。「話しかけて操作」、会議アシスタント、チャット、リアルタイム会話に使います。Google の無料枠では、送った内容を人が読んだり、Google の製品の改善に使ったりすることがあるため、人に見せられない画面には向きません。Gemini のキーがなければ、「話しかけて操作」と会議アシスタントは OpenAI のキーで動きます。Anthropic のキーでも動きますが、できることは減ります。
- （任意）そのほかの機能に Gemini、Anthropic、または TypeSafe AI の API キー。キーが未設定でも記録・検索およびローカルGUI判定は動作します。
- （任意）GUI 判定（System One）に Cloudflare Workers AI の Clef を使う場合は `cf auth login` 済みであること。`MCA_SYSTEM_ONE=clef` を指定したときだけ使います（詳細は下記）。

## ビルド手順

```bash
./Scripts/bundle.sh
open build/MyComputerAgent.app
```

アプリケーションバンドルの作成（bundle.sh）は必須です。macOS は署名済みバンドル識別子に対して権限を付与し、`Info.plist` から許可ダイアログの文面を読み込みます。未署名のバイナリでは `AudioHardwareCreateProcessTap` が**ダイアログを表示することなく即座に失敗**し、アプリのバグのように見えてしまいます。

配布用ビルドの場合は、Developer ID 署名を指定します：`./Scripts/bundle.sh "Developer ID Application: …"`。

## 初回セットアップ

アプリを起動後、✨ メニューバーアイコン ▸ **Settings…（設定…）** からセットアップを行います。以下の2つの設定は必ず起動中のアプリ内から行う必要があり、ターミナル経由では正常に動作しません：

1. **アクセス権限** — アクセシビリティ、画面収録、マイク、音声キャプチャ。
   macOS は権限許可ダイアログを要求したプロセスに権限を紐付けます。ターミナルから `mca doctor` などを実行して許可すると、権限が Terminal.app に付与されてしまい、アプリ本体には権限が付かない状態になります。また、macOS がダイアログを出すのはアプリ識別子あたり1回のみです。以降は「システム設定 ▸ プライバシーとセキュリティ」から設定する必要があり、アプリの権限タブから該当設定画面へのディープリンクが用意され、トグル変更もリアルタイムに反映されます。
2. **モデルとAPIキー** — GeminiのAPIキーを貼り付けます。キーは後述の通り暗号化されて保存され、アプリ自身がキーチェーン項目を所有するため、「アクセスを許可しますか？」ダイアログなしで読み戻せます。キーの追加は即座に有効化され、再起動は不要です。

設定が済んだら ⌃⌥V を押し、画面に映っているものについて聞いてみてください。初回は、話す言語の音声認識モデルを macOS がダウンロードすることがあります（画面上部のバーに表示されます）。

`mca auth set gemini` コマンドも利用可能ですが、その場合キーチェーン項目はCLIバイナリに属することになり、アプリ初回読み込み時にmacOSの許可ダイアログが挟まれます（バックグラウンド動作のエージェントからは見落としやすく、キー未設定と見分けがつきにくくなります）。

### GUI 判定のモデル（System One）

画面操作の次の一手と、依頼を操作として扱うかの判定は、次の順で選ばれます。

1. `MCA_SYSTEM_ONE` を指定していればそのモデル
2. Gemini のキーがあれば Gemini Decision 2（`gemini-decision-2`）
3. TypeSafe AI のキーだけがあれば TypeSafe Jev
4. どちらもなければ、ローカルの決定論的な判定

ローカルの EmbeddingGemma サーバーを `MCA_EMBEDDING_GEMMA_URL` で指定しているときは、2 より先にそれを使います。両方のキーがあるときに Jev を使い続けるには `MCA_SYSTEM_ONE=typesafe` を指定します。

Cloudflare Workers AI の Clef（`@cf/cloudflare/clef`）は、`cf auth login` 済みでも自動では選ばれません。
使うときは `MCA_SYSTEM_ONE=clef`（軽量版は `clef-flash`）を指定してください。

Clef の token は `cf auth whoami` や `cf` プロファイルから取り、メモリにだけ保持します（リポジトリやキーチェーンには書きません）。
`CLOUDFLARE_API_TOKEN` と `CLOUDFLARE_ACCOUNT_ID` があればそちらを優先します。
Gemini と Clef は、テキストだけでは確信が足りないとき（AX の候補が取れない、確信度が閾値未満）に限り、
長辺 768px に縮めたスクリーンショットを添えてもう一度判定します。これには画面収録の権限が必要です。

**送信されるデータ**：チャットへの依頼（書いた文、口述した文、見守りの目的とそのとき読み取ったウインドウの文字。操作の依頼かどうかの判定）と、操作の各手順での依頼文・前面のアプリ名・画面の AX 候補（ラベル・値・座標）が、選ばれたモデルの提供元（Gemini なら Google、Jev なら TypeSafe、Clef なら Cloudflare）に送られます。
Gemini と Clef では、再判定のときに選択中のウィンドウまたはディスプレイのスクリーンショット（長辺 768px）も送られます。Google の無料枠では、送った内容が製品の改善に使われることがあります。
cf の認証に失敗すると、5 分間はローカル判定で動き、その後もう一度試します。

| 環境変数 | 意味 |
|---|---|
| `MCA_SYSTEM_ONE` | `gemini` / `typesafe` / `clef` / `clef-flash` / `local` / `offline` で固定する（未指定・それ以外の値は Gemini キー → TypeSafe キー → ローカル判定） |

## セキュリティとプライバシー保護 (Security & Privacy)

MyComputerAgent は、徹底した**ゼロトラスト・ローカルファースト（Zero-Trust, Local-First）**アーキテクチャに基づいて設計されています。詳細なセキュリティポリシーおよび脆弱性報告窓口については [SECURITY.md](SECURITY.md) をご覧ください。

- **ハードウェア暗号化による安全な秘密情報保護**: 設定画面で登録された API キーは、Apple Silicon の **Secure Enclave（SEP）** 内で生成された P-256 キーに **HPKE（RFC 9180, `P256_SHA256_AES_GCM_256`）** で暗号化（シール）されます。平文のキーがディスクや平文キーチェーンに保存されることはありません。
- **パスワード管理アプリの事前完全除外**: 1Password、Bitwarden、Keychain Access、LastPass、KeePassXC などのパスワード管理ウィンドウは、キャプチャおよびアクセシビリティ検査の対象から完全に事前除外され、メモリやディスクに一切残りません。
- **保護フィールドの保護**: `AXSecureTextField`（パスワード入力欄や秘密文字列）の内容は絶対に読み取りません。
- **インフライト個人情報・秘密情報マスキング**: モデルへ送信されるすべての UI 要素テキストは正規表現サニタイザーを通過し、API キー、トークン、クレジットカード番号などが自動的にマスキングされます。
- **自己監視・自己キャプチャの防止**: 自プロセスの PID およびウィンドウ（HUD、チャットウィンドウ）は `sharingType = .none` に設定されており、画面操作や OCR による自身の再帰的監視・誤推論ループを防止します。
- **起動時はマイクオフ**: 「常にマイクで聞き取る」をオンにしていない限り、起動時にマイクは開きません。話しかけて操作している間（⌃⌥V）、会議を聞いている間（⌃⌥M）、音声セッションの間だけ開き、終わると閉じます。
- **「話しかけて操作」で外へ送るもの**: 使用中のディスプレイ（作業が別のディスプレイに及べばそのディスプレイ）の画像、前面のアプリ名とウィンドウ名、ポインターの下の要素、選択中の文字、操作した入力欄の中身の末尾、依頼の文章を Google（Gemini のキーがなければ OpenAI か Anthropic）へ送ります。Google の無料枠では、送った内容が製品の改善に使われることがあります。**画像は、画面上部のバーを開いた時点と、話し始めた時点で送ります。** 会議では書き起こしの文字と、画面の話が出たときの画像 1 枚を送ります。声そのものは、どちらでも Mac の外に出ません。
- **会議の書き起こしは、先に相手に伝えてください**: 同意が必要な国や会社があります。パネルから通知文をコピーできます。
- **標準入出力（stdio）完結の MCP サーバー**: 外部エージェント連携（Claude Code、Codex 等）用 MCP サーバーはローカルの標準入出力でのみ動作し、ネットワークポートを外部に開放しません。

---

## ドキュメント

- [ユーザーマニュアル](docs/manual/MANUAL.ja.md)（[English](docs/manual/MANUAL.md) • [한국어](docs/manual/MANUAL.ko.md)）
- [コントリビューションガイドライン](CONTRIBUTING.ja.md)（[English](CONTRIBUTING.md) • [한국어](CONTRIBUTING.ko.md)）
- [セキュリティポリシー](SECURITY.ja.md)（[English](SECURITY.md) • [한국어](SECURITY.ko.md)）
- [行動規範](CODE_OF_CONDUCT.ja.md)（[English](CODE_OF_CONDUCT.md) • [한국어](CODE_OF_CONDUCT.ko.md)）

---

## ライセンス (License)

- **プロジェクトライセンス**: 本プロジェクトは **MIT License** のもとで公開されています。詳細は [LICENSE](LICENSE) ファイルをご確認ください。
- **サードパーティ著作権表示**: 使用しているオープンソースライブラリ（`swift-sdk`、`eventsource`、Apple Swift パッケージ群）のライセンスと著作権表示は [NOTICES.md](NOTICES.md) をご覧ください。`Scripts/bundle.sh` は `LICENSE` と `NOTICES.md` を `MyComputerAgent.app/Contents/Resources/` にコピーします。
- **セキュリティポリシー**: 脆弱性報告手順およびセキュリティ設計の詳細は [SECURITY.ja.md](SECURITY.ja.md) をご確認ください。

Copyright (c) 2026 buddypia / MyComputerAgent Contributors.
