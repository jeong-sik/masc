type program = Ego_browser | Masc_browser

let name = function
  | Ego_browser -> "ego-browser"
  | Masc_browser -> "masc-browser"

let of_backend = function
  | Browser_lane.Backend.Ego -> Ego_browser
  | Browser_lane.Backend.Masc -> Masc_browser

(* A relative HOME would name a place relative to wherever this runs, and the
   lane takes absolute paths only. *)
let absolute_home () =
  match Sys.getenv_opt "HOME" with
  | Some home when (not (String.equal home "")) && not (Filename.is_relative home) -> Some home
  | Some _ | None -> None

(* ego lite's onboarding links ego-browser into ~/.local/bin, and masc's own
   programs are installed there. A shell started before that, or a service, may
   not have it on PATH. *)
let candidates program =
  let name = name program in
  name
  :: (match absolute_home () with
      | Some home -> [ Filename.concat (Filename.concat (Filename.concat home ".local") "bin") name ]
      | None -> [])

type check =
  | Missing of string
  | Started of { command : string; path : string; output : string }
  | Failed of { command : string; path : string; status : Unix.process_status; detail : string }

(* The lane takes absolute paths only ([browser.live.ego] command). A program found through a relative
   PATH entry, or given as a relative path, is reported where it is on disk
   rather than as a path that only means something from this directory. A
   working directory that cannot be read leaves no such path to report. *)
let absolute path =
  if not (Filename.is_relative path)
  then Some path
  else (
    match Sys.getcwd () with
    | cwd -> Some (Filename.concat cwd path)
    | exception Sys_error _ -> None)

(* The file a name resolves to, as {!Executable_path} decides what counts as a
   search directory: an empty entry is not the current directory. Nothing is
   started: {!probe} runs what this finds, and a caller that only asks whether
   a program is there reads this instead. *)
let locate command =
  let command = String.trim command in
  if String.equal command ""
  then None
  else (
    let found =
      if String.contains command '/'
      then if Executable_path.regular_file_is_executable command then Some command else None
      else (
        match Sys.getenv_opt "PATH" with
        | None -> None
        | Some raw ->
          Executable_path.split_search_path raw
          |> List.filter (fun directory -> not (String.equal directory ""))
          |> List.find_map (fun directory ->
            let candidate = Filename.concat directory command in
            if Executable_path.regular_file_is_executable candidate then Some candidate else None))
    in
    Option.bind found absolute)

let probe command =
  match locate command with
  | None -> Missing command
  | Some path ->
    (match Program_probe.version path ~flag:"--version" with
     | Program_probe.Answered output -> Started { command; path; output }
     | Program_probe.Not_answered { status; detail } -> Failed { command; path; status; detail })

(* At most this much of what an ego-browser printed goes into the sentence
   that refuses it: the sentence reaches the readiness JSON, the setup
   command's error and the worker's start failure. Its answer comes first. *)
let ego_answer_excerpt_bytes = 400

(* ego-browser 0.6.0.16 prints its version on the first line and Chromium's
   on an indented "chromium" line. *)
let versions program output =
  let lines = List.map String.trim (String.split_on_char '\n' output) in
  let after prefix = List.find_map (fun line ->
    if String.starts_with ~prefix line
    then Some (String.trim (String.sub line (String.length prefix) (String.length line - String.length prefix)))
    else None) lines in
  match after (name program ^ " "), after "chromium " with
  | Some version, Some engine when version <> "" && engine <> "" -> Ok (version, engine)
  | (None | Some _), (None | Some _) ->
    let printed = String.trim output in
    let excerpt = String_util.utf8_prefix ~max_bytes:ego_answer_excerpt_bytes printed in
    Error
      (name program
       ^ " --version named no version of its own and of Chromium: "
       ^ excerpt
       ^ if String.length excerpt < String.length printed then "..." else "")

(* An ego-browser that exits 0 without naming its versions belongs to an ego lite whose onboarding is not
   finished, and the worker cannot start it, so it has not answered. *)
let probe_program program command =
  match probe command with
  | Started { command; path; output } as check ->
    (match versions program output with
     | Ok _ -> check
     | Error detail -> Failed { command; path; status = Unix.WEXITED 0; detail })
  | (Missing _ | Failed _) as check -> check

(* Candidates are tried in order and the first one that answers ends the walk:
   a later candidate is never started once an earlier one has answered, which
   matters when a candidate is a launcher that opens a window. A failure and a
   missing file are remembered, the first of each, for when nothing answers. *)
let walk_candidates ~probe ~label candidates =
  let rec walk ~failed ~missing = function
    | [] ->
      (match failed, missing with
       | Some check, _ | None, Some check -> check
       | None, None -> Missing label)
    | command :: rest ->
      (match probe command with
       | Started _ as check -> check
       | Failed _ as check ->
         let failed = match failed with None -> Some check | Some _ -> failed in
         walk ~failed ~missing rest
       | Missing _ as check ->
         let missing = match missing with None -> Some check | Some _ -> missing in
         walk ~failed ~missing rest)
  in
  walk ~failed:None ~missing:None candidates

let first_answer ~label candidates = walk_candidates ~probe ~label candidates

let observe program =
  walk_candidates ~probe:(probe_program program) ~label:(name program) (candidates program)

let available = function
  | Started _ -> true
  | Missing _ | Failed _ -> false

let path = function
  | Started { path; _ } | Failed { path; _ } ->
    Some path
  | Missing _ -> None

let to_json program check =
  let row =
    match check with
    | Missing command ->
      [ "command", `String command; "status", `String "missing" ]
    | Started { command; path; output } ->
      [ "command", `String command
      ; "status", `String "started"
      ; "path", `String path
      ; "output", `String output
      ]
    | Failed { command; path; status; detail } ->
      [ "command", `String command
      ; "status", `String "failed"
      ; "path", `String path
      ; "process", Program_probe.process_to_json status
      ; "detail", `String detail
      ]
  in
  `Assoc
    [ "schema", `String "masc.browser_tools_readiness.v1"
    ; "program", `String (name program)
    ; "status", `String (if available check then "tools_available" else "unavailable")
    ; "scope", `String "current_process_environment"
    ; "checks", `List [ `Assoc row ]
    ; "lane", `String "not_checked"
    ]
