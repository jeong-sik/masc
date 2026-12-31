open Repo_manager_types

open Result.Syntax

type advance_outcome =
  | Advanced of { onto : Branch.t; behind : int }
  | Already_current
  | Skipped_dirty of { staged : int; unstaged : int; conflicted : int }
  | Skipped_not_on_default_branch of { default : Branch.t; current : string }
  | Fast_forward_refused of { behind : int; reason : string }
  | Advance_inspect_failed of { reason : string }

let advance_outcome_label = function
  | Advanced _ -> "advanced"
  | Already_current -> "already_current"
  | Skipped_dirty _ -> "skipped_dirty"
  | Skipped_not_on_default_branch _ -> "skipped_not_on_default_branch"
  | Fast_forward_refused _ -> "fast_forward_refused"
  | Advance_inspect_failed _ -> "advance_inspect_failed"

(* A fetch alone never moves the
   working tree, so managed clones drift arbitrarily far behind their remote
   while reporting a clean "변경 없음" state to every reader (IDE workspace
   tree/file/diff/blame). After a successful fetch we advance the checked-out
   default branch to the fetched remote ref — work-preserving:

   - tracked local modifications (staged/unstaged/conflicted) skip the move;
   - a non-default checkout (feature branch, detached HEAD) skips the move;
   - [git merge --ff-only] refuses divergence instead of rewriting history.

   Every skip is a typed outcome the caller must consume; none of them is an
   [Error] because the fetch itself succeeded and refs are current. *)
let advance_working_tree ~local_path ~(default : Branch.t) : advance_outcome =
  match Repo_git.ahead_behind ~local_path ~branch:default () with
  | Error reason -> Advance_inspect_failed { reason }
  | Ok (0, _ahead) -> Already_current
  | Ok (behind, _ahead) -> (
      match Repo_git.current_branch ~local_path () with
      | Error reason -> Advance_inspect_failed { reason }
      | Ok current when not (String.equal current (default :> string)) ->
          Skipped_not_on_default_branch { default; current }
      | Ok _default -> (
          match Repo_git.status_summary ~local_path () with
          | Error reason -> Advance_inspect_failed { reason }
          | Ok summary
            when summary.Repo_git.staged_files > 0
                 || summary.Repo_git.unstaged_files > 0
                 || summary.Repo_git.conflicted_files > 0 ->
              Skipped_dirty
                {
                  staged = summary.Repo_git.staged_files;
                  unstaged = summary.Repo_git.unstaged_files;
                  conflicted = summary.Repo_git.conflicted_files;
                }
          | Ok _clean -> (
              match Repo_git.fast_forward ~local_path ~branch:default with
              | Ok () -> Advanced { onto = default; behind }
              | Error reason -> Fast_forward_refused { behind; reason })))

(* The syncs this process is running, one entry each: a manual one can overlap
   the periodic one. The stored [Cloning] tells readers the same, but it stays
   behind when the process ends during a sync. *)
let in_flight : (string * repository_id) list Atomic.t = Atomic.make []

let rec change_in_flight change =
  let before = Atomic.get in_flight in
  if not (Atomic.compare_and_set in_flight before (change before)) then
    change_in_flight change

let is_syncing ~base_path id =
  List.exists
    (fun (syncing_base, syncing_id) ->
      String.equal syncing_base base_path && String.equal syncing_id id)
    (Atomic.get in_flight)

let while_syncing ~base_path id sync =
  let entry = (base_path, id) in
  change_in_flight (fun entries -> entry :: entries);
  Fun.protect sync ~finally:(fun () ->
      change_in_flight (List.filter (fun other -> other != entry)))

(* The sync's own [reason] goes to its caller even when this write fails. *)
let persist_sync_failure ~base_path repo_id reason =
  let not_stored detail =
    Log.Misc.warn "repo_sync: %s: the failed sync (%s) was not stored: %s" repo_id
      reason detail
  in
  match Repo_store.end_sync ~base_path repo_id (Error reason) with
  | Stdlib.Ok () -> ()
  | Stdlib.Error detail -> not_stored detail
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn -> not_stored (Printexc.to_string exn)

(* The folder to sync, or its refusal, which the row then shows as it shows a
   failed fetch. *)
let folder_to_sync ~base_path repo =
  let folder = Repo_store.git_folder ~base_path repo in
  Result.iter_error (persist_sync_failure ~base_path repo.id) folder;
  folder

let cancelled = function
  | Eio.Cancel.Cancelled _ -> true
  | _ -> false

(* The sync of a repository whose row says [Cloning]. Cancelled, it stores that
   end, the wait for its last status write included. *)
let finish_sync ~base_path repo : (advance_outcome, string) result =
  try
    let* local_path = folder_to_sync ~base_path repo in
    let repo_with_path = { repo with local_path } in
    let sync_result =
      try
        if Sys.file_exists local_path then
          Repo_git.fetch ~repository:repo_with_path
        else
          match Repo_git.clone ~repository:repo_with_path with
          | Stdlib.Error msg -> Stdlib.Error msg
          | Stdlib.Ok () -> Repo_git.fetch ~repository:repo_with_path
      with exn when not (cancelled exn) ->
        Stdlib.Error (Printexc.to_string exn)
    in
    match sync_result with
    | Stdlib.Error msg ->
        persist_sync_failure ~base_path repo.id msg;
        Stdlib.Error msg
    | Stdlib.Ok _branches ->
        let default_branch, outcome =
          try
            let default_branch = Repo_git.default_branch ~local_path () in
            let outcome =
              match default_branch with
              | Stdlib.Error reason -> Advance_inspect_failed { reason }
              | Stdlib.Ok None ->
                Advance_inspect_failed { reason = Repo_git.default_branch_not_recorded }
              | Stdlib.Ok (Some default) -> advance_working_tree ~local_path ~default
            in
            default_branch, outcome
          with exn when not (cancelled exn) ->
            let bt = Printexc.get_raw_backtrace () in
            persist_sync_failure ~base_path repo.id (Printexc.to_string exn);
            Printexc.raise_with_backtrace exn bt
        in
        let* () =
          match default_branch with
          | Stdlib.Ok read -> Repo_store.record_default_branches ~base_path [ (repo, read) ]
          | Stdlib.Error _ -> Stdlib.Ok ()
        in
        let* () = Repo_store.end_sync ~base_path repo.id Active in
        Stdlib.Ok outcome
  with Eio.Cancel.Cancelled _ as exn ->
    let bt = Printexc.get_raw_backtrace () in
    Eio.Cancel.protect (fun () ->
      persist_sync_failure ~base_path repo.id "sync cancelled");
    Printexc.raise_with_backtrace exn bt

(* A sync cancelled while it waits to write [Cloning] has done nothing, and the
   row stays as it was: a paused repository stays paused. *)
let sync_repository ~base_path repo =
  while_syncing ~base_path repo.id (fun () ->
    let* () = Repo_store.update_status ~base_path repo.id Cloning in
    finish_sync ~base_path repo)

let should_sync repo ~syncing ~now =
  repo.auto_sync && (not syncing)
  &&
  match repo.status with
  | Paused -> false
  | Cloning -> true
  | Active | Error _ ->
    Int64.sub now repo.updated_at >= Int64.of_int (repo.sync_interval :> int)

(* The repositories before this one can take minutes, so the row is read again
   at its turn: one that was paused, edited or removed meanwhile is synced as it
   is now, or not at all. *)
let sync_if_due ~base_path ~now (repo : repository) =
  let due = should_sync ~syncing:(is_syncing ~base_path repo.id) ~now in
  if not (due repo) then None
  else
    while_syncing ~base_path repo.id (fun () ->
      match Repo_store.start_sync_if ~base_path repo.id due with
      | Stdlib.Ok None -> None
      | Stdlib.Ok (Some started) -> Some (started, finish_sync ~base_path started)
      | Stdlib.Error reason -> Some (repo, Stdlib.Error reason))

let sync_all ~base_path ~now =
  let* catalog = Repo_store.load_all ~base_path in
  List.iter
    (fun row -> Log.Misc.warn "repo_sync: not synced: %s" row.Repo_store.reason)
    catalog.Repo_store.unreadable;
  Stdlib.Ok
    (List.filter_map (sync_if_due ~base_path ~now) catalog.Repo_store.repositories)
