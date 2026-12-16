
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

(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

(** val number : int -> int -> int **)

let number limit last =
  if (<) last limit then Stdlib.Int.succ last else Stdlib.Int.succ 0

(** val current : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> bool **)

let current same =
  same

type 'a change =
| Keep
| Start of 'a
| Cancel
| Replace of 'a

(** val follow :
    ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 option -> 'a1 change **)

let follow same before after =
  match before with
  | Some was ->
    (match after with
     | Some now -> if current same was now then Keep else Replace now
     | None -> Cancel)
  | None -> (match after with
             | Some now -> Start now
             | None -> Keep)

module Envelope =
 struct
  type ('q, 's) response =
  | Invalid
  | No_answer
  | Answer of 'q * 'q * 's

  (** val verified :
      ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> 'a2 list -> ('a1, 'a2)
      response -> bool **)

  let verified question slot issued = function
  | Invalid -> false
  | No_answer -> true
  | Answer (asked, echoed, source) ->
    (&&) (question asked echoed) (existsb (slot source) issued)

  type verdict =
  | Late
  | Reject
  | Deliver

  (** val route :
      ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> (unit -> bool) -> verdict **)

  let route same held returned check0 =
    if current same held returned
    then if check0 () then Deliver else Reject
    else Late
 end

module Refusal =
 struct
  (** val empty_read : ('a1 -> bool) -> 'a1 list -> bool **)

  let empty_read has_item units =
    negb (existsb has_item units)

  (** val missing : bool -> bool -> int -> int -> bool -> bool **)

  let missing same within units items whole =
    (&&) ((&&) ((&&) ((&&) same within) ((<) 0 units)) ((=) items 0)) whole

  (** val room :
      ('a1 -> bool) -> 'a1 -> 'a1 option -> bool -> bool -> bool * 'a1 option **)

  let room all_inputs issued now whole current0 =
    ((all_inputs issued),
      (match now with
       | Some lane ->
         if (&&) ((&&) whole current0) (all_inputs lane)
         then Some lane
         else None
       | None -> None))
 end

module Withdrawal =
 struct
  type 'id entry = 'id * int

  (** val record : 'a1 entry list -> 'a1 entry list -> 'a1 entry list **)

  let record pending batch =
    Stdlib.List.rev_append batch pending

  (** val chronological : 'a1 entry list -> 'a1 entry list **)

  let chronological =
    Stdlib.List.rev

  (** val fresh : 'a1 entry list -> bool **)

  let fresh = function
  | [] -> true
  | _ :: _ -> false

  (** val after_alone : 'a1 entry list -> bool -> bool **)

  let after_alone pending same_lane =
    (&&) (fresh pending) same_lane

  (** val insert : ('a1 -> int -> 'a2 -> 'a2) -> 'a2 -> 'a1 entry -> 'a2 **)

  let insert put m row =
    put (fst row) (snd row) m

  (** val index :
      'a2 -> ('a1 -> int -> 'a2 -> 'a2) -> 'a1 entry list -> 'a2 **)

  let index empty put rows =
    (fun f rows init -> Stdlib.List.fold_left f init rows) (insert put) rows
      empty

  (** val first_conflict :
      ('a1 -> 'a2 -> int option) -> 'a2 -> 'a1 list -> int option **)

  let first_conflict get =
    let rec first_conflict0 m = function
    | [] -> None
    | id :: tail ->
      (match get id m with
       | Some n -> Some n
       | None -> first_conflict0 m tail)
    in first_conflict0
 end

module Personal =
 struct
  type 'id key =
  | Unit of int
  | Claim of 'id

  type 'id proposal =
  | Scoped of 'id * int * 'id * 'id
  | Ordinary of 'id * int list
  | Confirmation of int list
  | Unattributed

  type verdict =
  | Accept
  | Reserved
  | Withdrawn of int

  (** val reserve :
      'a2 -> ('a1 key -> 'a2 -> 'a2) -> 'a2 option -> 'a1 proposal -> 'a2
      option **)

  let reserve empty put s = function
  | Scoped (_, offset, original, stored) ->
    let b = match s with
            | Some b -> b
            | None -> empty in
    Some (put (Unit offset) (put (Claim original) (put (Claim stored) b)))
  | Ordinary (_, _) -> s
  | Confirmation _ -> s
  | Unattributed -> s

  (** val collect :
      'a2 -> ('a1 key -> 'a2 -> 'a2) -> 'a1 proposal list -> 'a2 option **)

  let collect empty put ps =
    (fun f rows init -> Stdlib.List.fold_left f init rows)
      (reserve empty put) ps None

  (** val reserved :
      ('a1 key -> 'a2 -> bool) -> 'a2 option -> 'a1 key -> bool **)

  let reserved mem s k =
    match s with
    | Some bag -> mem k bag
    | None -> false

  (** val guarded : 'a1 option -> bool **)

  let guarded = function
  | Some _ -> true
  | None -> false

  (** val judge :
      ('a1 key -> 'a2 -> bool) -> ('a1 -> int option) -> 'a2 option -> 'a1
      proposal -> verdict **)

  let judge mem removed s p =
    let reads = fun offsets ->
      existsb (fun n -> reserved mem s (Unit n)) offsets
    in
    (match p with
     | Scoped (id, _, _, _) ->
       (match removed id with
        | Some n -> Withdrawn n
        | None -> Accept)
     | Ordinary (id, cited) ->
       if (||) (reserved mem s (Claim id)) (reads cited)
       then Reserved
       else Accept
     | Confirmation cited -> if reads cited then Reserved else Accept
     | Unattributed -> if guarded s then Reserved else Accept)

  (** val publish : 'a1 option -> 'a2 option -> 'a2 option **)

  let publish s body =
    if guarded s then None else body
 end

module Settlement =
 struct
  type ('op, 'credit, 'fact) result =
  | Ready of 'credit * 'fact list
  | Retry of 'op * int

  (** val scan :
      ('a2 -> 'a1 -> 'a2 * 'a3 option) -> ('a3 -> int option) -> 'a1 list ->
      'a2 -> 'a3 list -> ('a1, 'a2, 'a3) result **)

  let scan emit removed =
    let rec scan0 live credit rev_added =
      match live with
      | [] -> Ready (credit, (Stdlib.List.rev rev_added))
      | op :: tail ->
        let (next, candidate) = emit credit op in
        (match candidate with
         | Some fact ->
           (match removed fact with
            | Some n -> Retry (op, n)
            | None -> scan0 tail next (fact :: rev_added))
         | None -> scan0 tail next rev_added)
    in scan0

  (** val build :
      ('a2 -> 'a1 -> 'a2 * 'a3 option) -> ('a3 -> int option) -> 'a1 list ->
      'a2 -> ('a1, 'a2, 'a3) result **)

  let build emit removed live credit =
    scan emit removed live credit []

  (** val check :
      ('a1 -> 'a2 -> int option) -> ('a3 -> 'a1) -> 'a1 Withdrawal.entry list
      -> 'a2 -> 'a3 -> int option **)

  let check get key0 rows m =
    match rows with
    | [] -> (fun _ -> None)
    | _ :: _ -> (fun f -> get (key0 f) m)

  (** val prepare :
      'a2 -> ('a1 -> int -> 'a2 -> 'a2) -> ('a1 -> 'a2 -> int option) -> ('a3
      -> 'a1) -> 'a1 Withdrawal.entry list -> 'a2 * ('a3 -> int option) **)

  let prepare empty put get key0 rows =
    let m = Withdrawal.index empty put rows in (m, (check get key0 rows m))
 end
