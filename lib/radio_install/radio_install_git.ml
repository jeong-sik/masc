module Paths = Set.Make (String)
module Tree = Map.Make (String)

open Result.Syntax

type format = Sha1 | Sha256
type object_entry = Blob of string | Not_regular

type t = {
  root : string;
  head : string;
  format : format;
  files : string list;
  tree : object_entry Tree.t;
  changed : string list;
}

let head checkout = checkout.head
let files checkout = checkout.files
let membership_changes checkout = checkout.changed
let protocol = "addons/protocol.py"
let helper = "scripts/lib/radio-source-id.sh"
let scripts = [ "scripts/install-radio"; helper ]
let package = "addons/radio"
let radio_path = Filename.concat package

let object_id value =
  let hex = function '0' .. '9' | 'a' .. 'f' -> true | _ -> false in
  (String.length value = 40 || String.length value = 64) && String.for_all hex value

(* The checkout comes from the invocation. A parent Git operation must not
   select another index, repository or pathspec mode for this publication. *)
let environment () =
  let keep binding =
    let name = match String.index_opt binding '=' with
      | None -> binding
      | Some at -> String.sub binding 0 at in
    match name with
    | "GIT_LITERAL_PATHSPECS" | "GIT_NOGLOB_PATHSPECS" | "GIT_GLOB_PATHSPECS" | "GIT_ICASE_PATHSPECS"
    | "GIT_DIR" | "GIT_COMMON_DIR" | "GIT_WORK_TREE" | "GIT_INDEX_FILE" | "GIT_OBJECT_DIRECTORY"
    | "GIT_DIFF_OPTS" | "GIT_EXTERNAL_DIFF" | "GIT_EXTERNAL_DIFF_TRUST_EXIT_CODE" -> false
    | _ -> true in
  Unix.environment () |> Array.to_list |> List.filter keep |> Array.of_list

let run argv = Radio_install_process.checkout ~env:(environment ()) argv

let expect reason argv =
  let* status, output = run argv in
  match status with
  | Unix.WEXITED 0 -> Ok output
  | WEXITED _ | WSIGNALED _ | WSTOPPED _ -> Error reason

let command root args =
  [ "git"; "--no-replace-objects"; "--no-optional-locks"; "--literal-pathspecs"; "-C"; root ] @ args

let git root reason args = expect reason (command root args)

let resolve root =
  let reason = "Cannot resolve HEAD of " ^ root in
  let* value = git root reason [ "rev-parse"; "--verify"; "HEAD^{commit}" ] in
  let id = String.trim value in
  if object_id id then Ok id else Error reason

let short id = String.sub id 0 11

let unchanged t =
  let* current = resolve t.root in
  if String.equal current t.head then Ok ()
  else Error (Printf.sprintf "Radio checkout HEAD changed during staging (%s -> %s). Preview again."
                (short t.head) (short current))

(* With [-z] only NUL separates records. Tabs, newlines and glob
   characters after the first tab are literal filename bytes. *)
let entries data ~init ~add =
  let invalid = Error "Invalid or incomplete radio package listing from Git" in
  let rec read acc at =
    if at = String.length data then Ok acc
    else match String.index_from_opt data at '\000' with
      | None -> invalid
      | Some stop ->
        let row = String.sub data at (stop - at) in
        match String.index_opt row '\t' with
        | None -> invalid
        | Some split ->
          let path = String.sub row (split + 1) (String.length row - split - 1) in
          let parts = String.split_on_char '/' path in
          let unsafe = function "" | "." | ".." -> true | _ -> false in
          if not (String.is_valid_utf_8 path) || List.exists unsafe parts then invalid
          else
            let metadata = String.split_on_char ' ' (String.sub row 0 split) in
            let* acc = add acc metadata path in
            read acc (stop + 1) in
  read init 0

(* The template is rendered separately. Only top-level Markdown is
   documentation. Skills and other nested Markdown are runtime inputs. *)
let packaged path =
  match String.split_on_char '/' path with
  | [ "addons"; "radio"; "lane.toml" ] -> None
  | [ "addons"; "radio"; name ] when Filename.check_suffix name ".md" -> None
  | "addons" :: "radio" :: (_ :: _ as names) -> Some (String.concat "/" names)
  | _ -> None

let discover root =
  let reason = "Cannot list the radio package files git tracks under " ^ Filename.concat root package in
  let* data = git root reason [ "ls-files"; "--stage"; "-z"; "--"; package ] in
  let add files metadata path = match metadata with
    | [ _; _; stage ] when not (String.equal stage "0") ->
      Error ("Refusing an unmerged radio package file: " ^ path)
    | [ "120000"; _; _ ] -> Error ("Refusing symlinked radio package file: " ^ path)
    | [ ("100644" | "100755"); oid; "0" ] when object_id oid ->
      (match packaged path with
       | None -> Ok files
       | Some name -> Ok (Paths.add name files))
    | [ _; _; _ ] -> Error ("Refusing radio package entry that is not a regular file: " ^ path)
    | _ -> Error reason in
  let* names = entries data ~init:Paths.empty ~add in
  if Paths.is_empty names then Error ("No radio package files found under " ^ Filename.concat root package)
  else Ok names

let committed root head =
  let reason = "Cannot verify staged radio files against " ^ head in
  let* data = git root reason
      ([ "ls-tree"; "-r"; "-z"; "--full-tree"; head; "--"; package; protocol ] @ scripts) in
  let add (tree, files) metadata path = match metadata with
    | [ mode; kind; oid ] when object_id oid && not (Tree.mem path tree) ->
      let entry = match mode, kind with
        | ("100644" | "100755"), "blob" -> Blob oid
        | _ -> Not_regular in
      let files = match packaged path with None -> files | Some name -> Paths.add name files in
      Ok (Tree.add path entry tree, files)
    | _ -> Error reason in
  entries data ~init:(Tree.empty, Paths.empty) ~add

let pin ~root =
  let reason = "Cannot locate the radio checkout at " ^ root in
  let* prefix = git root reason [ "rev-parse"; "--show-prefix" ] in
  if not (String.equal prefix "\n") then Error reason
  else
    let* head = resolve root in
    let* algorithm = git root reason [ "rev-parse"; "--show-object-format" ] in
    let* format = match String.trim algorithm with
      | "sha1" -> Ok Sha1
      | "sha256" -> Ok Sha256
      | _ -> Error "Unsupported Git object format for radio publication" in
    let* index = discover root in
    let* tree, expected = committed root head in
    let delta = Paths.union (Paths.diff expected index) (Paths.diff index expected) in
    let changed = List.map radio_path (Paths.elements delta) in
    Ok { root; head; format; files = Paths.elements index; tree; changed }

let matches t ~path bytes =
  match Tree.find_opt path t.tree with
  | None | Some Not_regular -> false
  | Some (Blob expected) ->
    let input = [ Printf.sprintf "blob %d\000" (String.length bytes); bytes ] in
    let actual = match t.format with
      | Sha1 -> Digestif.SHA1.(to_hex (digestv_string input))
      | Sha256 -> Digestif.SHA256.(to_hex (digestv_string input)) in
    String.equal expected actual

(* The publisher and MASC share this helper. Do not execute mutable
   working-tree bytes before authenticating the source they claim. *)
let record t ~staging =
  let reason = "Cannot name the radio source at " ^ t.head ^ " of " ^ t.root in
  match Tree.find_opt helper t.tree with
  | None | Some Not_regular -> Error ("Missing committed " ^ helper)
  | Some (Blob oid) ->
    let* bytes = git t.root reason [ "cat-file"; "blob"; oid ] in
    if not (matches t ~path:helper bytes) then Error reason
    else
      let file, output =
        Filename.open_temp_file ~temp_dir:staging ~mode:[ Open_binary ] ".radio-source-" ".sh" in
      Fun.protect ~finally:(fun () -> close_out_noerr output; Unix.unlink file)
        (fun () ->
          output_string output bytes;
          close_out output;
          expect reason [ "sh"; file; t.root; t.head ])

let contains ~root ~descendant ~commit =
  if not (object_id commit) ||
     not (object_id descendant || String.equal descendant "HEAD" ||
          String.equal descendant "refs/remotes/origin/main")
  then Error "Invalid radio ancestry check"
  else
    let* status, _ = run (command root [ "merge-base"; "--is-ancestor"; commit; descendant ]) in
    match status with
    | Unix.WEXITED 0 -> Ok true
    | WEXITED (1 | 128) -> Ok false
    | WEXITED _ | WSIGNALED _ | WSTOPPED _ -> Error "Cannot verify the installed radio's ancestry"

let admit t ~upgrade =
  let* () = unchanged t in
  if upgrade then
    let* merged = contains ~root:t.root ~descendant:"refs/remotes/origin/main" ~commit:t.head in
    if merged then Ok ()
    else Error (Printf.sprintf "This checkout (%s) is not merged into origin/main." (short t.head))
  else
    let reason = "Cannot verify origin/main for radio publication. Use --dry-run to preview." in
    let* branch = git t.root reason [ "rev-parse"; "--symbolic-full-name"; "HEAD" ] in
    if not (String.equal (String.trim branch) "refs/heads/main")
    then Error "Publish radio only from main. Use --dry-run in development worktrees."
    else
      let* tip = git t.root reason [ "ls-remote"; "--exit-code"; "origin"; "refs/heads/main" ] in
      if String.equal tip (t.head ^ "\trefs/heads/main\n") then Ok ()
      else Error "The radio publisher must be at the current origin/main commit."
