# サイズ特化 malloc の効果を「サイズ別の実測値」で確認する

ルートの [README](../README.md) は **コンパイラの `CALL` の相手が変わること**（＝仕組み）を確認します。
こちらは **どのサイズで何%速くなるのか**（＝効果）を実測します。

確認したいことは 1 つです。

> **サイズ特化が効くのは「特化関数が生成されているサイズ」だけで、境界の外では差が出ない。**

---

## 何を測ったか

Go の**サイズクラス** 8B〜1024B（全32種）× **noscan / scan**（ポインタを含まない型 / 含む型）の
計 64 パターンについて、`GOEXPERIMENT` のオフ / オンを A/B 計測します。

サイズクラスとは Go のアロケータが持つ「割り当てサイズの区切り」です。
88B を要求すると 96B のクラスに切り上げられるので、**サイズクラス以外の値を測る意味はありません**。
一覧は `internal/runtime/gc/sizeclasses.go` の `SizeClassToSize` にあります。

---

## 前提：使う Go は「CL 665835 を焼いた gotip」

ルート README は `go1.27rc1` を使いますが、**こちらは別のツールチェインが必要です**。

```sh
go install golang.org/dl/gotip@latest
gotip download 665835      # CL 665835 = この機能を入れた最初のコミット
gotip version              # go1.26-devel_411c250d64 ... と出れば準備完了
```

`411c250d64` は Gerrit CL 665835 が本流に入ったコミット（2025-09-24 submit）そのものです。

### このツールチェインは 1.27 と挙動が違う（重要）

| | `go1.27rc1` | `gotip`（CL 665835） |
| --- | --- | --- |
| 既定 | **オン**。切るのは `GOEXPERIMENT=nosizespecializedmalloc` | **オフ**。入れるのは `GOEXPERIMENT=sizespecializedmalloc` |
| 振り分けの場所 | **コンパイル時**（`CALL runtime.mallocgcSmallScanNoHeaderSC4`） | **実行時**（関数ポインタのテーブル） |
| 特化の上限 | **80B** | **512B** |

このコミット時点では `cmd/compile` はまだ未配線で、`src/runtime/malloc.go` の
`mallocNoScanTable[size](...)` というテーブル引きで振り分けています。

> **したがって、この gotip ではルート README の手順（アセンブリの `CALL` 比較）は差が出ません。**
> オン / オフどちらでも `runtime.newobject` が呼ばれます。アセンブリでの確認は `go1.27rc1` を使ってください。

境界 512B の出典は `src/runtime/malloc.go` の `heapBitsInSpan(size)`
（= `size <= gc.MinSizeForMallocHeader`）です。

---

## 実行方法

```sh
cd bench
./run.sh
```

所要 **約3分**（Apple M2 Pro）。環境変数で調整できます。

| 変数 | 既定 | 意味 |
| --- | --- | --- |
| `GO` | `gotip` | 使う Go コマンド |
| `ROUNDS` | `15` | 交互に回すラウンド数（＝片側あたりの標本数） |
| `BENCHTIME` | `500000x` | 1ベンチあたりの反復回数 |
| `NPROC` | `6` | `GOMAXPROCS`。**自分のマシンの性能コア数に変えてください** |

リポジトリに入っている結果は次の条件です。

```sh
ROUNDS=20 BENCHTIME=1000000x ./run.sh    # 2分45秒
```

### 分散を抑えるためにやっていること

ノートPCでの計測は、発熱・他プロセス・コア移動でいくらでもブレます。`run.sh` は以下を行います。

1. **テストバイナリを事前に2本ビルド**する（計測中にコンパイルを走らせない）
2. **1ラウンドずつ OFF → ON → OFF → ON… と交互に回す**
   （連続して片方をN回回すと、途中の発熱や他プロセスの影響が片側にだけ乗る。**これが一番効きます**）
3. `-benchtime=<N>x` で**反復回数を固定**（両者にまったく同じ仕事をさせる）
4. 最初の1周は**捨てる**（ウォームアップ）
5. `GOMAXPROCS` を**性能コア数に固定**（Apple Silicon の効率コアに散るのを抑える）
6. 集計は**中央値**中心。統計的な判定は `benchstat`（Mann-Whitney U検定）に任せる

計測中は他のアプリを閉じてください。

---

## 生成物

```
results/
├── malloc_sweep.csv   ← 成果物。64行（サイズ32種 × scan 2種）
├── benchstat.txt      ← benchstat の生出力（統計判定の原本）
├── benchstat.csv      ← 同じものの CSV 版
├── off.txt            ← 全ラウンドの生ログ（オフ）
└── on.txt             ← 全ラウンドの生ログ（オン）
```

`malloc_sweep.csv` の主な列：

| 列 | 意味 |
| --- | --- |
| `scan` | `noscan`（ポインタなし）/ `scan`（ポインタあり） |
| `size_bytes` | 割り当てサイズ（サイズクラス） |
| `specialized` | このサイズに特化関数があるか（`size <= 512` なら `yes`） |
| `off_ns_median` / `on_ns_median` | ns/op の中央値 |
| `delta_pct_median` | 中央値ベースの変化率（マイナスが高速化） |
| `off_ns_min` / `on_ns_min` | 最小値。**ノイズは必ず遅い側に乗る**ので、min が最も素の性能に近い |
| `off_cv_pct` / `on_cv_pct` | 変動係数。大きい行は計測が荒れているので中央値で見る |
| `benchstat_p` | p値。`p < 0.05` で有意差あり |

---

## 結果（Apple M2 Pro / darwin/arm64 / n=20）

```
scan    size   OFF(ns)   ON(ns)   delta     p
noscan     8     9.226    7.942   -13.91%   0.000
noscan    32    13.290    9.878   -25.67%   0.000
noscan    80    17.375   14.190   -18.33%   0.000
noscan   112    19.620   17.005   -13.33%   0.000
noscan   256    81.575   32.135   -60.61%   0.000
noscan   512   104.950   60.680   -42.18%   0.000
noscan   576   114.600  117.050    +2.14%   0.240   ← 境界
noscan  1024   154.600  163.350    +5.66%   0.062
scan     512   110.000   62.325   -43.34%   0.000
scan     576   127.000  130.600    +2.83%   0.569   ← 境界
scan    1024   177.950  175.650    -1.29%   0.989
```

**有意差あり 52本 / なし 12本。** 有意差なしの12本は
`576 / 640 / 704 / 768 / 896 / 1024` × `{noscan, scan}` の12本と**完全に一致**します。
つまり **512B 以下は全て有意に高速化、576B 以上は全て差なし**。境界に例外はありません。

geomean **-31.14%**。

---

## 解釈の注意（数字を引用する前に読んでください）

### 1. OFF 側に再現性のあるスパイクがある

128B / 192B / 256B / 320B / 384B / 448B 付近で OFF が不自然に遅く、
`-60〜-72%` という大きい差はこれに引きずられています。ノイズではなく20ラウンド通して再現します。

```
OFF noscan/112: 18.8 20.5 22.2 19.4 19.8 ...  (中央値 19.6)
OFF noscan/128: 71.9 75.6 74.8 36.5 66.2 ...  (中央値 66.6)  ← 112B の 3.4倍
ON  noscan/128: 18.2 20.4 19.4 18.2 18.7 ...  (中央値 18.2)
```

原因は未特定です。素直な差として引用できるのは **8〜112B の `-13〜-34%`** の範囲だと考えてください。

### 2. この 512B までの効果は、製品版には残っていない

`src/runtime/_mkmalloc/constants.go` を触ったコミットは本流に3つだけあります。

```
411c250d6430  2025-09-24  runtime: add specialized malloc functions for sizes up to 512 bytes  ← 本ベンチの対象
55089b9e276a  2026-05-12  runtime: remove specialized classes larger than 128 bytes
694604e524eb  2026-05-20  runtime: further reduce number of size classes                        ← 80B に確定
2a935769659c  2026-05-19  internal/buildcfg: enable SizeSpecializedMalloc by default
```

**512B → 128B → 80B** と2段階で削られた後に既定オンになっています（tracking issue: golang/go#79286）。
理由は上流のコミットメッセージにあります。

> We've noticed **limited benefits (and sometimes worse performance)** for the specialized
> functions for sizes above around 96-128 bytes. ... This should also help with the
> **increase in icache misses** that we've been seeing with `GOEXPERIMENT=sizespecializedmalloc`.

### 3. なぜマイクロベンチでは icache の害が見えないのか

サイズ特化の実体は**コードの複製**です。実測（`go tool nm -size` で `mallocgcSmall*SC*` を合計）：

```
汎用 runtime.mallocgc 単体      :    480 bytes
gotip（512B版）                 : 17,216 bytes（特化関数 19本）
go1.27rc1（80B版）              :  9,264 bytes（特化関数 13本）
```

L1 命令キャッシュ（L1i）は M2 Pro の性能コアで 192KB、x86-64 では典型的に 32KB しかありません。
**malloc のコードだけで L1i の相当部分を占める**ことになります。

このベンチは1つのサイズだけをタイトループで叩くので、特化関数1本が常に L1i に載っています。
**分岐が消えた利益だけが計上され、コードが太った不利益は原理的に発生しません。**
実アプリは色々なサイズを様々な場所から割り当てるため、特化関数が互いを、そして
アプリ自身のホットなコードを L1i から追い出します。

つまり **利益は `malloc` の `ns/op` に出るが、費用は `malloc` の外（アプリのコード）に出る**。
このベンチの数字は「上限値」であって、実アプリでの取り分ではありません。

---

## ファイル構成

```
bench/
├── README.md
├── go.mod
├── escape.go              # runtime.Escape 相当（外部パッケージからは使えないため写し）
├── gen.sh                 # malloc_sweep_test.go を生成する
├── malloc_sweep_test.go   # 生成物。サイズを const で明示展開した64本のベンチ
├── run.sh                 # A/B 計測 → CSV
├── tocsv.py               # 生ログ + benchstat を1枚の CSV にまとめる
└── results/               # 計測結果（コミット済み）
```

`malloc_sweep_test.go` を手で編集しないでください。サイズを変えるときは `gen.sh` の
`SIZES` を書き換えて `./gen.sh` を実行します。
ループ変数やジェネリクスでサイズを渡さず1つずつ展開しているのは、
**「割り当てサイズがコンパイル時に確定している」という前提を崩さないため**です
（上流の `runtime/_mkmalloc` も同じ方針です）。
