# Architecture

## 基本方針

普段のキー入力はアプリへそのまま素通しし、`Ctrl + J` が押されたときだけ直前のローマ字バッファを後置変換する。モード切替を持たないことで、シェル操作やモーダルエディタのキー操作と衝突させない。

## モジュール構成

| ターゲット | 役割 |
| --- | --- |
| `ImoCore` | `InputSessionEngine`, `RomajiBuffer`, `ClientStrategy`, `KanaKanjiConversionProvider`, `UserDictionaryStore` を持つ純粋ロジック層（IMK 非依存でテスト可能） |
| `Imo` | InputMethodKit 本体。`ImoInputController`, `ImoEventMapper`, `TerminalEventPoster`, `TerminalAccessibilityReader`, `CandidatePanel`, `UserDictionaryWindowController` を提供 |
| `ImoCtl` | 登録・辞書管理・診断・E2E 検証 CLI（`generate-icon`, `register`, `dict`, `doctor`, `e2e-verify`） |

## 状態機械

`InputSessionEngine` は 5 つの状態で動作する。

- `.passthrough`: 全キーを `handled: false` でアプリへ素通しし、対象 ASCII 文字（`a-z`, `A-Z`, `0-9` 等）だけ `RomajiBuffer` に記録する。`activateServer` 時は `com.apple.keylayout.ABC` を指定して US 配列入力を固定する。`IsSecureEventInputEnabled()` が `true` の間は（ライフサイクルイベントと合成センチネルを除き）バッファを記録・保持せず即座に `handled: false` で素通しし、進行中の変換状態も破棄する。
- `.resolvingTerminalPrecedingText`: ターミナルでの `Ctrl + J` 直後にプレースホルダー（`\u{200B}`）だけを設定して即座に `handle(_:client:)` から `true` を返し、クライアントの `IMKInputSession` 同期 XPC 待ちを解放した状態で、バックグラウンドキュー上の `AXUIElement` 応答を待つ状態。待機中の打鍵はキューに退避し、取得結果（末尾の `\u{200B}` を除去済み）でバッファを切り詰めてから `.deletingTerminalRomaji` へ遷移する。
- `.deletingTerminalRomaji`: `N + 1` 個の合成削除と `kVK_F20` センチネルの完了を待つ状態。先頭 1 個目の削除でプレースホルダーを消去し、残り `N` 個を PTY へ通す。余分な打鍵はキューに退避し、センチネル受信後に未確定表示を出してから順再生する。250ms タイムアウト時は、プレースホルダー消去と `N` 個の削除がすべて終わっていれば未確定表示へ進み、未完了なら（必要ならプレースホルダーも消去して）`.passthrough` へ安全に復帰する。
- `.composing`: 候補選択中。`literalPrefix` / `lockedClauses` / `activeSpan` / `remainingKana` の 4 区間で保持し、追加の合成 Backspace なしで範囲伸縮（`Shift + ←/→` / `Ctrl + B/F`）、文節移動（`←/→`）、左端英字の切り離し（`Option + ←/→`）、macOS 標準順の文字種切替（`Ctrl + J` / `K` / `L` / `;` / `'`、`F6`–`F10`）を行う。複数セグメント時は `activeSpan` を太下線（`NSUnderlineStyle.thick`）、他を細下線として描画し、アンカー位置を注目文節へ追従させる。末尾候補の次へ進むか `Ctrl + R` を押すと `.registering` へ移る。
- `.registering`: SKK 方式のインライン辞書登録中。クライアントのフォーカスを奪わない非アクティブ `CandidatePanel` と `▼<よみ>【<単語>】` の未確定表示で入力を受け、英大文字・空白・記号・`Cmd + V` ペースト・末尾ローマ字に対する再帰的な `Ctrl + J` かな漢字変換を処理する。`Enter` / `Ctrl + M` で `UserDictionaryStore` へ保存して即座に確定挿入し、`Esc` / `Ctrl + [` / `Ctrl + G` または空入力での `Enter` で元の `.composing` へ戻る。

## クライアント別の置換戦略

`ClientStrategy.decide` が対象アプリに応じて置換方式を選ぶ。

### Cocoa テキスト欄（`nativeReplacement`）

`selectedRange()` と直前文字列を照合し、一致した末尾ローマ字の範囲だけを `setMarkedText(..., replacementRange:)` で直接置換する。一致しない場合は誤消去を防ぐため変換を中止する。

### ターミナル（`terminalBackspace`）

既知のターミナル（Ghostty, Terminal.app, iTerm2, kitty, Alacritty, WezTerm, Hyper, Warp, Rex）および `selectedRange()` を取得できないアプリでは、PTY の入出力順序を保つために以下を行う。

1. `Ctrl + J` 受信と同時に `\u{200B}` のプレースホルダーを `setMarkedText` で設定し、Ghostty / Rex に未確定入力中と認識させて `0x0A` の PTY 送信を防ぎつつ、即座に `handle(_:client:)` から `true` を返す（下線スタイルは付けない）。アクセシビリティ未許可時は空文字列の `setMarkedText` で同じく `0x0A` を抑止しつつ権限を要求する。
2. クライアントのメインスレッドが `IMKInputSession` の同期 XPC 待ちから抜けた直後の `DispatchQueue.main.async` + バックグラウンドキューで、`TerminalAccessibilityReader` が `kAXSelectedTextRangeAttribute`（未選択時のキャレット位置）または `attributes(forCharacterIndex:lineHeightRectangle:)` 優先の座標 + `kAXRangeForPositionParameterizedAttribute` を用いてカーソル直前のターミナル文字列を取得する（タイムアウト 40ms、`kAXErrorCannotComplete` 時は 2ms 待って 1 回再試行）。末尾の `\u{200B}` を除いた画面文字列と一致する最長のバッファ末尾だけを削除対象・変換対象に切り詰め、Helix / Vim などで画面に描かれなかったコマンドキー（例: `i` + `aiue` -> `aiue`）を除外する。取得できない場合や一致しない場合はバッファ全体にフォールバックし、ターミナルでは `.abortStaleBuffer` を返さない。
3. 送信するローマ字文字数 + 1 個の `kVK_Delete`（51）と末尾の `kVK_F20`（90）センチネルを、`.cgSessionEventTap` 経由で FIFO 送出する。
4. 合成イベントは単一の `CGEventSource(stateID: .privateState)` を再利用して `flags = []` で生成し、物理 `Control` キーの混入と `SLSEventSourceCreate` 共有メモリページのリークを防ぐ。
5. macOS の `IMKClient_Modern` は XPC 境界で `CGEventField.eventSourceUserData` を落とすため、センチネルは `keyCode == 90` で先に検出し、`.deletingTerminalRomaji` 中の先頭 1 個目の削除で `\u{200B}` を消去（`handled: true`）し、続く `N` 個の通常 `.backspace` を PTY への合成削除として通す。
6. センチネル受信後に `setMarkedText` と候補表示を行い、待機中に溜まったキーを再生する。プレースホルダー消去前の `.setMarkedText(text: "")` でタイムアウトを解除せず、`.resolvingTerminalPrecedingText` / `.deletingTerminalRomaji` から離脱するときだけ解除する。

## `libghostty` の自動確定対応

変換中に印字可能 ASCII キー（`0x21...0x7E`）が押された場合、`handled: true` を返しつつ「確定文字列」と「押された 1 文字」を 2 回の `insertText` で送る。`handled: false` を返すと `libghostty` の `keyTextAccumulator` が後続キーを落とすことがあるため、この 2 段階 `insertText` で自動確定と次文字入力を同時に保証する。

## 変換パイプライン

`KanaKanjiConversionProvider` が `AzooKeyKanaKanjiConverter`（同梱辞書）と `Zenzai`（`zenz-v3.1-small.gguf` / Metal GPU）で一括変換する。モデルファイルは `~/Library/Application Support/Imo/Models/` に別ダウンロードし、未配置または検証失敗時は辞書のみの変換へフォールバックする。

`makeComposingText(fromRomaji:)` は大文字 ASCII（`A-Z`）を `.direct` 要素として保持し、`.roman2kana` から `.direct` へ切り替わる直前に `.compositionSeparator` を挿入して直前の単独 `n` を `ん` に確定させる（例: `nihonPR` -> `にほんPR`、`nihon.` -> `にほん。`）。また `inputBoundaryToRomajiIndex` を同時に構築し、文節伸縮時の `romajiSubstringsForKanaRanges` が挿入済みセパレータでずれないようにしている。英字を含む混在語（`PRwo`, `korehaPRdesu`, `sshki-`, `v2ni` など）は英字トークンとかな区間に分割し、前段の確定候補を `leftContext` に引き継いで変換する。

## 配置パスと Secure Event Input

macOS `HIToolbox` の `islGetInputSourceIsSecureCandidate` は `/Library/Input Methods/` 配下の入力メソッドにのみ `TSMInputSourcePropertyIsSecure = 1` を設定する。`~/Library/Input Methods/Imo.app` に配置するとパスワード欄の `EnableSecureEventInput()` で `com.apple.keylayout.ABC` へ強制切替されてしまうため、正規配置先は `/Library/Input Methods/Imo.app` とし、`ImoCtl doctor` / `register` で `TISCreateSecureKeyboardInputSourceList()` に含まれていることを検証する。

`UserDictionaryStore` が `~/.config/imo/dictionary.tsv`（または `$XDG_CONFIG_HOME/imo/dictionary.tsv` / `IMO_USER_DICTIONARY_PATH`）を読み書きし、ファイル指紋（`dev` / `ino` / `mtime` / `size`）の変化を検知すると `KanaKanjiConversionProvider` が一時ディレクトリのリビジョンを切り替えて `"user"` LOUDS 辞書を再構築・再読み込みする。これにより、`dynamicUserDictionary` だけでは枝刈りされる長い未登録語でも文節分割と Zenzai の辞書プロンプトに参加できる。`UserDictionaryWindowController` は `IMKInputController.menu()` の「ユーザ辞書...」から開く。

## 候補パネルとライフサイクル

- `recognizedEvents(_:)` は `.keyDown` のみを返し、クリック時の同期的な `commitComposition:` を IMK 側に任せる。
- `cancelComposition()` は `super` を呼ばずに内部状態だけ破棄し、クライアントが破棄したテキストへの再挿入を防ぐ。`hidePalettes()` と非変換時の `activateServer` でも候補パネルを確実に閉じる。
- 候補位置は長さ 0 の `firstRect(forCharacterRange:actualRange:)` を優先し（Ghostty で `range.length > 0` が QuickLook 選択経路へ入るのを避けるため）、`.zero` の場合だけ `attributes(forCharacterIndex:lineHeightRectangle:)` へフォールバックする。無効座標や `.zero` のときは `NSEvent.mouseLocation` の属する画面を基準にし、幅 0 のキャレット矩形でも正しい画面を選ぶよう最低 `1x1` で判定し、反転後は `visibleFrame.minY` 以上にクランプする。
