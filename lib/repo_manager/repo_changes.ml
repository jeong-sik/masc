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
  [ "--no-optional-locks"; "status"; "--porcelain=v1"; "-z"; "--no-renames"
  ; "--untracked-files=all" ]

(* Porcelain v1's two letters: the index against HEAD, then the work tree
   against the index. The answer is the work tree against HEAD. *)
let uncommitted_of_letters ~folder index work_tree =
  match index, work_tree with
  | '?', '?' -> Some (if folder then Nested_repository else New_file)
  | 'D', 'D' | 'A', 'U' | 'U', 'D' | 'U', 'A' | 'D', 'U' | 'A', 'A' | 'U', 'U' -> Some Unmerged
  | (' ' | 'M' | 'T' | 'A'), 'D' | 'D', ' ' -> Some (Tracked Deleted)
  | 'A', (' ' | 'M' | 'T') | ' ', 'A' -> Some (Tracked Added)
  | 'T', (' ' | 'M' | 'T') | (' ' | 'M'), 'T' -> Some (Tracked Type_changed)
  | 'M', (' ' | 'M') | ' ', 'M' -> Some (Tracked Modified)
  | _ -> None

let uncommitted_of_record record =
  let unreadable = Error "git status --porcelain=v1 -z printed an unreadable row" in
  if String.length record < 4 || not (Char.equal record.[2] ' ') then unreadable
  else
    let path = String.sub record 3 (String.length record - 3) in
    (* With every new file listed, a folder is named only where Git stops. *)
    let folder = String.ends_with ~suffix:"/" path in
    match uncommitted_of_letters ~folder record.[0] record.[1] with
    | None -> unreadable
    | Some change ->
      Ok { path = (if folder then String.sub path 0 (String.length path - 1) else path); change }

let uncommitted_of_output output =
  let* records = nul_fields ~command:"git status --porcelain=v1 -z" output in
  List.fold_left
    (fun rows record ->
      let* rows in
      let* row = uncommitted_of_record record in
      Ok (row :: rows))
    (Ok []) records
  |> Result.map List.rev

type fork =
  | Fork_unknown
  | No_shared_commit of { default_branch : string }
  | Forked_at of {
      default_branch : string;
      fork : string;
      head : string;
    }

let default_branch_ref = "refs/remotes/origin/HEAD"

(* [A...B] prints B, A, then each commit they last shared after a [^], and
   exits 0 with none. [--revs-only] prints nothing, and stops, at a revision
   that is not there. [git merge-base] exits 1 or 128 for these, as it does
   where it cannot read the repository. *)
let fork_args =
  [ "rev-parse"; "--revs-only"; default_branch_ref ^ "...HEAD"; "--symbolic-full-name"
  ; default_branch_ref ]

let after ~prefix text =
  if String.starts_with ~prefix text then
    Some (String.sub text (String.length prefix) (String.length text - String.length prefix))
  else None

let fork_of_output output =
  match String.split_on_char '\n' output |> List.filter (fun line -> not (String.equal line "")) with
  | [] -> Ok Fork_unknown
  | head :: _default_branch_commit :: rest ->
    let shared = List.filter_map (after ~prefix:"^") rest in
    (match List.filter_map (after ~prefix:"refs/remotes/") rest, shared with
     | [ default_branch ], [] -> Ok (No_shared_commit { default_branch })
     | [ default_branch ], fork :: _ -> Ok (Forked_at { default_branch; fork; head })
     | ([] | _ :: _ :: _), _ -> Error "git rev-parse did not name the default branch once")
  | [ _ ] -> Error "git rev-parse named one side of the comparison"

let committed_args ~fork ~head =
  [ "diff-tree"; "-r"; "-z"; "--name-status"; "--no-renames"; fork; head ]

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
