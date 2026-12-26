(** Canonical Core journals for native Keeper calls without a direct-operation
    owner. Each actual API invocation owns a fresh directory. This adapter
    neither resumes a previous call nor grants retry/effect authority. *)
type t

val prepare :
  ?history_trace_id:string ->
  ?on_scope_ready:(call_id:string -> (unit, string) result) ->
  base_path:string -> keeper_name:string -> first_message:int ->
  config:Runtime_agent.config ->
  unit -> (t * Runtime_agent.config, string) result
(** Install a fresh execution store. [first_message] is where the caller's
    messages start in the whole history. Its scope callback durably publishes the
    opaque locator before provider/tool effects. An existing explicit store is
    rejected instead of overwritten. With [history_trace_id], checkpoint
    writes for an open tool round name the journal a boot reader can consult.
    [on_scope_ready], when supplied, must
    confirm the caller's durable ownership after locator publication; a failed
    confirmation prevents provider effects. Preparation errors precede dispatch. *)

type read_error =
  | Unavailable of string
      (** Transient or environment observer unavailability (uninitialized
          execution runtime, missing Eio filesystem capability, or non-ENOENT
          filesystem I/O error). Cannot prove whether the execution is still
          live or settled a result. *)
  | Locator_missing of string
      (** Definite ENOENT reading the persisted [locator.json]. *)
  | Locator_corrupt of string
      (** Definite invalid identifier, malformed JSON, or invalid locator payload. *)
  | Projection_error of Agent_core.Agent.Execution_projection.error
      (** Typed failure returned by {!Agent_core.Agent.open_execution_projection}. *)

val read_error_to_string : read_error -> string

val reopen_typed :
  base_path:string -> keeper_name:string -> call_id:string ->
  (t, read_error) result
(** Typed variant of {!reopen} preserving observer unavailability vs. invalid
    identifier classification. [keeper_name] is the name the run had, a file
    name in every case: a journal stays readable when no Keeper can have that
    name any more. *)

val reopen : base_path:string -> keeper_name:string -> call_id:string ->
  (t, string) result
(** Reopen the observation handle without creating directories or acquiring a
    writer. The handle reads the persisted locator, never a callback mirror. *)

val request_evidence : t -> Request_observation.evidence
(** Read root-run provider requests from the authoritative journal, including
    returned failures. A missing, malformed or unreadable locator is
    [Read_failed]: absence alone cannot prove that no scope was published.
    No requested intent is synthesized. *)

val call_id : t -> string

val projection_typed : t -> (Agent_core.Agent.Execution_projection.t, read_error) result
(** Typed variant of {!projection} distinguishing transient observer/storage
    unavailability from definite missing or corrupt locators. *)

val projection : t -> (Agent_core.Agent.Execution_projection.t, string) result
(** Open the canonical root journal through the durably stored locator.
    This is observation only and grants no continuation or retry authority. *)
