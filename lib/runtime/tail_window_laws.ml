
module Nat =
 struct
 end

type atom = { opens : int; bytes : int }

(** val step : int -> int **)

let step quantum =
  Stdlib.Int.max (Stdlib.Int.succ 0) quantum

(** val line_at_or_below : int -> int -> int **)

let line_at_or_below quantum message =
  ( * ) ((/) message (step quantum)) (step quantum)

(** val line_after : int -> int -> int **)

let line_after quantum message =
  ( * ) (Stdlib.Int.succ ((/) message (step quantum))) (step quantum)

(** val line_at_or_after : int -> int -> int **)

let line_at_or_after quantum message =
  (fun zero after n -> if n = 0 then zero () else after (n - 1))
    (fun _ -> 0)
    (fun before -> line_after quantum before)
    message

(** val weigh : atom list -> (int * int) list * int **)

let rec weigh = function
| [] -> ([], 0)
| a :: rest ->
  let (weighed, after) = weigh rest in
  let held = (+) a.bytes after in (((a.opens, held) :: weighed), held)

(** val on_grid :
    int -> int -> int -> int -> (int * int) list -> int option **)

let rec on_grid quantum line room at_atom = function
| [] -> None
| p :: rest ->
  let (opened, held) = p in
  if (<=) line opened
  then if (<=) held room
       then Some at_atom
       else on_grid quantum (line_after quantum opened) room (Stdlib.Int.succ
              at_atom) rest
  else on_grid quantum line room (Stdlib.Int.succ at_atom) rest

(** val anywhere : int -> int -> (int * int) list -> int **)

let rec anywhere room at_atom = function
| [] -> at_atom
| p :: rest ->
  let (_, held) = p in
  if (<=) held room
  then at_atom
  else anywhere room (Stdlib.Int.succ at_atom) rest

(** val cut : int -> int -> int -> atom list -> int **)

let cut quantum first room atoms =
  let (weighed, _) = weigh atoms in
  (match on_grid quantum (line_at_or_after quantum first) room 0 weighed with
   | Some kept -> kept
   | None -> anywhere room 0 weighed)

(** val reach_back : int list -> int -> int **)

let reach_back quanta message =
  (fun f list start -> Stdlib.List.fold_left f start list)
    (fun line quantum ->
    Stdlib.Int.min line
      (line_at_or_below quantum ((fun n -> Stdlib.Int.max 0 (n - 1)) message)))
    quanta ((fun n -> Stdlib.Int.max 0 (n - 1)) message)
