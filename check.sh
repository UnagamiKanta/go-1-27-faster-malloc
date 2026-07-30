#!/usr/bin/env bash
#
# Go 1.27 の size-specialized malloc を「CALL の相手」で確認するスクリプト。
# README.md の 1〜3 のコマンドをそのまま順に実行する。
#
# 使い方:
#   ./check.sh                # 既定の go1.27rc1 で実行
#   GO=go1.27rc2 ./check.sh   # 別の版名で実行（go1.27.0 など）
#
set -uo pipefail

cd "$(dirname "$0")"

# 版名は https://go.dev/dl/ で確認して読み替えること。
GO="${GO:-go1.27rc1}"

if ! command -v "$GO" >/dev/null 2>&1; then
	cat >&2 <<EOF
error: '$GO' が見つかりません。

  go install golang.org/dl/$GO@latest
  $GO download

より新しい RC / 正式版を使う場合は、GO 環境変数で版名を指定してください。
  GO=go1.27.0 ./check.sh
EOF
	exit 1
fi

# 割り当て関連の CALL 行だけを抜き出す grep パターン。
GREP_PATTERN="CALL.*(malloc|newobject)"

hr() { printf '\n%s\n' "------------------------------------------------------------"; }

printf 'toolchain: '
"$GO" version
goexp="$("$GO" env GOEXPERIMENT)"
printf 'GOEXPERIMENT: %s\n' "${goexp:-(空 = 既定のまま。size-specialized malloc はオン)}"
printf 'GOFLAGS: %s\n' "$("$GO" env GOFLAGS)"
printf '\n注意: -race / -asan / -msan / valgrind を有効にすると size-specialized malloc は無効化されます。\n'

hr
echo "[1] エスケープ解析: ヒープに乗ることの確認"
echo "    \$ $GO build -gcflags=\"-m -l\" main.go"
echo
"$GO" build -gcflags="-m -l" main.go 2>&1
echo
echo "    -> '&User{...} escapes to heap' が出ていれば OK（以降の CALL の前提）"

hr
echo "[2] サイズ特化オン（Go 1.27 既定）での呼び出し先"
echo "    \$ $GO build -gcflags=\"-S -l\" main.go 2>&1 | grep -iE \"$GREP_PATTERN\""
echo
"$GO" build -gcflags="-S -l" main.go 2>&1 | grep -iE "$GREP_PATTERN" \
	|| echo "    (該当する CALL 行が見つかりませんでした)"
echo
echo "    -> runtime.mallocgc... 系の特化ルーチンが出ていれば OK"

hr
echo "[3] サイズ特化オフ（従来相当）での呼び出し先"
echo "    \$ GOEXPERIMENT=nosizespecializedmalloc $GO build -gcflags=\"-S -l\" main.go 2>&1 | grep -iE \"$GREP_PATTERN\""
echo
GOEXPERIMENT=nosizespecializedmalloc "$GO" build -gcflags="-S -l" main.go 2>&1 | grep -iE "$GREP_PATTERN" \
	|| echo "    (該当する CALL 行が見つかりませんでした)"
echo
echo "    -> runtime.newobject（汎用の割り当て入口）が出ていれば OK"

hr
cat <<'EOF'
確認ポイント:
  [2] と [3] で CALL の相手が変わっていること。
    オフ: runtime.newobject          … 実行時に size class / scan を振り分ける汎用入口
    オン: runtime.mallocgc...SC<n>   … 判定結果がコンパイル時に関数名へ焼き込まれた特化ルーチン

  関数名そのものは環境や版で変わりえます。
  「newobject から malloc 系の特化ルーチンに変わること」が見えていれば成功です。
EOF

# go build main.go が作る実行ファイルを片付ける（.gitignore 済み）
rm -f ./main
