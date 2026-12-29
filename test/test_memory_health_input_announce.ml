(* A write to a file a Keeper's memory health row reads tells the
   workspace's readers that this Keeper's row moved, after emptying the row
   the server keeps. *)

open Alcotest
open Masc

(* The Keeper a memory health announcement names, or [None] for any other
   event on the runtime. *)
let memory_health_keeper (payload : Yojson.Safe.t) =
  match payload with
  | `Assoc fields ->
    (match List.assoc_opt "type" fields, Workspace_dataset_event.of_fields fields with
     | Some (`String kind), Ok (Workspace_dataset_event.Memory_health { keeper })
       when String.equal kind Workspace_dataset_event.event_type -> Some keeper
     | ( Some _ | None )
     , Ok
         Workspace_dataset_event.(
           ( Repositories | Candle_ledger | Candle_shop_receipts | Backlog | Verification_requests | Harness_verdicts | Goals
           | Runtime_config | Keeper_metrics _
           | Clients | Account_emails | Provider_usage | Provider_standing | Runtime_alerts
           | Keeper_costs | Runtime_metrics
           | Machine_live _ | Play_room _ | Lane_addons _ | Lane_addon_declarations | Browser_observation _
           | Keeper_oauth_attempts _ | Memory_health _ | Memory_sources | World_memory | Play_seats | Patchbay
           | Dashboard_observation _ ))
     | (Some _ | None), Error _ -> None)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
;;

(* Neither keepers directory exists when [f] starts, so the server resolves
   each through its existing ancestor. *)
let with_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let scratch = Unix.realpath (Filename.temp_dir "memory-health-announce-" "") in
  let elsewhere = Unix.realpath (Filename.temp_dir "memory-health-elsewhere-" "") in
  Fun.protect
    ~finally:(fun () ->
      Fs_compat.remove_tree scratch;
      Fs_compat.remove_tree elsewhere)
    (fun () ->
      let config = Workspace.default_config scratch in
      ignore (Workspace.init config ~agent_name:None);
      let base_path = config.Workspace.base_path in
      let config_keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
      let runtime_keepers_dir = Workspace.keepers_runtime_dir config in
      (* Only directories inside this test's own scratch directory are
         removed; anything else fails the test first. *)
      List.iter
        (fun dir ->
           if not (String.starts_with ~prefix:(scratch ^ "/") dir)
           then fail ("a keepers dir outside the test's scratch directory: " ^ dir);
           if Sys.file_exists dir then Fs_compat.remove_tree dir)
        [ config_keepers_dir; runtime_keepers_dir ];
      let heard = ref [] in
      let notices = Eio.Stream.create 1 in
      let id = "memory-health-input-announce" in
      Sse.subscribe_external ~may_read:(fun _ -> true) ~id
        ~callback:(fun (event : Sse.external_event) ->
          Option.iter
            (fun keeper ->
               heard := keeper :: !heard;
               Eio.Stream.add notices ())
            (memory_health_keeper event.ext_payload))
        ();
      Fun.protect ~finally:(fun () -> Sse.unsubscribe_external id) (fun () ->
        f ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env)
          ~await_health:(fun () -> Eio.Stream.take notices)
          ~config ~elsewhere ~config_keepers_dir ~runtime_keepers_dir
          ~heard:(fun () -> List.rev !heard)))
;;

let test_writes_under_the_workspace_announce_their_keeper () =
  with_workspace
  @@ fun ~clock:_ ~mono_clock ~await_health ~config ~elsewhere
       ~config_keepers_dir ~runtime_keepers_dir ~heard ->
  Eio.Switch.run (fun sw ->
    (* Neither directory exists yet: the server names each under its
       resolved ancestor, where the first write creates it. *)
    Server_memory_health_broadcast.install ~sw ~mono_clock ~config;
    Fs_compat.mkdir_p config_keepers_dir;
    Fs_compat.mkdir_p runtime_keepers_dir;
    Keeper_memory_health_input.written Health_only ~keepers_dir:runtime_keepers_dir ~keeper_id:"largo";
    await_health ();
    check (list string) "a write under the runtime keepers dir names its Keeper"
      [ "largo" ] (heard ());
    Keeper_memory_health_input.written Inventory ~keepers_dir:config_keepers_dir ~keeper_id:"piano";
    await_health ();
    check (list string) "a write under the config keepers dir names its Keeper"
      [ "largo"; "piano" ] (heard ());
    (* A writer that reached the directory through a symlink names the same
       directory once the signal resolves it. *)
    let alias = Filename.concat elsewhere "runtime-keepers-alias" in
    Unix.symlink runtime_keepers_dir alias;
    Keeper_memory_health_input.written Health_only ~keepers_dir:alias ~keeper_id:"largo";
    await_health ();
    check (list string) "a write through a symlinked keepers dir names its Keeper"
      [ "largo"; "piano"; "largo" ] (heard ());
    Keeper_memory_commit_notifications.notify_committed
      { Keeper_memory_commit_notifications.keepers_dir = Unix.realpath config_keepers_dir
      ; keeper_id = "forte"
      ; store = Keeper_memory_commit_notifications.Source_bound
      ; revision = 3
      };
    await_health ();
    check (list string) "a snapshot commit names its Keeper"
      [ "largo"; "piano"; "largo"; "forte" ] (heard ());
    Keeper_memory_health_input.written Health_only ~keepers_dir:elsewhere ~keeper_id:"largo";
    Keeper_memory_commit_notifications.notify_committed
      { Keeper_memory_commit_notifications.keepers_dir = elsewhere
      ; keeper_id = "largo"
      ; store = Keeper_memory_commit_notifications.Ordinary
      ; revision = 4
      };
    check (list string) "a write under another directory is not this workspace's"
      [ "largo"; "piano"; "largo"; "forte" ] (heard ()));
  Keeper_memory_health_input.written Health_only ~keepers_dir:runtime_keepers_dir ~keeper_id:"largo";
  check (list string) "once the server's switch is released nothing is announced"
    [ "largo"; "piano"; "largo"; "forte" ] (heard ())
;;

let require = function
  | Ok value -> value
  | Error detail -> fail detail
;;

(* The writers have already committed and some still have bookkeeping to do,
   so a subscriber that raises, a cancellation included, stops neither the
   other subscribers nor the writer. *)
let test_a_failing_subscriber_stops_nothing () =
  with_workspace
  @@ fun ~clock:_ ~mono_clock:_ ~await_health:_ ~config:_ ~elsewhere:_
       ~config_keepers_dir:_ ~runtime_keepers_dir ~heard:_ ->
  Fs_compat.mkdir_p runtime_keepers_dir;
  let told = ref 0 in
  let unsubscribers =
    [ Keeper_memory_health_input.subscribe (fun _ -> failwith "subscriber fault")
    ; Keeper_memory_health_input.subscribe (fun _ ->
        raise (Eio.Cancel.Cancelled (Failure "subscriber cancellation")))
    ; Keeper_memory_health_input.subscribe (fun _ -> incr told)
    ]
  in
  Fun.protect ~finally:(fun () -> List.iter (fun unsubscribe -> unsubscribe ()) unsubscribers)
    (fun () ->
      Keeper_memory_health_input.written Health_only ~keepers_dir:runtime_keepers_dir ~keeper_id:"largo";
      check int "the other subscriber still heard it, and the writer went on" 1 !told)
;;

(* The retention pass tells the row's readers about each Keeper whose turn
   records lost a day file, and about no other store's. *)
let test_a_turn_record_prune_tells_its_keeper () =
  with_workspace
  @@ fun ~clock:_ ~mono_clock:_ ~await_health:_ ~config ~elsewhere:_
       ~config_keepers_dir:_ ~runtime_keepers_dir ~heard:_ ->
  let module Store = Dated_jsonl.Store in
  let masc_root = Common.masc_dir_from_base_path ~base_path:config.Workspace.base_path in
  let root = Store.root_of_masc_dir masc_root in
  let turn_records = Store.keeper root ~keeper:"largo" Store.Keeper.Turn_records in
  check bool "a per-keeper location names its Keeper and store" true
    (Store.keeper_store turn_records = Some ("largo", Store.Keeper.Turn_records));
  check bool "a workspace store names no Keeper" true
    (Option.is_none (Store.keeper_store (Store.at root Store.Root.Costs)));
  let old_day_file location =
    let dated = Store.dated_path location ~ts:(Unix.gettimeofday () -. (400. *. 86_400.)) in
    Fs_compat.mkdir_p (Filename.dirname dated.path);
    Out_channel.with_open_text dated.path (fun oc -> output_string oc "{}\n");
    dated.path
  in
  let files =
    [ old_day_file turn_records
    ; old_day_file (Store.keeper root ~keeper:"largo" Store.Keeper.Execution_receipts)
    ; old_day_file (Store.keeper root ~keeper:"piano" Store.Keeper.Metrics)
    ]
  in
  let told = ref [] in
  let unsubscribe =
    Keeper_memory_health_input.subscribe
      (fun { Keeper_memory_health_input.keepers_dir; keeper_id; _ } ->
         told := (keepers_dir, keeper_id) :: !told)
  in
  Fun.protect ~finally:unsubscribe (fun () ->
    ignore (Server_runtime_startup_maintenance.prune_shared_jsonl_stores ~days:30 ~masc_root
            : int));
  check (list bool) "every old day file is gone" [ false; false; false ]
    (List.map Sys.file_exists files);
  check (list (pair string string)) "only the turn records' Keeper is told, once"
    [ Unix.realpath runtime_keepers_dir, "largo" ] (List.rev !told)
;;

(* What [Query.workspaceMemoryLedger] says of the ledger, through the cache
   that query keeps. *)
let ledger_status ~config =
  let response =
    Masc_test_graphql.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~query:"{ workspaceMemoryLedger { status } }" ()
  in
  Yojson.Safe.(
    from_string response.body |> Util.member "data" |> Util.member "workspaceMemoryLedger"
    |> Util.member "status" |> Util.to_string)
;;

(* A reader the announcement wakes reads the write that woke it, not the answer
   kept from before. *)
let test_world_writes_announce_what_a_reader_then_sees () =
  with_workspace
  @@ fun ~clock:_ ~mono_clock ~await_health ~config ~elsewhere ~config_keepers_dir
       ~runtime_keepers_dir ~heard ->
  let base_path = config.Workspace.base_path in
  let seen = ref [] in
  let notices = Eio.Stream.create 1 in
  let id = "world-memory-write-announcement" in
  let changed (event : Sse.external_event) =
    match event.ext_payload with
    | `Assoc fields ->
      (match Workspace_dataset_event.of_fields fields with
       | Ok Workspace_dataset_event.World_memory -> Some `World
       | Ok Workspace_dataset_event.Memory_sources -> Some `Sources
       | Ok Workspace_dataset_event.(
           ( Repositories | Candle_ledger | Candle_shop_receipts | Backlog | Verification_requests | Harness_verdicts | Goals
           | Runtime_config | Keeper_metrics _
           | Clients | Account_emails | Provider_usage | Provider_standing | Runtime_alerts
           | Keeper_costs | Runtime_metrics
           | Machine_live _ | Play_room _ | Lane_addons _ | Lane_addon_declarations | Browser_observation _
           | Keeper_oauth_attempts _ | Memory_health _ | Play_seats | Patchbay | Dashboard_observation _ ))
       | Error _ -> None)
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
  in
  Sse.subscribe_external ~may_read:(fun _ -> true) ~id
    ~callback:(fun event ->
      Option.iter (fun kind ->
        seen := Result.is_ok (Workspace_memory_ledger.load ~base_path) :: !seen;
        Eio.Stream.add notices kind) (changed event))
    ();
  Fun.protect ~finally:(fun () -> Sse.unsubscribe_external id) (fun () ->
    Eio.Switch.run (fun sw ->
      Server_memory_health_broadcast.install ~sw ~mono_clock ~config;
      check string "no ledger is written yet" "MISSING" (ledger_status ~config);
      Fs_compat.mkdir_p runtime_keepers_dir;
      let keeper_name = "largo" in
      Keeper_request_start.record ~config ~keeper_name
        { trace_id = "start"; sends_from = From_handoff_list; log_end = Before_start };
      await_health ();
      (* The second health delivery also lets the publisher finish the
         first batch, including any spurious workspace-wide wakeup. *)
      Keeper_request_start.forget ~config ~keeper_name;
      await_health ();
      check (list string) "request boundaries still reach the Keeper's readers"
        [keeper_name; keeper_name] (heard ());
      check (list bool) "request activity does not clear a shared reading" [] !seen;
      Workspace_memory_ledger.save ~base_path Workspace_memory_ledger.empty |> require;
      let await_sources () =
        match Eio.Stream.take notices with
        | `Sources -> ()
        | `World -> fail "a source write withdrew the shared World view"
      in
      await_sources ();
      check (list bool) "the ledger is readable at notification" [ true ] !seen;
      check string "the woken reader reads the new ledger" "AVAILABLE" (ledger_status ~config);
      Fs_compat.mkdir_p config_keepers_dir;
      List.iter (fun store ->
        Keeper_memory_commit_notifications.notify_committed
          { keepers_dir = Unix.realpath config_keepers_dir; keeper_id = keeper_name
          ; store; revision = 1 };
        await_health ();
        await_sources ())
        Keeper_memory_commit_notifications.[ Ordinary; Source_bound ];
      (* A removal or change of visibility can invalidate both views. *)
      Keeper_memory_health_input.written Inventory ~keepers_dir:config_keepers_dir ~keeper_id:keeper_name;
      await_health ();
      let first = Eio.Stream.take notices in
      let second = Eio.Stream.take notices in
      check bool "membership changes recheck both sources and World" true (first <> second);
      seen := [];
      Workspace_memory_changed.written ~directory:elsewhere;
      check (list bool) "another workspace is not announced here" [] !seen);
    Workspace_memory_ledger.save ~base_path Workspace_memory_ledger.empty |> require;
    check (list bool) "a released server no longer announces" [] !seen)
;;

let test_world_commit_keeps_its_result_when_a_subscriber_cancels () =
  with_workspace
  @@ fun ~clock:_ ~mono_clock:_ ~await_health:_ ~config ~elsewhere:_ ~config_keepers_dir:_
       ~runtime_keepers_dir:_ ~heard:_ ->
  let base_path = config.Workspace.base_path in
  let reason = Failure "cancel World writer after its atomic commit" in
  let returned = ref false in
  (match Eio.Cancel.sub (fun owner ->
     let unsubscribe = Workspace_memory_changed.subscribe (fun ~directory:_ ->
       Eio.Cancel.cancel owner reason;
       raise (Eio.Cancel.Cancelled Exit)) in
     Fun.protect ~finally:unsubscribe (fun () ->
       Workspace_memory_ledger.save ~base_path Workspace_memory_ledger.empty |> require;
       returned := true;
       Eio.Fiber.check ())) with
   | () -> fail "the writer's actual cancellation disappeared"
   | exception Eio.Cancel.Cancelled actual when actual == reason -> ()
   | exception exn -> raise exn);
  check bool "the committed save returned its original result before cancellation" true !returned;
  check bool "the committed ledger remains readable" true
    (Result.is_ok (Workspace_memory_ledger.load ~base_path))
;;

let test_world_writer_never_waits_for_sse_fanout () =
  with_workspace
  @@ fun ~clock ~mono_clock ~await_health ~config ~elsewhere:_
       ~config_keepers_dir:_ ~runtime_keepers_dir ~heard:_ ->
  let base_path = config.Workspace.base_path in
  let started, mark_started = Eio.Promise.create () in
  let release, finish_fanout = Eio.Promise.create () in
  let is_world (event : Sse.external_event) =
    match event.ext_payload with
    | `Assoc fields ->
      List.assoc_opt "type" fields = Some (`String Workspace_dataset_event.event_type)
      && Result.fold ~error:(fun _ -> false)
           ~ok:(fun dataset -> Workspace_dataset_event.kind dataset = `Memory_sources)
           (Workspace_dataset_event.of_fields fields)
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> false
  in
  let id = "world-memory-suspended-fanout" in
  Sse.subscribe_external ~may_read:(fun _ -> true) ~id
    ~callback:(fun event ->
      if is_world event then (
        if not (Eio.Promise.is_resolved started) then Eio.Promise.resolve mark_started ();
        Eio.Promise.await release)) ();
  Fun.protect ~finally:(fun () -> Sse.unsubscribe_external id) (fun () ->
    (* This only bounds a failed deadlock regression; it is not product cadence. *)
    match Eio.Time.with_timeout clock 10.0 (fun () ->
      Eio.Switch.run (fun sw ->
        Server_memory_health_broadcast.install ~sw ~mono_clock ~config;
        Workspace_memory_ledger.save ~base_path Workspace_memory_ledger.empty |> require;
        Eio.Promise.await started;
        (* A suspended World fanout also cannot hold up another read model.
           The signal names the directory a write resolved to, so it exists. *)
        Fs_compat.mkdir_p runtime_keepers_dir;
        Keeper_memory_health_input.written Health_only ~keepers_dir:runtime_keepers_dir ~keeper_id:"largo";
        await_health ();
        Eio.Promise.resolve finish_fanout ());
      Ok ()) with
    | Ok () -> ()
    | Error `Timeout -> fail "a committed writer or sibling read model waited for SSE fanout")
;;

let () =
  run "memory_health_input_announce"
    [ ( "workspace"
      , [ test_case "writes under the workspace announce their Keeper" `Quick
            test_writes_under_the_workspace_announce_their_keeper
        ; test_case "world writes invalidate before announcing" `Quick
            test_world_writes_announce_what_a_reader_then_sees
        ; test_case "World commit keeps its result when a subscriber cancels" `Quick
            test_world_commit_keeps_its_result_when_a_subscriber_cancels
        ; test_case "World writer never waits for SSE fanout" `Quick
            test_world_writer_never_waits_for_sse_fanout
        ] )
    ; ( "stores"
      , [ test_case "a turn record prune tells its Keeper" `Quick
            test_a_turn_record_prune_tells_its_keeper
        ; test_case "a failing subscriber stops nothing" `Quick
            test_a_failing_subscriber_stops_nothing
        ] )
    ]
;;
