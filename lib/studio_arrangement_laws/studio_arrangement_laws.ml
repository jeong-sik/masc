
(** val fst : ('a1 * 'a2) -> 'a1 **)

let fst = function
| (x, _) -> x

(** val snd : ('a1 * 'a2) -> 'a2 **)

let snd = function
| (_, y) -> y



module Nat =
 struct
 end

type caller =
| A_keeper
| Somebody_else

type sharing =
| Shared
| Not_shared
| Cannot_read

type entry =
| Comes_in
| Stays_out
| Nobody_can_tell

(** val enters : caller -> sharing -> entry **)

let enters who listed =
  match who with
  | A_keeper ->
    (match listed with
     | Shared -> Comes_in
     | Not_shared -> Stays_out
     | Cannot_read -> Nobody_can_tell)
  | Somebody_else -> Stays_out

type outcome =
| Done
| Nothing_happened
| Nobody_knows

type doing =
| Only_reads
| May_change

type came_back =
| Said_done
| Said_not_done
| Said_unsure
| Said_nothing

(** val told : doing -> came_back -> bool -> outcome **)

let told what said fits =
  let unheard =
    match what with
    | Only_reads -> Nothing_happened
    | May_change -> Nobody_knows
  in
  (match said with
   | Said_done -> if fits then Done else unheard
   | Said_not_done -> Nothing_happened
   | Said_unsure -> unheard
   | Said_nothing -> unheard)

type ('phrase, 'revision) progress =
| Requested
| Proposed of 'phrase
| Applying of 'phrase
| Applied of 'phrase * 'revision
| Let_go of 'phrase option

type refusal =
| Another_selection
| Nothing_selected
| Nothing_there
| Not_asked_of_you
| No_longer_waiting
| Outside_the_range
| On_its_way
| Nothing_to_save

type turn =
| First_time
| Again

type ('phrase, 'revision) step =
| Say
| Keep of ('phrase, 'revision) progress
| Keep_once_checked of ('phrase, 'revision) progress
| Set_out of ('phrase, 'revision) progress * turn
| Refuse of refusal

(** val new_request :
    ('a1 -> 'a1 -> bool) -> ('a1 -> int * int) -> ('a1 * ('a2, 'a3) progress)
    option -> 'a1 -> ('a2, 'a3) step **)

let new_request same_selection range_of held asked =
  match held with
  | Some p ->
    let (before, _) = p in
    if same_selection before asked then Say else Refuse Another_selection
  | None ->
    if (<) (fst (range_of asked)) (snd (range_of asked))
    then Keep_once_checked Requested
    else Refuse Nothing_selected

(** val inside : (int * int) -> (int * int) list -> bool **)

let inside range notes =
  Stdlib.List.for_all (fun note ->
    (&&) ((<=) (fst range) (fst note))
      ((<=) ((+) (fst note) (snd note)) (snd range))) notes

(** val keeper_reads :
    ('a4 -> 'a4 -> bool) -> ('a1 -> 'a4) -> 'a4 -> ('a1 * ('a2, 'a3) progress)
    option -> ('a2, 'a3) step **)

let keeper_reads same_name asked_of who = function
| Some p ->
  let (selected, _) = p in
  if same_name (asked_of selected) who then Say else Refuse Not_asked_of_you
| None -> Refuse Not_asked_of_you

(** val hand_in :
    ('a2 -> 'a2 -> bool) -> ('a4 -> 'a4 -> bool) -> ('a1 -> 'a4) -> ('a1 ->
    int * int) -> ('a2 -> (int * int) list) -> 'a4 -> ('a1 * ('a2, 'a3)
    progress) option -> 'a2 -> ('a2, 'a3) step **)

let hand_in same_phrase same_name asked_of range_of notes_of who held what =
  match held with
  | Some p ->
    let (selected, now) = p in
    if same_name (asked_of selected) who
    then (match now with
          | Requested ->
            if inside (range_of selected) (notes_of what)
            then Keep_once_checked (Proposed what)
            else Refuse Outside_the_range
          | Proposed before ->
            if same_phrase before what then Say else Refuse No_longer_waiting
          | Applying before ->
            if same_phrase before what then Say else Refuse No_longer_waiting
          | Applied (before, _) ->
            if same_phrase before what then Say else Refuse No_longer_waiting
          | Let_go _ -> Refuse No_longer_waiting)
    else Refuse Not_asked_of_you
  | None -> Refuse Not_asked_of_you

(** val let_it_go : ('a1 * ('a2, 'a3) progress) option -> ('a2, 'a3) step **)

let let_it_go = function
| Some p ->
  let (_, now) = p in
  (match now with
   | Requested -> Keep (Let_go None)
   | Proposed what -> Keep (Let_go (Some what))
   | Applying _ -> Refuse On_its_way
   | Applied (_, _) -> Refuse On_its_way
   | Let_go _ -> Say)
| None -> Refuse Nothing_there

(** val save_it : ('a1 * ('a2, 'a3) progress) option -> ('a2, 'a3) step **)

let save_it = function
| Some p ->
  let (_, now) = p in
  (match now with
   | Requested -> Refuse Nothing_to_save
   | Proposed what -> Set_out ((Applying what), First_time)
   | Applying what -> Set_out ((Applying what), Again)
   | Applied (_, _) -> Say
   | Let_go _ -> Refuse Nothing_to_save)
| None -> Refuse Nothing_there

type 'phrase go =
| Send of 'phrase
| It_is_saved
| It_may_be_saved
| It_changed

(** val go_ahead : bool -> ('a1, 'a2) progress -> 'a1 go **)

let go_ahead mine = function
| Requested -> It_changed
| Proposed _ -> It_changed
| Applying what -> if mine then Send what else It_may_be_saved
| Applied (_, _) -> It_is_saved
| Let_go _ -> It_changed

type 'revision heard =
| Saved_as of 'revision
| Can_never_be_saved
| Was_not_saved
| No_answer

(** val after_saving :
    turn -> 'a1 -> 'a2 heard -> ('a1, 'a2) progress * outcome **)

let after_saving which what = function
| Saved_as number -> ((Applied (what, number)), Done)
| Can_never_be_saved -> ((Proposed what), Nothing_happened)
| Was_not_saved ->
  (match which with
   | First_time -> ((Proposed what), Nothing_happened)
   | Again -> ((Applying what), Nobody_knows))
| No_answer -> ((Applying what), Nobody_knows)

(** val total : int list -> int **)

let rec total = function
| [] -> 0
| one :: rest -> (+) one (total rest)

(** val take : int -> int list -> int * int **)

let rec take room = function
| [] -> (0, room)
| one :: rest ->
  if (<=) one room
  then let (many, spare) =
         take ((fun x y -> if x <= y then 0 else x - y) room one) rest
       in
       ((Stdlib.Int.succ many), spare)
  else (0, room)

(** val firsts : int list list -> int **)

let rec firsts = function
| [] -> 0
| sizes :: rest ->
  (+) (match sizes with
       | [] -> 0
       | one :: _ -> one) (firsts rest)

(** val fill : int -> int list list -> int list **)

let rec fill room = function
| [] -> []
| sizes :: rest ->
  (match sizes with
   | [] -> 0 :: (fill room rest)
   | _ :: more ->
     let (many, spare) = take room more in
     (Stdlib.Int.succ many) :: (fill spare rest))

(** val share : int -> int list list -> int list option **)

let share room lists =
  if (<=) (firsts lists) room
  then Some
         (fill
           ((fun x y -> if x <= y then 0 else x - y) room (firsts lists))
           lists)
  else None

(** val widest : int list -> int **)

let rec widest = function
| [] -> 0
| one :: rest -> Stdlib.Int.max one (widest rest)

(** val carries : int -> int list list -> bool **)

let carries room lists =
  (<=) (total (Stdlib.List.map widest lists)) room
