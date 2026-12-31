# Imo

macOS 向けの後置変換型・モードレス日本語 IME です。
普段は半角 ASCII をそのまま素通しし、変換したいローマ字の直後で `Ctrl + J` を押したときだけ日本語へ変換します。

## 動作要件

- macOS 14 以降（Apple Silicon 推奨 / Metal）
- Swift 6.1 以降（Xcode Command Line Tools）
- US 配列入力（`com.apple.keylayout.ABC`）

## セットアップ

```sh
make fetch-model
make install
```

初回のみ「システム設定 > プライバシーとセキュリティ > アクセシビリティ」で `/Library/Input Methods/Imo.app` を有効にしてください（ターミナル向けの `CGEvent` 削除およびカーソル直前文字列の `AXUIElement` 照合に必要です）。

`Imo.app` は `/Library/Input Methods/Imo.app` に配置します（macOS の `HIToolbox` は `/Library/Input Methods/` 配下の入力メソッドにだけ Secure Event Input 互換フラグ `TSMInputSourcePropertyIsSecure` を付与するため、パスワード欄で勝手に `ABC` へ切り替わるのを防げます）。`make install` はビルドと署名を通常ユーザーで実行し、`/Library/Input Methods/` への配置のみ `sudo` を使用します。

アドホック署名では再ビルドのたびに署名ハッシュが変わり、`install.sh` が古いアクセシビリティ権限をリセットします。再ビルド後も権限を維持したい場合は、ローカル自己署名証明書を一度だけ作成してからインストールしてください。

```sh
make setup-cert
make install
```

### その他のコマンド

```sh
make test
make e2e-verify
make doctor
```

## キー操作

### 通常時

- すべてのキーをそのまま素通し
- `a-z`, `A-Z`, `0-9`, `.`, `,`, `?`, `!` と、バッファ非空時の `-`、および小文字 `n` 直後の `'` を内部バッファへ記録
- `Backspace` / `Ctrl + H`: バッファ末尾を 1 文字削除（例: `aioeJ` -> `Backspace` -> `aioe` のまま変換可能）
- `Space`, `Enter`, `Tab`, `Esc`, 矢印キー, 修飾キー併用, クリック, フォーカス移動: バッファをリセット
- `Ctrl + J`: 直前バッファを変換して候補表示（パスワード欄など Secure Event Input 中は記録・変換を行わずそのまま素通し）

### 変換中

- `Space` / `Ctrl + N` / `Down`: 次候補（末尾候補の次で辞書登録モードへ移行）
- `Shift + Space` / `Ctrl + P` / `Up`: 前候補
- `1` - `9`: 表示中ページの該当番号の候補を確定（残りの文節がある場合は次文節へ進む）
- `Enter` / `Ctrl + M`: 全文を確定
- `Ctrl + J` / `F6`: 注目範囲をひらがなへ切替（既にひらがな選択中なら確定）
- `Ctrl + K` / `F7`: 注目範囲を全角カタカナへ切替
- `F8`: 注目範囲を半角カタカナへ切替
- `Ctrl + L` / `F9`: 注目範囲を全角英数へ切替（連続押下で `ａｂｃ` / `ＡＢＣ` / `Ａｂｃ` を巡回）
- `Ctrl + ;` / `Ctrl + '` / `F10`: 注目範囲を半角ローマ字へ切替（連続押下で `abc` / `ABC` / `Abc` を巡回）
- `Shift + ←` / `Ctrl + B`、`Shift + →` / `Ctrl + F`: 注目範囲の右端をかな 1 文字単位で伸縮
- `←` / `→`（および `Tab`）: 範囲調整後は前後の文節へ移動（未調整時は確定してカーソル移動）
- `Option + →` / `Option + ←`: 左端の英字を半角のまま切り離し／戻す（例: `mainburanchi` -> `mainブランチ`）
- `Ctrl + R`: 辞書登録モードへ移行
- `Esc` / `Ctrl + [` / `Ctrl + G`: キャンセルして元の半角ローマ字へ戻す（バッファも復元されるため、続けて修正・追加入力して再変換可能）
- `Backspace`: 未確定文字列を消去して通常状態へ戻る
- 印字可能 ASCII キー（`1` - `9` を除く）: 候補を確定しつつ、その文字を入力して次バッファへ記録

また、`sshki-`（`sshキー`）、`v2ni`（`v2に`）、`PRwo`（`PRを`）、`korehaPRdesu`（`これはPRです`）のように英字（大文字 `A-Z` や未変換の小文字略語）が混在する場合は、英字をそのまま保持したまま前後のかなを変換します。ターミナル上で Helix / Vim などのコマンドキー（例: `i` + `aieo`）がバッファ先頭に残った場合も、アクセシビリティ権限があれば `AXUIElement` で画面上のカーソル直前文字列と照合し、一致する末尾（`aieo`）だけを削除・変換します。

### 辞書登録モード（SKK 方式）

- 元アプリにフォーカスを保ったまま、未確定表示 `▼<よみ>【<単語>】` とカーソル直下の登録パネルで単語を入力
- 英大文字・空白・記号をそのまま入力でき、`Cmd + V` でクリップボードから貼り付け可能
- `Ctrl + J`: 入力末尾のローマ字を再帰変換（`Space` / `Shift + Space` / `Ctrl + N` / `Ctrl + P` / `Up` / `Down` / `1` - `9` / `Enter` / `Esc` で選択・確定・戻し）
- `Enter` / `Ctrl + M`: ユーザ辞書へ保存し、その場で確定挿入（未入力時は候補選択へ戻る）
- `Esc` / `Ctrl + [` / `Ctrl + G`: 登録を中止して候補選択へ戻る

## ユーザ辞書

`~/.config/imo/dictionary.tsv`（`$XDG_CONFIG_HOME` が絶対パスで設定されている場合は `$XDG_CONFIG_HOME/imo/dictionary.tsv`、`IMO_USER_DICTIONARY_PATH` が設定されている場合はそのパス）に UTF-8 TSV で単語を登録できます。変更は変換時に自動で再読み込みされます。

```tsv
# よみ<TAB>単語[<TAB>品詞]
いも	Imo
ぷるりく	Pull Request
あとおき	後置	一般名詞
ghq	~/ghq	記号
```

品詞を省略した場合は `固有名詞` になります。利用できる品詞は `固有名詞`, `一般名詞`, `人名`, `姓`, `名`, `組織`, `地名`, `記号`（および `noun`, `person`, `surname`, `given_name`, `org`, `place`, `symbol` などの別名）です。

### CLI での操作

```sh
ImoCtl dict path
ImoCtl dict add pururiku "Pull Request"
ImoCtl dict list
ImoCtl dict remove pururiku "Pull Request"
```

`--file <path>` を付けると任意の辞書ファイルを対象にできます。

### GUI での操作

入力メニューの `Imo` から「ユーザ辞書...」を選ぶと、一覧確認・追加・削除・再読み込みができるウィンドウが開きます。よみ欄にはローマ字（例: `pururiku`）またはかなを入力できます。

## アーキテクチャ

設計の詳細は [Architecture.md](Architecture.md) を参照してください。

## ライセンス

- このリポジトリのコード: [MIT License](LICENSE)
- 依存ライブラリ: [AzooKeyKanaKanjiConverter](https://github.com/azooKey/AzooKeyKanaKanjiConverter) (MIT)
- 変換モデル（別途ダウンロード）: [zenz-v3.1-small-gguf](https://huggingface.co/Miwa-Keita/zenz-v3.1-small-gguf) (CC-BY-SA-4.0)
