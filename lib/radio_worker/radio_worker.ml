module Call = Lane_addon_call_context
module Command = Radio_store.Command
module Config = Radio_station.Config
module Configure = Radio_worker_configure
module Fields = Json_decode_fields
module Hours = Radio_store.Listener_hours
module Intake = Radio_worker_intake
module Laws = Radio_worker_laws
module Press = Radio_newsroom.Press
module Programmes = Radio_store.Programmes
module Questions = Radio_worker_questions
module Reply = Radio_worker_reply
module Requests = Radio_store.Requests
module Rota = Radio_store.Rota
module Settings = Radio_station.Desk
module Voices = Radio_voices.Desk

open Result.Syntax

type t = {
  db : Radio_store.Database.t;
  station : string;
  configuration : Configure.t;
  voices : Voices.t;
  audience : unit -> Radio_store.Audience.t;
  now : unit -> float;
  mic : string -> string;
  returns : string -> string option;
  settings_changed : unit -> unit;
  max_reply_bytes : int;
}

let create env ~sw ~db ~station ~configuration ~voices ~live ~audience ~now ~mic ~returns
    ~settings_changed ~max_reply_bytes =
  let on_air base = Radio_store.Database.snapshot db (fun reading -> Radio_store.Channels.on_air reading base) in
  let most_bytes = Reply.voice_room ~max_reply_bytes in
  let voices = Voices.create env ~sw voices ~live ~station ~on_air ~most_bytes in
  { db; station; configuration; voices; audience; now; mic; returns; settings_changed; max_reply_bytes }

let desk : string -> Laws.desk option = function
  | "radio_settings" -> Some Settings
  | "radio_voices" -> Some Voices
  | "radio_configure" -> Some Configure
  | "radio_listeners" -> Some Listeners
  | "radio_newsroom" -> Some Newsroom
  | "radio_shifts" -> Some Shifts
  | "radio_request_reply" -> Some Request_reply
  | _ -> None

let invalid result = Result.map_error (fun reason -> Command.Refused { code = "invalid_input"; reason }) result
let unknown_tool () = Command.refused "unknown_tool" "Unknown radio tool"

(* This is the private port named by the host, never a tool argument.
   In particular a caller named "operator" on lane_call is still a Keeper. *)
let operator args =
  let* _ = Fields.object_fields ~context:Call.operator_tool ~required:[ "tool"; "arguments" ] args in
  let* tool = Fields.required_string_field args "tool" in
  let+ fields = Fields.required_object_field args "arguments" in
  Laws.Operator, None, false, tool, fields

let keeper args =
  let* envelope = Call.of_json args in
  let+ who, by = match envelope.principal, envelope.controller with
    | Keeper name, None -> Result.map (fun name -> Laws.Keeper, Some name) (Radio_station.Text.handle name)
    | Keeper _, Some _ | (Authenticated_agent _ | Host_actor _ | Anonymous | Operator), _ ->
      Ok (Laws.Unverified, None) in
  who, by, Option.is_some envelope.webhook_event_id, envelope.tool, envelope.arguments

let admitted port ~previous_pending args =
  let* who, by, delivery, name, arguments =
    invalid (match (port : Reply.port) with Operator -> operator args | Keeper -> keeper args) in
  match Laws.ask who previous_pending delivery (desk name) with
  | Invalid_caller -> Command.refused "invalid_caller" "A Keeper identity is required"
  | Busy -> Command.refused "controller_busy" "Check radio_status again after the previous operation settles."
  | Unknown_tool -> unknown_tool ()
  | Operator_only -> Command.refused "operator_only" (name ^ " is restricted to operator authority")
  | Unexpected_delivery -> Command.refused "unexpected_delivery" "No webhook event was requested"
  | Receive target -> Ok (target, by, arguments)

let load worker () = Config.load worker.station

let sources = function
  | None -> Some [] (* A standalone roster has no feed configuration. *)
  | Some file -> Radio_newsroom.Desk.sources_at (Filename.concat (Filename.dirname file) "news-feeds.json")

let listeners worker ~by ~fits args =
  Hours.for_participant worker.db ~load:(load worker) ~by ~audience:worker.audience
    ~now:worker.now ~fits args

(* Only these two pages write files. A failed write or voice launch may
   already have taken effect. Details of the filesystem and service stay
   private, including when the revision could not be read. *)
let edit ~settings_changed ~desk change run =
  let transfer, outcome =
    Addon_records.Writes.observe (fun writes ->
      match run writes with
      | result -> Ok result
      | exception exn -> Error (exn, Printexc.get_raw_backtrace ())) in
  let attempted = match transfer with
    | Lane_action_laws.Not_attempted -> false
    | Started | Completed -> true in
  if Laws.refresh change attempted then settings_changed ();
  let result = match outcome with
    | Ok result -> result
    | Error (exn, backtrace) -> Printexc.raise_with_backtrace exn backtrace in
  (match result with
   | Error (Settings.Private why) ->
     Log.LaneAddon.warn ~category:Tool "radio %s could not complete the request (%S)"
       desk (Radio_station.Text.beginning ~most:512 why)
   | Ok _ | Error (Settings.Invalid _) -> ());
  match Lane_action_laws.worker_status transfer (Result.is_ok result), result with
  | Package_confirmed, Ok page -> Ok page
  | Package_failed_before_effect, Error (Settings.Invalid why) -> Command.refused "refused" why
  | Package_failed_before_effect, Error (Settings.Private _) ->
    Command.refused "refused" "The station could not apply this request. Read the current settings before retrying."
  | Package_outcome_unknown, (Ok _ | Error _) | Package_confirmed, Error _ | Package_failed_before_effect, Ok _ ->
    Error (Command.Failed "incomplete radio operation")

type failure = Desk_error of Command.trouble | Unavailable_before_effect

let from_desk result = Result.map_error (fun cause -> Desk_error cause) result

(* Each transactional desk explicitly marks the first possible durable
   effect. A staged shift cannot commit until its receipt fits. Record
   failures before this boundary separately from caller refusals.
   Uncaught exceptions and a lost response remain unknown. *)
let changing ?(on_commit = ignore) run =
  let started = ref false in
  let mark_effect () = started := true in
  match run ~mark_effect with
  | Ok value -> on_commit !started; Ok value
  | Error (Command.Refused _ as cause) ->
    if !started then Error (Desk_error (Command.Failed "radio operation already started"))
    else Error (Desk_error cause)
  | Error (Command.Failed _ as cause) ->
    if !started then Error (Desk_error cause)
    else Error Unavailable_before_effect

let send ~max_reply_bytes ?id port target what run =
  let change = Laws.after_call target what in
  let confirmed = Reply.confirmed port target change in
  let fits value = Lane_worker_reply.bytes ?id (confirmed value) <= max_reply_bytes in
  match run change ~fits with
  | Ok value -> Ok (confirmed value)
  | Error Unavailable_before_effect -> Ok (Reply.unavailable_before_effect port)
  | Error (Desk_error cause) -> Error cause

let records ~connect ~station =
  match station with
  | None -> Command.refused "refused" "Configure a radio data directory and station.toml first"
  | Some path ->
    let* db = match connect () with
      | Ok db -> Ok db
      | Error _ -> Command.refused "unavailable" "Check that the station has opened its records." in
    Ok (path, db)

let editor ~connect ~station =
  let+ path, db = records ~connect ~station in
  path, Configure.check_edit db

let news ~connect ~roster ~settings ~by ~now send args =
  let* fields = invalid (Radio_store.Fields.as_object Result.ok "radio_newsroom" args) in
  let* request = Press.request fields in
  let* file, db = records ~connect ~station:roster in
  send Laws.No_edit (fun _ ~fits ->
    let result = Command.read db (fun db ->
        let* base = Command.failed (Config.load file) in
        let* station = Command.failed (Radio_store.Channels.on_air db base) in
        let feeds = sources settings in
        let* page = Press.read db station ~actor:by ~current:true ~feeds ~at:(now ()) request in
        if fits page then Ok page
        else Command.refused "response_too_large" "Reduce the number of news items in the reply") in
    Result.map_error (function
      | Command.Refused _ as problem -> Desk_error problem
      | Command.Failed _ -> Unavailable_before_effect) result)

let settings ~connect ~station ~settings_changed send fields =
  let* request = invalid (Settings.request fields) in
  let* path, on_air = editor ~connect ~station in
  send (Settings.edit request) (fun change ~fits ->
    edit ~settings_changed ~desk:"settings" change (fun writes ->
      Settings.perform ~fits ~on_air (Some writes) path request) |> from_desk)

let profiles ~connect ~station ~settings_changed ~equipment ~max_reply_bytes send fields =
  let* page = invalid (Voices.page ~equipment fields) in
  let* station, on_air = editor ~connect ~station in
  let numbers () = Radio_voices.Reading.numbers (Filename.concat (Filename.dirname station) "voices.json") in
  let most_bytes = Reply.voice_room ~max_reply_bytes in
  send (Voices.page_edit page) (fun change ~fits ->
    edit ~settings_changed ~desk:"voices" change (fun writes ->
      Voices.perform_page ~station ~on_air ~numbers ~most_bytes ~fits writes page) |> from_desk)

let request_reply ~connect ~roster ~by ~now send fields =
  let* request = Requests.reply fields in
  let* file, db = records ~connect ~station:roster in
  let load () = Config.load file in
  send Laws.No_edit (fun _ ~fits ->
    changing (fun ~mark_effect ->
      Requests.invoke db ~load ~by ~now ~fits ~mark_effect request))

let change_programme db ~load ~now ~settings_changed send programme =
  send Laws.Save (fun change ~fits ->
    let on_commit attempted = if Laws.refresh change attempted then settings_changed () in
    changing ~on_commit (fun ~mark_effect ->
      Programmes.invoke db ~load ~now ~fits ~mark_effect programme))

let respond worker ?id port target ~by fields =
  let send = send ~max_reply_bytes:worker.max_reply_bytes ?id port target in
  match target with
  | Settings ->
    settings ~connect:(fun () -> Ok worker.db) ~station:(Some worker.station)
      ~settings_changed:worker.settings_changed send fields
  | Voices ->
    let* request = invalid (Voices.request fields) in
    send (Voices.edit request) (fun change ~fits ->
      edit ~settings_changed:worker.settings_changed ~desk:"voices" change (fun writes ->
        Voices.perform ~fits worker.voices writes request) |> from_desk)
  | Configure ->
    let* request = Programmes.request fields in
    (match request with
     | Status ->
       send No_edit (fun _ ~fits ->
         Configure.status worker.configuration worker.db ~load:(load worker) ~now:worker.now ~fits |> from_desk)
     | Reload ->
       send Save (fun change ~fits ->
         let on_commit attempted =
           if Laws.refresh change attempted then (
             worker.settings_changed ();
             Radio_search.Services.forget_spotify worker.configuration.services) in
         changing ~on_commit (fun ~mark_effect ->
           Configure.reload worker.configuration worker.db ~load:(load worker) ~now:worker.now ~fits ~mark_effect))
     | Change programme ->
       change_programme worker.db ~load:(load worker) ~now:worker.now
         ~settings_changed:worker.settings_changed send programme)
  | Listeners -> send No_edit (fun _ ~fits -> listeners worker ~by ~fits fields |> from_desk)
  | Newsroom ->
    let station = Some worker.station in
    news ~connect:(fun () -> Ok worker.db) ~roster:station ~settings:station ~by ~now:worker.now send fields
  | Shifts ->
    let* request = Rota.request fields in
    send No_edit (fun _ ~fits ->
      changing (fun ~mark_effect ->
        Rota.invoke worker.db ~load:(load worker) ~by ~now:worker.now ~mic:worker.mic
          ~returns:worker.returns ~fits ~mark_effect request))
  | Request_reply ->
    request_reply ~connect:(fun () -> Ok worker.db) ~roster:(Some worker.station) ~by ~now:worker.now send fields

let at_a_desk respond ~previous_pending name args =
  let port = if String.equal name Call.operator_tool then Reply.Operator else Reply.Keeper in
  try
    if not (String.equal name Call.operator_tool || String.equal name Call.tool_name)
    then Reply.refused port ~code:"invalid_entrypoint" ~reason:"Use a MASC host connection"
    else
      let outcome =
        let* target, by, fields = admitted port ~previous_pending args in
        respond port target ~by fields in
      match outcome with
      | Ok ready -> ready
      | Error (Refused { code; reason }) -> Reply.refused port ~code ~reason
      | Error (Failed _) -> Reply.unavailable port
  with
  | (Eio.Cancel.Cancelled _ | Out_of_memory | Stack_overflow | Sys.Break) as exn -> raise exn
  | _ -> Reply.unavailable port

let answer ~max_reply_bytes ?id arguments invoke =
  let args = Option.value arguments ~default:(`Assoc []) in
  Lane_worker_server.bounded ?id ~max_reply_bytes (invoke args)

let call worker ~previous_pending ?id name arguments =
  answer ~max_reply_bytes:worker.max_reply_bytes ?id arguments (fun args ->
    match Questions.tool name with
    | Some tool ->
      let load = Intake.settings ~station:(Some worker.station) in
      let may_send = Intake.may_send worker.db ~load ~now:worker.now in
      Questions.answer ~may_send worker.db ~now:worker.now ~max_reply_bytes:worker.max_reply_bytes tool args
    | None -> at_a_desk (respond worker ?id) ~previous_pending name args)

let host_protocol : Yojson.Safe.t = `Assoc [ "radio_patchbay", `Int 7 ]

(* The caller supplies only [arguments]. The station adds the controller's
   previous-operation flag and the equipment or output ports after that
   object. No path or clock can be selected by a tool invocation. *)
type attachment = Bare | Equipment of Yojson.Safe.t | Outputs of Yojson.Safe.t

let ports value =
  let port name value =
    let* text = Radio_store.Fields.as_text name value in
    if Addon_records.Json.is_blank text then Error "A station port needs a name" else Ok text in
  let* outputs = Radio_store.Fields.as_list port "station_outputs" value in
  match Addon_records.Json.repeated outputs with
  | Some _ -> Error "The station reports a port twice"
  | None -> Ok outputs

let exchange ~connect ~station ?standalone_roster ~now ~max_reply_bytes ~question line =
  let changed = ref false and ready = ref false in
  let settings_changed () = changed := true in
  let signal_ready () = ready := true in
  (* A configured file stays authoritative when a reload fails.
     The editor never receives a path to the standalone template. *)
  let roster = match station with Some _ -> station | None -> standalone_roster in
  let serve attachment name previous_pending arguments =
    let respond (port : Reply.port) (target : Laws.desk) ~by fields =
      let send = send ~max_reply_bytes port target in
      match port, target, attachment with
      | Operator, Settings, Bare ->
        settings ~connect ~station ~settings_changed send fields
      | Operator, Configure, Bare ->
        let* request = Programmes.request fields in
        (match request with
         | Status | Reload ->
           Command.refused "invalid_action" "The running station handles status and reload"
         | Change programme ->
           let* file, db = records ~connect ~station:roster in
           change_programme db ~load:(fun () -> Config.load file) ~now ~settings_changed send programme)
      | Operator, Voices, Equipment equipment ->
        profiles ~connect ~station ~settings_changed ~equipment ~max_reply_bytes send fields
      | (Keeper | Operator), Request_reply, Bare ->
        request_reply ~connect ~roster ~by ~now send fields
      | (Keeper | Operator), Newsroom, Bare ->
        news ~connect ~roster ~settings:station ~by ~now send fields
      | (Keeper | Operator), Shifts, Outputs names ->
        let* outputs = invalid (ports names) in
        let* request = Rota.request fields in
        let* file, db = records ~connect ~station:roster in
        let load () = Config.load file in
        send No_edit (fun _ ~fits ->
          changing (fun ~mark_effect ->
            Rota.invoke_wired db ~load ~by ~outputs ~now ~fits ~mark_effect ~signal_ready request))
      | Operator, (Settings | Configure), (Equipment _ | Outputs _)
      | Operator, Voices, (Bare | Outputs _)
      | (Keeper | Operator), (Request_reply | Newsroom), (Equipment _ | Outputs _)
      | (Keeper | Operator), Shifts, (Bare | Equipment _) ->
        Command.refused "invalid_input" "Unexpected or missing station attachment"
      | Keeper, (Settings | Voices | Configure), (Bare | Equipment _ | Outputs _)
      | (Keeper | Operator), Listeners, (Bare | Equipment _ | Outputs _) ->
        unknown_tool () in
    answer ~max_reply_bytes (Some arguments) (at_a_desk respond ~previous_pending name) in
  let malformed () = Lane_worker_reply.text ~is_error:true "Expected a radio host tool and its arguments" in
  let reply = match Addon_records.Json.of_string line with
    | Ok (`List [ `String name; `Bool previous; arguments ]) -> serve Bare name previous arguments
    | Ok (`List [ `String name; `Bool previous; arguments; `Assoc [ "voice_equipment", equipment ] ]) ->
      serve (Equipment equipment) name previous arguments
    | Ok (`List [ `String name; `Bool previous; arguments; `Assoc [ "station_outputs", outputs ] ]) ->
      serve (Outputs outputs) name previous arguments
    | Ok (`List [ `String name; arguments ]) ->
      (match Questions.tool name with None -> malformed () | Some tool -> question tool arguments)
    | Ok _ | Error _ -> malformed () in
  `Assoc [ "reply", Mcp_protocol.Mcp_types.tool_result_to_yojson reply;
           "settings_changed", `Bool !changed; "signals_ready", `Bool !ready ]
