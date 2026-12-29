open Keeper_status_runtime

module Chat = Keeper_chat_store
module Key = Keeper_chat_delivery_identity

type identity = Delivery of Key.delivery_key | Turn of Ids.Turn_ref.t

let identity (row : Chat.chat_message) =
  match row.delivery_provenance with
  | Some p -> Some (Delivery p.delivery_key)
  | None -> Option.map (fun turn -> Turn turn) row.turn_ref

let same left right =
  match left, right with
  | Delivery a, Delivery b -> Key.delivery_key_equal a b
  | Turn a, Turn b -> Ids.Turn_ref.equal a b
  | Delivery _, Turn _ | Turn _, Delivery _ -> false

type outcome = Recorded of string * float | Failed

(* The first user row encountered while reading backwards owns the question.
   A later answer to an older request cannot settle it. Only retain identities
   and timestamps while crossing tool rows and history page boundaries. *)
let read ~base_dir ~keeper_name =
  let rec page outcomes seen cursor =
    (* A plain exchange occupies two rows. If there are intervening events,
       continue through normal history pages until the request is found. *)
    let max_total = match cursor with None -> Some 2 | Some _ -> None in
    match Chat.load_history_page_result ~base_dir ~keeper_name ?cursor ?max_total () with
    | Error _ -> Reply_unavailable
    | Ok { history_messages; next_cursor } ->
      rows outcomes seen next_cursor (List.rev history_messages)
  and rows outcomes seen cursor = function
    | [] ->
      (match cursor with
       | Some _ -> page outcomes seen cursor
       | None -> if seen then Reply_unlinked else Reply_never)
    | (row : Chat.chat_message) :: rest ->
      match row.disposition, row.role with
      | (Passive_row | Reaction_row _ | Fork_exchange), _
      | Conversation, (System | Tool) -> rows outcomes seen cursor rest
      | Conversation, User when Chat.is_unaddressed_broadcast row ->
        rows outcomes seen cursor rest
      | Conversation, User ->
        (match identity row with
         | None -> Reply_unlinked
         | Some key ->
           match List.find_opt (fun (other, _) -> same key other) (List.rev outcomes) with
           | None -> Reply_awaiting row.id
           | Some (_, Failed) -> Reply_failed row.id
           | Some (_, Recorded (reply_row, at)) ->
             Reply_recorded { request_row = row.id; reply_row; at })
      | Conversation, ((Assistant | Request_failure) as role) ->
        (match identity row with
         | Some (Delivery key) when Key.is_operator_reply key ->
           rows outcomes seen cursor rest
         | None -> rows outcomes true cursor rest
         | Some ((Turn _ | Delivery _) as key) ->
           let outcome =
             if Keeper_chat_types.Role.equal role Request_failure
             then Failed
             else Recorded (row.id, row.ts)
           in
           rows ((key, outcome) :: outcomes) true cursor rest)
  in
  page [] false None
;;
