type request =
  { store : Runtime_table_edit.store
  ; source : Browser_lane.Backend.t
  ; command : string option
  }

type key =
  | Command
  | Space

let key_name = function
  | Command -> "command"
  | Space -> "space"

type change =
  | Created
  | Updated of key list
  | Unchanged

type error =
  | Configuration_missing of string
  | Configuration_unreadable of { path : string; reason : string }
  | Configuration_refused of string
  | Program_not_found
  | Program_not_executable of string
  | Program_unusable of { path : string; detail : string }
  | Table_refused of string
  | Configuration_changed
  | Not_written of string
  | Outcome_unknown of string

let source_table source = Browser_ego_installation.table source
let table_path source = Browser_configuration.source_path (source_table source)
let program_name source =
  Browser_runtime_dependencies.(name (of_backend source))
let command_flag source = "--" ^ Browser_lane.Backend.to_wire source ^ "-command"

(* How a program that is not there, or that does not answer, comes to answer. *)
let how_it_answers = function
  | Browser_lane.Backend.Ego ->
    "Install ego lite and finish its onboarding, which puts ego-browser there"
  | Browser_lane.Backend.Masc ->
    "The installers of masc put it beside masc, and it needs Node.js 22.18 or newer and Google \
     Chrome or Chromium"

let error_message ~source error =
  let table_path = table_path source and program = program_name source and flag = command_flag source in
  match error with
  | Configuration_missing path ->
    Printf.sprintf
      "%s does not exist, so there is no workspace configuration to add the table to. Run \
       masc init first, then this again."
      path
  | Configuration_unreadable { path; reason } ->
    Printf.sprintf "%s cannot be read: %s." path reason
  | Configuration_refused reason ->
    Printf.sprintf "runtime.toml would not load, so [%s] was not written: %s." table_path reason
  | Program_not_found ->
    Printf.sprintf "No %s answered on PATH or in ~/.local/bin. %s. Or name it with %s." program
      (how_it_answers source) flag
  | Program_not_executable path ->
    Printf.sprintf "%s must be an executable file, and %s is not one." flag path
  | Program_unusable { path; detail } ->
    Printf.sprintf
      "The %s at %s did not answer --version with its own and Chromium's versions: %s. %s. \
       Or name another with %s."
      program path detail
      (match source with
       | Browser_lane.Backend.Ego -> "Finish ego lite's onboarding"
       | Browser_lane.Backend.Masc -> how_it_answers source)
      flag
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

let set_key ~source ~(table : Browser_configuration.live_ego) text key =
  let path = table_path source in
  let space = path ^ "." ^ key_name Space in
  let set text (key, value) = Toml_line_editor.edit_table_scalar text ~path:space ~key ~value:(Some value) in
  match key, table.space with
  | Command, (Some _ | None) ->
    Toml_line_editor.edit_table_scalar text ~path ~key:(key_name Command) ~value:(Some table.command)
  | Space, Some (Browser_configuration.Profiled_space { name; profile_id }) ->
    Result.bind (set text ("name", name)) (fun text -> set text ("profile", profile_id))
  (* Only the Space of [own_space] is ever written. *)
  | Space, (Some (Browser_configuration.Agent_space _ | Claim_operator_space _) | None) -> Ok text

let edit_text ~source ~table ~set text =
  List.fold_left
    (fun edited key -> Result.bind edited (fun text -> set_key ~source ~table text key))
    (Ok text)
    set

(* What the loader reads from the edited text is the table that was asked for. *)
let reads_back ~source ~table text =
  match configuration_of_text text with
  | Error reason -> Error (Table_refused reason)
  | Ok configuration ->
    (match Browser_configuration.source_table (source_table source) configuration with
     | Some written when Browser_configuration.equal_live_ego written table -> Ok ()
     | Some _ | None -> Error (Table_refused "the file loads with other values than the ones written"))

let table_path_list source = [ "browser"; "live"; Browser_lane.Backend.to_wire source ]
let ancestors = [ [ "browser" ]; [ "browser"; "live" ] ]

let editable ~source ~existing text =
  let table_path = table_path_list source in
  Runtime_table_edit.check_editable
    ~table_path
    ~ancestors
    ~declared:(Option.is_some existing)
    text
  |> Result.map_error (fun unreachable ->
    Table_refused (Runtime_table_edit.unreachable_message ~table_path unreachable))

let edited ~source ~existing ~table ~set text =
  let* () = editable ~source ~existing text in
  let* text =
    edit_text ~source ~table ~set text
    |> Result.map_error (fun refusal ->
      Table_refused (Toml_line_editor.refusal_message refusal))
  in
  let* () = reads_back ~source ~table text in
  Ok text

let installed source =
  Browser_runtime_dependencies.(observe (of_backend source))

(* A program that answered named its own and Chromium's versions
   (Browser_runtime_dependencies.probe_program); they are read from its answer. *)
let versions_of ~source ~path output =
  Browser_runtime_dependencies.(versions (of_backend source)) output
  |> Result.map_error (fun detail -> Program_unusable { path; detail })

let discovered ~source ~find =
  match find () with
  | Browser_runtime_dependencies.Started { path; output; _ } ->
    let* versions = versions_of ~source ~path output in
    Ok (path, versions)
  | Browser_runtime_dependencies.Missing _ -> Error Program_not_found
  | Browser_runtime_dependencies.Failed { path; detail; _ } -> Error (Program_unusable { path; detail })

(* A named command is started as it is: the worker runs exactly the path the
   table holds. *)
let named ~source path =
  if not (String.equal (String.trim path) path) || Filename.is_relative path
  then Error (Program_not_executable path)
  else
    match Browser_runtime_dependencies.(probe_program (of_backend source)) path with
    | Browser_runtime_dependencies.Missing _ -> Error (Program_not_executable path)
    | Browser_runtime_dependencies.Failed { detail; _ } -> Error (Program_unusable { path; detail })
    | Browser_runtime_dependencies.Started { output; _ } -> versions_of ~source ~path output

(* The Space a new table declares. ego lite has the operator's Profiles and
   Spaces, so which one a Keeper works in is the operator's to say, and no name
   stands in for it. masc's own browser has one Profile, made for this
   (tools/browser/src/space.ts), and no Space of anyone's yet. *)
let own_space = function
  | Browser_lane.Backend.Ego -> None
  | Browser_lane.Backend.Masc ->
    Some (Browser_configuration.Profiled_space { name = "masc"; profile_id = Browser_lane.Backend.masc_profile })

(* A table that is not there is written with the command, and with the Space
   of [own_space] where there is one. A table that is there keeps its values and changes only
   what was named and differs from what it holds. The command written is
   started once to read its versions; a command the table keeps is not started
   for them. *)
let decide ~find request =
  let source = request.source in
  function
  | None ->
    let* command, versions =
      match request.command with
      | Some path -> let* versions = named ~source path in Ok (path, versions)
      | None -> discovered ~source ~find
    in
    let space = own_space source in
    let set = if Option.is_some space then [ Command; Space ] else [ Command ] in
    Ok ({ Browser_configuration.command; space }, set, Created, Some versions)
  | Some (current : Browser_configuration.live_ego) ->
    let command = Option.value request.command ~default:current.command in
    let set = if String.equal command current.command then [] else [ Command ] in
    let* versions = if List.mem Command set then Result.map Option.some (named ~source command) else Ok None in
    let change = match set with [] -> Unchanged | keys -> Updated keys in
    Ok ({ current with Browser_configuration.command }, set, change, versions)

type plan =
  { store : Runtime_table_edit.store
  ; source : Browser_lane.Backend.t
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

let validated ~source ~path ~existing ~table ~set text =
  match set with
  | [] -> Ok ()
  | set ->
    let* edited = edited ~source ~existing ~table ~set text in
    Runtime_config_commit.validate_config_text ~runtime_config_path:path edited
    |> Result.map_error (fun reason -> Configuration_refused reason)

let plan ~find (request : request) =
  let path = request.store.path and source = request.source in
  let* observation, configuration = observe request.store in
    let existing = Browser_configuration.source_table (source_table source) configuration in
    let* table, set, change, versions = decide ~find request existing in
    let* () = validated ~source ~path ~existing ~table ~set observation.source_text in
    Ok
      { store = request.store
      ; source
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
         ~edit:(edited ~source:plan.source ~existing:plan.existing ~table:plan.table ~set:plan.set)
     with
     | Ok () -> Ok ()
     | Error Runtime_table_edit.Changed_meanwhile -> Error Configuration_changed
     | Error (Runtime_table_edit.Edit_refused error) -> Error error
     | Error (Runtime_table_edit.Not_written reason) -> Error (Not_written reason)
     | Error (Runtime_table_edit.Outcome_unknown reason) -> Error (Outcome_unknown reason))
