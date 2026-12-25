open Board_types
open Result.Syntax

type t = {
  parent : posts_source_observation;
  policy : sub_boards_source_observation option;
}

let unavailable () = Error (Io_error "Board data is unavailable.")

let validate_parent ~reader ~post_id ~audience ~find_post (post : post) =
  if not (Board_access.can_read ~reader post) then Error (Post_not_found post_id)
  else match post.closed with
  | Some closed ->
    let message = match Option.bind closed.successor_id find_post with
      | Some successor when Board_access.can_read ~reader successor ->
        Printf.sprintf "Post %s is closed; see successor %s"
          post_id (Post_id.to_string successor.id)
      | Some _ | None -> Printf.sprintf "Post %s is closed" post_id in
    Error (Validation_error message)
  | None ->
    match post.visibility, audience with
    | (Public | Unlisted | Internal), (Thread_participants | Broadcast | Discoverable | Targets _) -> Ok ()
    | Direct, Thread_participants -> Ok ()
    | Direct, (Broadcast | Discoverable) ->
      Error (Validation_error "Direct Board comments cannot broadcast")
    | Direct, Targets targets ->
      let readers = post.author :: (match post.audience with
        | Some (Targets targets) -> targets
        | Some (Broadcast | Thread_participants | Discoverable) | None -> []) in
      if List.for_all (fun target -> List.exists (fun reader ->
          String.equal (Agent_id.to_string target) (Agent_id.to_string reader)) readers) targets
      then Ok ()
      else Error (Validation_error "Direct Board comments can address only the parent post's readers")

let capture store ~reader (comment : comment) =
  let* parent, posts = match store.posts_source with
    | Posts_readable { observation; rows; _ } when
        String.equal observation.source_path (Board_paths.persist_path store) -> Ok (observation, rows)
    | Posts_readable _ | Posts_unobserved | Posts_refused _ | Posts_unsettled _ -> unavailable () in
  let post_id = Post_id.to_string comment.post_id in
  let* post = Option.to_result ~none:(Post_not_found post_id) (Board_row_index.find post_id posts) in
  let* audience = match comment.audience with
    | Some audience -> Ok audience
    | None -> Error (Validation_error "Comment audience is unavailable.") in
  let* () = validate_parent ~reader ~post_id ~audience post
      ~find_post:(fun id -> Board_row_index.find (Post_id.to_string id) posts) in
  (* A public source-only settlement can leave an older model behind. That
     model drives routing and commit, so a fresh source cannot authorize its
     old access/hearth fields. The counts in memory can be ahead of the row. *)
  let* () = match Hashtbl.find_opt store.posts post_id with
    | None -> Error (Post_not_found post_id)
    | Some cached ->
      if cached.author = post.author && cached.visibility = post.visibility
         && cached.audience = post.audience && cached.closed = post.closed
         && cached.hearth = post.hearth then Ok () else unavailable () in
  let* policy = Board_policy_admission.capture store
      ~author_id:comment.author ~hearth:post.hearth in
  Ok { parent; policy }
