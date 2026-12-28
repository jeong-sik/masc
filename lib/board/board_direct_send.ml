open Board_types
open Result.Syntax

type t =
  | Ordinary of post
  | Keyed of post * Direct_submission.t * Direct_submission.receipt

let prepare submission ~confirmed_targets ~ttl_hours (post : post) =
  match submission with
  | None -> Ok (Ordinary post)
  | Some action ->
    (* Every variable input to a keyed send belongs in the receipt.
       Attachments and automation have separate publication effects. *)
    match post.visibility, post.post_kind, confirmed_targets with
    | Direct, Human_post, Some (_ :: _ as targets)
      when ttl_hours = Limits.default_ttl_hours && Option.is_none post.meta_json
        && Option.is_none post.thread_id && Option.is_none post.origin
        && List.is_empty post.attachment_ids ->
      let receipt =
        Direct_submission.receipt action ~author:post.author ~title:post.title
          ~body:post.body ~hearth:post.hearth ~targets
      in
      Ok (Keyed (post, action, receipt))
    | (Direct | Internal | Public | Unlisted),
      (Human_post | Automation_post | System_post), _ ->
      Error (Validation_error "Only a confirmed Direct text post can carry a submission.")

type decision = Append of post | Existing of post

let unavailable = Error (Io_error "Could not verify the original Direct post.")

(* Consult the last row of each post, including after a rewrite or fresh
   load. Two different posts claiming one send cannot establish a result. *)
let find store receipt =
  let* () = Board_posts_source.require_readable store in
  match store.posts_source with
  | Posts_unobserved | Posts_refused _ | Posts_unsettled _ -> unavailable
  | Posts_readable { rows; _ } ->
    Board_row_index.fold (fun _ (post : post) found ->
      match post.direct_submission with
      | Some saved when Direct_submission.same_key saved receipt ->
        (match found with
         | Ok None -> Ok (Some (post, saved))
         | Ok (Some _) | Error _ -> unavailable)
      | Some _ | None -> found) rows (Ok None)

let confirm_sources store policy =
  let* changed = Board_source_check.check_posts store in
  if changed then unavailable
  else match policy with
    | None -> Ok ()
    | Some observation ->
      let* changed = Board_source_check.check_policy store observation in
      if changed then unavailable else Ok ()

let decide store ~policy = function
  | Ordinary post -> Ok (Append post)
  | Keyed (draft, action, receipt) ->
    let* found = find store receipt in
    match found, action with
    | None, Direct_submission.Publish _ ->
      (* The append guards the same source snapshot on a miss. *)
      Ok (Append { draft with direct_submission = Some receipt })
    | None, Direct_submission.Recover _ ->
      let* () = confirm_sources store policy in
      Error (Validation_error "No matching Direct post was found. Nothing was sent.")
    | Some (post, saved), (Direct_submission.Publish _ | Direct_submission.Recover _) ->
      let* () = confirm_sources store policy in
      if Agent_id.compare post.author draft.author <> 0
         || not (Direct_submission.same_request saved receipt)
      then Error (Validation_error "The submission belongs to a different Direct post.")
      else if post.expires_at > 0. && post.expires_at < Time_compat.now () then
        Error (Validation_error "The original Direct post has expired.")
      else Ok (Existing post)
