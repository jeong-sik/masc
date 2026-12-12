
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

  let route same held returned check =
    if current same held returned
    then if check () then Deliver else Reject
    else Late
 end

module Refusal =
 struct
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
