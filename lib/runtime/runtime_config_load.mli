(** Turns a runtime.toml text into the runtimes, lanes and jobs a server can run, or says which declaration stops it. *)

open Runtime_config_error
open Runtime_schema
open Runtime_instance

val load_list :
  config_path:string
  -> ( t list
       * t
       * (string * string) list
       * Runtime_schema.media_overrides
       * Runtime_lane.t list
     , load_failure )
     result
(** [load_list ~config_path] parses runtime.toml into [(runtimes, default,
    keeper_assignments, media_overrides, lanes)].
    Fails ([Error]) if
    [\[runtime\].default] is missing, if it, [\[runtime\].spare] or any
    [\[runtime.assignments\]] target names no order, or if the runtime a step
    calls could not be built (no silent fallback for a typo'd name). *)

(** The runtimes of a typed configuration, materialized and validated as
    {!load_list} does those of a file. Nothing is published: the global
    runtime list does not change. *)
val runtimes_of_config : config -> (t list, load_failure) result

val exact_slot_lacks_body_deadline : t -> bool
(** Whether this runtime, named as an HTTP slot of an exact-output lane, is a
    rule-3 gap: a configured HTTP runtime whose provider declares no
    [exact-body-timeout-s]. *)

(** The exact-output lanes, one [\[runtime.exact_output_lanes.<id>\]] table
    each. They are {!Standalone_lane.t}, whose [all], [to_id] and [of_id] list
    and spell them; the equation keeps [Runtime_config_load.Librarian] and the other
    constructor paths. [Verifier] is the single selector for completion
    judgement calls. *)
type exact_lane = Standalone_lane.t =
  | Librarian
  | Hitl_auto_judge
  | Board_attention
  | Verifier
  | Candle_appraiser
      (** Appraises the grade, Task relations and Keeper contribution weights of a confirmed Candle payout. *)
  | Librarian_memory
      (** The lane the Librarian asks through for Memory changes
          ({!Librarian_memory_lane}). Not the working-context pass's
          [librarian_exact]. *)
  | Workspace_memory_curator
      (** The lane the World Memory curator asks through. Declaring
          [librarian_memory] does not start the curator. *)
  | Workspace_memory_reader
      (** The lane a Keeper's question about shared memory asks through. The
          only lane that stays off until its table states [enabled = true]
          ({!Standalone_lane.on_by_default}). *)

val exact_slot_kind_of_runtime : Runtime_instance.t -> Runtime_schema.exact_slot_kind

val exact_lane_cli_slot_seat_gaps :
  runtimes:Runtime_instance.t list -> Runtime_schema.exact_output_lane_decl list ->
  Runtime_config_error.exact_lane_cli_slot_seats_undeclared list

val exact_slot_body_deadline_gaps_of :
  Runtime_instance.t list -> Runtime_schema.exact_output_lane_decl list ->
  Runtime_config_error.exact_slot_body_deadline_gap list

val same_exact_slot_body_deadline_gap :
  Runtime_config_error.exact_slot_body_deadline_gap ->
  Runtime_config_error.exact_slot_body_deadline_gap -> bool

val exact_slot_degradation_of :
  turned_off_ids:string list -> Runtime_instance.t list ->
  Runtime_schema.exact_output_lane_decl list -> Runtime_config_error.exact_slot_degradation

(** Resolved runtime.toml values carried from validation to publication. *)
type materialized_config =
  { runtimes : t list
  ; default_runtime : t
  ; default_route : string
  ; spare_lane_id : string option
        (* [\[runtime\].spare], checked to name an order. *)
  ; keeper_assignments : (string * string) list
  ; media : Runtime_schema.media_overrides
  ; lanes : Runtime_lane.t list
  ; lsp_servers : (string * (string * string list)) list
  ; browser : Browser_configuration.t
  ; machines : Machine_configuration.t
  ; media_readers : Runtime_schema.media_reader_decl list
  ; admission_allowances : Llm_provider.Provider_admission.published_allowances
      (** One agreed allowance per provider account, published to provider
          admission by [set_loaded]. *)
  ; official_client_seats : (string * int) list
      (** The [max-concurrent] of each official client account, by its provider
          id, published by [set_loaded]. *)
  ; source_config : Runtime_schema.config
  ; turned_off_ids : string list
      (** The bindings of the accounts the file turns off ([enabled = false]),
          the ones of the steps this server came up past, and the ones of
          [account_faults]. An exact-lane slot naming
          one is dropped, not refused (RFC exact-lane-walks-one-slot-list §3.2
          Q5). *)
  ; order_refusals : order_refusal list
      (** What the file says of models that this server cannot do. *)
  ; account_faults : Runtime_account_admission.at_fault list
      (** The accounts something is wrong with. The runtimes of one that is
          called are in [runtimes], so an order made of it alone still loads and
          every screen says what is wrong with it; no job calls them. *)
  ; unread : t list
      (** The runtimes [runtimes] goes without because nothing can call their
          account ([Account_unread]). The file declares them all the same. *)
  }

type purpose =
  | Strict
  | Save of { on_disk : unit -> Runtime_order_admission.judgement }
  | Boot

val gone_past :
  jobs:Runtime_schema.exact_output_lane_decl list -> Runtime_config_error.order_refusal list ->
  Runtime_config_error.order_refusal list

val still_called :
  Runtime_order_admission.passed -> Runtime_instance.t list -> Runtime_instance.t list

val runtime_ids_of_accounts :
  Runtime_account_admission.at_fault list -> Runtime_instance.t list -> string list

val of_read_accounts : Runtime_instance.t list -> Runtime_instance.t list

val materialize_config :
  purpose:purpose -> Runtime_schema.config ->
  (materialized_config * Runtime_schema.exact_output_lane_decl list, Runtime_config_error.load_failure) result

val load_file :
  config_path:string -> purpose:purpose ->
  (Runtime_config_projection.config_observation * (materialized_config * Runtime_schema.exact_output_lane_decl list), Runtime_config_error.load_failure) result

val load_observation :
  Runtime_config_projection.config_observation -> purpose:purpose ->
  (Runtime_config_projection.config_observation * (materialized_config * Runtime_schema.exact_output_lane_decl list), Runtime_config_error.load_failure) result

type as_server =
  { loaded : materialized_config
  ; source_revision : Runtime_config_projection.config_source_revision
      (** Taken from the same read that produced [loaded]. *)
  ; goes_past : Runtime_toml.parse_error list
      (** What its health names: the accounts it calls, the steps, the service
          tables and the calls of the jobs that it cannot use, each at the key to
          repair. *)
  }

val load_as_server : config_path:string -> (as_server, Runtime_config_error.load_failure) result
(** The file as a server that comes up on it has it ([Boot]), for a process that
    tells a person what the server does with the file. Nothing is published. *)

val goes_past_text : as_server -> string option
(** What a person reads of [goes_past]; [None] when there is nothing. *)

val ignored_acp_file_credential_warnings : materialized_config -> string list
(** Diagnostics for accepted ACP declarations whose clients use their own login. *)
