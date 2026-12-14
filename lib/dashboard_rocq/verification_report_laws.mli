
val fst : ('a1 * 'a2) -> 'a1

val snd : ('a1 * 'a2) -> 'a2



module Nat :
 sig
 end

type 'text descriptor = { suite_name : 'text; logical_name : 'text;
                          proof_path : 'text; extraction_path : 'text;
                          listed : int }

type 'text observation =
| Source_unreadable
| Inventory_drift
| Digest_drift
| Compared of 'text option

type failure =
| Bad_report
| Different_inventory
| Unreadable
| Different_inputs

type 'suite verdict =
| Reject of failure
| Accept of ('suite * int) list

val agrees : ('a1 -> 'a1 -> bool) -> 'a1 descriptor -> 'a1 descriptor -> bool

type 'text row = 'text descriptor * int

val valid : int -> 'a1 row -> bool

val align :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a1 descriptor) -> int -> 'a2 list -> 'a1
  row list -> ('a2 * int) list -> 'a2 verdict

val settle :
  ('a1 -> 'a1 -> bool) -> 'a1 -> ('a2 * int) list -> 'a1 observation -> 'a2
  verdict

val review :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a1 descriptor) -> int -> 'a2 list -> 'a1
  row list -> 'a1 -> (unit -> 'a1 observation) -> 'a2 verdict

module Publication :
 sig
  val prepare :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a1 descriptor) -> int -> 'a2 list -> 'a1
    row list -> 'a2 verdict

  val finish :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a2 * int) list -> 'a1 option -> (unit ->
    'a1 observation) -> 'a2 verdict
 end

module Refresh :
 sig
  type ('generation, 'topics, 'failure) event =
  | Armed of 'generation * bool
  | Batch of 'topics * bool
  | Lost
  | Failed of 'failure

  type ('generation, 'topics, 'failure) action =
  | Listen of 'generation * 'topics
  | Rebind
  | Retry of 'failure

  val decide :
    'a2 -> 'a1 option -> ('a1, 'a2, 'a3) event -> ('a1, 'a2, 'a3) action
 end

module Reply :
 sig
  val accepts : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 -> bool
 end
