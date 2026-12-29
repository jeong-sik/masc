(* Board post/thread queries and public operation composition.
   Persistence and each domain service have their own owners. *)

include Board_core_persist

let read_post store ~post_id : (post, board_read_error) Result.t =
  maybe_sweep store;
  match Post_id.of_string_for_read post_id with
  | Error e -> Error e
  | Ok pid ->
    with_lock store (fun () ->
      match Hashtbl.find_opt store.posts (Post_id.to_string pid) with
      | Some post -> Ok post
      | None -> Error (Read_post_not_found post_id))
;;

(* The source gate and the in-memory lookup share the persistence -> state
   lock order. [maybe_sweep] must run before acquiring the persistence lock. *)
let read_post_for_evidence store ~post_id : (post, board_read_error) Result.t =
  maybe_sweep store;
  match Post_id.of_string_for_read post_id with
  | Error error -> Error error
  | Ok pid ->
    with_persist_lock store (fun () ->
      match require_posts_source_readable store with
      | Error error -> Error (Read_source_unavailable error)
      | Ok () ->
        with_lock store (fun () ->
          match Hashtbl.find_opt store.posts (Post_id.to_string pid) with
          | Some post -> Ok post
          | None -> Error (Read_post_not_found post_id)))
;;

(* The comment is looked up under the lock that checked both sources, so an id
   is never called absent while posts or comments were not read whole. *)
let read_comment_and_post store ~comment_id
  : (comment * post, board_read_error) Result.t =
  maybe_sweep store;
  match Comment_id.of_string_for_read comment_id with
  | Error error -> Error error
  | Ok cid ->
    with_persist_lock store (fun () ->
      match
        Result.bind (require_posts_source_readable store) (fun () ->
          require_comments_source_readable store)
      with
      | Error error -> Error (Read_source_unavailable error)
      | Ok () ->
        with_lock store (fun () ->
          match Hashtbl.find_opt store.comments (Comment_id.to_string cid) with
          | None -> Error (Read_comment_not_found comment_id)
          | Some comment ->
            (match Hashtbl.find_opt store.posts (Post_id.to_string comment.post_id) with
             | None -> Error (Read_comment_not_found comment_id)
             | Some post -> Ok (comment, post))))
;;

(* Exact O(1) index lookup, mirroring [read_post] by
   primary key. The index is keyed on the full join string ("trace#turn")
   — never a meta_json substring or a time-window heuristic. A miss returns
   [None] (no scan, no false positive). *)
let find_post_by_turn_ref store ~turn_ref : post option =
  maybe_sweep store;
  with_lock store (fun () ->
    match Hashtbl.find_opt store.posts_by_turn_ref turn_ref with
    | None -> None
    | Some pid -> Hashtbl.find_opt store.posts pid)
;;

let observe_post_and_comments store ~post_id
  : (post * comments_observation, board_read_error) Result.t =
  maybe_sweep store;
  match Post_id.of_string_for_read post_id with
  | Error e -> Error e
  | Ok pid ->
    with_persist_lock store (fun () ->
      match require_posts_source_readable store with
      | Error error -> Error (Read_source_unavailable error)
      | Ok () ->
        with_lock store (fun () ->
          match Hashtbl.find_opt store.posts (Post_id.to_string pid) with
          | None -> Error (Read_post_not_found post_id)
          | Some post -> Ok (post, Board_comments.observe_comments_unlocked store pid)))
;;

let read_post_and_comments store ~post_id
  : (post * comment list, board_read_error) Result.t =
  match observe_post_and_comments store ~post_id with
  | Error _ as error -> error
  | Ok (post, { comments; completeness = Source_complete }) -> Ok (post, comments)
  | Ok (_, { completeness = Source_incomplete error; comments = _ }) ->
    Error (Read_source_unavailable error)
;;

let list_posts store ?(visibility_filter = None) ?hearth ?(limit = 50) () : post list =
  maybe_sweep store;
  with_lock store (fun () ->
    let limit = max 0 limit in
    if limit = 0
    then []
    else (
      let hearth_norm =
        Option.map (fun h -> String.lowercase_ascii (String.trim h)) hearth
      in
      let matches_filters (p : post) =
        (match visibility_filter with
         | None -> true
         | Some v -> p.visibility = v)
        &&
        match hearth_norm with
        | None -> true
        | Some h_norm -> Option.equal String.equal p.hearth (Some h_norm)
      in
      let rec collect seq remaining acc =
        if remaining <= 0
        then List.rev acc
        else (
          match seq () with
          | Seq.Nil -> List.rev acc
          | Seq.Cons ((key : hot_post_key), rest) ->
            (match Hashtbl.find_opt store.posts key.post_id with
             | Some post when matches_filters post ->
               collect rest (remaining - 1) (post :: acc)
             | Some _ -> collect rest remaining acc
             | None ->
               store.hot_post_index <- Hot_post_set.remove key store.hot_post_index;
               collect rest remaining acc))
      in
      collect (Hot_post_set.to_seq store.hot_post_index) limit []))
;;

let current_post_cursor store =
  maybe_sweep store;
  with_lock store (fun () ->
    match Updated_post_set.max_elt_opt store.updated_post_index with
    | Some (updated_at, post_id) -> updated_at, Some post_id
    | None -> Time_compat.now (), None)
;;

let posts_after_cursor store (timestamp, post_id) =
  maybe_sweep store;
  let token = timestamp, Option.value ~default:"" post_id in
  with_lock store (fun () ->
    Updated_post_set.to_seq_from token store.updated_post_index
    |> Seq.filter_map (fun ((updated_at, post_id) as key) ->
      if Float.equal updated_at (fst token) && String.equal post_id (snd token)
      then None
      else
        match Hashtbl.find_opt store.posts post_id with
        | Some post -> Some post
        | None ->
          store.updated_post_index <- Updated_post_set.remove key store.updated_post_index;
          None)
    |> List.of_seq)
;;

(** Lazily traverses [store.recent_post_index] ([created_at DESC, post_id ASC])
    and collects up to [limit] posts satisfying [predicate] without sorting the
    full post table. *)
let search_posts store ~predicate ~limit : post list =
  maybe_sweep store;
  with_lock store (fun () ->
    let limit = max 0 limit in
    if limit = 0
    then []
    else (
      let rec collect seq remaining acc =
        if remaining <= 0
        then List.rev acc
        else (
          match seq () with
          | Seq.Nil -> List.rev acc
          | Seq.Cons ((key : recent_post_key), rest) ->
            (match Hashtbl.find_opt store.posts key.recent_post_id with
             | Some post when predicate post ->
               collect rest (remaining - 1) (post :: acc)
             | Some _ -> collect rest remaining acc
             | None ->
               store.recent_post_index <-
                 Recent_post_set.remove key store.recent_post_index;
               collect rest remaining acc))
      in
      collect (Recent_post_set.to_seq store.recent_post_index) limit []))
;;

let recent_posts_by_author store ~author_matches ~limit : post list =
  maybe_sweep store;
  with_lock store (fun () ->
    Author_map.fold
      (fun author keys newest_first ->
         if author_matches author
         then
           Seq.sorted_merge
             compare_recent_post_key
             (Recent_post_set.to_seq keys)
             newest_first
         else newest_first)
      store.recent_posts_by_author
      Seq.empty
    |> Seq.filter_map (fun (key : recent_post_key) ->
      Hashtbl.find_opt store.posts key.recent_post_id)
    |> Seq.take (max 0 limit)
    |> List.of_seq)
;;

(** Count posts with [created_at] in [[since, until]] by walking
    [store.recent_post_index] ([created_at DESC]) and stopping once keys drop
    below [since]. Avoids copying or re-sorting the full post table and has no
    arbitrary page limit. *)
let count_posts_in_window store ~since ~until =
  if not (Float.is_finite since && Float.is_finite until) || since > until then None
  else (
    maybe_sweep store;
    with_persist_lock store (fun () ->
      match require_posts_source_readable store with
      | Error _ -> None
      | Ok () ->
        with_lock store (fun () ->
          let upper_bound = { recent_created_at = until; recent_post_id = "" } in
          let rec count seq acc =
            match seq () with
            | Seq.Nil -> acc
            | Seq.Cons ((key : recent_post_key), rest) ->
              if key.recent_created_at < since
              then acc
              else (
                match Hashtbl.find_opt store.posts key.recent_post_id with
                | Some post ->
                  let next_acc =
                    if post.created_at >= since && post.created_at <= until
                    then acc + 1
                    else acc
                  in
                  count rest next_acc
                | None ->
                  store.recent_post_index <-
                    Recent_post_set.remove key store.recent_post_index;
                  count rest acc)
          in
          Some (count (Recent_post_set.to_seq_from upper_bound store.recent_post_index) 0))))
;;

(** {1 Comment Operations} *)

include Board_comments

(** {1 Reactions} *)

include Board_reactions

include Board_sub_boards
