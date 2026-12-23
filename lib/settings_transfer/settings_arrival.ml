module Editor = Toml_line_editor
module Table = Runtime_toml_namespace

type change =
  | Patch_enabled of bool
  | Addon_enabled of bool
  | Auto_sync of bool
  | Next_due of float
  | Activation_mode of Keeper_activation_mode.t option
  | Goals_dropped of string list
  | Tables_of_this_server of string list
  | Key_files_of_this_server of string list

type t =
  { text : string
  ; changes : change list
  }

let ( let* ) = Result.bind

(* Every table is named, so a new one has to be put on a side here. The tuning
   tables of a connector travel: they say how long to wait, not whom to be. *)
let namespace_stays = function
  | Table.Transport
  | Table.Otel
  | Table.Graphql_hive
  | Table.Slack
  | Table.Discord
  | Table.Telegram
  | Table.Imessage -> true
  | Table.Providers
  | Table.Models
  | Table.Media_readers
  | Table.Model_sets
  | Table.Runtime
  | Table.Exec
  | Table.Egress
  | Table.Lsp
  | Table.Typesafeai
  | Table.Skills
  | Table.Fusion
  | Table.Keeper_readers
  | Table.Voice
  | Table.Tui
  | Table.Repositories
  | Table.Browser
  | Table.Machines
  | Table.Memory_os
  | Table.Keeper_settings
  | Table.Bootstrap
  | Table.Reactive
  | Table.Autonomous
  | Table.Heartbeat
  | Table.Wire_capture
  | Table.Debug
  | Table.Turn
  | Table.Supervisor
  | Table.Metrics
  | Table.Wiki_contents
  | Table.Vision
  | Table.Generated_media
  | Table.Peer_artifact
  | Table.Result_filter
  | Table.Attachments
  | Table.Maintenance
  | Table.Operator
  | Table.Host_pressure
  | Table.Sandbox
  | Table.Web_search
  | Table.Dashboard
  | Table.Lane_addons
  | Table.Session
  | Table.Shutdown
  | Table.Voice_bridge
  | Table.Board
  | Table.Process_memory_log
  | Table.Official_clients
  | Table.Slack_socket
  | Table.Discord_files
  | Table.Slack_files
  | Table.Slack_events
  | Table.Slack_caches
  | Table.Patch_walks -> false
;;

(* [one_password] is read by its own leaf and is not a namespace table. *)
let is_one_password name =
  String.starts_with ~prefix:(name ^ ".") Env_config_secret_refs.op_toml_key
;;

let table_stays name =
  is_one_password name
  ||
  match Table.of_key name with
  | Some table -> namespace_stays table
  | None -> false
;;

type section =
  { table : string option  (** The top-level table; [None] above the first header. *)
  ; lines : string list
  }

let sections content =
  let* lines, (_ : bool) =
    Editor.readable_lines content |> Result.map_error Editor.refusal_message
  in
  let close { table; lines } = { table; lines = List.rev lines } in
  let current, closed =
    List.fold_left2
      (fun (current, closed) line structural ->
        let continued = { current with lines = line :: current.lines }, closed in
        match if structural then Editor.header_of_line line else None with
        | Some (Editor.Table (table :: _) | Editor.Table_array (table :: _)) ->
          { table = Some table; lines = [ line ] }, close current :: closed
        | Some (Editor.Table [] | Editor.Table_array []) | None -> continued)
      ({ table = None; lines = [] }, [])
      lines
      (Editor.structural_lines lines)
  in
  Ok (List.rev (close current :: closed))
;;

let section_stays section = Option.fold ~none:false ~some:table_stays section.table

(* A table of this server goes where the file has its own, and one the file
   lacks goes last. The preview then shows the lines that change, not the same
   lines in another order. *)
let with_tables_of_this_server ~here incoming =
  let stays = List.filter section_stays here in
  let of_table table (section : section) = Option.equal String.equal section.table table in
  let place placed (section : section) =
    if not (section_stays section)
    then placed, [ section ]
    else if List.mem section.table placed
    then placed, []
    else section.table :: placed, List.filter (of_table section.table) stays
  in
  if List.filter section_stays incoming = stays
  then incoming
  else (
    let placed, kept = List.fold_left_map place [] incoming in
    List.concat kept
    @ List.filter (fun (section : section) -> not (List.mem section.table placed)) stays)
;;

let top_level content =
  let* document = Otoml_strings.parse content in
  match document with
  | Otoml.TomlTable entries -> Ok entries
  | Otoml.TomlInlineTable _
  | Otoml.TomlTableArray _
  | Otoml.TomlArray _
  | Otoml.TomlString _
  | Otoml.TomlInteger _
  | Otoml.TomlFloat _
  | Otoml.TomlBoolean _
  | Otoml.TomlOffsetDateTime _
  | Otoml.TomlLocalDateTime _
  | Otoml.TomlLocalDate _
  | Otoml.TomlLocalTime _ -> Error "the document is not a TOML table"
;;

let by_key entries = List.sort (fun (left, _) (right, _) -> String.compare left right) entries

let key_files text =
  match Runtime_toml.parse_string text with
  | Error (_ : Runtime_toml.parse_error list) -> []
  | Ok config ->
    List.filter_map
      (fun (provider : Runtime_schema.provider) ->
        match provider.credentials with
        | Some (Runtime_schema.File path) -> Some (provider.id, path)
        | Some (Runtime_schema.Env _ | Runtime_schema.Inline _) | None -> None)
      config.providers
;;

(* The other server's path names a file of its own disk. *)
let with_key_files ~key_file text =
  List.fold_left
    (fun result (provider, path) ->
      let* text, moved = result in
      match key_file provider with
      | Some mine when not (String.equal mine path) ->
        let table =
          Table.(path Providers) ("\"" ^ Editor.escape_string provider ^ "\".credentials")
        in
        let* text =
          Editor.edit_table_scalar text ~path:table ~key:"path" ~value:(Some mine)
          |> Result.map_error Editor.refusal_message
        in
        Ok (text, provider :: moved)
      | Some (_ : string) | None -> Ok (text, moved))
    (Ok (text, []))
    (key_files text)
;;

let runtime ~here ~key_file incoming =
  let here = Option.value here ~default:"" in
  let* incoming_sections = sections incoming in
  let* here_sections = sections here in
  let text =
    Editor.join_lines
      (List.concat_map
         (fun section -> section.lines)
         (with_tables_of_this_server ~here:here_sections incoming_sections))
      ~trailing_newline:true
  in
  let* incoming_values = top_level incoming in
  let* here_values = top_level here in
  let* written = top_level text in
  let entry_stays (name, _) = table_stays name in
  let own_incoming, travelling = List.partition entry_stays incoming_values in
  let own_here = List.filter entry_stays here_values in
  (* The sections were chosen by their headers. A table also written as a
     dotted key or an inline value shows up here as a difference. *)
  if by_key written <> by_key (travelling @ own_here)
  then
    Error
      "a table that belongs to each server is written outside a [section] of its own, so it \
       cannot be told apart"
  else (
    let replaced = by_key own_incoming <> by_key own_here in
    let names = List.sort_uniq String.compare (List.map fst (own_incoming @ own_here)) in
    let* text, moved = with_key_files ~key_file text in
    Ok
      { text
      ; changes =
          (if replaced then [ Tables_of_this_server names ] else [])
          @
          if moved = [] then [] else [ Key_files_of_this_server (List.rev moved) ]
      })
;;

let activation_mode_key = "activation_mode"

let keeper ~here ~registered ~name incoming =
  let* declared =
    Keeper_types_profile.materialization_defaults_of_content ~path:name incoming
    |> Result.map_error Keeper_types_profile.keeper_toml_load_error_to_string
  in
  let* () =
    if Person_keeper_declaration.written_for_a_person incoming
    then Error "it was written for a person's Keeper"
    else Ok ()
  in
  let declared = declared.activation_mode in
  let mode =
    match here with
    | Some mode -> mode
    | None -> if registered then Some Keeper_activation_mode.Manual else declared
  in
  if mode = declared
  then Ok { text = incoming; changes = [] }
  else (
    let edit =
      match mode with
      | None -> Keeper_toml_loader.Remove
      | Some mode ->
        Keeper_toml_loader.Set
          (Keeper_toml_loader.Toml_string (Keeper_activation_mode.to_string mode))
    in
    let* text =
      Keeper_toml_loader.edit_keeper_fields_in_content incoming [ activation_mode_key, edit ]
    in
    Ok { text; changes = [ Activation_mode mode ] })
;;

let patch ~here ~id incoming =
  let* patch =
    Patchbay_toml.parse_stored ~id incoming
    |> Result.map_error Patchbay_toml.parse_error_to_string
  in
  let* () =
    match patch.authority with
    | Patchbay_toml.Owned (_ : Patchbay_toml.Owner.t) -> Error "it is a person's patch"
    | Patchbay_toml.Operator_authority | Patchbay_toml.Shared -> Ok ()
  in
  let enabled = Option.value here ~default:false in
  Ok
    { text = Patchbay_toml.to_toml_string { patch with enabled }
    ; changes = (if enabled = patch.enabled then [] else [ Patch_enabled enabled ])
    }
;;

let lane_addon ~here incoming =
  let* declared = Lane_addon_config.source_enabled incoming in
  let enabled = Option.value here ~default:false in
  if Bool.equal enabled declared
  then Ok { text = incoming; changes = [] }
  else
    let* text =
      Lane_addon_binding_edit.(edit incoming (Set_enabled { enabled }))
      |> Result.map_error Lane_addon_binding_edit.refusal_message
    in
    Ok { text; changes = [ Addon_enabled enabled ] }
;;

let repository ~base_path ~here ~id incoming =
  let* repository = Settings_repository.of_text ~id incoming in
  let auto_sync = Option.value here ~default:false in
  Ok
    { text = Settings_repository.to_text ~base_path { repository with auto_sync }
    ; changes =
        (if Bool.equal auto_sync repository.auto_sync then [] else [ Auto_sync auto_sync ])
    }
;;

let schedule_text request =
  Yojson.Safe.pretty_to_string (Schedule_domain.schedule_request_to_yojson request) ^ "\n"
;;

let schedule_of_text ~id text =
  let* json =
    match Yojson.Safe.from_string text with
    | json -> Ok json
    | exception Yojson.Json_error detail -> Error detail
  in
  let* request = Schedule_domain.schedule_request_of_yojson json in
  if String.equal request.schedule_id id
  then Ok request
  else Error ("it is the schedule " ^ request.schedule_id)
;;

(* What was asked for, without what the ledger adds to it. *)
let same_schedule (left : Schedule_domain.schedule_request) (right : Schedule_domain.schedule_request) =
  let due (request : Schedule_domain.schedule_request) =
    match request.recurrence with
    | Schedule_domain.One_shot -> Some request.due_at
    | Schedule_domain.Interval _ | Schedule_domain.Daily _ | Schedule_domain.Cron _ -> None
  in
  String.equal
    (Schedule_domain.payload_digest left.payload)
    (Schedule_domain.payload_digest right.payload)
  && left.recurrence = right.recurrence
  && left.source = right.source
  && Option.equal Float.equal left.expires_at right.expires_at
  && Option.equal Float.equal (due left) (due right)
;;

let new_schedule ~now (request : Schedule_domain.schedule_request) =
  let* () =
    if Schedule_domain.is_terminal request.status then Error "it has already ended" else Ok ()
  in
  let* due_at =
    if Float.compare request.due_at now > 0
    then Ok request.due_at
    else (
      match request.recurrence with
      | Schedule_domain.One_shot -> Error "its one time has passed"
      | Schedule_domain.Interval _ | Schedule_domain.Daily _ | Schedule_domain.Cron _ ->
        Schedule_domain.next_due_after ~now request
        |> Option.to_result ~none:"it has no next time")
  in
  let* () =
    match request.expires_at with
    | Some expires_at when Float.compare expires_at due_at <= 0 ->
      Error "it ends before its next time"
    | Some (_ : float) | None -> Ok ()
  in
  Ok
    { text = schedule_text { request with due_at; status = Schedule_domain.Scheduled }
    ; changes = (if Float.equal due_at request.due_at then [] else [ Next_due due_at ])
    }
;;

let schedule ~now ~here request =
  match here with
  | None -> new_schedule ~now request
  | Some here when same_schedule here request -> Ok { text = schedule_text here; changes = [] }
  | Some (_ : Schedule_domain.schedule_request) ->
    Error "another schedule has this id here, and it stays as it is"
;;

let group ~known_goal ~id incoming =
  let* group =
    Keeper_group_config.parse_toml ~id incoming
    |> Result.map_error Keeper_group_config.read_error_to_string
  in
  let goals, dropped = List.partition known_goal group.goals in
  Ok
    { text = Keeper_group_config.to_toml_string { group with goals }
    ; changes =
        (match dropped with
         | [] -> []
         | _ :: _ -> [ Goals_dropped dropped ])
    }
;;
