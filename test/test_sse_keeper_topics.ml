(** The hub gives a [Keeper] or [Operators] event only to the sessions and
    external subscribers whose reader function admits it, live and on
    replay. It never asks a reader during the fan-out, and never about a
    [Workspace] event (RFC keeper-events-reach-their-readers D2). *)

open Masc

module U = Yojson.Safe.Util

let engine_name text =
  match Authz_types.Engine_name.of_string text with
  | Ok name -> name
  | Error _ -> Alcotest.failf "%s is not an engine name" text

let never_asked_about_workspace () =
  Alcotest.fail "the hub asked a reader about a Workspace event"

let admits_keeper keeper = function
  | Sse.About.Keeper name -> Authz_types.Engine_name.equal name keeper
  | Sse.About.Operators -> false
  | Sse.About.Workspace -> never_asked_about_workspace ()

let admits_operators = function
  | Sse.About.Operators -> true
  | Sse.About.Keeper _ -> false
  | Sse.About.Workspace -> never_asked_about_workspace ()

let refuses_every_topic = function
  | Sse.About.Keeper _ | Sse.About.Operators -> false
  | Sse.About.Workspace -> never_asked_about_workspace ()

(* A reader that counts how often the hub asks it. *)
type reader =
  { calls : int Atomic.t
  ; admits : Sse.About.t -> bool
  }

let reader admits = { calls = Atomic.make 0; admits }

let may_read reader about =
  Atomic.incr reader.calls;
  reader.admits about

let calls readers = List.fold_left (fun total reader -> total + Atomic.get reader.calls) 0 readers

let register_exn ~credential ~kind ~may_read session_id =
  (* Pre-create the MCP session so registration validates an existing
     session rather than auto-bootstrapping one (security/sse-auth-validation). *)
  let (_ : Session.McpSessionStore.mcp_session) =
    Session.McpSessionStore.get_or_create ~id:session_id ()
  in
  match Sse.register ~kind ~may_read ~on_disconnect:ignore ~credential session_id ~last_event_id:0 with
  | Ok (_client_id, stream) -> stream
  | Error error ->
    Alcotest.failf "Sse.register failed: %s" (Sse.registration_error_to_string error)

let event tag = `Assoc [ "type", `String "keeper_topics_test"; "tag", `String tag ]
let tag_of payload = U.(payload |> member "tag" |> to_string_option)
let delivery_tags deliveries =
  List.filter_map (fun (delivery : Sse.delivery) -> tag_of delivery.payload) deliveries

let rec drain stream taken =
  match Sse.take_delivery_nonblocking stream with
  | None -> List.rev taken
  | Some delivery -> drain stream (delivery :: taken)

let tags = Alcotest.(list string)

let test_live_keeper_and_operators_events ~credential () =
  let keeper = engine_name "op-topic-live" in
  let a = reader (admits_keeper keeper)
  and b = reader admits_operators
  and p = reader (admits_keeper keeper) in
  let session_a = "keeper-topics-live-a"
  and session_b = "keeper-topics-live-b"
  and session_p = "keeper-topics-live-p" in
  Fun.protect
    ~finally:(fun () -> List.iter Sse.unregister [ session_a; session_b; session_p ])
    (fun () ->
      let stream_a = register_exn ~credential ~kind:Sse.Observer ~may_read:(may_read a) session_a in
      let stream_b = register_exn ~credential ~kind:Sse.Observer ~may_read:(may_read b) session_b in
      let stream_p = register_exn ~credential ~kind:Sse.Presence ~may_read:(may_read p) session_p in
      Sse.broadcast_to ~about:(Sse.About.Keeper keeper) Sse.Observers (event "keeper");
      Sse.broadcast_to ~about:Sse.About.Operators Sse.Observers (event "operators");
      Sse.broadcast_presence ~about:(Sse.About.Keeper keeper) (event "presence-keeper");
      Sse.broadcast_presence ~about:Sse.About.Operators (event "presence-operators");
      Alcotest.(check int) "the fan-out asks no reader" 0 (calls [ a; b; p ]);
      Alcotest.check tags "the Keeper reader reads only the Keeper event" [ "keeper" ]
        (delivery_tags (drain stream_a []));
      Alcotest.check tags "the Operators reader reads only the Operators event" [ "operators" ]
        (delivery_tags (drain stream_b []));
      Alcotest.check tags "the presence session reads only the Keeper event"
        [ "presence-keeper" ] (delivery_tags (drain stream_p []));
      Alcotest.(check int) "each session's reader was asked once per topic event" 6
        (calls [ a; b; p ]))

let test_workspace_event_reaches_every_session ~credential () =
  let a = reader refuses_every_topic and b = reader refuses_every_topic in
  let session_a = "keeper-topics-workspace-a" and session_b = "keeper-topics-workspace-b" in
  Fun.protect
    ~finally:(fun () -> List.iter Sse.unregister [ session_a; session_b ])
    (fun () ->
      let stream_a = register_exn ~credential ~kind:Sse.Observer ~may_read:(may_read a) session_a in
      let stream_b = register_exn ~credential ~kind:Sse.Observer ~may_read:(may_read b) session_b in
      Sse.broadcast_to ~about:Sse.About.Workspace Sse.Observers (event "workspace");
      Alcotest.check tags "a session that refuses every topic reads the Workspace event"
        [ "workspace" ] (delivery_tags (drain stream_a []));
      Alcotest.check tags "so does the other" [ "workspace" ] (delivery_tags (drain stream_b []));
      Alcotest.(check int) "no reader was asked" 0 (calls [ a; b ]))

let test_replay_keeps_what_the_reader_admits () =
  let keeper = engine_name "op-topic-replay" in
  let floor = Sse.current_id () in
  Sse.broadcast_to ~about:Sse.About.Workspace Sse.Observers (event "replay-workspace");
  Sse.broadcast_to ~about:(Sse.About.Keeper keeper) Sse.Observers (event "replay-keeper");
  Sse.broadcast_to ~about:Sse.About.Operators Sse.Observers (event "replay-operators");
  let replayed ~may_read session_id =
    (Sse.replay_after_for_session ~may_read ~session_id ~kind:Sse.Observer floor).Sse.deliveries
    |> delivery_tags
  in
  Alcotest.check tags "a Keeper reader replays the Workspace and Keeper events"
    [ "replay-workspace"; "replay-keeper" ]
    (replayed ~may_read:(admits_keeper keeper) "keeper-topics-replay-a");
  Alcotest.check tags "an Operators reader replays the Workspace and Operators events"
    [ "replay-workspace"; "replay-operators" ]
    (replayed ~may_read:admits_operators "keeper-topics-replay-b");
  Alcotest.check tags "a reader that refuses every topic replays the Workspace event"
    [ "replay-workspace" ]
    (replayed ~may_read:refuses_every_topic "keeper-topics-replay-c")

let test_external_subscribers_follow_their_readers () =
  let keeper = engine_name "op-topic-external" in
  let seen_a = ref [] and seen_b = ref [] in
  let record seen (event : Sse.external_event) =
    Option.iter (fun tag -> seen := tag :: !seen) (tag_of event.Sse.ext_payload)
  in
  let id_a = "keeper-topics-external-a" and id_b = "keeper-topics-external-b" in
  Fun.protect
    ~finally:(fun () -> Sse.unsubscribe_external id_a; Sse.unsubscribe_external id_b)
    (fun () ->
      Sse.subscribe_external ~id:id_a ~may_read:(admits_keeper keeper) ~callback:(record seen_a) ();
      Sse.subscribe_external ~id:id_b ~may_read:admits_operators ~callback:(record seen_b) ();
      Sse.broadcast_to ~about:(Sse.About.Keeper keeper) Sse.Observers (event "external-keeper");
      Sse.broadcast_to ~about:Sse.About.Workspace Sse.Observers (event "external-workspace");
      Alcotest.check tags "the Keeper reader's callback gets the Keeper and Workspace events"
        [ "external-keeper"; "external-workspace" ] (List.rev !seen_a);
      Alcotest.check tags "the Operators reader's callback gets the Workspace event only"
        [ "external-workspace" ] (List.rev !seen_b))

let () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let workspace = Masc_test_deps.setup_test_workspace () in
  let credential = Masc_test_deps.sse_credential "sse-keeper-topics-agent" in
  Fun.protect
    ~finally:(fun () -> Masc_test_deps.cleanup_test_workspace workspace)
    (fun () ->
      Alcotest.run "sse-keeper-topics"
        [ ( "sessions"
          , [ Alcotest.test_case "Keeper and Operators events reach the admitting sessions"
                `Quick (test_live_keeper_and_operators_events ~credential)
            ; Alcotest.test_case "a Workspace event reaches every session, no reader asked"
                `Quick (test_workspace_event_reaches_every_session ~credential)
            ] )
        ; ( "replay"
          , [ Alcotest.test_case "replay keeps what the reader admits" `Quick
                test_replay_keeps_what_the_reader_admits
            ] )
        ; ( "external_subscribers"
          , [ Alcotest.test_case "a callback runs only for an admitted topic" `Quick
                test_external_subscribers_follow_their_readers
            ] )
        ])
