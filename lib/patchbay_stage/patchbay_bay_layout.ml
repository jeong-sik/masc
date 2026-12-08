type cable_edge = {
  id : string;
  from_jack : Patchbay_first_class.out_jack;
  to_jack : Patchbay_first_class.in_jack;
}

type bay_pin = {
  id : Patchbay_first_class.slug;
  title : string;
  modules : Patchbay_first_class.module_addr list;
}

type bay_origin =
  | Bay_auto
  | Bay_pinned of Patchbay_first_class.slug

type placed_module = {
  addr : Patchbay_first_class.module_addr;
  bay_index : int;
  slot_index : int;
}

type stage_bay = {
  bay_index : int;
  id : string;
  title : string;
  origin : bay_origin;
  modules : Patchbay_first_class.module_addr list;
}

type cable_geometry =
  | Forward_span of { from_bay : int; to_bay : int; span : int }
  | Intra_bay_vertical of {
      bay_index : int;
      from_slot : int;
      to_slot : int;
      slot_delta : int;
    }
  | Feedback_return of { from_bay : int; to_bay : int; span : int }

type routed_cable = {
  cable_id : string;
  from_jack : Patchbay_first_class.out_jack;
  to_jack : Patchbay_first_class.in_jack;
  geometry : cable_geometry;
}

type rack_layout = {
  bays : stage_bay list;
  placements : placed_module list;
  cables : routed_cable list;
}

type layout_error =
  | Duplicate_bay_id of string
  | Empty_bay_modules of string
  | Duplicate_module_pin of {
      module_addr : string;
      first_bay : string;
      second_bay : string;
    }
  | Duplicate_cable_id of string
  | Empty_cable_id
  | Toml_error of string

let layout_error_to_string = function
  | Duplicate_bay_id id -> Printf.sprintf "duplicate bay id '%s'" id
  | Empty_bay_modules id ->
      Printf.sprintf "bay '%s' must declare at least one module" id
  | Duplicate_module_pin { module_addr; first_bay; second_bay } ->
      if String.equal first_bay second_bay then
        Printf.sprintf "module '%s' is pinned twice in bay '%s'" module_addr
          first_bay
      else
        Printf.sprintf "module '%s' is pinned in both bay '%s' and bay '%s'"
          module_addr first_bay second_bay
  | Duplicate_cable_id id -> Printf.sprintf "duplicate cable id '%s'" id
  | Empty_cable_id -> "cable id must not be blank"
  | Toml_error msg -> "invalid patchbay TOML: " ^ msg

module Addr_key = struct
  type t = Patchbay_first_class.module_addr

  let compare = Patchbay_first_class.compare_module_addr
end

module Addr_map = Map.Make (Addr_key)
module Int_set = Set.Make (Int)
module String_set = Set.Make (String)

let is_blank s = String.equal (String.trim s) ""

let normalize_bay_title ~id_s title =
  let trimmed = String.trim title in
  if String.equal trimmed "" then id_s else trimmed

let validate_cables (cables : cable_edge list) =
  let rec loop seen = function
    | [] -> Ok ()
    | (c : cable_edge) :: rest ->
        if is_blank c.id then
          Error Empty_cable_id
        else if String_set.mem c.id seen then
          Error (Duplicate_cable_id c.id)
        else
          loop (String_set.add c.id seen) rest
  in
  loop String_set.empty cables

let validate_bays (bays : bay_pin list) =
  let rec check_modules bay_id pinned = function
    | [] -> Ok pinned
    | m :: rest -> (
        match Addr_map.find_opt m pinned with
        | Some first_bay ->
            Error
              (Duplicate_module_pin
                 {
                   module_addr = Patchbay_first_class.module_addr_to_string m;
                   first_bay;
                   second_bay = bay_id;
                 })
        | None -> check_modules bay_id (Addr_map.add m bay_id pinned) rest)
  in
  let rec loop seen_ids pinned = function
    | [] -> Ok ()
    | (b : bay_pin) :: rest ->
        let bid = Patchbay_first_class.slug_to_string b.id in
        if String_set.mem bid seen_ids then
          Error (Duplicate_bay_id bid)
        else if b.modules = [] then
          Error (Empty_bay_modules bid)
        else
          Result.bind (check_modules bid pinned b.modules) (fun pinned' ->
              loop (String_set.add bid seen_ids) pinned' rest)
  in
  loop String_set.empty Addr_map.empty bays

(* ------------------------------------------------------------------------- *)
(* Phase 1: Feedback-arc separation (Tarjan SCC + BFS source distance)       *)
(* ------------------------------------------------------------------------- *)

let compute_bfs_distances ~n ~out_adj ~in_deg =
  let dist = Array.make n (-1) in
  let q : int Queue.t = Queue.create () in
  let drain () =
    while not (Queue.is_empty q) do
      let u = Queue.take q in
      let du = dist.(u) in
      List.iter
        (fun v ->
          if dist.(v) = -1 then (
            dist.(v) <- du + 1;
            Queue.push v q))
        out_adj.(u)
    done
  in
  for u = 0 to n - 1 do
    if in_deg.(u) = 0 then (
      dist.(u) <- 0;
      Queue.push u q)
  done;
  drain ();
  for u = 0 to n - 1 do
    if dist.(u) = -1 then (
      dist.(u) <- 0;
      Queue.push u q;
      drain ())
  done;
  dist

let tarjan_scc_ids ~n ~out_adj =
  let next_idx = ref 0 in
  let next_scc = ref 0 in
  let index = Array.make n (-1) in
  let lowlink = Array.make n 0 in
  let on_stack = Array.make n false in
  let scc_id = Array.make n (-1) in
  let stack = ref [] in
  let rec strongconnect v =
    let idx = !next_idx in
    incr next_idx;
    index.(v) <- idx;
    lowlink.(v) <- idx;
    stack := v :: !stack;
    on_stack.(v) <- true;
    List.iter
      (fun w ->
        if index.(w) = -1 then (
          strongconnect w;
          if lowlink.(w) < lowlink.(v) then lowlink.(v) <- lowlink.(w))
        else if on_stack.(w) && index.(w) < lowlink.(v) then
          lowlink.(v) <- index.(w))
      out_adj.(v);
    if lowlink.(v) = idx then (
      let sid = !next_scc in
      incr next_scc;
      let rec pop () =
        match !stack with
        | [] -> ()
        | w :: rest ->
            stack := rest;
            on_stack.(w) <- false;
            scc_id.(w) <- sid;
            if w <> v then pop ()
      in
      pop ())
  in
  for v = 0 to n - 1 do
    if index.(v) = -1 then strongconnect v
  done;
  scc_id

(* ------------------------------------------------------------------------- *)
(* Phase 2: Diamond / parallel cohort contraction                            *)
(* ------------------------------------------------------------------------- *)

let quotient_is_acyclic ~num_groups ~group_of ~fwd_edges =
  let adj = Array.make num_groups [] in
  let seen_edge = Hashtbl.create (List.length fwd_edges + 1) in
  let in_deg = Array.make num_groups 0 in
  List.iter
    (fun (u, v) ->
      let gu = group_of.(u) in
      let gv = group_of.(v) in
      if gu <> gv && not (Hashtbl.mem seen_edge (gu, gv)) then (
        Hashtbl.add seen_edge (gu, gv) ();
        adj.(gu) <- gv :: adj.(gu);
        in_deg.(gv) <- in_deg.(gv) + 1))
    fwd_edges;
  let q : int Queue.t = Queue.create () in
  for g = 0 to num_groups - 1 do
    if in_deg.(g) = 0 then Queue.push g q
  done;
  let visited = ref 0 in
  while not (Queue.is_empty q) do
    let g = Queue.take q in
    incr visited;
    List.iter
      (fun nxt ->
        in_deg.(nxt) <- in_deg.(nxt) - 1;
        if in_deg.(nxt) = 0 then Queue.push nxt q)
      adj.(g)
  done;
  Int.equal !visited num_groups

let topo_sort_subset ~members ~fwd_edges =
  let mem_set = Int_set.of_list members in
  let in_deg : (int, int) Hashtbl.t = Hashtbl.create (List.length members + 1) in
  let out_adj : (int, int list) Hashtbl.t =
    Hashtbl.create (List.length members + 1)
  in
  List.iter
    (fun v ->
      Hashtbl.replace in_deg v 0;
      Hashtbl.replace out_adj v [])
    members;
  List.iter
    (fun (u, v) ->
      if Int_set.mem u mem_set && Int_set.mem v mem_set then (
        Hashtbl.replace out_adj u (v :: Hashtbl.find out_adj u);
        Hashtbl.replace in_deg v (Hashtbl.find in_deg v + 1)))
    fwd_edges;
  let ready =
    ref
      (members
      |> List.filter (fun v -> Hashtbl.find in_deg v = 0)
      |> Int_set.of_list)
  in
  let result = ref [] in
  while not (Int_set.is_empty !ready) do
    let v = Int_set.min_elt !ready in
    ready := Int_set.remove v !ready;
    result := v :: !result;
    List.iter
      (fun w ->
        let d = Hashtbl.find in_deg w - 1 in
        Hashtbl.replace in_deg w d;
        if d = 0 then ready := Int_set.add w !ready)
      (Hashtbl.find out_adj v)
  done;
  List.rev !result

let contract_parallel_cohorts ~n ~fwd_edges =
  let fwd_out = Array.make n Int_set.empty in
  let fwd_in = Array.make n Int_set.empty in
  List.iter
    (fun (u, v) ->
      fwd_out.(u) <- Int_set.add v fwd_out.(u);
      fwd_in.(v) <- Int_set.add u fwd_in.(v))
    fwd_edges;
  let candidates = ref [] in
  for u = 0 to n - 1 do
    if Int_set.cardinal fwd_out.(u) >= 2 then
      for w = 0 to n - 1 do
        if u <> w && Int_set.cardinal fwd_in.(w) >= 2 then
          let shared =
            Int_set.inter fwd_out.(u) fwd_in.(w)
            |> Int_set.remove u |> Int_set.remove w
          in
          let card = Int_set.cardinal shared in
          if card >= 2 then
            let members = Int_set.elements shared in
            let min_seen = Int_set.min_elt shared in
            candidates := (card, min_seen, members) :: !candidates
      done
  done;
  let rec compare_int_list xs ys =
    match (xs, ys) with
    | [], [] -> 0
    | [], _ :: _ -> -1
    | _ :: _, [] -> 1
    | x :: xt, y :: yt ->
        let c = Int.compare x y in
        if c <> 0 then c else compare_int_list xt yt
  in
  let sorted_candidates =
    !candidates
    |> List.sort (fun (c1, m1, l1) (c2, m2, l2) ->
           let cc = Int.compare c2 c1 in
           if cc <> 0 then cc
           else
             let cm = Int.compare m1 m2 in
             if cm <> 0 then cm else compare_int_list l1 l2)
  in
  let group_of = Array.init n (fun i -> i) in
  let locked = Array.make n false in
  List.iter
    (fun (_card, min_seen, members) ->
      if List.for_all (fun v -> not locked.(v)) members then (
        let trial = Array.copy group_of in
        List.iter (fun v -> trial.(v) <- min_seen) members;
        if quotient_is_acyclic ~num_groups:n ~group_of:trial ~fwd_edges then
          List.iter
            (fun v ->
              group_of.(v) <- min_seen;
              locked.(v) <- true)
            members))
    sorted_candidates;
  let bucket_tbl : (int, int list) Hashtbl.t = Hashtbl.create n in
  for v = 0 to n - 1 do
    let g = group_of.(v) in
    let prev = Option.value (Hashtbl.find_opt bucket_tbl g) ~default:[] in
    Hashtbl.replace bucket_tbl g (v :: prev)
  done;
  let raw_groups =
    Hashtbl.fold
      (fun _g members acc ->
        let ordered = topo_sort_subset ~members:(List.rev members) ~fwd_edges in
        let min_v = List.fold_left min max_int ordered in
        (min_v, ordered) :: acc)
      bucket_tbl []
    |> List.sort (fun (m1, _) (m2, _) -> Int.compare m1 m2)
  in
  let supernode_count = List.length raw_groups in
  let supernode_members = Array.make supernode_count [] in
  let supernode_min_seen = Array.make supernode_count 0 in
  let supernode_of = Array.make n 0 in
  let slot_in_supernode = Array.make n 0 in
  List.iteri
    (fun sid (min_v, ordered) ->
      supernode_members.(sid) <- ordered;
      supernode_min_seen.(sid) <- min_v;
      List.iteri
        (fun slot v ->
          supernode_of.(v) <- sid;
          slot_in_supernode.(v) <- slot)
        ordered)
    raw_groups;
  ( supernode_count,
    supernode_members,
    supernode_min_seen,
    supernode_of,
    slot_in_supernode )

(* ------------------------------------------------------------------------- *)
(* Phase 3: Sugiyama longest-path ranking + zero-predecessor slack pull      *)
(* ------------------------------------------------------------------------- *)

let compute_supernode_ranks ~k ~supernode_of ~fwd_edges =
  let succ = Array.make k [] in
  let pred = Array.make k [] in
  let in_deg = Array.make k 0 in
  let seen = Hashtbl.create (List.length fwd_edges + 1) in
  List.iter
    (fun (u, v) ->
      let su = supernode_of.(u) in
      let sv = supernode_of.(v) in
      if su <> sv && not (Hashtbl.mem seen (su, sv)) then (
        Hashtbl.add seen (su, sv) ();
        succ.(su) <- sv :: succ.(su);
        pred.(sv) <- su :: pred.(sv);
        in_deg.(sv) <- in_deg.(sv) + 1))
    fwd_edges;
  let base_rank = Array.make k 0 in
  let q : int Queue.t = Queue.create () in
  for s = 0 to k - 1 do
    if in_deg.(s) = 0 then Queue.push s q
  done;
  while not (Queue.is_empty q) do
    let s = Queue.take q in
    let rs = base_rank.(s) in
    List.iter
      (fun nxt ->
        if rs + 1 > base_rank.(nxt) then base_rank.(nxt) <- rs + 1;
        in_deg.(nxt) <- in_deg.(nxt) - 1;
        if in_deg.(nxt) = 0 then Queue.push nxt q)
      succ.(s)
  done;
  let rank = Array.copy base_rank in
  for s = 0 to k - 1 do
    match (pred.(s), succ.(s)) with
    | [], first :: rest ->
        let min_succ =
          List.fold_left (fun acc d -> min acc base_rank.(d)) base_rank.(first) rest
        in
        rank.(s) <- min_succ - 1
    | [], [] | _ :: _, _ -> ()
  done;
  if k > 0 then (
    let min_r = ref rank.(0) in
    for s = 1 to k - 1 do
      if rank.(s) < !min_r then min_r := rank.(s)
    done;
    if !min_r <> 0 then
      for s = 0 to k - 1 do
        rank.(s) <- rank.(s) - !min_r
      done);
  rank

(* ------------------------------------------------------------------------- *)
(* Phase 4: Hybrid [[bays]] interleaving & geometry classification           *)
(* ------------------------------------------------------------------------- *)

let compute_pin_bounds ~n ~fwd_edges ~pin_index_of =
  let out_adj = Array.make n [] in
  let in_adj = Array.make n [] in
  List.iter
    (fun (u, v) ->
      out_adj.(u) <- v :: out_adj.(u);
      in_adj.(v) <- u :: in_adj.(v))
    fwd_edges;
  let max_pred_pin = Array.make n None in
  let min_succ_pin = Array.make n None in
  let propagate ~adj ~update start pin_idx =
    let visited = Array.make n false in
    let q : int Queue.t = Queue.create () in
    visited.(start) <- true;
    List.iter
      (fun nxt ->
        if not visited.(nxt) then (
          visited.(nxt) <- true;
          Queue.push nxt q))
      adj.(start);
    while not (Queue.is_empty q) do
      let cur = Queue.take q in
      update cur pin_idx;
      List.iter
        (fun nxt ->
          if not visited.(nxt) then (
            visited.(nxt) <- true;
            Queue.push nxt q))
        adj.(cur)
    done
  in
  for v = 0 to n - 1 do
    match pin_index_of.(v) with
    | None -> ()
    | Some pi ->
        propagate ~adj:out_adj
          ~update:(fun cur p ->
            match max_pred_pin.(cur) with
            | None -> max_pred_pin.(cur) <- Some p
            | Some prev -> if p > prev then max_pred_pin.(cur) <- Some p)
          v pi;
        propagate ~adj:in_adj
          ~update:(fun cur p ->
            match min_succ_pin.(cur) with
            | None -> min_succ_pin.(cur) <- Some p
            | Some prev -> if p < prev then min_succ_pin.(cur) <- Some p)
          v pi
  done;
  (max_pred_pin, min_succ_pin)

let alloc_auto_stage_id ~used_ids ~counter =
  let rec next () =
    let n = !counter in
    incr counter;
    let candidate = Printf.sprintf "stage-%d" n in
    if String_set.mem candidate !used_ids then
      next ()
    else (
      used_ids := String_set.add candidate !used_ids;
      (candidate, Printf.sprintf "%d단" n))
  in
  next ()

let compute ?(mounted = []) ?(bays = []) ~(cables : cable_edge list) () =
  Result.bind (validate_cables cables) (fun () ->
      Result.bind (validate_bays bays) (fun () ->
          let idx_map = ref Addr_map.empty in
          let rev_addrs = ref [] in
          let add_addr a =
            if not (Addr_map.mem a !idx_map) then (
              let idx = List.length !rev_addrs in
              idx_map := Addr_map.add a idx !idx_map;
              rev_addrs := a :: !rev_addrs)
          in
          List.iter
            (fun (b : bay_pin) -> List.iter add_addr b.modules)
            bays;
          List.iter add_addr mounted;
          List.iter
            (fun (c : cable_edge) ->
              add_addr c.from_jack.Patchbay_first_class.owner;
              add_addr c.to_jack.Patchbay_first_class.target)
            cables;
          let addrs = Array.of_list (List.rev !rev_addrs) in
          let n = Array.length addrs in
          if n = 0 then
            Ok { bays = []; placements = []; cables = [] }
          else
            let edge_seen = Hashtbl.create (List.length cables + 1) in
            let out_adj = Array.make n [] in
            let in_deg = Array.make n 0 in
            let raw_edges = ref [] in
            List.iter
              (fun (c : cable_edge) ->
                let u =
                  Addr_map.find c.from_jack.Patchbay_first_class.owner !idx_map
                in
                let v =
                  Addr_map.find c.to_jack.Patchbay_first_class.target !idx_map
                in
                if u <> v && not (Hashtbl.mem edge_seen (u, v)) then (
                  Hashtbl.add edge_seen (u, v) ();
                  raw_edges := (u, v) :: !raw_edges;
                  in_deg.(v) <- in_deg.(v) + 1))
              cables;
            let raw_edges = List.rev !raw_edges in
            List.iter
              (fun (u, v) -> out_adj.(u) <- v :: out_adj.(u))
              raw_edges;
            for u = 0 to n - 1 do
              out_adj.(u) <- List.sort Int.compare out_adj.(u)
            done;
            let dist = compute_bfs_distances ~n ~out_adj ~in_deg in
            let scc_id = tarjan_scc_ids ~n ~out_adj in
            let fwd_edges =
              List.filter
                (fun (u, v) ->
                  scc_id.(u) <> scc_id.(v)
                  || dist.(u) < dist.(v)
                  || (dist.(u) = dist.(v) && u < v))
                raw_edges
            in
            let ( k,
                  _supernode_members,
                  supernode_min_seen,
                  supernode_of,
                  slot_in_supernode ) =
              contract_parallel_cohorts ~n ~fwd_edges
            in
            let rank = compute_supernode_ranks ~k ~supernode_of ~fwd_edges in
            let compare_member_in_bay u v =
              let su = supernode_of.(u) in
              let sv = supernode_of.(v) in
              let cm = Int.compare supernode_min_seen.(su) supernode_min_seen.(sv) in
              if cm <> 0 then cm
              else Int.compare slot_in_supernode.(u) slot_in_supernode.(v)
            in
            let stage_bays =
              match bays with
              | [] ->
                  let by_rank : (int, int list) Hashtbl.t = Hashtbl.create k in
                  for v = 0 to n - 1 do
                    let r = rank.(supernode_of.(v)) in
                    let prev =
                      Option.value (Hashtbl.find_opt by_rank r) ~default:[]
                    in
                    Hashtbl.replace by_rank r (v :: prev)
                  done;
                  let ordered_ranks =
                    Hashtbl.fold
                      (fun r vs acc ->
                        let sorted_vs = List.sort compare_member_in_bay vs in
                        (r, sorted_vs) :: acc)
                      by_rank []
                    |> List.sort (fun (r1, _) (r2, _) -> Int.compare r1 r2)
                  in
                  List.mapi
                    (fun bay_index (_r, vs) ->
                      {
                        bay_index;
                        id = Printf.sprintf "stage-%d" (bay_index + 1);
                        title = Printf.sprintf "%d단" (bay_index + 1);
                        origin = Bay_auto;
                        modules = List.map (fun v -> addrs.(v)) vs;
                      })
                    ordered_ranks
              | _ :: _ ->
                  let p_count = List.length bays in
                  let pin_index_of = Array.make n None in
                  let used_ids = ref String_set.empty in
                  List.iteri
                    (fun pi (b : bay_pin) ->
                      used_ids :=
                        String_set.add
                          (Patchbay_first_class.slug_to_string b.id)
                          !used_ids;
                      List.iter
                        (fun m ->
                          let v = Addr_map.find m !idx_map in
                          pin_index_of.(v) <- Some pi)
                        b.modules)
                    bays;
                  let max_pred_pin, min_succ_pin =
                    compute_pin_bounds ~n ~fwd_edges ~pin_index_of
                  in
                  let auto_buckets : (int * int, int list) Hashtbl.t =
                    Hashtbl.create n
                  in
                  for v = 0 to n - 1 do
                    match pin_index_of.(v) with
                    | Some _ -> ()
                    | None ->
                        let gap_coord =
                          match (max_pred_pin.(v), min_succ_pin.(v)) with
                          | Some i, (Some _ | None) -> (2 * i) + 2
                          | None, Some j -> 2 * j
                          | None, None -> 2 * p_count
                        in
                        let key = (gap_coord, rank.(supernode_of.(v))) in
                        let prev =
                          Option.value
                            (Hashtbl.find_opt auto_buckets key)
                            ~default:[]
                        in
                        Hashtbl.replace auto_buckets key (v :: prev)
                  done;
                  let pinned_entries =
                    List.mapi
                      (fun pi (b : bay_pin) ->
                        let coord = ((2 * pi) + 1, 0) in
                        (coord, `Pinned b))
                      bays
                  in
                  let auto_entries =
                    Hashtbl.fold
                      (fun key vs acc ->
                        let sorted_vs = List.sort compare_member_in_bay vs in
                        (key, `Auto sorted_vs) :: acc)
                      auto_buckets []
                  in
                  let all_entries =
                    List.sort
                      (fun ((c1, s1), _) ((c2, s2), _) ->
                        let cc = Int.compare c1 c2 in
                        if cc <> 0 then cc else Int.compare s1 s2)
                      (pinned_entries @ auto_entries)
                  in
                  let auto_counter = ref 1 in
                  List.mapi
                    (fun bay_index (_coord, kind) ->
                      match kind with
                      | `Pinned (b : bay_pin) ->
                          let id_s = Patchbay_first_class.slug_to_string b.id in
                          {
                            bay_index;
                            id = id_s;
                            title = normalize_bay_title ~id_s b.title;
                            origin = Bay_pinned b.id;
                            modules = b.modules;
                          }
                      | `Auto vs ->
                          let id, title =
                            alloc_auto_stage_id ~used_ids ~counter:auto_counter
                          in
                          {
                            bay_index;
                            id;
                            title;
                            origin = Bay_auto;
                            modules = List.map (fun v -> addrs.(v)) vs;
                          })
                    all_entries
            in
            let pos_map = ref Addr_map.empty in
            let placements =
              List.concat_map
                (fun (b : stage_bay) ->
                  List.mapi
                    (fun slot_index addr ->
                      pos_map := Addr_map.add addr (b.bay_index, slot_index) !pos_map;
                      { addr; bay_index = b.bay_index; slot_index })
                    b.modules)
                stage_bays
            in
            let routed_cables =
              List.map
                (fun (c : cable_edge) ->
                  let from_bay, from_slot =
                    Addr_map.find c.from_jack.Patchbay_first_class.owner !pos_map
                  in
                  let to_bay, to_slot =
                    Addr_map.find c.to_jack.Patchbay_first_class.target !pos_map
                  in
                  let geometry =
                    if from_bay < to_bay then
                      Forward_span { from_bay; to_bay; span = to_bay - from_bay }
                    else if from_bay > to_bay then
                      Feedback_return
                        { from_bay; to_bay; span = from_bay - to_bay }
                    else
                      Intra_bay_vertical
                        {
                          bay_index = from_bay;
                          from_slot;
                          to_slot;
                          slot_delta = to_slot - from_slot;
                        }
                  in
                  {
                    cable_id = c.id;
                    from_jack = c.from_jack;
                    to_jack = c.to_jack;
                    geometry;
                  })
                cables
            in
            Ok { bays = stage_bays; placements; cables = routed_cables }))

(* ------------------------------------------------------------------------- *)
(* Strict [[bays]] TOML parsing & rendering                                  *)
(* ------------------------------------------------------------------------- *)

let toml_value_kind = function
  | Otoml.TomlString _ -> "string"
  | Otoml.TomlInteger _ -> "integer"
  | Otoml.TomlFloat _ -> "float"
  | Otoml.TomlBoolean _ -> "boolean"
  | Otoml.TomlOffsetDateTime _ -> "offset-datetime"
  | Otoml.TomlLocalDateTime _ -> "local-datetime"
  | Otoml.TomlLocalDate _ -> "local-date"
  | Otoml.TomlLocalTime _ -> "local-time"
  | Otoml.TomlArray _ -> "array"
  | Otoml.TomlTable _ -> "table"
  | Otoml.TomlInlineTable _ -> "inline-table"
  | Otoml.TomlTableArray _ -> "table-array"

let expect_string ~ctx = function
  | Otoml.TomlString s -> Ok s
  | ( Otoml.TomlInteger _
    | Otoml.TomlFloat _
    | Otoml.TomlBoolean _
    | Otoml.TomlOffsetDateTime _
    | Otoml.TomlLocalDateTime _
    | Otoml.TomlLocalDate _
    | Otoml.TomlLocalTime _
    | Otoml.TomlArray _
    | Otoml.TomlTable _
    | Otoml.TomlInlineTable _
    | Otoml.TomlTableArray _ ) as other ->
      Error
        (Toml_error
           (Printf.sprintf "%s must be a string, got %s" ctx
              (toml_value_kind other)))

let expect_string_list ~ctx = function
  | Otoml.TomlArray items ->
      let rec loop idx acc = function
        | [] -> Ok (List.rev acc)
        | item :: rest ->
            Result.bind
              (expect_string ~ctx:(Printf.sprintf "%s[%d]" ctx idx) item)
              (fun s -> loop (idx + 1) (s :: acc) rest)
      in
      loop 0 [] items
  | ( Otoml.TomlString _
    | Otoml.TomlInteger _
    | Otoml.TomlFloat _
    | Otoml.TomlBoolean _
    | Otoml.TomlOffsetDateTime _
    | Otoml.TomlLocalDateTime _
    | Otoml.TomlLocalDate _
    | Otoml.TomlLocalTime _
    | Otoml.TomlTable _
    | Otoml.TomlInlineTable _
    | Otoml.TomlTableArray _ ) as other ->
      Error
        (Toml_error
           (Printf.sprintf "%s must be an array of strings, got %s" ctx
              (toml_value_kind other)))

let parse_one_bay ~idx entries =
  let ctx = Printf.sprintf "[[bays]][%d]" idx in
  let rec walk id title modules = function
    | [] -> (
        match (id, modules) with
        | None, _ ->
            Error (Toml_error (Printf.sprintf "%s missing required key 'id'" ctx))
        | Some _, None ->
            Error
              (Toml_error
                 (Printf.sprintf "%s missing required key 'modules'" ctx))
        | Some raw_id, Some raw_mods ->
            Result.bind
              (Result.map_error
                 (fun e -> Toml_error (Printf.sprintf "%s.id: %s" ctx e))
                 (Patchbay_first_class.validate_slug raw_id))
              (fun slug_id ->
                let id_s = Patchbay_first_class.slug_to_string slug_id in
                let resolved_title =
                  match title with
                  | None -> id_s
                  | Some t -> normalize_bay_title ~id_s t
                in
                let rec parse_mods m_idx acc = function
                  | [] -> Ok (List.rev acc)
                  | raw_m :: rest ->
                      Result.bind
                        (Result.map_error
                           (fun e ->
                             Toml_error
                               (Printf.sprintf "%s.modules[%d]: %s" ctx m_idx e))
                           (Patchbay_first_class.parse_module_addr raw_m))
                        (fun addr -> parse_mods (m_idx + 1) (addr :: acc) rest)
                in
                Result.map
                  (fun parsed_mods ->
                    { id = slug_id; title = resolved_title; modules = parsed_mods })
                  (parse_mods 0 [] raw_mods)))
    | (key, value) :: rest -> (
        match key with
        | "id" ->
            if Option.is_some id then
              Error (Toml_error (Printf.sprintf "duplicate key %s.id" ctx))
            else
              Result.bind (expect_string ~ctx:(ctx ^ ".id") value) (fun v ->
                  walk (Some v) title modules rest)
        | "title" ->
            if Option.is_some title then
              Error (Toml_error (Printf.sprintf "duplicate key %s.title" ctx))
            else
              Result.bind (expect_string ~ctx:(ctx ^ ".title") value) (fun v ->
                  walk id (Some v) modules rest)
        | "modules" ->
            if Option.is_some modules then
              Error (Toml_error (Printf.sprintf "duplicate key %s.modules" ctx))
            else
              Result.bind
                (expect_string_list ~ctx:(ctx ^ ".modules") value)
                (fun vs -> walk id title (Some vs) rest)
        | unknown ->
            Error
              (Toml_error
                 (Printf.sprintf "unknown key '%s' in %s" unknown ctx)))
  in
  walk None None None entries

let extract_bays_value = function
  | Otoml.TomlTableArray tables ->
      let rec loop idx acc = function
        | [] -> Ok (List.rev acc)
        | (Otoml.TomlTable entries | Otoml.TomlInlineTable entries) :: rest ->
            Result.bind (parse_one_bay ~idx entries) (fun b ->
                loop (idx + 1) (b :: acc) rest)
        | ( Otoml.TomlString _
          | Otoml.TomlInteger _
          | Otoml.TomlFloat _
          | Otoml.TomlBoolean _
          | Otoml.TomlOffsetDateTime _
          | Otoml.TomlLocalDateTime _
          | Otoml.TomlLocalDate _
          | Otoml.TomlLocalTime _
          | Otoml.TomlArray _
          | Otoml.TomlTableArray _ ) as other :: _ ->
            Error
              (Toml_error
                 (Printf.sprintf "[[bays]][%d] must be a table, got %s" idx
                    (toml_value_kind other)))
      in
      Result.bind (loop 0 [] tables) (fun parsed ->
          Result.map (fun () -> parsed) (validate_bays parsed))
  | ( Otoml.TomlString _
    | Otoml.TomlInteger _
    | Otoml.TomlFloat _
    | Otoml.TomlBoolean _
    | Otoml.TomlOffsetDateTime _
    | Otoml.TomlLocalDateTime _
    | Otoml.TomlLocalDate _
    | Otoml.TomlLocalTime _
    | Otoml.TomlArray _
    | Otoml.TomlTable _
    | Otoml.TomlInlineTable _ ) as other ->
      Error
        (Toml_error
           (Printf.sprintf "bays must be an array of tables ([[bays]]), got %s"
              (toml_value_kind other)))

let parse_bays_from_doc ~allow_patch_sections = function
  | Otoml.TomlTable entries | Otoml.TomlInlineTable entries ->
      let rec walk bays_val = function
        | [] -> (
            match bays_val with
            | None -> Ok []
            | Some v -> extract_bays_value v)
        | (key, value) :: rest -> (
            match key with
            | "bays" ->
                if Option.is_some bays_val then
                  Error (Toml_error "duplicate top-level key 'bays'")
                else
                  walk (Some value) rest
            | "patch" | "utilities" | "cables" | "inserts"
              when allow_patch_sections ->
                walk bays_val rest
            | unknown ->
                Error
                  (Toml_error
                     (Printf.sprintf "unknown top-level key '%s'" unknown)))
      in
      walk None entries
  | ( Otoml.TomlString _
    | Otoml.TomlInteger _
    | Otoml.TomlFloat _
    | Otoml.TomlBoolean _
    | Otoml.TomlOffsetDateTime _
    | Otoml.TomlLocalDateTime _
    | Otoml.TomlLocalDate _
    | Otoml.TomlLocalTime _
    | Otoml.TomlArray _
    | Otoml.TomlTableArray _ ) as other ->
      Error
        (Toml_error
           (Printf.sprintf "expected root TOML table, got %s"
              (toml_value_kind other)))

let parse_bays_from_table doc =
  parse_bays_from_doc ~allow_patch_sections:true doc

let parse_bays_toml raw =
  match Otoml_strings.parse raw with
  | Error msg -> Error (Toml_error msg)
  | Ok doc -> parse_bays_from_doc ~allow_patch_sections:false doc

let parse_bays_from_patch_toml raw =
  match Otoml_strings.parse raw with
  | Error msg -> Error (Toml_error msg)
  | Ok doc -> parse_bays_from_table doc

let escape_toml_string s =
  let buf = Buffer.create (String.length s + 4) in
  Buffer.add_char buf '"';
  String.iter
    (fun ch ->
      match ch with
      | '\\' -> Buffer.add_string buf "\\\\"
      | '"' -> Buffer.add_string buf "\\\""
      | '\n' -> Buffer.add_string buf "\\n"
      | '\r' -> Buffer.add_string buf "\\r"
      | '\t' -> Buffer.add_string buf "\\t"
      | c when Char.code c < 0x20 || Char.code c = 0x7f ->
          Buffer.add_string buf (Printf.sprintf "\\u%04x" (Char.code c))
      | c -> Buffer.add_char buf c)
    s;
  Buffer.add_char buf '"';
  Buffer.contents buf

let render_bays_toml (bays : bay_pin list) =
  bays
  |> List.map (fun (b : bay_pin) ->
         let id_s = Patchbay_first_class.slug_to_string b.id in
         let title_s = normalize_bay_title ~id_s b.title in
         let mods_s =
           b.modules
           |> List.map (fun m ->
                  escape_toml_string
                    (Patchbay_first_class.module_addr_to_string m))
           |> String.concat ", "
         in
         Printf.sprintf "[[bays]]\nid = %s\ntitle = %s\nmodules = [%s]\n"
           (escape_toml_string id_s)
           (escape_toml_string title_s)
           mods_s)
  |> String.concat "\n"

let parse_mounted_addrs ~ctx raw_list =
  let rec loop idx seen acc = function
    | [] -> Ok (List.rev acc)
    | raw_m :: rest ->
        Result.bind
          (Result.map_error
             (fun e -> Toml_error (Printf.sprintf "%s[%d]: %s" ctx idx e))
             (Patchbay_first_class.parse_module_addr raw_m))
          (fun addr ->
            if Addr_map.mem addr seen then
              Error
                (Toml_error
                   (Printf.sprintf "duplicate module '%s' in %s"
                      (Patchbay_first_class.module_addr_to_string addr)
                      ctx))
            else
              loop (idx + 1) (Addr_map.add addr () seen) (addr :: acc) rest)
  in
  loop 0 Addr_map.empty [] raw_list

let extract_mounted_value = function
  | Otoml.TomlTable entries | Otoml.TomlInlineTable entries ->
      let rec walk mounted_val = function
        | [] -> (
            match mounted_val with
            | None -> Ok []
            | Some v ->
                Result.bind
                  (expect_string_list ~ctx:"[patch].mounted" v)
                  (parse_mounted_addrs ~ctx:"[patch].mounted"))
        | (key, value) :: rest -> (
            match key with
            | "mounted" ->
                if Option.is_some mounted_val then
                  Error (Toml_error "duplicate key [patch].mounted")
                else
                  walk (Some value) rest
            | "name" | "description" | "enabled" | "operator_authority" ->
                walk mounted_val rest
            | unknown ->
                Error
                  (Toml_error
                     (Printf.sprintf "unknown key '%s' in [patch]" unknown)))
      in
      walk None entries
  | ( Otoml.TomlString _
    | Otoml.TomlInteger _
    | Otoml.TomlFloat _
    | Otoml.TomlBoolean _
    | Otoml.TomlOffsetDateTime _
    | Otoml.TomlLocalDateTime _
    | Otoml.TomlLocalDate _
    | Otoml.TomlLocalTime _
    | Otoml.TomlArray _
    | Otoml.TomlTableArray _ ) as other ->
      Error
        (Toml_error
           (Printf.sprintf "[patch] must be a table, got %s"
              (toml_value_kind other)))

let parse_mounted_from_table = function
  | Otoml.TomlTable entries | Otoml.TomlInlineTable entries ->
      let rec walk patch_val = function
        | [] -> (
            match patch_val with
            | None -> Ok []
            | Some v -> extract_mounted_value v)
        | (key, value) :: rest -> (
            match key with
            | "patch" ->
                if Option.is_some patch_val then
                  Error (Toml_error "duplicate top-level key 'patch'")
                else
                  walk (Some value) rest
            | "utilities" | "cables" | "inserts" | "bays" ->
                walk patch_val rest
            | unknown ->
                Error
                  (Toml_error
                     (Printf.sprintf "unknown top-level key '%s'" unknown)))
      in
      walk None entries
  | ( Otoml.TomlString _
    | Otoml.TomlInteger _
    | Otoml.TomlFloat _
    | Otoml.TomlBoolean _
    | Otoml.TomlOffsetDateTime _
    | Otoml.TomlLocalDateTime _
    | Otoml.TomlLocalDate _
    | Otoml.TomlLocalTime _
    | Otoml.TomlArray _
    | Otoml.TomlTableArray _ ) as other ->
      Error
        (Toml_error
           (Printf.sprintf "expected root TOML table, got %s"
              (toml_value_kind other)))

let parse_mounted_from_patch_toml raw =
  match Otoml_strings.parse raw with
  | Error msg -> Error (Toml_error msg)
  | Ok doc -> parse_mounted_from_table doc

let render_mounted_toml (mounted : Patchbay_first_class.module_addr list) =
  match mounted with
  | [] -> ""
  | _ :: _ ->
      let mods_s =
        mounted
        |> List.map (fun m ->
               escape_toml_string
                 (Patchbay_first_class.module_addr_to_string m))
        |> String.concat ", "
      in
      Printf.sprintf "[patch]\nmounted = [%s]\n" mods_s

let geometry_to_yojson = function
  | Forward_span { from_bay; to_bay; span } ->
      `Assoc
        [
          ("kind", `String "forward_span");
          ("from_bay", `Int from_bay);
          ("to_bay", `Int to_bay);
          ("span", `Int span);
        ]
  | Intra_bay_vertical { bay_index; from_slot; to_slot; slot_delta } ->
      `Assoc
        [
          ("kind", `String "intra_bay_vertical");
          ("bay_index", `Int bay_index);
          ("from_slot", `Int from_slot);
          ("to_slot", `Int to_slot);
          ("slot_delta", `Int slot_delta);
        ]
  | Feedback_return { from_bay; to_bay; span } ->
      `Assoc
        [
          ("kind", `String "feedback_return");
          ("from_bay", `Int from_bay);
          ("to_bay", `Int to_bay);
          ("span", `Int span);
        ]

let layout_to_yojson (layout : rack_layout) =
  let bays_json =
    List.map
      (fun (b : stage_bay) ->
        let origin_json =
          match b.origin with
          | Bay_auto -> `String "auto"
          | Bay_pinned slug ->
              `String ("pinned:" ^ Patchbay_first_class.slug_to_string slug)
        in
        `Assoc
          [
            ("bay_index", `Int b.bay_index);
            ("id", `String b.id);
            ("title", `String b.title);
            ("origin", origin_json);
            ( "modules",
              `List
                (List.map
                   (fun m ->
                     `String (Patchbay_first_class.module_addr_to_string m))
                   b.modules) );
          ])
      layout.bays
  in
  let placements_json =
    List.map
      (fun (p : placed_module) ->
        `Assoc
          [
            ("addr", `String (Patchbay_first_class.module_addr_to_string p.addr));
            ("bay_index", `Int p.bay_index);
            ("slot_index", `Int p.slot_index);
          ])
      layout.placements
  in
  let cables_json =
    List.map
      (fun (c : routed_cable) ->
        `Assoc
          [
            ("cable_id", `String c.cable_id);
            ("from_jack", `String (Patchbay_first_class.out_jack_to_string c.from_jack));
            ("to_jack", `String (Patchbay_first_class.in_jack_to_string c.to_jack));
            ("geometry", geometry_to_yojson c.geometry);
          ])
      layout.cables
  in
  `Assoc
    [
      ("bays", `List bays_json);
      ("placements", `List placements_json);
      ("cables", `List cables_json);
    ]
