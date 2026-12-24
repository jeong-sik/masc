(** [POST /api/v1/msx/press]: a person's keys for the shared MSX machine.

    The body is that of the [masc_msx_press] tool, checked against its schema:
    a field of the wrong type is a 400 naming the field, never a silent default.
    The keys go to the attached worker under the identity
    [with_tool_actor_auth] resolved for the request, so they land in the shared
    ledger next to a Keeper's, under the name the credential carries. The worker
    publishes the machine, which is what wakes its watchers. *)

open Server_auth
module Http = Http_server_eio

(* A tap from a screen is shorter than the tool's own default. *)
let press_default_hold_frames = 5
let press_default_step_frames = 15

let tool_name = Msx_tool.name Msx_tool.Press

(* The worker says why it refused in the metadata of its result. *)
let failure_status (result : Mcp_protocol.Mcp_types.tool_result) =
  let field name =
    match result._meta with
    | Some (`Assoc fields) -> List.assoc_opt name fields
    | Some _ | None -> None
  in
  match
    field "io.github.jeong-sik/masc.machine.errorCode",
    field "io.github.jeong-sik/masc.machine.failure"
  with
  | Some (`String ("activity_disabled" | "activity_unobserved")), _ -> `Conflict
  | _, Some (`String "rejected") -> `Bad_request
  | _, _ -> `Internal_server_error

let unanswered : Lane_addon_exports.tool_call_error -> _ = function
  | Unavailable message | Host_refusal (Unavailable message) -> `Service_unavailable, message
  | Host_refusal (Rejected message) -> `Bad_request, message
  | Host_refusal (Activity_disabled message | Activity_unobserved message) ->
    `Conflict, message
  | Outcome_unknown message ->
    `Service_unavailable, message ^ "; inspect the current machine before retrying"

let press ~config ~who arguments =
  match
    Machine_addon_host.call_shared ~config
      ~principal:(Lane_addon_call_context.Host_actor who) ~name:tool_name ~arguments
  with
  | Ok result ->
    ( (if result.is_error = Some true then failure_status result else `OK)
    , Agent_core.Mcp.text_of_tool_result result )
  | Error error -> unanswered error

let press_response ~config ~who ~body =
  let status, message =
    match Yojson.Safe.from_string body with
    | exception Yojson.Json_error message -> `Bad_request, "body is not JSON: " ^ message
    | `Assoc fields ->
      let default name frames fields =
        if List.mem_assoc name fields then fields else (name, `Int frames) :: fields
      in
      let args =
        `Assoc
          (fields
           |> default "frames" press_default_step_frames
           |> default "hold_frames" press_default_hold_frames)
      in
      let schema = Tool_schemas_misc.msx_schema Msx_tool.Press in
      (match
         Tool_input_validation.validate_args ~schema:schema.Masc_domain.input_schema
           ~name:tool_name ~args ()
       with
       | Error refusal -> `Bad_request, Tool_result.message refusal
       | Ok arguments ->
         let ((status, _) as answer) = press ~config ~who arguments in
         Log.Server.info "machine input: actor=%s tool=%s keys=%s status=%d" who tool_name
           (Option.fold ~none:"null" ~some:Yojson.Safe.to_string (List.assoc_opt "keys" fields))
           (Httpun.Status.to_code (status :> Httpun.Status.t));
         answer)
    | _ -> `Bad_request, "body must be a JSON object"
  in
  status, `Assoc [ "ok", `Bool (status = `OK); "message", `String message ]

let add_routes router =
  Server_route.post (Server_route.Tool_actor { tool_name }) "/api/v1/msx/press"
    (fun state who request reqd ->
      Http.Request.read_body_async reqd (fun body ->
        let status, json =
          press_response ~config:(Mcp_server.workspace_config state) ~who ~body
        in
        respond_json_value_with_cors ~status:(status :> Httpun.Status.t) request reqd json))
    router
