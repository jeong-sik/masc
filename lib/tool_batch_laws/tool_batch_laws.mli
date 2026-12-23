
val fst : ('a1 * 'a2) -> 'a1

val snd : ('a1 * 'a2) -> 'a2



module Nat :
 sig
 end

type execution_mode =
| Concurrent
| Serial

type ('a, 'r) scoped_node = { local_index : int; value : 'a;
                              predecessors : int list; batch_offset : 
                              int; node_scopes : 'r list }

type ('a, 'r) scoped_group = { nodes : ('a, 'r) scoped_node list;
                               batch_sizes : (int * int) list }

type ('a, 'r) execution_batch =
| Concurrent_batch of 'a list
| Serial_batch of 'a
| Scoped_batch of ('a, 'r) scoped_group

type ('a, 'r) plan =
| Plan_admitted of ('a, 'r) execution_batch list
| Rejected_terminal_mix of 'a list

val conflicts_with : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> bool

val scopes_conflict : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> bool

val collect_edge :
  ('a2 -> 'a2 -> bool) -> 'a2 list -> (int list * int) -> ('a1, 'a2)
  scoped_node -> int list * int

val collect_edges :
  ('a2 -> 'a2 -> bool) -> 'a2 list -> ('a1, 'a2) scoped_node list -> int list
  -> int -> int list * int

val make_node_rev :
  ('a2 -> 'a2 -> bool) -> int -> ('a1 * 'a2 list) -> ('a1, 'a2) scoped_node
  list -> ('a1, 'a2) scoped_node

val build_nodes_rev :
  ('a2 -> 'a2 -> bool) -> int -> ('a1, 'a2) scoped_node list -> ('a1 * 'a2
  list) list -> ('a1, 'a2) scoped_node list

val max_offset : ('a1, 'a2) scoped_node list -> int

val count_offset : int -> ('a1, 'a2) scoped_node list -> int

module Slots :
 sig
  type 'x t =
  | Empty
  | Branch of int * 'x * 'x t * 'x t

  val get : 'a1 -> int -> int -> 'a1 t -> 'a1

  val change : 'a1 -> int -> int -> ('a1 -> 'a1) -> 'a1 t -> 'a1 t
 end

module Posting :
 sig
  val push :
    ('a1, 'a2) scoped_node -> ('a1, 'a2) scoped_node list -> ('a1, 'a2)
    scoped_node list

  val record :
    ('a1, 'a2) scoped_node -> int list -> ('a1, 'a2) scoped_node list Slots.t
    -> ('a1, 'a2) scoped_node list Slots.t

  val subsumes :
    ('a1, 'a2) scoped_node list -> ('a1, 'a2) scoped_node list -> bool

  val union_rev :
    ('a1, 'a2) scoped_node list -> ('a1, 'a2) scoped_node list -> ('a1, 'a2)
    scoped_node list -> ('a1, 'a2) scoped_node list

  val combine :
    ('a1, 'a2) scoped_node list -> ('a1, 'a2) scoped_node list -> ('a1, 'a2)
    scoped_node list

  val carry :
    ('a1, 'a2) scoped_node list -> ('a1, 'a2) scoped_node list list -> ('a1,
    'a2) scoped_node list list

  val enqueue :
    ('a1, 'a2) scoped_node list Slots.t -> ('a1, 'a2) scoped_node list list
    -> int -> ('a1, 'a2) scoped_node list list

  val drain :
    ('a1, 'a2) scoped_node list list -> ('a1, 'a2) scoped_node list -> ('a1,
    'a2) scoped_node list

  val gather_runs :
    int list -> ('a1, 'a2) scoped_node list Slots.t -> ('a1, 'a2) scoped_node
    list

  val active :
    int list -> ('a1, 'a2) scoped_node list Slots.t -> bool Slots.t -> int
    list -> int list

  val gather :
    int list -> ('a1, 'a2) scoped_node list Slots.t -> ('a1, 'a2) scoped_node
    list
 end

val count_wave : int Slots.t -> ('a1, 'a2) scoped_node -> int Slots.t

val count_runs :
  ('a1, 'a2) scoped_node list -> int -> int -> (int * int) list ->
  (int * int) list option

val compute_batch_sizes : ('a1, 'a2) scoped_node list -> (int * int) list

val build_scoped_group :
  ('a2 -> 'a2 -> bool) -> ('a1 * 'a2 list) list -> ('a1, 'a2) scoped_group

val keys_of : ('a1 -> int list) -> 'a1 list -> int list

val posted : ('a2 -> int list) -> ('a1, 'a2) scoped_node -> int list

val candidates :
  ('a2 -> int list) -> 'a2 list -> ('a1, 'a2) scoped_node list Slots.t ->
  ('a1, 'a2) scoped_node list

val build_indexed :
  ('a2 -> 'a2 -> bool) -> ('a2 -> int list) -> ('a2 -> int list) -> int ->
  ('a1, 'a2) scoped_node list -> ('a1, 'a2) scoped_node list Slots.t ->
  ('a1 * 'a2 list) list -> ('a1, 'a2) scoped_node list

val build_indexed_group :
  ('a2 -> 'a2 -> bool) -> ('a2 -> int list) -> ('a2 -> int list) ->
  ('a1 * 'a2 list) list -> ('a1, 'a2) scoped_group

module Resource :
 sig
  type access =
  | Read
  | Write

  type relation =
  | Occupant
  | Descendant

  type ('r, 'i) model = { writes : ('r -> bool); occupied : ('r -> 'i);
                          ancestors : ('r -> 'i list);
                          same : ('i -> 'i -> bool); family : ('i -> int);
                          slot : (access -> relation -> 'i -> int) }

  val writes : ('a1, 'a2) model -> 'a1 -> bool

  val occupied : ('a1, 'a2) model -> 'a1 -> 'a2

  val ancestors : ('a1, 'a2) model -> 'a1 -> 'a2 list

  val same : ('a1, 'a2) model -> 'a2 -> 'a2 -> bool

  val family : ('a1, 'a2) model -> 'a2 -> int

  val slot : ('a1, 'a2) model -> access -> relation -> 'a2 -> int

  val claims_conflict :
    ('a1 -> bool) -> ('a1 -> 'a2) -> ('a1 -> 'a2 list) -> ('a2 -> 'a2 ->
    bool) -> 'a1 -> 'a1 -> bool

  val read_nodes :
    int -> ('a1, 'a2) scoped_node list -> ('a1 * 'a2 list) list -> ('a1, 'a2)
    scoped_node list

  val conflict : ('a1, 'a2) model -> 'a1 -> 'a1 -> bool

  val access_of : ('a1, 'a2) model -> 'a1 -> access

  val publish : ('a1, 'a2) model -> 'a1 -> int list

  val probe : ('a1, 'a2) model -> access -> 'a1 -> int list

  val request : ('a1, 'a2) model -> 'a1 -> int list

  val readers : ('a1, 'a2) model -> 'a1 list -> bool

  val same_primary_writer :
    ('a1, 'a2) model -> 'a1 -> ('a3 * 'a1 list) -> bool

  val common_writer : ('a1, 'a2) model -> ('a3 * 'a1 list) list -> bool

  val single_claim : 'a1 list -> bool

  val linear_pair : ('a2 * 'a1 list) list -> bool

  val mark : ('a1, 'a2) model -> bool Slots.t -> 'a1 -> bool Slots.t

  val observe :
    ('a1, 'a2) model -> bool Slots.t -> ('a3 * 'a1 list) -> bool Slots.t

  val visible : ('a1, 'a2) model -> bool Slots.t -> 'a2 -> bool

  val restricted : ('a1, 'a2) model -> bool Slots.t -> ('a1, 'a2) model

  val has_ancestors : ('a1, 'a2) model -> ('a3 * 'a1 list) list -> bool

  val indexed :
    ('a1, 'a2) model -> ('a3 * 'a1 list) list -> ('a3, 'a1) scoped_group

  val group :
    ('a1, 'a2) model -> ('a3 * 'a1 list) list -> ('a3, 'a1) scoped_group
 end

val take_scoped :
  ('a1 -> 'a2 list option) -> 'a1 list -> ('a1 * 'a2 list) list * 'a1 list

val take_concurrent :
  ('a1 -> 'a2 list option) -> ('a1 -> execution_mode) -> 'a1 list -> 'a1
  list * 'a1 list

val partition_batches :
  (('a1 * 'a2 list) list -> ('a1, 'a2) scoped_group) -> ('a1 -> 'a2 list
  option) -> ('a1 -> execution_mode) -> int -> 'a1 list -> ('a1, 'a2)
  execution_batch list

val execution_batches_fuel :
  ('a2 -> 'a2 -> bool) -> ('a1 -> 'a2 list option) -> ('a1 -> execution_mode)
  -> int -> 'a1 list -> ('a1, 'a2) execution_batch list

val execution_batches :
  ('a2 -> 'a2 -> bool) -> ('a1 -> 'a2 list option) -> ('a1 -> execution_mode)
  -> 'a1 list -> ('a1, 'a2) execution_batch list

val terminal_count : ('a1 -> bool) -> 'a1 list -> int

type 'a admission =
| Ordinary_calls of 'a list
| Isolated_terminal of 'a
| Refused_mix of 'a list

val terminal_admission : ('a1 -> bool) -> 'a1 list -> 'a1 admission

val plan_using :
  (('a1 * 'a2 list) list -> ('a1, 'a2) scoped_group) -> ('a1 -> 'a2 list
  option) -> ('a1 -> execution_mode) -> 'a1 admission -> ('a1, 'a2) plan

val plan_admission :
  ('a2 -> 'a2 -> bool) -> ('a1 -> 'a2 list option) -> ('a1 -> execution_mode)
  -> 'a1 admission -> ('a1, 'a2) plan

val plan_resources :
  ('a2, 'a3) Resource.model -> ('a1 -> 'a2 list option) -> ('a1 ->
  execution_mode) -> 'a1 admission -> ('a1, 'a2) plan

val create :
  ('a2 -> 'a2 -> bool) -> ('a1 -> bool) -> ('a1 -> 'a2 list option) -> ('a1
  -> execution_mode) -> 'a1 list -> ('a1, 'a2) plan

val batch_values : ('a1, 'a2) execution_batch -> 'a1 list

val plan_values : ('a1, 'a2) plan -> 'a1 list

module Recovery :
 sig
  type step =
  | Run_batch
  | Replay

  val every_result_from : int list -> int -> 'a1 list -> bool

  val next_step : 'a1 list -> int list -> step

  val refuse_alone :
    ('a1 -> bool) -> ('a1 -> bool) -> ('a1 -> 'a1) -> 'a1 -> 'a1

  val readmit :
    bool -> ('a1 -> bool) -> ('a1 -> bool) -> ('a1 -> 'a1) -> 'a1 list -> 'a1
    list
 end
