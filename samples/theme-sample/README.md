# 見本のテーマ（MOD）

SF Symbols だけで作った見本です。アプリの「設定 → テーマを読み込む」で読み込めます。
このフォルダの中身（`theme.json`）を zip にまとめて読み込みます（zip の一番上か、フォルダ1つの中に
`theme.json` があれば読めます）。CI のテストもこの見本を使います。

## theme.json の書き方

- `format`: 形式の版番号（今は 1）。アプリが読めない新しい版は読み込みません。
- `name`: 設定に出る名前。
- `icons`: 場所（id）ごとに、どう描くか。id の一覧と、テーマが無いときの SF Symbol は
  `FlowNote/Theme/Theme.swift` の `ThemeIcons.places` にあります。
- `colors`: 今は使いません（あとで色を足すための場所）。

アイコン1つの書き方（どれも省略できるものは省略してよい）:

| キー | 意味 |
|---|---|
| `file` | テーマの中の SVG ファイル（`.svg`、フォルダを上がる名前は不可） |
| `symbol` | `file` の代わりに SF Symbol の名前 |
| `render` | `fill`（1色で塗る：アプリが決めた色）／`original`（元の色のまま）。層の中では `accent`（いま選んでいる色）も |
| `layers` | 何枚かの層（下から順）。層ごとに `file` か `symbol` と `render` |
| `size` | `[幅, 高さ]`（ポイント） |
| `scale` / `offset` | 大きさの調整（中心から）／位置の調整 `[x, y]`（ポイント） |
| `color` | SF Symbol を `original` で描くときの色（`#RRGGBB`） |
| `pointSize` / `weight` | SF Symbol の大きさと太さ（`regular`、`semibold`、`bold` など） |

テーマに無い場所、読めない・描けないアイコンは SF Symbol になります（アプリは落ちません）。
テーマはデータだけで、プログラムは入れられません。
