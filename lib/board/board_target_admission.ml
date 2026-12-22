open Board_types
open Result.Syntax

type t = {
  post_id : Post_id.t;
  parent : posts_source_observation;
  comment : comments_source_observation option;
}

let unavailable () = Error (Io_error "Board data is unavailable.")

let capture store ~reader ~(target : reaction_target) =
  let target_type = reaction_target_type_of_target target in
  let target_id = reaction_target_id_to_string target in
  let* parent, posts = match store.posts_source with
    | Posts_readable { observation; rows; _ } when
        String.equal observation.source_path (Board_paths.persist_path store) -> Ok (observation, rows)
    | Posts_readable _ | Posts_unobserved | Posts_refused _ | Posts_unsettled _ -> unavailable () in
  let* comment = match target_type with
    | Reaction_post -> Ok None
    | Reaction_comment ->
      (match store.comments_source with
       | Comments_readable { observation; rows; _ } when
           String.equal observation.source_path (Board_paths.comments_path store) -> Ok (Some (observation, rows))
       | Comments_readable _ | Comments_unobserved | Comments_publishing _
       | Comments_refused _ | Comments_unsettled _ | Comments_recovered _ -> unavailable ()) in
  let* post_id = match target, comment with
    | Reaction_post_target pid, None -> Ok pid
    | Reaction_comment_target _, Some (_, comments) ->
      (match Board_row_index.find target_id comments, Hashtbl.find_opt store.comments target_id with
       | None, (None | Some _) | Some _, None -> Error (Comment_not_found target_id)
       | Some canonical, Some cached when cached.post_id = canonical.post_id
           && cached.author = canonical.author && cached.audience = canonical.audience ->
         Ok canonical.post_id
       | Some _, Some _ -> unavailable ())
    | Reaction_post_target _, Some _ | Reaction_comment_target _, None ->
        unavailable () in
  let key = Post_id.to_string post_id in
  let missing () = Error (match target_type with
    | Reaction_post -> Post_not_found target_id
    | Reaction_comment -> Comment_not_found target_id) in
  let* post = match Board_row_index.find key posts with
    | None -> missing ()
    | Some post -> Ok post in
  if not (Board_access.can_read ~reader post) then missing ()
  else
    (* The counts and updated_at in memory can be ahead of the row. Authority
       and routing fields must agree before a fresh source authorizes a cached
       model. *)
    match Hashtbl.find_opt store.posts key with
    | None -> missing ()
    | Some cached when cached.author = post.author && cached.visibility = post.visibility
        && cached.audience = post.audience && cached.closed = post.closed
        && cached.hearth = post.hearth -> Ok { post_id; parent; comment = Option.map fst comment }
    | Some _ -> unavailable ()

let revalidate store admission =
  try
    let* () = Board_workspace_binding.revalidate store.workspace_binding
        admission.parent.workspace_observation in
    match admission.comment with
    | None -> Ok ()
    | Some comment -> Board_workspace_binding.revalidate store.workspace_binding
        comment.workspace_observation
  with exception_ -> Error (Board_workspace_binding.Raised {
    exception_; backtrace = Printexc.get_raw_backtrace () })

type dependency = Parent_posts | Parent_comments
type refusal = {
  dependency : dependency;
  failure : Fs_compat.private_jsonl_guard_failure;
  cleanup_failures : Fs_compat.private_jsonl_guard_failure list;
}
type 'a guarded =
  | Refused of refusal
  | Executed of { value : 'a; cleanup_failures : Fs_compat.private_jsonl_guard_failure list }

let with_guard io path ~expected ~f = match io with
  | None -> Fs_compat.with_private_jsonl_snapshot_guard_result path ~expected ~f
  | Some io -> Fs_compat.with_private_jsonl_snapshot_guard_with_io_for_testing ~io path ~expected ~f

let guard admission ~posts_io ~comments_io ~f =
  let parent = admission.parent in
  match admission.comment with
  | None ->
    (match with_guard posts_io parent.source_path ~expected:parent.snapshot ~f with
     | Fs_compat.Guard_refused failure -> Refused {
         dependency = Parent_posts; failure; cleanup_failures = [] }
     | Fs_compat.Guard_executed { value; cleanup_failures } -> Executed { value; cleanup_failures })
  | Some comment ->
    match with_guard posts_io parent.source_path ~expected:parent.snapshot ~f:(fun () ->
      with_guard comments_io comment.source_path ~expected:comment.snapshot ~f) with
    | Fs_compat.Guard_refused failure -> Refused {
        dependency = Parent_posts; failure; cleanup_failures = [] }
    | Fs_compat.Guard_executed { value = Fs_compat.Guard_refused failure; cleanup_failures } ->
      Refused { dependency = Parent_comments; failure; cleanup_failures }
    | Fs_compat.Guard_executed {
        value = Fs_compat.Guard_executed { value; cleanup_failures = comment_cleanup };
        cleanup_failures = parent_cleanup } ->
      Executed { value; cleanup_failures = comment_cleanup @ parent_cleanup }

let observe_refusal store admission refusal = match refusal.dependency with
  | Parent_posts -> Board_posts_source.observe_guard_refusal store admission.parent refusal.failure
  | Parent_comments ->
    match admission.comment with
    | None -> ()
    | Some comment -> Board_comments_source.observe_guard_refusal store comment refusal.failure
