
(** val fst : ('a1 * 'a2) -> 'a1 **)

let fst = function
| (x, _) -> x

(** val snd : ('a1 * 'a2) -> 'a2 **)

let snd = function
| (_, y) -> y

(** val app : 'a1 list -> 'a1 list -> 'a1 list **)

let app x =
  let rec app0 l m =
    match l with
    | [] -> m
    | a :: l1 -> a :: (app0 l1 m)
  in app0 x

module Nat =
 struct
 end

(** val flat_map : ('a1 -> 'a2 list) -> 'a1 list -> 'a2 list **)

let flat_map f =
  let rec flat_map0 = function
  | [] -> []
  | x :: l0 -> app (f x) (flat_map0 l0)
  in flat_map0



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

(** val conflicts_with : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> bool **)

let rec conflicts_with conflict occupied = function
| [] -> false
| head :: tail ->
  if conflict occupied head
  then true
  else conflicts_with conflict occupied tail

(** val scopes_conflict :
    ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> bool **)

let rec scopes_conflict conflict left right =
  match left with
  | [] -> false
  | head :: tail ->
    if conflicts_with conflict head right
    then true
    else scopes_conflict conflict tail right

(** val collect_edge :
    ('a2 -> 'a2 -> bool) -> 'a2 list -> (int list * int) -> ('a1, 'a2)
    scoped_node -> int list * int **)

let collect_edge conflict scopes acc prior =
  if scopes_conflict conflict prior.node_scopes scopes
  then ((prior.local_index :: (fst acc)),
         (Stdlib.Int.max (Stdlib.Int.succ prior.batch_offset) (snd acc)))
  else acc

(** val make_node_rev :
    ('a2 -> 'a2 -> bool) -> int -> ('a1 * 'a2 list) -> ('a1, 'a2) scoped_node
    list -> ('a1, 'a2) scoped_node **)

let make_node_rev conflict index current visited =
  let (edges, wave) =
    (fun f rows seed -> Stdlib.List.fold_left f seed rows)
      (collect_edge conflict (snd current)) visited ([], 0)
  in
  { local_index = index; value = (fst current); predecessors = edges;
  batch_offset = wave; node_scopes = (snd current) }

(** val build_nodes_rev :
    ('a2 -> 'a2 -> bool) -> int -> ('a1, 'a2) scoped_node list -> ('a1 * 'a2
    list) list -> ('a1, 'a2) scoped_node list **)

let rec build_nodes_rev conflict next visited = function
| [] -> Stdlib.List.rev visited
| current :: rest ->
  build_nodes_rev conflict (Stdlib.Int.succ next)
    ((make_node_rev conflict next current visited) :: visited) rest

(** val max_offset : ('a1, 'a2) scoped_node list -> int **)

let max_offset planned =
  (fun f rows seed -> Stdlib.List.fold_left f seed rows) (fun offset node ->
    Stdlib.Int.max offset node.batch_offset) planned 0

(** val count_offset : int -> ('a1, 'a2) scoped_node list -> int **)

let count_offset offset planned =
  Stdlib.List.length
    (Stdlib.List.filter (fun node -> (=) node.batch_offset offset) planned)

module Slots =
 struct
  type 'x t =
  | Empty
  | Branch of int * 'x * 'x t * 'x t

  (** val get : 'a1 -> int -> int -> 'a1 t -> 'a1 **)

  let rec get default key depth = function
  | Empty -> default
  | Branch (slot, here, odd, even) ->
    if (=) key slot
    then here
    else get default key (Stdlib.Int.succ depth)
           (if (fun key bit -> bit < Sys.int_size && (key lsr bit) land 1 <> 0)
                 key depth
            then odd
            else even)

  (** val change : 'a1 -> int -> int -> ('a1 -> 'a1) -> 'a1 t -> 'a1 t **)

  let rec change default key depth f = function
  | Empty -> Branch (key, (f default), Empty, Empty)
  | Branch (slot, here, odd, even) ->
    if (=) key slot
    then Branch (slot, (f here), odd, even)
    else if (fun key bit -> bit < Sys.int_size && (key lsr bit) land 1 <> 0)
              key depth
         then Branch (slot, here,
                (change default key (Stdlib.Int.succ depth) f odd), even)
         else Branch (slot, here, odd,
                (change default key (Stdlib.Int.succ depth) f even))
 end

(** val count_wave : int Slots.t -> ('a1, 'a2) scoped_node -> int Slots.t **)

let count_wave table node =
  Slots.change 0 node.batch_offset 0 (fun x -> Stdlib.Int.succ x) table

(** val count_runs :
    ('a1, 'a2) scoped_node list -> int -> int -> (int * int) list ->
    (int * int) list option **)

let rec count_runs planned wave size done0 =
  match planned with
  | [] -> Some (Stdlib.List.rev ((wave, size) :: done0))
  | node :: rest ->
    if (=) node.batch_offset wave
    then count_runs rest wave (Stdlib.Int.succ size) done0
    else if (=) node.batch_offset (Stdlib.Int.succ wave)
         then count_runs rest (Stdlib.Int.succ wave) (Stdlib.Int.succ 0)
                ((wave, size) :: done0)
         else None

(** val compute_batch_sizes :
    ('a1, 'a2) scoped_node list -> (int * int) list **)

let compute_batch_sizes planned = match planned with
| [] -> []
| _ :: _ ->
  (match count_runs planned 0 0 [] with
   | Some sizes -> sizes
   | None ->
     let sizes =
       (fun f rows seed -> Stdlib.List.fold_left f seed rows) count_wave
         planned Slots.Empty
     in
     Stdlib.List.init (Stdlib.Int.succ (max_offset planned)) (fun offset ->
       (offset, (Slots.get 0 offset 0 sizes))))

(** val build_scoped_group :
    ('a2 -> 'a2 -> bool) -> ('a1 * 'a2 list) list -> ('a1, 'a2) scoped_group **)

let build_scoped_group conflict calls =
  let planned = build_nodes_rev conflict 0 [] calls in
  { nodes = planned; batch_sizes = (compute_batch_sizes planned) }

(** val take_scoped :
    ('a1 -> 'a2 list option) -> 'a1 list -> ('a1 * 'a2 list) list * 'a1 list **)

let rec take_scoped resource_scopes = function
| [] -> ([], [])
| current :: rest ->
  (match resource_scopes current with
   | Some scopes ->
     let (prefix, tail) = take_scoped resource_scopes rest in
     (((current, scopes) :: prefix), tail)
   | None -> ([], (current :: rest)))

(** val take_concurrent :
    ('a1 -> 'a2 list option) -> ('a1 -> execution_mode) -> 'a1 list -> 'a1
    list * 'a1 list **)

let rec take_concurrent resource_scopes execution_mode_of = function
| [] -> ([], [])
| current :: rest ->
  (match resource_scopes current with
   | Some _ ->
     (match execution_mode_of current with
      | Concurrent -> ([], (current :: rest))
      | Serial -> ([], (current :: rest)))
   | None ->
     (match execution_mode_of current with
      | Concurrent ->
        let (prefix, tail) =
          take_concurrent resource_scopes execution_mode_of rest
        in
        ((current :: prefix), tail)
      | Serial -> ([], (current :: rest))))

(** val execution_batches_fuel :
    ('a2 -> 'a2 -> bool) -> ('a1 -> 'a2 list option) -> ('a1 ->
    execution_mode) -> int -> 'a1 list -> ('a1, 'a2) execution_batch list **)

let rec execution_batches_fuel conflict resource_scopes execution_mode_of fuel calls =
  (fun z s n -> if n = 0 then z () else s (n - 1))
    (fun _ -> [])
    (fun remaining ->
    match calls with
    | [] -> []
    | current :: rest ->
      (match resource_scopes current with
       | Some _ ->
         (match execution_mode_of current with
          | Concurrent ->
            let (scoped, tail) = take_scoped resource_scopes (current :: rest)
            in
            (Scoped_batch
            (build_scoped_group conflict scoped)) :: (execution_batches_fuel
                                                       conflict
                                                       resource_scopes
                                                       execution_mode_of
                                                       remaining tail)
          | Serial ->
            let (scoped, tail) = take_scoped resource_scopes (current :: rest)
            in
            (Scoped_batch
            (build_scoped_group conflict scoped)) :: (execution_batches_fuel
                                                       conflict
                                                       resource_scopes
                                                       execution_mode_of
                                                       remaining tail))
       | None ->
         (match execution_mode_of current with
          | Concurrent ->
            let (concurrent, tail) =
              take_concurrent resource_scopes execution_mode_of
                (current :: rest)
            in
            (Concurrent_batch
            concurrent) :: (execution_batches_fuel conflict resource_scopes
                             execution_mode_of remaining tail)
          | Serial ->
            (Serial_batch
              current) :: (execution_batches_fuel conflict resource_scopes
                            execution_mode_of remaining rest))))
    fuel

(** val execution_batches :
    ('a2 -> 'a2 -> bool) -> ('a1 -> 'a2 list option) -> ('a1 ->
    execution_mode) -> 'a1 list -> ('a1, 'a2) execution_batch list **)

let execution_batches conflict resource_scopes execution_mode_of calls =
  execution_batches_fuel conflict resource_scopes execution_mode_of
    (Stdlib.List.length calls) calls

(** val terminal_count : ('a1 -> bool) -> 'a1 list -> int **)

let rec terminal_count terminal = function
| [] -> 0
| current :: rest ->
  if terminal current
  then Stdlib.Int.succ (terminal_count terminal rest)
  else terminal_count terminal rest

type 'a admission =
| Ordinary_calls of 'a list
| Isolated_terminal of 'a
| Refused_mix of 'a list

(** val terminal_admission : ('a1 -> bool) -> 'a1 list -> 'a1 admission **)

let terminal_admission terminal scheduled =
  (fun z s n -> if n = 0 then z () else s (n - 1))
    (fun _ -> Ordinary_calls scheduled)
    (fun n ->
    (fun z s n -> if n = 0 then z () else s (n - 1))
      (fun _ ->
      match scheduled with
      | [] -> Refused_mix scheduled
      | only :: l ->
        (match l with
         | [] -> Isolated_terminal only
         | _ :: _ -> Refused_mix scheduled))
      (fun _ -> Refused_mix scheduled)
      n)
    (terminal_count terminal scheduled)

(** val plan_admission :
    ('a2 -> 'a2 -> bool) -> ('a1 -> 'a2 list option) -> ('a1 ->
    execution_mode) -> 'a1 admission -> ('a1, 'a2) plan **)

let plan_admission conflict resource_scopes execution_mode_of = function
| Ordinary_calls calls ->
  Plan_admitted
    (execution_batches conflict resource_scopes execution_mode_of calls)
| Isolated_terminal only -> Plan_admitted ((Serial_batch only) :: [])
| Refused_mix calls -> Rejected_terminal_mix calls

(** val create :
    ('a2 -> 'a2 -> bool) -> ('a1 -> bool) -> ('a1 -> 'a2 list option) -> ('a1
    -> execution_mode) -> 'a1 list -> ('a1, 'a2) plan **)

let create conflict terminal resource_scopes execution_mode_of scheduled =
  plan_admission conflict resource_scopes execution_mode_of
    (terminal_admission terminal scheduled)

(** val effective_limit : int option list -> int option **)

let rec effective_limit = function
| [] -> None
| o :: rest ->
  (match o with
   | Some current ->
     (match effective_limit rest with
      | Some other -> Some (Stdlib.Int.min current other)
      | None -> Some current)
   | None -> effective_limit rest)

(** val batch_values : ('a1, 'a2) execution_batch -> 'a1 list **)

let batch_values = function
| Concurrent_batch values -> values
| Serial_batch value0 -> value0 :: []
| Scoped_batch group -> Stdlib.List.map (fun s -> s.value) group.nodes

(** val plan_values : ('a1, 'a2) plan -> 'a1 list **)

let plan_values = function
| Plan_admitted batches -> flat_map batch_values batches
| Rejected_terminal_mix values -> values
