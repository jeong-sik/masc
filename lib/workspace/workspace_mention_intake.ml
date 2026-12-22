module Store = Workspace_message_store
module Name = Keeper_id.Keeper_name
open Result.Syntax

type t =
  | Assigned of Name.t
  | Unassigned of (Name.t -> (unit, string) result)

let field = "resolved_primary_keeper"

let pending config (delivery : Workspace_broadcast.broadcast_delivery) =
  let request_id = delivery.request_id in
  let* _ = Workspace_request_id.of_string request_id in
  let read () = Store.read_outbox_document config ~request_id in
  let* initial = read () in
  match initial with
  | Some (marker, `Assoc fields)
    when marker.seq = delivery.seq
      && marker.mention_delivery = Mention_pending
      && marker.mention = delivery.mention
      && marker.workspace_only = delivery.workspace_only
      && Store.routing_for_delivery marker = delivery.routing
      && String.equal marker.from_agent delivery.from_agent
      && String.equal marker.content delivery.content
      && String.equal marker.msg_type delivery.msg_type
      && marker.sender_origin = delivery.sender_origin ->
      (match List.assoc_opt field fields with
       | Some (`String name) ->
           let+ owner = Name.of_string name |> Result.map_error (fun _ -> "invalid pending Keeper") in
           Assigned owner
       | Some _ -> Error "invalid pending Keeper"
       | None ->
           let assign owner =
             (* Alias resolution can perform I/O. Never overwrite a different
                marker if the original request disappeared in the meantime. *)
             let* current = read () in
             if current <> initial then Error "pending mention changed during resolution"
             else
               let payload = `Assoc ((field, `String (Name.to_string owner)) :: fields) in
               let+ written = Workspace_utils.write_json_commit_result config
                   (Store.file config request_id) payload in
               Option.iter (fun detail -> Log.Misc.warn
                 "workspace recipient mirror failed request_id=%s: %s" request_id detail)
                 written.mirror_error in
           Ok (Unassigned assign))
  | Some _ | None -> Error "missing or disputed pending mention"
