module Editor = Toml_line_editor
module Table = Runtime_toml_namespace

type change =
  | Next_due of float
  | Goals_dropped of string list
  | Tables_of_this_server of string list
  | Key_files_of_this_server of string list
  | Settings_left_out of string list

type t =
  { text : string
  ; changes : change list
  }

open Result.Syntax

(* Where a server listens, its certificates, and where it finds [op] and the
   token of 1Password are its own: they name addresses and files of one machine.
   Every table is named, so a new namespace table must be put on a side here. *)
let namespace_stays = function
  | Table.Transport
  | Table.One_password -> true
  | Table.Otel
  | Table.Graphql_hive
  | Table.Slack
  | Table.Discord
  | Table.Telegram
  | Table.Imessage
  | Table.Providers
  | Table.Media_readers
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
  | Table.Approval
  | Table.Supervisor
  | Table.Metrics
  | Table.Wiki_contents
  | Table.Vision
  | Table.Generated_media
  | Table.Peer_artifact
  | Table.Result_filter
  | Table.Attachments
  | Table.Maintenance
  | Table.Workspace_cleanup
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
  | Table.Patch_walks
  | Table.Keeper_oauth
  | Table.Mcp_client -> false
;;

let table_stays name =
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

(* One setting of another release would refuse the whole file here, and no
   reader of this server asks for it. A retired one would only warn, at every
   start, and goes with them. A known setting with a wrong value stays in the
   text, for the check of the save to refuse. *)
let without_unknown_settings text =
  let* report = Keeper_runtime_config.validate_source_text text in
  let unknown =
    List.filter_map
      (fun (issue : Keeper_runtime_config.validation_issue) ->
        match issue.kind, issue.severity with
        | Keeper_runtime_config.Unknown_key, Keeper_runtime_config.Error
        | ( Keeper_runtime_config.Retired_key
          , (Keeper_runtime_config.Error | Keeper_runtime_config.Warning) ) -> Some issue.key
        | Keeper_runtime_config.Unknown_key, Keeper_runtime_config.Warning
        | ( ( Keeper_runtime_config.Invalid_schema_version
            | Keeper_runtime_config.Type_mismatch
            | Keeper_runtime_config.Out_of_range )
          , (Keeper_runtime_config.Error | Keeper_runtime_config.Warning) ) -> None)
      report.issues
  in
  let removal key =
    match Option.map List.rev (Editor.key_path_of_line (key ^ " = 0")) with
    | Some (field :: table) -> Ok (List.rev table, field, None)
    | Some [] | None -> Error (key ^ " does not read as the name of a setting")
  in
  let* removals =
    List.fold_right
      (fun key rest ->
        let* rest = rest in
        let* removal = removal key in
        Ok (removal :: rest))
      unknown
      (Ok [])
  in
  let* text =
    Editor.edit_nested_values text removals
    |> Result.map_error (fun error ->
      Printf.sprintf
        "this server does not know %s, and the file cannot be written without it: %s"
        (String.concat ", " unknown)
        (Editor.nested_edit_error_message error))
  in
  Ok (text, unknown)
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
    let* text, left_out = without_unknown_settings text in
    Ok
      { text
      ; changes =
          List.concat
            [ (if replaced then [ Tables_of_this_server names ] else [])
            ; (if moved = [] then [] else [ Key_files_of_this_server (List.rev moved) ])
            ; (if left_out = [] then [] else [ Settings_left_out left_out ])
            ]
      })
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
  let proposed = { request with due_at; status = Schedule_domain.Scheduled } in
  let* () = Schedule_domain.validate_new_timing proposed in
  Ok
    { text = schedule_text proposed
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
