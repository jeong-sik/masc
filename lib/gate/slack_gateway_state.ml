(* Slack Socket Mode — pure state machine. See slack_gateway_state.mli.
   Zero I/O. The I/O layer (Slack_socket_client, follow-up) reads envelopes off
   the WSS connection built on Wss_connection, feeds them as [input],
   and runs the returned [gateway_effect] list. *)

type reconnect_waits =
  { first_wait_sec : float
  ; max_wait_sec : float
  }

(* The wait doubles once per earlier try and stops growing at the longest,
   so a long run of failures neither overflows nor loops past it. *)
let next_wait_sec { first_wait_sec; max_wait_sec } attempts =
  let rec grow wait doublings =
    if doublings <= 0 || wait >= max_wait_sec then Float.min wait max_wait_sec
    else grow (wait *. 2.0) (doublings - 1)
  in
  grow first_wait_sec attempts
;;

type envelope_kind =
  | Hello_env of { app_id : string option }
  | Events_api_env
  | Disconnect_env of { reason : string }
  | Reconnect_env
  | Interactive_env
  | Ignored_env of string

type file_access = Slack_file_object.access =
  | Visible
  | Check_file_info
  | Unknown_access of string
  | Malformed_access

type inbound_file = Slack_file_object.t =
  { if_id : string
  ; if_creator : Slack_file_object.creator option
  ; if_name : string option
  ; if_mimetype : string option
  ; if_size : int option
  ; if_permalink : string option
  ; if_access : file_access option
  ; if_url_private : string option
  ; if_url_private_download : string option
  ; if_preview_url : string option
  }

type conversation_kind =
  | Public_channel
  | Private_channel
  | Direct_message
  | Group_direct_message
  | App_home_messages

let channel_type_of_conversation_kind = function
  | Public_channel -> "channel"
  | Private_channel -> "group"
  | Direct_message -> "im"
  | Group_direct_message -> "mpim"
  | App_home_messages -> "app_home"

let conversation_kind_of_channel_type value =
  List.find_opt (fun kind -> String.equal value (channel_type_of_conversation_kind kind))
    [ Public_channel; Private_channel; Direct_message; Group_direct_message; App_home_messages ]

type app_context_entity =
  | Channel_context of { channel_id : string; team_id : string option }
  | Message_context of { channel_id : string; message_ts : string; team_id : string option }
  | Other_context of { entity_type : string }

let format_app_context_entity = function
  | Channel_context { channel_id; team_id = None } -> "channel:" ^ channel_id
  | Channel_context { channel_id; team_id = Some team_id } ->
    Printf.sprintf "channel:%s(team:%s)" channel_id team_id
  | Message_context { channel_id; message_ts; team_id = None } ->
    Printf.sprintf "message:%s@%s" channel_id message_ts
  | Message_context { channel_id; message_ts; team_id = Some team_id } ->
    Printf.sprintf "message:%s@%s(team:%s)" channel_id message_ts team_id
  | Other_context { entity_type } -> entity_type

type message_coordinates = { channel_id : string; ts : string }

type skipped_event =
  | Unhandled of string
  | Invalid_bot_identity of message_coordinates option

type slack_event =
  | Message_create of
      { channel_id : string
      ; thread_ts : string option
      ; user_id : string
      ; user_name : string option
      ; text : string
      ; blocks : Slack_block_text.t
      ; ts : string
      ; parent_user_id : string option
      ; mentioned_user_ids : string list
      ; mentions_bot : bool
      ; bot_id : string option
      ; files : inbound_file list
      ; conversation : conversation_kind option
      ; team_id : string option
      ; sender_team_id : string option
      ; context_entities : app_context_entity list
      }
  | App_mention of
      { channel_id : string
      ; conversation : conversation_kind option
      ; thread_ts : string option
      ; user_id : string
      ; user_name : string option
      ; text : string
      ; blocks : Slack_block_text.t
      ; ts : string
      ; bot_id : string option
      ; files : inbound_file list
      ; team_id : string option
      ; sender_team_id : string option
      }
  | Reaction_added of
      { channel_id : string
      ; message_ts : string
      ; user_id : string
      ; reaction : string
      ; message_author_id : string option
      ; conversation : conversation_kind option
      ; event_ts : string
      ; team_id : string option
      }
  | Agent_session_stopped of
      { user_id : string
      ; channel_id : string
      ; thread_ts : string
      ; event_ts : string
      ; team_id : string option
      }
  | Feedback_given of
      { feedback : Slack_feedback.t
      ; user_id : string
      ; user_team_id : string option
      ; channel_id : string
      ; message_ts : string
      ; team_id : string option
      }
  | Question_submitted of Slack_ask_choice.press
  | Tool_approval_action of
      { channel_id : string
      ; message_ts : string
      ; thread_ts : string option
      ; user_id : string
      ; keeper_name : string
      ; approval_id : string
      ; decision : Slack_tool_approval.decision
      ; team_id : string option
      ; user_team_id : string option
      }
  | App_home_opened of
      { channel_id : string
      ; user_id : string
      ; tab : string
      ; context_entities : app_context_entity list
      ; team_id : string option
      }
  | App_context_changed of
      { user_id : string option
      ; context_entities : app_context_entity list
      ; team_id : string option
      }
  | Agent_session_title_changed of
      { channel_id : string
      ; thread_ts : string
      ; title : string
      ; team_id : string option
      }
  | Ignored_event of skipped_event

type envelope =
  { kind : envelope_kind
  ; envelope_id : string option
  ; event : slack_event option
  }

type connection_state =
  | Disconnected
  | Awaiting_hello
  | Connected
  | Reconnect_pending of { backoff_until_mono : float; reason : string }
  | Failed of Slack_app.close_reason

let same_phase previous next =
  match previous, next with
  | Disconnected, Disconnected
  | Awaiting_hello, Awaiting_hello
  | Connected, Connected
  | Reconnect_pending _, Reconnect_pending _ ->
    true
  | Failed previous, Failed next -> Slack_app.close_reason_equal previous next
  | (Disconnected | Awaiting_hello | Connected | Reconnect_pending _ | Failed _),
    (Disconnected | Awaiting_hello | Connected | Reconnect_pending _ | Failed _) -> false

type input =
  | Connect_requested
  | Apps_connections_open_succeeded of { url : string }
  | Apps_connections_open_failed of { error : Slack_app.slack_call_error }
  | Envelope_received of envelope
  | Envelope_parse_error of string
  | Wss_closed of { reason : string }
  | Hello_timeout
  | Backoff_elapsed
  | Identity_rejected of Slack_app.identity_rejection

type ignored_reason =
  | Bot_echo
  | Bot_thread_reserved
  | Observational_event
  | Empty_message
  | Oversized_message
  | Sender_not_linked
  | Sender_not_allowed
  | Sender_unjudged
  | Link_code_sent
  | Owner_code_sent
  | Guest_code_sent

type ingress_receipt = Durable_accepted | Intentionally_ignored of ignored_reason
type ingress_refusal = Retryable_refusal of string

type delivery = { envelope_id : string option; event : slack_event }

type gateway_effect =
  | Apps_connections_open
  | Open_wss of { url : string }
  | Close_wss
  | Send_ack of { envelope_id : string }
  | Report_invalid_bot_identity of message_coordinates option
  | Emit_event of delivery
  | Emit_ambient of delivery
  | Emit_thread_message of delivery
  | Schedule_backoff of { delay_sec : float }
  | Log of { level : [ `Info | `Warn | `Error ]; message : string }

type trigger_policy =
  | Mention_only
  | Mention_or_thread
  | All

let trigger_policy_to_string = function
  | Mention_only -> "mention_only"
  | Mention_or_thread -> "mention_or_thread"
  | All -> "all"
;;

let parse_trigger_policy raw =
  match String.trim raw with
  | "mention_only" -> Ok Mention_only
  | "mention_or_thread" -> Ok Mention_or_thread
  | "all" -> Ok All
  | other ->
    Error
      (Printf.sprintf
         "unknown trigger_policy: %S (expected mention_only, mention_or_thread or all)" other)
;;

type config =
  { trigger_policy : trigger_policy
  ; bot_user_id : string option
  ; reconnect_waits : reconnect_waits
  }

type t =
  { state : connection_state
  ; config : config
  ; reconnect_attempts : int
  }

let awaiting_hello_timeout_seconds = 30.0

let create ~config = { state = Disconnected; config; reconnect_attempts = 0 }
let state t = t.state
let config t = t.config

(* The trigger policy is the one field of [config] an operator changes while
   the gateway runs. The state machine stays pure: the I/O layer hands in the
   current policy on each step rather than this module reading a setting.

   A [config] whose policy is stale would decide with the boot-time answer and
   say nothing about it, so the caller that owns the step loop is the one place
   that must apply this. *)
let with_trigger_policy t trigger_policy =
  { t with config = { t.config with trigger_policy } }

(* What the policy makes of one event. A direct message is written to the app
   itself, so no policy narrows it: the policy says which channel messages the
   app answers. Whose messages it answers is the sender gate's to say.

   [Thread_reply] is the case the state machine cannot settle: whether a
   person's reply in a channel thread starts a turn depends on whether the
   Keeper joined that thread, which only the host's records know (RFC
   a-keeper-has-its-own-slack-app §3.5). *)
type admission =
  | Turn
  | Thread_reply
  | Not_a_turn

let turn_if condition = if condition then Turn else Not_a_turn

let is_self bot_user_id user_id =
  match bot_user_id with
  | Some id -> String.equal id user_id
  | None -> false
;;

let admission (cfg : config) = function
  | Message_create m -> (
      match cfg.trigger_policy, m.conversation with
      | (All | Mention_only | Mention_or_thread), Some (Direct_message | App_home_messages) ->
        (* The app's own replies in the DM arrive here too; they are not a
           person talking to it. *)
        turn_if (Option.is_none m.bot_id)
      | All, (None | Some (Public_channel | Private_channel | Group_direct_message)) -> Turn
      | Mention_only, (None | Some (Public_channel | Private_channel | Group_direct_message)) ->
        turn_if m.mentions_bot
      | Mention_or_thread, (None | Some (Public_channel | Private_channel | Group_direct_message)) -> (
        match m.mentions_bot, m.thread_ts, m.bot_id with
        | true, (Some _ | None), (Some _ | None) -> Turn
        | false, Some _, None -> Thread_reply
        | false, Some _, Some _ ->
          (* A bot's thread post: the host's loop guard drops it, as before. *)
          Turn
        | false, None, (Some _ | None) -> Not_a_turn))
  | App_mention _ ->
    (* An app_mention is, by definition, a mention, and every policy answers
       mentions. *)
    Turn
  | Reaction_added { message_author_id; user_id; _ } ->
    (* A reaction on this app's own message is said to the Keeper (RFC
       a-keeper-uses-slack-to-the-full §3.3). [Mention_only] closes it: a
       reaction mentions no one, so under that policy it is only counted
       (user decision 2026-12-18). *)
    let on_own_message =
      Option.fold ~none:false ~some:(is_self cfg.bot_user_id) message_author_id
      && not (is_self cfg.bot_user_id user_id)
    in
    (match cfg.trigger_policy with
     | Mention_only -> Not_a_turn
     | All | Mention_or_thread -> turn_if on_own_message)
  | Agent_session_stopped _ ->
    (* The policy chooses which messages start turns. The stop button is not
       a message: it reaches only work that answers its own thread. *)
    Turn
  | Feedback_given _ ->
    (* The host checks the current owner before counting a rating. *)
    Turn
  | Question_submitted _ | Tool_approval_action _ ->
    (* A tool approval button starts no turn; the host enforces authorization
       and settles the waiting call. *)
    Turn
  | App_home_opened _ | App_context_changed _ | Agent_session_title_changed _ ->
    (* Observational agent_view events: routed to host for metrics/logging and
       immediately ACKed; never start a turn. *)
    Turn
  | Ignored_event _ -> Not_a_turn
;;

let ack_effect (env : envelope) =
  match env.envelope_id with Some id -> [ Send_ack { envelope_id = id } ] | None -> []
;;

let enter_reconnect_pending t ~now_mono ~reason =
  let delay = next_wait_sec t.config.reconnect_waits t.reconnect_attempts in
  let backoff_until_mono = now_mono +. delay in
  let t =
    { t with
      state = Reconnect_pending { backoff_until_mono; reason }
    ; reconnect_attempts = t.reconnect_attempts + 1
    }
  in
  (t, delay)
;;

let step t ~now_mono input =
  let log lvl msg = [ Log { level = lvl; message = msg } ] in
  match (t.state, input) with
  | (Disconnected | Reconnect_pending _), Connect_requested ->
    let t = { t with state = Awaiting_hello; reconnect_attempts = 0 } in
    (t, [ Apps_connections_open ])
  | Awaiting_hello, Apps_connections_open_succeeded { url } ->
    (t, [ Open_wss { url } ])
  | Awaiting_hello, Apps_connections_open_failed { error } -> (
    let detail = Slack_app.call_error_to_string error in
    match Slack_app.retryable error with
    | true ->
      let t, delay = enter_reconnect_pending t ~now_mono ~reason:detail in
      (t, Schedule_backoff { delay_sec = delay } :: log `Warn ("apps.connections.open failed: " ^ detail))
    | false ->
      (* RFC a-keeper-has-its-own-slack-app §3.3: a wrong or revoked
         app-level token is not retried forever. *)
      let reason = Slack_app.Rejected error in
      ( { t with state = Failed reason }
      , Close_wss :: log `Error ("slack app closed: " ^ Slack_app.close_reason_to_string reason) ))
  | (Awaiting_hello | Connected | Reconnect_pending _), Identity_rejected rejection ->
    (* RFC a-keeper-has-its-own-slack-app §3.3. Envelopes still queued after
       this reach [Failed] and are neither delivered nor ACKed. *)
    let reason = Slack_app.Identity rejection in
    ( { t with state = Failed reason }
    , Close_wss :: log `Error ("slack app closed: " ^ Slack_app.close_reason_to_string reason) )
  | Awaiting_hello, Envelope_received { kind = Hello_env _; _ } ->
    ({ t with state = Connected; reconnect_attempts = 0 }, log `Info "slack socket mode connected")
  | Connected, Envelope_received
      ({ kind = Events_api_env; event = Some (Ignored_event (Invalid_bot_identity coordinates)); _ } as env) ->
    (t, ack_effect env @ [ Report_invalid_bot_identity coordinates ])
  | Connected, Envelope_received ({ kind = Events_api_env; event; envelope_id; _ } as env) ->
    let ack = ack_effect env in
    let emit =
      match event with
      | None -> []
      | Some e -> (
        match admission t.config e with
        | Turn -> [ Emit_event { envelope_id; event = e } ]
        | Thread_reply -> [ Emit_thread_message { envelope_id; event = e } ]
        | Not_a_turn -> (
          match e with
          (* Parity with the Discord FSM: a policy-failing message from a
             human is still conversation in a channel the bot sits in —
             surface it for record-only ambient handling. Bot/app authors are
             dropped here (loop guard; the gateway keeps its own defense on
             the turn path). *)
          | Message_create { bot_id = None; _ } -> [ Emit_ambient { envelope_id; event = e } ]
          (* A reaction on someone else's message is ambient signal; the
             bot's own reaction is echo. *)
          | Reaction_added { user_id; _ } when not (is_self t.config.bot_user_id user_id) ->
            [ Emit_ambient { envelope_id; event = e } ]
          | Message_create { bot_id = Some _; _ }
          | Reaction_added _
          | App_mention _
          | Agent_session_stopped _
          | Feedback_given _
          | Question_submitted _ | Tool_approval_action _
          | App_home_opened _
          | App_context_changed _
          | Agent_session_title_changed _
          | Ignored_event _ ->
            []))
    in
    (* Emitted events carry their original envelope into host admission. Only
       its durable receipt authorizes ACK; ignored/control events need no host
       work. No seen set consumes a retry before host acceptance. *)
    (t, match emit with [] -> ack | _ :: _ -> emit)
  | Connected, Envelope_received ({ kind = Hello_env _; _ } as env) ->
    (* A mid-stream hello is unexpected; ack it and log, do not change state. *)
    (t, ack_effect env @ log `Warn "unexpected hello envelope while connected")
  | Connected, Envelope_received ({ kind = Disconnect_env { reason }; _ } as env) ->
    let t, delay = enter_reconnect_pending t ~now_mono ~reason in
    ( t
    , ack_effect env @ [ Close_wss; Schedule_backoff { delay_sec = delay } ]
      @ log `Info ("slack disconnect envelope: " ^ reason) )
  | Connected, Envelope_received ({ kind = Reconnect_env; _ } as env) ->
    let t, delay = enter_reconnect_pending t ~now_mono ~reason:"reconnect envelope" in
    (t, ack_effect env @ [ Close_wss; Schedule_backoff { delay_sec = delay } ])
  | Connected, Envelope_received ({ kind = Interactive_env; event; envelope_id } as env) ->
    (match event with
     | Some ((Question_submitted _ | Feedback_given _) as event) ->
       (* Slack's three-second receipt is independent of queue admission.
          The socket owner sends it before dispatch, exactly once. *)
       (t, ack_effect env @ [ Emit_event { envelope_id = None; event } ])
     | Some (Tool_approval_action _ as e) ->
       (* The host handles the click, then its receipt ACKs the envelope. *)
       (t, [ Emit_event { envelope_id; event = e } ])
     | Some (Ignored_event (Unhandled reason)) ->
       (t, ack_effect env @ log `Info ("slack interactive payload ignored: " ^ reason))
     | Some (Ignored_event (Invalid_bot_identity _))
     | Some
         ( Message_create _ | App_mention _ | Reaction_added _
         | Agent_session_stopped _ | App_home_opened _ | App_context_changed _
         | Agent_session_title_changed _ )
     | None ->
       (t, ack_effect env))
  | Connected, Envelope_received ({ kind = Ignored_env _; _ } as env) ->
    (* Envelope type we don't surface (slash_commands): ack only. *)
    (t, ack_effect env)
  | (Disconnected | Awaiting_hello | Connected | Reconnect_pending _), Envelope_parse_error msg ->
    (t, log `Warn ("envelope parse error: " ^ msg))
  (* [Close_wss] also when Slack ended the connection: our end of the socket is
     still open, and an ACK could be written to it during the wait. *)
  | Connected, Wss_closed { reason } ->
    let t, delay = enter_reconnect_pending t ~now_mono ~reason in
    ( t
    , [ Close_wss; Schedule_backoff { delay_sec = delay } ]
      @ log `Info ("wss closed: " ^ reason) )
  | Awaiting_hello, Wss_closed { reason } ->
    let t, delay = enter_reconnect_pending t ~now_mono ~reason in
    ( t
    , [ Close_wss; Schedule_backoff { delay_sec = delay } ]
      @ log `Warn ("wss closed before hello: " ^ reason) )
  | Awaiting_hello, Hello_timeout ->
    let t, delay = enter_reconnect_pending t ~now_mono ~reason:"hello timeout" in
    ( t
    , [ Close_wss; Schedule_backoff { delay_sec = delay } ]
      @ log `Warn "slack socket mode hello timeout; closing and reconnecting" )
  | Reconnect_pending _, Backoff_elapsed ->
    let t = { t with state = Awaiting_hello } in
    (t, [ Apps_connections_open ])
  | Failed _, Envelope_received { envelope_id; _ } ->
    (* Neither delivered nor ACKed: Slack sends it again over another
       connection of the same app, if it has one. *)
    ( t
    , log `Info
        ("slack app closed; envelope left unacknowledged: "
         ^ Option.value envelope_id ~default:"(no envelope id)") )
  | ( Disconnected
    , ( Apps_connections_open_succeeded _ | Apps_connections_open_failed _ | Envelope_received _
      | Wss_closed _ | Hello_timeout | Backoff_elapsed | Identity_rejected _ ) )
  | ( Connected
    , ( Connect_requested | Apps_connections_open_succeeded _ | Apps_connections_open_failed _
      | Hello_timeout | Backoff_elapsed ) )
  | (Awaiting_hello, (Connect_requested | Envelope_received _ | Backoff_elapsed))
  | ( Reconnect_pending _
    , ( Apps_connections_open_succeeded _ | Apps_connections_open_failed _ | Envelope_received _
      | Wss_closed _ | Hello_timeout ) )
  | ( Failed _
    , ( Connect_requested | Apps_connections_open_succeeded _ | Apps_connections_open_failed _
      | Envelope_parse_error _ | Wss_closed _ | Hello_timeout | Backoff_elapsed
      | Identity_rejected _ ) ) ->
    (t, log `Warn "slack gateway: input unexpected in current state")


(* ---- JSON parsing ---- *)

let as_string = function `String s -> Some s | _ -> None

let string_field key json =
  match Option.bind (Json_util.assoc_member_opt key json) as_string with
  | Some s -> s
  | None -> ""
;;

let string_field_opt key json =
  Option.bind (Json_util.assoc_member_opt key json) as_string

let object_field key json =
  match Json_util.assoc_member_opt key json with
  | Some (`Assoc _ as obj) -> Ok obj
  | Some _ -> Error (key ^ " must be an object")
  | None -> Error (key ^ " missing")
;;

let file_lines files =
  List.map
    (fun f ->
      let name =
        match f.if_name with
        | Some n -> n
        | None -> "(unnamed file " ^ f.if_id ^ ")"
      in
      let detail part = match part with None -> "" | Some s -> " \xc2\xb7 " ^ s in
      let size =
        detail (Option.map (fun n -> Printf.sprintf "%d bytes" n) f.if_size)
      in
      let mime = detail f.if_mimetype in
      let where =
        match f.if_access with
        (* Slack Connect sends only the ID until the app asks [files.info];
           the turn that asks may still read the file, so this line says what
           the event held and not whether the file is readable. *)
        | Some Check_file_info ->
          " \xc2\xb7 from Slack Connect, which first sends only a file's ID"
        | Some (Unknown_access _ | Malformed_access) -> ""
        | Some Visible | None ->
          (match f.if_permalink with None -> "" | Some url -> " " ^ url)
      in
      Printf.sprintf "[file] %s%s%s%s" name size mime where)
    files
;;

let text_with_files ~text ~files =
  match file_lines files with
  | [] -> text
  | lines ->
    String.concat "\n" (if String.trim text = "" then lines else text :: lines)
;;

type message_authorship =
  | Written_by_person
  | Room_change of string

(* A person wrote it: no subtype, a file share, a thread reply also sent to the
   channel, or a /me line. Every other subtype is something else happening in
   the room (an edit, a deletion, a join, a bot or integration post), even when
   it carries text. *)
let message_authorship = function
  | None | Some ("file_share" | "thread_broadcast" | "me_message") ->
    Written_by_person
  | Some subtype -> Room_change subtype
;;

(* Slack docs name the viewing context object [context] on event references
   and [app_context] in migration guides; accept either key cleanly. *)
let decode_context_entities payload =
  let context_obj =
    match Json_util.assoc_member_opt "context" payload with
    | Some (`Assoc _ as obj) -> Some obj
    | Some _ | None ->
      (match Json_util.assoc_member_opt "app_context" payload with
       | Some (`Assoc _ as obj) -> Some obj
       | Some _ | None -> None)
  in
  match Option.bind context_obj (Json_util.assoc_member_opt "entities") with
  | Some (`List items) ->
    List.filter_map
      (fun item ->
         let entity_type = string_field "type" item in
         let team_id = string_field_opt "team_id" item in
         match entity_type with
         | "" -> None
         | "slack#/types/channel_id" ->
           (match string_field_opt "value" item with
            | Some channel_id when not (String.equal channel_id "") ->
              Some (Channel_context { channel_id; team_id })
            | Some _ | None -> None)
         | "slack#/types/message_context" ->
           (match object_field "value" item with
            | Ok value ->
              let channel_id = string_field "channel_id" value in
              let message_ts = string_field "message_ts" value in
              if String.equal channel_id "" || String.equal message_ts "" then None
              else Some (Message_context { channel_id; message_ts; team_id })
            | Error _ -> None)
         | other -> Some (Other_context { entity_type = other }))
      items
  | Some _ | None -> []
;;

let non_empty_opt = function
  | Some s when not (String.equal (String.trim s) "") -> Some s
  | Some _ | None -> None
;;

let message_conversation payload =
  Option.bind (string_field_opt "channel_type" payload) conversation_kind_of_channel_type
;;

let unhandled reason = Ignored_event (Unhandled reason)

(* A conflicting bot payload cannot supply a sender. Its own message
   may still have a unique address for comparison with a later receipt.
   Never retain the message, the bot id or the writer for this diagnostic. *)
let rejected_message fields =
  let coordinate key =
    match List.filter (fun (name, _) -> String.equal key name) fields with
    | [ _, `String value ] when String.trim value <> "" -> Some value
    | _ -> None
  in
  let open Option.Syntax in
  let* channel_id = coordinate "channel" in
  let+ ts = coordinate "ts" in
  { channel_id; ts }
;;

let with_message_writer kind payload decode =
  match payload with
  | `Assoc fields ->
    (match Slack_writer_team.checked_message kind payload with
     | Error `Invalid_bot_identity -> Ok (Ignored_event (Invalid_bot_identity (rejected_message fields)))
     | Ok (bot_id, sender_team_id) -> decode ~bot_id ~sender_team_id)
  | _ -> Error "message event must be an object"
;;

let decode_event ~bot_user_id ~team_id ~event_type ~payload =
  match event_type with
  | "message" -> (
    match message_authorship (string_field_opt "subtype" payload) with
    | Room_change subtype -> Ok (unhandled ("message." ^ subtype))
    | Written_by_person ->
      with_message_writer `Message payload @@ fun ~bot_id ~sender_team_id ->
      let channel_id = string_field "channel" payload in
      let user_id = string_field "user" payload in
      let text = string_field "text" payload in
      let ts = string_field "ts" payload in
      let thread_ts = non_empty_opt (string_field_opt "thread_ts" payload) in
      let user_name = non_empty_opt (string_field_opt "username" payload) in
      let blocks, files = Slack_block_text.with_files payload in
      let parent_user_id = non_empty_opt (string_field_opt "parent_user_id" payload) in
      let mentioned_user_ids = Slack_wire_text.user_ids text in
      let mentions_bot =
        match bot_user_id with
        | Some id -> List.mem id mentioned_user_ids
        | None -> false
      in
      let conversation = message_conversation payload in
      let context_entities = decode_context_entities payload in
      if String.equal channel_id "" || String.equal ts "" then
        Error "message event missing channel/ts"
      else
        Ok
          (Message_create
             { channel_id
             ; thread_ts
             ; user_id
             ; user_name
             ; text
             ; blocks
             ; ts
             ; parent_user_id
             ; mentioned_user_ids
             ; mentions_bot
             ; bot_id
             ; files
             ; conversation
             ; team_id
             ; sender_team_id
             ; context_entities
             }))
  | "app_mention" ->
    with_message_writer `App_mention payload @@ fun ~bot_id ~sender_team_id ->
    let channel_id = string_field "channel" payload in
    let user_id = string_field "user" payload in
    let text = string_field "text" payload in
    let ts = string_field "ts" payload in
    let thread_ts = non_empty_opt (string_field_opt "thread_ts" payload) in
    if String.equal channel_id "" || String.equal ts "" then
      Error "app_mention event missing channel/ts"
    else
      let blocks, files = Slack_block_text.with_files payload in
      Ok
        (App_mention
           { channel_id
           ; conversation = message_conversation payload
           ; thread_ts
           ; user_id
           ; user_name = string_field_opt "username" payload
           ; text
           ; blocks
           ; ts
           ; bot_id
           ; files
           ; team_id
           ; sender_team_id
           })
  | "reaction_added" ->
    let user_id = string_field "user" payload in
    let reaction = string_field "reaction" payload in
    let event_ts = string_field "event_ts" payload in
    (match object_field "item" payload with
     | Error _ -> Error "reaction_added event missing item"
     | Ok item ->
       (match string_field "type" item with
        | "message" ->
          let channel_id = string_field "channel" item in
          let message_ts = string_field "ts" item in
          if List.exists (String.equal "") [ channel_id; message_ts; user_id; reaction; event_ts ]
          then Error "reaction_added event missing user/reaction/event_ts/item.channel/item.ts"
          else
            Ok
              (Reaction_added
                 { channel_id
                 ; message_ts
                 ; user_id
                 ; reaction
                 ; message_author_id = non_empty_opt (string_field_opt "item_user" payload)
                 ; conversation =
                     Option.bind (string_field_opt "channel_type" item)
                       conversation_kind_of_channel_type
                 ; event_ts
                 ; team_id
                 })
        | other ->
          (* A file or a file comment: no message to answer under. *)
          Ok (unhandled ("reaction_added." ^ other))))
  | "agent_session_stopped" ->
    let channel_id = string_field "channel" payload in
    let thread_ts = string_field "thread_ts" payload in
    let event_ts = string_field "event_ts" payload in
    if String.equal channel_id "" || String.equal thread_ts ""
       || String.equal event_ts "" then
      Error "agent_session_stopped event missing channel/thread_ts/event_ts"
    else
      (match non_empty_opt (string_field_opt "user" payload) with
       | None -> Ok (unhandled "agent_session_stopped missing user")
       | Some user_id ->
         Ok (Agent_session_stopped { user_id; channel_id; thread_ts; event_ts; team_id }))
  | "app_home_opened" ->
    let channel_id = string_field "channel" payload in
    let user_id = string_field "user" payload in
    let tab = string_field "tab" payload in
    let context_entities = decode_context_entities payload in
    if String.equal (String.trim channel_id) "" || String.equal (String.trim user_id) "" then
      Error "app_home_opened event missing channel/user"
    else
      Ok (App_home_opened { channel_id; user_id; tab; context_entities; team_id })
  | "app_context_changed" ->
    let user_id = non_empty_opt (string_field_opt "user" payload) in
    let context_entities = decode_context_entities payload in
    Ok (App_context_changed { user_id; context_entities; team_id })
  | "agent_session_title_changed" ->
    let channel_id = string_field "channel" payload in
    let thread_ts = string_field "thread_ts" payload in
    let title = string_field "title" payload in
    if String.equal (String.trim channel_id) "" || String.equal (String.trim thread_ts) "" then
      Error "agent_session_title_changed event missing channel/thread_ts"
    else
      Ok (Agent_session_title_changed { channel_id; thread_ts; title; team_id })
  | other -> Ok (unhandled other)
;;

let decode_events_api_payload ~bot_user_id payload =
  match string_field "type" payload with
  | "event_callback" -> (
      match object_field "event" payload with
      | Error e -> Error ("events_api payload " ^ e)
      | Ok event ->
        let event_type = string_field "type" event in
        let team_id = string_field_opt "team_id" payload in
        decode_event ~bot_user_id ~team_id ~event_type ~payload:event)
  | "" -> Error "events_api payload missing {type}"
  | other -> Ok (unhandled other)
;;

(* An [interactive] payload. Surfaces feedback, questions and tool-approval
   buttons inside a [block_actions] payload, under the message
   [container] names. Any other action or malformed payload becomes
   [Ignored_event] so the gateway ACKs it cleanly. *)
let decode_interactive payload =
  match string_field "type" payload with
  | "block_actions" ->
    let actions =
      match Json_util.assoc_member_opt "actions" payload with
      | Some (`List actions) -> actions
      | Some _ | None -> []
    in
    let team_id =
      match object_field "team" payload with
      | Ok team -> non_empty_opt (string_field_opt "id" team)
      | Error _ -> None
    in
    let is_feedback action =
      String.equal (string_field "type" action) "feedback_buttons"
      && String.equal (string_field "action_id" action) Slack_feedback.action_id
    in
    let find_tool_approval action =
      if String.equal (string_field "type" action) "button" then
        Option.map
          (fun kind -> (kind, action))
          (Slack_tool_approval.button_kind_of_action_id
             (string_field "action_id" action))
      else None
    in
    (match List.find_opt is_feedback actions with
     | Some action ->
       (match object_field "container" payload, object_field "user" payload with
        | Error e, (Ok _ | Error _) | Ok _, Error e -> unhandled ("feedback_buttons " ^ e)
        | Ok container, Ok user ->
          let user_id = string_field "id" user in
          let user_team_id = non_empty_opt (string_field_opt "team_id" user) in
          let channel_id = string_field "channel_id" container in
          let message_ts = string_field "message_ts" container in
          (match Slack_feedback.of_value (string_field "value" action) with
           | Error e -> unhandled ("feedback_buttons value: " ^ e)
           | Ok feedback ->
             if String.equal channel_id "" || String.equal message_ts "" then
               unhandled "feedback_buttons container missing channel_id/message_ts"
             else if String.equal (String.trim user_id) "" || Option.is_none user_team_id then
               unhandled "feedback_buttons missing user or user workspace"
             else Feedback_given { feedback; user_id; user_team_id; channel_id; message_ts; team_id }))
     | None ->
       (match List.find_map find_tool_approval actions with
        | None ->
          (match Slack_ask_choice.decode payload with
           | Some press -> Question_submitted press
           | None -> unhandled "block_actions")
        | Some (button_kind, action) ->
          (match object_field "container" payload, object_field "user" payload with
           | Error e, (Ok _ | Error _) -> unhandled ("tool_approval " ^ e)
           | Ok _, Error e -> unhandled ("tool_approval " ^ e)
           | Ok container, Ok user ->
             let channel_id = string_field "channel_id" container in
             let message_ts = string_field "message_ts" container in
             let user_id = string_field "id" user in
             let user_team_id = non_empty_opt (string_field_opt "team_id" user) in
             let thread_ts =
               match non_empty_opt (string_field_opt "thread_ts" container) with
               | Some _ as ts -> ts
               | None ->
                 (match object_field "message" payload with
                  | Ok message -> non_empty_opt (string_field_opt "thread_ts" message)
                  | Error _ -> None)
             in
             (match Slack_tool_approval.of_value (string_field "value" action) with
              | Error e -> unhandled ("tool_approval value: " ^ e)
              | Ok { Slack_tool_approval.keeper_name; approval_id; decision } ->
                let decision_matches_button =
                  match button_kind, decision with
                  | Slack_tool_approval.Approve_button, Slack_tool_approval.Approve
                  | Slack_tool_approval.Deny_button, Slack_tool_approval.Deny -> true
                  | Slack_tool_approval.Approve_button, Slack_tool_approval.Deny
                  | Slack_tool_approval.Deny_button, Slack_tool_approval.Approve -> false
                in
                if not decision_matches_button then
                  unhandled "tool_approval action_id/decision mismatch"
                else if
                  String.equal (String.trim channel_id) ""
                  || String.equal (String.trim message_ts) ""
                then
                  unhandled "tool_approval container missing channel_id/message_ts"
                else if String.equal (String.trim user_id) "" then
                  unhandled "tool_approval user missing id"
                else
                  Tool_approval_action
                    { channel_id
                    ; message_ts
                    ; thread_ts
                    ; user_id
                    ; keeper_name
                    ; approval_id
                    ; decision
                    ; team_id
                    ; user_team_id
                    }))))
  | "" -> unhandled "interactive payload missing {type}"
  | other -> unhandled ("interactive." ^ other)
;;

(* A Slack Socket Mode envelope is { type; envelope_id?; payload? }. For
   events_api, [payload] is the normal Events API wrapper and [payload.event]
   is the real event object. *)
let parse_envelope ~bot_user_id json =
  let type_str = string_field "type" json in
  let envelope_id = string_field_opt "envelope_id" json in
  match type_str with
  | "hello" ->
    let app_id =
      match object_field "connection_info" json with
      | Error _ -> None
      | Ok connection_info -> (
        match string_field_opt "app_id" connection_info with
        | Some "" | None -> None
        | Some _ as app_id -> app_id)
    in
    Ok { kind = Hello_env { app_id }; envelope_id; event = None }
  | "disconnect" -> (
      (* Slack puts [reason] next to [type], with no payload:
         {"type":"disconnect","reason":"refresh_requested","debug_info":{..}}
         (docs.slack.dev/apis/events-api/using-socket-mode). *)
      match string_field_opt "reason" json with
      | Some reason when not (String.equal (String.trim reason) "") ->
        Ok { kind = Disconnect_env { reason }; envelope_id; event = None }
      | Some _ | None -> Error "disconnect envelope missing {reason}")
  | "reconnect" -> Ok { kind = Reconnect_env; envelope_id; event = None }
  | "events_api" -> (
      match object_field "payload" json with
      | Error e -> Error ("events_api envelope " ^ e)
      | Ok payload ->
        (match decode_events_api_payload ~bot_user_id payload with
         | Error e -> Error ("events_api decode failed: " ^ e)
         | Ok event -> Ok { kind = Events_api_env; envelope_id; event = Some event }))
  | "interactive" ->
    (* A payload this gateway cannot read is acked and ignored: Slack would
       otherwise send the same click again and show the person an error. *)
    let event =
      match object_field "payload" json with
      | Error e -> unhandled ("interactive envelope " ^ e)
      | Ok payload -> decode_interactive payload
    in
    Ok { kind = Interactive_env; envelope_id; event = Some event }
  | "slash_commands" -> Ok { kind = Ignored_env type_str; envelope_id; event = None }
  | "" -> Error "envelope missing {type}"
  | other -> Error (Printf.sprintf "unknown envelope type: %S" other)
;;
