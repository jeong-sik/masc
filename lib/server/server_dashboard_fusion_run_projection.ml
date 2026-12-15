module Projection = Fusion_run_projection

type evidence_status = Projection.evidence_status =
  | Recorded
  | Pending
  | Absent

type evidence = Projection.evidence =
  { status : evidence_status
  ; post : Board.post option
  }

type detail = Projection.detail =
  { run : Fusion_run_registry.run
  ; evidence : evidence
  }

type lookup = Projection.lookup =
  | Found of detail
  | Run_absent
  | Run_hidden

let detail_prefix = "/api/v1/dashboard/fusion-runs/"

let evidence_status_to_string = function
  | Recorded -> "recorded"
  | Pending -> "pending"
  | Absent -> "absent"
;;

let find ~reader ~reads_keeper ~registry ~run_id =
  Projection.lookup_run
    ~reads_keeper
    ~find_run:(fun ~run_id -> Fusion_run_registry.get registry ~run_id)
    ~find_post:(fun ~run_id -> Board_dispatch.find_post_by_run_id ~reader ~run_id)
    ~run_id
;;

let evidence_to_yojson evidence =
  `Assoc
    [ "status", `String (evidence_status_to_string evidence.status)
    ; ( "post"
      , match evidence.post with
        | Some post -> Board.post_to_yojson post
        | None -> `Null )
    ]
;;

let to_yojson ~generated_at detail =
  `Assoc
    [ "generated_at", `String generated_at
    ; "run", Fusion_run_registry.run_to_yojson detail.run
    ; "evidence", evidence_to_yojson detail.evidence
    ]
;;

let historical_reference_to_yojson (h : Projection.historical_reference) =
  `Assoc
    [ "run_id", `String h.run_id
    ; "post_id", `String h.post_id
    ; "title", `String h.title
    ; "created_at", `Float h.created_at
    ]
;;

let historical_evidence ~reader ~runs =
  let posts = Board_dispatch.list_posts_by_run_origin ~reader () in
  Projection.historical_evidence_from_posts ~runs ~posts
  |> List.map historical_reference_to_yojson
;;

let replay_to_yojson = function
  | Run_registry_core.Not_replayed -> `Assoc [ "status", `String "not_replayed" ]
  | Run_registry_core.Log_absent -> `Assoc [ "status", `String "absent" ]
  | Run_registry_core.Replayed report ->
      `Assoc
        [ "status", `String (if report.reached_end then "complete" else "incomplete")
        ; "lines_read", `Int report.lines_read
        ; "malformed_lines", `Int report.malformed_lines
        ; "dropped_running", `Int report.dropped_running
        ]
;;

let list_response ~reader ~reads_keeper ~generated_at ~registry =
  let runs = Fusion_run_registry.list_runs registry in
  (* [historical_evidence] reads the Board by [reader]'s rule and takes every
     retained run: a run the registry still holds is not historical, whoever
     may read its Keeper. *)
  let readable = Projection.readable_runs ~reads_keeper runs in
  `Assoc
    [ "generated_at", `String generated_at
    ; (* The replay counts are the registry's, summed over every Keeper. They
         carry no Keeper's content, so every reader gets them. *)
      "replay", replay_to_yojson (Fusion_run_registry.replay_status registry)
    ; "historical_evidence", `List (historical_evidence ~reader ~runs)
    ; "count", `Int (List.length readable)
    ; "runs", `List (List.map Fusion_run_registry.run_to_yojson readable)
    ]
;;

let detail_response ~reader ~reads_keeper ~generated_at ~registry ~path =
  match Server_utils.extract_path_param ~prefix:detail_prefix path with
  | None -> `Bad_request, `Assoc [ "error", `String "run_id is required" ]
  | Some encoded_run_id ->
    let run_id = Uri.pct_decode encoded_run_id in
    if String.equal (String.trim run_id) ""
    then `Bad_request, `Assoc [ "error", `String "run_id is required" ]
    else
      let not_found historical_evidence =
        ( `Not_found
        , `Assoc
            [ "error", `String ("no retained fusion run named " ^ run_id)
            ; "historical_evidence", historical_evidence
            ] )
      in
      match find ~reader ~reads_keeper ~registry ~run_id with
      | Run_absent ->
        not_found
          (match
             Projection.find_historical_reference
               ~find_post:(fun ~run_id ->
                 Board_dispatch.find_post_by_run_id ~reader ~run_id)
               ~run_id
           with
           | Some h -> historical_reference_to_yojson h
           | None -> `Null)
      | Run_hidden ->
        (* Answered as a run the registry does not hold and the Board never
           recorded. A Board reference here would show that the run exists,
           and the list leaves it out of the historical evidence too. *)
        not_found `Null
      | Found detail -> `OK, to_yojson ~generated_at detail
;;
