module Schema = Gql_field_error.Schema
module Arg = Schema.Arg


(* The runtime.toml the server reads now: where it is, the revision a save must
   name, and its text. [Runtime_config_file.load_config_observation] reads all three from one
   read, so the revision belongs to exactly that text. *)
let runtime_config_raw_typ =
  Schema.obj "RuntimeConfigRaw"
    ~fields:
      [ Schema.field "path"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (o : Runtime_config_projection.config_observation) -> o.path)
      ; Schema.field "sourceRevision"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (o : Runtime_config_projection.config_observation) ->
            Runtime_config_projection.config_source_revision_to_string o.source_revision)
      ; Schema.field "sourceText"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (o : Runtime_config_projection.config_observation) -> o.source_text)
      ]

(* ------------------------------------------------------------------------- *)
(* Runtime resolved                                                          *)
(*                                                                           *)
(* The Usage and Pulse screens and the TUI read [Runtime_resolved_view.load]. *)
(* ------------------------------------------------------------------------- *)


(* How an exact lane calls a runtime its [slots] names. The api format
   decides it: an endpoint or a command says how the process is reached, not
   which exact path answers. *)
let exact_slot_kind_name = function
  | Runtime_resolved_view.Exact_http -> "HTTP"
  | Runtime_resolved_view.Exact_cli -> "CLI"

let exact_slot_kind_typ =
  Schema.enum "ExactSlotKind"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (exact_slot_kind_name v) ~value:v)
         Runtime_resolved_view.all_of_exact_slot_kind)

let runtime_credential_state_name = function
  | Runtime_credential_state.Configured -> "CONFIGURED"
  | Runtime_credential_state.Not_required -> "NOT_REQUIRED"
  | Runtime_credential_state.Client_managed -> "CLIENT_MANAGED"
  | Runtime_credential_state.Person_scoped -> "PERSON_SCOPED"
  | Runtime_credential_state.Missing -> "MISSING"
  | Runtime_credential_state.Unconfigured -> "UNCONFIGURED"

let runtime_credential_state_typ =
  Schema.enum "RuntimeCredentialState"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (runtime_credential_state_name v) ~value:v)
         Runtime_credential_state.all)

let runtime_admission_scope_name = function
  | Runtime_admission.Endpoint_credential -> "ENDPOINT_CREDENTIAL"
  | Runtime_admission.Admission_account -> "ADMISSION_ACCOUNT"

let runtime_admission_scope_typ =
  Schema.enum "RuntimeAdmissionScope"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (runtime_admission_scope_name v) ~value:v)
         Runtime_admission.all_of_scope)

let runtime_standing_state_name = function
  | Runtime_standing_laws.Blocked_account -> "BLOCKED_ACCOUNT"
  | Runtime_standing_laws.Deferred -> "DEFERRED"
  | Runtime_standing_laws.Blocked -> "BLOCKED"
  | Runtime_standing_laws.Verified -> "VERIFIED"
  | Runtime_standing_laws.Unverified -> "UNVERIFIED"

let runtime_standing_state_typ =
  Schema.enum "RuntimeStandingState"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (runtime_standing_state_name v) ~value:v)
         Runtime_standing_laws.all_states)

let runtime_standing_cause_name = function
  | Runtime_standing_laws.Cause_rate -> "RATE"
  | Runtime_standing_laws.Cause_window -> "WINDOW"
  | Runtime_standing_laws.Cause_payment -> "PAYMENT"
  | Runtime_standing_laws.Cause_credential -> "CREDENTIAL"
  | Runtime_standing_laws.Cause_provider -> "PROVIDER"
  | Runtime_standing_laws.Cause_connection -> "CONNECTION"
  | Runtime_standing_laws.Cause_request -> "REQUEST"
  | Runtime_standing_laws.Cause_key_missing -> "KEY_MISSING"
  | Runtime_standing_laws.Cause_program_missing -> "PROGRAM_MISSING"

let runtime_standing_cause_typ =
  Schema.enum "RuntimeStandingCause"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (runtime_standing_cause_name v) ~value:v)
         Runtime_standing_laws.all_causes)

let runtime_standing_until_by_name = function
  | Runtime_standing_laws.By_provider -> "PROVIDER"
  | Runtime_standing_laws.By_masc -> "MASC"

let runtime_standing_until_by_typ =
  Schema.enum "RuntimeStandingUntilBy"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (runtime_standing_until_by_name v) ~value:v)
         Runtime_standing_laws.all_until_bys)

(* The end of a rest and who set it travel as one object: a time without a
   setter, or a setter without a time, is not an answer. *)
let runtime_standing_until_typ =
  Schema.obj "RuntimeStandingUntil"
    ~fields:
      [ Schema.field "at"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ ((at, _) : float * Runtime_standing_laws.until_by) -> at)
      ; Schema.field "by"
          ~typ:(Schema.non_null runtime_standing_until_by_typ)
          ~args:Arg.[]
          ~resolve:(fun _ ((_, by) : float * Runtime_standing_laws.until_by) -> by)
      ]

let runtime_standing_typ =
  Schema.obj "RuntimeStanding"
    ~fields:
      [ Schema.field "state"
          ~typ:(Schema.non_null runtime_standing_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Runtime_standing.standing) ->
            s.Runtime_standing_laws.st_state)
      ; Schema.field "cause"
          ~typ:runtime_standing_cause_typ
          ~args:Arg.[]
          ~resolve:(fun _ (s : Runtime_standing.standing) ->
            s.Runtime_standing_laws.st_cause)
      ; Schema.field "until"
          ~typ:runtime_standing_until_typ
          ~args:Arg.[]
          ~resolve:(fun _ (s : Runtime_standing.standing) ->
            s.Runtime_standing_laws.st_until)
      ]

let runtime_admission_slots_typ =
  Schema.obj "RuntimeAdmissionSlots"
    ~fields:
      [ Schema.field "maxSlots"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Runtime_admission.slots) -> s.max_slots)
      ; Schema.field "active"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Runtime_admission.slots) -> s.active)
      ; Schema.field "available"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Runtime_admission.slots) -> s.available)
      ; Schema.field "queueLength"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Runtime_admission.slots) -> s.queue_length)
      ]

let runtime_admission_typ =
  Schema.obj "RuntimeAdmission"
    ~fields:
      [ Schema.field "scope"
          ~typ:(Schema.non_null runtime_admission_scope_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Runtime_admission.t) -> a.scope)
      ; Schema.field "declaredMax"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (a : Runtime_admission.t) -> a.declared_max)
      ; Schema.field "enforcedForRuntime"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Runtime_admission.t) -> a.enforced_for_runtime)
      ; Schema.field "slots"
          ~typ:runtime_admission_slots_typ
          ~args:Arg.[]
          ~resolve:(fun _ (a : Runtime_admission.t) -> a.slots)
      ]

type runtime_quota_rest_cause =
  | Runtime_quota_payment_refused
  | Runtime_quota_provider_quota_refused
  | Runtime_quota_usage_read
[@@deriving enumerate]

let runtime_quota_rest_cause = function
  | Runtime_quota_window.Refused Runtime_quota_window.Payment_refused ->
      Runtime_quota_payment_refused
  | Runtime_quota_window.Refused Runtime_quota_window.Provider_quota_refused ->
      Runtime_quota_provider_quota_refused
  | Runtime_quota_window.Usage_read -> Runtime_quota_usage_read

let runtime_quota_rest_cause_name = function
  | Runtime_quota_payment_refused -> "PAYMENT_REFUSED"
  | Runtime_quota_provider_quota_refused -> "PROVIDER_QUOTA_REFUSED"
  | Runtime_quota_usage_read -> "USAGE_READ"

let runtime_quota_rest_cause_typ =
  Schema.enum "RuntimeQuotaRestCause"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (runtime_quota_rest_cause_name v) ~value:v)
         all_of_runtime_quota_rest_cause)

let runtime_quota_rest_typ =
  Schema.obj "RuntimeQuotaRest"
    ~fields:
      [ Schema.field "cause"
          ~typ:(Schema.non_null runtime_quota_rest_cause_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Runtime_quota_window.spent) ->
            runtime_quota_rest_cause s.cause)
      ; Schema.field "resetStated"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Runtime_quota_window.spent) ->
            match s.rest with
            | Runtime_quota_window.Reset_stated _ -> true
            | Runtime_quota_window.Observed_until _ -> false)
      ; Schema.field "until"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (s : Runtime_quota_window.spent) ->
            match s.rest with
            | Runtime_quota_window.Reset_stated at
            | Runtime_quota_window.Observed_until at -> at)
      ]

type runtime_attempt_failure =
  | Runtime_attempt_server_error
  | Runtime_attempt_provider_capacity
  | Runtime_attempt_network_transient
  | Runtime_attempt_provider_timeout
[@@deriving enumerate]

let runtime_attempt_failure = function
  | Runtime_candidate_backpressure.Server_error -> Runtime_attempt_server_error
  | Runtime_candidate_backpressure.Provider_capacity ->
      Runtime_attempt_provider_capacity
  | Runtime_candidate_backpressure.Network_transient ->
      Runtime_attempt_network_transient
  | Runtime_candidate_backpressure.Provider_timeout ->
      Runtime_attempt_provider_timeout

let runtime_attempt_failure_name = function
  | Runtime_attempt_server_error -> "SERVER_ERROR"
  | Runtime_attempt_provider_capacity -> "PROVIDER_CAPACITY"
  | Runtime_attempt_network_transient -> "NETWORK_TRANSIENT"
  | Runtime_attempt_provider_timeout -> "PROVIDER_TIMEOUT"

let runtime_attempt_failure_typ =
  Schema.enum "RuntimeAttemptFailure"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (runtime_attempt_failure_name v) ~value:v)
         all_of_runtime_attempt_failure)

let runtime_failed_attempt_typ =
  Schema.obj "RuntimeFailedAttempt"
    ~fields:
      [ Schema.field "notedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _
            (Runtime_candidate_backpressure.Failed_attempt
               { noted_at; failure = _; recorded_by = _ }) ->
            noted_at)
      ; Schema.field "failure"
          ~typ:(Schema.non_null runtime_attempt_failure_typ)
          ~args:Arg.[]
          ~resolve:(fun _
            (Runtime_candidate_backpressure.Failed_attempt
               { noted_at = _; failure; recorded_by = _ }) ->
            runtime_attempt_failure failure)
      ; Schema.field "recordedBy"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _
            (Runtime_candidate_backpressure.Failed_attempt
               { noted_at = _; failure = _; recorded_by }) ->
            Runtime_candidate_backpressure.recorder_keeper_name recorded_by)
      ]

let model_types =
  Graphql_models.types
    ~standing:runtime_standing_typ
    ~failed_attempt:runtime_failed_attempt_typ
    ~request_value:Graphql_presets.model_request_value_typ
    ~job_lack:Graphql_presets.model_job_lack_typ

let runtime_review_model_status_name = function
  | Runtime_resolved_view.Review_eligible -> "ELIGIBLE"
  | Runtime_resolved_view.Review_model_unspecified -> "MODEL_UNSPECIFIED"
  | Runtime_resolved_view.Review_model_unsupported -> "MODEL_UNSUPPORTED"
  | Runtime_resolved_view.Review_effort_invalid -> "EFFORT_INVALID"
;;

let runtime_review_model_status_typ =
  Schema.enum "RuntimeReviewModelStatus"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (runtime_review_model_status_name v) ~value:v)
         Runtime_resolved_view.all_of_review_model_status)

let runtime_review_model_typ =
  Schema.obj "RuntimeReviewModel"
    ~fields:
      [ Schema.field "modelIdentity"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (rm : Runtime_resolved_view.review_model) -> rm.model_identity)
      ; Schema.field "displayLabel"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (rm : Runtime_resolved_view.review_model) -> rm.display_label)
      ; Schema.field "status"
          ~typ:(Schema.non_null runtime_review_model_status_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (rm : Runtime_resolved_view.review_model) -> rm.status)
      ]

let runtime_review_model_family_typ =
  Schema.obj "RuntimeReviewModelFamily"
    ~fields:
      [ Schema.field "modelIdentity"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Runtime_resolved_view.review_model_family) ->
            f.family_model_identity)
      ; Schema.field "variantModelIds"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (f : Runtime_resolved_view.review_model_family) ->
            f.family_variant_model_ids)
      ]

let runtime_review_model_catalog_typ =
  Schema.obj "RuntimeReviewModelCatalog"
    ~fields:
      [ Schema.field "families"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null runtime_review_model_family_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (c : Runtime_resolved_view.review_model_catalog) -> c.families)
      ; Schema.field "unspecifiedModels"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (c : Runtime_resolved_view.review_model_catalog) ->
            c.unspecified_models)
      ]

let runtime_resolved_runtime_typ =
  Schema.obj "RuntimeResolvedRuntime"
    ~fields:
      (* Not [id]: Relay keys a store record by any [id] it reads, and a
         runtime name is not a global [Node] id. *)
      [ Schema.field "runtimeId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) -> r.runtime_id)
      ; Schema.field "provider"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) -> r.provider)
      ; Schema.field "providerId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) -> r.provider_id)
      ; Schema.field "model"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) -> r.model)
      ; Schema.field "declaredReasoningEffort"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) ->
            r.declared_reasoning_effort)
      ; Schema.field "exactSlotKind"
          ~typ:(Schema.non_null exact_slot_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) -> r.exact_slot_kind)
      ; Schema.field "isLocal"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) -> r.is_local)
      ; Schema.field "credentialState"
          ~typ:(Schema.non_null runtime_credential_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) -> r.credential_state)
      ; Schema.field "reviewModel"
          ~typ:(Schema.non_null runtime_review_model_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) -> r.review_model)
      ; Schema.field "supportsImageInput"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) ->
            r.supports_image_input)
      ; Schema.field "supportsImageOutput"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) ->
            r.supports_image_output)
      ; Schema.field "standing"
          ~typ:(Schema.non_null runtime_standing_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) -> r.standing)
      ; Schema.field "accountFactNotedAt"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) ->
            r.account_fact_noted_at)
      ; Schema.field "admission"
          ~typ:runtime_admission_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) -> r.admission)
      ; Schema.field "effectiveMaxContext"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) ->
            r.effective_max_context)
      ; Schema.field "maxOutputTokens"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) ->
            r.max_output_tokens)
      ; Schema.field "lastAnsweredAt"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) ->
            Option.map
              (fun (a : Runtime_candidate_backpressure.answered) -> a.at)
              r.last_answered)
      ; Schema.field "quotaRest"
          ~typ:runtime_quota_rest_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) -> r.quota_rest)
      ; Schema.field "failedAttempt"
          ~typ:runtime_failed_attempt_typ
          ~args:Arg.[]
          ~resolve:(fun _ (r : Runtime_resolved_view.runtime) ->
            r.failed_attempt)
      ]

let runtime_lane_order_name = function
  | Runtime_resolved_view.Fixed -> "FIXED"
  | Runtime_resolved_view.Spread_by_keeper -> "SPREAD_BY_KEEPER"
;;

let runtime_lane_order_typ =
  Schema.enum "RuntimeLaneOrder"
    ~values:
      (List.map
         (fun v -> Schema.enum_value (runtime_lane_order_name v) ~value:v)
         Runtime_resolved_view.all_of_lane_order)

let runtime_resolved_lane_typ =
  Schema.obj "RuntimeResolvedLane"
    ~fields:
      [ Schema.field "laneId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Runtime_resolved_view.lane) -> l.lane_id)
      ; Schema.field "runtimeIds"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (l : Runtime_resolved_view.lane) -> l.runtime_ids)
      ; Schema.field "order"
          ~typ:(Schema.non_null runtime_lane_order_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Runtime_resolved_view.lane) -> l.order)
      ]

let runtime_exact_lane_typ =
  Schema.obj "RuntimeExactLane"
    ~fields:
      [ Schema.field "laneId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (l : Runtime_resolved_view.exact_lane) ->
            l.exact_lane_id)
      ; Schema.field "runtimeIds"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (l : Runtime_resolved_view.exact_lane) ->
            l.exact_runtime_ids)
      ]

let runtime_exact_lanes_read_typ =
  Schema.obj "RuntimeExactLanesRead"
    ~fields:
      [ Schema.field "lanes"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null runtime_exact_lane_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (lanes : Runtime_resolved_view.exact_lane list) ->
            lanes)
      ]

let runtime_exact_lanes_unavailable_typ =
  Schema.obj "RuntimeExactLanesUnavailable"
    ~fields:
      [ Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (reason : string) -> reason)
      ]

let runtime_exact_lanes_result_typ :
    (Graphql_request_context.ctx, [ `RuntimeExactLanesResult ]) Schema.abstract_typ =
  Schema.union "RuntimeExactLanesResult"

let exact_lanes_as_read =
  Schema.add_type runtime_exact_lanes_result_typ runtime_exact_lanes_read_typ

let exact_lanes_as_unavailable =
  Schema.add_type runtime_exact_lanes_result_typ
    runtime_exact_lanes_unavailable_typ

let wrap_runtime_exact_lanes = function
  | Runtime_resolved_view.Exact_lanes_read lanes -> exact_lanes_as_read lanes
  | Runtime_resolved_view.Exact_lanes_unavailable reason ->
      exact_lanes_as_unavailable reason


let runtime_assignment_lane_typ =
  Schema.obj "RuntimeAssignmentLane"
    ~fields:
      [ Schema.field "laneId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (lane_id : string) -> lane_id)
      ]

let runtime_assignment_missing_typ =
  Schema.obj "RuntimeAssignmentMissing"
    ~fields:
      [ Schema.field "missing"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ () -> true)
      ]

let runtime_assignment_resolution_typ :
    (Graphql_request_context.ctx, [ `RuntimeAssignmentResolution ]) Schema.abstract_typ =
  Schema.union "RuntimeAssignmentResolution"

let assignment_as_lane =
  Schema.add_type runtime_assignment_resolution_typ runtime_assignment_lane_typ

let assignment_as_missing =
  Schema.add_type runtime_assignment_resolution_typ
    runtime_assignment_missing_typ

let wrap_assignment_resolution = function
  | Runtime_resolved_view.Assignment_lane lane_id -> assignment_as_lane lane_id
  | Runtime_resolved_view.Assignment_missing -> assignment_as_missing ()

let runtime_keeper_assignment_typ =
  Schema.obj "RuntimeKeeperAssignment"
    ~fields:
      [ Schema.field "keeper"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Runtime_resolved_view.assignment) -> a.keeper)
      ; Schema.field "resolved"
          ~typ:(Schema.non_null runtime_assignment_resolution_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Runtime_resolved_view.assignment) ->
            wrap_assignment_resolution a.resolved)
      ]

type runtime_resolved_snapshot =
  { rr_generated_at : string
  ; rr_view : Runtime_resolved_view.t
  }

let runtime_resolved_typ =
  Schema.obj "RuntimeResolved"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : runtime_resolved_snapshot) -> s.rr_generated_at)
      ; Schema.field "runtimes"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null runtime_resolved_runtime_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : runtime_resolved_snapshot) -> s.rr_view.runtimes)
      ; Schema.field "lanes"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null runtime_resolved_lane_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : runtime_resolved_snapshot) -> s.rr_view.lanes)
      ; Schema.field "exactLanes"
          ~typ:(Schema.non_null runtime_exact_lanes_result_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : runtime_resolved_snapshot) ->
            wrap_runtime_exact_lanes s.rr_view.exact_lanes)
      ; Schema.field "assignments"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null runtime_keeper_assignment_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : runtime_resolved_snapshot) ->
            s.rr_view.assignments)
      ; Schema.field "reviewModelCatalog"
          ~typ:(Schema.non_null runtime_review_model_catalog_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : runtime_resolved_snapshot) ->
            s.rr_view.review_model_catalog)
      ]

(* ------------------------------------------------------------------------- *)
(* Runtime params                                                            *)
(* ------------------------------------------------------------------------- *)

(* A registered param writes its value as JSON, and the registry hands it
   over as [Yojson.Safe.t]. The answer names each shape that JSON can have:
   a whole number, a fraction, a boolean or a string. A JSON null is GraphQL
   null. A list or an object (no param registers one) goes as its JSON text,
   so the answer never drops a value. The members name their one field
   differently ([intValue], [floatValue]): GraphQL asks the fields of a
   selection to agree in type when they share a name, and [Int] and [Float]
   do not. *)
let runtime_param_value_typ : (Graphql_request_context.ctx, [ `RuntimeParamValue ]) Schema.abstract_typ =
  Schema.union "RuntimeParamValue"

let runtime_param_int_value_typ =
  Schema.obj "RuntimeParamIntValue"
    ~fields:
      [ Schema.field "intValue"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (value : int) -> value)
      ]

let runtime_param_float_value_typ =
  Schema.obj "RuntimeParamFloatValue"
    ~fields:
      [ Schema.field "floatValue"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (value : float) -> value)
      ]

let runtime_param_bool_value_typ =
  Schema.obj "RuntimeParamBoolValue"
    ~fields:
      [ Schema.field "boolValue"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ (value : bool) -> value)
      ]

let runtime_param_text_value_typ =
  Schema.obj "RuntimeParamTextValue"
    ~fields:
      [ Schema.field "textValue"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (value : string) -> value)
      ]

let runtime_param_structured_value_typ =
  Schema.obj "RuntimeParamStructuredValue"
    ~fields:
      [ Schema.field "json"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (json : string) -> json)
      ]

let runtime_param_as_int =
  Schema.add_type runtime_param_value_typ runtime_param_int_value_typ

let runtime_param_as_float =
  Schema.add_type runtime_param_value_typ runtime_param_float_value_typ

let runtime_param_as_bool =
  Schema.add_type runtime_param_value_typ runtime_param_bool_value_typ

let runtime_param_as_text =
  Schema.add_type runtime_param_value_typ runtime_param_text_value_typ

let runtime_param_as_structured =
  Schema.add_type runtime_param_value_typ runtime_param_structured_value_typ

let wrap_runtime_param_value (value : Yojson.Safe.t) =
  match value with
  | `Null -> None
  | `Int n -> Some (runtime_param_as_int n)
  | `Float f -> Some (runtime_param_as_float f)
  | `Bool b -> Some (runtime_param_as_bool b)
  | `String s -> Some (runtime_param_as_text s)
  | (`Intlit _ | `Assoc _ | `List _) as structured ->
      Some (runtime_param_as_structured (Yojson.Safe.to_string structured))

let runtime_param_meta_typ =
  Schema.obj "RuntimeParamMeta"
    ~fields:
      [ Schema.field "description"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (m : Runtime_params.param_meta) -> m.description)
      ; Schema.field "valueType"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (m : Runtime_params.param_meta) -> m.value_type)
      ; Schema.field "minValue"
          ~typ:runtime_param_value_typ
          ~args:Arg.[]
          ~resolve:(fun _ (m : Runtime_params.param_meta) ->
            Option.bind m.min_value wrap_runtime_param_value)
      ; Schema.field "maxValue"
          ~typ:runtime_param_value_typ
          ~args:Arg.[]
          ~resolve:(fun _ (m : Runtime_params.param_meta) ->
            Option.bind m.max_value wrap_runtime_param_value)
      ; Schema.field "choices"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (m : Runtime_params.param_meta) -> m.choices)
      ]

(* One row of [Runtime_params.registry]: key, current value, default value,
   whether an override is set, and the optional display metadata. *)
type runtime_param_row =
  string * Yojson.Safe.t * Yojson.Safe.t * bool * Runtime_params.param_meta option

let runtime_param_typ =
  Schema.obj "RuntimeParam"
    ~fields:
      [ Schema.field "key"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((key, _, _, _, _) : runtime_param_row) -> key)
      ; Schema.field "current"
          ~typ:runtime_param_value_typ
          ~args:Arg.[]
          ~resolve:(fun _ ((_, current, _, _, _) : runtime_param_row) ->
            wrap_runtime_param_value current)
      ; Schema.field "default"
          ~typ:runtime_param_value_typ
          ~args:Arg.[]
          ~resolve:(fun _ ((_, _, default, _, _) : runtime_param_row) ->
            wrap_runtime_param_value default)
      ; Schema.field "hasOverride"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ ((_, _, _, has_override, _) : runtime_param_row) ->
            has_override)
      ; Schema.field "meta"
          ~typ:runtime_param_meta_typ
          ~args:Arg.[]
          ~resolve:(fun _ ((_, _, _, _, meta) : runtime_param_row) -> meta)
      ]

(* What a terminal reader starts with, from the [tui] table of runtime.toml. Only
   the settings the TUI reads are exposed; [language] is the stored word and the
   reader reports one it does not know. *)
let tui_preferences_typ =
  Schema.obj "TuiPreferences"
    ~fields:
      [ Schema.field "theme"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tui_preference.settings) -> s.theme)
      ; Schema.field "language"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tui_preference.settings) -> s.language)
      ; Schema.field "boardSort"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tui_preference.settings) -> s.board_sort)
      ; Schema.field "reduceMotion"
          ~typ:Schema.bool
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tui_preference.settings) -> s.reduce_motion)
      ; Schema.field "hintsVisible"
          ~typ:Schema.bool
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tui_preference.settings) -> s.hints_visible)
      ; Schema.field "coalesceQueuedInput"
          ~typ:Schema.bool
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tui_preference.settings) ->
            s.coalesce_queued_input)
      ; Schema.field "sendOnStop"
          ~typ:Schema.bool
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tui_preference.settings) -> s.send_on_stop)
      ; Schema.field "audioInputDevice"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tui_preference.settings) -> s.audio_input_device)
      ; Schema.field "peleTimeoutS"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (s : Tui_preference.settings) -> s.pele_timeout_s)
      ]
