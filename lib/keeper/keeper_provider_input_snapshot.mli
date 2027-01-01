(** Exact canonical model input retained per Keeper turn.

    The provider SDK intentionally exposes only the serialized HTTP body's
    digest and byte count. At that same pre-dispatch boundary MASC owns the
    final projected message list, system prompt, and effective tool surface.
    This store persists those values as content-addressed artifacts and joins
    them to the TurnRecord with the same [turn_ref]. Repeated history messages
    therefore occupy one blob even when many turns transmit them, and a
    newest durable snapshot lets the next turn derive an immutable per-Keeper
    reuse map. A map miss uses the blob store's existing strict-publication
    memo: it reuses a physical file only after checking the same owned file
    snapshot and exact bytes, otherwise strictly republishes it. Ordinary
    non-strict writes cannot establish that memo. Full message text lives in
    its blob. Typed reply evidence can keep the text of selected World facts.
    The administrator-only endpoints list a row's parts and
    return one listed part's bytes at a time. *)

type message =
  { msg_index : int
  ; msg_role : Agent_core.Types.role
  ; msg_origin : Agent_core.Types.message_origin option
    (** [None] when the capture recorded only the role. *)
  ; msg_artifact : Keeper_capture_row.artifact
  ; msg_media : (string * Agent_core.History.stored) list
    (** The [Stored] media the message blob names, with their media types.
        Blob retention reads this row, not the message blob, so the row
        keeps those bytes live while it is retained. *)
  }

type tool_schema =
  { ts_index : int
  ; ts_name : string
  ; ts_artifact : Keeper_capture_row.artifact
  }

type pending_ordinary_digest

val bind_ordinary_digest :
  ?fleet_context:Keeper_fleet_context.t ->
  outside_text:string ->
  Keeper_memory_os_recall.ordinary_digest_proof ->
  Agent_core.Types.message list ->
  pending_ordinary_digest option
(** [Some] only when exactly one fresh Outside_context message contains the
    entire issued carrier or its exact Fleet projection. Saving the proof
    requires the same projected messages. A conversation message, replayed
    context or a known omission at serialization cannot attest fresh recall. *)

type ordinary_digest =
  { captured_message_index : int
  ; snapshot_revision : int
  ; snapshot_sha256 : Agent_core.Checkpoint_objects.digest
  ; facts : Keeper_memory_os_recall.ordinary_fact list
  }

(** Evidence in stored request snapshots. A recorded role describes what
    was presented at the time. It confers no authority on a later turn. *)
type world_use = For_current_decision | For_comparison

type captured_world_fact =
  { fact_id : string
  ; revision : int
  ; updated_seq : int
  ; claim : string
  ; selection_use : world_use option
  }

type automatic_world_recall =
  { world_message_index : int
  ; world_facts : captured_world_fact list
  }

val world_recall_fact_to_json :
  include_details:bool -> captured_world_fact -> Yojson.Safe.t
(** Details include the captured claim and the recorded selection use, if known. *)

(** A receipt attaches the first-round prompt from this attempt to its
    subsequent provider serializations, including post-tool requests. *)
type prompt_link = Prompt_capture_link.t =
  | Legacy_prompt_link
  | No_prompt_receipt
  | Prompt_receipt of Agent_core_sha256.t

type t =
  { keeper : string
  ; trace_id : string
  ; absolute_turn : int
  ; turn_ref : Ids.Turn_ref.t
  ; runtime_profile : string
  ; captured_at : float
  ; wire : Llm_provider.Request_wire_observer.observation
  ; reply_request_node_id : string option
    (** [Some] binds this capture to the native journal request that generated
        the Keeper's finalized visible reply for [turn_ref]. [None] leaves
        this row as a serialization observation only. *)
  ; prompt_link : prompt_link
  ; reply_capture_id : Keeper_reply_capture.id option
    (** Identity of the saved observation. Older snapshots have no identity. *)
  ; automatic_memory_digest : ordinary_digest option
    (** [None] means this row has no exact evidence of fresh ordinary facts
        from an automatic digest. It makes no claim about historical replay. *)
  ; automatic_world_recall : automatic_world_recall option
    (** World facts retained in the observed request, when present. *)
  ; system_prompt : Keeper_capture_row.artifact option
  ; messages : message list
  ; tool_schemas : tool_schema list
  }

(** One retained part of a request. Parts are listed in the order the request
    carries them: the system prompt, the messages, the tool schemas.
    [part_index] is the position in that order. A message has [origin = None]
    when its capture recorded only the role. *)
type part_kind =
  | System_prompt
  | Message of
      { role : Agent_core.Types.role
      ; origin : Agent_core.Types.message_origin option
      }
  | Tool_schema of { name : string }

type part =
  { part_index : int
  ; part_kind : part_kind
  ; part_bytes : int
  ; part_sha256 : Agent_core_sha256.t
  }

(** A row and its parts, read without opening any blob. *)
type manifest =
  { mf_snapshot : t
  ; mf_parts : part list
  }

(** One part's exact stored bytes. *)
type part_content =
  { pc_keeper : string
  ; pc_turn_ref : Ids.Turn_ref.t
  ; pc_part : part
  ; pc_text : string
  }

type read_error =
  | Unknown_keeper of string
  | Store_read_failed of Dated_jsonl.read_error
  | Malformed_snapshot of string
  | Snapshot_not_found of Ids.Turn_ref.t
  | Artifact_unreadable of Keeper_capture_row.artifact_error
  | Part_not_found of
      { turn_ref : Ids.Turn_ref.t
      ; index : int
      }

val read_error_to_string : read_error -> string

type reservation

val reserve :
  Llm_provider.Request_wire_observer.observation -> Keeper_reply_capture.id * reservation
(** Allocate the name a raw response can record. A reservation can be claimed
    once, only for a bound reply with this exact serialization observation.
    It does not establish that anything will be saved. *)

type writer =
  config:Workspace.config ->
  keeper:string ->
  trace_id:string ->
  absolute_turn:int ->
  runtime_profile:string ->
  wire:Llm_provider.Request_wire_observer.observation ->
  reply_request_node_id:string option ->
  automatic_memory_digest:pending_ordinary_digest option ->
  system_prompt:string ->
  messages:Agent_core.Types.message list ->
  tools:Agent_core.Tool.t list ->
  Keeper_reply_capture.id option

val write_with_reservation : ?prompt_link:prompt_link -> reservation option -> writer
(** [None] or an unrelated or already claimed reservation gives a bound
    reply a fresh identity. The archive cannot replace an earlier one. *)

val write_best_effort : writer
(** Persist one immutable snapshot. Returns its identity only when the native
    reply request was bound and the archive append succeeded. Payload preparation uses the shared CPU
    pool; each artifact reuse miss uses the shared IO pool for its content
    addressing and strict durable reuse, using the already prepared digest.
    A cold, changed or evicted blob still
    requires strict payload and parent sync; concurrent cold misses may each
    publish. Reuse lookup, map updates and the
    snapshot append remain on the caller. The pool adapters retain their
    inline policy when no pool is available, outside Eio, or when the caller is
    already a worker.
    Cancellation propagates; storage failures are logged and do not fail the
    Keeper turn. Accepted work is never retried inline. *)

val latest_manifest :
  config:Workspace.config -> keeper:string -> (manifest option, read_error) result
(** Only the newest archive row. Its turn and capture identity must be
    checked against the selected ledger row before reporting a change.
    No blob is opened. *)

val read_manifest :
  config:Workspace.config ->
  keeper:string ->
  turn_ref:Ids.Turn_ref.t ->
  (manifest, read_error) result
(** The row for exactly [turn_ref] and the kind, byte count and SHA-256 of
    each part. The digests come from the row's artifact markers; no blob is
    read. *)

val read_reply_manifest :
  config:Workspace.config ->
  keeper:string ->
  turn_ref:Ids.Turn_ref.t ->
  id:Keeper_reply_capture.id ->
  (manifest, read_error) result
(** Resolve only the immutable snapshot named on the delivered reply.
    Other snapshots of the same turn never satisfy this read. *)

val read_reply_message_rows :
  config:Workspace.config ->
  manifest ->
  Llm_provider.Request_wire_observer.message_layout option
(** The serialized positions for a bound reply's exact archive. One
    message may have contributed to several Chat tool rows or joined a
    grouped row. Absent or invalid evidence leaves the archive readable. *)

val message_part_index : manifest -> int -> int
(** Map a zero-based message ordinal to its part, accounting for the optional
    system prompt. Tool schemas follow the messages. *)

val reply_omits_messages : config:Workspace.config -> manifest -> parts:int list -> bool
(** True only when valid serializer ancestry shows a requested message part
    was omitted. Absent ancestry gives no evidence of actual transmission. *)

val read_part :
  config:Workspace.config ->
  keeper:string ->
  turn_ref:Ids.Turn_ref.t ->
  index:int ->
  (part_content, read_error) result
(** The stored bytes of one part the row for [turn_ref] lists.
    [Part_not_found] when the row has no part at [index]: a digest alone
    never opens a blob, because the blob store is shared by the whole
    workspace. The blob store checks the bytes against their digest. *)

val read_manifest_part :
  config:Workspace.config ->
  keeper:string ->
  turn_ref:Ids.Turn_ref.t ->
  index:int ->
  manifest ->
  (part_content, read_error) result
(** Read from an already resolved manifest in the same workspace. Checks
    the Keeper and turn, opens only a listed artifact and verifies its bytes
    as [read_part] does, without looking up the snapshot again. *)

val to_json : t -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (t, string) result

val manifest_schema : string
val part_schema : string
val manifest_to_json
  :  ?include_prompt_link:bool
  -> ?include_reply_evidence:bool
  -> ?include_message_origin:bool
  -> ?wire_message_rows:Llm_provider.Request_wire_observer.message_layout
  -> manifest
  -> Yojson.Safe.t
(** The existing manifest shape is the default. Opting into the prompt
    link returns the exact earlier preparation id or an explicit null for
    a failed write. Historical rows have no such field. The raw tracing
    run's [wire.capture_id] is independent of this receipt. The opt-in wire rows are
    only for bound reply evidence and refer to zero-based archived message
    ordinals, excluding system prompt and tool-schema parts. *)

val part_content_to_json
  :  ?memory_search_tool_use_id:string
  -> ?include_message_origin:bool
  -> part_content
  -> Yojson.Safe.t

(** {1 Payloads} *)

(** The bytes of one artifact and their SHA-256 digest: what the domain
    pool computes for every message and tool schema of a snapshot before the
    writer looks up reuse and stores what is new. The blob owner computes
    the digest once; this alias adds no wrapper or filesystem authority. *)
type payload = Tool_blob_store.prepared_payload

val payload_bytes : payload -> string
val payload_sha256 : payload -> Agent_core_sha256.t

(** The canonical message encoding as the snapshot stores it, with its
    digest. Pure; safe on any domain. *)
val message_payload : Agent_core.Types.message -> payload

(** The tool schema encoding as the snapshot stores it, with its digest. Pure;
    safe on any domain. *)
val tool_schema_payload : Agent_core.Tool.t -> payload
