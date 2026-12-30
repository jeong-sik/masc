(** Strict one-decision-per-changed-fact output for the Workspace Curator.
    The prompt supplies only the selected batch, and this decoder refuses any
    answer that changes a fact outside it. *)

val response : batch:Workspace_memory_request.batch -> Workspace_memory_ledger.plan Argument_shape.t
(** The exact row count, subject IDs and possible kinds follow the selected
    subjects and the claims and conflicts shown in this request. Neighbors
    shown only for context cannot be subjects or creators. *)

val decode
  :  batch:Workspace_memory_request.batch
  -> Yojson.Safe.t
  -> (Workspace_memory_ledger.plan, string) result
(** Every [fact_id] is the request-local id of one selected fact, and a
    [join_claim] or [join_conflict] value is the request-local id of a claim or
    conflict the request shows. Both are mapped back to ledger identities; an
    id the request did not show is refused. [join_new_claim] and
    [join_new_conflict] must refer to a selected creator of that kind in the
    same response, never to a neighbour that is only context. *)
