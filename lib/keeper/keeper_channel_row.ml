let event_id (stimulus : Keeper_event_queue.stimulus) =
  match stimulus.payload with
  | Connector_attention { event_id; channel = (_ : Keeper_continuation_channel.t) } ->
    Some event_id
  | Board_routing_pending _ | Board_signal _ | Board_attention _ | Bootstrap
  | Schedule_due _ | Hitl_resolved _ | Ask_answered _ | Completion_authority_rejected _
  | Task_cancelled _ | Workspace_message _ | Delegate_completed _ | Composition_completed _
  | Tool_result_ready _ | Check_run_finished _ | Fork_completed _ | Task_outcome _
  | Patchbay_event _ -> None
;;

(* A post that called the owner waits in the queue like any other. The cable
   that brought it may be off, or its channel taken out, by the time a turn
   can open (RFC a-cable-brings-the-posts-that-call-the-owner D6). *)
let owner_mention_standing ~base_path ~keeper_name item =
  match Slack_message_admission.owner_mention_channel item with
  | None -> `Stands
  | Some channel_id ->
    let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
    (match Patchbay_connector_path.read_owner_mention ~config_root ~keeper_name ~channel_id with
     | Ok (Some _) -> `Stands
     | Ok None -> `Withdrawn
     | Error () -> `Unread)
;;

type opening =
  | Opens
  | Opens_nothing
  | Not_read of Keeper_external_attention.read_error

let opening_of_messages ~base_path ~keeper_name event_ids =
  let stands ((_ : string), item) =
    match owner_mention_standing ~base_path ~keeper_name item with
    | `Stands -> true
    | `Withdrawn | `Unread -> false
  in
  match
    Keeper_external_attention.recorded_items_by_event_ids ~base_path ~keeper_name ~event_ids
  with
  | Ok items -> if List.exists stands items then Opens else Opens_nothing
  (* What the log holds has to be repaired first. *)
  | Error
      ( Keeper_external_attention.Malformed_line _
      | Keeper_external_attention.Incomplete_tail _
      | Keeper_external_attention.Non_regular_file _ ) -> Opens_nothing
  | Error
      (( Keeper_external_attention.Io_failed _
       | Keeper_external_attention.Settlement_failed _ ) as error) -> Not_read error
;;

let opening ~base_path ~keeper_name rows =
  let rec look event_ids rows =
    match Seq.uncons rows with
    | Some (row, rest) ->
      (match event_id row with
       | None -> Opens
       | Some id -> look (id :: event_ids) rest)
    | None ->
      (match event_ids with
       | [] -> Opens_nothing
       | _ :: _ -> opening_of_messages ~base_path ~keeper_name event_ids)
  in
  look [] rows
;;
