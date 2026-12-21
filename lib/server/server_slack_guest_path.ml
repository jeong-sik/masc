type refusal =
  | No_guest_path of string
  | Continuation_unread of string

let no_guest_path_notice = "지금은 이 Keeper가 손님 말을 받지 않아요."

let shut_detail = function
  | Patchbay_runtime.Guest_path_not_wired ->
    "a Slack guest wrote, and no patch wires this Keeper's out.guest_message; \
     the slack-guest-path template does"
  | Guest_path_off { patch_id } ->
    Printf.sprintf
      "a Slack guest wrote, and patch '%s', which wires this Keeper's \
       out.guest_message, is off"
      patch_id
  | Guest_path_not_vouched { patch_id; reason } ->
    Printf.sprintf
      "a Slack guest wrote, and patch '%s' wires this Keeper's \
       out.guest_message but may not open it now: %s"
      patch_id
      (Patchbay_passage.not_delivered_to_string reason)
;;

let follow ~config ~keeper_name ~arrived =
  Patchbay_runtime.follow_guest_message ~config ~keeper_name ~arrived
  |> Result.map_error (fun shut -> No_guest_path (shut_detail shut))
;;

let open_turn ~config ~keeper_name ~(chat_writer : Keeper_turn_principal.chat_writer)
    ~pending_continuation members =
  match chat_writer with
  | Slack_turn_admission_laws.Allowed (_ : Authz_types.User_id.t)
  | Slack_turn_admission_laws.Refused | Slack_turn_admission_laws.Zone_unreadable
  | Slack_turn_admission_laws.Links_off | Slack_turn_admission_laws.No_environment
  | Slack_turn_admission_laws.Not_slack -> Ok ()
  | Slack_turn_admission_laws.Guest ->
    (match pending_continuation () with
     | Error detail -> Error (Continuation_unread detail)
     | Ok (Some (_ : Keeper_direct_gate_continuation.pending)) ->
       follow ~config ~keeper_name ~arrived:[]
     | Ok None ->
       follow ~config ~keeper_name
         ~arrived:
           (List.map
              (fun (member : Keeper_chat_operation.t) ->
                 Keeper_chat_operation.Operation_id.to_string member.operation_id)
              members))
;;
