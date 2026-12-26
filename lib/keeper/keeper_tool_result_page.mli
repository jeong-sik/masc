(** Operator-only original tool-result protocol; no caller-selected raw paths
    or blob addresses. Each page repeats the exact execution and source. *)
type identity = {
  source_id : Agent_core_sha256.t;
  sha256 : Agent_core_sha256.t;
  recorded_bytes : int;
  is_error : bool;
}
(** Why an execution's original can never be served. Both are final: a
    turn record is written once, and the store does not take back a blob it
    dropped, so a reader does not ask again. *)
type unavailable =
  | Turn_untraced  (** The enclosing turn ended without a raw trace. *)
  | Original_not_retained  (** The store no longer holds the named artifact. *)
type response =
  | Pending
  | Unavailable of unavailable
  | Page of identity * Keeper_artifact_read.page
val page_envelope :
  ?mcp_view:Keeper_mcp_view.t ->
  ?mcp_images:Tool_output.artifact_ref list ->
  keeper:string -> execution_id:string -> identity -> Yojson.Safe.t -> Yojson.Safe.t
(** The server may include the bound gallery in the first page budget.
    No binary bytes, receipt references or preview text are included. *)
val to_json : keeper:string -> execution_id:string -> response -> Yojson.Safe.t

