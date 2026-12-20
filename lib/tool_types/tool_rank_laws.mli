
type percentile =
| P50
| P95
| P99

val ten : int

val scale : int

val half : int

val percent : percentile -> int

val rounded : percentile -> int -> int

val rank : percentile -> int -> int option

type targets =
| Lower
| Upper
| Split

val route : int -> int -> int -> targets
