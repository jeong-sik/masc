(** Current metrics-ledger tool audit for operator control snapshots. *)

(** What one read of a Keeper's tool audit produced. *)
type read =
  | Read of Keeper_status_metrics.tool_audit_snapshot
      (** The newest recorded turn; the empty snapshot when the store holds
          no turn row. *)
  | Unreadable of string
      (** The metrics store could not be read, which says nothing about what
          the Keeper called. The text is diagnostic data; consumers branch on
          the constructor. *)

val read : Workspace.config -> Keeper_meta_contract.keeper_meta -> read
(** {!Keeper_status_metrics.latest_tool_audit_snapshot_from_files} of the
    Keeper. *)

val row_fields : words:bool -> read -> (string * Yojson.Safe.t) list
(** The newest turn's tool call count, action source, audit source and time,
    and how the read went:
    {!Keeper_status_metrics.tool_audit_read_field} carries the read state and
    {!Keeper_status_metrics.tool_audit_read_error_field} the diagnostic of an
    unreadable store. When the audit was not read, the four audit values are
    [null]. The diagnostic names the store's files and can quote a row, so it is
    [null] too unless [words]: the reader may read the Keeper. *)
