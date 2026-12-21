
val negb : bool -> bool

val app : 'a1 list -> 'a1 list -> 'a1 list

module Nat :
 sig
 end

val concat : 'a1 list list -> 'a1 list

val flat_map : ('a1 -> 'a2 list) -> 'a1 list -> 'a2 list

val find : ('a1 -> bool) -> 'a1 list -> 'a1 option

type kind =
| Constraint
| Preference
| Decision
| Lesson
| Commitment

type scope =
| Keeper_wide
| Actor of int

type binding =
| Standing
| Until_ends of int

type status =
| Active
| Superseded of int * int
| Retracted of int

type source_state =
| Open
| Ended
| Unreadable

type evidence = { row : int; private_to : int option }

type item = { kid : int; kkind : kind; kscope : scope; kbind : binding;
              kbytes : int; kevidence : evidence list; kstatus : status }

type store = { next_id : int; answers : int; read_to : int; items : item list }

val scope_eqb : scope -> scope -> bool

val is_active : item -> bool

val core_kind : kind -> bool

val standing : binding -> bool

val source_live : (int -> source_state) -> binding -> bool

val in_effect : (int -> source_state) -> item -> bool

val in_core : scope -> item -> bool

val bytes : item list -> int

val bucket : scope -> item list -> int

val grows_past : (scope -> int) -> item list -> item list -> bool

val evidence_fits : scope -> evidence list -> bool

val distinct : int list -> bool

val find_item : int -> item list -> item option

type question = { shown : int list; units : evidence list; upto : int }

type guards = { g_shown : bool; g_evidence : bool; g_active : bool;
                g_source : bool; g_privacy : bool; g_capacity : bool }

val strict : guards

type refusal =
| Not_shown of int
| Unknown of int
| Not_active of int
| Source_ended of int
| Source_unreadable of int
| No_evidence
| Evidence_outside_question
| Wider_than_question
| Binding_ended
| Binding_unreadable
| Core_full

type op =
| Create of kind * scope * binding * int * int list
| Confirm of int * int list
| Revise of int * int * int list
| Merge of int list * kind * scope * binding * int * int list
| Retract of int

type outcome =
| Committed of store
| Rejected of refusal

type usable =
| Found of item
| Unusable of refusal

type gathered =
| Gathered of item list
| Stopped of refusal

type cited =
| Cited of evidence list
| Uncited of refusal

type plan =
| Write of bool * item list
| Refuse of refusal

val known : question -> int -> bool

val resolve : question -> int -> evidence

val cite : guards -> question -> int list -> cited

val domain : question -> item list -> int list

val within : int list -> scope -> bool

val target :
  guards -> bool -> (int -> source_state) -> question -> item list -> int ->
  usable

val gather :
  guards -> (int -> source_state) -> question -> item list -> int list ->
  gathered

val update_ids : int list -> (item -> item) -> item list -> item list

val with_status : status -> item -> item

val with_evidence : evidence list -> item -> item

val with_text : int -> evidence list -> item -> item

val binding_closed : (int -> source_state) -> binding -> refusal option

val plan_op :
  guards -> (int -> source_state) -> question -> store -> op -> plan

val settle : guards -> (scope -> int) -> store -> bool -> item list -> outcome

val apply_op :
  guards -> (scope -> int) -> (int -> source_state) -> question -> store ->
  op -> outcome

val run :
  guards -> (scope -> int) -> (int -> source_state) -> question -> int ->
  store -> op list -> store * (int * refusal) list

val commit_answer :
  (scope -> int) -> (int -> source_state) -> question -> store -> op list ->
  store * (int * refusal) list

type audience =
| Shared
| Alone_with of int

type context = { heard_by : audience; works : int list }

val admits : context -> scope -> bool

val core_item : (int -> source_state) -> context -> item -> bool

val other_item : (int -> source_state) -> context -> item -> bool

val bound_here : context -> item -> bool

val first_seen : int list -> int list -> int list

val lookup : int list -> item list -> item list

val take_bytes : int -> item list -> item list

val recall :
  (int -> source_state) -> context -> store -> int list -> int -> item list

val valid : store -> bool
