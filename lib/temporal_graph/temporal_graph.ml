module String_map = Map.Make (String)
module String_set = Set.Make (String)

type node_kind =
  | Node_corporation
  | Node_keeper
  | Node_goal
  | Node_task
  | Node_wiki_claim
  | Node_artifact
  | Node_trade_fill
  | Node_music_phrase

type node = {
  node_id : string;
  kind : node_kind;
  label : string;
  corporation_id : string option;
  attrs : (string * string) list;
}

type edge_rel =
  | Employs
  | Owns_equity
  | Pursues_goal
  | Decomposes_to
  | Asserts_claim
  | Cites_artifact
  | Settles_trade
  | Composes_phrase
  | Supersedes_claim
  | Contradicts_claim

type edge = {
  edge_id : string;
  src_id : string;
  dst_id : string;
  rel : edge_rel;
  claim_key : string;
  claim_value : string;
  weight_bps : int;
  valid_from : int64;
  valid_to : int64 option;
  recorded_at : int64;
  superseded_at : int64 option;
  evidence_uri : string;
}

type subgraph_slice = {
  root_id : string;
  max_hops : int;
  nodes : node list;
  edges : edge list;
}

type contradiction = {
  subject_id : string;
  claim_key : string;
  left_edge : edge;
  right_edge : edge;
}

type t = {
  nodes : node String_map.t;
  edges : edge String_map.t;
  supersession_links : (string * string) list;
}

let empty =
  {
    nodes = String_map.empty;
    edges = String_map.empty;
    supersession_links = [];
  }

let node_count g = String_map.cardinal g.nodes
let edge_count g = String_map.cardinal g.edges
let find_node g id = String_map.find_opt id g.nodes

let upsert_node g (n : node) =
  let node_id = String.trim n.node_id in
  if String.length node_id = 0 then Error "node_id must not be empty"
  else if String.length (String.trim n.label) = 0 then
    Error "node label must not be empty"
  else
    let normalized = { n with node_id } in
    Ok { g with nodes = String_map.add node_id normalized g.nodes }

let validate_edge g (e : edge) =
  let edge_id = String.trim e.edge_id in
  if String.length edge_id = 0 then Error "edge_id must not be empty"
  else if String_map.mem edge_id g.edges then
    Error (Printf.sprintf "duplicate edge_id %S" edge_id)
  else if not (String_map.mem e.src_id g.nodes) then
    Error (Printf.sprintf "unknown src_id %S" e.src_id)
  else if not (String_map.mem e.dst_id g.nodes) then
    Error (Printf.sprintf "unknown dst_id %S" e.dst_id)
  else if e.weight_bps < 0 || e.weight_bps > 10000 then
    Error (Printf.sprintf "weight_bps %d outside [0, 10000]" e.weight_bps)
  else
    match e.valid_to with
    | Some vt when Int64.compare vt e.valid_from < 0 ->
        Error "valid_to must be >= valid_from"
    | Some _ | None -> Ok { e with edge_id }

let add_edge g e =
  match validate_edge g e with
  | Error _ as err -> err
  | Ok normalized ->
      Ok { g with edges = String_map.add normalized.edge_id normalized g.edges }

let supersede_edge g ~old_edge_id ~replacement ~superseded_at =
  match String_map.find_opt old_edge_id g.edges with
  | None -> Error (Printf.sprintf "old_edge_id %S not found" old_edge_id)
  | Some old_edge ->
      (match old_edge.superseded_at with
       | Some ts ->
           Error
             (Printf.sprintf
                "edge %S was already superseded at %Ld"
                old_edge_id
                ts)
       | None ->
           if Int64.compare superseded_at old_edge.recorded_at < 0 then
             Error "superseded_at must be >= old_edge.recorded_at"
           else
             (match validate_edge g replacement with
              | Error _ as err -> err
              | Ok next_edge ->
                  (* Preserve old_edge.valid_to verbatim so historical queries
                     at observed_at < superseded_at still observe the original
                     world-validity interval. *)
                  let retired_old =
                    { old_edge with superseded_at = Some superseded_at }
                  in
                  let edges =
                    g.edges
                    |> String_map.add old_edge.edge_id retired_old
                    |> String_map.add next_edge.edge_id next_edge
                  in
                  Ok
                    {
                      g with
                      edges;
                      supersession_links =
                        (next_edge.edge_id, old_edge.edge_id)
                        :: g.supersession_links;
                    }))

let build_supersession_index supersession_links =
  List.fold_left
    (fun acc (newer_id, older_id) ->
      let existing =
        match String_map.find_opt older_id acc with
        | None -> []
        | Some ids -> ids
      in
      String_map.add older_id (newer_id :: existing) acc)
    String_map.empty
    supersession_links

let supersession_upper_bound g supersession_index ~observed_at (e : edge) =
  let min_opt a b =
    match (a, b) with
    | None, x | x, None -> x
    | Some x, Some y -> Some (if Int64.compare x y <= 0 then x else y)
  in
  let rec walk visited bound current =
    match current.superseded_at with
    | None -> bound
    | Some st ->
        if Int64.compare observed_at st < 0 then bound
        else
          let next_ids =
            match String_map.find_opt current.edge_id supersession_index with
            | None -> []
            | Some ids -> ids
          in
          List.fold_left
            (fun acc next_id ->
              if String_set.mem next_id visited then acc
              else
                match String_map.find_opt next_id g.edges with
                | None -> acc
                | Some next_edge ->
                    let candidate =
                      if Int64.compare next_edge.valid_from e.valid_from >= 0
                      then next_edge.valid_from
                      else e.valid_from
                    in
                    let acc = min_opt acc (Some candidate) in
                    walk (String_set.add next_id visited) acc next_edge)
            bound
            next_ids
  in
  walk (String_set.singleton e.edge_id) None e

let is_edge_active_at ~valid_at ~observed_at ~supersession_bound (e : edge) =
  let valid_started = Int64.compare e.valid_from valid_at <= 0 in
  let valid_not_ended =
    match e.valid_to with
    | None -> true
    | Some vt -> Int64.compare valid_at vt < 0
  in
  let recorded_by_then = Int64.compare e.recorded_at observed_at <= 0 in
  let not_superseded_by_then =
    match supersession_bound with
    | None -> true
    | Some bound -> Int64.compare valid_at bound < 0
  in
  valid_started && valid_not_ended && recorded_by_then && not_superseded_by_then

let query_active_as_of g ~valid_at ~observed_at =
  let supersession_index = build_supersession_index g.supersession_links in
  String_map.bindings g.edges
  |> List.filter_map (fun (_id, e) ->
       let supersession_bound =
         if Int64.compare e.recorded_at observed_at <= 0 then
           supersession_upper_bound g supersession_index ~observed_at e
         else None
       in
       if is_edge_active_at ~valid_at ~observed_at ~supersession_bound e then
         Some e
       else None)

let bfs_neighborhood g ~root_id ~max_hops ~valid_at ~observed_at =
  let active_edges = query_active_as_of g ~valid_at ~observed_at in
  let max_hops = max 0 max_hops in
  if not (String_map.mem root_id g.nodes) then
    { root_id; max_hops; nodes = []; edges = [] }
  else
    let rec expand depth visited frontier collected_edges =
      if depth >= max_hops || String_set.is_empty frontier then
        (visited, collected_edges)
      else
        let step_edges =
          List.filter
            (fun (e : edge) ->
              String_set.mem e.src_id frontier || String_set.mem e.dst_id frontier)
            active_edges
        in
        let next_frontier =
          List.fold_left
            (fun acc (e : edge) ->
              let acc =
                if String_set.mem e.src_id visited then acc
                else String_set.add e.src_id acc
              in
              if String_set.mem e.dst_id visited then acc
              else String_set.add e.dst_id acc)
            String_set.empty
            step_edges
        in
        let next_visited = String_set.union visited next_frontier in
        let merged_edges =
          List.fold_left
            (fun acc (e : edge) -> String_map.add e.edge_id e acc)
            collected_edges
            step_edges
        in
        expand (depth + 1) next_visited next_frontier merged_edges
    in
    let initial = String_set.singleton root_id in
    let visited_ids, edge_map =
      expand 0 initial initial String_map.empty
    in
    let nodes =
      String_set.elements visited_ids
      |> List.filter_map (fun id -> String_map.find_opt id g.nodes)
    in
    let edges = String_map.bindings edge_map |> List.map snd in
    { root_id; max_hops; nodes; edges }

let detect_contradictions g ~valid_at ~observed_at =
  let active = query_active_as_of g ~valid_at ~observed_at in
  let by_subject_key =
    List.fold_left
      (fun acc (e : edge) ->
        if String.length (String.trim e.claim_key) = 0 then acc
        else
          let composite = e.src_id ^ "\x00" ^ e.claim_key in
          let existing =
            match String_map.find_opt composite acc with
            | None -> []
            | Some xs -> xs
          in
          String_map.add composite (e :: existing) acc)
      String_map.empty
      active
  in
  let rec pairs acc = function
    | [] | [ _ ] -> acc
    | x :: rest ->
        let acc =
          List.fold_left
            (fun inner y ->
              if not (String.equal x.claim_value y.claim_value) then
                {
                  subject_id = x.src_id;
                  claim_key = x.claim_key;
                  left_edge = x;
                  right_edge = y;
                }
                :: inner
              else inner)
            acc
            rest
        in
        pairs acc rest
  in
  String_map.bindings by_subject_key
  |> List.fold_left (fun acc (_k, group) -> pairs acc (List.rev group)) []
  |> List.rev

let node_kind_to_string = function
  | Node_corporation -> "corporation"
  | Node_keeper -> "keeper"
  | Node_goal -> "goal"
  | Node_task -> "task"
  | Node_wiki_claim -> "wiki_claim"
  | Node_artifact -> "artifact"
  | Node_trade_fill -> "trade_fill"
  | Node_music_phrase -> "music_phrase"

let edge_rel_to_string = function
  | Employs -> "employs"
  | Owns_equity -> "owns_equity"
  | Pursues_goal -> "pursues_goal"
  | Decomposes_to -> "decomposes_to"
  | Asserts_claim -> "asserts_claim"
  | Cites_artifact -> "cites_artifact"
  | Settles_trade -> "settles_trade"
  | Composes_phrase -> "composes_phrase"
  | Supersedes_claim -> "supersedes_claim"
  | Contradicts_claim -> "contradicts_claim"

let node_to_yojson (n : node) : Yojson.Safe.t =
  let corp_json =
    match n.corporation_id with
    | None -> `Null
    | Some c -> `String c
  in
  `Assoc
    [
      ("node_id", `String n.node_id);
      ("kind", `String (node_kind_to_string n.kind));
      ("label", `String n.label);
      ("corporation_id", corp_json);
      ( "attrs",
        `Assoc (List.map (fun (k, v) -> (k, `String v)) n.attrs) );
    ]

let opt_int64_to_yojson = function
  | None -> `Null
  | Some v -> `Intlit (Int64.to_string v)

let edge_to_yojson (e : edge) : Yojson.Safe.t =
  `Assoc
    [
      ("edge_id", `String e.edge_id);
      ("src_id", `String e.src_id);
      ("dst_id", `String e.dst_id);
      ("rel", `String (edge_rel_to_string e.rel));
      ("claim_key", `String e.claim_key);
      ("claim_value", `String e.claim_value);
      ("weight_bps", `Int e.weight_bps);
      ("valid_from", `Intlit (Int64.to_string e.valid_from));
      ("valid_to", opt_int64_to_yojson e.valid_to);
      ("recorded_at", `Intlit (Int64.to_string e.recorded_at));
      ("superseded_at", opt_int64_to_yojson e.superseded_at);
      ("evidence_uri", `String e.evidence_uri);
    ]

let subgraph_slice_to_yojson (s : subgraph_slice) : Yojson.Safe.t =
  `Assoc
    [
      ("root_id", `String s.root_id);
      ("max_hops", `Int s.max_hops);
      ("nodes", `List (List.map node_to_yojson s.nodes));
      ("edges", `List (List.map edge_to_yojson s.edges));
    ]

let contradiction_to_yojson (c : contradiction) : Yojson.Safe.t =
  `Assoc
    [
      ("subject_id", `String c.subject_id);
      ("claim_key", `String c.claim_key);
      ("left_edge", edge_to_yojson c.left_edge);
      ("right_edge", edge_to_yojson c.right_edge);
    ]

let to_yojson (g : t) : Yojson.Safe.t =
  `Assoc
    [
      ( "nodes",
        `List
          (String_map.bindings g.nodes
          |> List.map (fun (_id, n) -> node_to_yojson n)) );
      ( "edges",
        `List
          (String_map.bindings g.edges
          |> List.map (fun (_id, e) -> edge_to_yojson e)) );
      ( "supersession_links",
        `List
          (List.map
             (fun (newer, older) ->
               `Assoc [ ("newer", `String newer); ("older", `String older) ])
             g.supersession_links) );
    ]
