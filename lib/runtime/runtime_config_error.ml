type drop_reason =
  | Binding_disabled
  | Provider_disabled of string (* provider id *)
  | Provider_not_declared of string (* provider id the binding names *)
  | Model_not_declared of string (* model id the binding names *)
  | Catalog_provider_refused of
      { provider_id : string
      ; catalog_provider : string
      ; refusal : Runtime_adapter.catalog_provider_refusal
      }
  | Execution_unbuildable of string (* adapter's own reason *)
  | Passed_over
  | Account_unread of Runtime_account_fault.unread

let string_of_drop_reason = function
  | Binding_disabled -> "binding is disabled by runtime.toml"
  | Provider_disabled id -> Printf.sprintf "provider %S is disabled by runtime.toml" id
  | Provider_not_declared id -> Printf.sprintf "provider not found: %s" id
  | Model_not_declared id -> Printf.sprintf "model not found: %s" id
  | Execution_unbuildable reason -> reason
  | Passed_over -> "the step that asks for it cannot run"
  | Account_unread why -> Runtime_account_fault.unread_to_string why
  | Catalog_provider_refused { provider_id; catalog_provider; refusal } ->
    Runtime_adapter.catalog_provider_refusal_text ~provider_id ~catalog_provider refusal
;;
(* A list entry renders as "field entry \"id\"" and a scalar as "field = \"id\"".
   Keeping both is not cosmetic: rendering a list field with "=" would tell the
   operator a list field equals one id. The variance is in rendering the site,
   never in deciding it. *)
type reference_shape =
  | Scalar
  | List_entry
(* Why an id named in runtime.toml did not become a runtime. [reason] carries
   the binding's own drop reason when something was declared under that id;
   [None] means nothing declared it, and [runtime_count] is what the message
   counts against. *)
type resolution_failure =
  { unresolved_id : string
  ; declared_drop : drop_reason option
  ; runtime_count : int
  }

(* One exact-output lane slot whose HTTP provider declares no
   [exact-body-timeout-s] (#38779). *)
type exact_slot_body_deadline_gap =
  { owner : Runtime_schema.exact_lane_owner
  ; slot_id : string
  ; provider_id : string
  }

(* What rule 3 left out of a loaded file: every gap, and the exact lanes
   those gaps emptied -- a lane whose every slot is a gap. A CLI slot is
   never a gap, so a lane holding one is never emptied. Such a lane is
   unavailable on its own; the other lanes still publish. *)
type exact_slot_degradation =
  { gaps : exact_slot_body_deadline_gap list
  ; emptied_lane_ids : string list
  }

type thinking_request_refusal =
  { runtime_id : string
  ; execution_model : string
  ; declared_model : string
  ; reason : string
  }

(* One runtime an exact lane walks that is an official client whose account
   declares no seats. [Keeper_lane_cli_oneshot.run] starts one client process
   per call and no provider stops an overflow, so the lane walks a CLI slot
   only by its declared seats. A load-time gap of the same shape as
   [exact_slot_body_deadline_gap] under a different rule: that one is about
   an HTTP slot's missing timeout key, this one about a CLI slot's seats. See
   [exact_lane_cli_slot_seat_gaps]. *)
type exact_lane_cli_slot_seats_undeclared =
  { owner : Runtime_schema.exact_lane_owner
  ; slot_id : string
  ; provider_id : string
  }

type spare_lane_refusal =
  | Spare_not_declared
  | Spare_names_exact_lane
  | Spare_names_runtime

type unfit =
  | Answer_form_unstated of string list
  | Service_does_no_jobs
  | Cannot_judge of string
  | Reads_no_images
  | Makes_no_images

(* What a step asks for that its service cannot do, or what its place asks for
   that the model cannot. *)
type step_fault =
  | Unknown_service
  | Unknown_window
  | Effort_not_taken of Llm_provider.Reasoning_effort.t list
  | Window_below_client_floor of
      { window : int
      ; floor : int
      }
  | Request_refused of string
  | Unfit of unfit

type order_refusal =
  | Service_table_unknown of Runtime_service.t
  | Job_unanswered of
      { owner : Runtime_schema.exact_lane_owner
      ; waiting : Runtime_service.t list
      }
  | Step_refused of
      { place : Runtime_schema.step_place
      ; index : int
      ; step : Runtime_schema.order_step
      ; fault : step_fault
      }

(* The ways loading runtime.toml fails, closed so a consumer decides per case
   instead of matching rendered text — the contract [drop_reason] already keeps
   one level down. [Toml_unparsable] is the single case whose text comes from
   the parser and can quote what the operator wrote; every other case names ids
   and config keys this repository authored. *)
type load_failure =
  | Toml_unparsable of Runtime_toml.parse_error list
  | Undeclared_bindings of (string * drop_reason) list
  | Orders_refused of order_refusal list
  | Default_runtime_absent
  | Default_runtime_unresolved of resolution_failure
  | Spare_lane_refused of
      { lane_id : string
      ; refusal : spare_lane_refusal
      }
  | Reference_unresolved of
      { site : string
      ; shape : reference_shape
      ; resolution : resolution_failure
      }
  | Lane_candidate_unresolved of
      { lane_id : string
      ; resolution : resolution_failure
      }
  | Max_context_absent of
      { runtime_id : string
      ; execution_model : string
      ; declared_model : string
      }
  | Client_compact_window_below_floor of
      { runtime_id : string
      ; declared_window : int
      ; client_floor : int
      }
  | Admission_allowances_disagree of
      Llm_provider.Provider_admission.allowance_disagreement list
  | Official_client_seats_disagree of Runtime_official_client_seats.disagreement list
  | Thinking_requests_inadmissible of thinking_request_refusal list
  | Exact_slot_body_deadlines_absent of exact_slot_body_deadline_gap list
  | Accounts_unusable of (string * Runtime_account_fault.t) list
  | Names_differ_only_in_case of Runtime_name_case.t list
  | Exact_lane_cli_slot_seats_undeclared of exact_lane_cli_slot_seats_undeclared
(* A dangling reference is an operator typo, and unlike every other drop reason
   it is not survivable by ignoring the binding: the runtime the operator
   declared simply does not exist, and nothing downstream will say so unless the
   id happens to be referenced by an assignment, route, or lane. Reporting it
   here — at load, over the whole binding list — is what makes the absence
   visible without a reference to hang the message on (masc#28403).
   [Binding_disabled], [Provider_disabled], [Execution_unbuildable],
   [Passed_over] and [Account_unread] stay non-fatal: a binding MASC cannot run
   is excluded rather than fatal. *)
let dangling_reference_reason = function
  | Provider_not_declared id ->
    Some (Printf.sprintf "names provider %S, which has no [providers.%s] row" id id)
  | Model_not_declared id ->
    Some (Printf.sprintf "names model %S, which has no [models.%s] row" id id)
  (* A catalog-provider the catalog cannot answer for is the same typo one table
     over: the operator named a row, and dropping the binding would leave the
     account as absent as a missing [providers.x] row would. A stated kind
     beside it is the same choice made twice, and the loader refuses it rather
     than dropping the binding the operator just opted in. *)
  | Catalog_provider_refused _ as reason -> Some (string_of_drop_reason reason)
  | Binding_disabled | Provider_disabled _ | Execution_unbuildable _ | Passed_over
  | Account_unread _ -> None
;;

let resolution_of ~(dropped_bindings : (string * drop_reason) list)
    ~(runtime_count : int) (id : string) : resolution_failure =
  { unresolved_id = id; declared_drop = List.assoc_opt id dropped_bindings; runtime_count }
;;

(* Rendering lives here now, and only here. Every message below is the one the
   failing site used to build inline, kept byte for byte: it is the operator's
   whole account of a refused configuration, and a reworded one would read as a
   different failure. *)
let resolution_suffix (resolution : resolution_failure) : string =
  match resolution.declared_drop with
  | Some reason ->
    Printf.sprintf
      ": binding is defined but could not be materialized as a runtime — %s"
      (string_of_drop_reason reason)
  | None -> Printf.sprintf " not found among %d runtimes" resolution.runtime_count
;;

(* What an account connected by its service is written with
   (config/model-services.toml): nobody has measured the endpoint of this one. *)
let suggested_exact_body_timeout_s = 1200.0

(* One line per slot: the lane table, the slot, the provider and the key to
   add where it goes. The save refusal lists these, and so do the boot WARN
   and the startup degradation report. *)
let exact_slot_body_deadline_gap_to_string (gap : exact_slot_body_deadline_gap) =
  Printf.sprintf
    "[%s] slot %S runs on provider %S; add %s = %s to \
     [providers.%s]"
    (Runtime_schema.exact_lane_table_name gap.owner)
    gap.slot_id
    gap.provider_id
    Runtime_schema.exact_body_timeout_s_key
    (Printf.sprintf "%.1f" suggested_exact_body_timeout_s)
    gap.provider_id
;;

let exact_slot_body_deadline_gap_to_yojson (gap : exact_slot_body_deadline_gap) =
  `Assoc
    [ "lane_id", `String (Runtime_schema.exact_lane_key gap.owner)
    ; "slot_id", `String gap.slot_id
    ; "provider_id", `String gap.provider_id
    ; "missing_key", `String Runtime_schema.exact_body_timeout_s_key
    ; "message", `String (exact_slot_body_deadline_gap_to_string gap)
    ]
;;

let max_concurrent_key = Runtime_number_key.(name Max_concurrent)

let error_of_undeclared_seats
    ({ owner; slot_id; provider_id } : exact_lane_cli_slot_seats_undeclared)
  : Runtime_toml.parse_error
  =
  { path =
      Runtime_toml_base.dotted
        [ Runtime_toml_namespace.(path Providers) provider_id; max_concurrent_key ]
  ; message =
      Printf.sprintf
        "[%s] calls %S, which starts a client of this account each time, and no provider stops \
         too many at once; state %s = <seats>"
        (Runtime_schema.exact_lane_table_name owner)
        slot_id
        max_concurrent_key
  }
;;

let error_of_absent_deadline (gap : exact_slot_body_deadline_gap) : Runtime_toml.parse_error =
  { path =
      Runtime_toml_base.dotted
        [ Runtime_toml_namespace.(path Providers) gap.provider_id
        ; Runtime_schema.exact_body_timeout_s_key
        ]
  ; message =
      Printf.sprintf
        "[%s] calls %S, and nothing ends a request of this account that is never answered; state \
         %s = <seconds>"
        (Runtime_schema.exact_lane_table_name gap.owner)
        gap.slot_id
        Runtime_schema.exact_body_timeout_s_key
  }
;;

let error_of_account_fault (provider_id, (fault : Runtime_account_fault.t))
  : Runtime_toml.parse_error
  =
  let key =
    match fault with
    | Unread (Key_file _) -> "credentials"
    | Unread (Home_config _) -> "account-home"
    | Address
        ( Malformed_base_url
        | Base_url_userinfo_not_allowed
        | Base_url_query_not_allowed
        | Base_url_fragment_not_allowed ) -> "endpoint"
    | Address
        (Invalid_request_path | Unsupported_gemini_request_path | Invalid_gemini_model_path) ->
      "request-path"
  in
  { path =
      Runtime_toml_base.dotted [ Runtime_toml_namespace.(path Providers) provider_id; key ]
  ; message = Runtime_account_fault.to_string fault
  }
;;

let error_of_order_refusal refusal : Runtime_toml.parse_error =
  let nobody = "no account answers for it, and the catalog has no provider of that name" in
  match refusal with
  | Service_table_unknown service ->
    { path = Runtime_toml_services.service_path service; message = nobody }
  | Job_unanswered { owner; waiting } ->
    { path = Runtime_toml_orders.place_path (Runtime_schema.Job owner)
    ; message = Runtime_toml_orders.nobody_answers waiting
    }
  | Step_refused { place; index; step; fault } ->
    let path = Runtime_toml_orders.step_path place index in
    let key name = Runtime_toml_base.dotted [ path; name ] in
    let service = Runtime_service.name step.service in
    let does_no_images ~what ~stated_by : Runtime_toml.parse_error =
      { path = key Runtime_toml_orders.model_key
      ; message =
          Printf.sprintf
            "nothing says %S %s images at %s; if it does, state capabilities.%s = true in [%s]"
            step.model
            what
            service
            stated_by
            (Runtime_toml_services.model_path step.service step.model)
      }
    in
    (match fault with
     | Unknown_service -> { path = key Runtime_toml_orders.service_key; message = nobody }
     | Unknown_window ->
       let facts =
         match step.service with
         | Http _ -> [ Runtime_toml_orders.max_context_key; Runtime_toml_services.tools_support_key ]
         | Claude_code | Codex | Acp _ -> [ Runtime_toml_orders.max_context_key ]
       in
       { path = key Runtime_toml_orders.model_key
       ; message =
           Printf.sprintf
             "the catalog does not say how large a window %S has at %s; state its %s in [%s]"
             step.model
             service
             (String.concat " and " facts)
             (Runtime_toml_services.model_path step.service step.model)
       }
     | Effort_not_taken [] ->
       { path = key Runtime_toml_orders.effort_key
       ; message = Printf.sprintf "%S takes no effort at %s; leave it out" step.model service
       }
     | Effort_not_taken (_ :: _ as takes) ->
       { path = key Runtime_toml_orders.effort_key
       ; message =
           Printf.sprintf
             "%S takes one of %s at %s"
             step.model
             (String.concat ", " (List.map Llm_provider.Reasoning_effort.to_string takes))
             service
       }
     | Window_below_client_floor { window; floor } ->
       { path
       ; message =
           Printf.sprintf
             "its window comes to %d tokens, and %s takes no window below %d; raise the %s that \
              caps it"
             window
             service
             floor
             Runtime_toml_orders.max_context_key
       }
     | Request_refused reason ->
       { path =
           key
             (match step.effort with
              | Some _ -> Runtime_toml_orders.effort_key
              | None -> Runtime_toml_orders.thinking_key)
       ; message = reason
       }
     | Unfit (Answer_form_unstated keys) ->
       { path = key Runtime_toml_orders.model_key
       ; message =
           Printf.sprintf
             "an internal job asks for its answer in a stated form, and nothing says whether %S \
              gives one at %s; state %s in [%s]"
             step.model
             service
             (String.concat ", " keys)
             (Runtime_toml_services.model_path step.service step.model)
       }
     | Unfit Service_does_no_jobs ->
       { path = key Runtime_toml_orders.service_key
       ; message =
           Printf.sprintf
             "an internal job asks for its answer in a stated form, and the catalog has no \
              provider to say how %s takes one"
             service
       }
     | Unfit (Cannot_judge reason) ->
       { path = key Runtime_toml_orders.model_key; message = reason }
     | Unfit Reads_no_images ->
       does_no_images ~what:"reads" ~stated_by:Runtime_toml_models.supports_image_input_key
     | Unfit Makes_no_images ->
       does_no_images ~what:"makes" ~stated_by:Runtime_toml_models.supports_image_output_key)
;;

let lines_of_errors errors =
  errors
  |> List.map (fun (e : Runtime_toml.parse_error) -> Printf.sprintf "  - %s: %s" e.path e.message)
  |> String.concat "\n"
;;

let to_diagnostic_text ~(config_path : string) : load_failure -> string = function
  | Toml_unparsable errors ->
    Printf.sprintf
      "runtime config parse failed (%s): %d error(s):\n%s"
      config_path
      (List.length errors)
      (lines_of_errors errors)
  | Undeclared_bindings dropped ->
    let dangling =
      List.filter_map
        (fun (id, reason) ->
          Option.map
            (fun why -> Printf.sprintf "  %s %s" id why)
            (dangling_reference_reason reason))
        dropped
    in
    Printf.sprintf
      "%s: %d binding(s) reference a provider or model that is not declared, \
       so the runtime they define does not exist:\n%s"
      config_path
      (List.length dangling)
      (String.concat "\n" dangling)
  | Orders_refused refusals ->
    Printf.sprintf
      "%s: a step asks for what cannot answer:\n%s"
      config_path
      (lines_of_errors (List.map error_of_order_refusal refusals))
  | Default_runtime_absent ->
    Printf.sprintf
      "%s: [runtime].default is required (no default runtime configured; \
       silent fallback removed)"
      config_path
  | Default_runtime_unresolved resolution ->
    (* The entry names a route: a declared lane or a runtime. The shared
       suffix counts runtimes alone, so the lane half is said here rather than
       leaving the reader to think only a runtime was ever allowed. *)
    Printf.sprintf
      "%s: [runtime].default = %S%s, and no [runtime.lanes] table declares it"
      config_path
      resolution.unresolved_id
      (resolution_suffix resolution)
  | Spare_lane_refused { lane_id; refusal = Spare_not_declared } ->
    Printf.sprintf
      "%s: [runtime].spare = %S, and no [runtime.lanes] table declares it"
      config_path
      lane_id
  | Spare_lane_refused { lane_id; refusal = Spare_names_exact_lane } ->
    Printf.sprintf
      "%s: [runtime].spare = %S names an exact-output lane; operator Keeper \
       turns walk the spare, so name a [runtime.lanes] lane"
      config_path
      lane_id
  | Spare_lane_refused { lane_id; refusal = Spare_names_runtime } ->
    Printf.sprintf
      "%s: [runtime].spare = %S names a runtime, not a lane; declare a \
       [runtime.lanes.<id>] table that lists it and name that lane"
      config_path
      lane_id
  | Reference_unresolved { site; shape; resolution } ->
    let named =
      match shape with
      | Scalar -> Printf.sprintf "%s = %S" site resolution.unresolved_id
      | List_entry -> Printf.sprintf "%s entry %S" site resolution.unresolved_id
    in
    Printf.sprintf "%s: %s%s" config_path named (resolution_suffix resolution)
  | Lane_candidate_unresolved { lane_id; resolution } ->
    Printf.sprintf
      "%s: [runtime.lanes.%s] candidate %S%s"
      config_path
      lane_id
      resolution.unresolved_id
      (resolution_suffix resolution)
  | Max_context_absent { runtime_id; execution_model; declared_model } ->
    Printf.sprintf
      "%s: runtime %S (model=%s) has no binding/provider max-context or [models.%s].max-context default \
       and no AGENT_CORE capability catalog max-context; set a scoped declaration or add \
       the model to the capability catalog (no silent default — \
       RFC-0206 §2.1)"
      config_path
      runtime_id
      execution_model
      declared_model
  | Client_compact_window_below_floor { runtime_id; declared_window; client_floor } ->
    Printf.sprintf
      "%s: runtime %S resolves to max-context = %d, and its Claude Code client \
       takes no --autocompact window below %d tokens. Declare at least \
       %d where this runtime's max-context comes from (binding, provider or \
       model table)"
      config_path
      runtime_id
      declared_window
      client_floor
      client_floor
  | Thinking_requests_inadmissible refusals ->
    let refusal_line (refusal : thinking_request_refusal) =
      Printf.sprintf
        "- runtime %S (model=%s, [models.%s]): %s"
        refusal.runtime_id
        refusal.execution_model
        refusal.declared_model
        refusal.reason
    in
    Printf.sprintf
      "%s: these runtimes ask for a thinking setting in their model row that \
       request admission refuses, so every turn on them would fail before it \
       is sent. Change the row's thinking-support, reasoning-effort or \
       capabilities table so the request it builds can be carried:\n%s"
      config_path
      (String.concat "\n" (List.map refusal_line refusals))
  | Admission_allowances_disagree disagreements ->
    let allowance_text (allowance : Llm_provider.Provider_admission_state.allowance) =
      match allowance.priority_run_limit with
      | None -> Printf.sprintf "%s = %d" max_concurrent_key allowance.max
      | Some limit ->
        Printf.sprintf
          "%s = %d, %s = %d"
          max_concurrent_key
          allowance.max
          Runtime_schema.admission_priority_run_limit_key
          limit
    in
    Printf.sprintf
      "%s: provider admission declarations disagree. Bindings on one endpoint and \
       credential must agree on admission-account. Bindings sharing capacity \
       must agree on %s and %s:\n%s"
      config_path
      max_concurrent_key
      Runtime_schema.admission_priority_run_limit_key
      (disagreements
       |> List.map (fun (disagreement : Llm_provider.Provider_admission.allowance_disagreement) ->
         Printf.sprintf "  %s account at %s:" disagreement.kind disagreement.base_url
         :: (match disagreement.reason with
             | Llm_provider.Provider_admission.Different_allowances ->
               List.map (fun (id, allowance) ->
                 Printf.sprintf "    %s: %s" id (allowance_text allowance))
                 disagreement.declarations
             | Llm_provider.Provider_admission.Different_account_assignments owners ->
               List.map (fun (id, account) ->
                 Printf.sprintf "    %s: %s = %s" id Runtime_schema.admission_account_key
                   (match account with
                    | None -> "(endpoint credential)"
                    | Some name -> Llm_provider.Provider_config.Admission_account.to_string name))
                 owners)
         |> String.concat "\n")
       |> String.concat "\n")
  | Official_client_seats_disagree disagreements ->
    Printf.sprintf
      "%s: official client runtimes of one provider account declare different \
       %s. The account's client processes run under one number, so give every \
       runtime on it the same value:\n%s"
      config_path
      max_concurrent_key
      (disagreements
       |> List.map (fun (disagreement : Runtime_official_client_seats.disagreement) ->
         Printf.sprintf "  provider %s:" disagreement.account
         :: List.map
              (fun (runtime_id, number) ->
                 Printf.sprintf "    %s: %s = %d" runtime_id max_concurrent_key number)
              disagreement.declarations
         |> String.concat "\n")
       |> String.concat "\n")
  | Exact_slot_body_deadlines_absent gaps ->
    Printf.sprintf
      "%s: this change adds %d exact-output slot(s) on a provider that declares \
       no %s. %s ends when the response headers arrive and does not bound the \
       response body, so %s is the only deadline on the whole request:\n%s"
      config_path
      (List.length gaps)
      Runtime_schema.exact_body_timeout_s_key
      Runtime_schema.connect_timeout_s_key
      Runtime_schema.exact_body_timeout_s_key
      (gaps
       |> List.map (fun gap -> "  " ^ exact_slot_body_deadline_gap_to_string gap)
       |> String.concat "\n")
  | Accounts_unusable faults ->
    Printf.sprintf
      "%s: an account cannot be used as it is written:\n%s"
      config_path
      (lines_of_errors (List.map error_of_account_fault faults))
  | Names_differ_only_in_case names ->
    Printf.sprintf
      "%s: %s"
      config_path
      (String.concat "; " (List.map Runtime_name_case.to_string names))
  | Exact_lane_cli_slot_seats_undeclared undeclared ->
    let { Runtime_toml.path; message } = error_of_undeclared_seats undeclared in
    Printf.sprintf "%s: %s: %s" config_path path message
;;

(* The same account, minus the one part this repository did not write. A parse
   error's text comes from the TOML parser and can quote the line it choked on,
   which on an operator surface may be a value rather than a key. Every other
   case names ids and config keys, so it reads identically to the diagnostic.
   Listed case by case on purpose: a new failure has to decide where it
   belongs instead of falling into a default. *)
let to_operator_text ~(config_path : string) (failure : load_failure) : string =
  match failure with
  | Toml_unparsable errors ->
    Printf.sprintf
      "%s: %d parse error(s) in the file itself. A server that starts with it writes \
       the parser's own report to its log."
      config_path
      (List.length errors)
  | Undeclared_bindings _
  | Orders_refused _
  | Default_runtime_absent
  | Default_runtime_unresolved _
  | Spare_lane_refused _
  | Reference_unresolved _
  | Lane_candidate_unresolved _
  | Max_context_absent _
  | Client_compact_window_below_floor _
  | Admission_allowances_disagree _
  | Official_client_seats_disagree _
  | Thinking_requests_inadmissible _
  | Exact_slot_body_deadlines_absent _
  | Accounts_unusable _
  | Names_differ_only_in_case _
  | Exact_lane_cli_slot_seats_undeclared _ -> to_diagnostic_text ~config_path failure
;;
