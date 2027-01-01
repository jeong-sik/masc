(** HTTP routes that let a person play the shared DOS machine.

    [POST /api/v1/dos/press], [/type], [/step] and [/pass] take the body of
    the tool of the same name, check it against that tool's schema, and run
    the tool under the identity [with_tool_actor_auth] resolved for the
    request. The ledger, the controller and the board therefore see the same
    call a Keeper's tool makes, under the name the credential carries. A field
    of the wrong type is a 400 naming the field and nothing runs. The answer is
    [{ok, message, data}]: 200 when the tool succeeded, 400 on a tool error
    (another player holds the controller, no machine is loaded, an unknown
    key).

    Each call resolves an attached shared DOS worker. Host credential policy
    and worker serialization cover controller admission and execution. A missing
    worker is unavailable; no process-local emulator is used as a fallback. *)

open Server_auth
module Http = Http_server_eio

type route =
  | Press
  | Type
  | Step
  | Pass

let all_routes = [ Press; Type; Step; Pass ]

let path = function
  | Press -> "/api/v1/dos/press"
  | Type -> "/api/v1/dos/type"
  | Step -> "/api/v1/dos/step"
  | Pass -> "/api/v1/dos/pass"

let tool_name route =
  let module C = Machine_controller_contract in
  C.dos_tool_name
    (match route with
     | Press -> C.Dos_press
     | Type -> C.Dos_type
     | Step -> C.Dos_step
     | Pass -> C.Dos_pass)

let schema = function
  | Press -> Tool_schemas_misc.dos_press_schema
  | Type -> Tool_schemas_misc.dos_type_schema
  | Step -> Tool_schemas_misc.dos_step_schema
  | Pass -> Tool_schemas_misc.dos_pass_schema

let moves = List.map (fun route -> path route, schema route) all_routes

(* A fault can follow a game step. Only the host or the worker that
   refused the call knows whether that step ran. *)
let failure disposition ~message data =
  `Assoc [ "ok", `Bool false; "message", `String message; "data", data
         ; "effect_disposition", `String (Tool_result.failure_effect_disposition_to_string disposition) ]

let refused_before_dispatch ~message data = failure Tool_result.Proven_pre_effect ~message data

(* A person's input to the shared machine leaves one line. Typed text is
   recorded by its length only. *)
let input_summary args =
  match args with
  | `Assoc fields ->
      String.concat " "
        (List.filter_map (fun (key, value) ->
           match key, value with
           | "text", `String text -> Some (Printf.sprintf "text_bytes=%d" (String.length text))
           | ("keys" | "to" | "steps" | "hold_frames" | "frames" | "sequence"), value -> Some (key ^ "=" ^ Yojson.Safe.to_string value)
           | _ -> None) fields)
  | _ -> ""

let invoke_response ~config ~who ~name ~args =
  let result =
    let call_as_actor () =
      Machine_addon_host.call_shared ~config
        ~principal:(Lane_addon_call_context.Host_actor who) ~name ~arguments:args
    in
    match Server_auth_context.current () with
    | Some { Server_auth_context.caller; _ } ->
      (match Auth_gate.tool_role caller with
       | Masc_domain.Admin | Masc_domain.Player ->
         Machine_addon_host.call_shared_for_account_seat ~config ~who ~name ~arguments:args
       | Masc_domain.Worker -> call_as_actor ())
    | None -> call_as_actor ()
  in
  let ((status, _) as response) = match result with
  | Error (Lane_addon_exports.Unavailable message
          | Lane_addon_exports.Host_refusal (Lane_addon_call_context.Unavailable message)) ->
      `Service_unavailable, refused_before_dispatch ~message `Null
  | Error (Lane_addon_exports.Host_refusal (Lane_addon_call_context.Rejected message | Activity_disabled message | Activity_unobserved message)) ->
      `Bad_request, refused_before_dispatch ~message `Null
  | Error (Lane_addon_exports.Outcome_unknown message) ->
      `Service_unavailable, failure Tool_result.Effect_outcome_unknown
        ~message:(message ^ "; inspect the current machine before retrying") `Null
  | Ok result ->
      let message = Agent_core.Mcp.text_of_tool_result result in
      let data = Option.value ~default:`Null result.Mcp_protocol.Mcp_types.structured_content in
      if result.is_error = Some true then
        let _, disposition = Lane_addon_tool_result.failure result in
        `Bad_request, failure disposition ~message data
      else
        `OK, `Assoc [ "ok", `Bool true; "message", `String message; "data", data ]
  in
  Log.Server.info "machine input: actor=%s tool=%s %s status=%d"
    who name (input_summary args)
    (Httpun.Status.to_code (status :> Httpun.Status.t));
  response

(* Every one of these moves what a watcher shows: press, type and step run the
   machine, and pass changes the holder the capture carries
   ([Lane_addon_sources.activity_of_misc_operation]). A refusal from the tool
   wakes watchers too: [Guest_fault] comes back after the machine ran up to the
   fault. A wake with nothing new costs a watcher one "unchanged" read; a
   missed one leaves it showing an old frame. A body the schema refused never
   reached the machine and wakes nothing. *)
let machine_changed ~config =
  Eio.Cancel.protect (fun () ->
    Lane_addon_instance.notify_activity ~config
      ~activity:(Lane_addon_sources.Machine_changed Machine_lane.Dos))

let run_response ~config ~who ~route ~body =
  let name = tool_name route in
  let rejected message = `Bad_request, refused_before_dispatch ~message `Null in
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error message -> rejected ("body is not JSON: " ^ message)
  | args ->
    (match Tool_input_validation.validate_args ~schema:(schema route).Masc_domain.input_schema ~name ~args () with
     | Error refusal -> rejected (Tool_result.message refusal)
     | Ok args ->
       let status, json = invoke_response ~config ~who ~name ~args in
       machine_changed ~config;
       status, json)

(* The worker checks the expected program while holding its machine lock. *)
let press_into ~config ~who ~saves_name ~keys =
  let status, json = invoke_response ~config ~who ~name:(tool_name Press)
    ~args:(`Assoc ["keys", `List (List.map (fun key -> `String key) keys);
      "expected_program", `String saves_name]) in
  machine_changed ~config;
  status, json

let add_route router route =
  Server_route.post (Server_route.Tool_actor { tool_name = (tool_name route) }) (path route)
    (fun state who request reqd ->
          let config = Mcp_server.workspace_config state in
          Http.Request.read_body_async reqd (fun body ->
            let status, json = run_response ~config ~who ~route ~body in
            respond_json_value_with_cors ~status request reqd json))
    router

let add_routes router = List.fold_left add_route router all_routes
