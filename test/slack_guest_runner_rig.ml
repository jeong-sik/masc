(** What the Slack guest runner tests share: messages of one Keeper, fakes
    for the judgment, the host, the walk and Slack, a runner on its own
    switch under a time limit, and readers of the inbox and conversation
    files the runner wrote in a temporary directory. *)

open Alcotest
open Masc
module Runner = Server_slack_guest_runner
module Message = Server_slack_guest_message
module Notice = Server_slack_guest_notice
module Inbox = Keeper_slack_guest_inbox
module Line = Keeper_slack_guest_inbox_line
module Table = Keeper_slack_guest_inbox_table
module Wire = Keeper_slack_guest_inbox_wire
module Conversation = Keeper_slack_guest_conversation
module Walk = Keeper_slack_guest_walk

let engine_name = "sangsu"
let team_id = "T0001"
let channel_id = "C0001"
let guest_user = "U0001"

let get label = function
  | Ok value -> value
  | Error detail -> failf "%s: %s" label detail
;;

let ok label = function
  | Ok value -> value
  | Error error -> failf "%s: %s" label (Inbox.error_to_string error)
;;

let event n = get "event id" (Line.Event_id.of_string (Printf.sprintf "Ev%04d" n))
let message_ts n = Printf.sprintf "1700000000.%06d" n

let authz label of_string value =
  of_string value |> Result.map_error Authz_id.error_to_string |> get label
;;

let sender =
  lazy
    { Conversation.team = authz "team" Authz_types.Slack_team_id.of_string team_id
    ; user = authz "user" Authz_types.Slack_user_id.of_string guest_user
    }
;;

let thread_key ?(engine_name = engine_name) root_ts =
  Conversation.key
    ~engine_name
    ~team_id
    ~channel_id
    ~thread:(Conversation.Thread root_ts)
    ~sender:(Lazy.force sender)
  |> Result.map_error Conversation.key_error_to_string
  |> get "key"
;;

let dm_channel = "D0001"

let dm_key =
  lazy
    (Conversation.key
       ~engine_name
       ~team_id
       ~channel_id:dm_channel
       ~thread:Conversation.Direct_message
       ~sender:(Lazy.force sender)
     |> Result.map_error Conversation.key_error_to_string
     |> get "dm key")
;;

(* Message [n] in [conversation], with text ["guest <n>"] and ts
   [message_ts n], received through the conversation's Keeper's own app. *)
let message ?dm_thread conversation n : Line.received =
  { event_id = event n
  ; conversation
  ; grant_id = authz "grant" Authz_types.Slack_guest_grant_id.of_string "grant-1"
  ; text = Printf.sprintf "guest %d" n
  ; ts = get "ts" (Line.Ts.of_string (message_ts n))
  ; dm_thread
  }
;;

let starting keeper_name = keeper_name, Slack_apps.Starting { bot_token = "test-" ^ keeper_name }

let hello keeper_name =
  let id = String.uppercase_ascii keeper_name in
  let bot : Slack_app.bot_identity =
    { bot_user_id = "U" ^ id; team_id; bot_app_id = "A" ^ id; bot_name = None; team_name = None }
  in
  match Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some bot.bot_app_id) with
  | Ok () -> ()
  | Error _ -> fail "the fixture app did not open"
;;

let with_base_path f =
  Eio_main.run
  @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "slack-guest-runner-" "" in
  let previous = Env_config_slack.connector_state () in
  Fun.protect
    ~finally:(fun () ->
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Env_config_slack.configure_connector previous;
      Fs_compat.remove_tree base_path)
    (fun () ->
      Env_config_slack.configure_connector Enabled;
      Slack_apps.set_keeper_apps ~folder_problems:[] [ starting engine_name ];
      hello engine_name;
      f env base_path)
;;

let inbox base_path = ok "load" (Inbox.load ~base_path ~engine_name)

let receive base_path received =
  match ok "receive" (Inbox.receive (inbox base_path) received) with
  | Inbox.Received_new -> ()
  | Inbox.Duplicate -> fail "a new message was a duplicate"
;;

(* ---------------------------------------------------------------- *)
(* Fakes                                                            *)
(* ---------------------------------------------------------------- *)

(* What went to Slack, and through which Keeper's own app. *)
type post =
  | Reply of
      { keeper : string
      ; channel : string
      ; thread : string
      ; text : string
      }  (** Seen by everyone in the thread. *)
  | Ephemeral of
      { keeper : string
      ; channel : string
      ; user : string
      ; thread : string option
      ; text : string
      }  (** Seen by [user] only. *)

let post_testable =
  testable
    (fun formatter -> function
       | Reply { keeper; channel; thread; text } ->
         Format.fprintf formatter "reply by the app of %s %s/%s: %s" keeper channel thread text
       | Ephemeral { keeper; channel; user; thread; text } ->
         Format.fprintf
           formatter
           "ephemeral by the app of %s to %s in %s/%s: %s"
           keeper
           user
           channel
           (Option.value thread ~default:"-")
           text)
    ( = )
;;

type rig =
  { posted : post list ref  (** Oldest first. *)
  ; walked : string list ref  (** The guest texts the walks got, oldest first. *)
  }

let rig () = { posted = ref []; walked = ref [] }
let record rig post = rig.posted := !(rig.posted) @ [ post ]

let host =
  { Message.host = Keeper_turn_driver.Operator_host { keeper_name = engine_name }
  ; runtime_id = "fake-runtime"
  ; persona = "a fake persona"
  }
;;

let answer_of text = "answer to " ^ text
let reply_ts = Atomic.make 0

let recording_send rig ~authorize:_ ~keeper_name ~channel_id ~thread_ts ~text =
  record rig (Reply { keeper = keeper_name; channel = channel_id; thread = thread_ts; text });
  Ok (Printf.sprintf "1800000000.%06d" (Atomic.fetch_and_add reply_ts 1))
;;

let recording_ephemeral rig ~authorize:_ ~keeper_name ~channel_id ~user_id ~thread_ts ~text =
  record rig
    (Ephemeral { keeper = keeper_name; channel = channel_id; user = user_id; thread = thread_ts; text });
  Ok ()
;;

let run_of answer = { Message.answer; stopped_at = None; cleanup = Ok () }

let answering_walk rig ~host:(_ : Message.host) ~key:(_ : Conversation.key) ~(guest : Conversation.turn)
    ~walk_id:(_ : string) =
  rig.walked := !(rig.walked) @ [ guest.text ];
  run_of (Ok (answer_of guest.text))
;;

let deps
      ?(recheck = fun (_ : Line.received) -> Message.Still_admitted)
      ?(resolve_host = fun ~engine_name:(_ : string) -> Ok host)
      ?(patch_walk = fun ~engine_name:(_ : string) -> Ok None)
      ?walk
      ?send
      ?send_ephemeral
      rig
  =
  let send = Option.value send ~default:(recording_send rig) in
  { Message.recheck
  ; patch_walk
  ; resolve_host
  ; walk = Option.value walk ~default:(answering_walk rig)
  ; send =
      (fun ~authorize ~keeper_name ~channel_id ~thread_ts ~text ->
         send ~authorize ~keeper_name ~channel_id ~thread_ts ~text:(text :> string))
  ; send_ephemeral = Option.value send_ephemeral ~default:(recording_ephemeral rig)
  }
;;

(* A drain that never ends, or a slot never given back, fails the test
   instead of hanging it. *)
let time_limit_s = 120.0

(* A runner of a new run on its own switch; the switch ends once every drain
   [f] started is done. *)
let with_runner ?(slots = 2) ?(run_id = Line.Run_id.fresh ()) env base_path deps f =
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) time_limit_s (fun () ->
    Eio.Switch.run (fun sw ->
      f
        (Runner.create
           ~sw
           ~base_path
           ~config_dir:None
           ~run_id
           ~max_concurrent_walks:slots
           deps)))
;;

let answer_all ?slots env base_path deps =
  with_runner ?slots env base_path deps (fun runner -> Runner.wake runner ~engine_name)
;;

(* ---------------------------------------------------------------- *)
(* What the files say                                               *)
(* ---------------------------------------------------------------- *)

let rows base_path =
  In_channel.with_open_bin (Inbox.path ~base_path ~engine_name) In_channel.input_all
  |> String.split_on_char '\n'
  |> List.filter (fun row -> row <> "")
  |> List.map (fun row ->
    Wire.of_row row |> Result.map_error Wire.decode_error_to_string |> get "inbox row")
;;

let kinds base_path n =
  rows base_path
  |> List.filter (fun line -> Line.Event_id.equal (Line.event_id line) (event n))
  |> List.map (fun line -> Line.kind_to_string (Line.kind line))
;;

let failed_reason base_path n =
  rows base_path
  |> List.filter_map (function
    | Line.Failed { event_id; reason } when Line.Event_id.equal event_id (event n) -> Some reason
    | Line.Received _ | Line.Claimed _ | Line.Released _ | Line.Acting _ | Line.Answering _
    | Line.Answered _ | Line.Failed _ -> None)
;;

let released_reason base_path n =
  rows base_path
  |> List.filter_map (function
    | Line.Released { event_id; reason } when Line.Event_id.equal event_id (event n) -> Some reason
    | Line.Received _ | Line.Claimed _ | Line.Released _ | Line.Acting _ | Line.Answering _
    | Line.Answered _ | Line.Failed _ -> None)
;;

let exchanges ?(grant = "grant-1") base_path key =
  let grant_id = authz "grant" Authz_types.Slack_guest_grant_id.of_string grant in
  let key = Conversation.for_grant key ~grant_id in
  match Conversation.recent ~base_path key ~max_exchanges:100 ~max_bytes:1_000_000 with
  | Error error -> failf "conversation: %s" (Conversation.error_to_string error)
  | Ok { exchanges; stopped_at = _ } ->
    List.map
      (fun ({ guest; keeper } : Conversation.exchange) -> guest.text, keeper.text)
      exchanges
;;

let check_kinds label base_path n expected =
  check (list string) label expected (kinds base_path n)
;;

let check_failed label base_path n expected =
  match failed_reason base_path n with
  | [ reason ] -> check bool label true (reason = expected)
  | reasons -> failf "%s: %d failed rows" label (List.length reasons)
;;

let check_released label base_path n expected =
  check bool label true (released_reason base_path n = [ expected ])
;;

let check_posted label rig expected = check (list post_testable) label expected !(rig.posted)
let check_walked label rig expected = check (list string) label expected !(rig.walked)
let check_no_exchange label base_path key = check (list (pair string string)) label [] (exchanges base_path key)

(* The answer, by the Keeper's own app in the thread of message 1 unless
   [thread] says. *)
let reply ?(thread = message_ts 1) text =
  Reply { keeper = engine_name; channel = channel_id; thread; text }
;;

(* A notice only the guest sees, by the Keeper's own app at the channel
   unless [thread] says: the message started its thread. *)
let ephemeral ?thread notice =
  Ephemeral
    { keeper = engine_name; channel = channel_id; user = guest_user; thread; text = Notice.text notice }
;;

(* The sender gate's notice to a writer it turns away as not linked. *)
let refusal =
  match
    Notice.turned_away
      (Server_slack_sender_gate.verdict
         ~path:Server_slack_sender_gate.Turn
         ~asked:(fun () ->
           { Server_slack_sender_gate.givers = Slack_sender_access.Granters []; by_direct_message = true })
         Slack_sender_access.Not_linked)
  with
  | Some notice -> notice
  | None -> fail "the gate turns away a writer who is not linked with no notice"
;;
