
module Nat =
 struct
 end

(** val prefer : int -> int -> bool **)

let prefer =
  (<)

type excerpt =
| Whole
| Sentence of int
| Ellipsis of int

(** val inside : int -> int -> bool **)

let inside ending limit =
  (&&) ((<) 0 ending) ((<=) ending limit)

(** val quote : int -> int -> int -> int -> excerpt **)

let quote size limit stop word =
  if (<=) size limit
  then Whole
  else if inside stop limit
       then Sentence stop
       else let room =
              (fun a b -> if a <= b then 0 else a - b) limit (Stdlib.Int.succ
                0)
            in
            Ellipsis (if inside word room then word else room)

(** val include_section : int -> int -> int option **)

let include_section room size =
  if (<=) size room
  then Some ((fun a b -> if a <= b then 0 else a - b) room size)
  else None

(** val picture : bool -> bool -> bool -> bool **)

let picture free artist licence =
  (&&) ((&&) free artist) licence
