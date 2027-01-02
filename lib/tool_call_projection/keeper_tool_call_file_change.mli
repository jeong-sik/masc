(** The file changes a keeper made, read back out of the tool-call log.

    {!Keeper_tool_call_log} persists every call with its full input, so the
    exact text an [Edit] replaced and the text it wrote are both still there
    after the turn ends. This module reads one of those rows and answers what
    changed — or says why it could not.

    This is a projection of the call log itself, which is the only place the
    before/after text survives.

    How far back the answer reaches is the log's retention window, not this
    module's: the server's prune pass removes the log's day files at the
    workspace's window ([maintenance.jsonl_retention_days] in runtime.toml,
    30 days as shipped).
    Past that the change is gone from disk and no projection can recover it. *)

type location =
  | In_repo of {
      repo_id : string;
      relative_path : string;
    }
      (** The file sits inside one of the keeper's repository clones.
          [relative_path] is relative to that clone's root, which is the
          address the same file has in anyone else's checkout. *)
  | In_bundle of { bundle_path : string }
      (** The file sits in the keeper's playground but under no repository
          clone — a scratch script, a note. Real, and not addressable as
          repository code. Kept rather than dropped: a keeper that wrote a
          file did write a file, and a projection that silently omitted it
          would undercount the turn's work. *)
  | At_absolute_path of { path : string }
      (** The write resolver recorded an absolute path. Two live shapes, and
          neither is repository-addressable: a worktree checked out at the
          bundle's own level rather than under [repos/] (see #28968), and a
          write into the operator's own tree, outside any playground.

          Separate from {!In_bundle} because it is not relative to anything —
          40 of 568 changes over 2026-08-22..24 arrive this way, and folding
          them in would have every one of them read as a path under a bundle
          root they do not sit in. *)
  | On_endpoint of {
      endpoint : string;
      path : string;
    }
      (** The call named a registered SSH endpoint, so the change is in the
          copy of the keeper's tree that endpoint holds. [path] is the path
          the call gave. It is not resolved against the keeper's own clones:
          the file of that name in the keeper's workspace did not change, so
          {!for_repo_file} never returns this change. *)

type kind =
  | Edited of {
      before : string;
      after : string;
      replace_all : bool;
    }  (** The exact strings the call swapped. *)
  | Written of { content : string }
      (** The whole file body the call wrote. There is no [before]: a write
          replaces the file without reading it, so the call itself never knew
          the previous contents. *)
  | Inserted of {
      line : int;
      text : string;
    }
      (** One line put above [line] (1-based), which is how a memo is left:
          [text] is the comment line as the file received it, composed from
          the call's memo text, its kind and the keeper's name in the file's
          own comment syntax. *)
  | Received_from_host
  | Materialized of { sha256 : Agent_core_sha256.t }
      (** A blob's bytes written into a file by [keeper_artifact_transfer]'s
          [materialize] action. The content is not in the call's input — the
          call names the blob by its [sha256] — so the projection carries that
          identity rather than the text. The blob's size belongs to the blob
          store, not to the call. The same handler's [export] action reads a
          file into the blob store and is not a file change. *)

type t = {
  at : float;  (** Unix time the call was logged. *)
  keeper : string;
  turn : int option;
  turn_ref : string option;
      (** Canonical ["<trace_id>#<keeper_turn_id>"] turn reference for deep-linking
          into the causal waterfall, read from [tool_observation.turn_ref] when
          present or composed from top-level [trace_id] and [keeper_turn_id].
          [None] when the row carries neither a valid observation nor a valid
          trace/turn pair. *)
  task_id : string option;
  execution_id : string option;
  line_evidence : Keeper_file_change_evidence.t option;
      (** Producer-owned actual line ranges from the same execution row.
          Historical rows carry [None]; malformed evidence makes the row
          {!Unreadable} rather than inventing coordinates. *)
  location : location;
  address : Agent_observation.Code_address.t option;
      (** The repository address the write was attributed to when the call
          committed: the codebase of the checkout's origin and the path below
          that checkout, as the producer measured them (#57318). [None] for a
          row attributed nowhere or written before attribution. *)
  kind : kind;
  succeeded : bool;
      (** Whether the call itself reported success, as
          {!Tool_result.recorded_call_outcome} reads the row. A failed write is
          still a change the keeper attempted, and reading the attempt is often
          the point, so it is projected with this flag rather than filtered
          out. A deferred write is [false]: the file has not changed yet. A row
          that does not say how the call ended is {!Unreadable}. *)
}

type unreadable_reason =
  | Input_exceeded_log_budget
      (** The call's arguments serialized past the tool-call log's inline
          budget ([Keeper_tool_call_row.max_output_len], 4,000 bytes), so the
          log kept a truncated preview string in place of the object. The
          change happened and the row records that it happened; the text it
          wrote is not on disk to be read back.

          This is the ordinary fate of a large change, not a defect — measured
          at 10 of 182 file-writing calls on 2026-08-24. It is separated from
          {!Malformed} because the two ask different things of an operator:
          nothing can be done about a change that outgrew the budget, and a
          malformed row means a producer is writing something unexpected. *)
  | Malformed of string
      (** The row claimed a file-writing tool but did not carry what a change
          needs, for a reason the log's own budget does not explain. *)

type classification =
  | Not_a_file_change
      (** The call ran a tool that does not write files, or the row
          names no descriptor at all. *)
  | File_change of t
  | Unreadable of unreadable_reason
      (** Named rather than dropped: a row that should have projected and did
          not would otherwise be indistinguishable from a read. *)

val classify : Yojson.Safe.t -> classification
(** [classify row] decides what one logged call was.

    The tool's identity comes from the descriptor its route evidence names, so
    the decision is a match over {!Keeper_tool_descriptor.runtime_handler} and
    not over a display name. A row whose descriptor is unknown to this build
    is {!Unreadable}, not a read.

    No base path is needed: a call's resolved target is already relative to
    the keeper's bundle, and where that bundle sits on disk — local or
    Docker — does not change the address of a file inside it. *)

type indexed_repo_location =
  { repo_id : string
  ; relative_path : string
  }

type indexed_unreadable_reason =
  | Indexed_over_budget
  | Indexed_malformed

type index_facts =
  | Indexed_not_file_change
  | Indexed_file_change of { repo_location : indexed_repo_location option }
  | Indexed_unreadable of
      { reason : indexed_unreadable_reason
      ; has_location : bool
          (** [true] iff [location_of_row] succeeded (including bundle, absolute
              and endpoint targets, which do not produce a [repo_location] and
              must not increment fleet-wide unattributed counters). *)
      ; repo_location : indexed_repo_location option
      }

val index_facts_of_row : Yojson.Safe.t -> index_facts
(** Single-SSOT classification facts persisted into {!Keeper_tool_call_index}
    so indexed file-activity and repository-activity queries cannot drift from
    {!classify} or {!fold_row}. *)

val classifier_version : string
(** Deterministic SHA-256 fingerprint of this build's classifier logic and
    registered {!Keeper_tool_descriptor} table. Stored in
    {!Keeper_tool_call_index}'s metadata so adding or changing a descriptor
    triggers automatic reclassification of previously indexed rows without
    needing a manual schema bump. *)

type unreadable_row = {
  ur_location : location option;
      (** The resolved action-radius target when that independent field was
          readable. [None] means this row could belong to any file. *)
  ur_address : Agent_observation.Code_address.t option;
      (** The row's recorded attribution, read independently of its input. *)
  ur_reason : unreadable_reason;
  ur_at : float;  (** Unix time the call was logged. *)
}

type tally = {
  changes : t list;  (** In the order the rows came. *)
  unreadable_rows : unreadable_row list;
      (** File-writing rows that could not become full {!t} values, in source
          order. Kept beside the legacy counts so a file-centric reader can
          distinguish an exact incomplete row from a fleet-wide unknown. *)
  not_file_changes : int;
  not_file_changes_ts : float list;
  over_budget : int;
      (** File changes whose text the log did not keep. A caller that draws
          changes owes its reader this number: without it a turn that wrote
          one small file and three large ones looks like a turn that wrote
          one file. *)
  malformed : int;
}

val empty_tally : tally
(** The tally of no rows. *)

val prune_before : since_ts:float -> tally -> tally
(** Drop events with timestamps older than [since_ts]. *)

val oldest_row_ts : tally -> float option
(** Return the oldest event timestamp across changes, unreadable rows, and non-file-changes. *)

val rows_counted : tally -> int
(** How many rows a tally was folded from: changes, unreadable rows and
    not-file-changes are a partition of what was read, so this is the row count
    without keeping the rows. A caller that reports "n changes out of m calls"
    reads m here rather than measuring the list it no longer holds. *)

val fold_row : tally -> Yojson.Safe.t -> tally
(** Fold one row into a tally. [classify_all] is this over a list; a caller
    reading rows incrementally holds the tally between reads instead. Both
    lists accumulate newest-first — pass the result through {!seal_tally}
    before showing it. *)

val seal_tally : tally -> tally
(** Put a folded tally's lists back in source order. Idempotent it is not:
    call it once, when the fold is finished. *)

val classify_all : Yojson.Safe.t list -> tally
(** [classify_all rows] classifies each row and counts the
    outcomes. The counts are returned rather than logged so a caller can put
    them in its own answer. *)

val in_repository : repo_id:string -> codebase:string option -> t list -> t list
(** The changes that belong to the registered repository [repo_id], whose
    catalog URL has the canonical form [codebase], each with its location as
    the path in that repository. A recorded {!field-address} decides where it
    is present; a row without one belongs by its [repos/<repo_id>/] path
    alone. Bundle, absolute and endpoint paths never match on their text.
    Order is preserved. *)

val unreadable_in_repository :
  repo_id:string -> codebase:string option -> unreadable_row list -> unreadable_row list
(** The incomplete rows that belong to [repo_id] by the same rule, read from
    their independent address and target. *)

val for_repo_file :
  repo_id:string -> codebase:string option -> relative_path:string -> t list -> t list
(** The changes of one file of [repo_id], placed by the rule of
    {!in_repository}. Order is preserved. *)

val unreadable_for_repo_file :
  repo_id:string ->
  codebase:string option ->
  relative_path:string ->
  unreadable_row list ->
  unreadable_row list
(** The incomplete rows of that file. Rows with neither an address nor a
    readable target never match. *)

val to_json : t -> Yojson.Safe.t
