open Result.Syntax

type change =
  | Added
  | Modified
  | Deleted
  | Type_changed

type uncommitted =
  | Tracked of change
  | New_file
  | Unmerged
  | Nested_repository

type 'change changed_path = {
  path : string;
  change : 'change;
}

(* The NUL-ended fields of [output]. One cut short is an error, not a shorter
   list. *)
let nul_fields ~command output =
  match List.rev (String.split_on_char '\000' output) with
  | "" :: fields -> Ok (List.rev fields)
  | [] | _ :: _ -> Error (command ^ " ended inside a record")

let uncommitted_args =
  [ "--no-optional-locks"; "status"; "--porcelain=v2"; "--branch"; "--no-ahead-behind"; "-z"
  ; "--no-renames"; "--untracked-files=all" ]

(* The mode of a side that has no file. *)
let no_file = "000000"

(* A mode without its permissions: a regular file, a link or a submodule. *)
let file_type mode = String.sub mode 0 3

(* How the work tree differs from the last commit, by the file's mode in each,
   or [None] where neither has it: a file added to the index and deleted. *)
let tracked_change ~committed ~present =
  match String.equal committed no_file, String.equal present no_file with
  | true, true -> None
  | true, false -> Some Added
  | false, true -> Some Deleted
  | false, false ->
    Some
      (if String.equal (file_type committed) (file_type present) then Modified else Type_changed)

(* One record of porcelain v2. The two letters after its kind compare with the
   index, and are not read. *)
let uncommitted_of_record ~(last_commit : Repo_git.last_commit) record =
  let unreadable = Error "git status --porcelain=v2 -z printed an unreadable row" in
  let row words change =
    match String.concat " " words with
    | "" -> unreadable
    | path -> Ok (Option.map (fun change -> { path; change }) change)
  in
  match String.split_on_char ' ' record with
  | "#" :: _ -> Ok None
  | "?" :: words ->
    let path = String.concat " " words in
    (* With every new file listed, a folder is named only where Git stops. *)
    if String.ends_with ~suffix:"/" path then
      row [ String.sub path 0 (String.length path - 1) ] (Some Nested_repository)
    else row words (Some New_file)
  | "1" :: _letters :: _submodule :: committed :: _staged :: present :: _oid :: _staged_oid :: words
    when String.length committed = String.length no_file
         && String.length present = String.length no_file ->
    (match tracked_change ~committed ~present, last_commit with
     | None, _ -> row words None
     | Some _, Repo_git.No_commit_yet -> row words (Some New_file)
     | Some change, (Repo_git.Commit_recorded | Repo_git.Commit_unreadable) ->
       row words (Some (Tracked change)))
  | "u" :: _letters :: _submodule :: _base :: _ours :: _theirs :: _present
    :: _base_oid :: _our_oid :: _their_oid :: words ->
    row words (Some Unmerged)
  | _ -> unreadable

let uncommitted_of_output output =
  let* records = nul_fields ~command:"git status --porcelain=v2 -z" output in
  let* last_commit = Repo_git.last_commit_of_porcelain_v2_z output in
  let* () =
    match last_commit with
    | Repo_git.Commit_recorded | Repo_git.No_commit_yet -> Ok ()
    | Repo_git.Commit_unreadable -> Error "git status found no commit where the branch names one"
  in
  List.fold_left
    (fun rows record ->
      let* rows in
      let* row = uncommitted_of_record ~last_commit record in
      Ok (match row with None -> rows | Some row -> row :: rows))
    (Ok []) records
  |> Result.map List.rev

type fork =
  | Fork_unknown
  | No_shared_commit of {
      default_branch : string;
      default_branch_commit : string;
      head : string;
      shallow : bool;
    }
  | Forked_at of {
      default_branch : string;
      fork : string;
      head : string;
    }

type default_branch =
  | Recorded
  | Named of Repo_manager_types.Branch.t

let remote_refs = "refs/remotes/"

let default_branch_ref = function
  | Recorded -> remote_refs ^ "origin/HEAD"
  | Named branch -> remote_refs ^ Repo_git.origin_ref branch

(* [A...B] prints B, A, then each commit they last shared after a [^], and
   exits 0 with none. [--revs-only] prints nothing, and stops, at a revision
   that is not there. [git merge-base] exits 1 or 128 for these, as it does
   where it cannot read the repository. *)
let fork_args default_branch =
  let ref_name = default_branch_ref default_branch in
  [ "rev-parse"; "--is-shallow-repository"; "--revs-only"; ref_name ^ "...HEAD"
  ; "--symbolic-full-name"; ref_name ]

let after ~prefix text =
  if String.starts_with ~prefix text then
    Some (String.sub text (String.length prefix) (String.length text - String.length prefix))
  else None

let lines output =
  String.split_on_char '\n' output |> List.filter (fun line -> not (String.equal line ""))

let fork_of_output output =
  let* shallow, named =
    match lines output with
    | "true" :: named -> Ok (true, named)
    | "false" :: named -> Ok (false, named)
    | [] | _ :: _ -> Error "git rev-parse did not say whether the checkout is shallow"
  in
  match named with
  | [] -> Ok Fork_unknown
  | head :: default_branch_commit :: rest ->
    let shared = List.filter_map (after ~prefix:"^") rest in
    (match List.filter_map (after ~prefix:remote_refs) rest, shared with
     | [ default_branch ], [] ->
       Ok (No_shared_commit { default_branch; default_branch_commit; head; shallow })
     | [ default_branch ], fork :: _ -> Ok (Forked_at { default_branch; fork; head })
     | ([] | _ :: _ :: _), _ -> Error "git rev-parse did not name the default branch once")
  | [ _ ] -> Error "git rev-parse named one side of the comparison"

(* Git keeps each commit a fetch moved the default branch from and to, in the
   checkout's reflog. *)
let fetched_fork_args ~default_branch ~head =
  [ "merge-base"; "--fork-point"; remote_refs ^ default_branch; head ]

let fetched_fork_of_output output =
  match lines output with
  | [] -> Ok None
  | [ fork ] -> Ok (Some fork)
  | _ :: _ :: _ -> Error "git merge-base --fork-point named more than one commit"

let committed_args ~since ~head =
  [ "diff-tree"; "-r"; "-z"; "--name-status"; "--no-renames"; since; head ]

module Paths = Set.Make (String)

let also_in others rows =
  let paths = Paths.of_list (List.map (fun other -> other.path) others) in
  List.filter (fun row -> Paths.mem row.path paths) rows

let committed_of_output output =
  let command = "git diff-tree --name-status -z" in
  let* fields = nul_fields ~command output in
  let rec rows acc = function
    | [] -> Ok (List.rev acc)
    | letter :: path :: rest ->
      let* change =
        match letter with
        | "A" -> Ok Added
        | "M" -> Ok Modified
        | "D" -> Ok Deleted
        | "T" -> Ok Type_changed
        | _ -> Error (command ^ " printed an unknown status")
      in
      rows ({ path; change } :: acc) rest
    | [ _ ] -> Error (command ^ " printed a status without a path")
  in
  rows [] fields
