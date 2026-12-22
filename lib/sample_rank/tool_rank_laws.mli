
type percentile =
| P50
| P90
| P95
| P99

val ten : int

val scale : int

val half : int

val percent : percentile -> int

type rule =
| Rounded
| Nearest_rank
| Linear
| Strict_coverage

val bias : percentile -> rule -> int

val position : percentile -> int -> rule -> int

val rounded : percentile -> int -> int

val rank : percentile -> int -> int option

val coverage : percentile -> int -> int

val nearest_rank : percentile -> int -> int option

val strict_coverage : percentile -> int -> int

val fraction : percentile -> int -> int

val linear_lower : percentile -> int -> int

val linear_rank : percentile -> int -> (int * int) option

val round_up : int -> bool -> bool -> bool

type targets =
| Lower
| Upper
| Split

val route : int -> int -> int -> targets

type triple_targets =
| All_lower
| All_upper
| Pair_lower
| Pair_upper

val route_three : int -> int -> int -> int -> triple_targets

val replaces : int -> int -> bool
