
(** val fst : ('a1 * 'a2) -> 'a1 **)

let fst = function
| (x, _) -> x

(** val snd : ('a1 * 'a2) -> 'a2 **)

let snd = function
| (_, y) -> y



module Nat =
 struct
 end

type ('request, 'mark, 'judgment) held =
| Waiting of 'request
| Judged of 'mark * 'judgment

type ('request, 'mark, 'judgment) sight =
| Sees of ('request, 'mark, 'judgment) held option
| Unsure

type caller =
| The_operator
| Somebody_else

type ('request, 'judgment) call =
| Judge_this of caller * 'request * int * int * 'judgment * int
| What_came_of_it
| Here_is_the_judgment of 'judgment * int * int
| Does_it_still_fit of int * int * 'judgment * int

type refusal =
| Only_the_operator_asks
| Another_input
| Nobody_asked
| Another_judgment
| Too_large_to_tell
| Cannot_tell

type ('request, 'mark, 'judgment) step =
| Say of ('request, 'mark, 'judgment) held option
| Write of ('request, 'mark, 'judgment) held
| Refuse of refusal

type written =
| Safely_on_disk
| In_doubt

type ('request, 'mark, 'judgment) reply =
| Says of ('request, 'mark, 'judgment) held option
| Refuses of refusal

(** val first_step :
    ('a1 -> 'a2) -> ('a2 -> 'a2 -> bool) -> ('a3 -> 'a3 -> bool) -> ('a1,
    'a2, 'a3) sight -> ('a1, 'a3) call -> ('a1, 'a2, 'a3) step **)

let first_step mark_of same_mark same_judgment seen asked =
  match seen with
  | Sees now ->
    (match asked with
     | Judge_this (who, sent, alone, limit, too_large, told) ->
       (match who with
        | The_operator ->
          (match now with
           | Some h ->
             (match h with
              | Waiting before ->
                if same_mark (mark_of before) (mark_of sent)
                then Say now
                else Refuse Another_input
              | Judged (before, _) ->
                if same_mark before (mark_of sent)
                then Say now
                else Refuse Another_input)
           | None ->
             if (<=) alone limit
             then Write (Waiting sent)
             else if (<=) told limit
                  then Write (Judged ((mark_of sent), too_large))
                  else Refuse Too_large_to_tell)
        | Somebody_else -> Refuse Only_the_operator_asks)
     | What_came_of_it -> Say now
     | Here_is_the_judgment (its, told, limit) ->
       (match now with
        | Some h ->
          (match h with
           | Waiting sent ->
             if (<=) told limit
             then Write (Judged ((mark_of sent), its))
             else Refuse Too_large_to_tell
           | Judged (_, before) ->
             if same_judgment before its
             then Say now
             else Refuse Another_judgment)
        | None -> Refuse Nobody_asked)
     | Does_it_still_fit (alone, limit, too_large, told) ->
       (match now with
        | Some h ->
          (match h with
           | Waiting sent ->
             if (<=) alone limit
             then Say now
             else if (<=) told limit
                  then Write (Judged ((mark_of sent), too_large))
                  else Refuse Too_large_to_tell
           | Judged (_, _) -> Say now)
        | None -> Say now))
  | Unsure -> Refuse Cannot_tell

(** val after_write :
    written -> ('a1, 'a2, 'a3) held -> ('a1, 'a2, 'a3) reply * ('a1, 'a2,
    'a3) sight **)

let after_write how what =
  match how with
  | Safely_on_disk -> ((Says (Some what)), (Sees (Some what)))
  | In_doubt -> ((Refuses Cannot_tell), Unsure)

(** val still_to_list :
    ('a1 -> 'a1 -> bool) -> 'a1 option -> ('a1 * 'a2) list -> ('a1 * 'a2) list **)

let still_to_list before after waiting =
  match after with
  | Some last -> Stdlib.List.filter (fun one -> before last (fst one)) waiting
  | None -> waiting

(** val what_fits : int -> int -> ('a1 * int) list -> ('a1 * int) list **)

let what_fits limit empty waiting =
  Stdlib.List.filter (fun one -> (<=) ((+) empty (snd one)) limit) waiting

(** val fill : int -> int -> bool -> ('a1 * int) list -> 'a1 list **)

let fill limit =
  let rec fill0 limit0 used is_first = function
  | [] -> []
  | p :: rest ->
    let (one, size) = p in
    let total =
      (+) ((+) used size) (if is_first then 0 else Stdlib.Int.succ 0)
    in
    if (<=) total limit0 then one :: (fill0 limit0 total false rest) else []
  in fill0 limit

(** val page :
    ('a1 -> 'a1 -> bool) -> int -> int -> 'a1 option -> ('a1 * int) list ->
    'a1 list **)

let page before limit empty after waiting =
  fill limit empty true
    (still_to_list before after (what_fits limit empty waiting))
