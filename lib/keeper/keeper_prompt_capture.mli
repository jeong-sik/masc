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

(** Where a captured block went in the issuer's partition. *)
type block_destination =
  | System_prompt
  | Extra_context
  | Unverified
      (** A capture without a verified placement. The lightweight
          index never opens a body to recover such a placement. *)
[@@deriving enumerate]

type block =
  { id : Prompt_block_id.t
  ; text : string
  ; destination : block_destination
  }

type capture =
  { capture_id : string  (** The same preparation identity as [ie_capture_id]. *)
  ; captured_at : float
  ; trace_id : string
  ; absolute_turn : int
  ; blocks : block list
        (** In logical assembly order, before runtime-specific projection. *)
  ; assembled : string option
        (** The captured extra context before transport. [None] when the turn
            assembled no blocks — distinct from [Some ""], which would be a
            block that rendered to nothing. *)
  ; system_prompt : string option
  ; system_prompt_partition : Yojson.Safe.t option
        (** Separate canonical issued System; never counted as extra context
            or asserted to be an official client's submitted System packet.
            Both [None] mean unrecorded. Half-present or malformed carriers
            fail decoding. *)
  }

val block_destination_to_string : block_destination -> string

(** One block entry in the lightweight capture index (no blob text loaded). *)
type index_block =
  { ib_id : Prompt_block_id.t
  ; ib_bytes : int
  ; ib_sha256 : Agent_core_sha256.t
  ; ib_destination : block_destination
  }

(** One turn entry in the lightweight capture index (no blob text loaded). *)
type index_entry =
  { ie_trace_id : string
  ; ie_absolute_turn : int
  ; ie_turn_ref : Ids.Turn_ref.t
  ; ie_captured_at : float
  ; ie_capture_id : string
  ; ie_blocks : index_block list
  ; ie_ordinary_memory_ids : string list option
    (** Exact ordinary fact bodies in the first-round assembly. [None] for captures
        that predate per-fact observation. *)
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

(** Per-block structural and content diff between two captured turns. *)
type block_diff =
  | Block_added of
      { id : Prompt_block_id.t
      ; to_bytes : int
      ; to_sha256 : Agent_core_sha256.t
      ; to_destination : block_destination
      ; added_lines : int
      ; hunks : Line_diff.hunk list
      }
  | Block_removed of
      { id : Prompt_block_id.t
      ; from_bytes : int
      ; from_sha256 : Agent_core_sha256.t
      ; from_destination : block_destination
      ; removed_lines : int
      ; hunks : Line_diff.hunk list
      }
  | Block_changed of
      { id : Prompt_block_id.t
      ; from_bytes : int
      ; to_bytes : int
      ; delta_bytes : int
      ; from_sha256 : Agent_core_sha256.t
      ; to_sha256 : Agent_core_sha256.t
      ; from_destination : block_destination
      ; to_destination : block_destination
      ; added_lines : int
      ; removed_lines : int
      ; hunks : Line_diff.hunk list
      }
  | Block_unchanged of
      { id : Prompt_block_id.t
      ; bytes : int
      ; sha256 : Agent_core_sha256.t
      ; destination : block_destination
      }

(** Diff of a single whole-carrier text ([system_prompt] or [assembled]). *)
type carrier_diff =
  | Carrier_both_absent
  | Carrier_same of
      { bytes : int
      ; sha256 : Agent_core_sha256.t
      }
  | Carrier_added of
      { to_bytes : int
      ; to_sha256 : Agent_core_sha256.t
      ; added_lines : int
      ; hunks : Line_diff.hunk list
      }
  | Carrier_removed of
      { from_bytes : int
      ; from_sha256 : Agent_core_sha256.t
      ; removed_lines : int
      ; hunks : Line_diff.hunk list
      }
  | Carrier_changed of
      { from_bytes : int
      ; to_bytes : int
      ; delta_bytes : int
      ; common_prefix_bytes : int
        (** Equal bytes at the beginning of the two captured texts, including
            separators and the equal part of the first differing block. The
            boundary can be inside a UTF-8 character. *)
      ; from_sha256 : Agent_core_sha256.t
      ; to_sha256 : Agent_core_sha256.t
      ; added_lines : int
      ; removed_lines : int
      ; hunks : Line_diff.hunk list
      }

type prompt_diff =
  { pd_keeper : string
  ; pd_from_turn_ref : Ids.Turn_ref.t
  ; pd_to_turn_ref : Ids.Turn_ref.t
  ; pd_from_captured_at : float
  ; pd_to_captured_at : float
  ; pd_from_capture_id : string
  ; pd_to_capture_id : string
  ; pd_from_total_bytes : int
  ; pd_to_total_bytes : int
  ; pd_delta_bytes : int
  ; pd_blocks : block_diff list
  ; pd_system_prompt : carrier_diff
  ; pd_assembled : carrier_diff
  }

type read_error =
  | Unknown_keeper of string
  | Not_captured
  | Turn_not_captured of Ids.Turn_ref.t
  | Store_read_failed of Dated_jsonl.read_error
  | Malformed of string
  | Artifact_unreadable of Keeper_capture_row.artifact_error

val read_error_to_string : read_error -> string

(** Append this keeper's assembled prompt capture for [(trace_id, absolute_turn)].
    Blocks and their destinations come from this one issued assembly.
    A nonempty [ordinary_memory_ids] requires a nonempty [Memory_os_recall]
    block. Its entries must be distinct ordinary fact IDs from the renderer.
    Failure to write degrades to a warning: the capture is an observation of a
    turn that is already proceeding, and losing it must not fail the turn.
    Cancellation is never absorbed. *)
val write :
  config:Workspace.config
  -> keeper:string
  -> trace_id:string
  -> absolute_turn:int
  -> ordinary_memory_ids:string list option
  -> assembly:Keeper_context_assembly.t
  -> unit

val write_with_receipt :
  config:Workspace.config
  -> keeper:string
  -> trace_id:string
  -> absolute_turn:int
  -> ordinary_memory_ids:string list option
  -> assembly:Keeper_context_assembly.t
  -> Agent_core_sha256.t option
(** Like {!write}, returning the identity of the stored row. A skipped or
    failed write cannot attest to another preparation of this same turn. *)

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

(** How many turns the capture index lists when the caller names no limit. *)
val default_index_limit : int

val index_for_turns :
  config:Workspace.config ->
  keeper:string ->
  Ids.Turn_ref.t list ->
  ((Ids.Turn_ref.t -> index_entry option), read_error) result
(** Find the newest preparation of each exact turn in one reverse scan.
    No content blobs are opened. A malformed row stops attribution. *)

(** List up to [limit] distinct captured turns for [keeper], newest first,
    without opening any content blob. Repeated preparations of a turn
    contribute only its newest capture and do not displace older turns. *)
val list_recent :
  config:Workspace.config
  -> keeper:string
  -> limit:int
  -> (index_page, read_error) result

(** Compute the structural and line-level diff between [from_ref] and [to_ref].
    An identical block is unchanged unless both locations are known and
    they differ. This comparison never needs to fetch an unchanged blob. *)
val diff_turns :
  config:Workspace.config
  -> keeper:string
  -> from_ref:Ids.Turn_ref.t
  -> to_ref:Ids.Turn_ref.t
  -> (prompt_diff, read_error) result

(** Wire schema identifiers. *)
val row_schema : string
val index_schema : string
val capture_schema : string
val diff_schema : string

(** Versioned wire response JSON ([masc.prompt-capture.v1]) with [turn_ref],
    per-block [sha256] and [destination]. The HTTP layer adds client usage. *)
val capture_response_to_json : keeper:string -> capture -> Yojson.Safe.t

(** Versioned index response JSON ([masc.prompt-capture-index.v1]). *)
val index_page_to_json :
  ?cache_field:(Ids.Turn_ref.t -> string * Yojson.Safe.t) -> index_page -> Yojson.Safe.t

(** Versioned diff response JSON ([masc.prompt-diff.v1]). *)
val prompt_diff_to_json : prompt_diff -> Yojson.Safe.t
