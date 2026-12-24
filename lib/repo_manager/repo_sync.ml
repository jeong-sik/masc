open Repo_manager_types

open Result.Syntax

type advance_outcome =
  | Advanced of { behind : int }
  | Already_current
  | Skipped_dirty of { staged : int; unstaged : int; conflicted : int }
  | Skipped_not_on_default_branch of { current : string }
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
let advance_working_tree ~repository : advance_outcome =
  let target_ref = "origin/" ^ repository.default_branch in
  match Repo_git.ahead_behind ~repository ~target_ref () with
  | Error reason -> Advance_inspect_failed { reason }
  | Ok (0, _ahead) -> Already_current
  | Ok (behind, _ahead) -> (
      match Repo_git.current_branch ~repository () with
      | Error reason -> Advance_inspect_failed { reason }
      | Ok current when not (String.equal current repository.default_branch) ->
          Skipped_not_on_default_branch { current }
      | Ok _default -> (
          match Repo_git.status_summary ~repository () with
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
              match Repo_git.fast_forward ~repository ~target_ref with
              | Ok () -> Advanced { behind }
              | Error reason -> Fast_forward_refused { behind; reason })))

let persist_sync_failure ~base_path repo_id reason =
  try ignore (Repo_store.update_status ~base_path repo_id (Error reason))
  with _ -> ()

let cancelled = function
  | Eio.Cancel.Cancelled _ -> true
  | _ -> false

(* No later sync visits a row that says [Cloning], so a sync cancelled after it
   wrote one never leaves it behind, the wait for its last status write
   included. A sync cancelled while it waits to write that row has done nothing,
   and the row stays as it was: a paused repository stays paused. *)
let sync_repository ~base_path repo : (advance_outcome, string) result =
  let local_path = Repo_store.local_path ~base_path repo in
  let repo_with_path = { repo with local_path } in
  let* () = Repo_store.update_status ~base_path repo.id Cloning in
  try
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
        let* () = Repo_store.update_status ~base_path repo.id (Error msg) in
        Stdlib.Error msg
    | Stdlib.Ok _branches ->
        let outcome =
          try advance_working_tree ~repository:repo_with_path
          with exn when not (cancelled exn) ->
            let bt = Printexc.get_raw_backtrace () in
            persist_sync_failure ~base_path repo.id (Printexc.to_string exn);
            Printexc.raise_with_backtrace exn bt
        in
        let* () = Repo_store.update_status ~base_path repo.id Active in
        Stdlib.Ok outcome
  with Eio.Cancel.Cancelled _ as exn ->
    let bt = Printexc.get_raw_backtrace () in
    Eio.Cancel.protect (fun () ->
      persist_sync_failure ~base_path repo.id "sync cancelled");
    Printexc.raise_with_backtrace exn bt

let should_sync repo ~now =
  if not repo.auto_sync then false
  else
    match repo.status with
    | Paused | Cloning -> false
    | Active | Error _ ->
      Int64.sub now repo.updated_at >= Int64.of_int repo.sync_interval

let sync_all ~base_path ~now :
    ((repository * advance_outcome) list, string) result =
  let* repos = Repo_store.load_all ~base_path in
  let due = List.filter (fun r -> should_sync r ~now) repos in
  let rec loop synced = function
    | [] -> Ok (List.rev synced)
    | repo :: rest -> (
        match sync_repository ~base_path repo with
        | Error _ -> loop synced rest
        | Ok outcome -> loop ((repo, outcome) :: synced) rest)
  in
  loop [] due
