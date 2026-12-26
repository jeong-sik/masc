(** The attachments tool calls stored, read from their committed tool-call
    rows' typed [made_attachments] field. *)

val by_execution :
  dated_store_root:Dated_jsonl.Store.root ->
  keeper_name:string ->
  Ids.Execution_id.t list ->
  Ids.Execution_id.t ->
  Agent_core_sha256.t list
(** [by_execution ~dated_store_root ~keeper_name executions] reads the rows of
    [executions] once and returns a lookup from an execution to the files its
    call stored, in order and without repeats. An execution with no row, or
    one outside [executions], stored nothing. An execution with more than one
    row is ambiguous evidence: it is logged and names nothing. A ledger that
    cannot be read, or a row that names its files wrongly, is logged and adds
    nothing. *)
