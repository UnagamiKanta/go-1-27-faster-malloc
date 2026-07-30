package bench

// escapeSink / alwaysFalse / Escape は runtime の export_test.go にある
// runtime.Escape と同じ仕組みの写しです。
//
// runtime.Escape は package runtime のテストからしか使えないため、
// ここで同等のものを用意しています。
//
//   - 引数 x が（コンパイラから見て）パッケージ変数 escapeSink に代入されるので、
//     呼び出し側の new(...) は必ずヒープに割り当てられる（＝ malloc が走る）。
//   - 実行時は alwaysFalse が false のまま＝代入は一度も実行されないので、
//     計測へのオーバーヘッドはほぼゼロ。
var (
	escapeSink  any
	alwaysFalse bool
)

func Escape[T any](x T) T {
	if alwaysFalse {
		escapeSink = x
	}
	return x
}
