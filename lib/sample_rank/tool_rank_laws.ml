
type percentile =
| P50
| P90
| P95
| P99

(** val ten : int **)

let ten =
  Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ 0)))))))))

(** val scale : int **)

let scale =
  ( * ) ten ten

(** val half : int **)

let half =
  ( * ) (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ 0))))) ten

(** val percent : percentile -> int **)

let percent = function
| P50 -> half
| P90 -> (fun x y -> if x <= y then 0 else x - y) scale ten
| P95 ->
  (fun x y -> if x <= y then 0 else x - y) scale (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ 0)))))
| P99 -> (fun x y -> if x <= y then 0 else x - y) scale (Stdlib.Int.succ 0)

type rule =
| Rounded
| Nearest_rank
| Linear
| Strict_coverage

(** val bias : percentile -> rule -> int **)

let bias p = function
| Rounded -> half
| Nearest_rank ->
  (fun x y -> if x <= y then 0 else x - y) (percent p) (Stdlib.Int.succ 0)
| Linear -> 0
| Strict_coverage -> percent p

(** val position : percentile -> int -> rule -> int **)

let position p last method0 =
  (+) (( * ) ((/) last scale) (percent p))
    ((/) ((+) (( * ) ((mod) last scale) (percent p)) (bias p method0)) scale)

(** val rounded : percentile -> int -> int **)

let rounded p last =
  position p last Rounded

(** val rank : percentile -> int -> int option **)

let rank p population =
  (fun z s n -> if n <= 0 then z () else s (n - 1))
    (fun _ -> None)
    (fun last -> Some (rounded p last))
    population

(** val coverage : percentile -> int -> int **)

let coverage p last =
  position p last Nearest_rank

(** val nearest_rank : percentile -> int -> int option **)

let nearest_rank p population =
  (fun z s n -> if n <= 0 then z () else s (n - 1))
    (fun _ -> None)
    (fun last -> Some (coverage p last))
    population

(** val strict_coverage : percentile -> int -> int **)

let strict_coverage p last =
  position p last Strict_coverage

(** val fraction : percentile -> int -> int **)

let fraction p last =
  (mod) (( * ) ((mod) last scale) (percent p)) scale

(** val linear_lower : percentile -> int -> int **)

let linear_lower p last =
  position p last Linear

(** val linear_rank : percentile -> int -> (int * int) option **)

let linear_rank p population =
  (fun z s n -> if n <= 0 then z () else s (n - 1))
    (fun _ -> None)
    (fun last -> Some ((linear_lower p last), (fraction p last)))
    population

(** val round_up : int -> bool -> bool -> bool **)

let round_up r discarded odd =
  if (<) half r
  then true
  else if (<) r half then false else (||) discarded odd

type targets =
| Lower
| Upper
| Split

(** val route : int -> int -> int -> targets **)

let route first second cut =
  if (<) second cut then Lower else if (<) first cut then Split else Upper

type triple_targets =
| All_lower
| All_upper
| Pair_lower
| Pair_upper

(** val route_three : int -> int -> int -> int -> triple_targets **)

let route_three i j k cut =
  match route i k cut with
  | Lower -> All_lower
  | Upper -> All_upper
  | Split -> if (<) j cut then Pair_lower else Pair_upper

(** val replaces : int -> int -> bool **)

let replaces capacity draw =
  (<) draw capacity
