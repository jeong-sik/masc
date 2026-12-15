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

type historical_reference =
  { run_id : string
  ; post_id : string
  ; title : string
  ; created_at : float
  }

module Run_ids = Set.Make (String)

let has_exact_fusion_origin ~run_id (post : Board.post) =
  match post.origin with
  | Some { source = Some source; fusion_run_id = Some origin_run_id; _ } ->
      String.equal source "fusion" && String.equal origin_run_id run_id
  | Some _ | None -> false

let historical_reference_of_post ~run_id (post : Board.post) =
  { run_id
  ; post_id = Board.Post_id.to_string post.id
  ; title = post.title
  ; created_at = post.created_at
  }

let evidence_of_run ~post (run : Fusion_run_registry.run) =
  let status =
    match post, run.status with
    | Some _, _ -> Recorded
    | None, Fusion_run_registry.Running -> Pending
    | None, Fusion_run_registry.Completed _ -> Absent
  in
  { status; post }

let readable_runs ~reads_keeper runs =
  List.filter (fun (run : Fusion_run_registry.run) -> reads_keeper run.keeper) runs

let historical_evidence_from_posts ~runs ~posts =
  let retained =
    Run_ids.of_list
      (List.map (fun (run : Fusion_run_registry.run) -> run.run_id) runs)
  in
  List.filter_map
    (fun (post : Board.post) ->
      match post.origin with
      | Some { source = Some "fusion"; fusion_run_id = Some run_id; _ }
        when not (Run_ids.mem run_id retained) ->
          Some (historical_reference_of_post ~run_id post)
      | Some _ | None -> None)
    posts

let lookup_run ~reads_keeper ~find_run ~find_post ~run_id =
  match find_run ~run_id with
  | None -> Run_absent
  | Some run when not (reads_keeper run.Fusion_run_registry.keeper) -> Run_hidden
  | Some run ->
      let post =
        match find_post ~run_id with
        | Some post when has_exact_fusion_origin ~run_id post -> Some post
        | Some _ | None -> None
      in
      Found { run; evidence = evidence_of_run ~post run }

let find_historical_reference ~find_post ~run_id =
  match find_post ~run_id with
  | Some post when has_exact_fusion_origin ~run_id post ->
      Some (historical_reference_of_post ~run_id post)
  | Some _ | None -> None
