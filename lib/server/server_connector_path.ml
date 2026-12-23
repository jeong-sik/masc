type refusal =
  | Writer_refused of Slack_turn_admission_laws.reason
  | No_connector_path of string
  | Continuation_unread of string

let no_connector_path_notice = "지금은 이 Keeper가 이 요청을 받을 수 없어요."
let answer_not_sent_notice = Keeper_chat_run_signal.answer_not_sent_notice

let shut_detail ~what ~jack = function
  | Patchbay_connector_gate.Connector_path_not_wired ->
    Printf.sprintf
      "%s, and no patch wires this Keeper's %s; the connector-path template does"
      what jack
  | Connector_path_unread ->
    Printf.sprintf "%s because this Keeper's %s wiring could not be read" what jack
  | Connector_path_off { patch_id } ->
    Printf.sprintf "%s, and patch '%s', which wires this Keeper's %s, is off" what
      patch_id jack
  | Connector_path_not_vouched { patch_id; reason } ->
    Printf.sprintf
      "%s, and patch '%s' wires this Keeper's %s but may not open it now: %s" what
      patch_id jack
      (Patchbay_passage.not_delivered_to_string reason)
;;

(* Account and channel admission remain the callers' responsibility. The
   cable sees only the established standing and whether admission requires
   an explicit route. A non-Slack turn is not necessarily a channel turn. *)
let selection ~(chat_writer : Keeper_chat_writer.t)
    ~(route : Keeper_continuation_channel.t) =
  match chat_writer with
  | Slack_turn_admission_laws.Guest -> Some (Outside_text_laws.Guest, true)
  | Allowed _ -> Some (Outside_text_laws.Linked_person, false)
  | Not_slack -> (
      match route with
      | Discord _ -> Some (Outside_text_laws.Stranger, false)
      | Dashboard _ | Slack _ | Telegram _ | Imessage _ | Gate _
      | Keeper _ | Unrouted _ -> None)
  | Refused | Zone_unreadable | Links_off | No_environment -> None
;;

let open_selected ~config ~keeper_name ~chat_writer ~route ~pending_continuation members =
  match selection ~chat_writer ~route with
  | None -> Ok ()
  | Some (writer, required) ->
    (* Reading a checkpoint can suspend. Once selected the writer still
       needs a matching cable when that read finishes. *)
    let refused shut =
      No_connector_path
        (shut_detail ~what:"a channel request was held" ~jack:"out.connector_message" shut)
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

(* Re-read the actor the queue admitted, including their role. Discord's
   adapter checks its own installation and destination at each send. *)
let standing ~keeper_name ~chat_writer route : Patchbay_connector_gate.connector_standing =
  match Keeper_chat_writer.of_route ~keeper_name (Some route) with
  | Slack_turn_admission_laws.Zone_unreadable -> Connector_unread
  | Guest -> if chat_writer = Slack_turn_admission_laws.Guest then Connector_let_in
             else Connector_let_out
  | Allowed user -> (
      match chat_writer with
      | Allowed expected when Authz_types.User_id.equal expected user -> Connector_let_in
      | Allowed _ | Guest | Refused | Not_slack | Zone_unreadable
      | Links_off | No_environment -> Connector_let_out)
  | Not_slack ->
      if chat_writer = Slack_turn_admission_laws.Not_slack then Connector_let_in
      else Connector_let_out
  | Refused | Links_off | No_environment -> Connector_let_out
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

let held_detail = function
  | Patchbay_connector_gate.Connector_answer_path_shut shut ->
    shut_detail ~what:"a channel answer was held" ~jack:"out.connector_answer"
      shut
  | Connector_answer_refused (Review_blocked reason) ->
    "a channel answer was held: its review blocked it: "
    ^ Patch_walk_names.block_reason_name reason
  | Connector_answer_refused (Review_failed failure) ->
    "a channel answer was held: its review failed: "
    ^ Patch_walk_names.failure_name failure
  | Connector_answer_refused Connector_review_changed ->
    "the reply path or reviewer changed while the draft was held"
  | Connector_answer_refused Connector_not_receiving ->
    "a channel answer was held: the writer is no longer admitted"
  | Connector_answer_refused Connector_standing_unread ->
    "a channel answer was held: the writer's current standing could not \
     be read"
;;

let release_draft ~ground ~config ~keeper_name ~chat_writer ~operation_id
    ~message ~route =
  match selection ~chat_writer ~route with
  | None -> None
  | Some (writer, required) ->
    let guarded =
      if required then Ok true
      else Patchbay_connector_gate.guards_connector_answer ~config ~keeper_name ~writer
    in
    let standing () = standing ~keeper_name ~chat_writer route in
    match guarded with
    | Ok false -> None
    | Error shut -> Some (fun ~draft:_ -> Error (held_detail (Connector_answer_path_shut shut)))
    | Ok true ->
      Some
        (fun ~draft ->
           match
             Patchbay_connector_gate.follow_connector_answer ~ground ~config ~keeper_name
               ~writer ~operation_id ~event:(Keeper_chat_review.text message) ~draft ~standing
           with
           | Ok () -> Ok ()
           | Error held -> Error (held_detail held))
;;

let release_answer ~ground ~config ~keeper_name ~chat_writer ~operation_id
    ~message ~route ~tell =
  release_draft ~ground ~config ~keeper_name ~chat_writer ~operation_id
    ~message ~route
  |> Option.map (fun release (reply : Keeper_chat_slack.outgoing_reply) ->
       match release ~draft:(draft_of_reply reply) with
       | Ok () -> Ok ()
       | Error _ as held ->
         (* A review can suspend. Check the writer again before queuing
            a private notice. Only the host sees the delivery stage. *)
         (match standing ~keeper_name ~chat_writer route with
          | Patchbay_connector_gate.Connector_let_in ->
            tell (Keeper_chat_run_signal.withheld_notice reply.stage)
          | Connector_unread | Connector_let_out -> ());
         held)
;;
