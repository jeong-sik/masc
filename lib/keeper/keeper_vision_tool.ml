module Va = Multimodal.Vision_analyze
module Store = Multimodal.Vision_artifact_store

type complete_fn = Keeper_provider_subcall.complete_fn

(* Delegated vision runtimes can include /v1 "none" thinking-control
   lanes — reasoning-capable models with no wire field to disable thinking.
   Requesting enable_thinking=false there is fail-closed by the agent_core
   guard (Disable_not_encodable), which broke all image analysis (2026-08).
   So a model's own row says nothing of thinking here (enable_thinking=None —
   the guard admits it), and preserve_thinking = Some false keeps the reply
   clean; on /v1 the model's reasoning lands in a separate response field and
   never enters the JSON content. The budget must cover the answer PLUS any
   reasoning the model spends first, since that phase can no longer be
   suppressed; structured response inspection still flags a MaxTokens cut. The value
   is the [Env_config_keeper.KeeperVision.max_output_tokens] knob — one /v1 pool
   shared by reasoning and answer, defaulting generous so reasoning cannot
   truncate the reply the way the former 4096 did (2026-08-27 MiniMax M3).

   A step that turns thinking on or off is sent as it says: the loader takes one
   only where the request can carry it. *)
let vision_default_max_tokens () = Env_config_keeper.KeeperVision.max_output_tokens ()

let max_image_bytes () = Env_config_keeper.KeeperVision.max_image_bytes ()

let provider_for_vision ~stated_thinking (provider_cfg : Llm_provider.Provider_config.t) =
  { provider_cfg with
    max_tokens =
      (match provider_cfg.max_tokens with
       | Some _ as configured -> configured
       | None -> Some (vision_default_max_tokens ()))
  ; tool_choice = None
  ; disable_parallel_tool_use = true
  ; enable_thinking = stated_thinking
  ; preserve_thinking = Some false
  }
  |> Keeper_structured_output_schema.without_response_format

type guidance = { request_header : string; output_instruction : string }

let load_guidance () =
  let open Result.Syntax in
  let render key = Prompt_registry.render_prompt_template key [] |> Result.map String.trim in
  let* request_header = render Prompt_names.keeper_vision_request_header in
  let+ output_instruction = render Prompt_names.keeper_vision_output in
  {request_header; output_instruction}

let prompt_of_request ~guidance (req : Va.request) =
  guidance.request_header ^ "\n" ^ req.Va.query ^ "\n\n" ^ guidance.output_instruction

(* A vision sub-call is a provider request, not history: the image rides
   inline. *)
let message_of_request ~prompt (req : Va.request) : Llm_provider.Types.message =
  Llm_provider.Types.make_message
    ~role:Llm_provider.Types.User
    [ Llm_provider.Types.text_block prompt
    ; Llm_provider.Types.image_block
        ~media_type:req.Va.image_media_type
        ~source:(Llm_provider.Types.Base64 (Base64.encode_string req.Va.image_bytes))
    ]

type vision_backend =
  | Api of Runtime_account_access.api_sealed
  | Official_client

let vision_runtime_candidates ~now =
  (* Derive vision-reader candidates from [Runtime_agent.vision_reader_candidates]:
     optional [runtime.media].vision_reader override first, then auto-discovered
     healthy [Native_vision_input] runtimes, none of an account nothing can call.
     A runtime whose provider stated a time not to call it before is held, not
     walked. *)
  Runtime_agent.vision_reader_candidates ()
  |> List.filter_map (fun (rt : Runtime_instance.t) ->
       let caps = Runtime_agent.input_capabilities_of_runtime rt in
       if not (Runtime_agent.caps_admit_required_modalities caps [ "image" ])
       then None
       else match rt.Runtime_instance.execution with
       | Runtime_execution.Agent_core sealed -> Some (rt.id, rt, Api sealed)
       | Runtime_execution.Codex_app_server _
       | Runtime_execution.Claude_code _
       | Runtime_execution.Acp _ -> Some (rt.id, rt, Official_client))
  |> Runtime_candidate_standing.order_exact ~now
       ~quota_scope_of:(fun (_, (rt : Runtime_instance.t), _) ->
         Some (Runtime_instance.quota_scope_of_runtime rt))
       ~candidate_backpressure_of:(fun (_, (rt : Runtime_instance.t), _) ->
         Some rt.candidate_backpressure)

(* The first time any held runtime may be called again. *)
let earliest_hold held =
  List.fold_left (fun earliest (_, until) ->
    Some (Option.fold ~none:until ~some:(Float.min until) earliest)) None held

let held_detail until =
  "image runtimes not called: their provider asked to wait until "
  ^ Runtime_candidate_standing.provider_hold_until_text until

(* No other model is called in place of the one chosen for the seat. *)
let nobody_reads_images () =
  let (_ : Runtime_instance.t list), media = Runtime.runtimes_and_media () in
  let not_callable = Runtime_agent.vision_readers_not_callable () in
  match media.Runtime_schema.vision_reader, not_callable with
  | None, [] ->
    (match Runtime_agent.accounts_left_out () with
     | [] -> "no image-capable runtime configured"
     | _ :: _ as left_out ->
       "no image-capable runtime configured; nothing can call these accounts: "
       ^ Runtime_agent.not_callable_text left_out)
  | None, _ :: _ ->
    "no account that reads images can be called: " ^ Runtime_agent.not_callable_text not_callable
  | Some runtime_id, _ ->
    Printf.sprintf
      "%s is chosen to read images and cannot%s; choose another model for [runtime.media], or none \
       to let MASC find one"
      runtime_id
      (match List.assoc_opt runtime_id not_callable with
       | Some why -> ": " ^ why
       | None -> "")

let vision_runtime_ids ~now : string list =
  List.map (fun (runtime_id, _, _) -> runtime_id)
    (vision_runtime_candidates ~now).Runtime_candidate_standing.walk

let first_vision_runtime_id ~now : (string, string) result =
  let { Runtime_candidate_standing.walk; held } = vision_runtime_candidates ~now in
  match walk with
  | (runtime_id, _, _) :: _ -> Ok runtime_id
  | [] ->
    Error (match earliest_hold held with
      | Some until -> held_detail until
      | None -> nobody_reads_images ())

(* Per-keeper content-addressed storage. Workspace callers keep publication,
   read and promotion on the same explicit config-root resolution. *)
let vision_keepers_dir ?base_path () =
  match base_path with
  | None -> Config_dir_resolver.keepers_dir ()
  | Some base_path -> Config_dir_resolver.keepers_dir_for_base_path ~base_path

let vision_store_suffix = ".vision"

let vision_store_dir ?base_path ~keeper_name () =
  Filename.concat (vision_keepers_dir ?base_path ()) (keeper_name ^ vision_store_suffix)

let frames_dir ?base_path ~keeper_name () =
  Store.frames_dir ~dir:(vision_store_dir ?base_path ~keeper_name ())

let run_artifact_job ~label f =
  match Domain_pool_ref.get () with
  | None -> Eio_guard.run_in_systhread ~label f
  | Some _ ->
      Eio_guard.check_if_ready ();
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ f

let base_path_of_vision_store_dir dir =
  (* Walk up from [<base>/.masc/config/keepers/<keeper>.vision] or
     [<base>/.masc/keepers/<keeper>.vision] to find the [.masc] parent.
     When a test passes an isolated temp dir without [.masc], return [None]
     so legacy [Vision_artifact_store] reads still work seamlessly. *)
  let rec find_masc_parent depth cur =
    if depth <= 0 then None
    else
      let parent = Filename.dirname cur in
      if String.equal parent cur then None
      else if String.equal (Filename.basename cur) ".masc" then Some parent
      else find_masc_parent (depth - 1) parent
  in
  find_masc_parent 6 dir

let attachment_store_of ?base_path () =
  let bp =
    match base_path with
    | Some bp when String.trim bp <> "" -> bp
    | Some _ | None ->
      (match base_path_of_vision_store_dir (Config_dir_resolver.keepers_dir ()) with
       | Some root -> root
       | None -> Env_config_core.base_path ())
  in
  Attachment_store.create ~base_path:bp

type stored =
  { handle : Store.handle
  ; attachment : Attachment_store.meta
  }

let stored_of_meta (meta : Attachment_store.meta) =
  { handle = Store.of_string meta.sha256; attachment = meta }

let store_frame ?base_path ~keeper_name bytes =
  let store = attachment_store_of ?base_path () in
  run_artifact_job ~label:"vision-attachment-store" (fun () ->
    match
      Attachment_store.put
        ~origin:Attachment_store.Tool_capture
        ~created_by:keeper_name
        ~retention:(Attachment_store.Ephemeral { keeper = keeper_name })
        store
        ~bytes
    with
    | Ok meta -> Ok (stored_of_meta meta)
    | Error err -> Error (Attachment_store.put_error_to_string err))

let store_kept ?base_path ~keeper_name bytes =
  let store = attachment_store_of ?base_path () in
  run_artifact_job ~label:"vision-attachment-store" (fun () ->
    match
      Attachment_store.put
        ~origin:Attachment_store.Tool_capture
        ~created_by:keeper_name
        ~retention:Attachment_store.Durable
        store
        ~bytes
    with
    | Ok meta -> Ok (stored_of_meta meta)
    | Error err -> Error (Attachment_store.put_error_to_string err))

let keeper_name_of_vision_store_dir dir =
  let base = Filename.basename dir in
  if String.ends_with ~suffix:vision_store_suffix base
     && String.length base > String.length vision_store_suffix
  then
    Some
      (String.sub base 0 (String.length base - String.length vision_store_suffix))
  else None

let load_artifact ~dir handle =
  let raw = String.trim (Store.to_string handle) in
  run_artifact_job ~label:"vision-artifact-load" (fun () ->
    match Attachment_store.parse_id_or_sha256 raw with
    | Error _ -> Error (Store.Malformed_handle raw)
    | Ok sha256 ->
      let from_attachment_store =
        match base_path_of_vision_store_dir dir with
        | None -> Ok None
        | Some base_path ->
          let store = Attachment_store.create ~base_path in
          let read_non_video () =
            match Attachment_store.get_meta_by_sha256 store ~sha256 with
            | Ok (Some { kind = Attachment_store.Video; id; _ }) ->
              Error
                (Attachment_store.Read_failed
                   (Printf.sprintf
                      "video attachment %s cannot be analyzed directly as a still image; inspect its poster frame (?poster=1) instead"
                      id))
            | Ok (Some { kind = Attachment_store.Image | Attachment_store.Audio | Attachment_store.Document; _ }) ->
              Attachment_store.get_bytes_by_sha256 store ~sha256
            | Ok None -> Ok None
            | Error err -> Error err
          in
          (match keeper_name_of_vision_store_dir dir with
           | None -> read_non_video ()
           | Some caller ->
             (match Attachment_store.can_keeper_read store ~keeper:caller ~id_or_sha256:sha256 with
              | Ok true -> read_non_video ()
              | Ok false -> Ok None
              | Error err -> Error err))
      in
      (match from_attachment_store with
       | Ok (Some bytes) -> Ok bytes
       | Error (Attachment_store.Integrity_mismatch { id; _ }) ->
         Error (Store.Hash_mismatch id)
       | Error (Attachment_store.Invalid_id id) ->
         Error (Store.Malformed_handle id)
       | Error (Attachment_store.Corrupt_metadata { detail; _ })
       | Error (Attachment_store.Read_failed detail) ->
         Error (Store.Read_failed detail)
       | Ok None ->
         (* Read-only fallback for legacy pre-cutover [<keeper>.vision/] files. *)
         Store.load ~dir (Store.of_string sha256)))

(* The Agent Core media store of a BasePath is this blob store
   ([Tool_blob_media_store.of_base_path]); every image a Keeper history holds
   as [Stored] lives there under the SHA-256 of its raw bytes. *)
let load_history_media ~base_path ~max_bytes sha256 =
  run_artifact_job ~label:"vision-history-media-load" (fun () ->
    Tool_blob_store.fetch_bounded (Tool_blob_store.create ~base_path) ~sha256 ~max_bytes)

let record_vision_analyze_result ~result ~reason =
  Otel_metric_store.inc_counter
    Keeper_metrics.(to_string VisionAnalyze)
    ~labels:[ "result", result; "reason", reason ]
    ()
;;

(* #35456: candidate start/termination rows join the parent tool call.
   The parent's [tool_use_id] (and trace id when known) is carried down
   from the dispatch context; each row names the runtime and its event
   only -- never image bytes, prompt text, or credentials. The start row
   is written when a candidate arm begins, the attempt row when it
   terminates (ok/error/skipped), and the cancelled row when the parent
   kills the in-flight provider call -- so the repro's exact shape
   (start, then a parent cancel minutes later) still leaves the
   joinable pair. Every candidate row is a [Lifecycle_event]: a candidate
   is a step inside one [keeper_analyze_image] call, not a call of its own,
   and it carries its own outcome only for the join. Readers that count
   calls skip it by kind. The parent row is written by the post-tool hook,
   so a walk the parent cancelled, or the eager ingest path that passes no
   [tool_use_id], leaves candidate rows with no parent row to join. *)

(* One owner for the kwargs every vision-candidate row shares; callers vary
   only the input fields, outcome and duration. *)
let log_vision_row ?tool_use_id ?trace_id ~input ~wire_outcome ~duration_ms () =
  Keeper_tool_call_log.log_call
    ~keeper_name:"system"
    ~tool_name:"vision_candidate"
    ~input
    ~output_text:""
    ~record_kind:Keeper_tool_call_log.Lifecycle_event
    ~wire_outcome
    ~duration_ms
    ?tool_use_id
    ?trace_id
    ()

let record_vision_candidate_attempt
      ?tool_use_id
      ?trace_id
      ~runtime_id
      ~result
      ~reason
      ~duration_ms
      ~success
      () =
  Otel_metric_store.inc_counter
    Keeper_metrics.(to_string VisionCandidateAttempts)
    ~labels:[ "runtime_id", runtime_id; "result", result; "reason", reason ]
    ();
  log_vision_row
    ~input:(`Assoc
              [ "runtime_id", `String runtime_id
              ; "result", `String result
              ; "reason", `String reason
              ])
    ~wire_outcome:(if success then Tool_result.Ok else Tool_result.Error)
    ~duration_ms
    ?tool_use_id
    ?trace_id
    ()
;;

(* The start row is written when a candidate arm begins, before any provider
   work, so a parent cancellation that kills the in-flight call still leaves
   the arm's opening event joined to the parent call. *)
let record_vision_candidate_start
      ?tool_use_id
      ?trace_id
      ~runtime_id
      ~attempt_index
      ~candidate_count
      () =
  log_vision_row
    ~input:(`Assoc
              [ "runtime_id", `String runtime_id
              ; "result", `String "started"
              ; "attempt_index", `Int attempt_index
              ; "candidate_count", `Int candidate_count
              ])
    ~wire_outcome:Tool_result.Unknown
    ~duration_ms:0.0
    ?tool_use_id
    ?trace_id
    ()
;;

(* The cancelled row terminates a candidate whose provider call the parent
   killed. Without it the walk's cancellation left no row at all: the start
   row said the candidate began and nothing ever said how it ended.

   Its callers are the [Cancelled] arms, so it always runs in a fiber whose
   context is already cancelled, and the ledger append can suspend (the
   store's [Eio.Mutex] when another writer holds it). A suspension there
   raises [Cancelled] again and the row is lost; the exception that escapes
   is the same [Cancelled], so nothing outside can tell. The write runs in
   its own uncancelled context; the caller re-raises the original
   cancellation afterwards. *)
let record_vision_candidate_cancelled ?tool_use_id ?trace_id ~runtime_id () =
  Eio.Cancel.protect (fun () ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string VisionCandidateAttempts)
      ~labels:
        [ "runtime_id", runtime_id
        ; "result", "cancelled"
        ; "reason", "parent_cancelled"
        ]
      ();
    log_vision_row
      ~input:(`Assoc
                [ "runtime_id", `String runtime_id
                ; "result", `String "cancelled"
                ; "reason", `String "parent_cancelled"
                ])
      ~wire_outcome:Tool_result.Error
      ~duration_ms:0.0
      ?tool_use_id
      ?trace_id
      ())
;;

let err_json ?detail ~failure_class code =
  record_vision_analyze_result ~result:"error" ~reason:code;
  let fields =
    [ "ok", `Bool false
    ; "error", `String code
    ; ( "failure_class"
      , `String (Tool_result.tool_failure_class_to_string failure_class) )
    ]
  in
  let fields =
    match detail with
    | Some d -> fields @ [ "detail", `String d ]
    | None -> fields
  in
  Yojson.Safe.to_string (`Assoc fields)

(* Capacity belongs to the selected binding. A later image runtime may admit
   the same pixels under a different request/context ceiling. HTTP 413 states
   that cause directly; arbitrary HTTP 400/422 prose must not infer it. *)
let candidate_capacity_http_error = function
  | Llm_provider.Http_client.HttpError { code = 413; _ }
  | Llm_provider.Http_client.ProviderFailure
      { kind = Llm_provider.Http_client.Context_overflow _; _ } -> true
  | Llm_provider.Http_client.HttpError _ | Llm_provider.Http_client.NetworkError _ | Llm_provider.Http_client.Connect_failed _
  | Llm_provider.Http_client.TimeoutError _ | Llm_provider.Http_client.AcceptRejected _
  | Llm_provider.Http_client.ProviderTerminal _
  | Llm_provider.Http_client.ProviderFailure
      { kind =
          ( Llm_provider.Http_client.Capacity_exhausted _
          | Llm_provider.Http_client.Hard_quota _
          | Llm_provider.Http_client.Capability_mismatch _
          | Llm_provider.Http_client.Cli_policy_invalid _
          | Llm_provider.Http_client.Cli_startup_failed _
          | Llm_provider.Http_client.Provider_parse_error _
          | Llm_provider.Http_client.Provider_wire_error _
          | Llm_provider.Http_client.Provider_reported_error _
          | Llm_provider.Http_client.Provider_interrupted
          | Llm_provider.Http_client.Response_body_too_large _
          | Llm_provider.Http_client.Empty_completion _
          | Llm_provider.Http_client.Unknown_provider_failure _ )
      ; _
      } -> false

(* Every other 4xx is this binding's verdict on this request: a parameter
   range (glm-4.6v refused max_tokens 40960 on 2026-09-07), a media type, a
   key it does not accept (401), a model its plan does not serve (403/404).
   It says nothing about the next candidate, which has its own key and its
   own wire, so this class ends the candidate, not the walk. Transient codes
   (408/409/429) and capacity (413) are classified before it and keep their
   own handling; it still names the failure class once every candidate has
   answered. *)
let candidate_policy_http_error err =
  match err with
  | Llm_provider.Http_client.HttpError { code; _ } ->
    code >= 400
    && code < 500
    && (not (candidate_capacity_http_error err))
    && not (Runtime_attempt_fsm.should_try_next err)
  (* The request was refused locally, before any call: this candidate's own
     validation (request path, output schema, tool choice, reasoning effort,
     thinking control, admission declaration) or the caller's wiring. Nothing
     reached an endpoint, so advancing costs no call. If the wiring is what is
     wrong, every candidate refuses it and the last refusal is the outcome. *)
  | Llm_provider.Http_client.AcceptRejected _ -> true
  | Llm_provider.Http_client.NetworkError _ | Llm_provider.Http_client.Connect_failed _ | Llm_provider.Http_client.TimeoutError _
  | Llm_provider.Http_client.ProviderTerminal _
  | Llm_provider.Http_client.ProviderFailure _ -> false

let failure_class_of_http_error = function
  | err when candidate_policy_http_error err ->
    Tool_result.Policy_rejection
  | err when candidate_capacity_http_error err -> Tool_result.Runtime_failure
  | err when Runtime_attempt_fsm.should_try_next err -> Tool_result.Dependency_unavailable
  | _ -> Tool_result.Runtime_failure

let string_member key json =
  match Yojson.Safe.Util.member key json with
  | `String s -> Some s
  | _ -> None

let normalize_media_type value =
  String.trim value |> String.lowercase_ascii

(* The downscaler's closed type is the one list of what a vision call may
   carry: a type it cannot read would go to the provider at full size. *)
let supported_image_media_types =
  List.map
    Keeper_vision_downscale.media_type_to_string
    Keeper_vision_downscale.all_media_types

let supported_image_media_type media_type =
  List.mem media_type supported_image_media_types

let supported_image_media_types_csv =
  String.concat ", " supported_image_media_types

let validate_media_type raw =
  let media_type = normalize_media_type raw in
  if String.equal media_type "" then Error "media_type must be non-empty"
  else if supported_image_media_type media_type then Ok media_type
  else
    Error
      (Printf.sprintf
         "unsupported image media_type %S; expected one of %s"
         raw
         supported_image_media_types_csv)

let validate_image_size bytes =
  let size = String.length bytes in
  let max_image_bytes = max_image_bytes () in
  if size <= max_image_bytes then Ok ()
  else
    Error
      (Printf.sprintf
         "image artifact is %d bytes; max allowed is %d bytes"
         size
         max_image_bytes)

let json_member_opt key = function
  | `Assoc fields -> List.assoc_opt key fields
  | _ -> None

(* Magic-byte identification, shared so the TUI composer and this tool agree on
   what counts as an image. Two copies of a byte-prefix table drift the moment
   one side learns a format the other does not. *)
let sniff_image_media_type bytes =
  let starts prefix =
    let lp = String.length prefix in
    String.length bytes >= lp && String.equal (String.sub bytes 0 lp) prefix
  in
  let named media_type = Ok (Keeper_vision_downscale.media_type_to_string media_type) in
  if starts "\x89PNG" then named Keeper_vision_downscale.Png
  else if starts "\xff\xd8\xff" then named Keeper_vision_downscale.Jpeg
  else if starts "GIF8" then named Keeper_vision_downscale.Gif
  else if
    String.length bytes >= 12
    && String.equal (String.sub bytes 0 4) "RIFF"
    && String.equal (String.sub bytes 8 4) "WEBP"
  then named Keeper_vision_downscale.Webp
  else
    Error
      (Printf.sprintf
         "could not identify image media type; expected one of %s"
         supported_image_media_types_csv)
;;

let media_type_for_request ~bytes args =
  match json_member_opt "media_type" args with
  | None -> sniff_image_media_type bytes
  | Some (`String raw) -> validate_media_type raw
  | Some _ -> Error "media_type must be a string"

type vision_reading =
  { text : string
  ; runtime_id : string
  ; requested_model : string
  ; response_model : string
  }

type vision_outcome =
  | Vo_ok of vision_reading
  | Vo_invalid_request of string
  | Vo_no_runtime of string
  | Vo_runtimes_held of { until : float }
  | Vo_timeout
  | Vo_invalid_structured_response of string
  | Vo_provider of
      { failure_class : Tool_result.tool_failure_class
      ; detail : string
      }
  | Vo_official_failure of { runtime_id : string; failure : Fusion_official_client.failure }
  | Vo_empty
  | Vo_truncated

let ok_data ?handle (reading : vision_reading) =
  record_vision_analyze_result ~result:"ok" ~reason:"ok";
  let attachment_fields =
    match handle with
    | None -> []
    | Some h ->
      let sha256 = Store.to_string h in
      let attachment_id = Attachment_store.id_prefix ^ sha256 in
      [ "attachment_id", `String attachment_id
      ; "url", `String (Attachment_store.url_of_id attachment_id)
      ; "artifact", `String sha256
      ]
  in
  `Assoc
    ([ "ok", `Bool true
     ; "text", `String reading.text
     ; "runtime_id", `String reading.runtime_id
     ; "requested_model", `String reading.requested_model
     ; "response_model", `String reading.response_model
     ]
     @ attachment_fields)

let vision_text_of_json = function
  | `Assoc fields ->
    (match List.assoc_opt "text" fields with
     | Some (`String text) -> Ok (String.trim text)
     | Some _ -> Error "vision response field \"text\" must be a string"
     | None -> Error "vision response missing required field \"text\"")
  | _ -> Error "vision response must be a JSON object"
;;

let provider_state_outcome ~failure_class state =
  Vo_provider
    { failure_class
    ; detail = Agent_core.Error.to_string
        (Agent_core.Error.Serialization (StructuredOutputStateError state))
    }
;;

let invalid_vision_text ~raw detail =
  Agent_core.Error.structured_output_parse_error
    ~reason:Agent_core.Error.Schema_rejected ~detail ~raw
;;

let official_vision_text raw =
  match Yojson.Safe.from_string raw with
  | json ->
    vision_text_of_json json
    |> Result.map_error (invalid_vision_text ~raw)
  | exception Yojson.Json_error detail ->
    Error (Agent_core.Error.structured_output_parse_error
      ~reason:Agent_core.Error.Invalid_json ~detail ~raw)
;;

let outcome_of_response_with_failure
    ~invalid_response ~runtime_id ~requested_model
    (response : Agent_core.Types.api_response) =
  match Agent_core.Structured.inspect_response_json response with
  | Awaiting_tool_results ->
    provider_state_outcome ~failure_class:Tool_result.Runtime_failure
      Agent_core.Error.Awaiting_tool_results
  | Refused reason ->
    provider_state_outcome ~failure_class:Tool_result.Policy_rejection
      (Agent_core.Error.Refused_response reason)
  | Truncated Token_limit -> Vo_truncated
  | Truncated (Repetition_limit | Context_limit as reason) ->
    (* Only a token-budget cut uses the existing larger-budget candidate
       path. A repetition guard or context cut has a different cause. *)
    provider_state_outcome ~failure_class:Tool_result.Runtime_failure
      (Agent_core.Error.Truncated_response reason)
  | Interrupted reason ->
    provider_state_outcome ~failure_class:Tool_result.Runtime_failure
      (Agent_core.Error.Interrupted_response reason)
  | Invalid error -> Vo_invalid_structured_response (invalid_response error)
  | Ready json ->
    (match vision_text_of_json json with
     | Error detail ->
       Vo_invalid_structured_response (invalid_response
         (invalid_vision_text ~raw:(Agent_core.Types.visible_text_of_response response) detail))
     | Ok text ->
       (match Va.classify ~truncated:false ~content:text with
        | Ok text ->
          Vo_ok { text; runtime_id; requested_model; response_model = response.model }
        | Error Va.Empty_extraction -> Vo_empty
        | Error Va.Truncated_extraction -> Vo_truncated))
;;

let outcome_of_response ~runtime_id ~requested_model response =
  outcome_of_response_with_failure ~invalid_response:Agent_core.Error.to_string
    ~runtime_id ~requested_model response
;;

let bounded_exponential_backoff ~base ~max_backoff ~attempt_index =
  let rec loop remaining delay =
    if remaining <= 0 || delay >= max_backoff
    then Float.min delay max_backoff
    else if delay >= max_backoff /. 2.0
    then max_backoff
    else loop (remaining - 1) (delay *. 2.0)
  in
  loop attempt_index base
;;

let candidate_backoff_sec ~attempt_index =
  let base = Env_config_keeper.KeeperVision.candidate_backoff_base_sec () in
  let max_backoff = Env_config_keeper.KeeperVision.candidate_backoff_max_sec () in
  if base <= 0.0 || max_backoff <= 0.0
  then 0.0
  else bounded_exponential_backoff ~base ~max_backoff ~attempt_index
;;

let sleep_before_next_candidate ~clock ~attempt_index =
  let delay = candidate_backoff_sec ~attempt_index in
  if delay > 0.0 then Eio.Time.sleep clock delay
;;

type candidate_failure =
  | Candidate_timeout
  | Candidate_provider_error of Llm_provider.Http_client.http_error
  | Candidate_output_limit
  | Candidate_invalid_output of string
  | Candidate_official_failure of { runtime_id : string; failure : Fusion_official_client.failure }
  | Candidate_refused of { runtime_id : string; refusal : Runtime_account_access.refusal }
      (** The candidate would send with the key its operator declared, and
          this process does not share it (plan D4). *)

(* Preserve the client error until the candidate walk has used its typed
   admission and effect observations. An accepted-but-unobserved timeout is
   not evidence that another candidate may safely replace the turn. *)
let official_failure_can_advance : Fusion_official_client.failure -> bool = function
  | Missing_reply | Setup_failure _ -> false
  | Acp_failure
      ( Runtime_acp_client.Spawn_refused _
      | Runtime_acp_client.Invalid_config _
      | Runtime_acp_client.Login_missing
      | Runtime_acp_client.Protocol_error _
      | Runtime_acp_client.Timeout _
      | Runtime_acp_client.Process_exited _
      | Runtime_acp_client.Client_closed
      | Runtime_acp_client.Message_over_client_limit _ ) -> true
  | Acp_failure
      ( Runtime_acp_client.Rpc_error { refusal; _ }
      | Runtime_acp_client.Host_turn_failed { refusal; _ } ) -> Option.is_some refusal
  | Claude_admission_failure (Runtime_claude_code.Invalid_config _)
  | Claude_admission_failure (Runtime_claude_code.Spawn_refused _)
  | Claude_admission_failure (Runtime_claude_code.Protocol_error _)
  | Claude_admission_failure (Runtime_claude_code.Subscription_required _)
  | Claude_admission_failure (Runtime_claude_code.Unsupported_control_request _)
  | Claude_admission_failure (Runtime_claude_code.Turn_transport_interrupted _)
  | Claude_admission_failure (Runtime_claude_code.Context_window_exceeded _)
  | Claude_admission_failure (Runtime_claude_code.Turn_failed _)
  | Claude_admission_failure (Runtime_claude_code.Turn_failed_with_observation _)
  | Claude_admission_failure (Runtime_claude_code.Startup_refused _)
  | Claude_admission_failure (Runtime_claude_code.Stopped_by_host _)
  | Claude_admission_failure (Runtime_claude_code.Quota_blocked _)
  | Claude_admission_failure (Runtime_claude_code.Process_exited _)
  | Claude_admission_failure (Runtime_claude_code.Unhandled_exception _)
  | Claude_admission_failure (Runtime_claude_code.Timeout _) -> true
  | Codex_failure error ->
    (match error with
     | Subscription_required _ | Spawn_refused _ | Invalid_config _
     | Reasoning_effort_admission_failed _
     | Pre_tool_hook_not_in_force _
     | Account_read_failed _
     | Timeout { turn_accepted = (Some false | None); _ }
     (* [None] is unreachable for Codex producers and maps like [Some false].
        A client that died during initialize, account/read or thread/start
        submitted no turn, so it owes the walk nothing and the declared media
        fallback may still be tried. An exit after acceptance is the opposite:
        the turn may have committed effects upstream. *)
     | Process_exited { turn_accepted = false; _ }
     | Context_window_exceeded { tool_effect_attempted = false; _ } -> true
     | Turn_input_write_failed _ | Protocol_error _
     | Rpc_error _ | Unsupported_server_request _
     | Context_window_exceeded _ | Turn_failed _ | Stopped_by_host _
     | Turn_interrupted | Runtime_shutting_down
     | Process_exited { turn_accepted = true; _ }
     | Timeout { turn_accepted = Some true; _ } -> false)
  | Claude_failure error ->
    (match error with
     | Subscription_required _ | Spawn_refused _ | Startup_refused _ | Invalid_config _
     | Quota_blocked { tool_effect_attempted = false; response_emitted = false; _ }
     | Context_window_exceeded { tool_effect_attempted = false; response_emitted = false; _ }
     | Turn_failed_with_observation { tool_effect_attempted = false; response_emitted = false; _ } -> true
     (* Same rule on this wire: before admission the client submitted no turn,
        after it the turn may have committed effects upstream. *)
     | Process_exited { turn_admitted = false; _ } -> true
     | Protocol_error _ | Unsupported_control_request _
     | Turn_transport_interrupted _ | Context_window_exceeded _ | Turn_failed _
     | Turn_failed_with_observation _ | Stopped_by_host _ | Quota_blocked _
     | Process_exited { turn_admitted = true; _ } | Unhandled_exception _ | Timeout _ -> false)
;;

let outcome_of_official_failure ~runtime_id failure =
  Vo_official_failure { runtime_id; failure }
;;

(* A failed transport does not prove that the accepted turn had no effect.
   Only typed pre-submission or explicit no-effect observations grant that
   receipt. The stateless runner supplies no durable recovery session. *)
let official_failure_effect : Fusion_official_client.failure -> Tool_result.failure_effect_disposition = function
  | Setup_failure _ | Claude_admission_failure (Runtime_claude_code.Invalid_config _)
  | Claude_admission_failure (Runtime_claude_code.Spawn_refused _)
  | Claude_admission_failure (Runtime_claude_code.Protocol_error _)
  | Claude_admission_failure (Runtime_claude_code.Subscription_required _)
  | Claude_admission_failure (Runtime_claude_code.Unsupported_control_request _)
  | Claude_admission_failure (Runtime_claude_code.Turn_transport_interrupted _)
  | Claude_admission_failure (Runtime_claude_code.Context_window_exceeded _)
  | Claude_admission_failure (Runtime_claude_code.Turn_failed _)
  | Claude_admission_failure (Runtime_claude_code.Turn_failed_with_observation _)
  | Claude_admission_failure (Runtime_claude_code.Startup_refused _)
  | Claude_admission_failure (Runtime_claude_code.Stopped_by_host _)
  | Claude_admission_failure (Runtime_claude_code.Quota_blocked _)
  | Claude_admission_failure (Runtime_claude_code.Process_exited _)
  | Claude_admission_failure (Runtime_claude_code.Unhandled_exception _)
  | Claude_admission_failure (Runtime_claude_code.Timeout _) -> Proven_pre_effect
  | Codex_failure (Invalid_config _ | Subscription_required _ | Spawn_refused _
      | Reasoning_effort_admission_failed _
      | Pre_tool_hook_not_in_force _
      | Account_read_failed _
      | Timeout { turn_accepted = (Some false | None); _ }
      | Context_window_exceeded { tool_effect_attempted = false; _ }) -> Proven_pre_effect
  | Claude_failure (Invalid_config _ | Subscription_required _ | Spawn_refused _ | Startup_refused _
      | Quota_blocked { tool_effect_attempted = false; response_emitted = false; _ }
      | Context_window_exceeded { tool_effect_attempted = false; response_emitted = false; _ }
      | Turn_failed_with_observation { tool_effect_attempted = false; response_emitted = false; _ }) -> Proven_pre_effect
  | Acp_failure
      ( Runtime_acp_client.Invalid_config _
      | Runtime_acp_client.Login_missing
      | Runtime_acp_client.Spawn_refused _
      | Runtime_acp_client.Message_over_client_limit _ ) -> Proven_pre_effect
  | Missing_reply
  | Acp_failure
      ( Runtime_acp_client.Protocol_error _
      | Runtime_acp_client.Rpc_error _
      | Runtime_acp_client.Host_turn_failed _
      | Runtime_acp_client.Timeout _
      | Runtime_acp_client.Process_exited _
      | Runtime_acp_client.Client_closed )
  | Codex_failure
      ( Turn_input_write_failed _ | Protocol_error _ | Rpc_error _
      | Unsupported_server_request _ | Turn_failed _ | Stopped_by_host _
      | Turn_interrupted | Runtime_shutting_down | Process_exited _
      | Timeout { turn_accepted = Some true; _ }
      | Context_window_exceeded { tool_effect_attempted = true; _ })
  | Claude_failure
      ( Protocol_error _ | Unsupported_control_request _ | Turn_transport_interrupted _
      | Turn_failed _ | Stopped_by_host _ | Process_exited _ | Unhandled_exception _
      | Timeout _
      | Quota_blocked { tool_effect_attempted = true; _ }
      | Quota_blocked { tool_effect_attempted = false; response_emitted = true; _ }
      | Context_window_exceeded { tool_effect_attempted = true; _ }
      | Context_window_exceeded { tool_effect_attempted = false; response_emitted = true; _ }
      | Turn_failed_with_observation { tool_effect_attempted = true; _ }
      | Turn_failed_with_observation
          { tool_effect_attempted = false; response_emitted = true; _ }) ->
    Effect_outcome_unknown
;;

let run_candidates_outcome
    ?base_path
    ?complete
    ?tool_use_id
    ?trace_id
    ~sw
    ~clock
    ~net
    ~(req : Va.request)
    ~guidance
    ~prompt
    ~held_until
    ~last_error
    ~attempt_index
    candidates
  =
  let invocation_id = Structured_response_evidence.invocation_id () in
  let record_invalid ~runtime_id ~attempt_index error =
    Structured_response_evidence.record_failure ~base_path
      ~attempt:{source=Vision; invocation_id; runtime_id; attempt_index;
        tool_use_id; trace_id} error
  in
  let candidate_count = List.length candidates in
  let rec loop ~last_error ~attempt_index = function
    | [] ->
      (* The walk's outcome is the last candidate that was called: what ended
         it. A verdict an earlier candidate gave and the walk moved past (a
         400, a capacity refusal) is not the reason the image went unread, and
         it is already on the candidate counter under that runtime's id.

         A held runtime was not called and gave no verdict, so it does not
         stand in for one. When a callable runtime failed on a timeout or a
         5xx, answering "wait until the held runtime's reset" tells the reader
         the image cannot be read for days, and the reader stops asking while
         the callable runtime could answer now (2026-11-20/21, msx-retro-mania:
         four Kimi failures each came back as a hold until 11-23). The hold is
         the outcome only when nothing was called
         (RFC-exact-lane-waits-for-a-stated-reset R5). *)
      (match last_error with
       | None ->
         (match held_until with
          | Some until -> Vo_runtimes_held { until }
          | None -> Vo_no_runtime (nobody_reads_images ()))
       | Some (Candidate_official_failure { runtime_id; failure }) ->
         outcome_of_official_failure ~runtime_id failure
       | Some Candidate_timeout -> Vo_timeout
       | Some Candidate_output_limit -> Vo_truncated
       | Some (Candidate_invalid_output detail) -> Vo_invalid_structured_response detail
       | Some (Candidate_refused { runtime_id; refusal }) ->
         Vo_no_runtime
           (Printf.sprintf "%s: %s" runtime_id (Runtime_account_access.refusal_to_string refusal))
       | Some (Candidate_provider_error err) ->
         Vo_provider
           { failure_class = failure_class_of_http_error err
           ; detail = Provider_http_error.to_message err
           })
    | (runtime_id, rt, Official_client) :: rest ->
      record_vision_candidate_start
        ?tool_use_id ?trace_id ~runtime_id ~attempt_index
        ~candidate_count ();
      let result = match base_path with
        | None -> Error (Fusion_official_client.Setup_failure
            "official-client image analysis requires the workspace base path")
        | Some base_dir ->
          (try
             Fusion_official_client.run_with_images ~caller:Fusion_official_client.Unnamed ~base_dir ~runtime:rt
               ~system_prompt:guidance.output_instruction
               ~prompt
               ~images:[{ Fusion_official_client.media_type = req.image_media_type;
                          base64_data = Base64.encode_string req.image_bytes }]
               ~output_schema:(`Assoc [
                 "type", `String "object";
                 "properties", `Assoc ["text", `Assoc ["type", `String "string"]];
                 "required", `List [`String "text"];
                 "additionalProperties", `Bool false]) ()
           with
           | Eio.Cancel.Cancelled _ as exn ->
             record_vision_candidate_cancelled
               ?tool_use_id ?trace_id ~runtime_id ();
             raise exn) in
      (match result with
       | Error failure ->
         record_vision_candidate_attempt
           ?tool_use_id ?trace_id ~runtime_id ~result:"error"
           ~reason:"official_client_error" ~duration_ms:0.0 ~success:false ();
         if official_failure_can_advance failure then
           loop ~last_error:(Some (Candidate_official_failure { runtime_id; failure }))
             ~attempt_index:(attempt_index + 1) rest
         else outcome_of_official_failure ~runtime_id failure
       | Ok response ->
         let parsed = official_vision_text response.text in
         (match parsed with
          | Ok text when String.trim text <> "" ->
            record_vision_candidate_attempt
              ?tool_use_id ?trace_id ~runtime_id ~result:"ok"
              ~reason:"provider_response" ~duration_ms:0.0 ~success:true ();
            Vo_ok { text; runtime_id; requested_model = rt.model.api_name;
                    response_model = response.model }
          | (Ok _ | Error _) as parsed ->
            let error = match parsed with
              | Error error -> error
              | Ok _ -> invalid_vision_text ~raw:response.text "empty extraction" in
            let detail = record_invalid ~runtime_id ~attempt_index error in
            record_vision_candidate_attempt
              ?tool_use_id ?trace_id ~runtime_id ~result:"error"
              ~reason:"invalid_structured_output" ~duration_ms:0.0
              ~success:false ();
            if not (List.is_empty rest) then sleep_before_next_candidate ~clock ~attempt_index;
            loop ~last_error:(Some (Candidate_invalid_output
              (Printf.sprintf "%s: %s" runtime_id detail)))
              ~attempt_index:(attempt_index + 1) rest))
    | (runtime_id, rt, Api sealed) :: rest ->
      record_vision_candidate_start
        ?tool_use_id ?trace_id ~runtime_id ~attempt_index
        ~candidate_count ();
      let continue_with last_error =
        (if not (List.is_empty rest)
         then sleep_before_next_candidate ~clock ~attempt_index);
        loop
          ~last_error:(Some last_error)
          ~attempt_index:(attempt_index + 1)
          rest
      in
      (* The candidate sends the key its operator
         declared, so a refused candidate is recorded and skipped (plan D4). *)
      match Runtime_account_access.authorize_api sealed with
      | Error refusal ->
        record_vision_candidate_attempt
          ?tool_use_id ?trace_id ~runtime_id ~result:"error"
          ~reason:"account_refused" ~duration_ms:0.0 ~success:false ();
        continue_with (Candidate_refused { runtime_id; refusal })
      | Ok provider_config ->
      let config =
        provider_for_vision
          ~stated_thinking:(Runtime_schema.stated_thinking rt.Runtime_instance.model)
          provider_config
      in
      let started_at = Runtime_candidate_backpressure.mark_attempt_started () in
        (match
           (try
              Keeper_provider_subcall.complete ?override:complete ~sw ~net ~clock
                ~config ~messages:[ message_of_request ~prompt req ] ()
            with
            | Eio.Cancel.Cancelled _ as exn ->
              record_vision_candidate_cancelled
                ?tool_use_id ?trace_id ~runtime_id ();
              raise exn)
         with
       | Error (Llm_provider.Http_client.TimeoutError _ as err) ->
            Runtime_candidate_standing.observe_http_error ~now:(Eio.Time.now clock)
              ~candidate:rt.Runtime_instance.candidate_backpressure
              ~quota_scope:(Runtime_instance.quota_scope_of_runtime rt) err;
            record_vision_candidate_attempt
              ?tool_use_id ?trace_id ~runtime_id ~result:"error"
              ~reason:"timeout" ~duration_ms:0.0 ~success:false ();
            continue_with Candidate_timeout
       | Error
           (( Llm_provider.Http_client.HttpError _
            | Llm_provider.Http_client.NetworkError _ | Llm_provider.Http_client.Connect_failed _
            | Llm_provider.Http_client.AcceptRejected _
            | Llm_provider.Http_client.ProviderTerminal _
            | Llm_provider.Http_client.ProviderFailure _ ) as err) ->
            Runtime_candidate_standing.observe_http_error ~now:(Eio.Time.now clock)
              ~candidate:rt.Runtime_instance.candidate_backpressure
              ~quota_scope:(Runtime_instance.quota_scope_of_runtime rt) err;
            if candidate_capacity_http_error err
            then (
              record_vision_candidate_attempt
                ?tool_use_id ?trace_id ~runtime_id ~result:"error"
                ~reason:"candidate_capacity_error" ~duration_ms:0.0
                ~success:false ();
              (* Another attempt on this binding cannot change its hard limit;
                 advance without transient-outage backoff or rewriting pixels. *)
              loop
                ~last_error:(Some (Candidate_provider_error err))
                ~attempt_index:(attempt_index + 1)
                rest)
            else if candidate_policy_http_error err
            then (
              record_vision_candidate_attempt
                ?tool_use_id ?trace_id ~runtime_id ~result:"error"
                ~reason:"candidate_policy_error" ~duration_ms:0.0
                ~success:false ();
              (* The verdict is this binding's; waiting changes nothing about
                 it, so advance without the transient-outage backoff. *)
              loop
                ~last_error:(Some (Candidate_provider_error err))
                ~attempt_index:(attempt_index + 1)
                rest)
            else if Runtime_attempt_fsm.should_try_next err
            then (
              record_vision_candidate_attempt
                ?tool_use_id ?trace_id ~runtime_id ~result:"error"
                ~reason:"transient_provider_error" ~duration_ms:0.0
                ~success:false ();
              continue_with (Candidate_provider_error err))
            else (
              record_vision_candidate_attempt
                ?tool_use_id ?trace_id ~runtime_id ~result:"error"
                ~reason:"runtime_provider_error" ~duration_ms:0.0
                ~success:false ();
              Vo_provider
                { failure_class = failure_class_of_http_error err
                ; detail = Provider_http_error.to_message err
                })
       | Ok response ->
            Runtime_candidate_standing.observe
              ~candidate:(Some rt.Runtime_instance.candidate_backpressure)
              ~quota_scope:(Some (Runtime_instance.quota_scope_of_runtime rt))
              (Runtime_candidate_standing.Answered { started_at = Some started_at });
            (match
               outcome_of_response_with_failure
                 ~invalid_response:(record_invalid ~runtime_id ~attempt_index)
                 ~runtime_id ~requested_model:config.model_id response
             with
             | Vo_truncated ->
               record_vision_candidate_attempt
                 ?tool_use_id ?trace_id ~runtime_id ~result:"error"
                 ~reason:"output_token_limit" ~duration_ms:0.0
                 ~success:false ();
               (* A typed length stop is candidate-local. Keep the same pixels
                  and query, and let the next serializer enforce its own
                  declared ceiling. Equal ceilings are still worth trying:
                  models differ in how much reasoning precedes the answer. *)
               loop
                 ~last_error:(Some Candidate_output_limit)
                 ~attempt_index:(attempt_index + 1)
                 rest
             | Vo_invalid_structured_response detail ->
               record_vision_candidate_attempt
                 ?tool_use_id ?trace_id ~runtime_id ~result:"error"
                 ~reason:"invalid_structured_output" ~duration_ms:0.0
                 ~success:false ();
               (* A finished reply whose JSON broke mid-string is the
                  json_object flake, not a verdict: which backends break
                  escaping differs per model, exactly as token ceilings do
                  (2026-09-12, msx-retro-mania: one broken reply ended the
                  whole vision call and the terminal composition killed the
                  turn). The SDK classifies refusal and other nonterminal
                  response states before parsing; those return the terminal
                  provider-failure arm below. The detail names the runtime so
                  an exhausted walk reports who answered. *)
               continue_with
                 (Candidate_invalid_output
                    (Printf.sprintf "%s: %s" runtime_id detail))
             | Vo_empty ->
               let detail = record_invalid ~runtime_id ~attempt_index
                 (invalid_vision_text
                   ~raw:(Agent_core.Types.visible_text_of_response response)
                   "empty extraction") in
               record_vision_candidate_attempt
                 ?tool_use_id ?trace_id ~runtime_id ~result:"error"
                 ~reason:"empty_extraction" ~duration_ms:0.0
                 ~success:false ();
               continue_with
                 (Candidate_invalid_output
                    (Printf.sprintf "%s: %s" runtime_id detail))
             | (Vo_timeout | Vo_invalid_request _ | Vo_no_runtime _ | Vo_runtimes_held _
               | Vo_provider _ | Vo_official_failure _) as outcome ->
               record_vision_candidate_attempt
                 ?tool_use_id ?trace_id ~runtime_id ~result:"error"
                 ~reason:"structured_response_state" ~duration_ms:0.0
                 ~success:false ();
               outcome
             | Vo_ok _ as outcome -> record_vision_candidate_attempt
                 ?tool_use_id ?trace_id ~runtime_id ~result:"ok"
                 ~reason:"provider_response" ~duration_ms:0.0
                 ~success:true ();
               outcome))
  in
  loop ~last_error ~attempt_index candidates

let run_vision
    ?base_path
    ?complete
    ?tool_use_id
    ?trace_id
    ?runtime_id
    ?(exclude_runtime_ids = [])
    ~sw
    ~clock
    ~net
    ~query
    ~media_type
    ~bytes
    () =
  try
    match validate_image_size bytes with
      | Error msg -> Vo_invalid_request msg
      | Ok () ->
        (match validate_media_type media_type with
         | Error msg -> Vo_invalid_request msg
         | Ok media_type ->
           let media_type, bytes =
             Keeper_vision_downscale.downscale_if_needed ~media_type ~bytes ()
           in
           (match
              Va.make_request ~query ~image_media_type:media_type
                ~image_bytes:bytes
            with
            | Error msg -> Vo_invalid_request msg
            | Ok req ->
              let { Runtime_candidate_standing.walk = all_walk; held = all_held } =
                vision_runtime_candidates ~now:(Eio.Time.now clock)
              in
              (* Candidates the caller's own walk already spent this turn. The
                 quota window pushes a candidate that answered a hard rejection
                 behind the live ones but keeps it in the list, so without this
                 the delegation calls the accounts that just refused to pay one
                 more time before the text fallback starts (#34829). *)
              let unspent (id, _, _) = not (List.mem id exclude_runtime_ids) in
              let walk = List.filter unspent all_walk in
              let held = List.filter (fun (candidate, _) -> unspent candidate) all_held in
              if List.is_empty walk && List.is_empty held
                 && not (List.is_empty all_walk && List.is_empty all_held)
              then
                (* Distinct from "none configured": there are capable runtimes
                   and the walk has already asked all of them. *)
                Vo_no_runtime
                  "every capable image runtime was already attempted in this turn"
              else
              let selected = match runtime_id with
                | None -> Ok (walk, earliest_hold held)
                | Some requested ->
                  let is_requested (id, _, _) = String.equal id requested in
                  (match List.filter is_requested walk,
                         List.filter (fun (candidate, _) -> is_requested candidate) held with
                   | (_ :: _ as matching), _ -> Ok (matching, None)
                   | [], (_ :: _ as waiting) -> Ok ([], earliest_hold waiting)
                   | [], [] ->
                     Error
                       (match
                          List.assoc_opt requested (Runtime_agent.vision_readers_not_callable ())
                        with
                        | Some why -> "requested runtime cannot be called: " ^ why
                        | None -> "requested runtime is not a configured capable image candidate"))
              in
              match selected with
              | Error detail -> Vo_invalid_request detail
              (* Nothing callable now: the reader learns until when, instead
                 of the held runtimes being called or reading as "none
                 configured". *)
              | Ok ([], Some until) -> Vo_runtimes_held { until }
              | Ok (candidates, held_until) ->
                (match load_guidance () with
                 | Error detail -> Vo_provider
                   {failure_class=Tool_result.Runtime_failure;
                    detail="vision guidance unavailable: " ^ detail}
                 | Ok guidance ->
                let prompt = prompt_of_request ~guidance req in
                run_candidates_outcome
                ?base_path
                ?complete
                ?tool_use_id
                ?trace_id
                ~sw
                ~clock
                ~net
                ~req
                ~guidance
                ~prompt
                ~held_until
                ~last_error:None
                ~attempt_index:0
                candidates)))
  with
  | (Eio.Cancel.Cancelled _ | Out_of_memory | Stack_overflow | Sys.Break) as exn ->
    raise exn
  | exn ->
    Llm_provider.Reserved_exn.reraise_if_reserved exn;
    let detail = Printexc.to_string exn in
    Log.Keeper.warn "vision sub-call raised: %s" detail;
    Vo_provider
      { failure_class = Tool_result.Runtime_failure
      ; detail = "vision sub-call raised: " ^ detail
      }

(* The [Vo_provider] arm below binds its class once and hands the same value
   to the result and to the payload. The other arms wrote theirs twice, so a
   change to one spelling left the other saying something else. *)
let failed ~failure_class ?(effect_disposition = Tool_result.Proven_pre_effect) ?detail code =
  Keeper_tool_execution.failure
    ~class_:failure_class
    ~effect_disposition
    (err_json ~failure_class ?detail code)
;;

let execution_of_vision_outcome ?handle = function
  | Vo_ok text -> Keeper_tool_execution.success_data (ok_data ?handle text)
  | Vo_invalid_request detail ->
    failed ~failure_class:Tool_result.Policy_rejection ~detail "invalid_request"
  | Vo_no_runtime detail ->
    failed ~failure_class:Tool_result.Runtime_failure ~detail "no_capable_runtime"
  | Vo_runtimes_held { until } ->
    failed ~failure_class:Tool_result.Dependency_unavailable ~detail:(held_detail until)
      "runtimes_held"
  | Vo_timeout -> failed ~failure_class:Tool_result.Dependency_unavailable "timeout"
  | Vo_invalid_structured_response detail ->
    failed
      ~failure_class:Tool_result.Runtime_failure
      ~detail
      "invalid_structured_response"
  | Vo_provider { failure_class; detail } ->
    failed ~failure_class ~detail "provider_error"
  | Vo_official_failure { runtime_id; failure } ->
    let effect_disposition = official_failure_effect failure in
    let detail = Fusion_official_client.failure_detail ~runtime_id failure in
    let failure_class, code = match failure with
      | Codex_failure (Timeout _)
      | Claude_failure (Timeout _) | Claude_admission_failure (Timeout _)
      | Acp_failure (Runtime_acp_client.Timeout _) ->
        Tool_result.Dependency_unavailable, "timeout"
      | Codex_failure (Subscription_required _)
      | Claude_failure (Subscription_required _)
      | Claude_admission_failure (Subscription_required _)
      | Acp_failure Runtime_acp_client.Login_missing ->
        Tool_result.Policy_rejection, "provider_error"
      | Acp_failure (Runtime_acp_client.Invalid_config _)
      | Codex_failure (Invalid_config _)
      | Claude_failure (Invalid_config _)
      | Claude_admission_failure (Invalid_config _) ->
        Tool_result.Runtime_failure, "provider_error"
      | _ when official_failure_can_advance failure ->
        Tool_result.Dependency_unavailable, "provider_error"
      | Missing_reply | Setup_failure _
      | Acp_failure
          ( Runtime_acp_client.Spawn_refused _
          | Runtime_acp_client.Protocol_error _ | Runtime_acp_client.Rpc_error _
          | Runtime_acp_client.Host_turn_failed _ | Runtime_acp_client.Process_exited _
          | Runtime_acp_client.Client_closed
          | Runtime_acp_client.Message_over_client_limit _ )
      | Codex_failure
          ( Spawn_refused _ | Reasoning_effort_admission_failed _
          | Pre_tool_hook_not_in_force _
          | Account_read_failed _
          | Turn_input_write_failed _ | Protocol_error _ | Rpc_error _
          | Unsupported_server_request _ | Context_window_exceeded _ | Turn_failed _
          | Stopped_by_host _ | Turn_interrupted | Runtime_shutting_down
          | Process_exited _ )
      | Claude_failure
          ( Spawn_refused _ | Protocol_error _
          | Unsupported_control_request _ | Turn_transport_interrupted _
          | Context_window_exceeded _ | Turn_failed _ | Turn_failed_with_observation _
          | Startup_refused _ | Stopped_by_host _ | Quota_blocked _ | Process_exited _
          | Unhandled_exception _ )
      | Claude_admission_failure
          ( Spawn_refused _ | Protocol_error _
          | Unsupported_control_request _ | Turn_transport_interrupted _
          | Context_window_exceeded _ | Turn_failed _ | Turn_failed_with_observation _
          | Startup_refused _ | Stopped_by_host _ | Quota_blocked _ | Process_exited _
          | Unhandled_exception _ ) ->
        Tool_result.Runtime_failure, "provider_error" in
    failed ~failure_class ~effect_disposition ~detail code
  | Vo_empty ->
    failed ~failure_class:Tool_result.Workflow_rejection "empty_extraction"
  | Vo_truncated ->
    failed ~failure_class:Tool_result.Runtime_failure "truncated_extraction"
;;

let runtime_id_of_args args =
  match json_member_opt "runtime_id" args with
  | None -> Ok None
  | Some (`String id) when not (String.equal (String.trim id) "") -> Ok (Some id)
  | Some _ -> Error "runtime_id must be a non-empty configured runtime identifier"

let handle_with_outcome
    ?base_path
    ?complete
    ?tool_use_id
    ?trace_id
    ?sw
    ?clock
    ?net
    ~(meta : Keeper_meta_contract.keeper_meta)
    ~args
    () =
  let artifact_arg =
    match string_member "attachment_id" args with
    | Some _ as id -> id
    | None -> string_member "artifact" args
  in
  match artifact_arg, string_member "query" args, runtime_id_of_args args with
  | _, _, Error detail ->
      failed ~failure_class:Tool_result.Policy_rejection ~detail "invalid_args"
  | None, _, _ | _, None, _ ->
    failed
      ~failure_class:Tool_result.Policy_rejection
      ~detail:"requires string fields: artifact (or attachment_id), query"
      "invalid_args"
  | Some handle_str, Some query, Ok runtime_id ->
    (match sw, net, clock with
     | None, _, _ | _, None, _ | _, _, None ->
       failed
         ~failure_class:Tool_result.Runtime_failure
         "eio_context_unavailable"
     | Some sw, Some net, Some clock ->
       let dir = vision_store_dir ?base_path ~keeper_name:meta.name () in
         (match load_artifact ~dir (Store.of_string handle_str) with
        | Error error ->
          let failure_kind, code, recovery = match error with
            | Store.Malformed_handle _ -> Keeper_blob_lookup_failure.Malformed_sha256,
                "invalid_artifact", "Copy the exact artifact returned by the image-producing tool."
            | Store.Missing_artifact _ -> Keeper_blob_lookup_failure.Absent,
                "artifact_not_found", "Observe again and use the artifact returned for this Keeper."
            | Store.Hash_mismatch _ | Store.Read_failed _ -> Keeper_blob_lookup_failure.Unreadable,
                "artifact_load_failed", "The stored image could not be read with verified integrity." in
          failed
            ~failure_class:(Keeper_blob_lookup_failure.failure_class failure_kind)
            ~detail:(Store.load_error_to_string error ^ " " ^ recovery)
            code
        | Ok bytes ->
          (match validate_image_size bytes with
             | Error msg ->
               failed
                 ~failure_class:Tool_result.Runtime_failure
                 ~detail:msg
                 "image_too_large"
           | Ok () ->
             (match media_type_for_request ~bytes args with
              | Error msg ->
                failed
                  ~failure_class:Tool_result.Policy_rejection
                  ~detail:msg
                  "invalid_media_type"
              | Ok media_type ->
                (match
                   run_vision
                     ?base_path
                     ?complete
                     ?tool_use_id
                     ?trace_id
                     ?runtime_id
                     ~sw
                     ~clock
                     ~net
                     ~query
                     ~media_type
                     ~bytes
                     ()
                 with
                 | Vo_ok _ as outcome ->
                   (* A frame's handle is the Keeper's only durable reference.
                      Keep the verified bytes before reporting a successful
                      analysis, even if rotation removed the frame meanwhile. *)
                   (match store_kept ?base_path ~keeper_name:meta.name bytes with
                    | Ok stored -> execution_of_vision_outcome ~handle:stored.handle outcome
                    | Error detail ->
                      failed
                        ~failure_class:Tool_result.Runtime_failure
                        ~detail
                        "artifact_store_failed")
                 | (Vo_timeout | Vo_empty | Vo_truncated | Vo_invalid_request _ | Vo_no_runtime _ | Vo_runtimes_held _ | Vo_invalid_structured_response _ | Vo_provider _ | Vo_official_failure _) as outcome -> execution_of_vision_outcome outcome)))))

let handle ?base_path ?complete ?tool_use_id ?trace_id ?sw ?clock ?net ~meta ~args () =
  (handle_with_outcome
     ?base_path
     ?complete
     ?tool_use_id
     ?trace_id
     ?sw
     ?clock
     ?net
     ~meta
     ~args
     ()).raw_output

module For_testing = struct
  let official_failure_can_advance = official_failure_can_advance
  let execution_of_vision_outcome = execution_of_vision_outcome
end
