type request =
  { store : Runtime_table_edit.store
  ; command : string option
  }

type key = Command

let key_name = function
  | Command -> "command"

type change =
  | Created
  | Updated of key list
  | Unchanged

type error =
  | Configuration_missing of string
  | Configuration_unreadable of { path : string; reason : string }
  | Configuration_refused of string
  | Ego_not_found
  | Ego_not_executable of string
  | Ego_unusable of { path : string; detail : string }
  | Table_refused of string
  | Configuration_changed
  | Not_written of string
  | Outcome_unknown of string

let table_path = "browser.live.ego"

let error_message = function
  | Configuration_missing path ->
    Printf.sprintf
      "%s does not exist, so there is no workspace configuration to add the table to. Run \
       masc init first, then this again."
      path
  | Configuration_unreadable { path; reason } ->
    Printf.sprintf "%s cannot be read: %s." path reason
  | Configuration_refused reason ->
    Printf.sprintf "runtime.toml would not load, so [%s] was not written: %s." table_path reason
  | Ego_not_found ->
    "No ego-browser answered on PATH or in ~/.local/bin. Install ego lite and finish its \
     onboarding, which puts ego-browser there, or name it with --ego-command."
  | Ego_not_executable path ->
    Printf.sprintf "--ego-command must be an executable file, and %s is not one." path
  | Ego_unusable { path; detail } ->
    Printf.sprintf
      "The ego-browser at %s did not answer --version with ego lite's and Chromium's \
       versions: %s. Finish ego lite's onboarding, or name another with --ego-command."
      path detail
  | Table_refused reason ->
    Printf.sprintf "The [%s] table would not load as written, so it was not written: %s." table_path
      reason
  | Configuration_changed ->
    Printf.sprintf "runtime.toml changed while this ran, so [%s] was not written. Run this again."
      table_path
  | Not_written reason -> Printf.sprintf "[%s] was not written to runtime.toml: %s." table_path reason
  | Outcome_unknown reason ->
    Printf.sprintf "[%s] may have been written to runtime.toml: %s. Run the command again to see what it holds." table_path reason

open Result.Syntax

let configuration_of_text text =
  match Otoml.Parser.from_string_result text with
  | Error reason -> Error reason
  | Ok toml -> Browser_configuration.parse toml

let set_key ~(table : Browser_configuration.live_ego) text = function
  | Command ->
    Toml_line_editor.edit_table_scalar text ~path:table_path ~key:"command" ~value:(Some table.command)

let edit_text ~table ~set text =
  List.fold_left
    (fun edited key -> Result.bind edited (fun text -> set_key ~table text key))
    (Ok text)
    set

(* What the loader reads from the edited text is the table that was asked for. *)
let reads_back ~table text =
  match configuration_of_text text with
  | Error reason -> Error (Table_refused reason)
  | Ok { Browser_configuration.live_ego = Some written; _ }
    when Browser_configuration.equal_live_ego written table -> Ok ()
  | Ok { Browser_configuration.live_ego = Some _ | None; _ } ->
    Error (Table_refused "the file loads with other values than the ones written")

let table_path_list = [ "browser"; "live"; "ego" ]
let ancestors = [ [ "browser" ]; [ "browser"; "live" ] ]

let editable ~existing text =
  Runtime_table_edit.check_editable
    ~table_path:table_path_list
    ~ancestors
    ~declared:(Option.is_some existing)
    text
  |> Result.map_error (fun unreachable ->
    Table_refused (Runtime_table_edit.unreachable_message ~table_path:table_path_list unreachable))

let edited ~existing ~table ~set text =
  let* () = editable ~existing text in
  let* text =
    edit_text ~table ~set text
    |> Result.map_error (fun refusal ->
      Table_refused (Toml_line_editor.refusal_message refusal))
  in
  let* () = reads_back ~table text in
  Ok text

let installed_ego () =
  Browser_runtime_dependencies.observe Browser_runtime_dependencies.Ego_browser

(* An ego-browser that answered named ego lite's and Chromium's versions
   (Browser_runtime_dependencies.probe_program); they are read from its answer. *)
let versions_of ~path output =
  Browser_runtime_dependencies.ego_versions output
  |> Result.map_error (fun detail -> Ego_unusable { path; detail })

let discovered ~find_ego =
  match find_ego () with
  | Browser_runtime_dependencies.Started { path; output; _ } ->
    let* versions = versions_of ~path output in
    Ok (path, versions)
  | Browser_runtime_dependencies.Missing _ -> Error Ego_not_found
  | Browser_runtime_dependencies.Failed { path; detail; _ } -> Error (Ego_unusable { path; detail })

(* A named command is started as it is: the worker runs exactly the path the
   table holds. *)
let named path =
  if not (String.equal (String.trim path) path) || Filename.is_relative path
  then Error (Ego_not_executable path)
  else
    match Browser_runtime_dependencies.(probe_program Ego_browser) path with
    | Browser_runtime_dependencies.Missing _ -> Error (Ego_not_executable path)
    | Browser_runtime_dependencies.Failed { detail; _ } -> Error (Ego_unusable { path; detail })
    | Browser_runtime_dependencies.Started { output; _ } -> versions_of ~path output

(* A table that is not there is written with the command alone: the Space it
   serves is the operator's to declare, with its Profile, and no name stands
   in for it. A table that is there keeps its values and changes only
   what was named and differs from what it holds. The command written is
   started once to read its versions; a command the table keeps is not started
   for them. *)
let decide ~find_ego request = function
  | None ->
    let* command, versions =
      match request.command with
      | Some path -> let* versions = named path in Ok (path, versions)
      | None -> discovered ~find_ego
    in
    Ok ({ Browser_configuration.command; space = None }, [ Command ], Created, Some versions)
  | Some (current : Browser_configuration.live_ego) ->
    let command = Option.value request.command ~default:current.command in
    let set = if String.equal command current.command then [] else [ Command ] in
    let* versions = if List.mem Command set then Result.map Option.some (named command) else Ok None in
    let change = match set with [] -> Unchanged | keys -> Updated keys in
    Ok ({ current with Browser_configuration.command }, set, change, versions)

type plan =
  { store : Runtime_table_edit.store
  ; revision : Runtime_config_projection.config_source_revision
  ; existing : Browser_configuration.live_ego option
  ; table : Browser_configuration.live_ego
  ; set : key list
  ; change : change
  ; versions : (string * string) option
  }

let table plan = plan.table
let change plan = plan.change
let versions plan = plan.versions

let observe (store : Runtime_table_edit.store) =
  let* observation =
    store.observe ()
    |> Result.map_error (function
      | Runtime_table_edit.Missing path -> Configuration_missing path
      | Runtime_table_edit.Unreadable { path; reason } -> Configuration_unreadable { path; reason })
  in
  let* configuration =
    configuration_of_text observation.source_text
    |> Result.map_error (fun reason -> Configuration_refused reason)
  in
  Ok (observation, configuration)

let validated ~path ~existing ~table ~set text =
  match set with
  | [] -> Ok ()
  | set ->
    let* edited = edited ~existing ~table ~set text in
    Runtime_config_commit.validate_config_text ~runtime_config_path:path edited
    |> Result.map_error (fun reason -> Configuration_refused reason)

let plan ~find_ego (request : request) =
  let path = request.store.path in
  let* observation, configuration = observe request.store in
    let existing = configuration.Browser_configuration.live_ego in
    let* table, set, change, versions = decide ~find_ego request existing in
    let* () = validated ~path ~existing ~table ~set observation.source_text in
    Ok
      { store = request.store
      ; revision = observation.source_revision
      ; existing
      ; table
      ; set
      ; change
      ; versions
      }

(* The store commits the text as it is at that moment: the revision the plan
   was made from is compared again, and what the edit produces is read back
   before it is committed. *)
let apply plan =
  match plan.set with
  | [] -> Ok ()
  | _ :: _ ->
    (match
       plan.store.commit
         ~revision:plan.revision
         ~edit:(edited ~existing:plan.existing ~table:plan.table ~set:plan.set)
     with
     | Ok () -> Ok ()
     | Error Runtime_table_edit.Changed_meanwhile -> Error Configuration_changed
     | Error (Runtime_table_edit.Edit_refused error) -> Error error
     | Error (Runtime_table_edit.Not_written reason) -> Error (Not_written reason)
     | Error (Runtime_table_edit.Outcome_unknown reason) -> Error (Outcome_unknown reason))
