(** Runtime configuration failure vocabulary and pure rendering.
    Loader validation constructs these values; transport and operator surfaces
    render them without inspecting message text or depending on loader effects. *)

type drop_reason =
  | Provider_disabled of string
  | Provider_not_declared of string
  | Catalog_provider_refused of
      { provider_id : string
      ; catalog_provider : string
      ; refusal : Runtime_adapter.catalog_provider_refusal
      }
      (** The binding's provider declares a [catalog-provider] the catalog
          cannot answer for. Fatal at {!Runtime_config_load.load_list} like
          [Provider_not_declared]. A provider no binding names is not
          checked. *)
  | Execution_unbuildable of string
  | Passed_over
  | Account_unread of Runtime_account_fault.unread
      (** Why a binding did not become a runtime. Closed so consumers decide per
          case instead of matching the rendered text: [Provider_not_declared]
          is a dangling reference (an operator typo, fatal at
          {!Runtime_config_load.load_list}), while a disabled provider is a choice the
          operator wrote down. [Execution_unbuildable] is an account that the
          adapter makes no call of for this step, as {!Runtime_order_admission}
          says: a save refuses it and a server that comes up goes past it.
          [Passed_over] is a step of which the same holds. [Account_unread] is a
          binding of an account nothing can call that the table can do without
          ({!Runtime_account_admission.left_out}). *)

val string_of_drop_reason : drop_reason -> string
(** Operator-facing rendering. Single source for the wording, so a reason read
    from a runtime message and one read from a load error cannot drift. *)

type reference_shape =
  | Scalar
  | List_entry
      (** How a reference names its id. A list entry reads as [field entry "id"]
          and a scalar as [field = "id"]; keeping both apart stops a message
          from telling an operator a list field equals one id. *)

type resolution_failure =
  { unresolved_id : string
  ; declared_drop : drop_reason option
  ; runtime_count : int
  }
(** Why an id did not resolve to a runtime. [reason] is the binding's own drop
    reason when one was declared under that id, [None] when nothing declared
    it. *)

type exact_slot_body_deadline_gap =
  { owner : Runtime_schema.exact_lane_owner
  ; slot_id : string
  ; provider_id : string
  }
(** One slot of a [\[runtime.exact_output_lanes.<lane>\]] table that is an
    HTTP runtime whose provider declares no [exact-body-timeout-s] (rule 3,
    #38779). *)

type exact_slot_degradation =
  { gaps : exact_slot_body_deadline_gap list
  ; emptied_lane_ids : string list
        (** Lanes that are on and whose every slot is a gap or names a
            binding the file turns off (RFC exact-lane-walks-one-slot-list
            Q5). A CLI slot is never a gap. Each is unavailable on its own;
            the other lanes still publish. *)
  }

val exact_slot_body_deadline_gap_to_string : exact_slot_body_deadline_gap -> string
(** One line naming the lane table, the slot, the provider and the key to add. *)

type thinking_request_refusal =
  { runtime_id : string
  ; execution_model : string
  ; reason : string
  }
(** One [Agent_core] runtime whose model row decides its own thinking request
    ({!Runtime_schema.thinking_request} is [Some _]) and builds a request that
    {!Llm_provider.Complete_common.request_admission} refuses. [reason] is
    admission's own account. *)

type exact_lane_cli_slot_seats_undeclared =
  { owner : Runtime_schema.exact_lane_owner
  ; slot_id : string
  ; provider_id : string
  }
(** One runtime an exact lane walks that is an official client whose account
    declares no [max-concurrent]. Each call starts a client process on this
    machine and no provider stops an overflow, so an Exact lane walks a CLI slot
    only by its declared seats.
    An id that resolves to nothing is {!Reference_unresolved}, not this. *)

val error_of_undeclared_seats :
  exact_lane_cli_slot_seats_undeclared -> Runtime_toml.parse_error
(** The gap at the key to add: the account's own [max-concurrent]. *)

val error_of_absent_deadline : exact_slot_body_deadline_gap -> Runtime_toml.parse_error
(** The gap at the key to add: the account's own [exact-body-timeout-s]. *)

(** What the work of an internal job or a media seat needs, and the model of
    its step does not give. An order needs none of it. *)
type unfit =
  | Answer_form_unstated of string list
    (** An internal job takes its answer in a stated form. The catalog does not
        list the model, and the file leaves out these keys of its table. *)
  | Service_does_no_jobs
    (** The same for a service: no provider of the catalog says how it takes a
        form. *)
  | Cannot_judge of string  (** It answers, and a completion review needs more. *)
  | Reads_no_images
    (** The catalog, the model's table or the client says so, or an HTTP model
        nobody describes. *)
  | Makes_no_images  (** The same for making one. *)

(** What a step asks for that its service cannot do. *)
type step_fault =
  | Unknown_service
      (** No account answers for the service, and the catalog has no provider
          of that name. *)
  | Unknown_window
      (** Neither the catalog nor the service's own table says how many tokens
          the model takes. *)
  | Effort_not_taken of Llm_provider.Reasoning_effort.t list
      (** The efforts the model takes there. *)
  | Window_below_client_floor of
      { window : int
      ; floor : int
      }
  | Request_refused of string
      (** Why no request can carry the thinking the step states, and the key
          that would let it. *)
  | Account_unbuildable of
      { account : string
      ; reason : string  (** {!Execution_unbuildable}. *)
      }
      (** This account cannot be called for the step, and no other account
          answers it. *)
  | Unfit of unfit
      (** The step could answer a Keeper, and does not do the work of the place
          it stands in. *)

type order_refusal =
  | Service_table_unknown of Runtime_service.t
  | Job_unanswered of
      { owner : Runtime_schema.exact_lane_owner
      ; waiting : Runtime_service.t list
      }
      (** The job is on, and none of its steps answers. An account of the
          [waiting] services would. *)
  | Step_refused of
      { place : Runtime_schema.step_place
      ; index : int  (** From 0. A path and a screen count from 1. *)
      ; step : Runtime_schema.order_step
      ; fault : step_fault
      }
  | Account_of_step_refused of
      { place : Runtime_schema.step_place
      ; index : int
      ; step : Runtime_schema.order_step
      ; account : string
      ; reason : string
      }
      (** {!Account_unbuildable} of a step that another of its accounts answers:
          a server that comes up goes past the account and not the step. *)

val cannot_be_called : account:string -> string -> string
(** What a person reads of an account that cannot be called for a step, with the
    reason. *)

val error_of_order_refusal : order_refusal -> Runtime_toml.parse_error
(** The refusal at the key to repair. *)

val error_of_account_fault : string * Runtime_account_fault.t -> Runtime_toml.parse_error
(** The fault of the account of that provider id, at the key to repair. *)

type load_failure =
  | File_unread of Runtime_toml.unread
  | Undeclared_bindings of (string * drop_reason) list
  | Orders_refused of order_refusal list
  | Default_runtime_absent
  | Order_not_declared of
      { named : (string * string) list
          (** Every place in the file that names one it does not have, with the name. *)
      ; orders : string list  (** Those of the file. *)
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
          }
  | Client_compact_window_below_floor of
      { runtime_id : string
      ; declared_window : int
      ; client_floor : int
      }
      (** A Claude Code runtime resolves to a window below the least one its
          client's [--autocompact] takes, so the declared window cannot reach
          the client. *)
  | Admission_allowances_disagree of
      Llm_provider.Provider_admission.allowance_disagreement list
      (** Runtimes on one provider account that declare different
          [max-concurrent] or [admission-priority-run-limit]. Admission keeps
          one allowance per account, so the configuration is refused, naming
          each runtime and its values. *)
  | Thinking_requests_inadmissible of thinking_request_refusal list
      (** Runtimes whose every turn would be refused before it is sent: a turn
          applies the row's thinking request and meets the same admission. *)
  | Exact_slot_body_deadlines_absent of exact_slot_body_deadline_gap list
      (** The exact-output slots a save would add on an HTTP provider that
          declares no [exact-body-timeout-s], compared with the file on disk.
          A gap the file already has does not refuse the save; a load keeps
          every gap as degraded state ({!exact_slot_degradation}) and the
          exact-output registry leaves those slots out. *)
  | Accounts_unusable of (string * Runtime_account_fault.t) list
      (** By their provider ids, the accounts at fault that a save would have
          called ({!Runtime_account_admission.added}), and the ones a strict load
          finds that nothing can call and that more than a seat of Fusion names.
          A server that comes up goes past them
          ({!Runtime.accounts_passed_over}). *)
  | Names_differ_only_in_case of Runtime_name_case.t list
      (** The names a save would add ({!Runtime_name_case.added}). A load takes
          them. *)
  | Exact_lane_cli_slot_seats_undeclared of exact_lane_cli_slot_seats_undeclared
      (** Why {!Runtime_config_load.load_list} refused a configuration. Closed, so a consumer
          decides per case instead of matching rendered text — the contract
          {!drop_reason} keeps one level down. [File_unread (Not_toml _)] is the
          one case whose text comes from the parser, which can quote any line of
          the file. The rest repeat the names it gives to accounts, services,
          models, orders and Keepers, and some the value that is wrong. An
          address can hold a key, so the refusals of [usage-read],
          [healthcheck] and [request-path] repeat a host at most. *)


val to_diagnostic_text : config_path:string -> load_failure -> string
(** The operator-facing account of a refused configuration, and the wording the
    CLI has always printed. A consumer that shows a failure to a person on a
    surface where parser text is unwelcome should match on the case instead. *)

val to_operator_text : config_path:string -> load_failure -> string
(** The same account with the parser's own text withheld: a file that is not
    TOML renders as that and where the parser's text goes, every other case
    identically to {!to_diagnostic_text}. *)


val dangling_reference_reason : drop_reason -> string option
(** [None] for disabled bindings/providers and adapter capability limits;
    [Some detail] for a provider or model reference that was never declared. *)

val no_order : orders:string list -> string -> string
(** Why a name that no order of the file has is refused, with those there are. *)

val resolution_of :
  dropped_bindings:(string * drop_reason) list -> runtime_count:int ->
  string -> resolution_failure

val exact_slot_body_deadline_gap_to_yojson :
  exact_slot_body_deadline_gap -> Yojson.Safe.t
