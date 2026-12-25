
(** val length : 'a1 list -> int **)

let length x =
  let rec length0 = function
  | [] -> 0
  | _ :: l' -> Stdlib.Int.succ (length0 l')
  in length0 x

(** val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list **)

let map f =
  let rec map0 = function
  | [] -> []
  | a :: l0 -> (f a) :: (map0 l0)
  in map0

(** val rev_append : 'a1 list -> 'a1 list -> 'a1 list **)

let rev_append l =
  let rec rev_append0 l0 l' =
    match l0 with
    | [] -> l'
    | a :: l1 -> rev_append0 l1 (a :: l')
  in rev_append0 l

type verdict =
| Named
| Just_written
| Forgotten

(** val mark :
    ('a1 -> 'a2 -> bool) -> ('a1 -> 'a2 -> 'a2) -> ('a1 -> 'a1 list) -> 'a1
    list -> 'a1 list -> 'a2 -> 'a1 list * 'a2 **)

let mark has add names =
  let rec mark0 todo found known =
    match todo with
    | [] -> (found, known)
    | one :: rest ->
      if has one known
      then mark0 rest found known
      else mark0 rest (rev_append (names one) found) (add one known)
  in mark0

(** val follow :
    ('a1 -> 'a2 -> bool) -> ('a1 -> 'a2 -> 'a2) -> ('a1 -> 'a1 list) -> int
    -> 'a1 list -> 'a2 -> 'a2 **)

let follow has add names =
  let rec follow0 rounds todo known =
    (fun z s n -> if n <= 0 then z () else s (n - 1))
      (fun _ -> known)
      (fun fewer ->
      match todo with
      | [] -> known
      | _ :: _ ->
        let (found, after) = mark has add names todo [] known in
        follow0 fewer found after)
      rounds
  in follow0

(** val reached :
    'a2 -> ('a1 -> 'a2 -> bool) -> ('a1 -> 'a2 -> 'a2) -> ('a1 -> 'a1 list)
    -> 'a3 list -> 'a1 list -> 'a2 **)

let reached none has add names store roots =
  follow has add names (Stdlib.Int.succ (length store)) roots none

(** val judge :
    ('a1 -> 'a2 -> bool) -> ('a3 -> 'a1) -> ('a3 -> bool) -> 'a2 -> 'a3 ->
    verdict **)

let judge has digest_of quiet known one =
  if has (digest_of one) known
  then Named
  else if quiet one then Forgotten else Just_written

(** val verdicts :
    'a2 -> ('a1 -> 'a2 -> bool) -> ('a1 -> 'a2 -> 'a2) -> ('a3 -> 'a1) ->
    ('a3 -> bool) -> ('a1 -> 'a1 list) -> 'a3 list -> 'a1 list ->
    ('a3 * verdict) list **)

let verdicts none has add digest_of quiet names store roots =
  let known = reached none has add names store roots in
  map (fun one -> (one, (judge has digest_of quiet known one))) store
