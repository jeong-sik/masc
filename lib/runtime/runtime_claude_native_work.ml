(* Native observations have the same parent scope as their SDK envelope.
   Retain closed/ambiguous identities for this invocation so replay cannot
   reopen an ended call or attach a heartbeat to a reused provider id. *)
type native_call_owner =
  { observation : Runtime_native_tools.observation
  ; scope : Runtime_claude_frame.assistant_scope
  ; envelope_uuid : string
  ; ordinal : int
  }

type native_call_state =
  | Native_open of native_call_owner
  | Native_closed of native_call_owner
  | Native_ambiguous

type heartbeat =
  { uuid : string
  ; progress_id : string
  ; parent_id : string
  ; tool_name : string
  ; elapsed_seconds : int
  }

type agent_retry_frame =
  { retry_uuid : string
  ; progress_id : string
  ; parent_id : string
  ; subagent_type : string
  ; note : Runtime_native_tools.retry_note option
  }

type observed_progress =
  | Heartbeat_frame of heartbeat
  | Agent_retry_frame of agent_retry_frame

type retry_binding =
  { progress_id : string; agent : Runtime_native_tools.retry_agent; mutable pending : bool }

type native_call_registry =
  { calls : (string, native_call_state) Hashtbl.t
  ; progress_uuids : (string, observed_progress) Hashtbl.t
  ; retry_bindings : (string, retry_binding) Hashtbl.t
  ; native_posture : Runtime_native_tools.posture
  }

type native_start =
  | Native_start_new
  | Native_start_active_replay
  | Native_start_closed_replay
  | Native_start_conflict

let same_native_owner left right =
  left.scope=right.scope && left.envelope_uuid=right.envelope_uuid
  && left.ordinal=right.ordinal && left.observation=right.observation
;;

let same_heartbeat left right =
  left.uuid=right.uuid && left.progress_id=right.progress_id
  && left.parent_id=right.parent_id && left.tool_name=right.tool_name
  && left.elapsed_seconds=right.elapsed_seconds
;;

let observe_native_start registry ~scope ~uuid ~ordinal observation =
  match Runtime_native_tools.call_id observation with
  | None -> Native_start_new
  | Some id ->
    let owner = {observation; scope; envelope_uuid=uuid; ordinal} in
    match Hashtbl.find_opt registry.calls id with
    | None -> Hashtbl.add registry.calls id (Native_open owner); Native_start_new
    | Some (Native_open previous) when same_native_owner previous owner -> Native_start_active_replay
    | Some (Native_closed previous) when same_native_owner previous owner -> Native_start_closed_replay
    | Some (Native_open _ | Native_closed _ | Native_ambiguous) ->
        Hashtbl.replace registry.calls id Native_ambiguous;
        Native_start_conflict
;;

let finish_native_call registry ~scope id =
  match Hashtbl.find_opt registry.calls id with
  | Some (Native_open owner) when scope=Some owner.scope ->
      Hashtbl.replace registry.calls id (Native_closed owner);
      Some owner.observation
  | Some (Native_open _) when scope=None ->
      (* An unattributed result cannot certify which call ended, and the
         remaining open row no longer has authority to receive heartbeats. *)
      Hashtbl.replace registry.calls id Native_ambiguous;
      None
  | Some (Native_open _ | Native_closed _ | Native_ambiguous) | None -> None
;;

type heartbeat_ignored =
  | Not_heartbeat
  | Malformed_heartbeat
  | Other_session
  | Replayed_heartbeat
  | Conflicting_heartbeat
  | No_active_root_call

type heartbeat_projection =
  | Heartbeat_observed of Runtime_native_tools.action_identity * int
  | Heartbeat_ignored of heartbeat_ignored

let parse_native_heartbeat ~expected_session_id fields =
  let open Result.Syntax in
  let malformed = Error Malformed_heartbeat in
  let unique key = match List.filter (fun (name,_) -> name=key) fields with
    | [_,value] -> Ok value
    | [] | _::_ -> malformed in
  let string key =
    let* value = unique key in
    match value with `String value when String.trim value <> "" -> Ok value
    | _ -> malformed in
  match List.assoc_opt "heartbeat" fields with
  | None -> Error Not_heartbeat
  | Some _ ->
    let* heartbeat = unique "heartbeat" in
    let* () = match heartbeat with
      | `Bool true -> Ok () | `Bool false -> Error Not_heartbeat | _ -> malformed in
    let* session = string "session_id" in
    let* () = if session=expected_session_id then Ok () else Error Other_session in
    let* uuid = string "uuid" in
    let* progress_id = string "tool_use_id" in
    let* parent_id = string "parent_tool_use_id" in
    let* tool_name = string "tool_name" in
    let* elapsed = unique "elapsed_time_seconds" in
    let* elapsed_seconds = match Shared_types.Json_safe_integer.of_json elapsed with
      | Ok seconds when seconds >= 0 -> Ok seconds | Ok _ | Error _ -> malformed in
    Ok {uuid; progress_id; parent_id; tool_name; elapsed_seconds}
;;

let project_native_heartbeat registry ~expected_session_id fields =
  match parse_native_heartbeat ~expected_session_id fields with
  | Error reason -> Heartbeat_ignored reason
  | Ok heartbeat ->
    match Hashtbl.find_opt registry.progress_uuids heartbeat.uuid with
    | Some (Heartbeat_frame previous) when same_heartbeat previous heartbeat -> Heartbeat_ignored Replayed_heartbeat
    | Some (Heartbeat_frame _ | Agent_retry_frame _) ->
      Heartbeat_ignored Conflicting_heartbeat
    | None ->
      Hashtbl.add registry.progress_uuids heartbeat.uuid (Heartbeat_frame heartbeat);
      match Hashtbl.find_opt registry.calls heartbeat.parent_id with
      | Some (Native_open {scope=Runtime_claude_frame.Root_response;
          observation={origin=Runtime_native_tools.Built_in; tool_name=Some name; _}; _})
        when name=heartbeat.tool_name ->
          Heartbeat_observed (Runtime_native_tools.Call_id heartbeat.parent_id, heartbeat.elapsed_seconds)
      | Some
          ( Native_open
              { observation = { identity = Some _ | None
                              ; tool_name = Some _ | None
                              ; origin = Runtime_native_tools.Built_in | Runtime_native_tools.Mcp_wrapper }
              ; scope = Runtime_claude_frame.Root_response | Runtime_claude_frame.Child_response _
              ; envelope_uuid = _; ordinal = _ }
          | Native_closed
              { observation = { identity = Some _ | None
                              ; tool_name = Some _ | None
                              ; origin = Runtime_native_tools.Built_in | Runtime_native_tools.Mcp_wrapper }
              ; scope = Runtime_claude_frame.Root_response | Runtime_claude_frame.Child_response _
              ; envelope_uuid = _; ordinal = _ }
          | Native_ambiguous )
      | None ->
          Heartbeat_ignored No_active_root_call
;;

type retry_projection =
  | Retry_observed of Runtime_native_tools.action_identity * Runtime_native_tools.retry_observation
  | Retry_ignored

let parse_agent_retry ~expected_session_id fields =
  let open Option.Syntax in
  let unique key = match List.filter (fun (name,_) -> name=key) fields with
    | [_,value] -> Some value | [] | _::_ -> None in
  let string key = let* value = unique key in
    match value with `String value when String.trim value <> "" -> Some value | _ -> None in
  let* name = string "tool_name" in
  let* session = string "session_id" in
  if name <> "Agent" || session <> expected_session_id || List.mem_assoc "heartbeat" fields
     || not (List.for_all (fun (key,_) -> List.mem key Runtime_claude_frame.agent_retry_fields) fields) then None
  else
    let* elapsed = unique "elapsed_time_seconds" in
    let* () = match Shared_types.Json_safe_integer.of_json elapsed with Ok 0 -> Some () | Ok _ | Error _ -> None in
    let* retry_uuid = string "uuid" in
    let* progress_id = string "tool_use_id" in
    let* parent_id = string "parent_tool_use_id" in
    let* subagent_type = string "subagent_type" in
    let* note = match List.filter (fun (key,_) -> key="subagent_retry") fields with
      | [] -> Some None
      | [_,`Assoc note_fields] ->
          (match Runtime_native_tools.progress_of_json
            (`Assoc (("kind",`String "retry_reported")::("subagent_type",`String subagent_type)::note_fields)) with
           | Ok (Runtime_native_tools.Retry_observed (Retry_reported note)) -> Some (Some note)
           | Ok (Runtime_native_tools.Output_observed _) | Error _
           | Ok (Runtime_native_tools.Message_reported _)
           | Ok (Runtime_native_tools.Heartbeat_reported _)
           | Ok (Runtime_native_tools.Retry_observed (Runtime_native_tools.Retry_cleared _)) -> None)
      | [_] | _::_ -> None in
    Some {retry_uuid;progress_id;parent_id;subagent_type;note}
;;

let project_agent_retry registry ~expected_session_id fields =
  match parse_agent_retry ~expected_session_id fields with
  | None -> Retry_ignored
  | Some frame ->
      (* Like heartbeat, valid but unowned UUIDs stay observed so later call
         starts cannot adopt their replay. Malformed/foreign frames claim none. *)
      if Hashtbl.mem registry.progress_uuids frame.retry_uuid then Retry_ignored
      else begin
        Hashtbl.add registry.progress_uuids frame.retry_uuid (Agent_retry_frame frame);
        match registry.native_posture, Hashtbl.find_opt registry.calls frame.parent_id with
        | Runtime_native_tools.Native_full, Some (Native_open
            {scope=Runtime_claude_frame.Root_response;observation={origin=Built_in;tool_name=Some "Agent";_};_}) ->
            let binding = Hashtbl.find_opt registry.retry_bindings frame.parent_id in
            let matches (binding : retry_binding) = binding.progress_id=frame.progress_id
              && binding.agent.subagent_type=frame.subagent_type in
            let report observation = Retry_observed (Runtime_native_tools.Call_id frame.parent_id, observation) in
            (match frame.note, binding with
             | Some note, None ->
                 Hashtbl.add registry.retry_bindings frame.parent_id
                   {progress_id=frame.progress_id;agent=note.agent;pending=true};
                 report (Runtime_native_tools.Retry_reported note)
             | Some note, Some binding when binding.agent=note.agent ->
                 Hashtbl.replace registry.retry_bindings frame.parent_id
                   {progress_id=frame.progress_id;agent=note.agent;pending=true};
                 report (Runtime_native_tools.Retry_reported note)
             | None, Some binding when matches binding && binding.pending ->
                 binding.pending <- false; report (Runtime_native_tools.Retry_cleared binding.agent)
             | Some _, Some _ | None, (Some _ | None) -> Retry_ignored)
        | (Native_full | Native_read | Native_none),
          ( Some
              ( Native_open
                  { observation = { identity = Some _ | None
                                  ; tool_name = Some _ | None
                                  ; origin = Runtime_native_tools.Built_in | Runtime_native_tools.Mcp_wrapper }
                  ; scope = Runtime_claude_frame.Root_response | Runtime_claude_frame.Child_response _
                  ; envelope_uuid = _; ordinal = _ }
              | Native_closed
                  { observation = { identity = Some _ | None
                                  ; tool_name = Some _ | None
                                  ; origin = Runtime_native_tools.Built_in | Runtime_native_tools.Mcp_wrapper }
                  ; scope = Runtime_claude_frame.Root_response | Runtime_claude_frame.Child_response _
                  ; envelope_uuid = _; ordinal = _ }
              | Native_ambiguous )
          | None ) -> Retry_ignored
      end
;;
