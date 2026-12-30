type deferred_kind =
  | Generic_deferred
  | External_effect_deferred of { approval_id : string option }

type terminal_effect_receipt =
  | Surface_post_completed of Keeper_surface_post.post_target
  | Receipt_wait_requested of { first : string; later : string list }

type t =
  { retained_artifacts : Tool_output.artifact_ref list
  ; model_artifact : Tool_output.artifact_ref option
  ; raw_output : string
  ; whole_text : string option
  ; data : Yojson.Safe.t option
  ; content_blocks : Llm_provider.Types.content_block list option
  ; metadata : Yojson.Safe.t option
  ; failure_effect_disposition : Tool_result.failure_effect_disposition
  ; disposition :
      (unit, unit, Tool_result.tool_failure_class) Tool_result.disposition
  ; deferred_kind : deferred_kind option
  ; terminal_effect_receipt : terminal_effect_receipt option
  ; file_change_evidence : Keeper_file_change_evidence.t option
  ; file_target : Keeper_file_target.t option
  ; made_attachments : Agent_core_sha256.t list
  ; already_observed_by : Tool_dispatch.observer_id option
  ; read_writers : Outside_text_writer.identity list option
  }

(* Every payload that leaves here can land in a keeper transcript, where the
   checkpoint encoder refuses an object that binds a key twice -- and it does
   so after the tool has already run, which is how one keeper lost 12
   consecutive turns to a schedule result on 2026-08-29 (#31701). The inbound
   argument boundary resolves the same ambiguity through the same rule, so a
   repeat is answered identically in both directions. *)
let resolve_repeated_keys data =
  fst (Llm_provider.Json_object_keys.deduplicate data)
;;

(* The tool has already acted, so a cancelled call still gets its text. *)
let text_of data = Json_text.encode_to_end ~name:__FUNCTION__ data Fun.id

let success raw_output =
  { retained_artifacts = []
  ; model_artifact = None
  ; raw_output
  ; whole_text = None
  ; data = None
  ; content_blocks = None
  ; metadata = None
  ; failure_effect_disposition = Tool_result.Effect_outcome_unknown
  ; disposition = Tool_result.Completed ()
  ; deferred_kind = None
  ; terminal_effect_receipt = None
  ; file_change_evidence = None
  ; file_target = None
  ; made_attachments = []
  ; already_observed_by = None
  ; read_writers = None
  }
;;

let success_data ?metadata data =
  let data = resolve_repeated_keys data in
  { retained_artifacts = []
  ; model_artifact = None
  ; raw_output = text_of data
  ; whole_text = None
  ; data = Some data
  ; content_blocks = None
  ; metadata
  ; failure_effect_disposition = Tool_result.Effect_outcome_unknown
  ; disposition = Tool_result.Completed ()
  ; deferred_kind = None
  ; terminal_effect_receipt = None
  ; file_change_evidence = None
  ; file_target = None
  ; made_attachments = []
  ; already_observed_by = None
  ; read_writers = None
  }
;;

let deferred_data ?(effect_disposition = Tool_result.Effect_outcome_unknown) ?metadata data =
  let data = resolve_repeated_keys data in
  { retained_artifacts = []
  ; model_artifact = None
  ; raw_output = text_of data
  ; whole_text = None
  ; data = Some data
  ; content_blocks = None
  ; metadata
  ; failure_effect_disposition = effect_disposition
  ; disposition = Tool_result.Deferred ()
  ; deferred_kind = Some Generic_deferred
  ; terminal_effect_receipt = None
  ; file_change_evidence = None
  ; file_target = None
  ; made_attachments = []
  ; already_observed_by = None
  ; read_writers = None
  }
;;

let deferred_external_effect_data ?approval_id ?(effect_disposition = Tool_result.Effect_outcome_unknown) ?metadata data =
  let data = resolve_repeated_keys data in
  { retained_artifacts = []
  ; model_artifact = None
  ; raw_output = text_of data
  ; whole_text = None
  ; data = Some data
  ; content_blocks = None
  ; metadata
  ; failure_effect_disposition = effect_disposition
  ; disposition = Tool_result.Deferred ()
  ; deferred_kind = Some (External_effect_deferred {approval_id})
  ; terminal_effect_receipt = None
  ; file_change_evidence = None
  ; file_target = None
  ; made_attachments = []
  ; already_observed_by = None
  ; read_writers = None
  }
;;

let failure
      ~class_
      ?(effect_disposition = Tool_result.Effect_outcome_unknown)
      ?metadata
      raw_output
  =
  { retained_artifacts = []
  ; model_artifact = None
  ; raw_output
  ; whole_text = None
  ; data = None
  ; content_blocks = None
  ; metadata
  ; failure_effect_disposition = effect_disposition
  ; disposition = Tool_result.Failed class_
  ; deferred_kind = None
  ; terminal_effect_receipt = None
  ; file_change_evidence = None
  ; file_target = None
  ; made_attachments = []
  ; already_observed_by = None
  ; read_writers = None
  }
;;

let refused message =
  failure ~class_:Tool_result.Policy_rejection
    ~effect_disposition:Tool_result.Proven_pre_effect message
;;

let failure_data
      ~class_
      ?(effect_disposition = Tool_result.Effect_outcome_unknown)
      ?metadata
      ~message
      data
  =
  let data = resolve_repeated_keys data in
  { retained_artifacts = []
  ; model_artifact = None
  ; raw_output = message
  ; whole_text = None
  ; data = Some data
  ; content_blocks = None
  ; metadata
  ; failure_effect_disposition = effect_disposition
  ; disposition = Tool_result.Failed class_
  ; deferred_kind = None
  ; terminal_effect_receipt = None
  ; file_change_evidence = None
  ; file_target = None
  ; made_attachments = []
  ; already_observed_by = None
  ; read_writers = None
  }
;;

let session_record_unwritten ~tool_name ~effect_disposition detail =
  let data =
    `Assoc
      [ "ok", `Bool false
      ; "error", `String "session_record_unwritten"
      ; "tool", `String tool_name
      ; "detail", `String detail
      ]
  in
  failure_data
    ~class_:Tool_result.Runtime_failure
    ~effect_disposition
    ~message:(Yojson.Safe.to_string data)
    data
;;

let with_gate_authorization authorization result =
  match result.disposition with
  | Tool_result.Completed () | Tool_result.Deferred () ->
    { result with
      metadata =
        Some
          (Keeper_gate.authorization_metadata
             ?producer_metadata:result.metadata
             authorization)
    }
  | Tool_result.Failed _ ->
    Keeper_gate.observe_authorization_of_failed_result authorization;
    result
;;

let with_surface_post_receipt target result =
  match result.disposition with
  | Tool_result.Completed () ->
    { result with
      terminal_effect_receipt = Some (Surface_post_completed target)
    }
  | Tool_result.Deferred () | Tool_result.Failed _ -> result
;;

let with_receipt_wait_receipt ~request_id result =
  match result.disposition with
  | Tool_result.Completed () ->
    { result with
      terminal_effect_receipt = Some (Receipt_wait_requested { first = request_id; later = [] })
    }
  | Tool_result.Deferred () | Tool_result.Failed _ -> result
;;

let merge_receipt_waits ~held ~incoming =
  match held, incoming with
  | Receipt_wait_requested held, Receipt_wait_requested incoming ->
    let held_ids = held.first :: held.later in
    let added =
      List.fold_left
        (fun kept id ->
           if List.mem id held_ids || List.mem id kept then kept else kept @ [ id ])
        []
        (incoming.first :: incoming.later)
    in
    Some (Receipt_wait_requested { first = held.first; later = held.later @ added })
  | Receipt_wait_requested _, Surface_post_completed _
  | Surface_post_completed _, Receipt_wait_requested _
  | Surface_post_completed _, Surface_post_completed _ -> None
;;

let with_file_change_evidence evidence result =
  match result.disposition with
  | Tool_result.Completed () ->
    { result with file_change_evidence = Some evidence }
  | Tool_result.Deferred () | Tool_result.Failed _ -> result
;;

let with_file_target file_target result =
  match result.disposition with
  | Tool_result.Completed () -> { result with file_target = Some file_target }
  | Tool_result.Deferred () | Tool_result.Failed _ -> result
;;

let with_retained_artifacts retained_artifacts result =
  { result with retained_artifacts }
;;

let with_made_attachments stored result =
  { result with
    made_attachments =
      result.made_attachments @ List.map (fun (meta : Attachment_store.meta) -> meta.sha256) stored
  }
;;

let with_read_writers read_writers result = { result with read_writers = Some read_writers }

let with_model_artifact model_artifact result =
  match result.disposition with
  | Tool_result.Completed () | Tool_result.Failed _ ->
    { result with model_artifact = Some model_artifact }
  | Tool_result.Deferred () -> result
;;

let with_whole_text whole_text result = { result with whole_text = Some whole_text }

let success_with_blocks ~content_blocks raw_output =
  { (success raw_output) with content_blocks }
;;

let of_tool_result
      ?failure_effect_disposition
      ?already_observed_by
      (result : Tool_result.result)
  =
  let failure_effect_disposition = match failure_effect_disposition with
    | Some disposition -> disposition
    | None -> (match result with
        | Tool_result.Failed failure -> failure.effect_disposition
        | Tool_result.Completed _ | Tool_result.Deferred _ -> Tool_result.Effect_outcome_unknown) in
  let raw_output = Tool_result.with_message result Fun.id in
  let data = Some (Tool_result.data result) in
  match result with
  | Tool_result.Completed { metadata; content_blocks; _ } ->
    { retained_artifacts = Tool_result.retained_artifacts result
    ; model_artifact = None
    ; raw_output
    ; whole_text = None
    ; data
    ; content_blocks
    ; metadata
    ; failure_effect_disposition = Tool_result.Effect_outcome_unknown
    ; disposition = Tool_result.Completed ()
    ; deferred_kind = None
    ; terminal_effect_receipt = None
    ; file_change_evidence = None
    ; file_target = None
    ; made_attachments = []
    ; already_observed_by
    ; read_writers = None
    }
  | Tool_result.Deferred { metadata; content_blocks; _ } ->
    { retained_artifacts = Tool_result.retained_artifacts result
    ; model_artifact = None
    ; raw_output
    ; whole_text = None
    ; data
    ; content_blocks
    ; metadata
    ; failure_effect_disposition
    ; disposition = Tool_result.Deferred ()
    ; deferred_kind = Some Generic_deferred
    ; terminal_effect_receipt = None
    ; file_change_evidence = None
    ; file_target = None
    ; made_attachments = []
    ; already_observed_by = None
    ; read_writers = None
    }
  | Tool_result.Failed { class_; _ } ->
    { retained_artifacts = Tool_result.retained_artifacts result
    ; model_artifact = None
    ; raw_output
    ; whole_text = None
    ; data
    ; content_blocks = None
    ; metadata = Tool_result.metadata result
    ; failure_effect_disposition
    ; disposition = Tool_result.Failed class_
    ; deferred_kind = None
    ; terminal_effect_receipt = None
    ; file_change_evidence = None
    ; file_target = None
    ; made_attachments = []
    ; already_observed_by = None
    ; read_writers = None
    }
;;
