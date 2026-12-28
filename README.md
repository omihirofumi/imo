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

初回のみ「システム設定 > プライバシーとセキュリティ > アクセシビリティ」で `~/Library/Input Methods/Imo.app` を有効にしてください（ターミナル向けの `CGEvent` 削除に必要です）。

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
- `a-z`, `0-9`, `.`, `,`, `?`, `!` と、バッファ非空時の `-`、および `n` 直後の `'` を内部バッファへ記録
- `Backspace` / `Ctrl + H`: バッファ末尾を 1 文字削除
- `Space`, `Enter`, `Tab`, `Esc`, 矢印キー, 大文字 `A-Z`, 修飾キー併用, クリック, フォーカス移動: バッファをリセット
- `Ctrl + J`: 直前バッファを変換して候補表示

### 変換中

- `Space` / `Ctrl + N` / `Down`: 次候補
- `Shift + Space` / `Ctrl + P` / `Up`: 前候補
- `1` - `9`: 表示中ページの該当番号の候補を確定
- `Enter` / `Ctrl + M` / `Ctrl + J`: 候補を確定
- `Esc` / `Ctrl + [`: キャンセルして元の半角ローマ字へ戻す
- `Backspace`: 未確定文字列を消去して通常状態へ戻る
- 印字可能 ASCII キー（`1` - `9` を除く）: 候補を確定しつつ、その文字を入力して次バッファへ記録

## アーキテクチャ

設計の詳細は [Architecture.md](Architecture.md) を参照してください。

## ライセンス

- このリポジトリのコード: [MIT License](LICENSE)
- 依存ライブラリ: [AzooKeyKanaKanjiConverter](https://github.com/azooKey/AzooKeyKanaKanjiConverter) (MIT)
- 変換モデル（別途ダウンロード）: [zenz-v3.1-small-gguf](https://huggingface.co/Miwa-Keita/zenz-v3.1-small-gguf) (CC-BY-SA-4.0)
