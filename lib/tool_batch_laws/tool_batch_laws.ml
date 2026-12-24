
(** val fst : ('a1 * 'a2) -> 'a1 **)

let fst = function
| (x, _) -> x

(** val snd : ('a1 * 'a2) -> 'a2 **)

let snd = function
| (_, y) -> y



module Nat =
 struct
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

(** val conflicts_with : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> bool **)

let rec conflicts_with conflict0 occupied0 = function
| [] -> false
| head :: tail ->
  if conflict0 occupied0 head
  then true
  else conflicts_with conflict0 occupied0 tail

(** val scopes_conflict :
    ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> bool **)

let rec scopes_conflict conflict0 left right =
  match left with
  | [] -> false
  | head :: tail ->
    if conflicts_with conflict0 head right
    then true
    else scopes_conflict conflict0 tail right

(** val collect_edge :
    ('a2 -> 'a2 -> bool) -> 'a2 list -> (int list * int) -> ('a1, 'a2)
    scoped_node -> int list * int **)

let collect_edge conflict0 scopes acc prior =
  if scopes_conflict conflict0 prior.node_scopes scopes
  then ((prior.local_index :: (fst acc)),
         (Stdlib.Int.max (Stdlib.Int.succ prior.batch_offset) (snd acc)))
  else acc

(** val collect_edges :
    ('a2 -> 'a2 -> bool) -> 'a2 list -> ('a1, 'a2) scoped_node list -> int
    list -> int -> int list * int **)

let rec collect_edges conflict0 scopes prior edges wave =
  match prior with
  | [] -> (edges, wave)
  | x :: xs ->
    if scopes_conflict conflict0 x.node_scopes scopes
    then collect_edges conflict0 scopes xs (x.local_index :: edges)
           (Stdlib.Int.max (Stdlib.Int.succ x.batch_offset) wave)
    else collect_edges conflict0 scopes xs edges wave

(** val make_node_rev :
    ('a2 -> 'a2 -> bool) -> int -> ('a1 * 'a2 list) -> ('a1, 'a2) scoped_node
    list -> ('a1, 'a2) scoped_node **)

let make_node_rev conflict0 index current visited =
  let (edges, wave) = collect_edges conflict0 (snd current) visited [] 0 in
  { local_index = index; value = (fst current); predecessors = edges;
  batch_offset = wave; node_scopes = (snd current) }

(** val build_nodes_rev :
    ('a2 -> 'a2 -> bool) -> int -> ('a1, 'a2) scoped_node list -> ('a1 * 'a2
    list) list -> ('a1, 'a2) scoped_node list **)

let rec build_nodes_rev conflict0 next visited = function
| [] -> Stdlib.List.rev visited
| current :: rest ->
  build_nodes_rev conflict0 (Stdlib.Int.succ next)
    ((make_node_rev conflict0 next current visited) :: visited) rest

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
  | Branch (slot0, here, odd, even) ->
    if (=) key slot0
    then here
    else get default key (Stdlib.Int.succ depth)
           (if (fun key bit -> bit < Sys.int_size && (key lsr bit) land 1 <> 0)
                 key depth
            then odd
            else even)

  (** val change : 'a1 -> int -> int -> ('a1 -> 'a1) -> 'a1 t -> 'a1 t **)

  let rec change default key depth f = function
  | Empty -> Branch (key, (f default), Empty, Empty)
  | Branch (slot0, here, odd, even) ->
    if (=) key slot0
    then Branch (slot0, (f here), odd, even)
    else if (fun key bit -> bit < Sys.int_size && (key lsr bit) land 1 <> 0)
              key depth
         then Branch (slot0, here,
                (change default key (Stdlib.Int.succ depth) f odd), even)
         else Branch (slot0, here, odd,
                (change default key (Stdlib.Int.succ depth) f even))
 end

module Posting =
 struct
  (** val push :
      ('a1, 'a2) scoped_node -> ('a1, 'a2) scoped_node list -> ('a1, 'a2)
      scoped_node list **)

  let push x prior = match prior with
  | [] -> x :: []
  | head :: _ ->
    if (=) x.local_index head.local_index then prior else x :: prior

  (** val record :
      ('a1, 'a2) scoped_node -> int list -> ('a1, 'a2) scoped_node list
      Slots.t -> ('a1, 'a2) scoped_node list Slots.t **)

  let record x =
    let rec record0 x0 keys table =
      match keys with
      | [] -> table
      | key :: rest -> record0 x0 rest (Slots.change [] key 0 (push x0) table)
    in record0 x

  (** val subsumes :
      ('a1, 'a2) scoped_node list -> ('a1, 'a2) scoped_node list -> bool **)

  let subsumes left =
    let rec subsumes0 left0 right =
      match left0 with
      | [] -> (match right with
               | [] -> true
               | _ :: _ -> false)
      | x :: xs ->
        (match right with
         | [] -> true
         | y :: ys ->
           if (<) x.local_index y.local_index
           then false
           else if (<) y.local_index x.local_index
                then subsumes0 xs right
                else subsumes0 xs ys)
    in subsumes0 left

  (** val union_rev :
      ('a1, 'a2) scoped_node list -> ('a1, 'a2) scoped_node list -> ('a1,
      'a2) scoped_node list -> ('a1, 'a2) scoped_node list **)

  let union_rev left =
    let rec union_rev0 left0 right acc =
      match left0 with
      | [] -> Stdlib.List.rev_append acc right
      | x :: xs ->
        let rec insert ys prefix =
          match ys with
          | [] -> Stdlib.List.rev_append prefix left0
          | y :: tail ->
            if (<) x.local_index y.local_index
            then insert tail (y :: prefix)
            else if (<) y.local_index x.local_index
                 then union_rev0 xs ys (x :: prefix)
                 else union_rev0 xs tail (x :: prefix)
        in insert right acc
    in union_rev0 left

  (** val combine :
      ('a1, 'a2) scoped_node list -> ('a1, 'a2) scoped_node list -> ('a1,
      'a2) scoped_node list **)

  let combine left right =
    if subsumes left right
    then left
    else if subsumes right left then right else union_rev left right []

  (** val carry :
      ('a1, 'a2) scoped_node list -> ('a1, 'a2) scoped_node list list ->
      ('a1, 'a2) scoped_node list list **)

  let carry run =
    let rec carry0 run0 = function
    | [] -> run0 :: []
    | previous :: rest ->
      (match previous with
       | [] -> run0 :: rest
       | _ :: _ -> [] :: (carry0 (combine previous run0) rest))
    in carry0 run

  (** val enqueue :
      ('a1, 'a2) scoped_node list Slots.t -> ('a1, 'a2) scoped_node list list
      -> int -> ('a1, 'a2) scoped_node list list **)

  let enqueue table levels key =
    match Slots.get [] key 0 table with
    | [] -> levels
    | s :: l -> carry (s :: l) levels

  (** val drain :
      ('a1, 'a2) scoped_node list list -> ('a1, 'a2) scoped_node list ->
      ('a1, 'a2) scoped_node list **)

  let drain levels =
    let rec drain0 levels0 acc =
      match levels0 with
      | [] -> acc
      | run :: rest -> drain0 rest (combine run acc)
    in drain0 levels

  (** val gather_runs :
      int list -> ('a1, 'a2) scoped_node list Slots.t -> ('a1, 'a2)
      scoped_node list **)

  let gather_runs keys table =
    drain
      ((fun f rows seed -> Stdlib.List.fold_left f seed rows) (enqueue table)
        keys [])
      []

  (** val active :
      int list -> ('a1, 'a2) scoped_node list Slots.t -> bool Slots.t -> int
      list -> int list **)

  let active keys =
    let rec active0 keys0 table seen acc =
      match keys0 with
      | [] -> acc
      | key :: rest ->
        if Slots.get false key 0 seen
        then active0 rest table seen acc
        else (match Slots.get [] key 0 table with
              | [] -> active0 rest table seen acc
              | _ :: _ ->
                active0 rest table
                  (Slots.change false key 0 (fun _ -> true) seen) (key :: acc))
    in active0 keys

  (** val gather :
      int list -> ('a1, 'a2) scoped_node list Slots.t -> ('a1, 'a2)
      scoped_node list **)

  let gather keys table =
    match keys with
    | [] -> []
    | key :: l ->
      (match l with
       | [] -> Slots.get [] key 0 table
       | _ :: _ ->
         (match active keys table Slots.Empty [] with
          | [] -> []
          | key0 :: l0 ->
            (match l0 with
             | [] -> Slots.get [] key0 0 table
             | n :: l1 -> gather_runs (key0 :: (n :: l1)) table)))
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

let build_scoped_group conflict0 calls =
  let planned = build_nodes_rev conflict0 0 [] calls in
  { nodes = planned; batch_sizes = (compute_batch_sizes planned) }

(** val keys_of : ('a1 -> int list) -> 'a1 list -> int list **)

let keys_of keys scopes = match scopes with
| [] -> []
| scope :: l ->
  (match l with
   | [] -> keys scope
   | _ :: _ -> Stdlib.List.concat_map keys scopes)

(** val posted : ('a2 -> int list) -> ('a1, 'a2) scoped_node -> int list **)

let posted publish0 x =
  keys_of publish0 x.node_scopes

(** val candidates :
    ('a2 -> int list) -> 'a2 list -> ('a1, 'a2) scoped_node list Slots.t ->
    ('a1, 'a2) scoped_node list **)

let candidates request0 scopes table = match table with
| Slots.Empty -> []
| Slots.Branch (_, _, _, _) -> Posting.gather (keys_of request0 scopes) table

(** val build_indexed :
    ('a2 -> 'a2 -> bool) -> ('a2 -> int list) -> ('a2 -> int list) -> int ->
    ('a1, 'a2) scoped_node list -> ('a1, 'a2) scoped_node list Slots.t ->
    ('a1 * 'a2 list) list -> ('a1, 'a2) scoped_node list **)

let build_indexed conflict0 publish0 request0 =
  let rec build_indexed0 next visited table = function
  | [] -> Stdlib.List.rev visited
  | current :: rest ->
    let chosen = candidates request0 (snd current) table in
    let x = make_node_rev conflict0 next current chosen in
    (match rest with
     | [] -> Stdlib.List.rev (x :: visited)
     | _ :: _ ->
       build_indexed0 (Stdlib.Int.succ next) (x :: visited)
         (Posting.record x (posted publish0 x) table) rest)
  in build_indexed0

(** val build_indexed_group :
    ('a2 -> 'a2 -> bool) -> ('a2 -> int list) -> ('a2 -> int list) ->
    ('a1 * 'a2 list) list -> ('a1, 'a2) scoped_group **)

let build_indexed_group conflict0 publish0 request0 calls =
  let planned =
    build_indexed conflict0 publish0 request0 0 [] Slots.Empty calls
  in
  { nodes = planned; batch_sizes = (compute_batch_sizes planned) }

module Resource =
 struct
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

  (** val writes : ('a1, 'a2) model -> 'a1 -> bool **)

  let writes m =
    m.writes

  (** val occupied : ('a1, 'a2) model -> 'a1 -> 'a2 **)

  let occupied m =
    m.occupied

  (** val ancestors : ('a1, 'a2) model -> 'a1 -> 'a2 list **)

  let ancestors m =
    m.ancestors

  (** val same : ('a1, 'a2) model -> 'a2 -> 'a2 -> bool **)

  let same m =
    m.same

  (** val family : ('a1, 'a2) model -> 'a2 -> int **)

  let family m =
    m.family

  (** val slot : ('a1, 'a2) model -> access -> relation -> 'a2 -> int **)

  let slot m =
    m.slot

  (** val claims_conflict :
      ('a1 -> bool) -> ('a1 -> 'a2) -> ('a1 -> 'a2 list) -> ('a2 -> 'a2 ->
      bool) -> 'a1 -> 'a1 -> bool **)

  let claims_conflict writer identity parents equal left right =
    if (||) (writer left) (writer right)
    then let l = identity left in
         let r = identity right in
         if equal l r
         then true
         else if conflicts_with equal l (parents right)
              then true
              else conflicts_with equal r (parents left)
    else false

  (** val read_nodes :
      int -> ('a1, 'a2) scoped_node list -> ('a1 * 'a2 list) list -> ('a1,
      'a2) scoped_node list **)

  let rec read_nodes next visited = function
  | [] -> Stdlib.List.rev visited
  | current :: rest ->
    read_nodes (Stdlib.Int.succ next)
      ((make_node_rev (fun _ _ -> false) next current []) :: visited) rest

  (** val conflict : ('a1, 'a2) model -> 'a1 -> 'a1 -> bool **)

  let conflict m =
    claims_conflict m.writes m.occupied m.ancestors m.same

  (** val access_of : ('a1, 'a2) model -> 'a1 -> access **)

  let access_of m x =
    if m.writes x then Write else Read

  (** val publish : ('a1, 'a2) model -> 'a1 -> int list **)

  let publish m x =
    let mode = access_of m x in
    (m.slot mode Occupant (m.occupied x)) :: (Stdlib.List.map
                                               (m.slot mode Descendant)
                                               (m.ancestors x))

  (** val probe : ('a1, 'a2) model -> access -> 'a1 -> int list **)

  let probe m mode x =
    (m.slot mode Occupant (m.occupied x)) :: ((m.slot mode Descendant
                                                (m.occupied x)) :: (Stdlib.List.map
                                                                    (m.slot
                                                                    mode
                                                                    Occupant)
                                                                    (m.ancestors
                                                                    x)))

  (** val request : ('a1, 'a2) model -> 'a1 -> int list **)

  let request m x =
    match access_of m x with
    | Read -> probe m Write x
    | Write -> Stdlib.List.append (probe m Write x) (probe m Read x)

  (** val readers : ('a1, 'a2) model -> 'a1 list -> bool **)

  let readers m claims =
    Stdlib.List.for_all (fun x -> Stdlib.not (m.writes x)) claims

  (** val same_primary_writer :
      ('a1, 'a2) model -> 'a1 -> ('a3 * 'a1 list) -> bool **)

  let same_primary_writer m first call =
    match snd call with
    | [] -> false
    | primary :: _ ->
      (&&) (m.writes primary) (m.same (m.occupied first) (m.occupied primary))

  (** val common_writer :
      ('a1, 'a2) model -> ('a3 * 'a1 list) list -> bool **)

  let common_writer m = function
  | [] -> false
  | p :: rest ->
    let (_, l) = p in
    (match l with
     | [] -> false
     | primary :: _ ->
       (&&) (m.writes primary)
         (Stdlib.List.for_all (same_primary_writer m primary) rest))

  (** val single_claim : 'a1 list -> bool **)

  let single_claim = function
  | [] -> true
  | _ :: l -> (match l with
               | [] -> true
               | _ :: _ -> false)

  (** val linear_pair : ('a2 * 'a1 list) list -> bool **)

  let linear_pair = function
  | [] -> false
  | x :: l ->
    (match l with
     | [] -> false
     | y :: l0 ->
       (match l0 with
        | [] -> (||) (single_claim (snd x)) (single_claim (snd y))
        | _ :: _ -> false))

  (** val mark : ('a1, 'a2) model -> bool Slots.t -> 'a1 -> bool Slots.t **)

  let mark m seen x =
    let key = m.family (m.occupied x) in
    if Slots.get false key 0 seen
    then seen
    else Slots.change false key 0 (fun _ -> true) seen

  (** val observe :
      ('a1, 'a2) model -> bool Slots.t -> ('a3 * 'a1 list) -> bool Slots.t **)

  let observe m seen call =
    (fun f rows seed -> Stdlib.List.fold_left f seed rows) (mark m)
      (snd call) seen

  (** val visible : ('a1, 'a2) model -> bool Slots.t -> 'a2 -> bool **)

  let visible m seen id =
    Slots.get false (m.family id) 0 seen

  (** val restricted :
      ('a1, 'a2) model -> bool Slots.t -> ('a1, 'a2) model **)

  let restricted m seen =
    { writes = m.writes; occupied = m.occupied; ancestors = (fun x ->
      Stdlib.List.filter (visible m seen) (m.ancestors x)); same = m.same;
      family = m.family; slot = m.slot }

  (** val has_ancestors :
      ('a1, 'a2) model -> ('a3 * 'a1 list) list -> bool **)

  let has_ancestors m calls =
    Stdlib.List.exists (fun call ->
      Stdlib.List.exists (fun x ->
        match m.ancestors x with
        | [] -> false
        | _ :: _ -> true) (snd call))
      calls

  (** val indexed :
      ('a1, 'a2) model -> ('a3 * 'a1 list) list -> ('a3, 'a1) scoped_group **)

  let indexed m calls =
    let local =
      if has_ancestors m calls
      then restricted m
             ((fun f rows seed -> Stdlib.List.fold_left f seed rows)
               (observe m) calls Slots.Empty)
      else m
    in
    build_indexed_group (conflict m) (publish local) (request local) calls

  (** val group :
      ('a1, 'a2) model -> ('a3 * 'a1 list) list -> ('a3, 'a1) scoped_group **)

  let group m calls = match calls with
  | [] -> build_scoped_group (conflict m) calls
  | _ :: l ->
    (match l with
     | [] -> build_scoped_group (conflict m) calls
     | _ :: _ ->
       if Stdlib.List.for_all (fun c -> readers m (snd c)) calls
       then let planned = read_nodes 0 [] calls in
            { nodes = planned; batch_sizes = (compute_batch_sizes planned) }
       else if (||) (linear_pair calls) (common_writer m calls)
            then build_scoped_group (conflict m) calls
            else indexed m calls)
 end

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

(** val partition_batches :
    (('a1 * 'a2 list) list -> ('a1, 'a2) scoped_group) -> ('a1 -> 'a2 list
    option) -> ('a1 -> execution_mode) -> int -> 'a1 list -> ('a1, 'a2)
    execution_batch list **)

let rec partition_batches group0 resource_scopes execution_mode_of fuel calls =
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
            (group0 scoped)) :: (partition_batches group0 resource_scopes
                                  execution_mode_of remaining tail)
          | Serial ->
            let (scoped, tail) = take_scoped resource_scopes (current :: rest)
            in
            (Scoped_batch
            (group0 scoped)) :: (partition_batches group0 resource_scopes
                                  execution_mode_of remaining tail))
       | None ->
         (match execution_mode_of current with
          | Concurrent ->
            let (concurrent, tail) =
              take_concurrent resource_scopes execution_mode_of
                (current :: rest)
            in
            (Concurrent_batch
            concurrent) :: (partition_batches group0 resource_scopes
                             execution_mode_of remaining tail)
          | Serial ->
            (Serial_batch
              current) :: (partition_batches group0 resource_scopes
                            execution_mode_of remaining rest))))
    fuel

(** val execution_batches_fuel :
    ('a2 -> 'a2 -> bool) -> ('a1 -> 'a2 list option) -> ('a1 ->
    execution_mode) -> int -> 'a1 list -> ('a1, 'a2) execution_batch list **)

let execution_batches_fuel conflict0 resource_scopes execution_mode_of fuel calls =
  partition_batches (build_scoped_group conflict0) resource_scopes
    execution_mode_of fuel calls

(** val execution_batches :
    ('a2 -> 'a2 -> bool) -> ('a1 -> 'a2 list option) -> ('a1 ->
    execution_mode) -> 'a1 list -> ('a1, 'a2) execution_batch list **)

let execution_batches conflict0 resource_scopes execution_mode_of calls =
  execution_batches_fuel conflict0 resource_scopes execution_mode_of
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

(** val plan_using :
    (('a1 * 'a2 list) list -> ('a1, 'a2) scoped_group) -> ('a1 -> 'a2 list
    option) -> ('a1 -> execution_mode) -> 'a1 admission -> ('a1, 'a2) plan **)

let plan_using group0 resource_scopes execution_mode_of = function
| Ordinary_calls calls ->
  Plan_admitted
    (partition_batches group0 resource_scopes execution_mode_of
      (Stdlib.List.length calls) calls)
| Isolated_terminal only -> Plan_admitted ((Serial_batch only) :: [])
| Refused_mix calls -> Rejected_terminal_mix calls

(** val plan_admission :
    ('a2 -> 'a2 -> bool) -> ('a1 -> 'a2 list option) -> ('a1 ->
    execution_mode) -> 'a1 admission -> ('a1, 'a2) plan **)

let plan_admission conflict0 resource_scopes execution_mode_of decision =
  plan_using (build_scoped_group conflict0) resource_scopes execution_mode_of
    decision

(** val plan_resources :
    ('a2, 'a3) Resource.model -> ('a1 -> 'a2 list option) -> ('a1 ->
    execution_mode) -> 'a1 admission -> ('a1, 'a2) plan **)

let plan_resources m resource_scopes execution_mode_of decision =
  plan_using (Resource.group m) resource_scopes execution_mode_of decision

(** val create :
    ('a2 -> 'a2 -> bool) -> ('a1 -> bool) -> ('a1 -> 'a2 list option) -> ('a1
    -> execution_mode) -> 'a1 list -> ('a1, 'a2) plan **)

let create conflict0 terminal resource_scopes execution_mode_of scheduled =
  plan_admission conflict0 resource_scopes execution_mode_of
    (terminal_admission terminal scheduled)

(** val batch_values : ('a1, 'a2) execution_batch -> 'a1 list **)

let batch_values = function
| Concurrent_batch values -> values
| Serial_batch value0 -> value0 :: []
| Scoped_batch group0 -> Stdlib.List.map (fun s -> s.value) group0.nodes

(** val plan_values : ('a1, 'a2) plan -> 'a1 list **)

let plan_values = function
| Plan_admitted batches -> Stdlib.List.concat_map batch_values batches
| Rejected_terminal_mix values -> values

module Recovery =
 struct
  type step =
  | Run_batch
  | Replay

  (** val every_result_from : int list -> int -> 'a1 list -> bool **)

  let rec every_result_from settled place = function
  | [] -> true
  | _ :: rest ->
    if Stdlib.List.exists ((=) place) settled
    then every_result_from settled (Stdlib.Int.succ place) rest
    else false

  (** val next_step : 'a1 list -> int list -> step **)

  let next_step calls settled =
    if every_result_from settled 0 calls then Replay else Run_batch

  (** val refuse_alone :
      ('a1 -> bool) -> ('a1 -> bool) -> ('a1 -> 'a1) -> 'a1 -> 'a1 **)

  let refuse_alone started terminal refuse call =
    if started call then call else if terminal call then refuse call else call

  (** val readmit :
      bool -> ('a1 -> bool) -> ('a1 -> bool) -> ('a1 -> 'a1) -> 'a1 list ->
      'a1 list **)

  let readmit begun started terminal refuse calls =
    if begun
    then (match terminal_admission terminal calls with
          | Ordinary_calls _ -> calls
          | Isolated_terminal _ -> calls
          | Refused_mix _ ->
            Stdlib.List.map (refuse_alone started terminal refuse) calls)
    else calls
 end
