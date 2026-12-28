open Board_types
open Result.Syntax

type t = Post of string | Comment of string | Reply of string * string option

(* Invalid input belongs to the operation's own validation. A model hit
   already goes through its usual locked, byte-exact write admission. *)
let absent store target =
  let missing_post id = not (Hashtbl.mem store.posts (Post_id.to_string id)) in
  let missing_comment id = not (Hashtbl.mem store.comments (Comment_id.to_string id)) in
  match target with
  | Post id -> Result.fold ~ok:missing_post ~error:(fun _ -> false) (Post_id.of_string id)
  | Comment id ->
    (match Comment_id.of_string id with
     | Error _ -> false
     | Ok id ->
       match Hashtbl.find_opt store.comments (Comment_id.to_string id) with
       | None -> true
       | Some comment -> missing_post comment.post_id)
  | Reply (post_id, parent_id) ->
    match Post_id.of_string post_id, Option.map Comment_id.of_string parent_id with
    | Ok post, None -> missing_post post
    | Ok post, Some (Ok parent) -> missing_post post || missing_comment parent
    | Error _, _ | _, Some (Error _) -> false

let prepare ?(confirm_current = false) store target =
  let missing () = Board_core.with_lock store (fun () -> absent store target) in
  let needs_comments = match target with Post _ -> false | Reply _ | Comment _ -> true in
  if not (confirm_current || missing ()) then Ok ()
  else
    let* changed = Board_core.with_persist_lock store (fun () ->
      if not (confirm_current || missing ()) then Ok false
      else
        let* () = Board_core_persist.require_model_reload_allowed store ~path:(Board_paths.persist_path store)
          |> Result.map_error (fun _ -> Io_error "Board data is unavailable.") in
        let* posts = Board_source_check.check_posts store in
        let* comments =
          if needs_comments then Board_source_check.check_comments store else Ok false in
        Ok (posts || comments)) in
    if not changed then Ok ()
    else (
      ignore (Board_store_load.reobserve store);
      Board_core.with_persist_lock store (fun () ->
        let* () = Board_posts_source.require_readable store in
        if needs_comments then Board_comments_source.require_readable store else Ok ()))
