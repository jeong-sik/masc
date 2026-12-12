
(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

(** val seek :
    ('a1 -> bool) -> 'a1 list -> 'a1 list -> (('a1 list * 'a1) * 'a1 list)
    option **)

let seek holds =
  let rec seek0 seen = function
  | [] -> None
  | x :: rest ->
    if holds x
    then Some (((Stdlib.List.rev seen), x), rest)
    else seek0 (x :: seen) rest
  in seek0

(** val select :
    ('a1 -> bool) -> 'a1 list -> (('a1 list * 'a1) * 'a1 list) option **)

let select holds rows =
  seek holds [] rows

(** val pending : ('a1 -> bool) -> bool -> 'a1 list -> bool **)

let pending holds blocked rows =
  (||) blocked (existsb holds rows)

(** val read_through :
    ('a1 -> 'a2 option) -> ('a1 * 'a2) list -> 'a1 list -> ('a1 * 'a2) list **)

let read_through load =
  let rec read_through0 seen = function
  | [] -> Stdlib.List.rev seen
  | span :: rest ->
    (match load span with
     | Some content -> read_through0 ((span, content) :: seen) rest
     | None -> Stdlib.List.rev seen)
  in read_through0

(** val successful_after :
    ('a1 -> 'a2 option) -> 'a1 list -> ('a1 * 'a2) list **)

let successful_after load spans =
  read_through load [] spans
