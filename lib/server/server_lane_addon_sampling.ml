module S = Mcp_protocol.Sampling
module L = Llm_provider.Types
open Result.Syntax

type control = Output_limit | Stop_sequences | Sampling_tools | Temperature
type failure =
  | Runtime_unavailable of string
  | Unsupported_controls of control list
  | Invalid_request of string
  | Invalid_response of string
  | Provider_error of Llm_provider.Http_client.http_error

let control_name = function
  | Output_limit -> "max_tokens"
  | Stop_sequences -> "stop_sequences"
  | Sampling_tools -> "sampling_tools"
  | Temperature -> "temperature"

let provider_error_detail = function
  | Llm_provider.Http_client.HttpError {code;body;retry_after_header=_} ->
      Printf.sprintf "HTTP %d: %s" code (Llm_provider.Http_client.refusal_body_text body)
  | Llm_provider.Http_client.NetworkError {message;kind=_}
  | Llm_provider.Http_client.Connect_failed {message;kind=_}
  | Llm_provider.Http_client.TimeoutError {message;phase=_}
  | Llm_provider.Http_client.ProviderTerminal {message;kind=_}
  | Llm_provider.Http_client.ProviderFailure {message;kind=_} -> message
  | Llm_provider.Http_client.AcceptRejected {reason} -> reason

let failure_detail = function
  | Runtime_unavailable detail | Invalid_request detail | Invalid_response detail -> detail
  | Unsupported_controls controls ->
      "Selected runtime cannot enforce sampling controls: "
      ^ String.concat ", " (List.map control_name controls)
  | Provider_error error -> provider_error_detail error

let route_of_binding = function
  | `Assoc fields -> (match List.assoc_opt "model_route" fields with
      | Some (`String route) when String.trim route<>"" -> Ok route
      | Some _ | None -> Error "host sampling requires binding.model_route")
  | _ -> Error "host sampling requires an object binding"

let route_candidates route =
  match Keeper_turn_driver.assignment_walk_order ~now:(Time_compat.now ())
      ~walk:Keeper_turn_driver.Every_mark_demotes ~spill:Runtime.Own_assignment_only route with
  | Ok {order=[];_} -> Error "host model route has no configured candidates"
  | Ok {order;_} -> Ok order
  | Error refusal -> Error (Keeper_turn_driver.assignment_refusal_to_string refusal)

(* Recorded through the observation writer the walks share: an answer clears
   the candidate's older evidence, an undated quota observation and a
   credential refusal. *)
let note_answered ~started_at (runtime : Runtime_instance.t option) = Option.iter (fun (runtime : Runtime_instance.t) ->
  Runtime_candidate_standing.observe ~candidate:(Some runtime.candidate_backpressure)
    ~quota_scope:(Some (Runtime_instance.quota_scope_of_runtime runtime))
    (Runtime_candidate_standing.Answered { started_at = Some started_at })) runtime

let note_provider_failure ~started_at ~provider runtime error =
  let module Route = Keeper_runtime_failure_route in
  let cause =
    Agent_core.Provider_failure_attribution.core_error_of_http_error ~provider error
  in
  match Route.route_of_error ~boundary:Route.Agent_core_execution cause with
  | Route.Retry_after_observed {retry_class=Rate_limited;retry_after} ->
      Option.iter (fun (runtime : Runtime_instance.t) -> Runtime_candidate_backpressure.note_rate_limit
        ~candidate:runtime.candidate_backpressure ~retry_after) runtime
  | Retry_after_observed {retry_class=Hard_quota source;retry_after} ->
      Option.iter (fun runtime ->
        let scope=Runtime_instance.quota_scope_of_runtime runtime in
        match Route.usable_retry_after retry_after with
        | Some seconds -> Runtime_quota_window.note_exhausted ~scope ~source ~resets_at:(Time_compat.now () +. seconds)
        | None -> Runtime_quota_window.note_observed_exhausted ~scope ~source) runtime
  | Retry_after_observed {retry_class=Empty_completion _;_} -> note_answered ~started_at runtime
  | Retry_after_observed {retry_class=(Server_error | Network_transient | Connection_not_opened
                                       | Provider_timeout | Local_admission_timeout
                                       | Provider_capacity);_}
  | Rotate_now _ | Exhausted_visible_alive _ | Wait_for_stated_release _ ->
      (* Like the shared one-shot walk, this call has no recurring Keeper
         recorder to retry a failed-attempt mark. Quota and rate-limit evidence
         still belong to the shared runtime cells; every answer clears them. *)
      ()

let unsupported_common (params : S.create_message_params) =
  let stops = match params.stop_sequences with None | Some [] -> [] | Some (_ :: _) -> [Stop_sequences] in
  let tools = match params.tools,params.tool_choice with
    | (None | Some []), (None | Some S.None_) -> []
    | (None | Some [] | Some (_ :: _)), (None | Some S.None_ | Some S.Auto | Some (S.Tool _)) -> [Sampling_tools] in
  stops @ tools

let native_messages (params : S.create_message_params) =
  List.map (fun (message : S.sampling_message) ->
    let role = match message.role with S.User -> L.User | S.Assistant -> L.Assistant in
    let content = match message.content with
      | S.Text {text;type_=_} -> L.Text text
      | S.Image {data;mime_type;type_=_} ->
          L.Image {media_type=mime_type;source=L.Base64 data} in
    { origin = Llm_provider.Types.Conversation; L.role=role;content=[content];name=None;tool_call_id=None;metadata=[]}) params.messages

let sampling_stop_reason = function
  | L.EndTurn -> Some "endTurn"
  | L.MaxTokens -> Some "maxTokens"
  | L.StopSequence -> Some "stopSequence"
  | L.StopToolUse | L.Refusal | L.ContentFilter | L.RepetitionTruncation
  | L.PauseTurn | L.Compaction | L.ContextWindowExceeded | L.UnmatchedToolCalls
  | L.Unknown _ -> None

let response_content (response : L.api_response) =
  let text = L.visible_text_of_response response in
  if String.trim text <> "" then Ok (S.Text {type_="text";text})
  else
    let content = List.filter (function
      | L.Text text -> String.trim text <> ""
      | L.Thinking _ | L.ReasoningDetails _ | L.RedactedThinking _ -> false
      | L.Image _ | L.Audio _ | L.Document _ | L.ToolUse _ | L.ToolReference _ | L.ToolResult _ -> true)
      response.content in
    match content with
    | [L.Image {media_type;source=L.Base64 data}] ->
        (match Base64.decode data with
         | Ok bytes when bytes <> "" -> Ok (S.Image {type_="image";data;mime_type=media_type})
         | Ok _ | Error _ -> Error (Invalid_response "MCP sampling image must contain valid nonempty base64"))
    | [L.Image {source=(L.Url _ | L.File_id _);_}] -> Error (Invalid_response "MCP sampling requires a base64 image response")
    | (L.Text _)::_ | (L.Thinking _)::_ | (L.ReasoningDetails _)::_ | (L.RedactedThinking _)::_
    | (L.ToolUse _)::_ | (L.ToolResult _)::_ | (L.ToolReference _)::_ | (L.Image {source=(L.Base64 _ | L.Url _ | L.File_id _);_})::_ | (L.Document _)::_ | (L.Audio _)::_ -> Error (Invalid_response "MCP sampling cannot carry multiple or unsupported content blocks")
    | [] -> Error (Provider_error (Llm_provider.Http_client.empty_completion_error
        ~stop_reason:response.stop_reason))

let native_attempt ~sw ~net ~(runtime : Runtime_instance.t) ~provider (params : S.create_message_params) =
  let controls = unsupported_common params in
  let* () = if controls=[] then Ok () else Error (Unsupported_controls controls) in
  let* () = match params.temperature with
    | Some value when not (Float.is_finite value) -> Error (Invalid_request "sampling temperature must be finite")
    | Some _ | None -> Ok () in
  let* () = Runtime_instance.validate_dispatch_credential ~provider_config:provider runtime
    |> Result.map_error (fun error -> Runtime_unavailable
      (Runtime_instance.dispatch_credential_error_to_string error)) in
  let provider =
    Runtime_thinking_seed.apply (Runtime_thinking_seed.of_model runtime.model) provider in
  let has_image = List.exists (fun (message : S.sampling_message) ->
    match message.content with S.Image _ -> true | S.Text _ -> false) params.messages in
  let capabilities = Llm_provider.Input_budget.capabilities_of_config provider in
  let* () = if has_image && not capabilities.supports_image_input then
      Error (Runtime_unavailable "candidate cannot carry the requested image input")
    else Ok () in
  let config = {provider with Llm_provider.Provider_config.max_tokens=Some params.max_tokens;
    model_capabilities_override=Some capabilities;
    temperature=(match runtime.model.temperature, params.temperature with
      | Some value, _ | None, Some value -> Some value
      | None, None -> provider.temperature);
    system_prompt=(match params.system_prompt with Some prompt -> Some prompt | None -> provider.system_prompt)} in
  let* clock = Eio_context.get_clock () |> Result.map_error (fun detail -> Runtime_unavailable detail) in
  let* response = (Llm_provider.Complete.complete ~sw ~net ~clock ~config
    ~messages:(native_messages params) ~model_identity:Llm_provider.Complete.Reported_model ()).Llm_provider.Completion_outcome.result
    |> Result.map_error (fun error -> Provider_error error) in
  let* content = response_content response in
  let* () = if String.trim response.model = "" then
      Error (Invalid_response "host response has no model identity") else Ok () in
  Ok {S.role=S.Assistant;content;
    model=response.model;stop_reason=sampling_stop_reason response.stop_reason;
    _meta=Some (`Assoc ["masc.lane_provider",`Assoc ["stop_reason",
      `String (L.stop_reason_to_string response.stop_reason)]])}

let attempt ~sw ~net ~runtime_id ~runtime params =
  match runtime with
  | None -> Error (Runtime_unavailable ("configured candidate is unavailable: " ^ runtime_id))
  | Some runtime -> match runtime.Runtime_instance.execution with
      | Runtime_execution.Agent_core sealed ->
        (* The sample sends the key the operator declared
           (plan D4). *)
        (match Runtime_account_access.authorize_api sealed with
         | Error refusal ->
           Error (Runtime_unavailable (Runtime_account_access.refusal_to_string refusal))
         | Ok provider -> native_attempt ~sw ~net ~runtime ~provider params)
      | Runtime_execution.Codex_app_server _ | Runtime_execution.Claude_code _
      | Runtime_execution.Acp _ ->
          let temperature = match params.S.temperature with None -> [] | Some _ -> [Temperature] in
          Error (Unsupported_controls (Output_limit :: (unsupported_common params @ temperature)))

let invoke ~sw ~net ~store ~route ~request params =
  let* candidates = route_candidates route in
  let rec walk failures = function
    | [] -> Error (Yojson.Safe.to_string (`Assoc ["route",`String route;
        "attempts",`List (List.rev failures)]))
    | runtime_id :: rest ->
        let runtime = Runtime.get_runtime_by_id runtime_id in
        let started_at = Runtime_candidate_backpressure.mark_attempt_started () in
        match attempt ~sw ~net ~runtime_id ~runtime params with
        | Error failure ->
            (match failure with
             | Provider_error error ->
               let provider =
                 Option.fold
                   ~none:runtime_id
                   ~some:(fun (rt : Runtime_instance.t) ->
                     Runtime_schema.catalog_provider_id rt.provider)
                   runtime
               in
               note_provider_failure ~started_at ~provider runtime error
             | Invalid_response _ -> note_answered ~started_at runtime
             | Runtime_unavailable _ | Unsupported_controls _ | Invalid_request _ -> ());
            let stop = match failure with
              | Provider_error (Llm_provider.Http_client.ProviderFailure
                  {kind=Empty_completion {stop_reason};message=_}) ->
                  ["provider_stop_reason", `String (L.stop_reason_to_string stop_reason)]
              | Runtime_unavailable _ | Unsupported_controls _ | Invalid_request _
              | Invalid_response _ | Provider_error (Llm_provider.Http_client.HttpError _)
              | Provider_error (Llm_provider.Http_client.NetworkError _ | Llm_provider.Http_client.Connect_failed _)
              | Provider_error (Llm_provider.Http_client.TimeoutError _)
              | Provider_error (Llm_provider.Http_client.AcceptRejected _)
              | Provider_error (Llm_provider.Http_client.ProviderTerminal _)
              | Provider_error (Llm_provider.Http_client.ProviderFailure
                  {kind=(Llm_provider.Http_client.Capacity_exhausted _
                        | Llm_provider.Http_client.Hard_quota _
                        | Llm_provider.Http_client.Capability_mismatch _
                        | Llm_provider.Http_client.Cli_policy_invalid _
                        | Llm_provider.Http_client.Cli_startup_failed _
                        | Llm_provider.Http_client.Provider_parse_error _
                        | Llm_provider.Http_client.Provider_wire_error _
                        | Llm_provider.Http_client.Provider_reported_error _
                        | Llm_provider.Http_client.Provider_interrupted
                        | Llm_provider.Http_client.Response_body_too_large _
                        | Llm_provider.Http_client.Context_overflow _
                        | Llm_provider.Http_client.Unknown_provider_failure _);_}) -> [] in
            let diagnostic = Systhread_host.run ~label:__FUNCTION__ (fun () ->
              Lane_addon_store.write_blob store (Yojson.Safe.to_string (`Assoc (
                ["kind",`String "model_attempt_failure";"runtime_id",`String runtime_id;
                 "request",Lane_addon_types.evidence_to_json request;
                 "error",`String (failure_detail failure)] @ stop)))) in
            let retained = match diagnostic with
              | Ok reference -> ["error_evidence",Lane_addon_types.evidence_to_json reference]
              | Error detail -> ["diagnostic_retention_error",`String detail] in
            walk (`Assoc (["runtime_id",`String runtime_id] @ retained @ stop) :: failures) rest
        | Ok answer ->
            note_answered ~started_at runtime;
            let metadata = match answer.S._meta with
              | Some (`Assoc fields) -> fields
              | Some _ | None -> [] in
            Ok {answer with S._meta=Some (`Assoc (("masc.lane_host",`Assoc [
              "route",`String route;"runtime_id",`String runtime_id;
              "failed_attempts",`List (List.rev failures)])
              :: List.remove_assoc "masc.lane_host" metadata))} in
  walk [] candidates

let create_handler ~config ~net ~sw ~store ~instance_id ~package ~binding =
  let owned_store = Lane_addon_store.directory ~masc_dir:(Workspace.masc_dir config) in
  let* () = if String.equal (Lane_addon_store.root store) owned_store then Ok ()
    else Error "sampling worker store does not belong to the registered workspace" in
  let* route = route_of_binding binding in
  let* _candidates = route_candidates route in
  Lane_addon_sampling.create ~store ~package ~instance_id ~route
    ~invoke:(invoke ~sw ~net ~store) ()

let register ~config ~net =
  Lane_addon_runtime.register_sampling_factory
    (create_handler ~config ~net)

module For_testing = struct
  let attempt_captured ~sw ~net runtime params =
    attempt ~sw ~net ~runtime_id:runtime.Runtime_instance.id ~runtime:(Some runtime) params
    |> Result.map_error failure_detail
  let response_content response = response_content response |> Result.map_error failure_detail
end
