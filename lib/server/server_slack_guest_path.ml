type refusal =
  | No_guest_path of string
  | Continuation_unread of string

let no_guest_path_notice = "지금은 이 Keeper가 손님 말을 받지 않아요."
let answer_not_sent_notice = "답을 보내지 못했어요."

let shut_detail ~what ~jack = function
  | Patchbay_runtime.Guest_path_not_wired ->
    Printf.sprintf
      "%s, and no patch wires this Keeper's %s; the slack-guest-path template does"
      what jack
  | Guest_path_off { patch_id } ->
    Printf.sprintf "%s, and patch '%s', which wires this Keeper's %s, is off" what
      patch_id jack
  | Guest_path_not_vouched { patch_id; reason } ->
    Printf.sprintf
      "%s, and patch '%s' wires this Keeper's %s but may not open it now: %s" what
      patch_id jack
      (Patchbay_passage.not_delivered_to_string reason)
;;

let follow ~config ~keeper_name ~arrived =
  Patchbay_runtime.follow_guest_message ~config ~keeper_name ~arrived
  |> Result.map_error (fun shut ->
    No_guest_path (shut_detail ~what:"a Slack guest wrote" ~jack:"out.guest_message" shut))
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

(* Whether whoever wrote may hear the Keeper now. One read of the grants
   answers for the moment it is made, so it is asked right before a send. *)
let standing ~keeper_name route : Patchbay_runtime.guest_standing =
  match Keeper_turn_principal.chat_writer ~keeper_name (Some route) with
  | Slack_turn_admission_laws.Guest
  | Slack_turn_admission_laws.Allowed (_ : Authz_types.User_id.t) -> Guest_let_in
  | Slack_turn_admission_laws.Zone_unreadable -> Guest_unread
  | Slack_turn_admission_laws.Refused | Slack_turn_admission_laws.Links_off
  | Slack_turn_admission_laws.No_environment | Slack_turn_admission_laws.Not_slack ->
    Guest_let_out
;;

(* All the guest would be shown, as the walk that reviews it reads it: the
   answer's text, then one line for each file and block under it. *)
let draft_of_reply ({ text; blocks; files } : Keeper_chat_slack.outgoing_reply) =
  let file
      ({ filename; title; content_type; size_bytes; stand_in } :
        Keeper_chat_slack.outgoing_file) =
    let given name = Option.map (fun value -> name, value) in
    `Assoc
      ([ "file", `String filename
       ; "content_type", `String content_type
       ; "bytes", `Int size_bytes
       ]
       @ List.filter_map Fun.id
           [ given "title" (Option.map (fun title -> `String title) title)
           ; given "shown_if_not_uploaded" stand_in
           ])
  in
  let carried = List.map Yojson.Safe.to_string (List.map file files @ blocks) in
  match text, carried with
  | text, [] -> text
  | "", _ :: _ -> String.concat "\n" carried
  | text, _ :: _ -> text ^ "\n\n" ^ String.concat "\n" carried
;;

let held_detail = function
  | Patchbay_runtime.Guest_answer_path_shut shut ->
    shut_detail ~what:"an answer to a Slack guest was not sent" ~jack:"out.guest_answer"
      shut
  | Guest_answer_refused (Review_blocked reason) ->
    "an answer to a Slack guest was not sent: its review blocked it: "
    ^ Patch_walk_names.block_reason_name reason
  | Guest_answer_refused (Review_failed failure) ->
    "an answer to a Slack guest was not sent: its review failed: "
    ^ Patch_walk_names.failure_name failure
  | Guest_answer_refused Guest_not_receiving ->
    "an answer to a Slack guest was not sent: the guest is no longer let in"
  | Guest_answer_refused Guest_standing_unread ->
    "an answer to a Slack guest was not sent: whether the guest is still let in could not \
     be read"
;;

let release_answer ~ground ~config ~keeper_name
    ~(chat_writer : Keeper_turn_principal.chat_writer) ~operation_id ~guest_message ~route
    ~tell =
  match chat_writer with
  | Slack_turn_admission_laws.Allowed (_ : Authz_types.User_id.t)
  | Slack_turn_admission_laws.Refused | Slack_turn_admission_laws.Zone_unreadable
  | Slack_turn_admission_laws.Links_off | Slack_turn_admission_laws.No_environment
  | Slack_turn_admission_laws.Not_slack -> None
  | Slack_turn_admission_laws.Guest ->
    Some
      (fun reply ->
         let standing () = standing ~keeper_name route in
         match
           Patchbay_runtime.follow_guest_answer ~ground ~config ~keeper_name ~operation_id
             ~event:guest_message ~draft:(draft_of_reply reply) ~standing
         with
         | Ok () -> Ok ()
         | Error held ->
           (match standing () with
            | Patchbay_runtime.Guest_let_in | Patchbay_runtime.Guest_unread ->
              tell answer_not_sent_notice
            | Patchbay_runtime.Guest_let_out -> ());
           Error (held_detail held))
;;
