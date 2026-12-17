
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

(** val fst : ('a1 * 'a2) -> 'a1 **)

let fst = function
| (x, _) -> x

(** val snd : ('a1 * 'a2) -> 'a2 **)

let snd = function
| (_, y) -> y



module Nat =
 struct
 end

(** val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list **)

let map f =
  let rec map0 = function
  | [] -> []
  | a :: l0 -> (f a) :: (map0 l0)
  in map0



(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

(** val forallb : ('a1 -> bool) -> 'a1 list -> bool **)

let forallb f =
  let rec forallb0 = function
  | [] -> true
  | a :: l0 -> (&&) (f a) (forallb0 l0)
  in forallb0

(** val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let filter f =
  let rec filter0 = function
  | [] -> []
  | x :: l0 -> if f x then x :: (filter0 l0) else filter0 l0
  in filter0

type wake =
| Commit
| Tick

(** val combine_wake : wake -> wake -> wake **)

let combine_wake left right =
  match left with
  | Commit -> right
  | Tick -> Tick

type word =
| Sized
| Unsized
| Unusable
| Overdue
| Quiet

type chain =
| Fresh
| Sized_only
| Other

(** val refused : word -> bool **)

let refused = function
| Sized -> true
| Unsized -> true
| Unusable -> false
| Overdue -> false
| Quiet -> false

(** val has_word : word -> bool **)

let has_word = function
| Sized -> true
| Unsized -> true
| Unusable -> true
| Overdue -> true
| Quiet -> false

(** val size_evidence : word -> bool **)

let size_evidence = function
| Sized -> true
| Unsized -> false
| Unusable -> false
| Overdue -> false
| Quiet -> true

(** val free_for_walk : ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let free_for_walk known slots =
  filter (fun s -> negb (known s)) slots

(** val all_refused : ('a1 -> bool) -> 'a1 list -> bool **)

let all_refused known slots = match slots with
| [] -> false
| _ :: _ -> forallb known slots

(** val refusal_marks : ('a1 * word) list -> 'a1 list **)

let refusal_marks votes =
  map fst (filter (fun vote -> refused (snd vote)) votes)

type disposition =
| Wait_for_tick
| Keep_place
| Keep_single
| Divide of chain

(** val descend : chain -> word list -> chain **)

let descend previous words =
  match previous with
  | Fresh -> if forallb size_evidence words then Sized_only else Other
  | Sized_only -> if forallb size_evidence words then Sized_only else Other
  | Other -> Other

(** val decide_unanswered :
    bool -> bool -> chain -> word list -> disposition **)

let decide_unanswered single fixed previous words =
  let spoke = existsb has_word words in
  if single
  then (match previous with
        | Fresh -> if (||) spoke fixed then Keep_single else Wait_for_tick
        | Sized_only -> Keep_single
        | Other -> Keep_single)
  else if spoke
       then Divide (descend previous words)
       else (match previous with
             | Fresh -> Wait_for_tick
             | Sized_only -> Keep_place
             | Other -> Keep_place)

(** val remember_size : chain -> bool **)

let remember_size = function
| Fresh -> false
| Sized_only -> true
| Other -> false

(** val rest_after :
    ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> 'a1 list option **)

let rest_after equal =
  let rec rest_after0 sent facts =
    match sent with
    | [] -> Some facts
    | x :: xs ->
      (match facts with
       | [] -> None
       | y :: ys -> if equal x y then rest_after0 xs ys else None)
  in rest_after0

(** val within : int option -> int -> bool **)

let within cap count =
  match cap with
  | Some n -> (<=) count n
  | None -> true

(** val take_request :
    ('a1 -> 'a1 -> bool) -> int option -> 'a1 list -> 'a1 list -> 'a1 list
    option **)

let take_request equal cap sent facts =
  match sent with
  | [] -> None
  | _ :: _ ->
    if within cap (List.length sent)
    then rest_after equal sent facts
    else None

(** val halves : 'a1 list -> 'a1 list * 'a1 list **)

let halves sent =
  let n = (fun n -> n / 2) (List.length sent) in
  ((List.take n sent), (List.drop n sent))

(** val in_pool : wake -> bool -> bool -> bool **)

let in_pool w placed quiet =
  (&&) (negb placed) (match w with
                      | Commit -> negb quiet
                      | Tick -> true)

(** val request_cap : bool -> int option -> 'a1 list -> int option **)

let request_cap as_is kept batch =
  if as_is then Some (List.length batch) else kept

(** val may_publish : ('a1 -> 'a1 -> bool) -> bool -> 'a1 -> 'a1 -> bool **)

let may_publish eq stopped issued current =
  if stopped then false else eq issued current

(** val lane_at_rest : ('a1 -> bool) -> ('a1 -> bool) -> 'a1 list -> bool **)

let lane_at_rest exhausted held slots = match slots with
| [] -> false
| _ :: _ -> forallb (fun s -> (||) (exhausted s) (held s)) slots
