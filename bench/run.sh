#!/bin/sh
# サイズ特化 malloc の オフ / オン を A/B 計測し、CSV に保存する。
#
# 分散を抑えるためにやっていること:
#   1. テストバイナリを事前に2つビルドしておく（計測中にコンパイルを走らせない）
#   2. 1ラウンドずつ OFF → ON → OFF → ON … と交互に回す
#      （連続して片方をN回回すと、途中の発熱や他プロセスの影響が片側にだけ乗る）
#   3. -test.benchtime=<N>x で反復回数を固定（両者にまったく同じ仕事をさせる）
#   4. 最初の1回は捨てる（ウォームアップ。ページフォルト・キャッシュ充填の分）
#   5. GOMAXPROCS を性能コア数に固定（Apple Silicon の効率コアに散るのを避ける）
#   6. 集計は中央値中心（外れ値に強い）。統計的判断は benchstat に任せる
set -eu
cd "$(dirname "$0")"

GO=${GO:-gotip}                 # 使う Go。gotip = CL 665835 を焼いたツールチェイン
ROUNDS=${ROUNDS:-15}            # 交互に回すラウンド数（片側あたりの標本数）
BENCHTIME=${BENCHTIME:-500000x} # 1ベンチあたりの反復回数（固定）
NPROC=${NPROC:-6}               # GOMAXPROCS。M2 Pro の性能コアは6
BENCH=${BENCH:-Malloc}
OUT=${OUT:-results}

export GOTOOLCHAIN=local # gotip 以外のツールチェインに勝手に切り替わるのを防ぐ

mkdir -p "$OUT"
rm -f "$OUT/off.txt" "$OUT/on.txt"

echo "==> build test binaries"
GOEXPERIMENT=nosizespecializedmalloc "$GO" test -c -o off.test .
GOEXPERIMENT=sizespecializedmalloc "$GO" test -c -o on.test .

run() { # run <binary> <outfile>
	GOMAXPROCS="$NPROC" "./$1" \
		-test.run='^$' \
		-test.bench="$BENCH" \
		-test.benchtime="$BENCHTIME" \
		-test.count=1 \
		-test.benchmem \
		-test.timeout=0 >>"$2"
}

echo "==> warmup (discarded)"
run off.test /dev/null
run on.test /dev/null

echo "==> measure: $ROUNDS rounds x 2 configs, benchtime=$BENCHTIME, GOMAXPROCS=$NPROC"
r=1
while [ "$r" -le "$ROUNDS" ]; do
	printf '    round %s/%s\n' "$r" "$ROUNDS"
	run off.test "$OUT/off.txt"
	run on.test "$OUT/on.txt"
	r=$((r + 1))
done

echo "==> benchstat"
benchstat "$OUT/off.txt" "$OUT/on.txt" | tee "$OUT/benchstat.txt"
benchstat -format=csv "$OUT/off.txt" "$OUT/on.txt" >"$OUT/benchstat.csv" 2>/dev/null || true

echo "==> csv"
python3 tocsv.py "$OUT/off.txt" "$OUT/on.txt" "$OUT/benchstat.csv" >"$OUT/malloc_sweep.csv"
echo "wrote $OUT/malloc_sweep.csv"

rm -f off.test on.test
