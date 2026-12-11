# FlowNote の決まりごと

iPad の手書きノートアプリ（Swift / UIKit、XcodeGen）。このリポジトリは公開なので、入れてよいものに気をつける。

## リポジトリに入れないもの
- Goodnotes の画面をもとに作ったアイコンや画像、その形の数値（なぞった座標など）や、それを作るスクリプト。
- Goodnotes のスクリーンショット、持ち主の講義資料（.goodnotes・PDF）や手書きのノート。
  コミットにも履歴にも、CI のテストデータにも使わない。中身を調べるときは、リポジトリの外にあるファイルを手元で読むだけにする。
  CI のテストデータは、コードで作ったもの（例: `GoodnotesTestFile`）だけを使う。
- App Store Connect の API キー（.p8）や署名に関わる値。GitHub の環境 `testflight` のシークレットにだけ入れ、コードやログに出さない。

## アイコン
- アプリに入っているのは SF Symbols だけ。持ち主の見た目は、テーマ（MOD）の zip を「設定 → テーマを読み込む」で読み込んで使う。
- アイコンはリポジトリの外のフォルダ `C:\Users\tappo\FlowNote-icons\` で作る。変えたら、そこの `build_theme.py` でテーマの zip を作り直して読み込む。
- theme.json の書き方は `samples/theme-sample/README.md`。リポジトリに入れてよい見本は、SF Symbols だけで作ったもの。

## CI
- いつも走るのはビルドとテスト（単体・UI）だけ。スクリーンショットや計測は、PR の説明に `CI: search fade` のような行を書いたものだけ走る（名前の一覧は `.github/workflows/build.yml` の「Which checks」の上）。
- 変えた機能に関わるものだけを選ぶ。全部（`CI: all`）は、描画・保存・ファイル形式など広く効く変更のときか、頼まれたときだけ。ほかは持ち主が使って気づいたら直す。
- 説明の `CI:` 行を書き換えると、CI が走り直す。

## TestFlight
- `gh workflow run testflight.yml --ref main` で配信する（main からだけ）。
- ビルド番号は「Actions の実行番号 + 70」（2026-12-08 にリポジトリを作り直したため）。
