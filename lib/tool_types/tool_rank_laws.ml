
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

(** val rounded : percentile -> int -> int **)

let rounded p last =
  (+) (( * ) ((/) last scale) (percent p))
    ((/) ((+) (( * ) ((mod) last scale) (percent p)) half) scale)

(** val rank : percentile -> int -> int option **)

let rank p population =
  (fun z s n -> if n <= 0 then z () else s (n - 1))
    (fun _ -> None)
    (fun last -> Some (rounded p last))
    population

(** val coverage : percentile -> int -> int **)

let coverage p last =
  (+) (( * ) ((/) last scale) (percent p))
    ((/)
      ((+) (( * ) ((mod) last scale) (percent p))
        ((fun x y -> if x <= y then 0 else x - y) (percent p)
          (Stdlib.Int.succ 0)))
      scale)

(** val nearest_rank : percentile -> int -> int option **)

let nearest_rank p population =
  (fun z s n -> if n <= 0 then z () else s (n - 1))
    (fun _ -> None)
    (fun last -> Some (coverage p last))
    population

(** val fraction : percentile -> int -> int **)

let fraction p last =
  (mod) (( * ) ((mod) last scale) (percent p)) scale

(** val linear_rank : percentile -> int -> (int * int) option **)

let linear_rank p population =
  (fun z s n -> if n <= 0 then z () else s (n - 1))
    (fun _ -> None)
    (fun last -> Some
    (((+) (( * ) ((/) last scale) (percent p))
       ((/) ((+) (( * ) ((mod) last scale) (percent p)) 0) scale)),
    (fraction p last)))
    population

type targets =
| Lower
| Upper
| Split

(** val route : int -> int -> int -> targets **)

let route first second cut =
  if (<) second cut then Lower else if (<) first cut then Split else Upper
