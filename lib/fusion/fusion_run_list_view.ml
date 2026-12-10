type replay_counts =
  { lines_read : int
  ; malformed_lines : int
  ; dropped_running : int
  }

type replay =
  | Not_replayed
  | Log_absent
  | Complete of replay_counts
  | Incomplete of replay_counts

type historical_reference =
  { run_id : string
  ; post_id : string
  ; title : string
  ; created_at : float
  }

type view =
  { replay : replay
  ; historical_evidence : historical_reference list
  ; runs : Fusion_run_registry.run list
  }

module Run_ids = Set.Make (String)

let fusion_origin_run_id (post : Board.post) =
  match post.origin with
  | Some { source = Some "fusion"; fusion_run_id = Some run_id; _ } -> Some run_id
  | Some _ | None -> None
;;

let historical_reference_of_post (post : Board.post) ~run_id =
  { run_id
  ; post_id = Board.Post_id.to_string post.id
  ; title = post.title
  ; created_at = post.created_at
  }
;;

let historical_evidence ~reader ~(runs : Fusion_run_registry.run list) =
  let retained = Run_ids.of_list (List.map (fun (run : Fusion_run_registry.run) -> run.run_id) runs) in
  Board_dispatch.list_posts_by_run_origin ~reader ()
  |> List.filter_map (fun (post : Board.post) ->
       match fusion_origin_run_id post with
       | Some run_id when not (Run_ids.mem run_id retained) ->
         Some (historical_reference_of_post post ~run_id)
       | Some _ | None -> None)
;;

let replay_of_status = function
  | Run_registry_core.Not_replayed -> Not_replayed
  | Run_registry_core.Log_absent -> Log_absent
  | Run_registry_core.Replayed (report : Run_registry_core.replay_report) ->
    let counts =
      { lines_read = report.lines_read
      ; malformed_lines = report.malformed_lines
      ; dropped_running = report.dropped_running
      }
    in
    if report.reached_end then Complete counts else Incomplete counts
;;

let observe ~reader ~reads_keeper ~registry =
  let runs = Fusion_run_registry.list_runs registry in
  { replay = replay_of_status (Fusion_run_registry.replay_status registry)
  ; historical_evidence = historical_evidence ~reader ~runs
  ; runs =
      List.filter (fun (run : Fusion_run_registry.run) -> reads_keeper run.keeper) runs
  }
;;

let historical_reference_to_json reference =
  `Assoc
    [ "run_id", `String reference.run_id
    ; "post_id", `String reference.post_id
    ; "title", `String reference.title
    ; "created_at", `Float reference.created_at
    ]
;;

let counts_fields counts =
  [ "lines_read", `Int counts.lines_read
  ; "malformed_lines", `Int counts.malformed_lines
  ; "dropped_running", `Int counts.dropped_running
  ]
;;

let replay_to_json = function
  | Not_replayed -> `Assoc [ "status", `String "not_replayed" ]
  | Log_absent -> `Assoc [ "status", `String "absent" ]
  | Complete counts -> `Assoc (("status", `String "complete") :: counts_fields counts)
  | Incomplete counts -> `Assoc (("status", `String "incomplete") :: counts_fields counts)
;;

let view_to_json ~generated_at view =
  `Assoc
    [ "generated_at", `String generated_at
    ; (* The replay counts are the registry's, summed over every Keeper. They
         carry no Keeper's content, so every reader gets them. *)
      "replay", replay_to_json view.replay
    ; "historical_evidence", `List (List.map historical_reference_to_json view.historical_evidence)
    ; "count", `Int (List.length view.runs)
    ; "runs", `List (List.map Fusion_run_registry.run_to_yojson view.runs)
    ]
;;
