(** Which turn can take a resolved approval from a chat request. The
    request's state and the decisions it names come from the same read.
    This computes ownership without reading or advancing a queue. *)
val owner :
  approval_id:string ->
  Keeper_chat_operation_inspection.request_approvals option ->
  Keeper_scheduling_laws.Decision_line.owner
