
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



module Nat =
 struct
 end

(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

(** val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let filter f =
  let rec filter0 = function
  | [] -> []
  | x :: l0 -> if f x then x :: (filter0 l0) else filter0 l0
  in filter0

(** val fits : int -> int -> int -> int -> int option -> bool **)

let fits from ends lasts now room =
  (&&) ((&&) ((<=) from now) ((<=) ((+) now lasts) ends))
    (match room with
     | Some gap -> (<=) lasts gap
     | None -> true)

(** val asks_until : int -> int -> int -> int **)

let asks_until longest now room =
  (+) now (Stdlib.Int.min longest room)

(** val asks : int -> int option -> bool **)

let asks now = function
| Some limit -> (<) now limit
| None -> false

type 'f edition = { ed_hour : int; ed_file : 'f; ed_places : int list }

(** val known : int list -> int -> bool **)

let known places place =
  existsb ((=) place) places

(** val adds : int list -> int list -> bool **)

let adds old fresh =
  existsb (fun place -> negb (known old place)) fresh

(** val takes_over :
    ('a1 -> 'a1 -> bool) -> 'a1 edition option -> 'a1 edition -> bool **)

let takes_over same latest fresh =
  match latest with
  | Some old ->
    (||) ((<) old.ed_hour fresh.ed_hour)
      ((&&) ((=) old.ed_hour fresh.ed_hour)
        ((||) (negb (same old.ed_file fresh.ed_file))
          (adds old.ed_places fresh.ed_places)))
  | None -> true

(** val lives :
    ('a1 -> 'a1 -> bool) -> int -> 'a1 edition -> 'a1 edition -> bool **)

let lives same lasts fresh cut =
  (&&) ((<) fresh.ed_hour ((+) cut.ed_hour lasts))
    (negb (same cut.ed_file fresh.ed_file))

(** val served :
    ('a1 -> 'a1 -> bool) -> int -> 'a1 edition list -> 'a1 edition -> 'a1
    edition list **)

let served same lasts cuts fresh =
  fresh :: (filter (lives same lasts fresh) cuts)

(** val shares : int -> int -> bool -> int -> int -> bool **)

let shares round first shared waited more =
  (||) ((<=) round more) ((&&) (negb shared) ((<=) first waited))

(** val doubled : int -> int **)

let doubled seconds =
  (+) seconds seconds

(** val pause : int -> int -> int -> int **)

let rec pause shortest longest failures =
  (fun z s n -> if n <= 0 then z () else s (n - 1))
    (fun _ -> Stdlib.Int.min longest shortest)
    (fun less ->
    Stdlib.Int.min longest (doubled (pause shortest longest less)))
    failures
