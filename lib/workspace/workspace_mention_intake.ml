module Store = Workspace_message_store
module Name = Keeper_id.Keeper_name
open Result.Syntax

type t =
  | Assigned of Name.t
  | Unassigned of (Name.t -> (unit, string) result)

let pending config (delivery : Workspace_broadcast.broadcast_delivery) =
  let* committed, ownership = Store.pending_owner config ~request_id:delivery.request_id in
  if committed.seq = delivery.seq
    && committed.mention = delivery.mention
    && committed.workspace_only = delivery.workspace_only
    && Store.routing_for_delivery committed = delivery.routing
    && String.equal committed.from_agent delivery.from_agent
    && String.equal committed.content delivery.content
    && String.equal committed.msg_type delivery.msg_type
    && committed.sender_origin = delivery.sender_origin
  then Ok (match ownership with `Assigned keeper -> Assigned keeper | `Assign assign -> Unassigned assign)
  else Error "disputed pending mention"

let confirmed config (delivery : Workspace_broadcast.broadcast_delivery) =
  Store.receipt_owner config ~request_id:delivery.request_id ~seq:delivery.seq
    ~from_agent:delivery.from_agent
