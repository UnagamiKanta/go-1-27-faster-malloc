# Go 1.27 のサイズ特化 malloc を「コンパイラの呼び出し先」で確認する

Go 1.27 で入った **size-specialized malloc**（コンパイラがサイズ特化のメモリ割り当てルーチンを直接呼ぶようになった変更）を、
**生成アセンブリの `CALL` 命令の相手が変わること**として、自分の手で再現・確認するための最小リポジトリです。

確認したいことは 1 つだけです。

> **同じ `main.go` でも、機能のオン / オフでコンパイラが生成する「割り当て関数の呼び出し先」が変わる。**

つまり、実行時に呼ぶ割り当て関数を **コンパイル時に決めている** ことを、実物のアセンブリで見ます。

---

## 前提環境

### OS

- **macOS（arm64 / Apple Silicon）** を想定しています。
- 他の OS / アーキテクチャでも同じ手順で確認できますが、**`CALL` の関数名やアセンブリの細部（オフセット、レジスタ名、`R_CALLARM64` などのリロケーション種別）は変わりえます**。
  確認ポイントは関数名の完全一致ではなく「呼び出し先が変わること」です（後述の [確認ポイント](#確認ポイント名前の完全一致は見ない) 参照）。

### Go

Go 1.27 系が必要です。未リリースの場合は RC を使います。`golang.org/dl` 経由で入れます。

```sh
go install golang.org/dl/go1.27rc1@latest
go1.27rc1 download
go1.27rc1 version   # 版名が返れば準備完了
```

`go1.27rc1 version` の出力例：

```
go version go1.27rc1 darwin/arm64
```

> **注意：版名は読み替えてください。**
> `go1.27rc1` は本 README 執筆時点の最新 RC です。より新しい RC / 正式版が出ていれば
> <https://go.dev/dl/> で正確な版名を確認し、以降のコマンドの `go1.27rc1` をその版名に差し替えてください
> （例：`go1.27rc2`、`go1.27.0`）。

### 重要な制約：無効化されるフラグ

size-specialized malloc は、次を有効にすると **無効化されます**。

- `-race`
- `-asan`
- `-msan`
- valgrind 対応（`-tags=valgrind` などの valgrind 連携）

**確認時はこれらのフラグを付けないでください。** 付けると、機能がオンのはずなのに従来どおり
`runtime.newobject` が呼ばれ、「オンにしたのに変わらない」という誤った結論に至ります。

---

## リポジトリ構成

```
.
├── check/           # 生成アセンブリの CALL の相手を確認する（本 README）
│   ├── main.go      #   確認対象のコード（変更しないこと）
│   └── check.sh     #   下記 1〜3 のコマンドをまとめて実行するスクリプト
├── bench/           # サイズ別の実測値を確認する（bench/README.md）
├── README.md
└── .gitignore
```

`bench/` は別の確認です（[後述](#もう一つの確認サイズ別の実測bench)）。**本 README の手順はすべて `check/` ディレクトリで実行します。**

```sh
cd check
```

`check/` に `go.mod` はありません。以降のコマンドはすべて `go build main.go` の
**ファイル指定ビルド**（`command-line-arguments` としてビルドされる）なので、モジュールは不要です。

---

## 確認対象のコード（`check/main.go`）

```go
package main

type User struct {
	ID   int64
	Name string
	Age  int64
}

func newUser() *User {
	return &User{
		ID:   1,
		Name: "Gopher",
		Age:  16,
	}
}

func main() {
	user := newUser()
	println(user.Name)
}
```

このコードが確認用として成立している理由：

| 性質 | 理由 |
| --- | --- |
| **割り当てが起きる** | `newUser` がポインタを返すので `User` がヒープに漏れる（エスケープする） |
| **最適化で消えない** | `println(user.Name)` で結果を使っているので、デッドコード削除されない |
| **scan（ポインタあり）側** | `Name string` を含む → 中にポインタがあるので GC がスキャンすべきオブジェクト |
| **サイズ 32B** | `int64(8) + string(16) + int64(8) = 32` バイト |

この「32B・scan あり」が、あとで出てくる関数名に焼き込まれます。

---

## 実行するコマンド

以下は `check/` ディレクトリで、上から順に実行してください。**1 は 2・3 の前提**です（スタックに乗ってしまうと割り当ての `CALL` そのものが出ないため、まずヒープに乗ることを確かめます）。

`check.sh` で 3 つまとめて実行することもできます。こちらはリポジトリのどこから叩いても動きます（スクリプト内で自分のディレクトリへ移動します）。

```sh
./check/check.sh    # リポジトリルートから
./check.sh          # check/ の中から
```

---

### 1. ヒープに乗ることの確認（エスケープ解析）

```sh
go1.27rc1 build -gcflags="-m -l" main.go
```

**何をするコマンドか**

- `-m` … コンパイラの **エスケープ解析の判断**を出力する（この変数はスタックか、ヒープか）。
- `-l` … **インライン展開を無効化**する。`newUser` が `main` に埋め込まれず独立した関数として残るので、出力が読みやすくなる。

**何が出れば成功か**

`escapes to heap` の行が出ればヒープ割り当てが起きています。

```
# command-line-arguments
./main.go:10:9: &User{...} escapes to heap
```

これで「この後の `CALL` は、実際に起きるヒープ割り当てのものだ」と言えます。
逆にここで `escapes to heap` が出ない場合は、2・3 で割り当ての `CALL` が見つからなくて当然なので、先に進まずコードを見直してください。

---

### 2. サイズ特化オン（Go 1.27 既定）での呼び出し先

```sh
go1.27rc1 build -gcflags="-S -l" main.go 2>&1 | grep -iE "CALL.*(malloc|newobject)"
```

**何をするコマンドか**

- `-S` … **生成アセンブリを出力**する。
- `-l` … 1 と同じ（インライン展開の無効化）。
- `2>&1` … `-S` の出力は **標準エラー**に出るので、`grep` に渡すために標準出力へ合流させる。
- `grep -iE "CALL.*(malloc|newobject)"` … 割り当て関連の `CALL` 行だけを抜き出す。
- Go 1.27 ではこの機能が **既定でオン**なので、特別なフラグは要りません。

**何が出れば成功か**

`newobject` ではなく、**サイズ特化ルーチンを名指しする `CALL`** が出ます。

```
	0x0028 00040 (.../main.go:10)	CALL	runtime.mallocgcSmallScanNoHeaderSC4(SB)
	rel 40+4 t=R_CALLARM64 runtime.mallocgcSmallScanNoHeaderSC4+0
```

（1 行目が `CALL` 命令そのもの、2 行目はその呼び出しに対するリンカのリロケーション情報です。同じ関数名が 2 回出るのは正常です。）

**関数名の読み方**

`runtime.mallocgcSmallScanNoHeaderSC4` は、判定結果が名前に焼き込まれています。

| 部分 | 意味 |
| --- | --- |
| `mallocgc` | GC 管理下のメモリ割り当て |
| `Small` | small サイズのオブジェクト向け（大きいオブジェクトとは別経路） |
| `Scan` | **ポインタを含む**（GC がスキャンする必要がある）。`Name string` があるため |
| `NoHeader` | ポインタ位置情報（ポインタマップ）の持ち方の区別。今回は詳細不問 |
| `SC4` | **size class 4** = 32B。`User` が 32B なのでこのクラス |

従来は「small か / scan か / どの size class か」を**実行時に**判定していました。
それが `mallocgcSmallScanNoHeaderSC4` という**一本の関数名として確定している**のがこの変更の中身です。

---

### 3. サイズ特化オフ（従来相当）での呼び出し先

```sh
GOEXPERIMENT=nosizespecializedmalloc go1.27rc1 build -gcflags="-S -l" main.go 2>&1 | grep -iE "CALL.*(malloc|newobject)"
```

**何をするコマンドか**

- `GOEXPERIMENT=nosizespecializedmalloc` … この機能を**オフ**にしてビルドする。
  Go 1.27 は**既定オンで、オフにする側を明示する opt-out 方式**なので、環境変数名も `no...` から始まります。
- それ以外は 2 と完全に同じコマンドです。

**何が出れば成功か**

**汎用の割り当て入口**が呼ばれます。

```
	0x0020 00032 (.../main.go:10)	CALL	runtime.newobject(SB)
	rel 32+4 t=R_CALLARM64 runtime.newobject+0
```

`runtime.newobject` は 1 つしかない汎用の入口で、**実行時に** size class や scan / noscan の振り分けを行います。

---

## 結果の比較

同じ `main.go`・同じ Go 1.27・同じ `-gcflags` で、`GOEXPERIMENT` だけを変えた結果：

| ビルド | 生成される `CALL` の相手 | 振り分けが起きるタイミング |
| --- | --- | --- |
| **2. サイズ特化オン**（Go 1.27 既定） | `runtime.mallocgcSmallScanNoHeaderSC4` | **コンパイル時**（関数名に焼き込み済み） |
| **3. サイズ特化オフ**（従来相当） | `runtime.newobject` | **実行時**（汎用入口の中で判定） |

これが「**コンパイラが、実行時に呼ぶ割り当て関数をコンパイル時に決めている**」ことの実物です。
実行時に毎回たどっていた判定（small か / scan か / どの size class か）が、コンパイル時に済んでいるぶんだけ、割り当てのパスが短くなります。

> **補足：これは Go のバージョン差ではありません。**
> 2 と 3 の違いは **同じ Go 1.27 での `GOEXPERIMENT` のオン / オフ**です。
> 3 は「Go 1.27 でこの機能を切った状態」であり、**従来（この機能が入る前）と同じ挙動**という意味で「従来相当」と呼んでいます。
> 「Go 1.26 でビルドした結果」を示しているわけではありません。

---

## 確認ポイント（名前の完全一致は見ない）

`mallocgcSmallScanNoHeaderSC4` / `newobject` という**具体的な関数名は、環境や Go の版で変わりえます**。
たとえば size class の分け方や `NoHeader` の扱いが変われば、`SC4` の数字や名前の構成要素は変化します。

そのため、この確認の合否は次の一点で判断してください。

> ✅ **`CALL` の相手が、`runtime.newobject` から `runtime.mallocgc...` 系の特化ルーチンに変わっていること。**

名前が README の例と一字一句一致しなくても、この変化が見えていれば確認は成功です。

---

## うまくいかないときの確認事項

| 症状 | 確認すること |
| --- | --- |
| 2 でも `newobject` が出る | `-race` / `-asan` / `-msan` / valgrind 関連のフラグが付いていないか。`GOFLAGS` 環境変数に紛れ込んでいないか（`go1.27rc1 env GOFLAGS`） |
| 2 でも `newobject` が出る | `GOEXPERIMENT` に `nosizespecializedmalloc` が残っていないか（`go1.27rc1 env GOEXPERIMENT`）。**出力が空なら既定のまま＝オンで正常**。`nosizespecializedmalloc` が表示されたらそれが原因 |
| `CALL` が 1 行も出ない | 1 のエスケープ解析で `escapes to heap` が出ているか。出ていなければスタック割り当てになっており、`CALL` は生成されない |
| `go1.27rc1: command not found` | `go install golang.org/dl/go1.27rc1@latest` 済みか、`$(go env GOPATH)/bin` が `PATH` に入っているか |
| `go1.27rc1: not downloaded` | `go1.27rc1 download` を実行したか |
| 3 で `unknown GOEXPERIMENT` エラー | 使っている Go が 1.27 系か（`go1.27rc1 version`）。この experiment 名は 1.27 で導入されたもの |

---

## 生成物について

`go build main.go` はカレントディレクトリ（`check/`）に実行ファイル `main` を作ります。
`.gitignore` で除外済みです。`check.sh` は最後にこれを削除します。

---

## もう一つの確認：サイズ別の実測（`bench/`）

ここまでで見たのは「**仕組み**（呼び出し先がコンパイル時に決まっている）」です。
`bench/` では「**効果**（どのサイズで何%速くなるのか）」を実測します。

- サイズクラス 8B〜1024B × noscan / scan の 64 パターンを A/B 計測し、CSV に保存します
- 「特化関数が生成されているサイズの外では差が出ない」ことを、境界をまたいで確認します
- 使う Go は `go1.27rc1` ではなく **CL 665835 を焼いた `gotip`** です（既定オン / オフが逆、境界も違います）

手順・結果・解釈上の注意は **[bench/README.md](bench/README.md)** にあります。

> **`bench/` の数字を引用するときは注意してください。**
> 1サイズだけをタイトループで叩くマイクロベンチなので、命令キャッシュ（L1i）が
> 汚れる不利益が原理的に計上されません。実際に上流はその不利益（icache miss の増加）を理由に
> 特化の範囲を **512B → 128B → 80B** と縮小しています。詳細は bench/README.md 参照。
