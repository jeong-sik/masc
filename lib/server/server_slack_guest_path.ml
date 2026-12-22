type refusal =
  | No_guest_path of string
  | Continuation_unread of string

let no_guest_path_notice = "지금은 이 Keeper가 손님 말을 받지 않아요."

let follow ~config ~keeper_name ~arrived =
  match Patchbay_runtime.follow_guest_message ~config ~keeper_name ~arrived with
  | Patchbay_runtime.Into_guest_turn -> Ok ()
  | Patchbay_runtime.No_guest_path ->
    Error
      (No_guest_path
         "a Slack guest wrote, and no enabled patch wires this Keeper's \
          out.guest_message; the slack-guest-path template does")
  | Patchbay_runtime.Guest_path_closed { patch_id; reason } ->
    Error
      (No_guest_path
         (Printf.sprintf
            "a Slack guest wrote, and patch '%s' wires this Keeper's \
             out.guest_message but does not open it now: %s"
            patch_id
            (Patchbay_passage.not_delivered_to_string reason)))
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
