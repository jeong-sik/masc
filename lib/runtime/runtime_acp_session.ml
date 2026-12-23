open Runtime_acp_protocol
open Result.Syntax

let mcp_server_to_acp_json (srv : Runtime_acp_protocol.mcp_http_server) : Yojson.Safe.t =
  `Assoc
    [ "type", `String "http"
    ; "name", `String srv.Runtime_acp_protocol.name
    ; "url", `String srv.Runtime_acp_protocol.url
    ; ( "headers"
      , `List
          (List.map
             (fun (name, value) ->
                `Assoc [ "name", `String name; "value", `String value ])
             srv.Runtime_acp_protocol.headers) )
    ]
;;

(* ── Session lifecycle RPCs ───────────────────────────────────────────────── *)

let set_mode t ~session_id ~mode_id =
  let params = `Assoc [ "sessionId", `String session_id; "modeId", `String mode_id ] in
  Runtime_acp_connection.rpc_call_decoded
    t
    ~method_name:"session/set_mode"
    ~params
    ~decoder:{ Runtime_acp_protocol.decode = (fun _ -> Ok ()) }
;;

let set_model t ~session_id ~model_id =
  let params = `Assoc [ "sessionId", `String session_id; "modelId", `String model_id ] in
  Runtime_acp_connection.rpc_call_decoded
    t
    ~method_name:"session/set_model"
    ~params
    ~decoder:{ Runtime_acp_protocol.decode = (fun _ -> Ok ()) }
;;

let send_config_option ?on_result t ~session_id ~config_id ~value =
  let params =
    `Assoc
      [ "sessionId", `String session_id
      ; "configId", `String config_id
      ; "value", `String value
      ]
  in
  Runtime_acp_connection.rpc_call_decoded
    ?on_result
    t
    ~method_name:"session/set_config_option"
    ~params
    ~decoder:{ Runtime_acp_protocol.decode = (fun json -> Ok (Runtime_acp_protocol.config_snapshot json)) }
;;

let set_config_option t ~session_id ~config_id ~value =
  send_config_option t ~session_id ~config_id ~value
  |> Result.map (Option.value ~default:[])
;;

(* A close is best effort on a session the caller is leaving, so the caller
   bounds how long it waits for the agent to confirm. *)
let close_session ~timeout_s t ~session_id =
  Runtime_acp_connection.with_state_lock t (fun () ->
    Hashtbl.remove t.Runtime_acp_connection.selection_watches session_id;
    Hashtbl.remove t.Runtime_acp_connection.session_context session_id);
  let method_name = "session/close" in
  let params = `Assoc [ "sessionId", `String session_id ] in
  Runtime_acp_connection.rpc_call_with_wait
    t
    ~method_name
    ~params
    ~decoder:{ Runtime_acp_protocol.decode = (fun _ -> Ok ()) }
    ~wait:(fun promise ->
      match Eio.Time.with_timeout t.Runtime_acp_connection.clock timeout_s (fun () -> Ok (Eio.Promise.await promise)) with
      | Ok resp -> Ok resp
      | Error `Timeout ->
        (match Eio.Promise.peek promise with
         | Some resp -> Ok resp
         | None -> Error (Runtime_acp_error.Timeout (Runtime_timeout_payload.of_acp ~stage:method_name ~timeout_s))))
;;

let with_session_observer t ~session_id ~on_event f =
  Runtime_acp_connection.with_state_lock t (fun () -> Hashtbl.replace t.Runtime_acp_connection.session_observers session_id on_event);
  Fun.protect
    ~finally:(fun () -> Runtime_acp_connection.with_state_lock t (fun () -> Hashtbl.remove t.Runtime_acp_connection.session_observers session_id))
    f
;;

(* Keep advertised choices for the next request without answering a
   current-value comparison from an earlier selection or session. *)
let option_menu options =
  List.map (fun (opt : Runtime_acp_protocol.config_option) -> { opt with Runtime_acp_protocol.current_value = "" }) options
;;

(* Some hosts reply to load/resume with just [{}]. Only an omitted
   field on such a reply can reuse a menu. An explicit empty menu revokes
   the choices, and cached options cannot attest to an active value. *)
let session_catalog t ?reattached ?replayed_options (info : Runtime_acp_protocol.session_info) =
  let omitted field =
    match reattached with
    | None -> false
    | Some json -> Option.is_none (Runtime_acp_protocol.json_field field json)
  in
  Runtime_acp_connection.with_state_lock t (fun () ->
    let available_modes =
      if omitted "modes" then t.Runtime_acp_connection.cached_available_modes else info.Runtime_acp_protocol.available_modes
    and available_models =
      if omitted "models" then t.Runtime_acp_connection.cached_available_models else info.Runtime_acp_protocol.available_models
    and config_options =
      if not (omitted "configOptions") then info.Runtime_acp_protocol.config_options
      else match replayed_options with
        | Some options -> options
        | None -> option_menu t.Runtime_acp_connection.cached_config_options
    in
    t.Runtime_acp_connection.cached_available_modes <- available_modes;
    t.Runtime_acp_connection.cached_available_models <- available_models;
    t.Runtime_acp_connection.cached_config_options <- config_options;
    { info with Runtime_acp_protocol.available_modes; available_models; config_options })
;;

let is_effort_category = function
  | Some ("thought_level" | "thinking") -> true
  | Some _ | None -> false
;;

let parse_wire_effort ~driver (raw : string) : Llm_provider.Reasoning_effort.t option =
  effort_of_driver_string ~driver raw
;;

let preferred_wire_value_of_effort ~driver (effort : Llm_provider.Reasoning_effort.t) : string =
  let module E = Llm_provider.Reasoning_effort in
  match driver with
  | Runtime_acp_protocol.Antigravity | Runtime_acp_protocol.Kimi_code | Runtime_acp_protocol.Muse_code | Runtime_acp_protocol.Grok_build -> E.to_string effort
  | Runtime_acp_protocol.Mistral_vibe ->
    (match effort with
     | E.None_ -> "off"
     | E.Minimal | E.Low | E.Medium | E.High | E.XHigh | E.Max | E.Ultra ->
       E.to_string effort)
;;

let resolve_model_option_value ~driver ~(requested : Runtime_acp_protocol.model_selection) ~(option : Runtime_acp_protocol.config_option) =
  match requested with
  | Runtime_acp_protocol.Keep_cli_default -> None
  | Runtime_acp_protocol.Explicit_model raw ->
    let trimmed = String.trim raw in
    if trimmed = ""
    then None
    else (
      let candidate =
        match option.Runtime_acp_protocol.available_values with
        | [] -> Some trimmed
        | available when List.mem trimmed available -> Some trimmed
        | available ->
          Log.Runtime_agent.warn
            "skipping unsupported ACP config option %s=%S for %s (available: [%s])"
            option.Runtime_acp_protocol.id
            trimmed
            (driver_to_string driver)
            (String.concat ", " available);
          None
      in
      match candidate with
      | Some value when not (String.equal value option.Runtime_acp_protocol.current_value) -> Some value
      | Some _ | None -> None)
;;

(* Clamp a typed {!Llm_provider.Reasoning_effort.t} against the CLI's advertised
   [available_values] using {!Llm_provider.Reasoning_effort.compare} / [rank].
   Never silently upgrades upward (e.g. Low -> Medium/High) and never silently
   disables thinking (positive effort -> None_/off); if no matching effort <=
   requested exists, logs a warning and returns [None] so the CLI keeps its
   active default. *)
let resolve_effort_option_value
      ~driver
      ~(requested : Llm_provider.Reasoning_effort.t)
      ~(option : Runtime_acp_protocol.config_option)
  =
  let module E = Llm_provider.Reasoning_effort in
  let candidate =
    match option.Runtime_acp_protocol.available_values with
    | [] -> Some (preferred_wire_value_of_effort ~driver requested)
    | available ->
      let parsed_rev, unrecognized_rev =
        List.fold_left
          (fun (ok_acc, bad_acc) wire ->
             match parse_wire_effort ~driver wire with
             | Some eff -> (eff, wire) :: ok_acc, bad_acc
             | None -> ok_acc, wire :: bad_acc)
          ([], [])
          available
      in
      let parsed = List.rev parsed_rev in
      let unrecognized = List.rev unrecognized_rev in
      if unrecognized <> []
      then
        Log.Runtime_agent.warn
          "ignoring unrecognized advertised ACP effort values [%s] on %s option %s"
          (String.concat ", " unrecognized)
          (driver_to_string driver)
          option.Runtime_acp_protocol.id;
      let exact_matches =
        List.filter_map
          (fun (eff, wire) -> if E.equal eff requested then Some wire else None)
          parsed
      in
      (match exact_matches with
       | first :: _ ->
         if List.mem option.Runtime_acp_protocol.current_value exact_matches
         then Some option.Runtime_acp_protocol.current_value
         else (
           let preferred = preferred_wire_value_of_effort ~driver requested in
           if List.mem preferred exact_matches then Some preferred else Some first)
       | [] ->
         if E.rank requested = 0
         then (
           Log.Runtime_agent.warn
             "skipping ACP effort %s on %s option %s (no %S value advertised in [%s])"
             (E.to_string requested)
             (driver_to_string driver)
             option.Runtime_acp_protocol.id
             (preferred_wire_value_of_effort ~driver requested)
             (String.concat ", " available);
           None)
         else (
           let below_positive =
             List.filter
               (fun (eff, _) -> E.rank eff > 0 && E.compare eff requested <= 0)
               parsed
           in
           match below_positive with
           | [] ->
             Log.Runtime_agent.warn
               "skipping ACP effort %s on %s option %s (no advertised positive effort <= requested in [%s]; keeping CLI default)"
               (E.to_string requested)
               (driver_to_string driver)
               option.Runtime_acp_protocol.id
               (String.concat ", " available);
             None
           | first :: rest ->
             let _, wire =
               List.fold_left
                 (fun ((best_eff, _) as best) ((cand_eff, _) as cand) ->
                    if E.compare cand_eff best_eff > 0 then cand else best)
                 first
                 rest
             in
             Some wire))
  in
  match candidate with
  | Some value when not (String.equal value option.Runtime_acp_protocol.current_value) -> Some value
  | Some _ | None -> None
;;

let find_option options id =
  List.find_opt (fun (opt : Runtime_acp_protocol.config_option) -> String.equal opt.Runtime_acp_protocol.id id) options
;;

let find_effort_option options config_id =
  match find_option options config_id with
  | Some _ as found -> found
  | None -> List.find_opt (fun (opt : Runtime_acp_protocol.config_option) -> is_effort_category opt.Runtime_acp_protocol.category) options
;;

let find_model_option ~driver options =
  match find_option options (profile_of_driver driver).model_config_id with
  | Some _ as found -> found
  | None ->
    List.find_opt (fun (opt : Runtime_acp_protocol.config_option) ->
        Option.equal String.equal opt.Runtime_acp_protocol.category (Some "model")) options
;;

let option_model (option : Runtime_acp_protocol.config_option) =
  String_util.option_trim (Some option.Runtime_acp_protocol.current_value)
;;

(* No model entry leaves the observation alone. A model entry with
   no value explicitly withdraws it. A snapshot always replaces the menu. *)
let model_report ~driver options =
  Option.map option_model (find_model_option ~driver options)
;;

(* A partial refresh can retire a model option without withdrawing the
   selection. Retain only the observed ID and value, never its old menu. *)
let model_choice ~driver ?previous options =
  match find_model_option ~driver options with
  | Some option -> Some (option.Runtime_acp_protocol.id, option_model option)
  | None -> previous
;;

(* An ACP host can report the family and the effort separately, in either
   order. Track the value without restoring expired options to the menu. *)
let effort_report ~driver options =
  match (profile_of_driver driver).effort_channel with
  | Effort_at_start -> None
  | Effort_in_session { config_id } ->
    Option.map (fun (opt : Runtime_acp_protocol.config_option) -> String.trim opt.Runtime_acp_protocol.current_value)
      (find_effort_option options config_id)
;;

let session_after_event ~driver (info : Runtime_acp_protocol.session_info) = function
  | Runtime_acp_protocol.Mode_updated id -> { info with Runtime_acp_protocol.current_mode_id = Some id }
  | Runtime_acp_protocol.Config_options_updated config_options ->
    let reported_effort = match effort_report ~driver config_options with
      | Some _ as value -> value
      | None -> info.Runtime_acp_protocol.reported_effort
    in
    let info = { info with Runtime_acp_protocol.config_options; reported_effort } in
    (match model_report ~driver config_options with
     | None -> info
     | Some model ->
       { info with Runtime_acp_protocol.current_model_id = model; reported_model_id = model })
  | Runtime_acp_protocol.Text_delta _ | Runtime_acp_protocol.Thought_delta _ | Runtime_acp_protocol.Media_output _ | Runtime_acp_protocol.Tool_call_started _
  | Runtime_acp_protocol.Tool_call_updated _ | Runtime_acp_protocol.Usage_updated _ -> info
;;

(* Antigravity exposes a full ID in models and can use a base name and
   separate thought level in configOptions. A different explicit
   level must never count for the requested one. *)
let model_components ~driver expected =
  match driver, String.rindex_opt expected '-' with
  | Runtime_acp_protocol.Antigravity, Some i when String.starts_with ~prefix:"gemini-" expected ->
    let suffix = String.sub expected (i + 1) (String.length expected - i - 1) in
    Option.map (fun level -> String.sub expected 0 i, level)
      (effort_of_driver_string ~driver suffix)
  | (Runtime_acp_protocol.Antigravity | Runtime_acp_protocol.Kimi_code | Runtime_acp_protocol.Mistral_vibe | Runtime_acp_protocol.Muse_code | Runtime_acp_protocol.Grok_build), _ -> None
;;

let names_model ~driver ~available_models expected value =
  String.equal expected value ||
  Option.fold ~none:false ~some:(fun (short, _) ->
    String.equal short value && List.mem expected available_models)
    (model_components ~driver expected)
;;

let agrees_with_model_effort ~driver expected value =
  match model_components ~driver expected with
  | None -> true
  | Some (_, level) -> effort_of_driver_string ~driver value = Some level
;;

let initial_session ~driver ?replayed_model (info : Runtime_acp_protocol.session_info) =
  let model = match info.Runtime_acp_protocol.current_model_id with
    | Some _ -> info.Runtime_acp_protocol.reported_model_id
    | None ->
      Option.value (model_report ~driver info.Runtime_acp_protocol.config_options) ~default:replayed_model in
  { info with Runtime_acp_protocol.current_model_id = model; reported_model_id = model
            ; reported_effort = effort_report ~driver info.Runtime_acp_protocol.config_options }
;;

let watch_until_prompt t ~expected ~refuse result =
  match Runtime_acp_session_update.parse_session_info result with
  | Error _ -> () (* The RPC decoder reports the malformed response. *)
  | Ok info ->
    let driver = t.Runtime_acp_connection.driver in
    let available_models = info.Runtime_acp_protocol.available_models in
    let accepts options =
      let model_ok = match model_report ~driver options with
        | None -> true
        | Some None -> false
        | Some (Some id) -> names_model ~driver ~available_models expected id
      in
      model_ok && Option.fold ~none:true ~some:(agrees_with_model_effort ~driver expected)
        (effort_report ~driver options)
    in
    let advance phase options =
      match phase with
      | Runtime_acp_connection.Initial_menu (state, previous) ->
        let state = session_after_event ~driver state (Runtime_acp_protocol.Config_options_updated options) in
        Runtime_acp_connection.Initial_menu (state, model_choice ~driver ?previous options)
      | Runtime_acp_connection.Awaiting_prompt -> if accepts options then Runtime_acp_connection.Awaiting_prompt else Runtime_acp_connection.Selection_changed
      | Runtime_acp_connection.Selection_changed -> Runtime_acp_connection.Selection_changed
    in
    let phase = Runtime_acp_connection.Initial_menu (initial_session ~driver info, model_choice ~driver info.Runtime_acp_protocol.config_options) in
    Runtime_acp_connection.with_state_lock t (fun () ->
      Hashtbl.replace t.Runtime_acp_connection.selection_watches info.Runtime_acp_protocol.session_id { Runtime_acp_connection.advance; phase; refuse })
;;

let keeps_named_model ~driver ~model (info : Runtime_acp_protocol.session_info) =
  match model with
  | Runtime_acp_protocol.Keep_cli_default -> false
  | Runtime_acp_protocol.Explicit_model expected ->
    let matches = names_model ~driver ~available_models:info.Runtime_acp_protocol.available_models expected in
    (* session/new can report both currentModelId and a model config
       option. They must agree. After a set_model acknowledgement without
       a report the old menu is retained with its values cleared. *)
    let menu_matches = match model_report ~driver info.Runtime_acp_protocol.config_options with
      | None -> true
      | Some (Some value) -> matches value
      | Some None -> Option.is_none info.Runtime_acp_protocol.reported_model_id
    in
    let effort_matches =
      match model_components ~driver expected, (profile_of_driver driver).effort_channel with
      | Some _, Effort_in_session { config_id } ->
        let agrees = agrees_with_model_effort ~driver expected in
        let current = Option.bind (find_effort_option info.Runtime_acp_protocol.config_options config_id) option_model in
        Option.fold ~none:true ~some:agrees current
        && Option.fold ~none:true ~some:agrees info.Runtime_acp_protocol.reported_effort
      | None, (Effort_at_start | Effort_in_session _) | Some _, Effort_at_start -> true
    in
    Option.fold ~none:false ~some:matches info.Runtime_acp_protocol.current_model_id &&
    Option.fold ~none:true ~some:matches info.Runtime_acp_protocol.reported_model_id &&
    menu_matches && effort_matches
;;

(* Keep the latest option list for the next request, and independently
   track the last actual report of the model. Some drivers follow a model
   notification with only the effort options. An explicitly blank model
   clears the observation. The reply, if present, follows the notifications. *)
let observe_options_during ?required_choice ?(on_model_unavailable = Fun.id) t (info : Runtime_acp_protocol.session_info) f =
  (* An option can disappear between mode selection and the effort reply.
     Preserve its last explicit setting separately from the current menu.
     When checking a named option, only that ID can resolve the choice. *)
  let observed = Atomic.make (None, None) in
  let update options =
    let previous, choice = Atomic.get observed in
    let next = session_after_event ~driver:t.Runtime_acp_connection.driver (Option.value previous ~default:info)
        (Runtime_acp_protocol.Config_options_updated options) in
    let latest = match required_choice with
      | None -> find_model_option ~driver:t.Runtime_acp_connection.driver options
      | Some (id, _) -> find_option options id
    in
    let choice = match latest with
      | Some option -> Some (option.Runtime_acp_protocol.id, option_model option)
      | None -> choice
    in
    Atomic.set observed (Some next, choice)
  in
  let* () =
    with_session_observer t ~session_id:info.Runtime_acp_protocol.session_id
      ~on_event:(function
        | Runtime_acp_protocol.Config_options_updated options -> update options
        | Runtime_acp_protocol.Text_delta _ | Runtime_acp_protocol.Thought_delta _ | Runtime_acp_protocol.Media_output _ | Runtime_acp_protocol.Tool_call_started _
        | Runtime_acp_protocol.Tool_call_updated _ | Runtime_acp_protocol.Usage_updated _ | Runtime_acp_protocol.Mode_updated _ -> ())
      (fun () -> f update)
  in
  let latest, choice = Atomic.get observed in
  match required_choice, choice with
  | Some (_, expected), Some (_, actual) when actual <> Some expected ->
    on_model_unavailable ();
    Error (Runtime_acp_error.Protocol_error
      { stage = "session/set_config_option"
      ; detail = "the session did not keep the requested model option" })
  | Some _, Some _ | Some _, None | None, _ -> Ok (latest, choice)
;;

let apply_session_options
      ?(require_model = false)
      ?on_model_unavailable
      ?opening_choice
      t
      (info : Runtime_acp_protocol.session_info)
      ~mode
      ~(model : Runtime_acp_protocol.model_selection option)
      ~(effort : (string * Llm_provider.Reasoning_effort.t) option)
  =
  let guarded = require_model && Option.is_some on_model_unavailable in
  let on_model_unavailable = Option.value on_model_unavailable ~default:Fun.id in
  let initial_choice = model_choice ~driver:t.Runtime_acp_connection.driver ?previous:opening_choice info.Runtime_acp_protocol.config_options in
  let* info, active_choice =
    match Option.map String.trim mode with
    | None | Some "" -> Ok (info, initial_choice)
    | Some desired when info.Runtime_acp_protocol.current_mode_id = Some desired -> Ok (info, initial_choice)
    | Some desired when info.Runtime_acp_protocol.available_modes = [] || List.mem desired info.Runtime_acp_protocol.available_modes ->
      let* updated, choice =
        observe_options_during t info (fun _ ->
          set_mode t ~session_id:info.Runtime_acp_protocol.session_id ~mode_id:desired) in
      let info = Option.value updated ~default:info in
      let active = match choice with Some _ -> choice | None -> initial_choice in
      Ok ({ info with Runtime_acp_protocol.current_mode_id = Some desired }, active)
    | Some desired ->
      Error
        (Runtime_acp_error.Protocol_error
           { stage = "session/set_mode"
           ; detail = Printf.sprintf
               "requested ACP mode %S is not advertised by %s (available: [%s])"
               desired (driver_to_string t.Runtime_acp_connection.driver) (String.concat ", " info.Runtime_acp_protocol.available_modes)
           })
  in
  let send_option ~config_id ~value update =
    (* A refresh after the acknowledgement supersedes the reply, including
       when both arrived in the same read from stdout. *)
    let on_result json = Option.iter update (Runtime_acp_protocol.config_snapshot json) in
    let* _ = send_config_option ~on_result t ~session_id:info.Runtime_acp_protocol.session_id ~config_id ~value in
    Ok ()
  in
  let require_choice id value =
    if require_model then Some (id, value) else None in
  let select_model ?option_id id send =
    (* The requested protocol ID may include effort while the host reports
       a shorter alias. Only a new snapshot can attest to the new identity. *)
    let selected =
      { info with Runtime_acp_protocol.current_model_id = Some id; reported_model_id = None; reported_effort = None }
    in
    let required_choice = Option.bind option_id (fun key -> require_choice key id) in
    let* update, _ = observe_options_during ?required_choice ~on_model_unavailable t selected send in
    let next = match update, option_id with
      | None, _ -> { selected with Runtime_acp_protocol.config_options = option_menu info.Runtime_acp_protocol.config_options }
      | Some state, Some _ -> state
      | Some state, None ->
        (* Only a protocol ID can differ from the accompanying option.
           An explicit clear still withdraws the selection. *)
        { state with Runtime_acp_protocol.current_model_id = Option.map (fun _ -> id) state.Runtime_acp_protocol.current_model_id }
    in
    Ok (next, required_choice)
  in
  let* selected, required_choice =
    let unchanged = Ok (info, None) in
    let unavailable requested =
      if require_model then (
        on_model_unavailable ();
        Error
          (Runtime_acp_error.Protocol_error
             { stage = "session/set_model"
             ; detail = Printf.sprintf "cannot select requested ACP model %S for %s"
                 requested (driver_to_string t.Runtime_acp_connection.driver) }))
      else unchanged
    in
    match model with
    | None | Some Runtime_acp_protocol.Keep_cli_default -> unchanged
    | Some (Runtime_acp_protocol.Explicit_model m) when info.Runtime_acp_protocol.current_model_id = Some m ->
      (match active_choice with
       | Some (id, Some value) when String.equal m value -> Ok (info, require_choice id m)
       (* A mode switch may send only effort settings. The model entry
          from session/new still describes the active choice. *)
       | Some (_, value) when guarded &&
           not (Option.fold ~none:false
             ~some:(names_model ~driver:t.Runtime_acp_connection.driver ~available_models:info.Runtime_acp_protocol.available_models m) value) ->
         unavailable m
       | Some _ | None -> unchanged)
    | Some (Runtime_acp_protocol.Explicit_model m) when List.mem m info.Runtime_acp_protocol.available_models ->
      select_model m (fun _ -> set_model t ~session_id:info.Runtime_acp_protocol.session_id ~model_id:m)
    | Some (Runtime_acp_protocol.Explicit_model m as requested) ->
      (match active_choice with
       | Some (id, Some value) when String.equal m value ->
         Ok ({ info with Runtime_acp_protocol.current_model_id = Some m }, require_choice id m)
       | None | Some _ ->
         (* A retired option can describe the current selection, but only
            a live menu can authorize a different selection. *)
         match find_model_option ~driver:t.Runtime_acp_connection.driver info.Runtime_acp_protocol.config_options with
         | Some option ->
           (match resolve_model_option_value ~driver:t.Runtime_acp_connection.driver ~requested ~option with
            | Some value ->
              select_model ~option_id:option.Runtime_acp_protocol.id value (send_option ~config_id:option.Runtime_acp_protocol.id ~value)
            | None -> unavailable m)
         | None ->
           if info.Runtime_acp_protocol.available_models <> [] && not require_model then
             Log.Runtime_agent.warn
               "skipping unsupported ACP model %S for %s (availableModels: [%s])"
               m (driver_to_string t.Runtime_acp_connection.driver) (String.concat ", " info.Runtime_acp_protocol.available_models);
           unavailable m)
  in
  let* session =
    match effort with
    | None -> Ok selected
    | Some (config_id, requested) ->
      let options = selected.Runtime_acp_protocol.config_options in
      let option = find_effort_option options config_id in
      (match option with
       | None -> Ok selected
       | Some option ->
         (match resolve_effort_option_value ~driver:t.Runtime_acp_connection.driver ~requested ~option with
          | None -> Ok selected
          | Some value when guarded && (match model with
              | Some (Runtime_acp_protocol.Explicit_model expected) ->
                not (agrees_with_model_effort ~driver:t.Runtime_acp_connection.driver expected value)
              | Some Runtime_acp_protocol.Keep_cli_default | None -> false) ->
            (* A host may acknowledge the selection without reporting its
               value. Do not ask it to lower a pinned effort in the first place. *)
            on_model_unavailable ();
            Error (Runtime_acp_error.Protocol_error { stage = "session/set_config_option"
                                  ; detail = "the offered effort differs from the named model" })
          | Some value ->
            let* update, _ =
              observe_options_during ?required_choice ~on_model_unavailable t
                { selected with Runtime_acp_protocol.reported_effort = None }
                (send_option ~config_id:option.Runtime_acp_protocol.id ~value)
            in
            match update with
            | Some state -> Ok state
            | None ->
              let config_options = List.map (fun (item : Runtime_acp_protocol.config_option) ->
                  if String.equal item.Runtime_acp_protocol.id option.Runtime_acp_protocol.id then { item with Runtime_acp_protocol.current_value = value }
                  else item) options in
              Ok { selected with config_options; Runtime_acp_protocol.reported_effort = None }))
  in
  Runtime_acp_connection.with_state_lock t (fun () -> t.Runtime_acp_connection.cached_config_options <- session.Runtime_acp_protocol.config_options);
  Ok session
;;

(* What a session call has to set for [effort], with the id of the option it
   goes to. A host that took its effort at its start runs every session at that
   one: the same effort leaves nothing to set, and another is refused here,
   before the call sends its request. *)
let session_effort t effort =
  match (profile_of_driver t.Runtime_acp_connection.driver).effort_channel, effort with
  | (Effort_in_session _ | Effort_at_start), None -> Ok None
  | Effort_in_session { config_id }, Some requested -> Ok (Some (config_id, requested))
  | Effort_at_start, Some requested ->
    let module Effort = Llm_provider.Reasoning_effort in
    if Option.equal Effort.equal t.Runtime_acp_connection.start_effort (Some requested)
    then Ok None
    else
      Error
        (Runtime_acp_error.Invalid_config
           (Printf.sprintf
              "%s takes reasoning effort only when its process starts; this one started %s and cannot run a session at %s"
              (driver_to_string t.Runtime_acp_connection.driver)
              (match t.Runtime_acp_connection.start_effort with
               | Some started -> "at " ^ Effort.to_string started
               | None -> "without a declared effort")
              (Effort.to_string requested)))
;;

let reconfigure_session t info ?mode ?model ?effort () =
  let* effort = session_effort t effort in
  apply_session_options t info ~mode ~model ~effort
;;

let mcp_servers_param_for_driver driver mcp_server =
  let profile = profile_of_driver driver in
  match profile.mcp_wiring, mcp_server with
  | Session_new_http_mcp, Some srv -> `List [ mcp_server_to_acp_json srv ]
  | Session_new_http_mcp, None -> `List []
  | Gemini_dir_mcp_config, _ -> `List []
;;

let extra_dir_fields_for_client t additional_directories =
  match additional_directories with
  | _ :: _ as dirs when t.Runtime_acp_connection.capabilities.Runtime_acp_protocol.additional_directories || t.Runtime_acp_connection.driver = Runtime_acp_protocol.Mistral_vibe ->
    let existing = List.filter (fun d -> String.trim d <> "" && Sys.file_exists d) dirs in
    if existing = []
    then []
    else [ "additionalDirectories", `List (List.map (fun d -> `String d) existing) ]
  | _ -> []
;;

let new_session
      t
      ~cwd
      ?system_prompt_append
      ?before_send
      ?mcp_server
      ?(additional_directories = [])
      ?mode
      ?model
      ?(require_model = false)
      ?on_model_unavailable
      ?effort
      ()
  =
  let* effort = session_effort t effort in
  Runtime_acp_connection.register_stderr_secrets t mcp_server;
  let profile = profile_of_driver t.Runtime_acp_connection.driver in
  let meta_fields =
    match profile.system_prompt_channel, system_prompt_append with
    | Meta_antigravity_append, Some sp when String.trim sp <> "" ->
      [ ( "_meta"
        , `Assoc
            [ ( "antigravity"
              , `Assoc [ "systemPrompt", `Assoc [ "append", `String sp ] ] )
            ] )
      ]
    | Meta_antigravity_append, (Some _ | None)
    | Framed_in_first_prompt, (Some _ | None) -> []
  in
  let extra_dir_fields = extra_dir_fields_for_client t additional_directories in
  let params =
    `Assoc
      ([ "cwd", `String cwd
       ; "mcpServers", mcp_servers_param_for_driver t.Runtime_acp_connection.driver mcp_server
       ]
       @ extra_dir_fields
       @ meta_fields)
  in
  let on_result = match require_model, model, on_model_unavailable with
    | true, Some (Runtime_acp_protocol.Explicit_model expected), Some refuse ->
      Some (watch_until_prompt t ~expected ~refuse)
    | false, _, _ | true, (None | Some Runtime_acp_protocol.Keep_cli_default), _
    | true, Some (Runtime_acp_protocol.Explicit_model _), None -> None
  in
  let* info =
    Runtime_acp_connection.rpc_call_decoded
      ?before_send
      ?on_result
      t
      ~method_name:"session/new"
      ~params
        ~decoder:{ Runtime_acp_protocol.decode = Runtime_acp_session_update.parse_session_info }
  in
  let opened, opening_choice = Runtime_acp_connection.with_state_lock t (fun () ->
    match Hashtbl.find_opt t.Runtime_acp_connection.selection_watches info.Runtime_acp_protocol.session_id with
    | Some ({ Runtime_acp_connection.phase = Runtime_acp_connection.Initial_menu (state, choice); _ } as watch) ->
      watch.Runtime_acp_connection.phase <- Runtime_acp_connection.Awaiting_prompt;
      state, choice
    | None | Some { Runtime_acp_connection.phase = Runtime_acp_connection.Awaiting_prompt | Runtime_acp_connection.Selection_changed; _ } ->
      initial_session ~driver:t.Runtime_acp_connection.driver info, None) in
  let merged = session_catalog t opened in
  match apply_session_options ~require_model ?on_model_unavailable ?opening_choice
          t merged ~mode ~model ~effort with
  | Ok _ as ok -> ok
  | Error _ as error ->
    Runtime_acp_connection.with_state_lock t (fun () -> Hashtbl.remove t.Runtime_acp_connection.selection_watches info.Runtime_acp_protocol.session_id);
    error
;;

(* What a Muse session holds after a model request, as the provider counted
   it: that request's input plus its output, the number the other drivers send
   as [usage_update.used]. *)
let muse_held_tokens (request : Runtime_muse_session_log.counts) =
  request.Runtime_muse_session_log.input_tokens
  + request.Runtime_muse_session_log.output_tokens
;;

let attach_existing_session
      t
      ~method_name
      ~session_id
      ~cwd
      ?mcp_server
      ?(additional_directories = [])
      ?mode
      ?model
      ?effort
      ()
  =
  let* effort = session_effort t effort in
  Runtime_acp_connection.register_stderr_secrets t mcp_server;
  let extra_dir_fields = extra_dir_fields_for_client t additional_directories in
  let params =
    `Assoc
      ([ "sessionId", `String session_id
       ; "cwd", `String cwd
       ; "mcpServers", mcp_servers_param_for_driver t.Runtime_acp_connection.driver mcp_server
       ]
       @ extra_dir_fields)
  in
  let replayed_mode = Atomic.make None in
  let replayed_config = Atomic.make (None, None) in
  let replayed_used = Atomic.make None in
  let replayed_size = Atomic.make None in
  let on_replay_event = function
    | Runtime_acp_protocol.Mode_updated m -> Atomic.set replayed_mode (Some m)
    | Runtime_acp_protocol.Config_options_updated options ->
      let _, previous = Atomic.get replayed_config in
      let model = Option.value (model_report ~driver:t.Runtime_acp_connection.driver options) ~default:previous in
      Atomic.set replayed_config (Some options, model)
    | Runtime_acp_protocol.Usage_updated { used; size; _ } ->
      (match used with Some _ as u -> Atomic.set replayed_used u | None -> ());
      (match size with Some _ as s -> Atomic.set replayed_size s | None -> ())
    | Runtime_acp_protocol.Text_delta _
    | Runtime_acp_protocol.Thought_delta _
    | Runtime_acp_protocol.Media_output _
    | Runtime_acp_protocol.Tool_call_started _
    | Runtime_acp_protocol.Tool_call_updated _ -> ()
  in
  let decoder =
    { Runtime_acp_protocol.decode =
        (fun json ->
           let id = Option.value (Runtime_acp_protocol.json_string_opt "sessionId" json) ~default:session_id in
           Ok (json, Runtime_acp_session_update.session_fields ~session_id:id json))
    }
  in
  let* reattached, raw_info =
    with_session_observer t ~session_id ~on_event:on_replay_event (fun () ->
      Runtime_acp_connection.rpc_call_decoded t ~method_name ~params ~decoder)
  in
  let replayed_options, replayed_model = Atomic.get replayed_config in
  (* The reply may supersede a replayed model without sending a menu.
     Its own options, if present, still describe the same selection. *)
  let replayed_options = match raw_info.Runtime_acp_protocol.current_model_id with
    | None -> replayed_options
    | Some _ -> Option.map option_menu replayed_options in
  let with_replay =
    { raw_info with
      Runtime_acp_protocol.current_mode_id =
        (match raw_info.Runtime_acp_protocol.current_mode_id with
         | Some _ as m -> m
         | None -> Atomic.get replayed_mode)
    ; replayed_context_used =
        (match t.Runtime_acp_connection.usage_journal with
         | Runtime_acp_connection.No_usage_journal -> Atomic.get replayed_used
         (* Muse replays its estimate: what the session holds is its newest
            request's count, at the end of its journal. *)
         | Runtime_acp_connection.Muse_usage_journal root ->
           (match
              Result.bind root (fun root ->
                Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                  Runtime_muse_session_log.last_request
                    ~between_reads:Eio_guard.fair_yield root ~session_id))
            with
            | Ok newest -> Option.map muse_held_tokens newest
            | Error err ->
              Log.Runtime_agent.warn
                "Muse session %s: no count of what it holds, its journal is unreadable: %s"
                session_id
                (Runtime_muse_session_log.error_to_string err);
              None))
    ; replayed_context_size = Atomic.get replayed_size
    }
  in
  let selected = initial_session ~driver:t.Runtime_acp_connection.driver ?replayed_model with_replay in
  let merged = session_catalog t ~reattached ?replayed_options selected in
  apply_session_options t merged ~mode ~model ~effort
;;

let load_session
      t
      ~session_id
      ~cwd
      ?mcp_server
      ?(additional_directories = [])
      ?mode
      ?model
      ?effort
      ()
  =
  attach_existing_session
    t
    ~method_name:"session/load"
    ~session_id
    ~cwd
    ?mcp_server
    ~additional_directories
    ?mode
    ?model
    ?effort
    ()
;;

let resume_session
      t
      ~session_id
      ~cwd
      ?mcp_server
      ?(additional_directories = [])
      ?mode
      ?model
      ?effort
      ()
  =
  attach_existing_session
    t
    ~method_name:"session/resume"
    ~session_id
    ~cwd
    ?mcp_server
    ~additional_directories
    ?mode
    ?model
    ?effort
    ()
;;
