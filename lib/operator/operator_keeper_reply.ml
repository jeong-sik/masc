open Keeper_status_runtime

module Chat = Keeper_chat_store
module Key = Keeper_chat_delivery_identity
module Operation = Keeper_chat_operation.Operation_id

type scope = Overview | Probe
type identity = Request of Key.Request_id.t | Turn of Ids.Turn_ref.t
type address = Direct of identity | Context | Unlinked

let address (row : Chat.chat_message) =
  match row.delivery_provenance with
  | Some { delivery_key = Key.Operation request; _ } -> Direct (Request request)
  | Some
      { delivery_key =
          ( Key.Workspace_message _ | Key.Connector_message _ | Key.Operator_reply _
          | Key.Approval_lifecycle _ | Key.Autonomous_turn _
          | Key.Operation_checkpoint _ | Key.Operation_native _ )
      ; _ } -> Context
  | None ->
    match row.turn_ref with Some turn -> Direct (Turn turn) | None -> Unlinked
;;

let same left right =
  match left, right with
  | Request a, Request b -> Key.Request_id.equal a b
  | Turn a, Turn b -> Ids.Turn_ref.equal a b
  | Request _, Turn _ | Turn _, Request _ -> false
;;

type outcome = Recorded of string * float | Without_answer | Failed

(* Each member owns its user row and any individual failure. Only the
   execution leader owns the shared reply. Inspect membership only when
   the member's own slot did not answer the question. *)
let resolve ~base_dir ~keeper_name ~request_row identity outcomes =
  let newest = List.rev outcomes in
  let lookup key = List.find_map (fun (other, fact) -> if same key other then Some fact else None) newest in
  let observed = function
    | None -> Reply_awaiting request_row
    | Some Failed -> Reply_failed request_row
    | Some Without_answer -> Reply_without_answer request_row
    | Some (Recorded (reply_row, at)) -> Reply_recorded { request_row; reply_row; at }
  in
  match lookup identity, identity with
  | Some fact, _ -> observed (Some fact)
  | None, Turn _ -> observed None
  | None, Request request ->
    let path =
      Keeper_chat_operation_store.path_for_keeper
        ~keepers_runtime_dir:(Common.keepers_runtime_dir_of_base ~base_path:base_dir)
        ~keeper_name
    in
    match Operation.of_string (Key.Request_id.to_string request) with
    | Error _ -> Reply_unlinked
    | Ok operation_id ->
      match Keeper_chat_operation_inspection.inspect_batch_leader ~path ~operation_id with
      | Error _ -> Reply_unavailable
      | Ok None -> observed None
      | Ok (Some leader) ->
        match Key.Request_id.of_string (Operation.to_string leader) with
        | Ok id -> observed (lookup (Request id))
        | Error _ -> Reply_unlinked
;;

let read ~scope ~base_dir ~keeper_name =
  let rec page outcomes seen cursor =
    let max_total = match cursor with None -> Some 2 | Some _ -> None in
    match Chat.load_history_page_result ~base_dir ~keeper_name ?cursor ?max_total () with
    | Error _ -> Reply_unavailable
    | Ok { history_messages; next_cursor } ->
      scan outcomes seen cursor next_cursor (List.rev history_messages)
  and scan outcomes seen cursor next_cursor = function
    | [] ->
      (match scope, cursor, next_cursor with
       | (Overview | Probe), _, None -> if seen then Reply_unlinked else Reply_never
       | Overview, Some _, Some _ -> Reply_outside_window
       | Overview, None, Some _ | Probe, _, Some _ -> page outcomes seen next_cursor)
    | (row : Chat.chat_message) :: rest ->
      let skip () = scan outcomes seen cursor next_cursor rest in
      match row.disposition, row.role with
      | (Passive_row | Reaction_row _ | Fork_exchange), _
      | Conversation, (System | Tool) -> skip ()
      | Conversation, User when Chat.is_unaddressed_broadcast row -> skip ()
      | Conversation, User ->
        (match address row with
         | Context -> skip ()
         | Unlinked -> Reply_unlinked
         | Direct key -> resolve ~base_dir ~keeper_name ~request_row:row.id key outcomes)
      | Conversation, ((Assistant | Request_failure) as role) ->
        match address row with
        | Context -> skip ()
        | Unlinked -> scan outcomes true cursor next_cursor rest
        | Direct key ->
          let outcome =
            if Keeper_chat_types.Role.equal role Request_failure then Failed
            else if Option.is_some (Keeper_chat_stored_answer.visible_text row)
            then Recorded (row.id, row.ts)
            else Without_answer
          in
          scan ((key, outcome) :: outcomes) true cursor next_cursor rest
  in
  page [] false None
;;
