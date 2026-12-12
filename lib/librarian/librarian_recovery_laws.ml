
(** val fst : ('a1 * 'a2) -> 'a1 **)

let fst = function
| (x, _) -> x

(** val snd : ('a1 * 'a2) -> 'a2 **)

let snd = function
| (_, y) -> y

module Nat =
 struct
 end

type 'd image = int * 'd

(** val matches : ('a1 -> 'a1 -> bool) -> 'a1 image -> 'a1 image -> bool **)

let matches same left right =
  (&&) ((=) (fst left) (fst right)) (same (snd left) (snd right))

type resolution =
| Reuse
| Replay
| Conflict
| Invalid_revision

(** val recover :
    ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 image -> 'a1 image -> resolution **)

let recover same basis named observed =
  if same (snd named) (snd observed)
  then if (=) (fst named) (fst observed) then Reuse else Invalid_revision
  else (match basis with
        | Some prior ->
          ((fun z s n -> if n = 0 then z () else s (n - 1))
             (fun _ -> Conflict)
             (fun previous ->
             if (&&) (same prior (snd observed)) ((=) previous (fst observed))
             then Replay
             else Conflict)
             (fst named))
        | None -> Conflict)

module Tail =
 struct
  (** val accepts : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> bool **)

  let accepts same expected = function
  | Some actual -> same expected actual
  | None -> false
 end
