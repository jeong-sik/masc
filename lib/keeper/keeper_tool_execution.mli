(** Producer-owned Keeper execution result.

    [deferred_kind] distinguishes a generic deferred tool transition from a
    deferred external effect. It is producer-owned and must never be recovered
    by parsing the opaque provider-facing tool body. *)
type deferred_kind =
  | Generic_deferred
  | External_effect_deferred of { approval_id : string option }

type terminal_effect_receipt =
  | Surface_post_completed of Keeper_surface_post.post_target
  | Receipt_wait_requested of { first : string; later : string list }
      (** The calls of this turn asked it to end on the receipts of these
          background requests, [first] and then [later] in the order they were
          asked, each once. Nothing has happened yet: the waits are recorded
          together when the turn's checkpoint is retained. *)
(** Producer-owned proof of the concrete terminal effect that completed, or of
    the wait the turn ends on. *)

(** [disposition] uses the canonical {!Tool_result.disposition}; this module
    deliberately defines no parallel outcome enum.  [raw_output] is opaque
    text. [data] and [metadata] exist only when the producer supplied them. *)

type t = private
  { retained_artifacts : Tool_output.artifact_ref list
  ; model_artifact : Tool_output.artifact_ref option
      (** An already durable, complete public result. Replay may own this
          reference directly; [None] means no producer-owned artifact exists.
          Private audit receipts must never be assigned here. *)
  ; raw_output : string
  ; whole_text : string option
      (** All the text the model can read of the result, for the judge of a later
          call. [None]: that is [raw_output]. *)
  ; data : Yojson.Safe.t option
  ; content_blocks : Llm_provider.Types.content_block list option
      (** Producer-owned multimodal content, preserved independently of JSON data
          through the Keeper handler into the model-facing tool bridge. *)
  ; metadata : Yojson.Safe.t option
  ; failure_effect_disposition : Tool_result.failure_effect_disposition
      (** Meaningful only for [Failed]. Generic producers default to
          [Effect_outcome_unknown]; terminal-effect producers must state the
          strongest phase they can prove. *)
  ; disposition :
      (unit, unit, Tool_result.tool_failure_class) Tool_result.disposition
  ; deferred_kind : deferred_kind option
  ; terminal_effect_receipt : terminal_effect_receipt option
  ; file_change_evidence : Keeper_file_change_evidence.t option
      (** Producer-recorded line evidence for a completed filesystem change.
          This is independent of the opaque [raw_output] projection. *)
  ; file_target : Keeper_file_target.t option
      (** The file a completed filesystem tool call named, fixed when it
          executed. [None] for every call that is not a filesystem tool. *)
  ; made_attachments : Agent_core_sha256.t list
      (** The attachments this call's result hands over, in the order the
          call stored them. Only {!with_made_attachments} adds one, from the
          store's own record of the write. A reader takes the files a tool
          made from here, never from ids that appear in its text. *)
  ; already_observed_by : Tool_dispatch.observer_id option
      (** A producer delivered this completion directly to this registration.
          Local to this execution, never derived from tool data or metadata. *)
  ; read_writers : Outside_text_writer.identity list option
      (** Who wrote the rows this result shows, as the handler read them (RFC
          a-turn-that-read-others-text-asks-before-acting-outward §3.3). Only
          {!with_read_writers} sets it. [None]: the handler named none, and a
          tool whose writers only its handler knows then brought in
          [{Unknown}]. *)
  }

val success : string -> t

(** Typed completion. [raw_output] is the deterministic JSON rendering used by
    text-only consumers; typed consumers use [data] directly. *)
val success_data : ?metadata:Yojson.Safe.t -> Yojson.Safe.t -> t

(** Typed deferral. [metadata] is an opaque one-way AGENT_CORE projection, never a
    source from which MASC recovers the disposition. *)
val deferred_data :
  ?effect_disposition:Tool_result.failure_effect_disposition ->
  ?metadata:Yojson.Safe.t -> Yojson.Safe.t -> t

(** Typed deferral for an external effect whose durable resolution resumes the
    Keeper later. *)
val deferred_external_effect_data :
  ?approval_id:string ->
  ?effect_disposition:Tool_result.failure_effect_disposition ->
  ?metadata:Yojson.Safe.t -> Yojson.Safe.t -> t

(** A failed call. [class_] has no default: the producer is the one place
    that knows whether the caller can correct the call, so it names the class
    rather than inheriting [Runtime_failure] (#27742). *)
val failure
  :  class_:Tool_result.tool_failure_class
  -> ?effect_disposition:Tool_result.failure_effect_disposition
  -> ?metadata:Yojson.Safe.t
  -> string
  -> t

(** A call the caller cannot make as it stands, refused before it had any
    effect: a [Policy_rejection] that is [Proven_pre_effect]. *)
val refused : string -> t

(** Typed failure with a separate opaque human-readable [message]. *)
val failure_data
  :  class_:Tool_result.tool_failure_class
  -> ?effect_disposition:Tool_result.failure_effect_disposition
  -> ?metadata:Yojson.Safe.t
  -> message:string
  -> Yojson.Safe.t
  -> t

(** A refusal before the call or a withheld result afterwards. No part of
    the original result is returned when its writers could not be recorded. *)
val session_record_unwritten
  :  tool_name:string
  -> effect_disposition:Tool_result.failure_effect_disposition
  -> string
  -> t

(** Attach the already committed Gate authorization and its audit receipts to
    a completed or deferred result's metadata. A failed result keeps only its
    producer metadata, because that metadata is rendered into the model's
    failure text; the authorization is logged instead
    ({!Keeper_gate.observe_authorization_of_failed_result}). *)
val with_gate_authorization : Keeper_gate.authorization -> t -> t

val with_surface_post_receipt : Keeper_surface_post.post_target -> t -> t
(** Attach the resolved post target only to a completed execution. *)

val with_receipt_wait_receipt : request_id:string -> t -> t
(** Sets the wait receipt on a completed result only. *)

val merge_receipt_waits
  :  held:terminal_effect_receipt
  -> incoming:terminal_effect_receipt
  -> terminal_effect_receipt option
(** The receipt for a turn in which [incoming] was asked after [held] was
    already recorded. Two waits give one wait on the requests of both; a
    request already held is not repeated. Any pair that involves a post gives
    [None], because a turn has one terminal effect and the first one stays. *)

val with_file_change_evidence : Keeper_file_change_evidence.t -> t -> t
(** Attach producer-recorded line evidence only to a completed execution. *)

val with_file_target : Keeper_file_target.t -> t -> t
(** Attach the producer-resolved target file only to a completed execution. *)

val with_retained_artifacts : Tool_output.artifact_ref list -> t -> t
(** Preserve producer-validated artifact roots in the execution carrier,
    including failed results whose Tool_result payload has no retention field.
    This changes no result data, disposition or effect evidence. *)

val with_made_attachments : Attachment_store.meta list -> t -> t
(** Name attachments this call stored for its result. This changes no result
    data, disposition or effect evidence. *)

val with_read_writers : Outside_text_writer.identity list -> t -> t
(** Name the writers of the rows the result shows, whatever its disposition.
    A failed result names those of the rows its text quotes; one that quotes
    none names [[]]. *)

val with_model_artifact : Tool_output.artifact_ref -> t -> t
(** Attach the producer's complete public result without changing its effect
    disposition. The referenced body includes any composed failure warning.
    Deferred executions have no final public result and remain unchanged. *)

val with_whole_text : string -> t -> t
(** For a producer whose [raw_output] leaves text out: it names a stored answer by its
    marker, or is written for a person. *)

val success_with_blocks :
  content_blocks:Llm_provider.Types.content_block list option -> string -> t
(** A completed producer result with an opaque summary and authoritative
    model-facing content blocks. Does not infer structured JSON or metadata. *)

(** Preserve the authoritative {!Tool_result.disposition} from a normal MASC
    handler. [failure_effect_disposition] lets a producer preserve a phase it
    can prove; generic producers default to [Effect_outcome_unknown]. A
    [`String] payload stays opaque and is never interpreted as JSON. *)
val of_tool_result
  :  ?failure_effect_disposition:Tool_result.failure_effect_disposition
  -> ?already_observed_by:Tool_dispatch.observer_id
  -> Tool_result.result
  -> t
