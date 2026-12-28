(* RFC-0480 §3.4: a committed runtime.toml text tells the workspace's
   readers that the file changed. A catalogue publication that writes no
   text (startup, setup-required) says nothing. The fixture is the one
   test_exact_output_runtime_deadline uses, since a save validates its
   exact-output lanes. *)

open Alcotest
open Masc

let lane_id = "librarian_exact"

let runtime_toml () =
  Printf.sprintf {|[runtime]
default = "main"
%s
[providers.openai-responses]
protocol = "openai-compatible-http"
endpoint = "https://api.openai.com"
[providers.openai-responses.credentials]
type = "env"
key = "OPENAI_API_KEY"
[runtime.orders.main]
steps = [{ service = "openai-responses", model = "gpt-5.6-luna" }]
|}
    (String.concat "\n"
       (List.map
          (fun lane -> Printf.sprintf "[runtime.exact_output_lanes.%s]\nsteps = [{ service = \"openai-responses\", model = \"gpt-5.6-luna\" }]\nmax_output_tokens = 4096" lane)
          (List.sort_uniq String.compare (lane_id :: Standalone_lane.required_ids))))

(* Long enough for the daemon to wake on an idle machine; a signal that does
   not come in this time is reported as missing. *)
let signal_wait_s = 5.0

(* Long enough for a woken daemon to have sent what it was going to send. *)
let quiet_wait_s = 0.3

(* Keep the signal clock still across real file saves. Only the configuration
   changes, not the time of arrival, the Keeper or its own wake interval. *)
let pending_ticks ~root ~path ~expect_change ~real_clock =
  let module Signal = Keeper_keepalive_signal in
  let keeper_name = "waiting" in
  let elsewhere = Filename.concat root "other-workspace" in
  let tick text =
    let body = runtime_toml () ^ Printf.sprintf "[heartbeat]\nturn_tick_sec = %S\n" text in
    match Runtime_config_commit.save_config_text ~runtime_config_path:path body with
    | Ok _ -> expect_change ("turn tick " ^ text)
    | Error detail -> failf "save turn tick: %s" detail
  in
  let deadline base_path = Signal.at_tick_deadline_opt ~base_path ~keeper_name in
  let clear base_path = Signal.clear_at_tick_pending ~base_path ~keeper_name in
  let clock = Eio_mock.Clock.make () in
  tick "600";
  (* Start on a boundary so that the next one is a full interval away. *)
  let now = Signal.next_turn_tick ~now:1000. ~keeper_name in
  Eio_mock.Clock.set_time clock now;
  Time_compat.set_clock (clock :> float Eio.Time.clock_ty Eio.Resource.t);
  Fun.protect ~finally:(fun () ->
    Time_compat.clear_clock ();
    clear root;
    clear elsewhere) @@ fun () ->
  let enqueue base_path = Signal.notify_at_tick_pending ~base_path ~keeper_name ~now () in
  enqueue root;
  enqueue elsewhere;
  let original = deadline root in
  check (option (float 0.)) "old grid" (Some (now +. 600.)) original;
  tick "off";
  check bool "a waiting input wakes when the saved tick is off" true
    (Signal.at_tick_due ~base_path:root ~keeper_name ~now);
  check (option (float 0.)) "the same name in another workspace" original (deadline elsewhere);
  tick "600";
  check bool "already due work stays due" true
    (Signal.at_tick_due ~base_path:root ~keeper_name ~now);
  clear root;
  enqueue root;
  tick "30";
  let earlier = now +. 30. in
  check (option (float 0.)) "advance to the new grid" (Some earlier) (deadline root);
  check bool "no immediate turn on a shorter tick" false
    (Signal.at_tick_due ~base_path:root ~keeper_name ~now);
  tick "600";
  check (option (float 0.)) "keep the earliest wake" (Some earlier) (deadline root);
  clear root;
  (* A cycle clears its signal before looking at the queue. A row that
     survives that cycle must still be reachable by a save during sleep. *)
  let periodic_wait = 7200. in
  let prepare () =
    Signal.prepare_pending_tick_wait ~base_path:root ~keeper_name
      ~now:(Time_compat.now ()) ~periodic_wait
  in
  let interrupt_when () =
    Signal.at_tick_due ~base_path:root ~keeper_name ~now:(Time_compat.now ())
  in
  let sleeping, started = Eio.Promise.create () in
  let wakeup = Keeper_wake_flag.create ~base_path:root ~keeper:keeper_name in
  let outcome, () =
    Eio.Time.with_timeout_exn real_clock signal_wait_s @@ fun () ->
    Eio.Fiber.pair
      (fun () ->
         Signal.interruptible_sleep ~clock ~stop:(Atomic.make false) ~wakeup
           ~interrupt_when (fun () ->
             let duration = prepare () in
             check (float 0.) "row waits for the tick" 600. duration;
             Eio.Promise.resolve started ();
             duration))
      (fun () ->
         Eio.Promise.await sleeping;
         tick "off";
         check bool "pass one sleep chunk" true (Eio_mock.Clock.try_advance clock))
  in
  check bool "a save interrupts an active wait" true
    (match outcome with Signal.Woken -> true | Signal.Timeout | Signal.Stopped -> false);
  clear root;
  check (float 0.) "tick off keeps the periodic rest" periodic_wait (prepare ());
  check (option (float 0.)) "a held row does not immediately wake again" None (deadline root);
  tick "30";
  check (option (float 0.)) "a save does not manufacture work" None (deadline root)

let test_committed_text_announces_and_publications_do_not () =
  Adopted_workspace.with_adopted None @@ fun () ->
  Masc_test_deps.with_process_env "OPENAI_API_KEY" (Some "synthetic-no-network") @@ fun () ->
  let root = Filename.temp_dir "runtime-config-announce-" "" in
  let config_root = Config_dir_resolver.base_path_config_root ~cwd:root root in
  Masc_test_deps.with_workspace root @@ fun () ->
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let clock = Eio.Stdenv.clock env in
  let previous_runtime = Runtime_config_commit.For_testing.snapshot () in
  let previous_startup = Runtime_startup_state.get () in
  let previous_catalog = Llm_provider.Catalog_snapshot.current () in
  Fun.protect ~finally:(fun () ->
    Config_boot_overrides.reset_for_tests ();
    Runtime_exact_output_registry.unpublish () |> ignore;
    Runtime_config_commit.For_testing.restore previous_runtime;
    Runtime_startup_state.set previous_startup;
    Llm_provider.Catalog_snapshot.publish previous_catalog;
    Fs_compat.remove_tree root) @@ fun () ->
  Llm_provider.Catalog_snapshot.reset ();
  Fs_compat.mkdir_p config_root;
  let path = Filename.concat config_root "runtime.toml" in
  let heard = Eio.Stream.create max_int in
  let id = "runtime-config-announce" in
  Sse.subscribe_external ~may_read:(fun _ -> true) ~id
    ~callback:(fun (event : Sse.external_event) ->
      match Json_util.assoc_string_opt "type" event.ext_payload with
      | Some kind when String.equal kind Runtime_config_changed_event.event_type ->
        Eio.Stream.add heard ()
      | Some _ | None -> ())
    ();
  Fun.protect ~finally:(fun () -> Sse.unsubscribe_external id) @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  Server_runtime_config_broadcast.install ~sw ~base_path:root;
  let expect_change label =
    match Eio.Time.with_timeout clock signal_wait_s (fun () -> Ok (Eio.Stream.take heard)) with
    | Ok () -> ()
    | Error `Timeout -> failf "%s: no runtime config change" label
  in
  let expect_quiet label =
    Eio.Time.sleep clock quiet_wait_s;
    check int label 0 (Eio.Stream.length heard)
  in
  Fs_compat.save_file path (runtime_toml ());
  (match Runtime.init_default ~config_path:path with
   | Ok () -> ()
   | Error detail -> failf "runtime initialization: %s" detail);
  Server_runtime_bootstrap.publish_exact_output_registry ();
  expect_quiet "a startup load writes no text";
  (match Runtime_config_commit.save_config_text ~runtime_config_path:path (runtime_toml ()) with
   | Ok _ -> ()
   | Error detail -> failf "save: %s" detail);
  expect_change "a committed text";
  (* RFC-0482 §3.1: a terminal reader's pick goes through the same commit,
     and the same pick again leaves the text and the readers alone. *)
  let pick () =
    match
      Runtime_config_commit.edit_config_text_if_changed ~runtime_config_path:path
        (fun content ->
           Tui_preference.edit (Tui_preference.Theme_chosen (Some "ayu-dark")) content
           |> Result.map_error (fun _ -> "the preference text has a value left open"))
    with
    | Ok (Runtime_config_commit.Config_text_committed _) -> `Committed
    | Ok (Runtime_config_commit.Config_text_unchanged _) -> `Unchanged
    | Error detail -> failf "tui preference: %s" detail
  in
  check bool "a new pick commits" true (pick () = `Committed);
  expect_change "a TUI preference";
  check bool "the same pick again commits nothing" true (pick () = `Unchanged);
  expect_quiet "an unchanged pick";
  (* Both values are in the file now. The one its readers read at each use
     holds by the time they are told; the one its loop read when it started
     waits for a restart. *)
  let sweep_sec = Env_config_keeper.KeeperSupervisor.sweep_interval_sec () in
  (match
     Runtime_config_commit.save_config_text ~runtime_config_path:path
       (runtime_toml ()
        ^ "[heartbeat]\ninterval_sec = 47\n[supervisor]\nsweep_sec = 97.0\n\
           [slack]\ntrigger_policy = \"all\"\n[discord]\ntrigger_policy = \"mention_only\"\n")
   with
   | Ok _ -> ()
   | Error detail -> failf "save: %s" detail);
  expect_change "saved Keeper settings";
  check int "the saved interval is in force" 47
    (Env_config_keeper.KeeperKeepalive.interval_sec ());
  check string "Slack judges by the saved policy" "all"
    Yojson.Safe.Util.(
      Channel_gate_slack_state.status_json () |> member "trigger_policy" |> to_string);
  check string "Discord judges by the saved policy" "mention_only"
    Yojson.Safe.Util.(
      Channel_gate_discord_state.status_json () |> member "trigger_policy" |> to_string);
  check (float 0.) "the sweep keeps the time its loop started with" sweep_sec
    (Env_config_keeper.KeeperSupervisor.sweep_interval_sec ());
  (* A policy nobody can read never widens who is answered. *)
  (match
     Runtime_config_commit.save_config_text ~runtime_config_path:path
       (runtime_toml ()
        ^ "[slack]\ntrigger_policy = \"mention_only\"\n\
           [discord]\ntrigger_policy = \"everyone\"\n")
   with
   | Ok _ -> ()
   | Error detail -> failf "save: %s" detail);
  expect_change "a saved policy that names none";
  check string "Slack takes its own valid policy" "mention_only"
    Yojson.Safe.Util.(
      Channel_gate_slack_state.status_json () |> member "trigger_policy" |> to_string);
  check string "Discord keeps the policy it had" "mention_only"
    Yojson.Safe.Util.(
      Channel_gate_discord_state.status_json () |> member "trigger_policy" |> to_string);
  pending_ticks ~root ~path ~expect_change ~real_clock:clock;
  Runtime.enter_setup_required ~reason:Runtime_startup_state.Config_missing ();
  expect_quiet "setup-required writes no text"

let () =
  run "runtime_config_announce"
    [ ( "text"
      , [ test_case "a committed text announces and a bare publication does not" `Quick
            test_committed_text_announces_and_publications_do_not ] )
    ]
