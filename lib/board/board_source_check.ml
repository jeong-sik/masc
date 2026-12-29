open Board_types

let unavailable = Error (Io_error "Board data is unavailable.")

(* Only a contradiction of the captured source makes it due for the existing
   recovery reader. Guard contention and cleanup failures are pre-effect
   refusals. A reserved cause must leave the persistence mutex unpoisoned. *)
let check store ~io ~workspace ~path ~expected ~observe_refusal ~refusal =
  let defer = Option.iter (fun (exn, bt) ->
    Board_posts_source.defer_reserved ~result:unavailable exn bt) in
  match Board_workspace_binding.revalidate store.workspace_binding workspace with
  | Error rejection ->
    defer (Option.bind (Board_workspace_binding.raised rejection)
      Board_posts_source.reserved_exception);
    unavailable
  | Ok () ->
    match Board_source_io.guard io path ~expected ~f:ignore with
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
      ~expected:(Fs_compat.Same_version observation.version)
      ~observe_refusal:(Board_posts_source.observe_guard_refusal store observation)
      ~refusal:Board_posts_source.refusal
  | Posts_unobserved | Posts_refused _ | Posts_unsettled _ -> unavailable

let check_comments store =
  match store.comments_source with
  | Comments_readable { observation; _ } ->
    check store ~io:store.comments_source_io
      ~workspace:observation.workspace_observation ~path:observation.source_path
      ~expected:(Fs_compat.Same_version observation.version)
      ~observe_refusal:(Board_comments_source.observe_guard_refusal store observation)
      ~refusal:Board_comments_source.refusal
  | Comments_unobserved | Comments_publishing _ | Comments_refused _
  | Comments_unsettled _ -> unavailable

let check_policy store policy =
  check store ~io:store.sub_boards_source_io
    ~workspace:policy.policy_workspace ~path:policy.policy_path
    ~expected:(Fs_compat.Same_content policy.policy_snapshot)
    ~observe_refusal:(Board_sub_boards_source.observe_guard_refusal store policy)
    ~refusal:Board_sub_boards_source.refusal
