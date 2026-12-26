type replay_journal =
  | Replay_journal_recorded
  | Replay_journal_already_recorded

type repair_stage =
  | Resolution_lookup
  | Evidence_storage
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
  | Evidence_storage -> "evidence_storage"
  | Replay_journal -> "replay_journal"
  | Stale_grant_retirement -> "stale_grant_retirement"
  | Invalid_resolution_state -> "invalid_resolution_state"
;;

let replay_journal_to_string = function
  | Replay_journal_recorded -> "recorded"
  | Replay_journal_already_recorded -> "already_recorded"
;;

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
      (Agent_core_sha256.hex payload)
      (Agent_core_sha256.hex detail);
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
   and falls back to the bare data, never to prose written here. *)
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

let outcome_to_string = function
  | Not_applicable -> "not_applicable"
  | Applied { operation; output_ref; journal } ->
    Printf.sprintf
      "applied operation=%s journal=%s output_bytes=%d output_sha256=%s"
      operation
      (replay_journal_to_string journal)
      output_ref.Tool_output.bytes
      (Agent_core_sha256.to_hex output_ref.Tool_output.sha256)
  | Applied_with_warning { operation; detail_ref; journal } ->
    Printf.sprintf
      "applied_with_warning operation=%s journal=%s detail_bytes=%d detail_sha256=%s"
      operation
      (replay_journal_to_string journal)
      detail_ref.Tool_output.bytes
      (Agent_core_sha256.to_hex detail_ref.Tool_output.sha256)
  | Failed { operation; detail_ref; journal } ->
    Printf.sprintf
      "failed operation=%s journal=%s detail_bytes=%d detail_sha256=%s"
      operation
      (replay_journal_to_string journal)
      detail_ref.Tool_output.bytes
      (Agent_core_sha256.to_hex detail_ref.Tool_output.sha256)
  | Indeterminate { operation; detail_ref; journal } ->
    Printf.sprintf
      "indeterminate operation=%s journal=%s detail_bytes=%d detail_sha256=%s"
      operation
      (replay_journal_to_string journal)
      detail_ref.Tool_output.bytes
      (Agent_core_sha256.to_hex detail_ref.Tool_output.sha256)
  | Repair_required { operation; stage; detail } ->
    Printf.sprintf
      "repair_required operation=%s stage=%s detail_sha256=%s"
      operation
      (repair_stage_to_string stage)
      (Agent_core_sha256.hex detail)
  | Resolution_absent { absence } ->
    Printf.sprintf
      "resolution_absent store=%s"
      (Keeper_approval_queue_result.resolution_absence_to_string absence)
;;

(* An approved call, read back once from the input that the store holds. The
   producer owns both the argument schema and the effect encoding, so it owns
   the inversion. [start] says what each of these does, so an operation that
   the Gate promises to replay is one that this engine makes. *)
type call =
  | Write_file of Yojson.Safe.t
  | Execute of Yojson.Safe.t
  | Search_web of Yojson.Safe.t
  | Fetch_web of Yojson.Safe.t
  | Post of Keeper_connector_post_replay.connector_post_replay
  | React of Keeper_surface_reaction.reaction
  | Open_thread of Keeper_surface_thread.thread
  | Control_slack_session of Keeper_surface_slack_session.session_control
  | Call_identity of Keeper_identity_gate.replay_call
  | Speak of Yojson.Safe.t
  | Read_media of Yojson.Safe.t
  | Query_code of Yojson.Safe.t

type stored_call = (call, string) Approved_effect_laws.stored

let stored_call (replayable : Keeper_gate.replayable) input : stored_call =
  let read_back decode call =
    match decode input with
    | Ok its -> Approved_effect_laws.Readable (call its)
    | Error detail -> Approved_effect_laws.Unreadable detail
  in
  match replayable with
  | Replay_write ->
    read_back Keeper_tool_filesystem_runtime.replay_args_of_gate_input (fun args ->
      Write_file args)
  | Replay_execute ->
    read_back Keeper_tool_execute_runtime.replay_args_of_gate_input (fun args -> Execute args)
  | Replay_network_read ->
    read_back Keeper_tool_in_process_runtime.network_read_replay_of_gate_input (function
      | Keeper_tool_in_process_runtime.Replay_web_search args -> Search_web args
      | Keeper_tool_in_process_runtime.Replay_web_fetch args -> Fetch_web args)
  | Replay_connector_post ->
    read_back Keeper_connector_post_replay.connector_post_replay_of_gate_input (fun post ->
      Post post)
  | Replay_connector_reaction ->
    read_back Keeper_surface_reaction.of_gate_input (fun reaction -> React reaction)
  | Replay_connector_thread ->
    read_back Keeper_surface_thread.of_gate_input (fun thread -> Open_thread thread)
  | Replay_connector_slack_session ->
    read_back Keeper_surface_slack_session.of_gate_input (fun control ->
      Control_slack_session control)
  | Replay_identity ->
    read_back Keeper_identity_gate.replay_of_gate_input (fun call -> Call_identity call)
  | Replay_code_query ->
    read_back Keeper_tool_code_query.call_of_gate_input (fun args -> Query_code args)
  | Replay_voice_speak ->
    (* Speak is the one voice leaf the Gate authorizes: the spoken text leaves
       for a TTS endpoint, so its content stays judge-reviewed, and playback is
       not wall-clock bound, so a post-approval replay still lands. Listen is
       the opposite: its microphone window expires while the judge runs, so it
       never enters the Gate (see keeper_tool_voice_runtime.ml). The approved
       input is the tool call with its secrets masked. *)
    Readable (Speak input)
  | Replay_media_read ->
    (* The producer checks it against the original that it names. *)
    Readable (Read_media input)
;;

let maker_of_request (request : Keeper_approval_queue_result.approved_resolution_request)
  : stored_call Approved_effect_laws.maker
  =
  match Keeper_gate.maker_of_operation request.tool_name with
  | Host_makes replayable -> Host_makes (stored_call replayable request.input)
  | Keeper_makes -> Keeper_makes
;;

(* What was approved is done. The text is the output of the call, or what went
   wrong after it was done. *)
type ending =
  | Applied_as_asked of string
  | Applied_but of string

type replay_execution =
  { outcome : outcome
  ; terminal_effect_receipt :
      Keeper_tool_execution.terminal_effect_receipt option
  }

let replay_execution outcome = { outcome; terminal_effect_receipt = None }

let replay_artifact_identity artifact_ref =
  Tool_output.with_preview artifact_ref ""
;;

(* What a call ended with, until its result is written. *)
type ended =
  { call : (ending, string) Approved_effect_laws.outcome
  ; retained_artifacts : Tool_output.artifact_ref list
  ; model_artifact : Tool_output.artifact_ref option
  }

let ended call = { call; retained_artifacts = []; model_artifact = None }

let persist_replay_effect ~base_path { call; retained_artifacts; model_artifact } =
  let evidence artifact_ref : Keeper_approval_queue_result.replay_evidence =
    { artifact_ref = replay_artifact_identity artifact_ref
    ; retained_artifacts = List.map replay_artifact_identity retained_artifacts
    }
  in
  let persist payload = match model_artifact with
    | Some reference -> Ok reference
    | None -> persist_replay_evidence ~base_path payload in
  match call with
  | Ended (Applied_as_asked output) ->
    Result.map
      (fun output_ref ->
         Keeper_approval_queue_result.Replay_applied
           (evidence output_ref))
      (persist output)
  | Ended (Applied_but detail) ->
    Result.map
      (fun detail_ref ->
         Keeper_approval_queue_result.Replay_applied_with_warning
           (evidence detail_ref))
      (persist detail)
  | Not_started detail ->
    Result.map
      (fun detail_ref ->
         Keeper_approval_queue_result.Replay_failed
           (evidence detail_ref))
      (persist detail)
  | Unknown detail ->
    Result.map
      (fun detail_ref ->
         Keeper_approval_queue_result.Replay_indeterminate
           (evidence detail_ref))
      (persist detail)
;;

module Approval_map = Map.Make (String)

(* A Keeper turn already owns the per-Keeper admission mutex before replay
   setup. This map is not another execution owner: it retains a completed
   effect's exact result only while its durable evidence/journal is repaired. *)
let unwritten = Atomic.make Approval_map.empty

let unwritten_key ~base_path ~approval_id =
  base_path ^ "\000" ^ approval_id
;;

let rec update_unwritten update =
  let current = Atomic.get unwritten in
  let next = update current in
  if not (Atomic.compare_and_set unwritten current next)
  then update_unwritten update
;;

let remember_ended ~base_path ~approval_id (ended : ended) =
  let key = unwritten_key ~base_path ~approval_id in
  update_unwritten (Approval_map.add key ended)
;;

let forget_ended ~base_path ~approval_id =
  let key = unwritten_key ~base_path ~approval_id in
  update_unwritten (Approval_map.remove key)
;;

let find_ended ~base_path ~approval_id =
  Approval_map.find_opt
    (unwritten_key ~base_path ~approval_id)
    (Atomic.get unwritten)
;;

let call_of_execution ~operation (execution : Keeper_tool_execution.t)
  : (ending, string) Approved_effect_laws.outcome
  =
  match execution.disposition with
  | Tool_result.Completed _ -> Ended (Applied_as_asked execution.raw_output)
  | Tool_result.Deferred _ ->
    (* The re-derived canonical input no longer matches the approval — what
       the approval pinned is not what replay would act on now. The effect
       stays unapplied and its new request follows the ordinary Gate. *)
    Not_started
      (render_gate_replay_prompt
         Prompt_names.keeper_gate_replay_approval_input_drifted
         [ "operation", operation ]
         ~fallback:("approval_input_drifted operation=" ^ operation))
  | Tool_result.Failed _ ->
    (match execution.failure_effect_disposition with
     | Tool_result.Proven_pre_effect -> Not_started execution.raw_output
     | Tool_result.Proven_post_effect -> Ended (Applied_but execution.raw_output)
     | Tool_result.Effect_outcome_unknown -> Unknown execution.raw_output)
;;

let ended_of_execution ~operation (execution : Keeper_tool_execution.t) =
  { call = call_of_execution ~operation execution
  ; retained_artifacts = execution.retained_artifacts
  ; model_artifact = execution.model_artifact
  }
;;

(* Spends the approval unless it is spent, and says which it was. *)
let retire_stale_grant
      ~base_path
      ~approval_id
      (request : Keeper_approval_queue_result.approved_resolution_request)
  : (Approved_effect_laws.spend, string) result
  =
  match
    Keeper_approval_queue.consume_approved_resolution
      ~base_path
      ~id:approval_id
      ~keeper_name:request.keeper_name
      ~tool_name:request.tool_name
      ~input:request.input
  with
  | Ok (Keeper_approval_queue_result.Consumption_committed _) -> Ok Spent_by_this_write
  | Ok Keeper_approval_queue_result.Consumption_already_committed -> Ok Spent_before
  | Ok Keeper_approval_queue_result.Consumption_not_matching ->
    Error
      (render_gate_replay_prompt
         Prompt_names.keeper_gate_replay_approval_consumption_mismatch
         []
         ~fallback:"approval_consumption_mismatch")
  | Error error ->
    Error (Keeper_approval_queue_result.grant_error_to_string error)
;;

let journal_result ~base_path ~approval_id result =
  match
    Keeper_approval_queue.record_consumed_resolution_replay
      ~base_path
      ~id:approval_id
      ~outcome:result
  with
  | Ok Keeper_approval_queue_result.Replay_recorded -> Ok Replay_journal_recorded
  | Ok Keeper_approval_queue_result.Replay_already_recorded ->
    Ok Replay_journal_already_recorded
  | Error error -> Error (Keeper_approval_queue_result.grant_error_to_string error)
;;

let project_result_to_chat
      ~base_path
      ~approval_id
      ~(request : Keeper_approval_queue_result.approved_resolution_request)
      result
  =
  match
    Keeper_approval_queue.ensure_replay_chat_projection
      ~base_path
      ~keeper_name:request.keeper_name
      ~approval_id
      ~tool_name:(Some request.tool_name)
      ~outcome:result
  with
  | Ok () -> ()
  | Error detail ->
    Log.Keeper.warn
      ~keeper_name:request.keeper_name
      "approved Gate replay chat projection deferred approval=%s: %s"
      approval_id
      detail
;;

let outcome_of_result
      ~operation
      ~journal
      (result : Keeper_approval_queue_result.resolution_replay_outcome)
  =
  match result with
  | Replay_applied { artifact_ref = output_ref; _ } ->
    Applied { operation; output_ref; journal }
  | Replay_applied_with_warning { artifact_ref = detail_ref; _ } ->
    Applied_with_warning { operation; detail_ref; journal }
  | Replay_failed { artifact_ref = detail_ref; _ } ->
    Failed { operation; detail_ref; journal }
  | Replay_indeterminate { artifact_ref = detail_ref; _ } ->
    Indeterminate { operation; detail_ref; journal }
;;

(* A post that landed is the turn's answer. One whose stored input cannot be
   read back any more is told as applied, and the turn goes on. *)
let terminal_effect_receipt
      (maker : stored_call Approved_effect_laws.maker)
      (result : Keeper_approval_queue_result.resolution_replay_outcome)
  =
  match result, maker with
  | (Replay_applied _ | Replay_applied_with_warning _), Host_makes (Readable (Post post)) ->
    Some
      (Keeper_tool_execution.Surface_post_completed
         (Keeper_connector_post_replay.connector_post_replay_target post))
  | ( (Replay_applied _ | Replay_applied_with_warning _)
    , ( Host_makes
          ( Readable
              ( Write_file _ | Execute _ | Search_web _ | Fetch_web _ | React _ | Open_thread _
              | Control_slack_session _ | Call_identity _ | Speak _ | Read_media _
              | Query_code _ )
          | Unreadable _ )
      | Keeper_makes ) )
  | (Replay_failed _ | Replay_indeterminate _), (Host_makes _ | Keeper_makes) -> None
;;

let tell
      ~journal
      ~maker
      (request : Keeper_approval_queue_result.approved_resolution_request)
      result
  =
  { outcome = outcome_of_result ~operation:request.tool_name ~journal result
  ; terminal_effect_receipt = terminal_effect_receipt maker result
  }
;;

(* A producer spends the approval just before its call starts, and one that
   stopped earlier left it unspent (its sandbox did not start, or the answer
   cable held a post). It is spent here before the result is written, so that
   no later wake takes the same approval again. The answer to that write names
   an end that the producer could not: nothing had started when the approval
   was still unspent. *)
let settle ~base_path ~approval_id ~maker request ended =
  remember_ended ~base_path ~approval_id ended;
  let repair stage detail =
    replay_execution
      (Repair_required
         { operation = request.Keeper_approval_queue_result.tool_name; stage; detail })
  in
  match retire_stale_grant ~base_path ~approval_id request with
  | Error detail -> repair Stale_grant_retirement detail
  | Ok answer ->
    let ended = { ended with call = Approved_effect_laws.known answer ended.call } in
    remember_ended ~base_path ~approval_id ended;
    (match persist_replay_effect ~base_path ended with
     | Error detail -> repair Evidence_storage detail
     | Ok result ->
       (match journal_result ~base_path ~approval_id result with
        | Error detail -> repair Replay_journal detail
        | Ok journal ->
          forget_ended ~base_path ~approval_id;
          project_result_to_chat ~base_path ~approval_id ~request result;
          tell ~journal ~maker request result))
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
  Agent_core_sha256.hex (replay_evidence_json ~include_journal:false evidence)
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
        ; "detail_sha256", Agent_core_sha256.hex detail
        ]
        ~fallback:
          (String.concat
             "\n"
             [ Printf.sprintf "- approval_id: %s" approval_id
             ; Printf.sprintf "- operation: %s" operation
             ; Printf.sprintf "- stage: %s" (repair_stage_to_string stage)
             ; Printf.sprintf "- detail_sha256: %s" (Agent_core_sha256.hex detail)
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
  match Keeper_gate.maker_of_operation tool_name with
  | Host_makes (_ : Keeper_gate.replayable) ->
    render_gate_replay_prompt
      Prompt_names.keeper_gate_replay_resolution_without_replay_outcome
      [ "approval_id", approval_id; "operation", tool_name ]
      ~fallback:
        (String.concat
           "\n"
           [ Printf.sprintf "- approval_id: %s" approval_id
           ; Printf.sprintf "- operation: %s" tool_name
           ])
  | Keeper_makes when Keeper_gate_types.is_scoped_review tool_name ->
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
  | Keeper_makes ->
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
     | Ok { request; progress = Unspent } ->
       let message = resolved_model_message ~user_message
         (approved_resolution_fragment
            ~approval_id
            ~tool_name:request.tool_name
            ~input:request.input) in
       { message with instruction_resolutions = [ resolution ] }
     | Ok { request; progress = Spent (Some result) } ->
       Log.Keeper.info
         "approved Gate replay result already durable approval=%s"
         approval_id;
       outcome_of_result
         ~operation:request.tool_name
         ~journal:Replay_journal_already_recorded
         result
       |> append_model_evidence ~approval_id ~user_message
     | Ok { request; progress = Spent None } ->
       (* A turn that did not end as it should used this approval. It made the
          call or let it go, and nobody wrote which. *)
       Log.Keeper.info
         "approved Gate request is used up without a result approval=%s operation=%s"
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
                 ; "- state: used up, no result recorded"
                 ]))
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
    | [] -> Ok ("resolution_fragment", Agent_core_sha256.hex fragment.text)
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
      ~input_fingerprint:(Agent_core_sha256.digest_string (Yojson.Safe.to_string source)))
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

(* The call may have run. A media reading keeps the reply with the original
   that it read. No other call has a record of its own. *)
let look_back
      ~config
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~approval_id
      ~otherwise
      (its : stored_call)
  =
  let unknown = ended (Unknown otherwise) in
  match its with
  | Readable (Read_media input) ->
    (match Keeper_media_reading_producer.recover_reply ~config ~meta ~approval_id ~input with
     | Ok (Some execution) ->
       ended_of_execution ~operation:Keeper_gate.media_read_gate_operation execution
     | Ok None -> unknown
     | Error error ->
       (* The reply stays with its original, and a new reading of the same
          attachment finds it there. *)
       Log.Keeper.error
         ~keeper_name:meta.name
         "the kept reply of an approved media reading cannot be read approval=%s: %s"
         approval_id
         (Keeper_media_reading_producer.error_to_string error);
       unknown)
  | Readable
      ( Write_file _ | Execute _ | Search_web _ | Fetch_web _ | Post _ | React _ | Open_thread _
      | Control_slack_session _ | Call_identity _ | Speak _ | Query_code _ )
  | Unreadable (_ : string) -> unknown
;;

(* Hands one approved call to its producer, which spends [grant] just before
   the call starts. [Error] says why the producer returned no execution. *)
let start
      ~media_replayer
      ~(config : Workspace.config)
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~publication_recovery
      ~turn_sandbox_factory
      ~release_post
      ?continuation_channel
      ?gate_context
      ?identity_transports
      ~grant
      ~approval_id
      ~(request : Keeper_approval_queue_result.approved_resolution_request)
      call
  =
  match call with
  | Write_file args ->
    Ok
      (Keeper_tool_filesystem_runtime.handle_file_write_with_outcome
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
  | Execute args ->
    let run_execute ?defer gate_grant =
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
    if not (Keeper_tool_execute_typed_input.requests_background args)
    then Ok (run_execute grant)
    else (
      (* A run the Keeper asked to run in the background starts in the
         background here too, so it does not hold this turn until it ends. Its
         Gate decision runs later on the worker, after this replay has settled
         the approval, so the approval is consumed first and the worker is
         handed that consumption. A refusal starts nothing. *)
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
        Ok
          (Keeper_tool_execution.failure
             ~class_
             ~effect_disposition:Tool_result.Proven_pre_effect
             (render_gate_replay_prompt
                Prompt_names.keeper_gate_replay_background_start_not_authorized
                [ "reason", reason ]
                ~fallback:reason))
      | Ok carried ->
        Ok
          (run_execute
             ~defer:
               (Keeper_execute_background.defer
                  ?continuation_channel
                  ~made_in:
                    (Option.bind gate_context (fun current ->
                       (current () : Keeper_gate.causal_context).origin.turn_ref))
                  ~config
                  ~meta
                  ~args)
             carried))
  | Search_web args ->
    (* What a replay gets is stored whole, and the Keeper reads it page by
       page, so there is no message to fit. *)
    Ok
      (Keeper_tool_in_process_runtime.handle_web_search_with_outcome
         ~fits_ceiling:(fun _ -> true)
         ~config
         ~meta
         ?continuation_channel
         ?gate_context
         ~gate_grant:grant
         ~args
         ())
  | Fetch_web args ->
    Ok
      (Keeper_tool_in_process_runtime.handle_web_fetch_with_outcome
         ~fits_ceiling:(fun _ -> true)
         ~config
         ~meta
         ?continuation_channel
         ?gate_context
         ~gate_grant:grant
         ~args
         ())
  | Post post ->
    Ok
      (Keeper_surface_post_send.replay_connector_post_with_outcome
         ~config
         ~meta
         ~release_post
         ?continuation_channel
         ?gate_context
         ~gate_grant:grant
         post)
  | React reaction ->
    Ok
      (Keeper_surface_react_tool.replay_connector_reaction_with_outcome
         ~config
         ~meta
         ?continuation_channel
         ?gate_context
         ~gate_grant:grant
         reaction)
  | Open_thread thread ->
    Ok
      (Keeper_surface_thread_tool.replay_connector_thread_with_outcome
         ~config
         ~meta
         ~release_post
         ?continuation_channel
         ?gate_context
         ~gate_grant:grant
         thread)
  | Control_slack_session control ->
    Ok
      (Keeper_surface_slack_session_tool.replay_connector_slack_session_with_outcome
         ~config
         ~meta
         ~release_post
         ?continuation_channel
         ?gate_context
         ~gate_grant:grant
         control)
  | Call_identity call ->
    Ok
      (Keeper_identity_gate.replay_call_with_outcome
         ?transports:identity_transports
         ~config
         ~meta
         ?continuation_channel
         ?gate_context
         ~gate_grant:grant
         call)
  | Speak args ->
    Ok
      (Keeper_tool_in_process_runtime.handle_voice_with_outcome
         ~config
         ~meta
         ?continuation_channel
         ?gate_context
         ~gate_grant:grant
         ~name:Keeper_gate.voice_speak_gate_operation
         ~args
         ())
  | Read_media input ->
    media_replayer ~grant ~approval_id ~input
    |> Result.map_error Keeper_media_reading_producer.error_to_string
  | Query_code args ->
    (* The stored input holds the call and what it was about to run. The
       call is asked again with the one-shot grant; the Gate admits it only
       if the server and root it resolves to now are the ones approved, so
       a changed server or root is parked again rather than run. *)
    Ok
      (Keeper_tool_in_process_runtime.handle_keeper_code_query_with_outcome
         ~turn_sandbox_factory
         ~config
         ~meta
         ?continuation_channel
         ?gate_context
         ~gate_grant:grant
         ~name:Keeper_gate.code_query_gate_operation
         ~args
         ())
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
  let base_path = config.base_path in
  match Keeper_approval_queue.approved_resolution_delivery ~base_path ~id:approval_id with
  | Error error ->
    (match Keeper_approval_queue_result.resolution_absence_of_grant_error error with
     | Some absence ->
       (* The store has no resolution behind this id and will not grow one
          by being read again. The turn goes on with this told to the
          model; the queue entry is retired at intake
          ([Keeper_heartbeat_stimulus_intake.reconcile_spent_selection]). *)
       forget_ended ~base_path ~approval_id;
       replay_execution (Resolution_absent { absence })
     | None ->
       replay_execution
         (Repair_required
            { operation = "unknown"
            ; detail = Keeper_approval_queue_result.grant_error_to_string error
            ; stage = Resolution_lookup
            }))
  | Ok { request; progress } ->
    let operation = request.tool_name in
    let maker = maker_of_request request in
    let settle = settle ~base_path ~approval_id ~maker request in
    let look_back = look_back ~config ~meta ~approval_id in
    (* No execution came back, and [settle] says whether the call can have
       begun. *)
    let stopped call detail = settle (look_back ~otherwise:detail (Readable call)) in
    (match
       Approved_effect_laws.visit progress (find_ended ~base_path ~approval_id) maker
     with
     | Leave -> replay_execution Not_applicable
     | Tell result ->
       forget_ended ~base_path ~approval_id;
       tell ~journal:Replay_journal_already_recorded ~maker request result
     | Write ended -> settle ended
     | Refuse detail ->
       settle
         (ended
            (Not_started
               (render_gate_replay_prompt
                  Prompt_names.keeper_gate_replay_call_not_readable
                  [ "operation", operation; "detail", detail ]
                  ~fallback:detail)))
     | Look_back its ->
       settle
         (look_back
            ~otherwise:
              (render_gate_replay_prompt
                 Prompt_names.keeper_gate_replay_replay_outcome_missing_after_restart
                 []
                 ~fallback:"replay_outcome_missing_after_restart")
            its)
     | Start call ->
       (match
          start
            ~media_replayer
            ~config
            ~meta
            ~publication_recovery
            ~turn_sandbox_factory
            ~release_post
            ?continuation_channel
            ?gate_context
            ?identity_transports
            ~grant
            ~approval_id
            ~request
            call
        with
        | Ok execution -> settle (ended_of_execution ~operation execution)
        | Error detail -> stopped call detail
        | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
        | exception exn ->
          stopped
            call
            (render_gate_replay_prompt
               Prompt_names.keeper_gate_replay_replay_effect_raised
               [ "detail", Printexc.to_string exn ]
               ~fallback:(Printexc.to_string exn))))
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
      (* The host starts no reviewed call. The Keeper makes it in this turn, or
         hears that its approval is gone. *)
      | (Not_applicable | Resolution_absent _), _
        when Keeper_hitl_resolution_batch.reviewed_calls batch -> execution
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

  let settle_pre_effect_failure ~base_path ~approval_id ~detail =
    match
      Keeper_approval_queue.approved_resolution_delivery
        ~base_path
        ~id:approval_id
    with
    | Ok { request; progress = Unspent } ->
      Ok
        (settle
           ~base_path
           ~approval_id
           ~maker:(maker_of_request request)
           request
           (ended (Not_started detail)))
    | Ok { progress = Spent _; request = _ } -> Error "invalid_state"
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
