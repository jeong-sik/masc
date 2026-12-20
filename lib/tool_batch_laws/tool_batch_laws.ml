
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

(** val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list **)

let map f =
  let rec map0 = function
  | [] -> []
  | a :: l0 -> (f a) :: (map0 l0)
  in map0

(** val seq : int -> int -> int list **)

let rec seq start len =
  (fun z s n -> if n = 0 then z () else s (n - 1))
    (fun _ -> [])
    (fun len0 -> start :: (seq (Stdlib.Int.succ start) len0))
    len

(** val flat_map : ('a1 -> 'a2 list) -> 'a1 list -> 'a2 list **)

let flat_map f =
  let rec flat_map0 = function
  | [] -> []
  | x :: l0 -> app (f x) (flat_map0 l0)
  in flat_map0

(** val fold_left : ('a1 -> 'a2 -> 'a1) -> 'a2 list -> 'a1 -> 'a1 **)

let fold_left f =
  let rec fold_left0 l a0 =
    match l with
    | [] -> a0
    | b :: l0 -> fold_left0 l0 (f a0 b)
  in fold_left0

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

(** val scopes_conflict :
    ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> bool **)

let scopes_conflict conflict left right =
  existsb (fun occupied -> existsb (conflict occupied) right) left

(** val predecessor_nodes :
    ('a2 -> 'a2 -> bool) -> 'a2 list -> ('a1, 'a2) scoped_node list -> ('a1,
    'a2) scoped_node list **)

let predecessor_nodes conflict scopes prior =
  filter (fun node -> scopes_conflict conflict node.node_scopes scopes) prior

(** val make_node :
    ('a2 -> 'a2 -> bool) -> int -> ('a1 * 'a2 list) -> ('a1, 'a2) scoped_node
    list -> ('a1, 'a2) scoped_node **)

let make_node conflict index current prior =
  let matches = predecessor_nodes conflict (snd current) prior in
  { local_index = index; value = (fst current); predecessors =
  (map (fun s -> s.local_index) matches); batch_offset =
  (match matches with
   | [] -> 0
   | _ :: _ ->
     Stdlib.Int.succ
       (fold_left (fun offset node ->
         Stdlib.Int.max offset node.batch_offset) matches 0));
  node_scopes = (snd current) }

(** val build_nodes_acc :
    ('a2 -> 'a2 -> bool) -> int -> ('a1, 'a2) scoped_node list -> ('a1 * 'a2
    list) list -> ('a1, 'a2) scoped_node list **)

let rec build_nodes_acc conflict next prior = function
| [] -> prior
| current :: rest ->
  let node = make_node conflict next current prior in
  build_nodes_acc conflict (Stdlib.Int.succ next) (app prior (node :: []))
    rest

(** val max_offset : ('a1, 'a2) scoped_node list -> int **)

let max_offset planned =
  fold_left (fun offset node -> Stdlib.Int.max offset node.batch_offset)
    planned 0

(** val count_offset : int -> ('a1, 'a2) scoped_node list -> int **)

let count_offset offset planned =
  Stdlib.List.length
    (filter (fun node -> (=) node.batch_offset offset) planned)

(** val compute_batch_sizes :
    ('a1, 'a2) scoped_node list -> (int * int) list **)

let compute_batch_sizes planned = match planned with
| [] -> []
| _ :: _ ->
  map (fun offset -> (offset, (count_offset offset planned)))
    (seq 0 (Stdlib.Int.succ (max_offset planned)))

(** val build_scoped_group :
    ('a2 -> 'a2 -> bool) -> ('a1 * 'a2 list) list -> ('a1, 'a2) scoped_group **)

let build_scoped_group conflict calls =
  let planned = build_nodes_acc conflict 0 [] calls in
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
| Scoped_batch group -> map (fun s -> s.value) group.nodes

(** val plan_values : ('a1, 'a2) plan -> 'a1 list **)

let plan_values = function
| Plan_admitted batches -> flat_map batch_values batches
| Rejected_terminal_mix values -> values
