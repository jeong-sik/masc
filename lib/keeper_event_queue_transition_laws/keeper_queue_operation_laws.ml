
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

type issuer =
| Operator
| Scheduled
| Turn

type action =
| Cancel
| Transfer
| Acknowledge
| Complete

(** val accepts : issuer -> action -> bool -> bool **)

let accepts who what address =
  match who with
  | Operator ->
    (match what with
     | Cancel -> true
     | Transfer -> true
     | Acknowledge -> true
     | Complete -> false)
  | Scheduled ->
    (match what with
     | Cancel -> address
     | Transfer -> false
     | Acknowledge -> false
     | Complete -> false)
  | Turn ->
    (match what with
     | Cancel -> false
     | Transfer -> false
     | Acknowledge -> false
     | Complete -> address)

(** val keep : issuer -> bool **)

let keep = function
| Operator -> true
| Scheduled -> false
| Turn -> false

(** val available : issuer -> bool -> bool **)

let available owner evicted =
  match owner with
  | Operator -> negb evicted
  | Scheduled -> false
  | Turn -> false

(** val retired : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> bool **)

let retired eqb key entries =
  existsb (eqb key) entries

module PausedAck =
 struct
  type ('r, 'e) delivery =
  | Fresh of 'r
  | Replayed of 'r
  | Incomplete of 'e

  (** val reconcile :
      ('a1 -> bool) -> ('a1 -> bool) -> 'a2 -> (unit -> ('a1, 'a2) delivery)
      -> ('a1 -> 'a2 option) -> 'a1 option -> ('a1, 'a2) delivery **)

  let reconcile same_time waiting mismatch start publish = function
  | Some r ->
    if same_time r
    then if waiting r
         then (match publish r with
               | Some e -> Incomplete e
               | None -> Replayed r)
         else Replayed r
    else Incomplete mismatch
  | None -> start ()
 end
