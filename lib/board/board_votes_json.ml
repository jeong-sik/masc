(** JSON row decoders and persisted row loaders for board voting state. *)

include Board_core

(* One owner for every "loaded N <noun>" line. A parse failure keeps the
   rows accepted so far, so the Error arm says partial load at warn: the
   old info line read as a clean load. *)
let log_loaded ~noun ~loaded ~path ~elapsed = function
  | Ok () ->
    if loaded > 0
    then Log.BoardLog.info "loaded %d %s from %s in %.3fs" loaded noun path elapsed
    else Log.BoardLog.debug "loaded 0 %s from %s in %.3fs" noun path elapsed
  | Error (_, cause) ->
    let reason =
      match cause with Failure detail -> detail | _ -> Printexc.to_string cause in
    Log.BoardLog.warn "partial load: kept %d %s from %s in %.3fs: %s"
      loaded noun path elapsed reason

let replace_loaded_posts store posts =
  let before = Hashtbl.copy store.posts in
  (* A post read again keeps the later activity time: what gave it, a comment
     that is gone since, may be in no table and not yet in the post's row. *)
  let keep_activity id (post : post) =
    match Hashtbl.find_opt before id with
    | Some (known : post) when known.updated_at > post.updated_at ->
      { post with updated_at = known.updated_at }
    | Some _ | None -> post
  in
  Hashtbl.clear store.posts;
  Hashtbl.clear store.posts_by_turn_ref;
  Board_content_removal.forget_scan store;
  List.iter (fun (post : post) ->
    let id = Post_id.to_string post.id in
    Hashtbl.replace store.posts id (keep_activity id post);
    index_post_origin store post) posts;
  store.post_count := Hashtbl.length store.posts;
  (* More rows than posts: the process that changed one ended before the row it
     replaced was gone. *)
  if Hashtbl.length store.posts < List.length posts then
    Board_core_persist.mark_rewrite store Rewrites.Posts;
  rebuild_hot_post_index store;
  store.karma_cache <- None

let replace_loaded_comments store comments =
  Hashtbl.clear store.comments;
  Hashtbl.clear store.comments_by_post;
  Board_content_removal.forget_scan store;
  List.iter (fun (comment : comment) ->
    Hashtbl.replace store.comments (Comment_id.to_string comment.id) comment) comments;
  (* Build [comments_by_post] from the deduplicated [store.comments] table in
     O(N) rather than scanning each post's existing id list with [List.mem]
     (O(K^2) per post under the store mutex, >2M comparisons on live data). *)
  Hashtbl.iter (fun id (comment : comment) ->
    let post_id = Post_id.to_string comment.post_id in
    let ids = match Hashtbl.find_opt store.comments_by_post post_id with
      | Some ids -> ids | None -> [] in
    Hashtbl.replace store.comments_by_post post_id (id :: ids)) store.comments;
  store.karma_cache <- None

let merge_loaded_comments store comments =
  Board_content_removal.forget_scan store;
  List.iter (fun (comment : comment) ->
    Hashtbl.replace store.comments (Comment_id.to_string comment.id) comment) comments;
  Hashtbl.clear store.comments_by_post;
  Hashtbl.iter (fun id (comment : comment) ->
    let pid = Post_id.to_string comment.post_id in
    let ids = match Hashtbl.find_opt store.comments_by_post pid with
      | None -> [] | Some ids -> ids in
    Hashtbl.replace store.comments_by_post pid (id :: ids)) store.comments;
  invalidate_comment_caches store

let merge_loaded_posts store posts =
  Board_content_removal.forget_scan store;
  List.iter (fun (post : post) ->
    Hashtbl.replace store.posts (Post_id.to_string post.id) post;
    index_post_origin store post) posts;
  store.post_count := Hashtbl.length store.posts;
  rebuild_hot_post_index store;
  invalidate_post_caches store

let load_persisted_posts store =
  with_persist_lock store (fun () ->
    let path = Board_paths.persist_path store in
    let open Result.Syntax in
    let* () = Board_core_persist.require_model_reload_allowed store ~path in
    let t0 = Time_compat.now () in
    let error failure = Error (path,
      Failure (show_board_error (posts_source_failure_to_board_error failure))) in
    let outcome = read_posts_source store in
    let outcome, result =
      try with_lock store (fun () ->
        let result = match outcome with
          | Posts_complete { posts; _ } -> replace_loaded_posts store posts; Ok (List.length posts)
          | Posts_partial { posts; errors; _ } ->
            merge_loaded_posts store posts; error (Posts_rows_rejected errors)
          | Posts_unavailable { failure; _ } -> error failure in
        publish_posts_read store outcome;
        outcome, result)
      with exception_ ->
        let outcome, failure = Board_posts_source.fail_read store outcome ~stage:Project_posts
            exception_ (Printexc.get_raw_backtrace ()) in
        outcome, error failure in
    try
      (* This first finishes retained read/cleanup causes before logging. *)
      finish_posts_read outcome;
      let loaded = match outcome with
        | Posts_complete { posts; _ } | Posts_partial { posts; _ } -> List.length posts
        | Posts_unavailable _ -> 0 in
      log_loaded ~noun:"posts" ~loaded ~path ~elapsed:(Time_compat.now () -. t0)
        (Result.map (fun _ -> ()) result);
      result
    with
    | Board_posts_source.Reserved_settlement _ as carrier -> raise carrier
    | exception_ ->
      let outcome, failure = Board_posts_source.fail_read store outcome ~stage:Report_source
          exception_ (Printexc.get_raw_backtrace ()) in
      (* The prefix was already reported once; do not log it a second time. *)
      Board_posts_source.finish_read outcome;
      error failure)
;;

let load_comments_under_persistence store ~derive =
  let module Source = Board_comments_source in
    let path = Board_paths.comments_path store in
    let open Result.Syntax in
    let* () = Board_core_persist.require_model_reload_allowed store ~path in
    let t0 = Time_compat.now () in
    let error failure = Error (path, Failure (show_board_error (Source.failure_to_board_error failure))) in
    let outcome = Source.read store in
    let outcome, result =
      try
        let result = with_lock store (fun () ->
          let result = match outcome with
            | Source.Complete { comments; _ } ->
              replace_loaded_comments store comments;
              derive ();
              Ok (List.length comments)
            | Source.Partial { comments; errors; _ } ->
              merge_loaded_comments store comments;
              error (Comments_rows_rejected errors)
            | Source.Display_only { comments; failure; _ } ->
              merge_loaded_comments store comments;
              error failure
            | Source.Unavailable { failure; _ } -> error failure in
          Source.publish_read store outcome;
          result) in
        outcome, result
      with exception_ ->
        let outcome = Source.fail_read store outcome ~stage:Project_comments exception_
            (Printexc.get_raw_backtrace ()) in
        let result = match outcome with
          | Source.Unavailable { failure; _ } -> error failure
          | Source.Complete _ | Source.Partial _ | Source.Display_only _ -> error Comments_publication_pending in
        outcome, result in
    try
      let _ = Source.finish_read outcome in
      List.iter (fun diagnostic -> record_persist_error ~where:"comments read settlement"
        (Source.diagnostic_to_string diagnostic)) (Source.read_diagnostics outcome);
      let loaded = match outcome with
        | Source.Complete { comments; _ } | Source.Partial { comments; _ }
        | Source.Display_only { comments; _ } -> List.length comments
        | Source.Unavailable _ -> 0 in
      log_loaded ~noun:"comments" ~loaded ~path ~elapsed:(Time_compat.now () -. t0)
        (Result.map (fun _ -> ()) result);
      result
    with
    | Board_posts_source.Reserved_settlement _ as carrier -> raise carrier
    | exception_ ->
      let outcome = Source.fail_read store outcome ~stage:Report_comments exception_
          (Printexc.get_raw_backtrace ()) in
      let _ = Source.finish_read outcome in
      (match outcome with
       | Source.Unavailable { failure; _ } -> error failure
       | Source.Complete _ | Source.Partial _ | Source.Display_only _ -> error Comments_publication_pending)
;;

let load_persisted_comments store =
  with_persist_lock store (fun () -> load_comments_under_persistence store ~derive:ignore)
