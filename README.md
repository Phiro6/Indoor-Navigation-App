# Indoor Navigation App (no08)

Flutterと軽量Vision-Languageモデル（MobileCLIP）を組み合わせた、デバイス完結型（エッジAI）の屋内ナビゲーション・現在地推定システムです。

サーバーに依存せず、スマートフォンのカメラ映像から特徴量を抽出し、ローカルのSQLiteデータベースに格納された屋内マップの埋め込みベクトル（Embeddings）と照合することで、高精度な位置推定と経路探索を実現します。

（※使用動画を添付しています。play_2.MOV）

## 主な機能

* **屋内マップ＆ネットワークグラフ表示**: `CustomPainter`を用いた、ノード（地点）とエッジ（経路）のリアルタイム描画。
* **A*（A-star）アルゴリズムによる経路探索**: 選択した始点から終点までの最短経路を、ユークリッド距離をヒューリスティック関数として高速計算。
* **オンデバイスMobileCLIP推論**: `flutter_onnxruntime`（または適合するONNXプラグイン）を用い、カメラで撮影した画像から512次元の特徴量ベクトルをリアルタイムに抽出。
* **ローカルベクトル保存**: 抽出した特徴量を、メタデータ（ノードID、ノード名等）と共にSQLiteへシームレスに永続化。
* **Best-1方式による現在地推定**: 撮影画像とDB内のベクトルの**コサイン類似度**を計算。ノードごとの最高スコアを比較し、最も類似度の高いノードを現在地として判定（2位とのマージンもログ出力）。

---

## 技術スタック

* **Framework**: Flutter (Dart)
* **Database**: SQLite (`sqflite`)
* **AI/ML Inference**: ONNX Runtime (`onnxruntime`)
* **Model**: MobileCLIP (Input: `[1, 3, 256, 256]`, Output: 512-dim Vector)
* **Image Processing**: `image` package (Resize, Format conversion)
* **Algorithm**: A* Search Algorithm, Cosine Similarity

---

## ディレクトリ構成

```text
lib/
├─ helpers/
│  └─ database_helper.dart     # SQLite管理、ベクトル類似度探索（Best-1方式）
├─ models/
│  └─ node.dart                # ノードデータ構造（ID, 座標, 隣接リスト等）
├─ pages/
│  ├─ main_map_page.dart       # マップ UI、A*経路描画
│  └─ simple_camera_page.dart  # カメラ撮影、特徴量抽出トリガー
├─ services/
│  ├─ mobileclip_service.dart  # 画像前処理（Resize, 0-1正規化）、ONNX推論
│  └─ vector_utils.dart        # コサイン類似度計算ロジック
├─ widgets/
│  └─ network_painter.dart     # トポロジカルマップの描画コンポーネント
└─ main.dart                   # アプリケーションエントリーポイント
```

## 各主要ファイルの責務

* **`mobileclip_service.dart`**
  画像データをONNX Runtimeで推論できる形式（CHW形式・0~1正規化）へと適切に変換し、512次元の埋め込みベクトル（Embedding）を取得するコアロジックをカプセル化しています。
* **`database_helper.dart`**
  ベクトルのシリアライズ/デリアライズを担い、各ノードに紐づく最高スコアを算出する「Best-1方式」のクエリロジックを隠蔽しています。
* **`network_painter.dart`**
  Flutterの低レイヤ描画APIである `CustomPainter` を活用し、`graph.csv` から読み込んだ位置情報に基づき、ノードとエッジ、およびA*によって選択された最短経路をキャンバス上にリアルタイムにレンダリングします。

---

## 実証データと実装の最適化

本プロジェクトの開発にあたり、精度向上のため以下の検証・パイプラインの最適化を行いました。

### 1. 画像前処理の最適化（検証結果）
MobileCLIPモデルへの入力前処理について、複数のアプローチを比較検証しました。

| アプローチ | 手法 | 類似度スコア | 結果と考察 |
| :--- | :--- | :---: | :--- |
| **Center Crop** | `copyResizeCropSquare()` | **0.462** | **不採用**: 屋内空間の周辺情報（壁やドアの枠など）が欠落し、識別能が低下したためと推測。 |
| **Resize** | `copyResize()` | **0.670** | **採用**: 256x256に全体を圧縮。空間全体のセマンティクス（文脈情報）を保持することが位置推定において重要であると判明。 |
| **Mean/Std 正規化** | CLIP指定の定数正規化 | **0.471** | **不採用**: 一般的なCLIPの正規化を適用したところ精度が悪化。本環境ではシンプルな `0～1正規化` が最良のパフォーマンスを示したため、こちらを採用。 |

### 2. 推論・計算の正確性検証
* **同一画像判定**
  同じ画像を連続して埋め込み（Embedding）した際、コサイン類似度は絶対値差分0の `1.00000000` を記録。ONNX Runtimeによる推論、および `vector_utils.dart` の計算ロジックにバグがないことを実証済み。
* **DB保存バリデーション**
  SQLite保存時、すべてのベクトルが L2正規化（`vector_norm = 1.0`, `vector_length = 512`）されていること、および `NaN` / `Infinity` が混入していないことを厳格に検証。

### 3. 位置推定ロジックの変遷
実環境でのロバスト性を担保するため、識別ロジックを3段階でブラッシュアップしました。

1. **初期（全ベクトル比較方式）**
   登録されている全ベクトルを単純比較し、最高スコアの1件が属する `node_id` を返却。
2. **Top3平均版**
   同一ノードに属する上位3件のベクトルの平均スコアを算出して比較。
3. **Best-1版（最新・採用）**
   各ノードが持つベクトルの「最高スコア」同士を競わせる方式。ノードごとの登録枚数の偏りに影響されにくく、実環境において最も安定した識別を記録。2位との差分（Margin）も出力可能。

---

## データベース設計 (`vectors` テーブル)

埋め込みベクトルを高効率に管理するため、SQLiteに以下のスキーマ定義を行っています。

```sql
CREATE TABLE vectors (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    node_id INTEGER NOT NULL,          -- マップ上のノードID
    node_name TEXT NOT NULL,           -- ノード名（例: 入口, EV）
    vector TEXT NOT NULL,              -- 512次元ベクトルのシリアライズ文字列
    source_type TEXT NOT NULL,         -- 登録ソース（例: camera, asset）
    source_key TEXT NOT NULL UNIQUE,   -- 重複登録防止用の固有キー
    created_at TEXT NOT NULL,          -- 登録日時
    vector_length INTEGER NOT NULL,    -- 次元数（512固定）
    vector_norm REAL NOT NULL          -- L2ノルム（1.0確認用）
);
