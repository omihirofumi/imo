# Imo

macOS 向けの後置変換型・モードレス日本語 IME です。普段は 100% 半角 ASCII をアプリへ素通しし、変換したいローマ字の直後で `Ctrl + J` を押したときだけ日本語へ変換します。

## 特徴

- 通常時はすべてのキーを無加工で素通し（Helix の Normal モード、シェル操作、US 配列記号に干渉しない）
- `activateServer` 時に `com.apple.keylayout.ABC` を指定し、Cornix LP（US 配列）の入力を固定
- クライアント別に置換方式を自動選択
  - Cocoa 系テキスト欄: `selectedRange()` と直前文字列の一致を検証し、`replacementRange` で直接置換
  - ターミナル（Rex, Ghostty, Terminal.app, iTerm2 等）: `eventSourceUserData` タグ付き `kVK_Delete` と `kVK_F20` センチネルを FIFO 送出し、PTY 削除完了後に `setMarkedText` を実行
- `AzooKeyKanaKanjiConverter` + `Zenzai`（`zenz-v3.1-small` Q5_K_M GGUF / Metal GPU）による 1 文まとめ打ち変換
- `libghostty`（Rex）の `keyTextAccumulator` 挙動に対応し、候補表示中の次キー打鍵で自動確定＋次文字入力を同時に保証

## キー操作

### 通常時

- すべてのキーを素通し
- `a-z`, `0-9`, およびバッファ非空時の `-`, `,`, `.`, `?`, `!`, `n` 直後の `'` を内部バッファに記録
- `Backspace` / `Ctrl + H`: バッファ末尾を 1 文字削除
- `Space`, `Enter`, `Tab`, `Esc`, 矢印キー, 大文字 `A-Z`（Helix の `A`/`I`/`O` 等のコマンドを変換対象に混ぜないため）, 修飾キー併用, マウスクリック, フォーカス移動: バッファをリセット
- `Ctrl + J`: 直前バッファを後置変換して候補表示

### 変換中（未確定表示）

- `Space` / `Ctrl + N` / `Down`: 次候補
- `Shift + Space` / `Ctrl + P` / `Up`: 前候補
- `Enter` / `Ctrl + M`: 現在の候補を確定
- `Esc` / `Ctrl + [`: 変換をキャンセルして元の半角ローマ字に戻す
- `Backspace`: 未確定文字列を消去して通常状態へ戻る
- 印字可能 ASCII キー: 現在の候補を自動確定しつつ、押された文字をそのまま入力＆次バッファへ記録

## セットアップ

```sh
make fetch-model
make test
make install
make e2e-verify
make doctor
```

ターミナル（Rex 等）での後置削除に `CGEvent` 送出を使うため、初回のみ「システム設定 > プライバシーとセキュリティ > アクセシビリティ」で `~/Library/Input Methods/Imo.app` を有効化してください。

アドホック署名では再ビルドのたびに `cdhash` が変わり、`install.sh` が古い権限を自動リセットするため再許可が必要になります。再ビルド後もアクセシビリティ権限を維持したい場合は、一度だけローカル自己署名証明書を作成してから `make install` を実行してください。

```sh
make setup-cert
make install
```

`hx-imed`（`org.nix-community.home.hx-imed`）が稼働していると `Ctrl + J` を先に横取りするため、併用時は停止してください。

```sh
launchctl bootout gui/$(id -u)/org.nix-community.home.hx-imed
```

## 参考

- [Apple Developer Documentation: InputMethodKit](https://developer.apple.com/documentation/inputmethodkit)
- [GitHub: azooKey/AzooKeyKanaKanjiConverter](https://github.com/azooKey/AzooKeyKanaKanjiConverter)
- [Hugging Face: Miwa-Keita/zenz-v3.1-small-gguf](https://huggingface.co/Miwa-Keita/zenz-v3.1-small-gguf)
- [GitHub: t10471/RomKana](https://github.com/t10471/RomKana)
- [GitHub: tadanagao/boiled-mozc](https://github.com/tadanagao/boiled-mozc)
