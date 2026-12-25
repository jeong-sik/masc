(** Explicit, tool-free conversations through the configured Agent Core runtime.
    This is a sampling harness, not a provider adapter or a correctness judge. *)
module T = Agent_core.Types

type scenario = { system_prompt : string; prompts : string list }

let parse_scenario = function
  | `Assoc fields ->
      let rec strings = function
        | [] -> Ok []
        | `String s :: rest -> Result.map (fun tail -> s :: tail) (strings rest)
        | _ -> Error "prompts must be an array of strings"
      in
      (match List.assoc_opt "system_prompt" fields, List.assoc_opt "prompts" fields with
       | Some (`String system_prompt), Some (`List (_ :: _ as prompts)) ->
           Result.map (fun prompts -> { system_prompt; prompts }) (strings prompts)
       | _ -> Error "scenario requires system_prompt:string and nonempty prompts:string[]")
  | _ -> Error "scenario must be a JSON object"

let nullable encode = function None -> `Null | Some x -> encode x

let sample ~emit ~sw ~net ~scenario ~run_id ~sample_index ~runtime_id ~catalogue_revision =
  let report status fields =
    emit (`Assoc (("run_id", `String run_id) :: ("sample_index", `Int sample_index) :: ("runtime_id", `String runtime_id)
          :: ("status", `String status) :: fields))
  in
  let execution_fields capture =
    let observation_id, attempts = Runtime_agent.execution_progress capture in
    [ "observation_id", `String observation_id;
      "transport_attempt_count", `Int attempts;
      "native_http", nullable Runtime_observation.http_counts_to_json (Runtime_agent.sample_http_counts capture) ] in
  let failure ?turn ?capture kind detail =
    report "failed"
      ([ "failure_kind", `String kind; "detail", `String detail ]
       @ Option.fold ~none:[] ~some:execution_fields capture
       @ (match turn with None -> [] | Some index -> [ "turn", `Int index ]));
    false
  in
  match Runtime.get_runtime_by_id runtime_id with
  | None -> failure "runtime_unavailable" "Runtime is absent from the initialized configuration"
  | Some runtime ->
      match runtime.execution with
      | Runtime_execution.Claude_code _
      | Runtime_execution.Codex_app_server _
      | Runtime_execution.Acp _ ->
          report "not_supported"
            [ "reason", `String "This sampler requires Agent Core execution; CLI transports have separate session semantics" ];
          false
      | Runtime_execution.Agent_core _ ->
          match Runtime_agent_core_runner.resolve_runtime_providers_for_turn ~runtime_id () with
          | Error detail -> failure "runtime_resolution" detail
          | Ok [ provider_cfg ] ->
              (* A sampler run with no tools and no checkpoint. *)
              let media_store = Agent_core.History.Memory_store.create () in
              let config =
                { (Runtime_agent.default_config
                     ~media_store
                     ~name:"runtime-token-sample"
                     ~provider_cfg ~system_prompt:scenario.system_prompt ~tools:[]) with
                  runtime_id = Some runtime_id;
                  (* Match production keeper turns (keeper_agent_run.ml turns
                     cache_system_prompt on), so usage rows are measured on the
                     same request shape instead of overstating cost. *)
                  cache_system_prompt = true }
              in
              let rec turns index history = function
                | [] -> report "completed" [ "turns", `Int (index - 1) ]; true
                | _ :: _ when Runtime.catalogue_revision () <> catalogue_revision ->
                    failure ~turn:index "runtime_changed" "The published runtime changed before this turn was sent."
                | prompt :: rest ->
                    let failure = failure ~turn:index in
                    let capture = Runtime_agent.execution_capture
                        ~sample_turn:{ run_id; sample_index; turn = index } config in
                    let observation_id, _ = Runtime_agent.execution_progress capture in
                    report "started" [ "turn", `Int index; "prompt", `String prompt;
                                       "observation_id", `String observation_id ];
                    match Runtime_agent.run ~sw ~net ~execution_capture:capture
                            ~config:{ config with initial_messages = history } prompt with
                    | Error err ->
                        failure ~capture "agent_core" (Agent_core.Error.to_string (Runtime_agent.run_failure_error err))
                    | Ok result ->
                        let response = result.response in
                        report "response"
                          ([ "turn", `Int index
                          ; "response_id", `String response.id
                          ; "model", `String response.model
                          ; "stop_reason", `String (T.stop_reason_to_string response.stop_reason)
                          ; "usage", nullable T.api_usage_to_yojson response.usage
                          ; "telemetry", nullable T.inference_telemetry_to_yojson response.telemetry
                          ; "output", `String (T.text_of_response response)
                          ] @ execution_fields capture);
                        (match result.stop_reason, response.stop_reason with
                         | Runtime_agent.Completed _, (T.EndTurn | T.StopSequence) ->
                             (match T.assistant_message_of_response response with
                              | Error _ ->
                                  failure "history_provenance_missing"
                                    "Cannot replay reasoning without provider provenance"
                              | Ok assistant ->
                                  (match Agent_core.History.of_wire_message media_store assistant with
                                   | Error error ->
                                       failure "history_media"
                                         (Agent_core.Error.to_string (Agent_core.Error.Media error))
                                   | Ok assistant ->
                                       turns (index + 1) (history @ [ T.user_msg prompt; assistant ]) rest))
                         | (Runtime_agent.Completed _, (T.StopToolUse | (T.MaxTokens | (T.Refusal | (T.ContentFilter | (T.RepetitionTruncation | (T.PauseTurn | (T.Compaction | (T.ContextWindowExceeded | (T.UnmatchedToolCalls | T.Unknown _))))))))))
                         | ((Runtime_agent_context.Yielded_to_durable_stimulus _ | Runtime_agent_context.Rolled_over _ | Runtime_agent_context.InputRequired _), _) -> failure "incomplete_turn"
                                  "Execution did not finish a complete assistant turn")
              in
              turns 1 [] scenario.prompts
          | Ok _ -> failure "runtime_resolution" "Expected one provider for an exact runtime ID"


type request =
  { scenario_source : string
  ; scenario : scenario
  ; runtime_ids : string list
  ; source_path : string
  ; source_revision : Runtime_config_projection.config_source_revision
  }

let make_request ~source_path ~source_revision ~scenario_source ~runtime_ids =
  if List.is_empty runtime_ids || List.exists (fun id -> String.trim id = "") runtime_ids then
    Error "At least one runtime id is required and each must be nonblank."
  else
    try Result.map (fun scenario -> { scenario_source; scenario; runtime_ids; source_path; source_revision })
        (parse_scenario (Yojson.Safe.from_string scenario_source))
    with Yojson.Json_error message -> Error message

let canonical_path path =
  match Unix.realpath path with
  | real -> Ok real
  | exception Unix.Unix_error (code, _, _) -> Error (Unix.error_message code)

let request ~(observation : Runtime_config_projection.config_observation) ~scenario_source ~runtime_ids =
  Result.bind (canonical_path observation.path) (fun source_path ->
    make_request ~source_path ~source_revision:observation.source_revision
      ~scenario_source ~runtime_ids)

type owner = Standalone | Workspace_server of Runtime_sample_receipt.id
type dispatch = { request : request; catalogue_revision : int; owner : owner }

let standalone request = { request; catalogue_revision = Runtime.catalogue_revision (); owner = Standalone }

let check_published_source ~request_id req =
  let ( let* ) = Result.bind in
  let revision = Runtime.catalogue_revision () in
  match (Runtime.dashboard_runtime_resolved_snapshot ()).rs_config_path, Runtime.source_config () with
  | Some path, Some published ->
    let* actual_path = canonical_path path in
    if not (String.equal actual_path req.source_path) then
      Error "The workspace server loaded a different runtime.toml path."
    else
      let* observed = Runtime_config_file.load_config_observation ~runtime_config_path:path () in
      if not (Runtime_config_projection.equal_config_source_revision observed.source_revision req.source_revision) then
        Error "The selected runtime.toml changed before the workspace server accepted the sample."
      else
        (match Runtime_toml.parse_string observed.source_text with
         | Ok current when Runtime_schema.equal_config published current && Runtime.catalogue_revision () = revision ->
           Ok { request = req; catalogue_revision = revision; owner = Workspace_server request_id }
         | Ok _ | Error _ -> Error "The workspace server has not published the selected runtime.toml.")
  | None, _ | Some _, None -> Error "The workspace server has no published runtime.toml."

let path = "/api/v1/runtime/token-sample"
let receipt_path = path ^ "/receipt"
let receipt_url id = receipt_path ^ "?request_id=" ^ Runtime_sample_receipt.id_to_string id

let input_fields req =
  ["scenario_source", `String req.scenario_source;
   "runtime_ids", `List (List.map (fun id -> `String id) req.runtime_ids);
   "source_path", `String req.source_path;
   "source_revision",
     `String (Runtime_config_projection.config_source_revision_to_string req.source_revision)]

let input_digest req = Agent_core_sha256.digest_string (Yojson.Safe.to_string (`Assoc (input_fields req)))

let to_json ~request_id req =
  `Assoc (("request_id", `String (Runtime_sample_receipt.id_to_string request_id)) :: input_fields req)

let of_json json =
  let module Json = Run_registry_core.Json in
  let open Result.Syntax in
  let* fields =
    Json_decode_fields.object_fields
      ~context:"token sample request"
      ~required:["runtime_ids"; "scenario_source"; "source_path"; "source_revision"]
      ~optional:["request_id"]
      json
  in
  let* raw_id = Json.optional_string_field "request_id" fields in
  let* id = match raw_id with
    | None -> Ok (Runtime_sample_receipt.fresh_id ())
    | Some raw -> Runtime_sample_receipt.id_of_string raw in
  let* scenario_source = Json.string_field "scenario_source" fields in
  let* source_path = Json.string_field "source_path" fields in
  let* source_revision = Json.string_field "source_revision" fields in
  let* source_revision =
    Runtime_config_projection.config_source_revision_of_hex source_revision
    |> Result.map_error (fun error -> "source_revision: " ^ Agent_core_sha256.hex_error_to_string error) in
  let* ids = Json.optional_string_list_field "runtime_ids" fields in
  let* request = make_request ~source_path ~source_revision ~scenario_source ~runtime_ids:(Option.value ~default:[] ids) in
  Ok (id, request)

let run ~sw ~net ~emit { request; catalogue_revision; owner } =
  let { scenario_source; scenario; runtime_ids; source_revision; source_path = _ } = request in
  let identity = Build_identity.current () in
  let run_id, admission_owner, started_at = match owner with
    | Standalone -> identity.runtime_instance_id, "standalone", identity.started_at
    | Workspace_server id -> Runtime_sample_receipt.id_to_string id, "workspace_server", Types_core.now_iso ()
  in
  emit (`Assoc
    [ "kind", `String "manifest"
    ; "run_id", `String run_id
    ; "binary_commit", nullable (fun s -> `String s) identity.binary_commit
    ; "executable_sha256", nullable (fun s -> `String s) identity.executable_sha256
    ; "provenance_source", `String identity.provenance_source
    ; "source_fingerprint", nullable (fun s -> `String s) identity.source_fingerprint
    ; "started_at", `String started_at
    ; "scenario_source_sha256", `String Agent_core_sha256.(to_hex (digest_string scenario_source))
    ; "schema_version", `Int 1
    ; ( "config_revision"
      , `String (Runtime_config_projection.config_source_revision_to_string source_revision) )
    ; "catalogue_revision", `Int catalogue_revision
    ; "admission_owner", `String admission_owner
    ; "runtime_instance_id", `String identity.runtime_instance_id
    ; "startup_degradation", Runtime.startup_report_to_yojson ()
    ; "runtime_ids", `List (List.map (fun id -> `String id) runtime_ids)
    ; "system_prompt", `String scenario.system_prompt
    ; "prompts", `List (List.map (fun prompt -> `String prompt) scenario.prompts)
    ; "usage_scope", `String "Agent Core normalized terminal response; not a ledger of HTTP retries"
    ]);
  List.mapi (fun index runtime_id -> sample ~emit ~sw ~net ~scenario ~run_id
       ~sample_index:(index + 1) ~runtime_id ~catalogue_revision) runtime_ids |> List.for_all Fun.id
