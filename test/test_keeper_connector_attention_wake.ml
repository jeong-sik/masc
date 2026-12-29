(* test_keeper_connector_attention_wake.ml.

   Pins the durable Connector event and wake-decision plumbing. Every accepted
   ambient event is queued by its producer identity before the wake hint; the
   event-queue trigger then yields a Run { Connector_attention_pending }
   reactive decision. *)

open Alcotest
module WO = Masc.Keeper_world_observation
module A = Masc.Keeper_external_attention
module Event_queue_persistence_source = Keeper_event_queue_persistence
module Keeper_event_queue_persistence = struct
  include Event_queue_persistence_source

  let load ~base_path ~keeper_name =
    match load_result ~base_path ~keeper_name with
    | Ok queue -> queue
    | Error detail -> fail detail
  ;;
end

(* The keeper.world event-row prose this suite asserts (the external
   attention title) moved out of the .ml sources into
   config/prompts/keeper.md as world.* keys, rendered through the prompt
   registry at observation time. This executable never pinned a markdown
   dir, so prompt resolution depended on whatever the host/dune context
   happened to expose — green on developer machines, bare-data fallbacks
   inside the CI dune sandbox. *)
let () =
  Masc.Prompt_defaults.init ()
;;

let contains ~needle haystack =
  let nl = String.length needle in
  let hl = String.length haystack in
  let rec loop i =
    i + nl <= hl
    && (String.equal (String.sub haystack i nl) needle || loop (i + 1))
  in
  nl = 0 || loop 0

(* keeper_cycle_decision resolves a runtime id unconditionally,
   so a minimal default runtime must exist — same setup the other cycle-decision
   unit tests use. *)
let runtime_toml =
  {|
[runtime]
default = "main"

[providers.test_provider]
display-name = "Test Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "test_provider", model = "test_model" }]

[runtime.services.test_provider.models.test_model]
max-context = 8192
tools-support = true
streaming = true
|}

let init_runtime_default_for_tests () =
  let path = Filename.temp_file "connector_attention_runtime_" ".toml" in
  let oc = open_out path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc runtime_toml);
  match Runtime.init_default ~config_path:path with
  | Ok () -> ()
  | Error e -> Alcotest.failf "Runtime.init_default failed: %s" e

let make_meta name =
  let json =
    `Assoc
      [ ("name", `String name)
      ; ("trace_id", `String ("trace-conn-" ^ name))
      ]
  in
  match Masc_test_deps.meta_of_json_fixture json with
  | Ok meta -> meta
  | Error err -> Alcotest.fail ("make_meta failed: " ^ err)

let discord_surface =
  A.Discord
    {
      guild_id = Some "guild-1";
      channel_id = "chan-1";
      channel_name = None;
      parent_channel_id = None;
      thread_id = None;
    }

let external_attention_item ?(urgency = A.Ambient) ?(preview = "ambient TOKEN-123")
    () : A.item =
  let dedupe_key = "discord:discord:guild-1:channel:chan-1:msg-1" in
  {
    A.event_id = A.event_id_of_dedupe_key dedupe_key;
    dedupe_key;
    keeper_name = "conn-keeper";
    conversation =
      {
        conversation_id = "discord:guild-1:channel:chan-1";
        surface = discord_surface;
      };
    external_message =
      Some
        {
          surface = discord_surface;
          message_id = "msg-1";
          reply_to_message_id = None;
        };
    source_label = "discord";
    actor =
      {
        actor_id = Some "user-1";
        display_name = Some "Alex";
        authority = Masc.Keeper_chat_store.External;
        account = None;
      };
    urgency;
    content_preview = preview;
    content_ref = None;
    received_at = 123.0;
    metadata = [ ("route", "ambient") ];
    attachments = None;
  }

(* Quiet observation: no mention / board / scope trigger and no task backlog, so
   the ONLY reactive trigger is the injected event-queue one. *)
let quiet_obs : WO.world_observation =
  { pending_messages = []
  ; pending_board_events = []
  ; idle_seconds = 0
  ; active_goals = Ok []
  ; unclaimed_task_count = 0
  ; claimable_tasks = []
  ; scheduled_automation = WO.empty_scheduled_automation_observation
  ; approval_authority =
      { revision = 1; state = WO.Approval_authority_complete; pending = [] }
  ; backlog_revision = Some { version = 1; assignments = Counts { claimed = 0; in_progress = 0; awaiting_verification = 0 } }
  ; running_keeper_fiber_count = 1
  ; connected_surfaces = []
  ; connected_surface_failures = []
  ; own_recent_board_posts = []
  ; fleet_messages = []
  ; own_recent_actions = Ok []
  }

let reasons_of_verdict = function
  | WO.Run { reasons = first, rest } -> first :: rest
  | WO.Skip _ -> []

let decide ?(event_queue_triggers = []) () =
  WO.keeper_cycle_decision
    ~event_queue_triggers
    ~meta:(make_meta "conn-keeper")
    quiet_obs

let test_connector_attention_stimulus_drives_run () =
  let d = decide ~event_queue_triggers:[ WO.Connector_attention_stimulus ] () in
  check bool "connector attention stimulus drives a turn" true d.should_run;
  check bool "channel is Reactive" true (d.channel = WO.Reactive);
  check bool "verdict carries Connector_attention_pending" true
    (List.mem WO.Connector_attention_pending (reasons_of_verdict d.verdict))

(* Dormancy guard: with no stimulus and a quiet observation, the keeper does NOT
   reactively run on connector attention — the trigger is the only thing that
   introduces it. *)
let test_no_stimulus_no_connector_reason () =
  let d = decide () in
  check bool "no Connector_attention_pending without the stimulus" false
    (List.mem WO.Connector_attention_pending (reasons_of_verdict d.verdict))

(* The Connector_attention payload persists to / replays from the per-keeper
   event-queue snapshot, so its JSON codec must round-trip the event_id pointer. *)
let test_connector_attention_codec_roundtrips () =
  let module Q = Keeper_event_queue in
  let s =
    { Q.post_id = "evt-77"
    ; urgency = Q.Normal
    ; arrived_at = 1.0
    ; payload =
        Q.Connector_attention
          { event_id = "evt-77"
          ; channel =
              (Keeper_continuation_channel.discord
                 ~guild_id:(Some "guild-77")
                 ~channel_id:"chan-77"
                 ~parent_channel_id:(Some "parent-77")
                 ~thread_id:(Some "thread-77")
                 ~user_id:"user-77"
                 ()
               |> Result.get_ok)
          }
    }
  in
  match Q.stimulus_of_yojson (Q.stimulus_to_yojson s) with
  | Ok s' -> (
    match s'.Q.payload with
    | Q.Connector_attention { event_id; channel } ->
      check string "event_id survives the JSON round-trip" "evt-77" event_id;
      check bool "connector coordinates survive the JSON round-trip" true
        (Keeper_continuation_channel.same_route
           channel
           (Keeper_continuation_channel.discord
              ~guild_id:(Some "guild-77")
              ~channel_id:"chan-77"
              ~parent_channel_id:(Some "parent-77")
              ~thread_id:(Some "thread-77")
              ~user_id:"user-77"
              ()
            |> Result.get_ok))
    | _ -> check bool "round-trip payload stays Connector_attention" true false)
  | Error e -> check bool ("round-trip decode failed: " ^ e) true false

let connector_stimulus ~event_id ~arrived_at =
  let module Q = Keeper_event_queue in
  { Q.post_id = event_id
  ; urgency = Q.Low
  ; arrived_at
  ; payload =
      Q.Connector_attention
        { event_id
        ; channel =
            (Keeper_continuation_channel.discord
               ~guild_id:(Some "guild-durable")
               ~channel_id:"channel-durable"
               ~parent_channel_id:None
               ~thread_id:None
               ~user_id:"user-durable"
               ()
             |> Result.get_ok)
        }
  }

let test_distinct_connector_events_are_not_collapsed () =
  let base_path = Filename.temp_dir "connector-attention-durable" "" in
  let keeper_name = "connector-attention-durable-keeper" in
  let first = connector_stimulus ~event_id:"event-1" ~arrived_at:1.0 in
  let second = connector_stimulus ~event_id:"event-2" ~arrived_at:2.0 in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
      let enqueue expected stimulus =
        match
          Masc.Keeper_registry_event_queue.enqueue_stimulus_durable_result
            ~base_path
            keeper_name
            stimulus
        with
        | actual when actual = expected -> ()
        | Masc.Keeper_registry_event_queue.Stimulus_shutdown_reserved operation_id ->
          Alcotest.failf "durable Connector delivery failed: %s"
            (Masc.Keeper_registry_event_queue.shutdown_reserved_detail operation_id)
        | Masc.Keeper_registry_event_queue.Stimulus_storage_error detail ->
          Alcotest.failf "durable Connector delivery failed: %s" detail
        | Masc.Keeper_registry_event_queue.Stimulus_enqueued
        | Masc.Keeper_registry_event_queue.Stimulus_already_present ->
          Alcotest.fail "unexpected durable Connector delivery result"
      in
      enqueue Masc.Keeper_registry_event_queue.Stimulus_enqueued first;
      enqueue Masc.Keeper_registry_event_queue.Stimulus_enqueued second;
      enqueue Masc.Keeper_registry_event_queue.Stimulus_already_present first;
      let event_ids =
        Keeper_event_queue_persistence.load ~base_path ~keeper_name
        |> Keeper_event_queue.to_list
        |> List.filter_map (fun (stimulus : Keeper_event_queue.stimulus) ->
          match stimulus.payload with
          | Keeper_event_queue.Connector_attention { event_id; _ } -> Some event_id
          | _ -> None)
        |> List.sort String.compare
      in
      check (list string) "each producer event has one durable row"
        [ "event-1"; "event-2" ] event_ids)

let test_external_attention_projects_to_prompt_event () =
  let meta = make_meta "conn-keeper" in
  let message = String.make 900 'x' ^ " the last words" in
  let item = external_attention_item ~preview:message () in
  let ev = WO.pending_board_event_of_external_attention ~meta item in
  check string "post id carries event id"
    ("connector-attention:" ^ item.A.event_id)
    ev.WO.post_id;
  check bool "title carries typed surface" true
    (contains ~needle:"External discord attention" (Option.get ev.WO.title));
  check bool "ambient is not an explicit mention" false ev.WO.explicit_mention;
  check string "connector actor remains context" "Alex" ev.WO.author;
  check bool "post kind remains context" true
    (ev.WO.post_kind = Masc.Board.Human_post);
  let prompt_fields = Masc.Keeper_unified_prompt.For_testing.board_event_fields ev in
  check (option string) "connector attention keeps its event key" (Some ev.WO.post_id)
    (List.assoc_opt "event_id" prompt_fields);
  check (option string) "a human message on a connector supplies no Board target" None
    (List.assoc_opt "post_id" prompt_fields);
  check string "world prompt carries the whole message" message
    (List.assoc "content" prompt_fields);
  check string "world prompt carries typed workspace" "guild-1"
    (List.assoc "external_workspace_id" prompt_fields);
  check string "world prompt carries typed actor" "user-1"
    (List.assoc "external_user_id" prompt_fields);
  check string "world prompt keeps external authority" "external"
    (List.assoc "external_authority" prompt_fields);
  (match ev.WO.event_kind with
   | WO.External_attention observation ->
     check string "typed connector channel survives" "discord" observation.channel;
     check (option string) "typed workspace survives" (Some "guild-1")
       observation.workspace_id;
     check (option string) "typed actor id survives" (Some "user-1")
       observation.user_id;
     check (option string) "typed display name survives" (Some "Alex")
       observation.user_name;
     check string "typed content survives the world projection"
       item.A.content_preview observation.content
   | WO.Board_post_created _
   | WO.Board_post_updated _
   | WO.Board_comment_added _
   | WO.Board_reaction_changed _
   | WO.Board_vote_cast _
   | WO.Schedule_due _
   | WO.Completion_authority_rejected _
   | WO.Task_outcome _
   | WO.Task_cancelled _
   | WO.Delegate_completed _
   | WO.Ask_answered_row _
   | WO.Fork_completed _
   | WO.Work_event _ ->
     fail "connector attention must retain its typed counterpart projection")

(* A post a cable brought because it calls the owner is told apart from passing
   talk in the row the Keeper reads, and the row names the conversation it came
   from. *)
let test_a_post_that_calls_the_owner_is_told_apart () =
  let meta = make_meta "conn-keeper" in
  let conversation_id = "slack:channel:C0123456789" in
  let surface =
    A.Slack
      { team_id = Some "T123"; channel_id = "C0123456789"; channel_name = None; thread_ts = None }
  in
  let title route =
    let item =
      { (external_attention_item ()) with
        A.conversation = { conversation_id; surface }
      ; metadata = [ "route", Masc.Slack_message_admission.route_name route ]
      }
    in
    WO.pending_board_event_of_external_attention ~meta item
    |> Masc.Keeper_unified_prompt.For_testing.board_event_fields
    |> List.assoc "title"
  in
  let called = title Masc.Slack_message_admission.Owner_mention_route in
  check bool "a call is not passing talk" false
    (String.equal called (title Masc.Slack_message_admission.Ambient_route));
  check bool "the row names the conversation" true (contains ~needle:conversation_id called)

(* The turn's session record names who wrote each post it observes, by the
   account the gateway saved with it (RFC
   a-cable-brings-the-posts-that-call-the-owner D4). *)
let test_an_observed_post_names_its_writer () =
  let meta = make_meta "conn-keeper" in
  let kinds item =
    let event = WO.pending_board_event_of_external_attention ~meta item in
    Masc.Keeper_unified_prompt.pending_event_writers
      { quiet_obs with pending_board_events = [ event ] }
    |> List.map (fun identity ->
      Yojson.Safe.to_string (Masc.Outside_text_writer.identity_to_json identity))
  in
  let named identity =
    [ Yojson.Safe.to_string (Masc.Outside_text_writer.identity_to_json identity) ]
  in
  let slack =
    A.Slack
      { team_id = Some "T123"; channel_id = "C123"; channel_name = None; thread_ts = None }
  in
  let slack_item admission =
    { (external_attention_item ()) with
      A.conversation = { conversation_id = "slack:C123"; surface = slack }
    ; external_message =
        Some { surface = slack; message_id = "1710000000.000001"; reply_to_message_id = None }
    ; metadata = [ Masc.Slack_message_admission.key, admission ]
    }
  in
  let item = slack_item {|{"app_team_id":"T123","sender_team_id":"T456","registration":null}|} in
  let sender = named (Masc.Outside_text_writer.slack_writer
    ~team_id:(Some "T456") ~user_id:(Some "user-1") ~bot_id:None) in
  let with_secondary value =
    { item with metadata = (Masc.Slack_message_admission.secondary_content_key, value) :: item.metadata }
  in
  let mixed = sender @ named Outside_text_laws.Unknown_writer in
  check (list string) "Slack post without secondary content" sender
    (kinds (with_secondary "false"));
  check (list string) "Slack post with secondary content" mixed
    (kinds (with_secondary "true"));
  check (list string) "Slack post without saved secondary content metadata" mixed
    (kinds item);
  let unknown =
    named (Masc.Outside_text_writer.slack_writer ~team_id:None ~user_id:None ~bot_id:None)
  in
  check (list string) "a post whose saved facts cannot be read" unknown
    (kinds (slack_item "not json"))

(* The row of a Discord message keeps the account that posted it, so the turn
   it wakes names that writer. A row without an account cannot. *)
let test_a_waking_message_names_its_writer () =
  let module L = Outside_text_laws in
  let writers item =
    Masc.Keeper_unified_prompt.pending_event_writers
      { quiet_obs with
        WO.pending_board_events =
          [ WO.pending_board_event_of_external_attention ~meta:(make_meta "conn-keeper") item ]
      }
  in
  let item = external_attention_item () in
  check bool "a Discord message" true (writers item = [ L.Discord_account "user-1" ]);
  check bool "a Discord message without an account" true
    (writers { item with A.actor = { item.A.actor with A.actor_id = None } }
     = [ L.Unknown_writer ])

let () =
  init_runtime_default_for_tests ();
  run "connector_attention_wake"
    [ ( "decision",
        [ test_case "stimulus drives Run { Connector_attention_pending }" `Quick
            test_connector_attention_stimulus_drives_run
        ; test_case "dormant without the stimulus" `Quick
            test_no_stimulus_no_connector_reason
        ] )
    ; ( "codec",
        [ test_case "Connector_attention payload JSON round-trips" `Quick
            test_connector_attention_codec_roundtrips
        ; test_case "distinct events are durable without channel debounce" `Quick
            test_distinct_connector_events_are_not_collapsed
        ] )
    ; ( "projection",
        [ test_case "external attention becomes prompt event" `Quick
            test_external_attention_projects_to_prompt_event
        ; test_case "a post that calls the owner is told apart" `Quick
            test_a_post_that_calls_the_owner_is_told_apart
        ; test_case "an observed post names its writer" `Quick
            test_an_observed_post_names_its_writer
        ; test_case "a waking message names its writer" `Quick
            test_a_waking_message_names_its_writer
        ] )
    ]
