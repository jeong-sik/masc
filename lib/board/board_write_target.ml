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

let unavailable = Error (Io_error "Board data is unavailable.")

(* Only a contradiction of the captured source makes it due for the existing
   recovery reader. Guard contention and cleanup failures are pre-effect
   refusals. A reserved cause must leave the persistence mutex unpoisoned. *)
let check store ~io ~workspace ~path ~snapshot ~observe_refusal ~refusal =
  let defer = Option.iter (fun (exn, bt) ->
    Board_posts_source.defer_reserved ~result:unavailable exn bt) in
  match Board_workspace_binding.revalidate store.workspace_binding workspace with
  | Error rejection ->
    defer (Option.bind (Board_workspace_binding.raised rejection)
      Board_posts_source.reserved_exception);
    unavailable
  | Ok () ->
    let guard = match io with
      | None -> Fs_compat.with_private_jsonl_snapshot_guard_result
      | Some io -> Fs_compat.with_private_jsonl_snapshot_guard_with_io_for_testing ~io in
    match guard path ~expected:snapshot ~f:ignore with
    | Guard_executed { cleanup_failures = []; _ } -> Ok false
    | Guard_executed { cleanup_failures; _ } ->
      List.iter (fun failure -> defer (Board_posts_source.reserved_transaction
        failure.Fs_compat.guard_error)) cleanup_failures;
      unavailable
    | Guard_refused failure ->
      observe_refusal failure;
      defer (Board_posts_source.reserved_transaction failure.guard_error);
      match refusal store with
      | Board_source_file.Read_again | Read_again_once_changed _ -> Ok true
      | Not_refused -> unavailable

let check_posts store =
  match store.posts_source with
  | Posts_readable { observation; _ } ->
    check store ~io:store.posts_source_io.posts
      ~workspace:observation.workspace_observation ~path:observation.source_path
      ~snapshot:observation.snapshot
      ~observe_refusal:(Board_posts_source.observe_guard_refusal store observation)
      ~refusal:Board_posts_source.refusal
  | Posts_unobserved | Posts_refused _ | Posts_unsettled _ -> unavailable

let check_comments store =
  match store.comments_source with
  | Comments_readable { observation; _ } ->
    check store ~io:store.comments_source_io
      ~workspace:observation.workspace_observation ~path:observation.source_path
      ~snapshot:observation.snapshot
      ~observe_refusal:(Board_comments_source.observe_guard_refusal store observation)
      ~refusal:Board_comments_source.refusal
  | Comments_unobserved | Comments_publishing _ | Comments_refused _
  | Comments_unsettled _ | Comments_recovered _ -> unavailable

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
        let* posts = check_posts store in
        let* comments = if needs_comments then check_comments store else Ok false in
        Ok (posts || comments)) in
    if not changed then Ok ()
    else (
      ignore (Board_store_load.reobserve store);
      Board_core.with_persist_lock store (fun () ->
        let* () = Board_posts_source.require_readable store in
        if needs_comments then Board_comments_source.require_readable store else Ok ()))
