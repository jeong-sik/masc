(** The audit rows of patch saves and deletions.

    A stored patch is one file, and a deletion leaves nothing of it. These rows
    are what says who saved or deleted it. *)

(** Why a write stored or removed nothing. The row holds this name alone: the
    reason the caller reads can quote the document. *)
type refusal =
  | Invalid  (** The id or the document. *)
  | Not_allowed
  | Already_exists
  | Changed_since_read
  | Not_stored
  | Storage_failed

val change :
  config:Workspace_utils.config ->
  actor:string ->
  action:Audit_log.patch_action ->
  patch_id:string ->
  refusal:('outcome -> refusal option) ->
  (unit -> 'outcome) ->
  'outcome
(** [change ... write] runs [write], appends one [Audit_log.Patch action] row and
    answers the outcome of [write]. [refusal outcome] is [None] when the write
    was done. [actor] is the account ({!Auth_gate.actor_of_principal}). The row
    names [patch_id] when it is a patch id.

    A request that goes away does not stop between the write and its row. A row
    that could not be written is logged, and the outcome stands.

    Call it on the request's own fiber, not in a pool job: the row is published
    on the event bus too. *)

val save_refusal : Patchbay_patch_store.save_outcome -> refusal option
val delete_refusal : Patchbay_patch_store.delete_outcome -> refusal option
