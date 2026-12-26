(* The cable sees only the established standing and whether admission requires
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

(* The actor the queue admitted has to be the one read now, in the same role.
   Discord's adapter checks its own installation and destination at each
   send. *)
let access_of ~(chat_writer : Keeper_chat_writer.t) (now : Keeper_chat_writer.t) :
  Patch_walk_laws.writer_access =
  match now with
  | Slack_turn_admission_laws.Zone_unreadable -> Access_unread
  | Guest -> if chat_writer = Slack_turn_admission_laws.Guest then Let_in else Let_out
  | Allowed user -> (
      match chat_writer with
      | Allowed expected when Authz_types.User_id.equal expected user -> Let_in
      | Allowed _ | Guest | Refused | Not_slack | Zone_unreadable
      | Links_off | No_environment -> Let_out)
  | Not_slack ->
    if chat_writer = Slack_turn_admission_laws.Not_slack then Let_in else Let_out
  | Refused | Links_off | No_environment -> Let_out
;;

let access ~keeper_name ~chat_writer route =
  access_of ~chat_writer (Keeper_chat_writer.of_route ~keeper_name (Some route))
;;

let not_admitted = "a channel answer was held: the writer is no longer admitted"

let standing_unread =
  "a channel answer was held: the writer's current standing could not be read"
;;

let held_detail = function
  | Patchbay_connector_gate.Connector_answer_path_shut shut ->
    shut_detail ~what:"a channel answer was held" ~jack:"out.connector_answer" shut
  | Connector_answer_stays { patch_id; why } -> (
      match why with
      | Patch_walk_laws.Held_closed reason ->
        shut_detail ~what:"a channel answer was held" ~jack:"out.connector_answer"
          (Patchbay_connector_gate.Connector_path_not_vouched { patch_id; reason })
      | Held_blocked reason ->
        "a channel answer was held: its review blocked it: "
        ^ Patch_walk_names.block_reason_name reason
      | Held_failed failure ->
        "a channel answer was held: its review failed: "
        ^ Patch_walk_names.failure_name failure
      | Held_path_changed ->
        "the reply path or reviewer changed while the draft was held"
      | Held_let_out -> not_admitted
      | Held_access_unread -> standing_unread)
;;

(* What an unread cable holds is unknown, so the answer stays, also when the
   wiring is mended before the answer is written. *)
let hold ~ground ~config ~keeper_name ~chat_writer ~operation_id ~message ~route ~access =
  match selection ~chat_writer ~route with
  | None -> None
  | Some (writer, required) -> (
      match Patchbay_connector_gate.connector_answer_route ~config ~keeper_name ~required ~writer with
      | Ok Outside_text_laws.Goes_direct -> None
      | Error shut ->
        Some
          (fun ~draft:_ ->
             Error (held_detail (Patchbay_connector_gate.Connector_answer_path_shut shut)))
      | Ok Passes_cable ->
        Some
          (fun ~draft ->
             (* Nobody decides on the text that is answered, so it is masked as a log is. *)
             let event = Keeper_chat_review.text message |> Observability_redact.redact_text in
             Patchbay_connector_gate.follow_connector_answer ~writer ~ground ~config ~keeper_name
               ~operation_id ~event ~draft ~access
             |> Result.map_error held_detail))
;;

let release_draft ~ground ~config ~keeper_name ~chat_writer ~operation_id ~message ~route =
  hold ~ground ~config ~keeper_name ~chat_writer ~operation_id ~message ~route
    ~access:(fun () -> access ~keeper_name ~chat_writer route)
;;

let release_post ~ground ~config ~keeper_name ~operation_id ~message route ~draft =
  let writer () = Keeper_chat_writer.takes_posts ~keeper_name (Some route) in
  match writer () with
  | Error (Keeper_chat_writer.To_a_guest | To_someone_refused) -> Error not_admitted
  | Error To_someone_unread -> Error standing_unread
  | Ok chat_writer ->
    let access () =
      match writer () with
      | Ok now -> access_of ~chat_writer now
      | Error (Keeper_chat_writer.To_a_guest | To_someone_refused) -> Patch_walk_laws.Let_out
      | Error To_someone_unread -> Patch_walk_laws.Access_unread
    in
    (match
       hold ~ground ~config ~keeper_name ~chat_writer ~operation_id ~message ~route ~access
     with
     | None -> Ok ()
     | Some release -> release ~draft)
;;
