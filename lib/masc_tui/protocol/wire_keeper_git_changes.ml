open Json_decode_fields
open Wire_common
open Result.Syntax

let checkouts_path ~keeper =
  Printf.sprintf "/api/v1/git/checkouts?keeper=%s"
    (percent_encode (String.trim keeper))

let changes_path ~keeper ~folder =
  Printf.sprintf "/api/v1/git/changes?keeper=%s&path=%s"
    (percent_encode (String.trim keeper))
    (percent_encode folder)

type work_folder_head =
  | Branch of string
  | Detached
  | Unread

type work_folder = {
  path : string;
  head : work_folder_head;
}

type work_folders = {
  folders : work_folder list;
  complete : bool;
}

type change_kind =
  | Added
  | Modified
  | Deleted
  | Type_changed

type uncommitted_kind =
  | Tracked of change_kind
  | New_file
  | Unmerged
  | Repository

type 'kind changed_file = {
  path : string;
  change : 'kind;
}

type 'kind changed_files = {
  files : 'kind changed_file list;
  total : int;
  withheld : int;
}

type committed_changes =
  | Since_fork of {
      default_branch : string;
      fork : string;
      changes : change_kind changed_files;
    }
  | Nothing_shared of { default_branch : string }
  | Fork_not_fetched of { default_branch : string }
  | Since_unknown

type folder_changes = {
  root : string;
  uncommitted : uncommitted_kind changed_files;
  committed : committed_changes;
}

let equal_work_folder_head a b =
  match a, b with
  | Branch x, Branch y -> String.equal x y
  | Detached, Detached | Unread, Unread -> true
  | Branch _, (Detached | Unread)
  | Detached, (Branch _ | Unread)
  | Unread, (Branch _ | Detached) ->
      false

let equal_change_kind a b =
  match a, b with
  | Added, Added
  | Modified, Modified
  | Deleted, Deleted
  | Type_changed, Type_changed ->
      true
  | Added, (Modified | Deleted | Type_changed)
  | Modified, (Added | Deleted | Type_changed)
  | Deleted, (Added | Modified | Type_changed)
  | Type_changed, (Added | Modified | Deleted) ->
      false

let equal_uncommitted_kind a b =
  match a, b with
  | Tracked x, Tracked y -> equal_change_kind x y
  | New_file, New_file | Unmerged, Unmerged | Repository, Repository -> true
  | Tracked _, (New_file | Unmerged | Repository)
  | New_file, (Tracked _ | Unmerged | Repository)
  | Unmerged, (Tracked _ | New_file | Repository)
  | Repository, (Tracked _ | New_file | Unmerged) ->
      false

module Names = Set.Make (String)

let distinct ~what name rows =
  let rec go seen = function
    | [] -> Ok ()
    | row :: rest ->
        let key = name row in
        if Names.mem key seen then Error ("git: duplicate " ^ what)
        else go (Names.add key seen) rest
  in
  go Names.empty rows

let fields_once = function
  | `Assoc fields -> distinct ~what:"field" fst fields
  | bad -> field_type_error "git" "an object" bad

let git_body json =
  let* () = fields_once json in
  let* metadata, body = unwrap_v2_or_raw json in
  let* () =
    match metadata with None -> Ok () | Some _ -> fields_once body
  in
  Ok body

let relative_path path =
  not (String.contains path '\000')
  && List.for_all
       (function "" | "." | ".." -> false | _ -> true)
       (String.split_on_char '/' path)

let checkout_field json name =
  let* path = required_string_field json name in
  if String.equal path "" || relative_path path then Ok path
  else Error "git: invalid checkout path"

let decode_work_folder_head json =
  let* state = required_string_field json "state" in
  match state with
  | "branch" ->
      let* name = required_nonblank_string json "branch" in
      Ok (Branch name)
  | "detached" -> (
      let* branch = required_nullable_string_field json "branch" in
      match branch with
      | None -> Ok Detached
      | Some _ -> Error "git checkouts: detached folder must have null branch")
  | "unread" -> (
      let* branch = required_nullable_string_field json "branch" in
      match branch with
      | None -> Ok Unread
      | Some _ -> Error "git checkouts: unread folder must have null branch")
  | other -> Error (Printf.sprintf "git checkouts: unknown folder state %S" other)

let decode_work_folder json : (work_folder, string) result =
  let* () = fields_once json in
  let* path = checkout_field json "path" in
  let* head = decode_work_folder_head json in
  Ok ({ path; head } : work_folder)

let decode_work_folders json =
  let* body = git_body json in
  let* complete = required_bool_field body "complete" in
  let* items = required_list_field body "folders" in
  let* folders = decode_list "folders" decode_work_folder items in
  let* () =
    distinct ~what:"checkout" (fun (f : work_folder) -> f.path) folders
  in
  Ok { folders; complete }

let decode_change_kind = function
  | "added" -> Ok Added
  | "modified" -> Ok Modified
  | "deleted" -> Ok Deleted
  | "type_changed" -> Ok Type_changed
  | other -> Error (Printf.sprintf "git changes: unknown change kind %S" other)

let decode_uncommitted_kind = function
  | "added" -> Ok (Tracked Added)
  | "modified" -> Ok (Tracked Modified)
  | "deleted" -> Ok (Tracked Deleted)
  | "type_changed" -> Ok (Tracked Type_changed)
  | "new" -> Ok New_file
  | "unmerged" -> Ok Unmerged
  | "repository" -> Ok Repository
  | other -> Error (Printf.sprintf "git changes: unknown uncommitted kind %S" other)

let decode_changed_files ~root ~context parse_kind json =
  let* () = fields_once json in
  let prefix = if String.equal root "" then "" else root ^ "/" in
  let* items = required_list_field json "files" in
  let decode_row item =
    let* () = fields_once item in
    let* path = required_nonempty_string_field item "path" in
    let* () =
      if relative_path path && String.starts_with ~prefix path then Ok ()
      else Error ("git changes: " ^ context ^ " file outside checkout")
    in
    let* raw = required_string_field item "change" in
    let* change = parse_kind raw in
    Ok { path; change }
  in
  let* files = decode_list (context ^ ".files") decode_row items in
  let* total = required_nonnegative_int_field json "total" in
  let* withheld = required_nonnegative_int_field json "withheld" in
  let listed = List.length files in
  if total < listed then
    Error
      (Printf.sprintf "git changes: %s.total (%d) < listed files (%d)"
         context total listed)
  else Ok { files; total; withheld }

let decode_committed ~root json =
  let* () = fields_once json in
  let* kind = required_string_field json "kind" in
  match kind with
  | "since_fork" ->
      let* default_branch = required_nonblank_string json "default_branch" in
      let* fork = required_nonblank_string json "fork" in
      let* changes_json = required_object_field json "changes" in
      let* changes =
        decode_changed_files ~root ~context:"committed.changes" decode_change_kind
          changes_json
      in
      Ok (Since_fork { default_branch; fork; changes })
  | "nothing_shared" ->
      let* default_branch = required_nonblank_string json "default_branch" in
      Ok (Nothing_shared { default_branch })
  | "fork_not_fetched" ->
      let* default_branch = required_nonblank_string json "default_branch" in
      Ok (Fork_not_fetched { default_branch })
  | "since_unknown" -> Ok Since_unknown
  | other -> Error (Printf.sprintf "git changes: unknown committed kind %S" other)

let decode_folder_changes json =
  let* body = git_body json in
  let* root = checkout_field body "root" in
  let* uncommitted_json = required_object_field body "uncommitted" in
  let* uncommitted =
    decode_changed_files ~root ~context:"uncommitted" decode_uncommitted_kind
      uncommitted_json
  in
  let* committed_json = required_object_field body "committed" in
  let* committed = decode_committed ~root committed_json in
  Ok { root; uncommitted; committed }
