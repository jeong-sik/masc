(** Per-turn assembled prompt & context captures for a Keeper.

    A turn record says each block was N bytes with a given digest. It does not
    retain the block text, so inspecting what a Keeper was actually told on
    turn N — and how turn N differed from turn N-1 or an earlier turn — needs
    the assembled prompt blocks, extra system context, and issued system
    prompt retained per turn.

    {1 Storage & Retention}

    Captures are appended to {!Dated_jsonl.Store.Keeper.Prompt_captures}
    ([.masc/keepers/<keeper>/prompt-captures/YYYY-MM/DD.jsonl]) under the
    workspace's existing operator retention window — with no arbitrary turn
    count cap or custom wall-clock expiry.

    Each block body, extra context, and system prompt is persisted as a
    content-addressed blob in {!Tool_blob_store} (using the same CPU/IO pool
    preparation and newest-row artifact reuse memo as
    {!Keeper_provider_input_snapshot}). Unchanged blocks across turns share a
    single blob, and canonical markers inside [keepers/] stay automatically
    protected by {!Tool_blob_maintenance} for as long as their dated row is
    retained.

    {1 What is not here}

    This capture records the canonical assembled prompt on the turn's first
    provider round, redacted for secrets and stripped of connector-private
    personal memory. Official-client transport may project current-turn
    observations to User; this capture is an issuer observation, never a
    submitted provider wire packet or a vendor-retention claim. *)

type block =
  { id : Prompt_block_id.t
  ; text : string
  }

type capture =
  { captured_at : float
  ; trace_id : string
  ; absolute_turn : int
  ; blocks : block list
        (** In assembly order, which is the order they reach the provider. *)
  ; assembled : string option
        (** The complete extra system context as sent. [None] when the turn
            assembled no blocks — distinct from [Some ""], which would be a
            block that rendered to nothing. *)
  ; system_prompt : string option
  ; system_prompt_partition : Yojson.Safe.t option
        (** Separate canonical issued System; never counted as extra context
            or asserted to be an official client's submitted System packet.
            Both [None] mean unrecorded. Half-present or malformed carriers
            fail decoding. *)
  }

(** Where a captured block went in the issuer's partition. *)
type block_destination =
  | System_prompt
  | Extra_context

val block_destination_to_string : block_destination -> string

(** One block entry in the lightweight capture index (no blob text loaded). *)
type index_block =
  { ib_id : Prompt_block_id.t
  ; ib_bytes : int
  ; ib_sha256 : string
  ; ib_destination : block_destination
  }

(** One turn entry in the lightweight capture index (no blob text loaded). *)
type index_entry =
  { ie_trace_id : string
  ; ie_absolute_turn : int
  ; ie_turn_ref : Ids.Turn_ref.t
  ; ie_captured_at : float
  ; ie_blocks : index_block list
  ; ie_total_block_bytes : int
  ; ie_assembled_bytes : int
  ; ie_has_assembled : bool
  ; ie_system_prompt_bytes : int
  ; ie_has_system_prompt : bool
  }

type index_page =
  { ip_keeper : string
  ; ip_entries : index_entry list
        (** Distinct [turn_ref] entries, newest first. *)
  ; ip_skipped_rows : int
        (** Malformed JSONL rows refused by the decoder, never repaired. *)
  }

type read_error =
  | Unknown_keeper of string
  | Not_captured
  | Turn_not_captured of Ids.Turn_ref.t
  | Store_read_failed of Dated_jsonl.read_error
  | Malformed of string
  | Invalid_artifact_reference of string
  | Artifact_read_failed of string
  | Artifact_missing of string
  | Artifact_length_mismatch of
      { sha256 : string
      ; expected : int
      ; actual : int
      }

val read_error_to_string : read_error -> string

(** Append this keeper's assembled prompt capture for [(trace_id, absolute_turn)].
    Failure to write degrades to a warning: the capture is an observation of a
    turn that is already proceeding, and losing it must not fail the turn.
    Cancellation is never absorbed. *)
val write :
  config:Workspace.config
  -> keeper:string
  -> trace_id:string
  -> absolute_turn:int
  -> blocks:(Prompt_block_id.t * string) list
  -> assembled:string option
  -> system_prompt:Keeper_context_assembly.system_prompt option
  -> unit

(** The latest captured turn. [Not_captured] when the keeper has no retained
    prompt capture — distinct from a malformed row or missing blob. *)
val read : config:Workspace.config -> keeper:string -> (capture, read_error) result

(** The exact captured turn for [turn_ref]. [Turn_not_captured turn_ref] when
    no retained row matches [turn_ref]. *)
val read_turn :
  config:Workspace.config
  -> keeper:string
  -> turn_ref:Ids.Turn_ref.t
  -> (capture, read_error) result

(** List up to [limit] most recent distinct captured turns for [keeper], newest
    first, without opening any content blob. *)
val list_recent :
  config:Workspace.config
  -> keeper:string
  -> limit:int
  -> (index_page, read_error) result

(** Wire schema identifiers. *)
val row_schema : string
val index_schema : string
val capture_schema : string

(** Existing capture JSON projection (used by [/last-prompt] during Wave 1). *)
val to_json : capture -> Yojson.Safe.t

(** Versioned wire response JSON ([masc.prompt-capture.v1]) with [turn_ref],
    per-block [sha256], and [destination]. *)
val capture_response_to_json : keeper:string -> capture -> Yojson.Safe.t

(** Versioned index response JSON ([masc.prompt-capture-index.v1]). *)
val index_page_to_json : index_page -> Yojson.Safe.t
