type replay_journal =
  | Replay_journal_recorded
  | Replay_journal_already_recorded
  | Replay_grant_not_consumed

type repair_stage =
  | Resolution_lookup
  | Request_decode
  | Evidence_storage
  | Evidence_retrieval
  | Replay_journal
  | Stale_grant_retirement
  | Invalid_resolution_state

type outcome =
  | Not_applicable
  | Applied of
      { operation : string
      ; output_ref : Tool_output.artifact_ref
      ; journal : replay_journal
      }
  | Applied_with_warning of
      { operation : string
      ; detail_ref : Tool_output.artifact_ref
      ; journal : replay_journal
      }
  | Failed of
      { operation : string
      ; detail_ref : Tool_output.artifact_ref
      ; journal : replay_journal
      }
  | Indeterminate of
      { operation : string
      ; detail_ref : Tool_output.artifact_ref
      ; journal : replay_journal
      }
  | Repair_required of
      { operation : string
      ; stage : repair_stage
      ; detail : string
      }
  | Resolution_absent of
      { absence : Keeper_approval_queue_result.resolution_absence }

let repair_stage_to_string = function
  | Resolution_lookup -> "resolution_lookup"
  | Request_decode -> "request_decode"
  | Evidence_storage -> "evidence_storage"
  | Evidence_retrieval -> "evidence_retrieval"
  | Replay_journal -> "replay_journal"
  | Stale_grant_retirement -> "stale_grant_retirement"
  | Invalid_resolution_state -> "invalid_resolution_state"
;;

let replay_journal_to_string = function
  | Replay_journal_recorded -> "recorded"
  | Replay_journal_already_recorded -> "already_recorded"
  | Replay_grant_not_consumed -> "grant_not_consumed"
;;

let payload_fingerprint payload =
  Agent_core_sha256.(digest_string payload |> to_hex)
;;

let persist_replay_artifact ~base_path payload =
  try
    let store = Tool_blob_store.create ~base_path in
    Ok
      (Tool_blob_store.put_durable
         store
         ~bytes:payload
         ~mime:"text/plain")
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    let detail = Printexc.to_string exn in
    Log.Keeper.error
      "Gate replay result artifact persistence failed bytes=%d sha256=%s error_sha256=%s"
      (String.length payload)
      (payload_fingerprint payload)
      (payload_fingerprint detail);
    Error detail
;;

let replay_evidence_persister_override
  : ( base_path:string
      -> string
      -> (Tool_output.artifact_ref, string) result )
      option
      Atomic.t
  =
  Atomic.make None
;;

let persist_replay_evidence ~base_path payload =
  match Atomic.get replay_evidence_persister_override with
  | None -> persist_replay_artifact ~base_path payload
  | Some persist -> persist ~base_path payload
;;

(* Every model-facing Gate replay/resolution instruction lives in a managed
   template under the keeper.gate_replay prefix; the execution path only picks
   the key and supplies the data. A template that does not render is logged
   and falls back to the bare data, never to prose written here. Defined
   ahead of [retrieve_replay_artifact]: the artifact-integrity arms below
   render through the same contract. *)
let render_gate_replay_prompt key vars ~fallback =
  match Prompt_registry.render_prompt_template key vars with
  | Ok text -> String.trim text
  | Error detail ->
    Log.Keeper.error
      "gate replay prompt %s did not render, falling back to the bare data: %s"
      key
      detail;
    fallback
;;

let retrieve_replay_artifact ~base_path artifact_ref =
  let store = Tool_blob_store.create ~base_path in
  match Tool_blob_store.fetch store ~sha256:artifact_ref.Tool_output.sha256 with
  | Error error ->
    Error (Tool_blob_store.fetch_error_to_string error)
  | Ok None ->
    Error
      (render_gate_replay_prompt
         Prompt_names.keeper_gate_replay_artifact_missing
         [ "sha256", artifact_ref.Tool_output.sha256 ]
         ~fallback:artifact_ref.Tool_output.sha256)
  | Ok (Some payload) ->
    let actual_bytes = String.length payload in
    if actual_bytes = artifact_ref.Tool_output.bytes
    then Ok payload
    else
      Error
        (render_gate_replay_prompt
           Prompt_names.keeper_gate_replay_artifact_length_mismatch
           [ "sha256", artifact_ref.Tool_output.sha256
           ; "expected", string_of_int artifact_ref.Tool_output.bytes
           ; "actual", string_of_int actual_bytes
           ]
           ~fallback:
             (Printf.sprintf
                "replay artifact %s expected=%d actual=%d"
                artifact_ref.Tool_output.sha256
                artifact_ref.Tool_output.bytes
                actual_bytes))
;;

let outcome_to_string = function
  | Not_applicable -> "not_applicable"
  | Applied { operation; output_ref; journal } ->
    Printf.sprintf
      "applied operation=%s journal=%s output_bytes=%d output_sha256=%s"
      operation
      (replay_journal_to_string journal)
      output_ref.Tool_output.bytes
      output_ref.Tool_output.sha256
  | Applied_with_warning { operation; detail_ref; journal } ->
    Printf.sprintf
      "applied_with_warning operation=%s journal=%s detail_bytes=%d detail_sha256=%s"
      operation
      (replay_journal_to_string journal)
      detail_ref.Tool_output.bytes
      detail_ref.Tool_output.sha256
  | Failed { operation; detail_ref; journal } ->
    Printf.sprintf
      "failed operation=%s journal=%s detail_bytes=%d detail_sha256=%s"
      operation
      (replay_journal_to_string journal)
      detail_ref.Tool_output.bytes
      detail_ref.Tool_output.sha256
  | Indeterminate { operation; detail_ref; journal } ->
    Printf.sprintf
      "indeterminate operation=%s journal=%s detail_bytes=%d detail_sha256=%s"
      operation
      (replay_journal_to_string journal)
      detail_ref.Tool_output.bytes
      detail_ref.Tool_output.sha256
  | Repair_required { operation; stage; detail } ->
    Printf.sprintf
      "repair_required operation=%s stage=%s detail_sha256=%s"
      operation
      (repair_stage_to_string stage)
      (payload_fingerprint detail)
  | Resolution_absent { absence } ->
    Printf.sprintf
      "resolution_absent store=%s"
      (Keeper_approval_queue_result.resolution_absence_to_string absence)
;;

(* Replay recognizes exactly the identity its producer submits; every other
   approved operation stays with its own producer. The vocabulary and the
   replayable set live in the Gate itself ({!Keeper_gate}), so the deferred
   payload's on_approve promise cannot drift from what this engine spends. *)
let write_operation = Keeper_gate.filesystem_write_gate_operation
let execute_operation = Keeper_gate.tool_execute_gate_operation
let network_read_operation = Keeper_gate.network_read_gate_operation
let connector_post_operation = Keeper_gate.connector_post_gate_operation
let connector_reaction_operation = Keeper_gate.connector_reaction_gate_operation
let connector_thread_operation = Keeper_gate.connector_thread_gate_operation
let connector_slack_session_operation =
  Keeper_gate.connector_slack_session_gate_operation
let identity_operation = Keeper_gate.identity_call_gate_operation

(* Speak is the one voice leaf the Gate authorizes: the spoken text leaves
   for a TTS endpoint, so its content stays judge-reviewed, and playback is
   not wall-clock bound — a post-approval replay still lands. Listen is the
   opposite: its microphone window expires while the judge runs, so it never
   enters the Gate (see keeper_tool_voice_runtime.ml). *)
let voice_speak_operation = Keeper_gate.voice_speak_gate_operation
let media_read_operation = Keeper_gate.media_read_gate_operation
let code_query_operation = Keeper_gate.code_query_gate_operation
;;

(* The producer owns both the argument schema and the effect encoding, so it
   owns the inversion; replay only decides whether to spend the grant. *)
let write_args_of_gate_input =
  Keeper_tool_filesystem_runtime.replay_args_of_gate_input
;;

let execute_args_of_gate_input =
  Keeper_tool_execute_runtime.replay_args_of_gate_input
;;

let network_read_of_gate_input =
  Keeper_tool_in_process_runtime.network_read_replay_of_gate_input
;;

let connector_post_of_gate_input =
  Keeper_tool_in_process_runtime.connector_post_replay_of_gate_input
;;

let connector_reaction_of_gate_input = Keeper_surface_reaction.of_gate_input

let connector_thread_of_gate_input = Keeper_surface_thread.of_gate_input
let connector_slack_session_of_gate_input =
  Keeper_surface_slack_session.of_gate_input

let identity_of_gate_input = Keeper_identity_gate.replay_of_gate_input

(* Which approved operations this module can spend without the Keeper
   re-emitting the call. The set and its operation vocabulary live in the
   Gate ({!Keeper_gate.replayable_operation}) so the deferred payload's
   promise and this engine's dispatch answer to one definition; separated
   from the replay body so the set stays assertable: a decode function that
   exists but is never dispatched to looks exactly like a working replay
   from the outside. *)
type replayable = Keeper_gate.replayable

let replayable_of_operation = Keeper_gate.replayable_operation
;;

type effect_outcome =
  | Effect_applied of string
  | Effect_applied_with_warning of string
  | Effect_failed of string
  | Effect_indeterminate of string

type replay_execution =
  { outcome : outcome
  ; terminal_effect_receipt :
      Keeper_tool_execution.terminal_effect_receipt option
  }

let replay_execution ?terminal_effect_receipt outcome =
  { outcome; terminal_effect_receipt }
;;

let applied_terminal_effect_receipt replay_effect receipt =
  match replay_effect with
  | Effect_applied _ | Effect_applied_with_warning _ -> receipt
  | Effect_failed _ | Effect_indeterminate _ -> None
;;

let replay_artifact_identity artifact_ref =
  Tool_output.with_preview artifact_ref ""
;;

let persist_replay_effect ~base_path ~retained_artifacts ~model_artifact =
  let evidence artifact_ref : Keeper_approval_queue_result.replay_evidence =
    { artifact_ref = replay_artifact_identity artifact_ref
    ; retained_artifacts = List.map replay_artifact_identity retained_artifacts
    }
  in
  let persist payload = match model_artifact with
    | Some reference -> Ok reference
    | None -> persist_replay_evidence ~base_path payload in
  function
  | Effect_applied output ->
    Result.map
      (fun output_ref ->
         Keeper_approval_queue_result.Replay_applied
           (evidence output_ref))
      (persist output)
  | Effect_applied_with_warning detail ->
    Result.map
      (fun detail_ref ->
         Keeper_approval_queue_result.Replay_applied_with_warning
           (evidence detail_ref))
      (persist detail)
  | Effect_failed detail ->
    Result.map
      (fun detail_ref ->
         Keeper_approval_queue_result.Replay_failed
           (evidence detail_ref))
      (persist detail)
  | Effect_indeterminate detail ->
    Result.map
      (fun detail_ref ->
         Keeper_approval_queue_result.Replay_indeterminate
           (evidence detail_ref))
      (persist detail)
;;

module Repair_map = Map.Make (String)

type pending_repair =
  { operation : string
  ; replay_effect : effect_outcome
  ; retained_artifacts : Tool_output.artifact_ref list
  ; model_artifact : Tool_output.artifact_ref option
  ; terminal_effect_receipt :
      Keeper_tool_execution.terminal_effect_receipt option
  }

(* A Keeper turn already owns the per-Keeper admission mutex before replay
   setup. This map is not another execution owner: it retains a completed
   effect's exact result only while its durable evidence/journal is repaired. *)
let pending_repairs = Atomic.make Repair_map.empty

let repair_key ~base_path ~approval_id =
  base_path ^ "\000" ^ approval_id
;;

let rec update_pending_repairs update =
  let current = Atomic.get pending_repairs in
  let next = update current in
  if not (Atomic.compare_and_set pending_repairs current next)
  then update_pending_repairs update
;;

let remember_pending_repair ~base_path ~approval_id repair =
  let key = repair_key ~base_path ~approval_id in
  update_pending_repairs (Repair_map.add key repair)
;;

let forget_pending_repair ~base_path ~approval_id =
  let key = repair_key ~base_path ~approval_id in
  update_pending_repairs (Repair_map.remove key)
;;

let find_pending_repair ~base_path ~approval_id =
  Repair_map.find_opt
    (repair_key ~base_path ~approval_id)
    (Atomic.get pending_repairs)
;;

let summarize_execution ~operation (execution : Keeper_tool_execution.t) =
  match execution.disposition with
  | Tool_result.Completed _ -> Effect_applied execution.raw_output
  | Tool_result.Deferred _ ->
    (* The re-derived canonical input no longer matches the approval — what
       the approval pinned is not what replay would act on now. The effect
       stays unapplied and its new request follows the ordinary Gate. *)
    Effect_failed
      (render_gate_replay_prompt
         Prompt_names.keeper_gate_replay_approval_input_drifted
         [ "operation", operation ]
         ~fallback:("approval_input_drifted operation=" ^ operation))
  | Tool_result.Failed _ ->
    (match execution.failure_effect_disposition with
     | Tool_result.Proven_pre_effect -> Effect_failed execution.raw_output
     | Tool_result.Proven_post_effect ->
       Effect_applied_with_warning execution.raw_output
     | Tool_result.Effect_outcome_unknown ->
       Effect_indeterminate execution.raw_output)
;;

let retire_stale_grant
      ~base_path
      ~approval_id
      (request : Keeper_approval_queue_result.approved_resolution_request)
  =
  match
    Keeper_approval_queue.consume_approved_resolution
      ~base_path
      ~id:approval_id
      ~keeper_name:request.keeper_name
      ~tool_name:request.tool_name
      ~input:request.input
  with
  | Ok (Keeper_approval_queue_result.Consumption_committed _)
  | Ok Keeper_approval_queue_result.Consumption_already_committed ->
    Ok ()
  | Ok Keeper_approval_queue_result.Consumption_not_matching ->
    Error
      (render_gate_replay_prompt
         Prompt_names.keeper_gate_replay_approval_consumption_mismatch
         []
         ~fallback:"approval_consumption_mismatch")
  | Error error ->
    Error (Keeper_approval_queue_result.grant_error_to_string error)
;;

let replay_journal ~base_path ~approval_id outcome =
  Keeper_approval_queue.record_consumed_resolution_replay
    ~base_path
    ~id:approval_id
    ~outcome
;;

let replay_journal_status ~base_path ~approval_id replay_outcome =
  match replay_journal ~base_path ~approval_id replay_outcome with
  | Ok Keeper_approval_queue_result.Replay_recorded -> Ok Replay_journal_recorded
  | Ok Keeper_approval_queue_result.Replay_already_recorded ->
    Ok Replay_journal_already_recorded
  | Error (Keeper_approval_queue_result.Grant_replay_not_consumed _) ->
    Ok Replay_grant_not_consumed
  | Error
      (( Keeper_approval_queue_result.Grant_store_unavailable _
       | Keeper_approval_queue_result.Grant_replay_projection_unavailable _
       | Keeper_approval_queue_result.Grant_workspace_mismatch _
       | Keeper_approval_queue_result.Grant_still_pending _
       | Keeper_approval_queue_result.Grant_resolution_not_approved _
       | Keeper_approval_queue_result.Grant_resolution_missing _
       | Keeper_approval_queue_result.Grant_replay_outcome_conflict _ ) as error) ->
    Error (Keeper_approval_queue_result.grant_error_to_string error)
;;

let project_replay_outcome_to_chat ~base_path ~approval_id replay_outcome =
  match
    Keeper_approval_queue.approved_resolution_delivery
      ~base_path
      ~id:approval_id
  with
  | Error error ->
    Log.Keeper.warn
      "approved Gate replay chat projection lookup failed approval=%s: %s"
      approval_id
      (Keeper_approval_queue_result.grant_error_to_string error)
  | Ok { request; _ } ->
    (match
       Keeper_approval_queue.ensure_replay_chat_projection
         ~base_path
         ~keeper_name:request.keeper_name
         ~approval_id
         ~tool_name:(Some request.tool_name)
         ~outcome:replay_outcome
     with
     | Ok () -> ()
     | Error detail ->
       Log.Keeper.warn
         ~keeper_name:request.keeper_name
         "approved Gate replay chat projection deferred approval=%s: %s"
         approval_id
         detail)
;;

let replayed_outcome
      ~base_path
      ~approval_id
      ~operation
      ?terminal_effect_receipt
      ?(retained_artifacts = [])
      ?model_artifact
      replay_effect
  =
  let terminal_effect_receipt =
    applied_terminal_effect_receipt replay_effect terminal_effect_receipt
  in
  remember_pending_repair
    ~base_path
    ~approval_id
    { operation; replay_effect; retained_artifacts; model_artifact; terminal_effect_receipt };
  match persist_replay_effect ~base_path ~retained_artifacts ~model_artifact replay_effect with
  | Error detail ->
    replay_execution
      ?terminal_effect_receipt
      (Repair_required { operation; stage = Evidence_storage; detail })
  | Ok replay_outcome ->
    (match replay_journal_status ~base_path ~approval_id replay_outcome with
     | Error detail ->
       replay_execution
         ?terminal_effect_receipt
         (Repair_required { operation; stage = Replay_journal; detail })
     | Ok Replay_grant_not_consumed ->
       replay_execution
         ?terminal_effect_receipt
         (Repair_required
            { operation
            ; stage = Stale_grant_retirement
            ; detail = replay_journal_to_string Replay_grant_not_consumed
            })
     | Ok (Replay_journal_recorded | Replay_journal_already_recorded as journal) ->
       forget_pending_repair ~base_path ~approval_id;
       project_replay_outcome_to_chat ~base_path ~approval_id replay_outcome;
       let outcome =
         match replay_outcome with
         | Keeper_approval_queue_result.Replay_applied { artifact_ref = output_ref; _ } ->
           Applied { operation; output_ref; journal }
         | Keeper_approval_queue_result.Replay_applied_with_warning { artifact_ref = detail_ref; _ } ->
           Applied_with_warning { operation; detail_ref; journal }
         | Keeper_approval_queue_result.Replay_failed { artifact_ref = detail_ref; _ } ->
           Failed { operation; detail_ref; journal }
         | Keeper_approval_queue_result.Replay_indeterminate { artifact_ref = detail_ref; _ } ->
           Indeterminate { operation; detail_ref; journal }
       in
       replay_execution ?terminal_effect_receipt outcome)
;;

let settle_replay_effect
      ~base_path
      ~approval_id
      ~(request : Keeper_approval_queue_result.approved_resolution_request)
      ?terminal_effect_receipt
      ?(retained_artifacts = [])
      ?model_artifact
      ~operation
      replay_effect
  =
  (* A producer normally consumes the one-shot grant immediately before its
     exact effect. A proven pre-effect failure can return before that boundary
     (for example, while creating its sandbox, or when the answer cable holds a
     post). Retire any such still-unconsumed grant before publishing a terminal
     replay result so the same failed operation is not attempted on every
     queued wake. *)
  remember_pending_repair
    ~base_path
    ~approval_id
    { operation; replay_effect; retained_artifacts; model_artifact; terminal_effect_receipt };
  match retire_stale_grant ~base_path ~approval_id request with
  | Error detail ->
    replay_execution
      ?terminal_effect_receipt
      (Repair_required
         { operation
         ; stage = Stale_grant_retirement
         ; detail
         })
  | Ok () ->
    replayed_outcome
      ~base_path
      ~approval_id
      ~operation
      ?terminal_effect_receipt
      ~retained_artifacts
      ?model_artifact
      replay_effect
;;

let durable_replay_execution
      ~base_path
      ~operation
      ~journal
      ?terminal_effect_receipt
      replay_outcome
  =
  let verified =
    match replay_outcome with
    | Keeper_approval_queue_result.Replay_applied { artifact_ref = output_ref; _ } ->
      Result.map
        (fun _ -> `Applied output_ref)
        (retrieve_replay_artifact ~base_path output_ref)
    | Keeper_approval_queue_result.Replay_applied_with_warning { artifact_ref = detail_ref; _ } ->
      Result.map
        (fun _ -> `Applied_with_warning detail_ref)
        (retrieve_replay_artifact ~base_path detail_ref)
    | Keeper_approval_queue_result.Replay_failed { artifact_ref = detail_ref; _ } ->
      Result.map
        (fun _ -> `Failed detail_ref)
        (retrieve_replay_artifact ~base_path detail_ref)
    | Keeper_approval_queue_result.Replay_indeterminate { artifact_ref = detail_ref; _ } ->
      Result.map
        (fun _ -> `Indeterminate detail_ref)
        (retrieve_replay_artifact ~base_path detail_ref)
  in
  let outcome =
    match verified with
    | Ok (`Applied output_ref) -> Applied { operation; output_ref; journal }
    | Ok (`Applied_with_warning detail_ref) ->
      Applied_with_warning { operation; detail_ref; journal }
    | Ok (`Failed detail_ref) -> Failed { operation; detail_ref; journal }
    | Ok (`Indeterminate detail_ref) ->
      Indeterminate { operation; detail_ref; journal }
    | Error detail ->
      Repair_required { operation; stage = Evidence_retrieval; detail }
  in
  replay_execution ?terminal_effect_receipt outcome
;;

let durable_replay_outcome ~base_path ~operation ~journal replay_outcome =
  (durable_replay_execution
     ~base_path
     ~operation
     ~journal
     replay_outcome)
    .outcome
;;

type replay_evidence_effect =
  | Evidence_applied
  | Evidence_applied_with_warning
  | Evidence_failed
  | Evidence_indeterminate

type model_evidence =
  { approval_id : string
  ; operation : string
  ; effect_kind : replay_evidence_effect
  ; journal : replay_journal
  ; artifact_ref : Tool_output.artifact_ref
  }

type model_message =
  { text : string
  ; resolution_blocks : Agent_core.Types.content_block list
  ; resolutions : Keeper_event_queue.hitl_resolution list
  ; replay_evidence : model_evidence list
  ; instruction_resolutions : Keeper_event_queue.hitl_resolution list
  ; approval_input_bindings :
      (Keeper_chat_delivery_identity.approval_input_binding list, string) result
  }

type resolution_input =
  | Stored_resolution of Keeper_event_queue.hitl_resolution
  | Approved_replay of
      { resolution : Keeper_event_queue.hitl_resolution
      ; execution : replay_execution
      }

type resolution_input_error =
  | Replay_approval_mismatch of { resolution_id : string; replay_id : string }
  | Replay_for_rejected_resolution of string

let resolution_input_error_to_string = function
  | Replay_approval_mismatch { resolution_id; replay_id } ->
    Printf.sprintf "Gate resolution %s does not own replay %s" resolution_id replay_id
  | Replay_for_rejected_resolution approval_id ->
    Printf.sprintf "rejected Gate resolution %s cannot own an approved replay" approval_id
;;

let resolution_input ~(resolution : Keeper_event_queue.hitl_resolution) ~replay_delivery =
  match replay_delivery with
  | None -> Ok (Stored_resolution resolution)
  | Some (replay_id, execution) ->
    if not (String.equal resolution.approval_id replay_id)
    then Error (Replay_approval_mismatch { resolution_id = resolution.approval_id; replay_id })
    else
      (match resolution.decision with
       | Keeper_event_queue.Hitl_approved -> Ok (Approved_replay { resolution; execution })
       | Keeper_event_queue.Hitl_rejected _ ->
         Error (Replay_for_rejected_resolution resolution.approval_id))
;;

let input_resolution = function
  | Stored_resolution resolution | Approved_replay { resolution; _ } -> resolution

let input_replay_execution = function
  | Stored_resolution _ -> None
  | Approved_replay { execution; _ } -> Some execution

let plain_model_message text =
  { text; resolution_blocks = []; resolutions = []; replay_evidence = []
  ; instruction_resolutions = []; approval_input_bindings = Ok [] }

(* One fragment after the original input. [text] and [resolution_blocks]
   hold the same fragment value, so a structured input that already carries
   the original appends the fragment, never the original a second time. *)
let resolved_model_message ~user_message fragment =
  { (plain_model_message (String.concat "\n" [ user_message; ""; fragment ])) with
    resolution_blocks = [ Agent_core.Types.Text fragment ] }

let replay_evidence_effect_to_string = function
  | Evidence_applied -> "applied"
  | Evidence_applied_with_warning -> "applied_with_warning"
  | Evidence_failed -> "failed"
  | Evidence_indeterminate -> "indeterminate"
;;

let replay_evidence_json ?(include_journal = true) evidence =
  let payload_field =
    match evidence.effect_kind with
    | Evidence_applied -> "untrusted_tool_output_ref"
    | Evidence_applied_with_warning | Evidence_failed | Evidence_indeterminate ->
      "detail_ref"
  in
  `Assoc
    ([ "approval_id", `String evidence.approval_id
    ; "operation", `String evidence.operation
    ; "effect", `String (replay_evidence_effect_to_string evidence.effect_kind)
    ; ( payload_field
      , Tool_output.normalized_artifact_ref_to_json evidence.artifact_ref )
    ] @ if include_journal then
      [ "replay_journal", `String (replay_journal_to_string evidence.journal) ] else [])
  |> Yojson.Safe.to_string
;;

let replay_evidence_fragment ?(include_journal = true) evidence =
  let key =
    match evidence.effect_kind with
    | Evidence_applied -> Prompt_names.keeper_gate_replay_evidence_applied
    | Evidence_applied_with_warning ->
      Prompt_names.keeper_gate_replay_evidence_applied_with_warning
    | Evidence_failed -> Prompt_names.keeper_gate_replay_evidence_failed
    | Evidence_indeterminate -> Prompt_names.keeper_gate_replay_evidence_indeterminate
  in
  let evidence_json = replay_evidence_json ~include_journal evidence in
  render_gate_replay_prompt key [ "evidence_json", evidence_json ] ~fallback:evidence_json
  |> Inference_utils.sanitize_text_utf8
;;

let canonical_evidence_fingerprint evidence =
  payload_fingerprint (replay_evidence_json ~include_journal:false evidence)
;;

let replay_artifact_block evidence =
  Agent_core.Types.Text
    (Tool_output.encode_for_agent_core (Tool_output.Stored evidence.artifact_ref))
;;

let approval_input evidence =
  let fingerprint = canonical_evidence_fingerprint evidence in
  match Keeper_approval_input_admission.identity
          ~approval_id:evidence.approval_id ~evidence_fingerprint:fingerprint with
  | Error _ as error -> error
  | Ok identity ->
    Ok (identity, Agent_core.Types.make_message ~origin:Recovery_instruction ~role:User
          [Text (replay_evidence_fragment ~include_journal:false evidence);
           replay_artifact_block evidence])
;;

let canonical_replay_evidence_fragment evidence =
  replay_evidence_fragment evidence
;;

let replay_model_message
      ~approval_id
      ~user_message
      ~operation
      ~effect_kind
      ~journal
      artifact_ref
  =
  let artifact_ref = replay_artifact_identity artifact_ref in
  let replay_evidence =
    { approval_id; operation; effect_kind; journal; artifact_ref }
  in
  { (resolved_model_message ~user_message
       (canonical_replay_evidence_fragment replay_evidence))
    with replay_evidence = [ replay_evidence ]
       ; resolution_blocks =
           [ Agent_core.Types.Text (canonical_replay_evidence_fragment replay_evidence)
           ; replay_artifact_block replay_evidence ] }
;;

let append_model_evidence ~approval_id ~user_message = function
  | Not_applicable -> plain_model_message user_message
  | Applied { operation; output_ref; journal } ->
    replay_model_message
      ~approval_id
      ~user_message
      ~operation
      ~effect_kind:Evidence_applied
      ~journal
      output_ref
  | Applied_with_warning { operation; detail_ref; journal } ->
    replay_model_message
      ~approval_id
      ~user_message
      ~operation
      ~effect_kind:Evidence_applied_with_warning
      ~journal
      detail_ref
  | Failed { operation; detail_ref; journal } ->
    replay_model_message
      ~approval_id
      ~user_message
      ~operation
      ~effect_kind:Evidence_failed
      ~journal
      detail_ref
  | Indeterminate { operation; detail_ref; journal } ->
    replay_model_message
      ~approval_id
      ~user_message
      ~operation
      ~effect_kind:Evidence_indeterminate
      ~journal
      detail_ref
  | Repair_required { operation; stage; detail } ->
    let repair_fragment =
      render_gate_replay_prompt
        Prompt_names.keeper_gate_replay_repair_required
        [ "approval_id", approval_id
        ; "operation", operation
        ; "stage", repair_stage_to_string stage
        ; "detail_sha256", payload_fingerprint detail
        ]
        ~fallback:
          (String.concat
             "\n"
             [ Printf.sprintf "- approval_id: %s" approval_id
             ; Printf.sprintf "- operation: %s" operation
             ; Printf.sprintf "- stage: %s" (repair_stage_to_string stage)
             ; Printf.sprintf "- detail_sha256: %s" (payload_fingerprint detail)
             ])
    in
    resolved_model_message ~user_message repair_fragment
  | Resolution_absent { absence } ->
    let store = Keeper_approval_queue_result.resolution_absence_to_string absence in
    let absent_fragment =
      render_gate_replay_prompt
        Prompt_names.keeper_gate_replay_resolution_absent
        [ "approval_id", approval_id; "store", store ]
        ~fallback:
          (String.concat
             "\n"
             [ Printf.sprintf "- approval_id: %s" approval_id
             ; Printf.sprintf "- store: %s" store
             ; "- state: no durable resolution to replay; not retried"
             ])
    in
    resolved_model_message ~user_message absent_fragment
;;

let append_model_evidence_block evidence blocks =
  blocks
  @ [ Agent_core.Types.Text (canonical_replay_evidence_fragment evidence)
    ; replay_artifact_block evidence ]
;;

let project_model_inputs ~base_path:_ evidence messages =
  let module Approval_ids = Set.Make (String) in
  let invalid detail = Error (Agent_core.Error.Internal detail) in
  let rec prepare seen reversed = function
    | [] -> Ok (List.rev reversed)
    | evidence :: rest ->
      if Approval_ids.mem evidence.approval_id seen
      then invalid "duplicate approval in ordered Gate evidence"
      else
        match approval_input evidence with
        | Error error -> invalid (Keeper_approval_input_admission.error_to_string error)
        | Ok (identity, message) ->
          prepare (Approval_ids.add evidence.approval_id seen)
            ((evidence.approval_id, identity, message) :: reversed) rest
  in
  match prepare Approval_ids.empty [] evidence with
  | Error _ as error -> error
  | Ok inputs ->
    let matches current (_, identity, message) =
      Keeper_approval_input_admission.contains ~identity ~message [ current ] in
    let rec before approval_id reversed = function
      | [] -> invalid "duplicate or reversed surviving Gate evidence"
      | (id, _, message) :: rest ->
        if String.equal id approval_id then Ok (reversed, rest)
        else before approval_id (message :: reversed) rest in
    let rec restore remaining reversed = function
      | [] ->
        let suffix = List.map (fun (_, _, message) -> message) remaining in
        Ok (List.rev_append reversed suffix)
      | current :: rest ->
        match List.find_opt (matches current) inputs with
        | None -> restore remaining (current :: reversed) rest
        | Some (approval_id, _, _) ->
          (match before approval_id reversed remaining with
           | Error _ as error -> error
           | Ok (reversed, remaining) ->
             restore remaining (current :: reversed) rest)
    in
    restore inputs [] messages
;;

let project_model_input ~base_path evidence messages =
  project_model_inputs ~base_path [ evidence ] messages
;;

let approved_resolution_fragment ~approval_id ~tool_name ~input =
  match replayable_of_operation tool_name with
  | Some _ ->
    render_gate_replay_prompt
      Prompt_names.keeper_gate_replay_resolution_without_replay_outcome
      [ "approval_id", approval_id; "operation", tool_name ]
      ~fallback:
        (String.concat
           "\n"
           [ Printf.sprintf "- approval_id: %s" approval_id
           ; Printf.sprintf "- operation: %s" tool_name
           ])
  | None when Keeper_gate_types.is_scoped_review tool_name ->
    (* The host cannot run this call itself. Its approval is spent only when
       the Keeper makes the call in the turn it woke. *)
    let reviewed_call = Yojson.Safe.to_string input in
    render_gate_replay_prompt
      Prompt_names.keeper_gate_replay_resolution_reviewed_call
      [ "approval_id", approval_id; "reviewed_call", reviewed_call ]
      ~fallback:
        (String.concat
           "\n"
           [ Printf.sprintf "- approval_id: %s" approval_id
           ; "- decision: approved, not run yet"
           ; reviewed_call
           ])
  | None ->
    let exact_input = Yojson.Safe.to_string input in
    render_gate_replay_prompt
      Prompt_names.keeper_gate_replay_resolution_exact_input
      [ "approval_id", approval_id
      ; "operation", tool_name
      ; "exact_input", exact_input
      ]
      ~fallback:
        (String.concat
           "\n"
           [ Printf.sprintf "- approval_id: %s" approval_id
           ; Printf.sprintf "- operation: %s" tool_name
           ; exact_input
           ])
;;

let approved_resolution_message ~approval_id ~tool_name ~input ~user_message =
  String.concat
    "\n"
    [ user_message; ""; approved_resolution_fragment ~approval_id ~tool_name ~input ]
;;

let message_for_stored_resolution ~base_path ~user_message = function
  | Some
      ({ Keeper_event_queue.approval_id
      ; decision = Keeper_event_queue.Hitl_approved
      ; _
      } as resolution) ->
    (match
       Keeper_approval_queue.approved_resolution_delivery
         ~base_path
         ~id:approval_id
     with
     | Ok
         { request
         ; state = Keeper_approval_queue_result.Resolution_unconsumed
         ; replay_outcome = None
         } ->
       let message = resolved_model_message ~user_message
         (approved_resolution_fragment
            ~approval_id
            ~tool_name:request.tool_name
            ~input:request.input) in
       { message with instruction_resolutions = [ resolution ] }
     | Ok
         { request
         ; state = Keeper_approval_queue_result.Resolution_consumed
         ; replay_outcome = Some replay_outcome
         } ->
       Log.Keeper.info
         "approved Gate replay result already durable approval=%s"
         approval_id;
       durable_replay_outcome
         ~base_path
         ~operation:request.tool_name
         ~journal:Replay_journal_already_recorded
         replay_outcome
       |> append_model_evidence ~approval_id ~user_message
     | Ok { request; state = Keeper_approval_queue_result.Resolution_consumed
          ; replay_outcome = None } when Keeper_gate_types.is_scoped_review request.tool_name ->
       (* Retiring a review records no tool outcome and grants no new call. *)
       plain_model_message user_message
     | Ok
         { request
         ; state = Keeper_approval_queue_result.Resolution_consumed
         ; replay_outcome = None
         } ->
       Log.Keeper.error
         "approved Gate grant consumed without replay result approval=%s operation=%s"
         approval_id
         request.tool_name;
       resolved_model_message ~user_message
         (render_gate_replay_prompt
            Prompt_names.keeper_gate_replay_resolution_consumed_without_outcome
            [ "approval_id", approval_id; "operation", request.tool_name ]
            ~fallback:
              (String.concat
                 "\n"
                 [ Printf.sprintf "- approval_id: %s" approval_id
                 ; Printf.sprintf "- operation: %s" request.tool_name
                 ; "- state: authorization consumed, replay outcome unavailable"
                 ]))
     | Ok
         { state = Keeper_approval_queue_result.Resolution_unconsumed
         ; replay_outcome = Some _
         ; _
         } ->
       Log.Keeper.error
         "approved Gate replay result exists before grant consumption approval=%s"
         approval_id;
       resolved_model_message ~user_message
         (render_gate_replay_prompt
            Prompt_names.keeper_gate_replay_resolution_invalid_replay_state
            [ "approval_id", approval_id ]
            ~fallback:
              (Printf.sprintf
                 "- approval_id: %s\n- state: invalid durable replay state"
                 approval_id))
     | Error error ->
       Log.Keeper.error
         "approved Gate request unavailable approval=%s: %s"
         approval_id
         (Keeper_approval_queue_result.grant_error_to_string error);
       resolved_model_message ~user_message
         (render_gate_replay_prompt
            Prompt_names.keeper_gate_replay_resolution_journal_unreadable
            [ "approval_id", approval_id ]
            ~fallback:(Printf.sprintf "- approval_id: %s" approval_id)))
  | Some
      ({ Keeper_event_queue.approval_id
       ; decision = Keeper_event_queue.Hitl_rejected rationale
       ; _
       } as resolution) ->
    let message = resolved_model_message ~user_message
      (render_gate_replay_prompt
         Prompt_names.keeper_gate_replay_resolution_rejected
         [ "approval_id", approval_id; "rationale", rationale ]
         ~fallback:
           (String.concat
              "\n"
              [ Printf.sprintf "- approval_id: %s" approval_id
              ; "- decision: rejected"
              ; Printf.sprintf "- rationale: %s" rationale
              ])) in
    { message with instruction_resolutions = [ resolution ] }
  | None -> plain_model_message user_message
;;

let binding_for_fragment ~(resolution : Keeper_event_queue.hitl_resolution) fragment =
  let input = match fragment.replay_evidence with
    | [] -> Ok ("resolution_fragment", payload_fingerprint fragment.text)
    | [ evidence ] when String.equal evidence.approval_id resolution.approval_id ->
      Ok ("canonical_replay_evidence", canonical_evidence_fingerprint evidence)
    | [ _ ] -> Error "prepared Gate evidence belongs to another approval"
    | _ :: _ :: _ -> Error "one resolution produced multiple canonical evidence inputs" in
  Result.bind input (fun (input_kind, input_fingerprint) ->
    let decision = match resolution.decision with
      | Keeper_event_queue.Hitl_approved -> `String "approved"
      | Keeper_event_queue.Hitl_rejected rationale -> `Assoc [ "rejected", `String rationale ] in
    let source = `Assoc
      [ "approval_id", `String resolution.approval_id; "decision", decision
      ; "channel", Keeper_continuation_channel.to_yojson resolution.channel
      ; "input_kind", `String input_kind; "input_fingerprint", `String input_fingerprint ] in
    Keeper_chat_delivery_identity.approval_input_binding
      ~approval_id:resolution.approval_id
      ~input_fingerprint:(payload_fingerprint (Yojson.Safe.to_string source)))
;;

let bind_model_fragment ~resolution fragment =
  { fragment with resolutions = [ resolution ]
  ; approval_input_bindings =
      binding_for_fragment ~resolution fragment |> Result.map (fun binding -> [ binding ]) }
;;

let user_message_with_hitl_resolution ~base_path ~user_message = function
  | None -> plain_model_message user_message
  | Some resolution ->
    let fragment = message_for_stored_resolution ~base_path ~user_message:"" (Some resolution)
      |> bind_model_fragment ~resolution in
    { fragment with text = user_message ^ fragment.text }
;;

let compose_model_message
      ~base_path
      ~user_message
      ~inputs
  =
  let text, blocks_rev, resolutions_rev, evidence_rev, instructions_rev, bindings_rev =
    List.fold_left
      (fun (text, blocks_rev, resolutions_rev, evidence_rev, instructions_rev, bindings_rev) input ->
         let resolution =
           match input with
           | Stored_resolution resolution
           | Approved_replay { resolution; _ } -> resolution
         in
         let next =
           match input with
           | Stored_resolution resolution ->
             user_message_with_hitl_resolution
               ~base_path ~user_message:"" (Some resolution)
           | Approved_replay { resolution; execution = { outcome = Not_applicable; _ } } ->
             user_message_with_hitl_resolution
               ~base_path ~user_message:"" (Some resolution)
           | Approved_replay
               { resolution
               ; execution =
                   { outcome =
                       ( Applied _ | Applied_with_warning _ | Failed _
                       | Indeterminate _ | Repair_required _ | Resolution_absent _ ) as outcome
                   ; _ }
               } ->
             append_model_evidence
               ~approval_id:resolution.approval_id ~user_message:"" outcome
             |> bind_model_fragment ~resolution
         in
         text ^ next.text,
         List.rev_append next.resolution_blocks blocks_rev,
         resolution :: resolutions_rev,
         List.rev_append next.replay_evidence evidence_rev,
         List.rev_append next.instruction_resolutions instructions_rev,
         Result.bind bindings_rev (fun reversed ->
           Result.map (fun bindings -> List.rev_append bindings reversed)
             next.approval_input_bindings))
      (user_message, [], [], [], [], Ok []) inputs
  in
  let approval_input_bindings = Result.bind bindings_rev (fun reversed ->
    let bindings = List.rev reversed in
    match bindings with
    | [] -> Ok []
    | _ :: _ -> Keeper_chat_delivery_identity.validate_approval_input_bindings bindings
      |> Result.map (fun () -> bindings)) in
  { text
  ; resolution_blocks = List.rev blocks_rev
  ; resolutions = List.rev resolutions_rev
  ; replay_evidence = List.rev evidence_rev
  ; instruction_resolutions = List.rev instructions_rev
  ; approval_input_bindings
  }
;;

let connector_post_terminal_effect_receipt connector_post =
  Keeper_tool_execution.Surface_post_completed
    (Keeper_tool_in_process_runtime.connector_post_replay_target connector_post)
;;

let terminal_effect_receipt_of_durable_replay request replay_outcome =
  match
    replayable_of_operation request.Keeper_approval_queue_result.tool_name,
    replay_outcome
  with
  | ( Some Replay_connector_post
    , ( Keeper_approval_queue_result.Replay_applied _
      | Keeper_approval_queue_result.Replay_applied_with_warning _ ) ) ->
    Result.map
      (fun connector_post ->
         Some (connector_post_terminal_effect_receipt connector_post))
      (connector_post_of_gate_input request.input)
  | ( ( Some Replay_write
      | Some Replay_execute
      | Some Replay_network_read
      | Some Replay_connector_reaction
      | Some Replay_connector_thread
      | Some Replay_connector_slack_session
      | Some Replay_identity
      | Some Replay_voice_speak
      | Some Replay_media_read
      | Some Replay_code_query
      | None )
    , _ )
  | Some Replay_connector_post,
    ( Keeper_approval_queue_result.Replay_failed _
    | Keeper_approval_queue_result.Replay_indeterminate _ ) ->
    Ok None
;;

let replay_approved_effect_with_receipt_using
      ~media_replayer
      ~(config : Workspace.config)
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~(publication_recovery :
          Keeper_publication_recovery_availability.turn_context)
      ~(turn_sandbox_factory : Keeper_sandbox_factory.t option)
      ~release_post
      ?continuation_channel
      ?gate_context
      ?identity_transports
      ~(grant : Keeper_gate.cycle_grant)
      ~approval_id
      ()
  =
  match
    Keeper_approval_queue.approved_resolution_delivery
      ~base_path:config.base_path
      ~id:approval_id
  with
  | Error error ->
    (match
       find_pending_repair
         ~base_path:config.base_path
         ~approval_id
     with
     | Some { operation; replay_effect; retained_artifacts; model_artifact; terminal_effect_receipt } ->
       replayed_outcome
         ~base_path:config.base_path
         ~approval_id
         ~operation
         ?terminal_effect_receipt
         ~retained_artifacts
         ?model_artifact
         replay_effect
     | None ->
       (match Keeper_approval_queue_result.resolution_absence_of_grant_error error with
        | Some absence ->
          (* The store has no resolution behind this id and will not grow one
             by being read again. The turn goes on with this told to the
             model; the queue entry is retired at intake
             ([Keeper_heartbeat_stimulus_intake.reconcile_spent_selection]). *)
          replay_execution (Resolution_absent { absence })
        | None ->
          replay_execution
            (Repair_required
               { operation = "unknown"
               ; detail = Keeper_approval_queue_result.grant_error_to_string error
               ; stage = Resolution_lookup
               })))
  | Ok
      { request
      ; state = Keeper_approval_queue_result.Resolution_consumed
      ; replay_outcome = Some replay_outcome
      } ->
    forget_pending_repair ~base_path:config.base_path ~approval_id;
    (match terminal_effect_receipt_of_durable_replay request replay_outcome with
     | Error detail ->
       replay_execution
         (Repair_required
            { operation = request.tool_name
            ; stage = Request_decode
            ; detail
            })
     | Ok terminal_effect_receipt ->
       durable_replay_execution
         ~base_path:config.base_path
         ~operation:request.tool_name
         ~journal:Replay_journal_already_recorded
         ?terminal_effect_receipt
         replay_outcome)
  | Ok { request; state = Keeper_approval_queue_result.Resolution_consumed
       ; replay_outcome = None } when Keeper_gate_types.is_scoped_review request.tool_name ->
    replay_execution Not_applicable
  | Ok
      { request
      ; state = Keeper_approval_queue_result.Resolution_consumed
      ; replay_outcome = None
      } ->
    (match
       find_pending_repair
         ~base_path:config.base_path
         ~approval_id
     with
     | Some { operation; replay_effect; retained_artifacts; model_artifact; terminal_effect_receipt } ->
       replayed_outcome
         ~base_path:config.base_path
         ~approval_id
         ~operation
         ?terminal_effect_receipt
         ~retained_artifacts
         ?model_artifact
         replay_effect
     | None ->
       let unknown () =
         replayed_outcome
           ~base_path:config.base_path
           ~approval_id
           ~operation:request.tool_name
           (Effect_indeterminate
              (render_gate_replay_prompt
                 Prompt_names.keeper_gate_replay_replay_outcome_missing_after_restart
                 []
                 ~fallback:"replay_outcome_missing_after_restart"))
       in
       (match replayable_of_operation request.tool_name with
        | Some Replay_media_read ->
          (* The grant was already spent. Only original-owned reply/transport
             evidence may repair this result; no factory or invocation port
             is supplied to this observation. *)
          (match Keeper_media_reading_producer.recover_reply
              ~config ~meta ~approval_id ~input:request.input with
           | Error error ->
             replay_execution
               (Repair_required
                  { operation = media_read_operation
                  ; stage = Evidence_retrieval
                  ; detail = Keeper_media_reading_producer.error_to_string error
                  })
           | Ok None -> unknown ()
           | Ok (Some execution) ->
             replayed_outcome ~base_path:config.base_path ~approval_id
               ~operation:media_read_operation
               ~retained_artifacts:execution.Keeper_tool_execution.retained_artifacts
               (summarize_execution ~operation:media_read_operation execution))
        | Some (Replay_write | Replay_execute | Replay_network_read
          | Replay_connector_post | Replay_connector_reaction | Replay_connector_thread
          | Replay_connector_slack_session
          | Replay_identity | Replay_voice_speak | Replay_code_query)
        | None -> unknown ()))
  | Ok
      { request
      ; state = Keeper_approval_queue_result.Resolution_unconsumed
      ; replay_outcome = Some _
      } ->
    replay_execution
      (Repair_required
         { operation = request.tool_name
         ; stage = Invalid_resolution_state
         ; detail =
             render_gate_replay_prompt
               Prompt_names.keeper_gate_replay_replay_outcome_before_consumption
               []
               ~fallback:"replay_outcome_before_consumption"
         })
  | Ok
      { request
      ; state = Keeper_approval_queue_result.Resolution_unconsumed
      ; replay_outcome = None
      } ->
    let settle_effect =
      settle_replay_effect
        ~base_path:config.base_path
        ~approval_id
        ~request
    in
    let run_effect ?terminal_effect_receipt operation run =
      let execution =
        try Ok (run ()) with
        | Eio.Cancel.Cancelled _ as exn -> raise exn
        | exn ->
          Error
            (render_gate_replay_prompt
               Prompt_names.keeper_gate_replay_replay_effect_raised
               [ "detail", Printexc.to_string exn ]
               ~fallback:(Printexc.to_string exn))
      in
      match execution with
      | Error detail ->
        settle_effect
          ?terminal_effect_receipt
          ~operation
          (Effect_indeterminate detail)
      | Ok execution ->
        settle_effect
          ?terminal_effect_receipt
          ~operation
          ~retained_artifacts:execution.Keeper_tool_execution.retained_artifacts
          ?model_artifact:execution.model_artifact
          (summarize_execution ~operation execution)
    in
    let replay ?terminal_effect_receipt_of_args operation decode run =
      match decode request.input with
      | Error detail ->
        replay_execution
          (Repair_required { operation; stage = Request_decode; detail })
      | Ok args ->
        let terminal_effect_receipt =
          Option.map
            (fun make_receipt -> make_receipt args)
            terminal_effect_receipt_of_args
        in
        run_effect ?terminal_effect_receipt operation (fun () -> run args)
    in
    (match find_pending_repair ~base_path:config.base_path ~approval_id with
     | Some { operation; replay_effect; retained_artifacts; model_artifact; terminal_effect_receipt } ->
       settle_effect ?terminal_effect_receipt ~retained_artifacts ?model_artifact ~operation replay_effect
     | None ->
       (match replayable_of_operation request.tool_name with
     | None -> replay_execution Not_applicable
     | Some Replay_write ->
       replay write_operation write_args_of_gate_input (fun args ->
         Keeper_tool_filesystem_runtime.handle_file_write_with_outcome
           ~turn_sandbox_factory
           ~config
           ~meta
           ~publication_recovery
           ?continuation_channel
           ?gate_context
           ~gate_grant:grant
           ~replay_gate_input:request.input
           ~args
           ())
     | Some Replay_execute ->
       let run_execute ?defer gate_grant args =
         Keeper_tool_execute_runtime.handle_tool_execute_with_outcome
           ~turn_sandbox_factory
           ~config
           ~meta
           ?continuation_channel
           ?gate_context
           ~gate_grant
           ~replay_gate_input:request.input
           ?defer
           (* The host replays; there is no turn here, so no descriptor can be
              looked up and no tool dispatched. The line is refused rather
              than run as a host program of that name (#32730). *)
           ~shell_ir_rewrite:Keeper_shell_tool_command.refuse_reserved_command
           (* No turn means no lane to resolve, so the descriptor's own
              projection stands, as [Keeper_tool_runtime.result_projection_for]
              does for a caller that resolved none. *)
           ~result_projection:Tool_output.default_model_projection
           ~args
           ()
       in
       (match execute_args_of_gate_input request.input with
        | Error detail ->
          replay_execution
            (Repair_required
               { operation = execute_operation; stage = Request_decode; detail })
        | Ok args when not (Keeper_tool_execute_typed_input.requests_background args) ->
          run_effect execute_operation (fun () -> run_execute grant args)
        | Ok args ->
          (* A run the Keeper asked to run in the background starts in the
             background here too, so it does not hold this turn until it
             ends. Its Gate decision runs later on the worker, after this
             replay has settled the approval, so the approval is consumed
             first and the worker is handed that consumption. A refusal
             starts nothing; settling retires the approval as the
             pre-effect failures above do. The consumption runs inside
             [run_effect], as the foreground consumption does, so a raise
             after it settles as indeterminate. *)
          run_effect execute_operation (fun () ->
            match
              Keeper_gate.carry_committed_cycle_grant
                grant
                ~base_path:config.base_path
                ~keeper_name:request.keeper_name
                ~operation:request.tool_name
                ~input:request.input
                ?turn_id:
                  (Option.bind gate_context (fun current ->
                     (current () : Keeper_gate.causal_context).turn_id))
                ?task_id:(Option.map Keeper_id.Task_id.to_string meta.current_task_id)
                ()
            with
            | Error refusal ->
              let class_ =
                match refusal with
                | Keeper_gate.Carried_grant_unavailable _ -> Tool_result.Dependency_unavailable
                | Keeper_gate.Carried_grant_already_consumed
                | Keeper_gate.Carried_grant_not_matching -> Tool_result.Policy_rejection
              in
              let reason = Keeper_gate.carried_grant_refusal_to_string refusal in
              Keeper_tool_execution.failure
                ~class_
                ~effect_disposition:Tool_result.Proven_pre_effect
                (render_gate_replay_prompt
                   Prompt_names.keeper_gate_replay_background_start_not_authorized
                   [ "reason", reason ]
                   ~fallback:reason)
            | Ok carried ->
              run_execute
                ~defer:
                  (Keeper_execute_background.defer
                     ?continuation_channel
                     ~made_in:
                       (Option.bind gate_context (fun current ->
                          (current () : Keeper_gate.causal_context).origin.turn_ref))
                     ~config
                     ~meta
                     ~args)
                carried
                args))
     | Some Replay_network_read ->
       (match network_read_of_gate_input request.input with
        | Error detail ->
          replay_execution
            (Repair_required
               { operation = network_read_operation
               ; stage = Request_decode
               ; detail
               })
        | Ok (Keeper_tool_in_process_runtime.Replay_web_search args) ->
          run_effect network_read_operation (fun () ->
            Keeper_tool_in_process_runtime.handle_web_search_with_outcome
              ~config
              ~meta
              ?continuation_channel
              ?gate_context
              ~gate_grant:grant
              ~args
              ())
        | Ok (Keeper_tool_in_process_runtime.Replay_web_fetch args) ->
          run_effect network_read_operation (fun () ->
            Keeper_tool_in_process_runtime.handle_web_fetch_with_outcome
              ~config
              ~meta
              ?continuation_channel
              ?gate_context
              ~gate_grant:grant
              ~args
              ()))
     | Some Replay_connector_post ->
       replay
         ~terminal_effect_receipt_of_args:connector_post_terminal_effect_receipt
         connector_post_operation
         connector_post_of_gate_input
         (fun connector_post ->
            Keeper_tool_in_process_runtime.replay_connector_post_with_outcome
              ~config
              ~meta
              ~release_post
              ?continuation_channel
              ?gate_context
              ~gate_grant:grant
              connector_post)
     | Some Replay_connector_reaction ->
       replay connector_reaction_operation connector_reaction_of_gate_input
         (fun reaction ->
            Keeper_tool_in_process_runtime.replay_connector_reaction_with_outcome
              ~config
              ~meta
              ?continuation_channel
              ?gate_context
              ~gate_grant:grant
              reaction)
     | Some Replay_connector_thread ->
       replay connector_thread_operation connector_thread_of_gate_input
         (fun thread ->
            Keeper_tool_in_process_runtime.replay_connector_thread_with_outcome
              ~config
              ~meta
              ~release_post
              ?continuation_channel
              ?gate_context
              ~gate_grant:grant
              thread)
     | Some Replay_connector_slack_session ->
       replay connector_slack_session_operation connector_slack_session_of_gate_input
         (fun session_control ->
            Keeper_tool_in_process_runtime.replay_connector_slack_session_with_outcome
              ~config
              ~meta
              ~release_post
              ?continuation_channel
              ?gate_context
              ~gate_grant:grant
              session_control)
     | Some Replay_identity ->
       replay identity_operation identity_of_gate_input (fun call ->
         Keeper_identity_gate.replay_call_with_outcome
           ?transports:identity_transports
           ~config
           ~meta
           ?continuation_channel
           ?gate_context
           ~gate_grant:grant
           call)
     | Some Replay_media_read ->
       let repair detail = replay_execution
           (Repair_required {operation=media_read_operation;stage=Evidence_storage;detail}) in
       (* A received reply can already be durable when its publication ACK or
          later receipt retention fails. Do not replace that recoverable
          original with a terminal indeterminate Gate result. *)
       (match media_replayer ~grant ~approval_id ~input:request.input with
        | Error error -> repair (Keeper_media_reading_producer.error_to_string error)
        | Ok execution ->
          settle_effect ~operation:media_read_operation
            ~retained_artifacts:execution.Keeper_tool_execution.retained_artifacts
            (summarize_execution ~operation:media_read_operation execution)
        | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
        | exception exn -> repair (Printexc.to_string exn))
     | Some Replay_voice_speak ->
       (* The approved input is the tool call verbatim — speak takes the
          descriptor JSON itself, so replay passes it through unchanged and
          [summarize_execution] treats any Deferred it meets (input drifted
          from what was approved) as not-applied. *)
       replay voice_speak_operation (fun input -> Ok input) (fun args ->
         Keeper_tool_in_process_runtime.handle_voice_with_outcome
           ~config
           ~meta
           ?continuation_channel
           ?gate_context
           ~gate_grant:grant
           ~name:voice_speak_operation
           ~args
           ())
     | Some Replay_code_query ->
       (* The stored input holds the call and what it was about to run. The
          call is asked again with the one-shot grant; the Gate admits it only
          if the server and root it resolves to now are the ones approved, so
          a changed server or root is parked again rather than run. *)
       replay code_query_operation Keeper_tool_code_query.call_of_gate_input (fun args ->
         Keeper_tool_in_process_runtime.handle_keeper_code_query_with_outcome
           ~turn_sandbox_factory
           ~config
           ~meta
           ?continuation_channel
           ?gate_context
           ~gate_grant:grant
           ~name:code_query_operation
           ~args
           ())))
;;

let replay_approved_effect_with_receipt
    ~config ~meta ~publication_recovery ~turn_sandbox_factory ~release_post
    ?continuation_channel ?gate_context ?identity_transports ~grant ~approval_id () =
  replay_approved_effect_with_receipt_using
    ~media_replayer:(Keeper_media_reading_producer.replay ~config ~meta ~turn_sandbox_factory)
    ~config ~meta ~publication_recovery ~turn_sandbox_factory ~release_post
    ?continuation_channel ?gate_context ?identity_transports ~grant ~approval_id ()
;;

let replay_approved_effect
      ~config
      ~meta
      ~publication_recovery
      ~turn_sandbox_factory
      ~release_post
      ?continuation_channel
      ?gate_context
      ~grant
      ~approval_id
      ()
  =
  (replay_approved_effect_with_receipt
     ~config
     ~meta
     ~publication_recovery
     ~turn_sandbox_factory
     ~release_post
     ?continuation_channel
     ?gate_context
     ~grant
     ~approval_id
     ())
    .outcome
;;

let replay_resolution_inputs ~config ~meta ~publication_recovery
    ~turn_sandbox_factory ~release_post ?gate_context batch =
  let resolutions = Keeper_hitl_resolution_batch.resolutions batch in
  let multiple = match resolutions with [] | [ _ ] -> false | _ :: _ :: _ -> true in
  let check_nonterminal execution =
    if not multiple then execution
    else
      match execution.outcome, execution.terminal_effect_receipt with
      | Repair_required _, _
      | (Applied _ | Applied_with_warning _ | Failed _ | Indeterminate _), None -> execution
      | (Not_applicable | Resolution_absent _), _
      | (Applied _ | Applied_with_warning _ | Failed _ | Indeterminate _), Some _ ->
        { execution with outcome = Repair_required
            { operation = "HITL cohort continuation"; stage = Invalid_resolution_state
            ; detail = "A nonterminal host replay cohort produced an incompatible continuation"
            } }
  in
  let rec replay reversed = function
    | [] -> List.rev reversed
    | (resolution : Keeper_event_queue.hitl_resolution) :: rest ->
      let input = match resolution.decision with
        | Keeper_event_queue.Hitl_rejected _ -> Stored_resolution resolution
        | Keeper_event_queue.Hitl_approved ->
          let execution = match Keeper_gate.cycle_grant_of_resolution resolution with
            | Some grant ->
              replay_approved_effect_with_receipt
                ~config ~meta ~publication_recovery ~turn_sandbox_factory ~release_post
                ~continuation_channel:resolution.channel ?gate_context
                ~grant ~approval_id:resolution.approval_id ()
              |> check_nonterminal
            | None -> replay_execution (Repair_required
                { operation = "HITL cohort continuation"; stage = Invalid_resolution_state
                ; detail = "Approved resolution has no exact cycle grant" }) in
          (match execution.outcome with
           | Not_applicable -> ()
           | Applied _ -> Log.Keeper.info "gate replay approval=%s %s"
               resolution.approval_id (outcome_to_string execution.outcome)
           | Resolution_absent _ -> Log.Keeper.warn "gate replay approval=%s %s"
               resolution.approval_id (outcome_to_string execution.outcome)
           | Applied_with_warning _ | Failed _ | Indeterminate _ | Repair_required _ ->
             Log.Keeper.error "gate replay approval=%s %s"
               resolution.approval_id (outcome_to_string execution.outcome));
          Approved_replay { resolution; execution }
      in
      let reversed = input :: reversed in
      match input_replay_execution input with
      | Some { outcome = Repair_required _; _ } -> List.rev reversed
      | None
      | Some { outcome = (Not_applicable | Applied _ | Applied_with_warning _
                        | Failed _ | Indeterminate _ | Resolution_absent _); _ } ->
        replay reversed rest
  in
  match Keeper_hitl_resolution_batch.validate_scope
    ~base_path:config.Workspace.base_path ~keeper_name:meta.Keeper_meta_contract.name batch with
  | Ok () -> replay [] resolutions
  | Error error ->
    (* A scope error is possible only for an opaque cohort, whose members
       were all approved at construction. No grant or effect is touched. *)
    match resolutions with
    | [] -> []
    | resolution :: _ ->
      [ Approved_replay
          { resolution
          ; execution = replay_execution (Repair_required
              { operation = "HITL cohort continuation"; stage = Invalid_resolution_state
              ; detail = Keeper_hitl_resolution_batch.join_error_to_string error })
          } ]
;;

module For_testing = struct
  let replay_media_with_receipt ~media_replayer ~config ~meta ~publication_recovery
      ~turn_sandbox_factory ~grant ~approval_id () =
    replay_approved_effect_with_receipt_using ~media_replayer ~config ~meta
      ~publication_recovery ~turn_sandbox_factory
      ~release_post:(fun _ ~draft:_ -> Ok ()) ~grant ~approval_id ()

  let persist_replay_artifact = persist_replay_artifact

  let settle_pre_effect_failure ~base_path ~approval_id ~operation ~detail =
    match
      Keeper_approval_queue.approved_resolution_delivery
        ~base_path
        ~id:approval_id
    with
    | Ok
        { request
        ; state = Keeper_approval_queue_result.Resolution_unconsumed
        ; replay_outcome = None
        } ->
      Ok
        (settle_replay_effect
           ~base_path
           ~approval_id
           ~request
           ~operation
           (Effect_failed detail))
    | Ok
        { state = Keeper_approval_queue_result.Resolution_unconsumed
        ; replay_outcome = Some _
        ; _
        }
    | Ok { state = Keeper_approval_queue_result.Resolution_consumed; _ } ->
      Error "invalid_state"
    | Error error -> Error (Keeper_approval_queue_result.grant_error_to_string error)
  ;;

  let with_replay_evidence_persister persist f =
    let previous =
      Atomic.exchange replay_evidence_persister_override (Some persist)
    in
    Fun.protect
      ~finally:(fun () ->
        Atomic.set replay_evidence_persister_override previous)
      f
  ;;
end
