type refusal =
  | Writer_refused of Slack_turn_admission_laws.reason
  | No_connector_path of string
  | Continuation_unread of string

let no_connector_path_notice = "지금은 이 Keeper가 이 요청을 받을 수 없습니다."
let answer_not_sent_notice = Keeper_chat_run_signal.answer_not_sent_notice

let open_selected ~config ~keeper_name ~chat_writer ~route ~pending_continuation members =
  match Keeper_connector_answer.selection ~chat_writer ~route with
  | None -> Ok ()
  | Some (writer, required) ->
    (* Reading a checkpoint can suspend. Once selected the writer still
       needs a matching cable when that read finishes. *)
    let refused shut =
      No_connector_path
        (Keeper_connector_answer.shut_detail ~what:"a channel request was held"
           ~jack:"out.connector_message" shut)
    in
    let follow ~arrived =
      Patchbay_connector_gate.follow_connector_message ~config ~keeper_name ~writer ~arrived
      |> Result.map_error refused
    in
    let selected =
      if required then Ok true
      else Patchbay_connector_gate.follows_connector_message ~config ~keeper_name ~writer
    in
    match selected with
    | Error shut -> Error (refused shut)
    | Ok false -> Ok ()
    | Ok true ->
      match pending_continuation () with
      | Error detail -> Error (Continuation_unread detail)
      | Ok (Some (_ : Keeper_direct_gate_continuation.pending)) -> follow ~arrived:[]
      | Ok None ->
        follow ~arrived:
          (List.map
             (fun (member : Keeper_chat_operation.t) ->
                Keeper_chat_operation.Operation_id.to_string member.operation_id)
             members)
;;

(* The chat runner also checks admission. A batch can persist user rows
   before it reaches the runner. Apply the common refusal here, on the
   very same writer, before either path can record any message. *)
let open_turn ~config ~keeper_name ~chat_writer ~route ~pending_continuation members =
  match Slack_turn_admission_laws.judge_operator chat_writer with
  | Refuse reason -> Error (Writer_refused reason)
  | Run () | Run_guest_turn ->
    open_selected ~config ~keeper_name ~chat_writer ~route ~pending_continuation members
;;

(* The outbound text and a description of each block and file. *)
let draft_of_reply ({ text; blocks; files; unavailable_files; stage = _ } : Keeper_chat_slack.outgoing_reply) =
  let file ({ filename; title; content_type; size_bytes; stand_in } : Keeper_chat_slack.outgoing_file) =
    Keeper_chat_review.File
      { name = Some filename; title; media_type = content_type; bytes = size_bytes; stand_in }
  in
  let parts =
    List.map file files
    @ List.init unavailable_files (fun _ -> Keeper_chat_review.Unavailable)
    @ List.map (fun block -> Keeper_chat_review.Block block) blocks
  in
  Keeper_chat_review.draft ~private_refs:[] ~text ~parts
;;

let release_answer ~ground ~config ~keeper_name ~chat_writer ~operation_id
    ~message ~route ~tell =
  Keeper_connector_answer.release_draft ~ground ~config ~keeper_name ~chat_writer
    ~operation_id ~message ~route
  |> Option.map (fun release (reply : Keeper_chat_slack.outgoing_reply) ->
       match release ~draft:(draft_of_reply reply) with
       | Ok () -> Ok ()
       | Error _ as held ->
         (* A review can suspend. Check the writer again before queuing
            a private notice. Only the host sees the delivery stage. *)
         (match Keeper_connector_answer.access ~keeper_name ~chat_writer route with
          | Patch_walk_laws.Let_in ->
            tell (Keeper_chat_run_signal.withheld_notice reply.stage)
          | Access_unread | Let_out -> ());
         held)
;;
