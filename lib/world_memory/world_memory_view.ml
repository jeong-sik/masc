type conflict =
  { from_fact_id : string
  ; to_fact_id : string
  ; reason : string
  ; members : World_memory_types.world_fact list
  }

type change =
  { seq : int
  ; kind : World_memory_types.change_event_kind
  ; fact_id : string
  ; summary : string
  ; recorded_at : float
  }

type log =
  | Log_unavailable of World_memory_store.store_error
  | Log_available of
      { last_committed_seq : int
      ; committed_changes_count : int
      ; recent : change list
      }

type available =
  { facts : World_memory_types.world_fact list
  ; edges : World_memory_types.world_edge list
  ; conflicts : conflict list
  ; digest : World_memory_types.world_digest option
  ; index_count : int
  ; log : log
  }

type t =
  | Missing
  | Available of available

let recent_limit = 20

let supporting_keepers (fact : World_memory_types.world_fact) =
  World_memory_types.keepers_of_provenance fact.provenance
;;

let support_count fact = max 1 (List.length (supporting_keepers fact))

let visible_change = function
  | World_memory_store.Private_change | Missing_change_evidence -> false
  | Claim_added _ | Claim_updated _ | Claim_retracted _
  | Shared_edge _ | Shared_index | Shared_digest -> true
;;

let rec take n = function
  | x :: rest when n > 0 -> x :: take (n - 1) rest
  | _ :: _ | [] -> []
;;

let log_of_events snapshot events max_seq =
  let classify = World_memory_store.shared_change_of_snapshot snapshot in
  let visible = List.filter (fun event -> visible_change (classify event)) events in
  let recent =
    visible
    |> List.rev
    |> take recent_limit
    |> List.map (fun (ev : World_memory_types.change_event) ->
      { seq = ev.seq
      ; kind = ev.kind
      ; fact_id = ev.target_id
      ; summary = ev.summary
      ; recorded_at = ev.recorded_at
      })
  in
  Log_available
    { last_committed_seq = max_seq
    ; committed_changes_count = List.length visible
    ; recent
    }
;;

let of_snapshot (snapshot : World_memory_store.consistent_snapshot) change_log =
  (* Never leak keeper-private scoped facts into workspace-shared World Memory views. *)
  let facts =
    List.filter
      (fun (f : World_memory_types.world_fact) ->
         (not (World_memory_types.is_private_scope f.scope))
         && World_memory_types.is_active_lifecycle f.lifecycle)
      snapshot.facts
  in
  let fact_tbl : (string, World_memory_types.world_fact) Hashtbl.t =
    Hashtbl.create (max 16 (List.length facts))
  in
  List.iter
    (fun (f : World_memory_types.world_fact) -> Hashtbl.replace fact_tbl f.fact_id f)
    facts;
  let edges =
    List.filter
      (fun (e : World_memory_types.world_edge) ->
         Hashtbl.mem fact_tbl e.from_fact_id && Hashtbl.mem fact_tbl e.to_fact_id)
      snapshot.edges
  in
  let conflicts =
    List.filter_map
      (fun (e : World_memory_types.world_edge) ->
         match e.kind with
         | World_memory_types.Contradicts ->
           Some
             { from_fact_id = e.from_fact_id
             ; to_fact_id = e.to_fact_id
             ; reason = e.reason
             ; members =
                 List.filter_map
                   (Hashtbl.find_opt fact_tbl)
                   [ e.from_fact_id; e.to_fact_id ]
             }
         | Supersedes | Refines -> None)
      edges
  in
  let log =
    match change_log with
    | Error err -> Log_unavailable err
    | Ok (events, max_seq) -> log_of_events snapshot events max_seq
  in
  { facts
  ; edges
  ; conflicts
  ; digest = snapshot.digest
  ; index_count = List.length snapshot.entries
  ; log
  }
;;

let read ~base_path =
  match World_memory_store.presence ~base_path with
  | Absent -> Ok Missing
  | Unreadable detail -> Error (World_memory_store.Db_unavailable detail)
  | Present ->
    (* [read_history_snapshot] reads inactive facts too: the Superseded and
       Molted keeper-private ones still seed the private-id set the change
       classifier uses, so they never leak through a change row. [of_snapshot]
       keeps only the active shared facts. *)
    (match World_memory_store.read_history_snapshot ~base_path ~page:Tail ~limit:200 with
     | Error err -> Error err
     | Ok (snapshot, change_log) -> Ok (Available (of_snapshot snapshot change_log)))
;;
