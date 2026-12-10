type evidence_status =
  | Recorded
  | Pending
  | Absent

type evidence =
  { status : evidence_status
  ; post : Board.post option
  }

type detail =
  { run : Fusion_run_registry.run
  ; evidence : evidence
  }

type lookup =
  | Found of detail
  | Run_absent
  | Run_hidden

let detail_prefix = "/api/v1/dashboard/fusion-runs/"

let evidence_status_to_string = function
  | Recorded -> "recorded"
  | Pending -> "pending"
  | Absent -> "absent"
;;

let has_exact_fusion_origin ~run_id (post : Board.post) =
  match post.origin with
  | Some { source = Some source; fusion_run_id = Some origin_run_id; _ } ->
    String.equal source "fusion" && String.equal origin_run_id run_id
  | Some _ | None -> false
;;

(* RFC keeper-events-reach-their-readers D6: a run is shown only to a caller
   who reads its Keeper with [Private_read]. *)
let find ~reader ~reads_keeper ~registry ~run_id =
  match Fusion_run_registry.get registry ~run_id with
  | None -> Run_absent
  | Some run when not (reads_keeper run.Fusion_run_registry.keeper) -> Run_hidden
  | Some run ->
    let post =
      match Board_dispatch.find_post_by_run_id ~reader ~run_id with
      | Some post when has_exact_fusion_origin ~run_id post -> Some post
      | Some _ | None -> None
    in
    let status =
      match post, run.status with
      | Some _, _ -> Recorded
      | None, Fusion_run_registry.Running -> Pending
      | None, Fusion_run_registry.Completed _ -> Absent
    in
    Found { run; evidence = { status; post } }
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

let list_response ~reader ~reads_keeper ~generated_at ~registry =
  Fusion_run_list_view.view_to_json
    ~generated_at
    (Fusion_run_list_view.observe ~reader ~reads_keeper ~registry)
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
          (match Board_dispatch.find_post_by_run_id ~reader ~run_id with
           | Some post when has_exact_fusion_origin ~run_id post ->
               Fusion_run_list_view.historical_reference_to_json
                 (Fusion_run_list_view.historical_reference_of_post post ~run_id)
           | Some _ | None -> `Null)
      | Run_hidden ->
        (* Answered as a run the registry does not hold and the Board never
           recorded. A Board reference here would show that the run exists,
           and the list leaves it out of the historical evidence too. *)
        not_found `Null
      | Found detail -> `OK, to_yojson ~generated_at detail
;;
