(* Socket effects run on the Gateway drive. Dispatch callbacks may wait
   for application storage and are consumed separately in arrival order. *)

module State = Discord_gateway_state
module Observed = Discord_observability
module Dispatch = Discord_gateway_dispatch
module Socket = Gateway_socket

type intent = Discord_gateway_state.intent =
  | Guilds
  | Guild_messages
  | Message_content
  | Guild_message_reactions
  | Direct_messages
  | Direct_message_reactions

type mention_kind = Discord_gateway_state.mention_kind =
  | User_mention
  | Role_mention
  | Channel_mention

type resolved_mention = Discord_gateway_state.resolved_mention =
  { mention_id : string
  ; mention_name : string option
  ; mention_kind : mention_kind
  ; raw_mention : string
  }

type gateway_event = Discord_gateway_state.dispatched_event =
  | Ready of
      { session_id : string
      ; resume_gateway_url : string
      ; bot_user_id : string
      ; bot_user_name : string option
      ; guild_ids : string list
      }
  | Message_create of
      { channel_id : string
      ; guild_id : string option
      ; message_id : string
      ; author_id : string
      ; author_name : string option
      ; guild_nickname : string option
      ; attachments : Discord_gateway_state.inbound_attachment list
      ; rich_content : Discord_message_body.t
      ; raw_content : string
      ; resolved_mentions : resolved_mention list
      ; bot_user_id : string option
      ; mention_user_ids : string list
      ; mentions_bot : bool
      ; explicit_mentions_bot : bool
      ; replies_to_bot_with_ping : bool
      ; author_is_bot : bool
      ; author_is_user_message : bool
      ; message_reference_channel_id : string option
      ; message_reference_message_id : string option
      ; referenced_message_author_id : string option
      }
  | Reaction_add of
      { channel_id : string
      ; message_id : string
      ; guild_id : string option
      ; user_id : string
      ; reactor_name : string option
      ; emoji : string
      ; message_author_id : string option
      ; bot_user_id : string option
      }
  | Thread_tracked of
      { thread_id : string
      ; parent_channel_id : string
      }
  | Threads_bulk_tracked of
      { threads : (string * string) list
      }
  | Thread_removed of
      { thread_id : string
      }
  | Ignored of string

type trigger_policy = Discord_gateway_state.trigger_policy =
  | Mention_only
  | Mention_or_thread
  | User_only of string
  | All

let intents_bitmask = State.intents_bitmask

(* {1 What other parts of the process read}

   One gateway per process (single bot token), so module-level cells are
   unambiguous. *)

(* Presence derivation ([Channel_gate_discord_state.connected]) reads this
   without file indirection. Written only by a run's own step. *)
let published_connection_state : State.connection_state Atomic.t =
  Atomic.make State.Disconnected

let connection_state () = Atomic.get published_connection_state

(* How [set_presence] reaches the run that is live. *)
let published_submit : (State.input -> unit) option Atomic.t = Atomic.make None

let set_presence status =
  match Atomic.get published_submit with
  | None ->
    Log.Discord.debug
      "set_presence ignored: gateway not running (status=%s)"
      (State.presence_status_to_string status)
  | Some submit -> submit (State.Status_change status)

(* {1 One run} *)

type delivery =
  | Triggered of gateway_event
  | Ambient of gateway_event

type heartbeat =
  { mutable interval_ms : int option  (* [None] until the first HELLO. *)
  ; mutable acknowledged : bool
  }

(* Only the fibers of the run touch it, and they share one domain. *)
type 'conn t =
  { sw : Eio.Switch.t
  ; clock : float Eio.Time.clock_ty Eio.Resource.t
  ; socket : ('conn, State.input) Socket.t
  ; heartbeat : heartbeat
  ; dispatch : delivery Dispatch.t
  ; trigger_policy : unit -> trigger_policy
  ; on_interaction : Discord_interaction.t -> unit
  ; on_phase_change : unit -> unit
  ; mutable machine : State.t
  ; mutable connected_before : bool
  }

let log_effect level message =
  match level with
  | `Info -> Log.Discord.info "%s" message
  | `Warn -> Log.Discord.warn "%s" message
  | `Error -> Log.Discord.error "%s" message

(* {1 Reading} *)

(* RFC 6455 codes for a connection that ended without a Close frame. *)
let closed_abnormally = 1006
let reader_failed = 1011

let input_of_message text : State.input =
  match Yojson.Safe.from_string text with
  | exception Yojson.Json_error message -> Frame_parse_error ("json: " ^ message)
  | json ->
    (match State.parse_frame json with
     | Ok frame -> Frame_received frame
     | Error message -> Frame_parse_error message)

(* Noted as the frame is read and not when its turn in the mailbox comes: a tick
   that is stepped before it would take the heartbeat for unanswered. *)
let note_acknowledgement heartbeat (input : State.input) =
  match input with
  | Frame_received frame when frame.op = Op_heartbeat_ack -> heartbeat.acknowledged <- true
  | Frame_received _ | Connect_requested | Frame_parse_error _
  | Wss_closed _ | Connect_failed _ | Heartbeat_tick | Heartbeat_ack_timeout
  | Hello_timeout | Backoff_elapsed | Status_change _ -> ()

let reading heartbeat : State.input Socket.reading =
  { Socket.message =
      (fun text ->
        let input = input_of_message text in
        note_acknowledgement heartbeat input;
        input)
  ; closed = (fun ~code ~reason -> State.Wss_closed { code; reason })
  ; broken =
      (function
       | End_of_file -> State.Wss_closed { code = closed_abnormally; reason = "eof" }
       | error ->
         State.Wss_closed { code = reader_failed; reason = Printexc.to_string error })
    (* The state machine logs the reason with the wait it picks. *)
  ; refused = (fun error -> State.Connect_failed { reason = Printexc.to_string error })
  ; silent = State.Hello_timeout
  }

(* {1 Effects} *)

let send t (frame : State.frame) =
  if frame.op = Op_heartbeat then t.heartbeat.acknowledged <- false;
  if not (Socket.send t.socket (Yojson.Safe.to_string (State.encode_frame frame))) then
    Log.Discord.warn "Discord gateway frame op=%d dropped: no connection"
      (State.opcode_to_int frame.op)

let reconnect_after t ~delay_ms =
  Observed.record_gateway_reconnect_scheduled ();
  (* The batches admitted so far finish before a new connection dispatches. *)
  let drained = Dispatch.drained t.dispatch in
  Socket.after_backoff t.socket ~seconds:(float_of_int delay_ms /. 1000.0) (fun () ->
    Eio.Promise.await drained;
    State.Backoff_elapsed)

let respond t interaction =
  Eio.Fiber.fork ~sw:t.sw (fun () ->
    (* Never log the request, URL, payload or exception text. *)
    try t.on_interaction interaction with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | _ -> Log.Discord.warn "Discord interaction processing failed")

let run_effect t (effect_ : State.gateway_effect) =
  match effect_ with
  | Open_wss { url } ->
    Observed.record_gateway_event ~route:Observed.Control Observed.Open_wss;
    Socket.connect t.socket ~url
  | Close_wss { code; reason = _ } ->
    Observed.record_gateway_close ~code;
    Socket.close t.socket
  | Send_frame frame -> send t frame
  | Schedule_heartbeat { interval_ms } ->
    t.heartbeat.interval_ms <- Some interval_ms;
    (* A new session starts with a heartbeat and not with a timeout. *)
    t.heartbeat.acknowledged <- true
  | Schedule_backoff { delay_ms } -> reconnect_after t ~delay_ms
  | Respond_to_interaction interaction -> respond t interaction
  | Emit_event _ | Emit_ambient _ -> ()
  | Log { level; message } -> log_effect level message

(* {1 Delivering events} *)

let delivery_of_effect : State.gateway_effect -> delivery option = function
  | Emit_event event -> Some (Triggered event)
  | Emit_ambient event -> Some (Ambient event)
  | Respond_to_interaction _ | Open_wss _ | Close_wss _ | Send_frame _ | Schedule_heartbeat _
  | Schedule_backoff _ | Log _ -> None

let observe route : gateway_event -> unit = function
  | Ready _ -> Observed.record_gateway_event ~route Observed.Ready
  | Message_create _ -> Observed.record_gateway_event ~route Observed.Message_create
  | Reaction_add _ -> Observed.record_gateway_event ~route Observed.Reaction_add
  | Thread_tracked _ | Threads_bulk_tracked _ | Thread_removed _ | Ignored _ ->
    Observed.record_gateway_event ~route Observed.Ignored

let deliver ~on_event ~on_ambient = function
  | Triggered event ->
    let route =
      match event with
      | Message_create _ | Reaction_add _ -> Observed.Triggered
      | Ready _ | Thread_tracked _ | Threads_bulk_tracked _ | Thread_removed _
      | Ignored _ -> Observed.Control
    in
    observe route event;
    on_event event
  | Ambient event ->
    observe Observed.Ambient event;
    on_ambient event

(* {1 Stepping} *)

let observe_reconnect t ~(previous : State.connection_state) ~(next : State.connection_state) =
  let reconnected method_ =
    Observed.record_gateway_reconnect_outcome ~method_ ~outcome:Observed.Reconnect_succeeded
  in
  match previous, next with
  | Resuming, Connected _ -> reconnected Observed.Resume
  | Identifying, Connected _ ->
    if t.connected_before then reconnected Observed.Fresh_identify;
    t.connected_before <- true
  | (Disconnected | Awaiting_hello | Connected _ | Reconnect_pending _ | Failed _),
    Connected _
  | _, (Disconnected | Awaiting_hello | Identifying | Resuming
      | Reconnect_pending _ | Failed _) -> ()

let publish t (machine, effects) =
  let previous = State.state t.machine in
  let next = State.state machine in
  t.machine <- machine;
  (match next with
   | Awaiting_hello -> ()
   | Failed _ ->
     Socket.hello_heard t.socket;
     t.heartbeat.interval_ms <- None
   | Disconnected | Identifying | Resuming | Connected _ | Reconnect_pending _ ->
     Socket.hello_heard t.socket);
  let published = Atomic.exchange published_connection_state next in
  if not (State.same_phase published next) then t.on_phase_change ();
  observe_reconnect t ~previous ~next;
  List.iter (run_effect t) effects

(* A tick that finds the last heartbeat unanswered is a timeout. *)
let judge_tick t (input : State.input) : State.input =
  match input with
  | Heartbeat_tick when Socket.is_open t.socket && not t.heartbeat.acknowledged ->
    (match State.state t.machine with
     | Connected _ | Identifying | Resuming ->
       Observed.record_gateway_ack_timeout ();
       Heartbeat_ack_timeout
     | Disconnected | Awaiting_hello | Reconnect_pending _ | Failed _ -> input)
  | Heartbeat_tick | Connect_requested | Frame_received _ | Frame_parse_error _
  | Wss_closed _ | Connect_failed _ | Heartbeat_ack_timeout | Hello_timeout
  | Backoff_elapsed | Status_change _ -> input

(* The policy is read on every step, not captured at connect: an operator who
   changes it mid-connection must not have to reconnect for the next message to be
   judged by it. Named so that a test can hold it: a stale policy decides quietly
   and looks exactly like a correct one. *)
let step_with_current_policy machine ~trigger_policy ~now_mono input =
  State.step (State.with_trigger_policy machine (trigger_policy ())) ~now_mono input

(* Discord's code for an unknown error, after which a session can be resumed. *)
let dispatch_is_full = 4000

let step t input =
  let now_mono = Socket.now t.socket in
  let (_, effects) as stepped =
    step_with_current_policy t.machine ~trigger_policy:t.trigger_policy ~now_mono
      (judge_tick t input)
  in
  let batch = List.filter_map delivery_of_effect effects in
  if List.is_empty batch || Dispatch.try_add t.dispatch batch then publish t stepped
  else
    (* Keep the previous sequence and state. A resumable session can send this
       frame again, while the admitted callbacks drain in order. *)
    let reason = "Discord dispatch queue saturated" in
    publish t
      (State.step t.machine ~now_mono (Wss_closed { code = dispatch_is_full; reason }))

let rec drive t =
  match State.state t.machine with
  | Failed _ -> Dispatch.stop t.dispatch
  | Disconnected | Awaiting_hello | Identifying | Resuming | Connected _
  | Reconnect_pending _ ->
    step t (Socket.next t.socket);
    drive t

let heartbeat_idle_s = 0.5

let rec beat t =
  (match t.heartbeat.interval_ms with
   | None -> Eio.Time.sleep t.clock heartbeat_idle_s
   | Some ms ->
     Eio.Time.sleep t.clock (float_of_int ms /. 1000.0);
     Socket.submit t.socket State.Heartbeat_tick);
  beat t

(* Makes the run reachable for [set_presence], and takes it back at the end unless
   a newer run is in its place by then. *)
let publish_run t =
  let submit = Some (Socket.submit t.socket) in
  Atomic.set published_submit submit;
  Eio.Switch.on_release t.sw (fun () ->
    if Atomic.compare_and_set published_submit submit None then begin
      (* A fatal close reason stays visible after the gateway has ended. *)
      let last =
        match State.state t.machine with
        | Failed _ as failed -> failed
        | Disconnected | Awaiting_hello | Identifying | Resuming
        | Connected _ | Reconnect_pending _ -> State.Disconnected
      in
      let previous = Atomic.exchange published_connection_state last in
      if not (State.same_phase previous last) then t.on_phase_change ()
    end)

let run_with_transport
      ?(hello_timeout_s = State.awaiting_hello_timeout_seconds)
      ~transport ~dispatch_capacity ~sw ~env ~token ~intents
      ~trigger_policy ~on_event ~on_interaction ~on_ambient ~on_phase_change () =
  Eio.Switch.check sw;
  Eio.Switch.run @@ fun sw ->
  let config : State.config =
    { token; intents; bot_user_id = None; trigger_policy = trigger_policy () }
  in
  let heartbeat = { interval_ms = None; acknowledged = true } in
  let t =
    { sw
    ; clock = Eio.Stdenv.clock env
    ; socket = Socket.create ~sw ~env ~hello_timeout_s transport (reading heartbeat)
    ; heartbeat
    ; dispatch = Dispatch.create ~capacity:dispatch_capacity
    ; trigger_policy
    ; on_interaction
    ; on_phase_change
    ; machine = State.create ~config
    ; connected_before = false
    }
  in
  publish_run t;
  Eio.Fiber.fork_daemon ~sw (fun () -> beat t);
  step t State.Connect_requested;
  Eio.Fiber.both
    (fun () -> Dispatch.run t.dispatch (deliver ~on_event ~on_ambient))
    (fun () -> drive t)

(* Batches of events that may wait for the callbacks before the socket is closed. *)
let dispatch_capacity = 64

let run ~sw ~env ~token ~intents ~trigger_policy ~on_event ~on_interaction ~on_ambient
      ~on_phase_change () =
  run_with_transport
    ~transport:(Socket.wss ~env ~liveness:Wss_connection.Protocol_heartbeat)
    ~dispatch_capacity ~sw ~env ~token ~intents ~trigger_policy ~on_event ~on_interaction
    ~on_ambient ~on_phase_change ()

module For_testing = struct
  let run_with_transport = run_with_transport
  let step_with_current_policy = step_with_current_policy
end
