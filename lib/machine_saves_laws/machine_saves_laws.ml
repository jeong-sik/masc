
(** val sub : int -> int -> int **)

let rec sub n m =
  (fun z s n -> if n <= 0 then z () else s (n - 1))
    (fun _ -> n)
    (fun k ->
    (fun z s n -> if n <= 0 then z () else s (n - 1))
      (fun _ -> n)
      (fun l -> sub k l)
      m)
    n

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

type 'text word =
| Slot
| Cursor
| Limit
| Beside_a_slot of 'text
| Unknown_word of 'text

type 'text refusal =
| Pages_a_list
| Goes_with_a_slot of 'text
| Not_of_a_restore of 'text
| Not_of_a_list of 'text
| Not_of_a_delete of 'text word
| Not_of_a_save of 'text word
| Names_nothing
| Names_several

type ('text, 'value) restore_asked =
| Restores of 'value
| Lists of 'value option * 'value option
| Restore_refused of 'text refusal

type ('text, 'value) delete_asked =
| Deletes of 'value
| Delete_refused of 'text refusal

type ('text, 'value) save_asked =
| Saves_as of 'value option
| Save_refused of 'text refusal

(** val value_of :
    ('a1 word -> bool) -> ('a1 word * 'a2) list -> 'a2 option **)

let value_of wanted =
  let rec value_of0 wanted0 = function
  | [] -> None
  | p :: rest ->
    let (one, its) = p in
    if wanted0 one then Some its else value_of0 wanted0 rest
  in value_of0 wanted

(** val is_slot : 'a1 word -> bool **)

let is_slot = function
| Slot -> true
| Cursor -> false
| Limit -> false
| Beside_a_slot _ -> false
| Unknown_word _ -> false

(** val is_cursor : 'a1 word -> bool **)

let is_cursor = function
| Slot -> false
| Cursor -> true
| Limit -> false
| Beside_a_slot _ -> false
| Unknown_word _ -> false

(** val is_limit : 'a1 word -> bool **)

let is_limit = function
| Slot -> false
| Cursor -> false
| Limit -> true
| Beside_a_slot _ -> false
| Unknown_word _ -> false

(** val first_refused :
    ('a1 word -> 'a1 refusal option) -> ('a1 word * 'a2) list -> 'a1 refusal
    option **)

let first_refused stray =
  let rec first_refused0 stray0 = function
  | [] -> None
  | p :: rest ->
    let (one, _) = p in
    (match stray0 one with
     | Some why -> Some why
     | None -> first_refused0 stray0 rest)
  in first_refused0 stray

(** val stray_in_a_restore : 'a1 word -> 'a1 refusal option **)

let stray_in_a_restore = function
| Slot -> None
| Cursor -> Some Pages_a_list
| Limit -> Some Pages_a_list
| Beside_a_slot _ -> None
| Unknown_word which -> Some (Not_of_a_restore which)

(** val stray_in_a_list : 'a1 word -> 'a1 refusal option **)

let stray_in_a_list = function
| Slot -> None
| Cursor -> None
| Limit -> None
| Beside_a_slot which -> Some (Goes_with_a_slot which)
| Unknown_word which -> Some (Not_of_a_list which)

(** val stray_in_a_delete : 'a1 word -> 'a1 refusal option **)

let stray_in_a_delete one = match one with
| Slot -> None
| Cursor -> Some (Not_of_a_delete one)
| Limit -> Some (Not_of_a_delete one)
| Beside_a_slot _ -> Some (Not_of_a_delete one)
| Unknown_word _ -> Some (Not_of_a_delete one)

(** val stray_in_a_save : 'a1 word -> 'a1 refusal option **)

let stray_in_a_save one = match one with
| Slot -> None
| Cursor -> Some (Not_of_a_save one)
| Limit -> Some (Not_of_a_save one)
| Beside_a_slot _ -> Some (Not_of_a_save one)
| Unknown_word _ -> Some (Not_of_a_save one)

(** val restore_call : ('a1 word * 'a2) list -> ('a1, 'a2) restore_asked **)

let restore_call words =
  match value_of is_slot words with
  | Some named ->
    (match first_refused stray_in_a_restore words with
     | Some why -> Restore_refused why
     | None -> Restores named)
  | None ->
    (match first_refused stray_in_a_list words with
     | Some why -> Restore_refused why
     | None -> Lists ((value_of is_cursor words), (value_of is_limit words)))

(** val delete_call : ('a1 word * 'a2) list -> ('a1, 'a2) delete_asked **)

let delete_call words =
  match first_refused stray_in_a_delete words with
  | Some why -> Delete_refused why
  | None ->
    (match words with
     | [] -> Delete_refused Names_nothing
     | p :: l ->
       let (_, named) = p in
       (match l with
        | [] -> Deletes named
        | _ :: _ -> Delete_refused Names_several))

(** val save_call : ('a1 word * 'a2) list -> ('a1, 'a2) save_asked **)

let save_call words =
  match first_refused stray_in_a_save words with
  | Some why -> Save_refused why
  | None ->
    (match words with
     | [] -> Saves_as None
     | p :: l ->
       let (_, named) = p in
       (match l with
        | [] -> Saves_as (Some named)
        | _ :: _ -> Save_refused Names_several))

type 'reason counted =
| Counted of int
| Not_counted of 'reason

type 'reason room =
| Fits
| Is_full of int * int
| Cannot_tell of 'reason

(** val room_for : bool -> int -> (unit -> 'a1 counted) -> 'a1 room **)

let room_for there cap count =
  if there
  then Fits
  else (match count () with
        | Counted kept ->
          ((fun z s n -> if n <= 0 then z () else s (n - 1))
             (fun _ -> Fits)
             (fun more -> Is_full (kept, (Stdlib.Int.succ
             more)))
             (sub (Stdlib.Int.succ kept) cap))
        | Not_counted why -> Cannot_tell why)

(** val callers_own :
    ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 -> 'a1 option **)

let callers_own same own chosen =
  if existsb (same chosen) own then None else Some chosen

(** val counting :
    ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> 'a1 list **)

let counting same own files =
  filter (fun one ->
    match callers_own same own one with
    | Some _ -> true
    | None -> false) files

(** val first_of :
    ('a1 -> 'a2) -> ('a2 -> 'a2 -> bool) -> 'a1 list -> 'a1 option **)

let first_of place_of before =
  let rec first_of0 = function
  | [] -> None
  | one :: rest ->
    (match first_of0 rest with
     | Some other ->
       if before (place_of other) (place_of one) then Some other else Some one
     | None -> Some one)
  in first_of0

(** val later :
    ('a1 -> 'a2) -> ('a2 -> 'a2 -> bool) -> 'a2 option -> 'a1 list -> 'a1 list **)

let later place_of before from rows =
  match from with
  | Some here -> filter (fun one -> before here (place_of one)) rows
  | None -> rows

(** val next_rows :
    ('a1 -> 'a2) -> ('a2 -> 'a2 -> bool) -> int -> 'a2 option -> 'a1 list ->
    'a1 list * 'a2 option **)

let next_rows place_of before =
  let rec next_rows0 at_most last rows =
    match first_of place_of before rows with
    | Some one ->
      ((fun z s n -> if n <= 0 then z () else s (n - 1))
         (fun _ -> ([], last))
         (fun fewer ->
         let here = place_of one in
         let (shown, next) =
           next_rows0 fewer (Some here)
             (later place_of before (Some here) rows)
         in
         ((one :: shown), next))
         at_most)
    | None -> ([], None)
  in next_rows0

(** val page :
    ('a1 -> 'a2) -> ('a2 -> 'a2 -> bool) -> 'a2 option -> int -> 'a1 list ->
    'a1 list * 'a2 option **)

let page place_of before from at_most rows =
  next_rows place_of before at_most None (later place_of before from rows)
