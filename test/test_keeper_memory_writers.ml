(* The Memory writers of a workspace (RFC librarian-call-only-proposes
   §8.6, §9.5): a workspace has a table from its start to the end of the
   switch it was started on, the Keepers that table writes for are the
   Keeper registry's, their files are the workspace's, and a turn that
   closes is told to its Keeper's writer. *)

open Alcotest
module Host = Masc.Keeper_memory_writers
module Writers = Masc.Librarian_writers
module Machine = Masc.Librarian_machine
module Direct = Masc.Librarian_direct
module Effects = Masc.Librarian_effects
module Types = Masc.Keeper_memory_os_types
module Current = Masc.Keeper_memory_os_current
module Log_store = Masc.Librarian_log_store
module Turn_log = Masc.Keeper_turn_log
module Turn_store = Masc.Keeper_turn_log_store
module Registry = Masc.Keeper_registry
module Recorder = Masc.Keeper_turn_log_recorder
module Turn_writer = Masc.Keeper_turn_log_writer

let turn_log =
  match Turn_log.Log_id.of_string (String.make 32 'a') with
  | Some id -> id
  | None -> fail "the test log id is not 32 hexadecimal characters"
;;

let mark : Turn_log.mark =
  { trace = "trace-1"
  ; closed_messages = 0
  ; session = ""
  ; history_bytes = 0
  ; internal_bytes = 0
  ; chat_bytes = 0
  ; external_rows = 0
  }
;;

(* The turn log is where the Keeper's turns write it: in the workspace's
   Keeper runtime directory. *)
let start_turn_log (config : Masc.Workspace.config) keeper_id =
  match
    Turn_store.append
      ~path:
        (Turn_store.path_for_keepers_dir
           ~keepers_dir:(Masc.Workspace.keepers_runtime_dir config)
           ~keeper_id)
      ~at_end:0
      (Turn_log.Log_started { id = turn_log; at = 50.0; mark }, [])
  with
  | Ok (_ : Turn_store.appended) -> ()
  | Error (_ : Turn_store.append_error) -> fail "the turn log of the fixture was not written"
;;

let register (config : Masc.Workspace.config) name =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String name; "trace_id", `String ("trace-" ^ name) ])
  with
  | Error error -> fail ("meta fixture failed: " ^ error)
  | Ok meta ->
    let (_ : Masc.Keeper_registry_types.registry_entry) =
      Registry.register_offline ~base_path:config.base_path name meta
    in
    ()
;;

(* The store start's first step, as the server passes it. *)
let store_start = Masc.Keeper_turn_log_store_start.run

(* A Keeper's metadata on disk, as for a Keeper the server brought up: it
   names the session that holds the Keeper's stores. *)
let persist (config : Masc.Workspace.config) name =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String name; "trace_id", `String ("trace-" ^ name) ])
  with
  | Error error -> fail ("meta fixture failed: " ^ error)
  | Ok meta ->
    (match Masc.Keeper_meta_store.replace_snapshot config meta with
     | Ok () -> ()
     | Error detail -> fail ("keeper meta persistence failed: " ^ detail))
;;

let turn_log_rows (config : Masc.Workspace.config) keeper_id =
  let path =
    Turn_store.path_for_keepers_dir ~keepers_dir:(Masc.Workspace.keepers_runtime_dir config)
      ~keeper_id
  in
  In_channel.with_open_bin path In_channel.input_all
  |> String.split_on_char '\n'
  |> List.filter (fun row -> not (String.equal row ""))
  |> List.length
;;

(* A workspace in a temporary directory, adopted for the length of the case.
   The Keeper registry is the process's, so what a case registers is taken
   out when the case ends. *)
let with_workspace body =
  let root = Unix.realpath (Filename.temp_dir "memory-writers" "") in
  Masc_test_deps.with_workspace root (fun () ->
    Fun.protect ~finally:(fun () ->
      Registry.For_testing.clear ();
      Fs_compat.remove_tree root) (fun () ->
      Eio_main.run (fun (_ : Eio_unix.Stdenv.base) ->
        body (Masc.Workspace.default_config root))))
;;

let table (config : Masc.Workspace.config) =
  match Host.find ~base_path:config.base_path with
  | Some table -> table
  | None -> fail "the workspace has no table"
;;

let remember claim =
  Direct.Remember { claim; category = Types.Fact; basis = Types.Observed Types.Transcript }
;;

let answer_text : Machine.write_answer -> string = function
  | Written _ -> "written"
  | Already_held -> "already held"
  | Already_done -> "already done"
  | Recovery_required _ -> "needs recovery"
  | Already_absent -> "already absent"
  | Refused (_ : Direct.refusal) -> "refused"
  | Not_a_snapshot (_ : Masc.Librarian_envelope.refusal) -> "not a snapshot"
  | Unavailable Writers_closed -> "writers closed"
  | Unavailable Keeper_retired -> "keeper retired"
  | Unavailable (Store_stopped (_ : Masc.Librarian_store.stop)) -> "store stopped"
;;

let write config keeper claim =
  answer_text
    (Writers.write (table config) keeper ~by:Effects.Keeper ~trace:"turn-1" (remember claim))
;;

let test_table_lives_with_its_switch () =
  with_workspace (fun config ->
    check bool "no table before the start" true
      (Option.is_none (Host.find ~base_path:config.base_path));
    Eio.Switch.run (fun sw ->
      let (_ : Writers.t) =
        Host.start ~sw ~ask:Masc_test_deps.never_asks
          ~ask_room:Masc_test_deps.never_makes_room ~start_turn_log:(store_start config) ~config
      in
      check bool "a table after the start" true
        (Option.is_some (Host.find ~base_path:config.base_path));
      check bool "another workspace has none" true
        (Option.is_none (Host.find ~base_path:(Filename.temp_dir "memory-writers-other" ""))));
    check bool "no table after its switch ended" true
      (Option.is_none (Host.find ~base_path:config.base_path)))
;;

(* The first table's switch ends before the second's. *)
let test_a_second_start_replaces_the_table () =
  with_workspace (fun config ->
    Eio.Switch.run (fun long ->
      let second =
        Eio.Switch.run (fun short ->
          let (_ : Writers.t) =
            Host.start ~sw:short ~ask:Masc_test_deps.never_asks
              ~ask_room:Masc_test_deps.never_makes_room ~start_turn_log:(store_start config) ~config
          in
          let first = table config in
          let (_ : Writers.t) =
            Host.start ~sw:long ~ask:Masc_test_deps.never_asks
              ~ask_room:Masc_test_deps.never_makes_room ~start_turn_log:(store_start config) ~config
          in
          let second = table config in
          check bool "the later table is the workspace's" false (second == first);
          second)
      in
      check bool "the end of the first table's switch leaves the later table" true
        (table config == second)))
;;

let test_writers_are_the_registry_s () =
  with_workspace (fun config ->
    Eio.Switch.run (fun sw ->
      let (_ : Writers.t) =
        Host.start ~sw ~ask:Masc_test_deps.never_asks
          ~ask_room:Masc_test_deps.never_makes_room ~start_turn_log:(store_start config) ~config
      in
      start_turn_log config "keeper-a";
      check string "a Keeper that is not registered has no writer" "keeper retired"
        (write config "keeper-a" "the port is 8935");
      register config "keeper-a";
      check string "a registered Keeper is written to" "written"
        (write config "keeper-a" "the port is 8935")))
;;

let test_files_are_the_workspace_s () =
  with_workspace (fun config ->
    Eio.Switch.run (fun sw ->
      let (_ : Writers.t) =
        Host.start ~sw ~ask:Masc_test_deps.never_asks
          ~ask_room:Masc_test_deps.never_makes_room ~start_turn_log:(store_start config) ~config
      in
      register config "keeper-a";
      start_turn_log config "keeper-a";
      check string "written" "written" (write config "keeper-a" "the port is 8935");
      let keepers_dir =
        Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
      in
      (match Current.read_for_keepers_dir ~keepers_dir ~keeper_id:"keeper-a" with
       | Ok (Some snapshot) ->
         check (list string) "the snapshot the Keeper's requests read holds the claim"
           [ "the port is 8935" ]
           (List.map (fun (fact : Types.fact) -> fact.claim) snapshot.facts)
       | Ok None -> fail "no snapshot in the Keeper config directory"
       | Error detail -> fail detail);
      check bool "the commit log is beside it" true
        (Sys.file_exists (Log_store.path_for_keepers_dir ~keepers_dir ~keeper_id:"keeper-a"))))
;;

(* §8.6: a Keeper whose first pulse or write comes before its first turn.
   Its writer's boot writes the turn log's first line, and the store opens.
   A Keeper whose metadata is not on disk has no stores to name the first
   line from, and its store stops. *)
let test_a_keeper_without_a_turn_log () =
  with_workspace (fun config ->
    ignore (Masc.Workspace.init config ~agent_name:None);
    Eio.Switch.run (fun sw ->
      let (_ : Writers.t) =
        Host.start ~sw ~ask:Masc_test_deps.never_asks
          ~ask_room:Masc_test_deps.never_makes_room ~start_turn_log:(store_start config) ~config
      in
      register config "keeper-a";
      persist config "keeper-a";
      check string "the first boot starts the turn log, and the store opens" "written"
        (write config "keeper-a" "the port is 8935");
      check int "the turn log has its one first line" 1 (turn_log_rows config "keeper-a");
      register config "keeper-b";
      check string "a Keeper with no metadata on disk" "store stopped"
        (write config "keeper-b" "the port is 8935")))
;;

(* §9.5: the step that appends a turn's [Closed] line tells the Keeper's
   writer, and the table makes the writer on that hint. The [Opened] line
   tells nothing. *)
let test_a_closed_turn_is_told_to_the_writer () =
  with_workspace (fun config ->
    Eio.Switch.run (fun sw ->
      let (_ : Writers.t) =
        Host.start ~sw ~ask:Masc_test_deps.never_asks
          ~ask_room:Masc_test_deps.never_makes_room ~start_turn_log:(store_start config) ~config
      in
      register config "keeper-a";
      let place : Recorder.place =
        { keepers_dir = Masc.Workspace.keepers_runtime_dir config
        ; base_path = config.base_path
        ; keeper_name = "keeper-a"
        ; session_dir = Filename.temp_dir "memory-writers-session" ""
        ; session_id = "trace-1"
        }
      in
      let record event =
        let answer = Recorder.record ~at:100.0 ~new_log_id:turn_log place event in
        (match answer with
         | Ok (Appended _) -> ()
         | Ok Nothing_to_append -> fail "nothing was appended"
         | Error error -> fail (Recorder.not_recorded_to_string error));
        answer
      in
      let writers () = List.map fst (Writers.statuses (table config)) in
      let admitted =
        record
          (Turn_writer.Admit
             { turn_ref = Ids.Turn_ref.make ~trace_id:"trace-1" ~absolute_turn:1
             ; runtime = "test-runtime"
             ; task = Turn_log.No_task
             ; stimuli = []
             })
      in
      check (list string) "an opened turn makes no writer" [] (writers ());
      let (_ : (Recorder.recorded, Recorder.not_recorded) result) =
        record
          (Turn_writer.Finish { admitted = Recorder.admitted admitted; ending = Turn_writer.Completed })
      in
      check (list string) "its closed line made the Keeper's writer" [ "keeper-a" ] (writers ())))
;;

(* A real admission, with a writer whose store cannot finish opening
   until the turn lets it. No view captured here can serve the request. *)
let test_open_during_turn_preparation () =
  with_workspace (fun config ->
    Eio.Switch.run (fun sw ->
      let name = "keeper-a" in
      let opening, started = Eio.Promise.create () in
      let opened, release = Eio.Promise.create () in
      let boots = Atomic.make 0 in
      let start_turn_log keeper =
        Atomic.incr boots;
        Eio.Promise.resolve started ();
        Eio.Promise.await opened;
        store_start config keeper
      in
      let writers =
        Host.start ~sw ~ask:Masc_test_deps.never_asks
          ~ask_room:Masc_test_deps.never_makes_room ~start_turn_log ~config
      in
      register config name;
      register config "idle-keeper";
      let place : Recorder.place =
        { keepers_dir = Masc.Workspace.keepers_runtime_dir config
        ; base_path = config.base_path
        ; keeper_name = name
        ; session_dir = config.base_path
        ; session_id = "trace-1"
        }
      in
      let read () =
        Masc.Keeper_covered_point.read ~config ~keeper_name:name ~trace_id:place.session_id
          ~openings:(Runtime_model_input_tail_window.openings [])
      in
      let module Turn = Masc.Keeper_turn_log_turn in
      Turn.around ~place
        ~turn_ref:(Ids.Turn_ref.make ~trace_id:place.session_id ~absolute_turn:1)
        ~runtime:"test-runtime" ~task:Turn_log.No_task ~stimuli:[] ~succeeded:(fun () -> true)
        (fun turn ->
          Fun.protect ~finally:(fun () -> Eio.Promise.resolve release ()) (fun () ->
            check (list string) "admission alone is not a hint" [] (List.map fst (Writers.statuses writers));
            Turn.prepare_memory_read turn;
            check (list string) "only the admitted Keeper opens" [ name ]
              (List.map fst (Writers.statuses writers));
            Eio.Promise.await opening;
            match read () with
            | Error `Booting -> ()
            | Ok _ | Error (`Stopped _ | `Writers_not_started | `No_writer) ->
              fail "the blocked store cannot give the request a read end");
          check string "a direct write waits for the same store" "written"
            (write config name "the port is 8935");
          (match read () with
           | Ok { place = Nothing_read; working_state = None } -> ()
           | Ok { place = Nothing_read; working_state = Some _ }
           | Ok { place = (Covered _ | Front_unresolved _); _ }
           | Error _ -> fail "the request must read the open writer again");
          check int "no extra log rows before closing" 2 (turn_log_rows config name));
      check int "the admitted turn still closed" 3 (turn_log_rows config name);
      check int "one writer across preparation, reads and close" 1 (Atomic.get boots)))
;;

(* Stop in the real prompt callback, before any provider or close hint.
   [statuses] cannot create a writer. *)
let test_fleet_prompt_already_has_a_writer () =
  let open Masc in
  with_workspace (fun config ->
    Eio.Switch.run (fun sw ->
      let name = "keeper-fleet" in
      let meta =
        match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String name ]) with
        | Ok meta -> meta
        | Error detail -> fail detail
      in
      let base_path = config.base_path in
      let (_ : Keeper_registry_types.registry_entry) = Registry.register_offline ~base_path name meta in
      let writers =
        Host.start ~sw ~ask:Masc_test_deps.never_asks ~ask_room:Masc_test_deps.never_makes_room
          ~start_turn_log:(store_start config) ~config
      in
      let exception Saw_prompt of string list in
      let snapshot = Skill_catalog_snapshot.config_unreadable ~detail:"no skill publication" in
      match
        Keeper_agent_run.run_turn ~keeper_turn_id:1 ~chat_writer:(Lazy.from_val Slack_turn_admission_laws.Not_slack)
          ~release_post:(fun _ ~draft:_ -> Ok ())
          ~approval_admission:Keeper_approval_origin.Unavailable ~config ~meta ~base_dir:base_path
          ~publication_recovery:
            { Keeper_publication_recovery_availability.provider =
                Keeper_publication_recovery_availability.non_runtime_provider
            ; keeper_name = name }
          ~profile_defaults:Keeper_types_profile_defaults.empty_keeper_profile_defaults
          ~turn_ctx_cell:(Keeper_tool_call_log.create_turn_ctx_cell ()) ~max_context:4096
          ~build_turn_prompt:(fun ~base_system_prompt:_ ~messages:_ ->
            raise (Saw_prompt (List.map fst (Writers.statuses writers))))
          ~user_message:"continue" ~speaker:(Keeper_turn_principal.Spoke (Person Owner))
          ~opening:(Keeper_turn_opening.Message { person_caller = None; dashboard_sender = None })
          ~resume:Keeper_turn_resume.Admitted_input
          ~skill_snapshot:snapshot
          ~tool_authority:(Keeper_turn_tool_authority.capture ~config ~keeper_name:name ~snapshot)
          ~runtime_id:"unconfigured-test-runtime" ()
      with
      | exception Saw_prompt names -> check (list string) "writer before prompt" [ name ] names
      | { result = Error error; _ } -> fail (Agent_core.Error.to_string error)
      | { result = Ok _; _ } -> fail "turn returned without preparing a prompt"))
;;

module Source = Masc.Keeper_memory_source_current

let with_writer_pair ?(pool = false) body =
  let root = Unix.realpath (Filename.temp_dir "writer-pair" "") in
  Fun.protect ~finally:(fun () ->
    Registry.For_testing.clear ();
    Fs_compat.remove_tree root)
  @@ fun () ->
  Masc_test_deps.with_file_owned_values
    [ Env_config.KeeperMemoryOs.facts_max_bytes_env_key, "500" ]
  @@ fun () ->
  Eio_main.run @@ fun (env : Eio_unix.Stdenv.base) ->
  Eio.Switch.run @@ fun sw ->
  if pool then (
    Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
    Eio.Switch.on_release sw Domain_pool_ref.clear_for_tests);
  let keeper_id = "shared-name" in
  let make name start_turn_log =
    let dir = Filename.concat root name in
    Fs_compat.mkdir_p dir;
    let config = Masc.Workspace.default_config dir in
    let writers =
      Host.start ~sw ~ask:Masc_test_deps.never_asks ~ask_room:Masc_test_deps.never_makes_room
        ~start_turn_log ~config
    in
    register config keeper_id;
    config, writers
  in
  let left, active = make "left" (fun _ -> Ok ()) in
  let right, stopped = make "right" (fun _ -> Error "unavailable fixture") in
  let directory (config : Masc.Workspace.config) =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  check bool "independent stores" false (String.equal (directory left) (directory right));
  start_turn_log left keeper_id;
  let meta =
    match Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String keeper_id; "trace_id", `String "trace-pair" ])
    with
    | Ok meta -> meta
    | Error detail -> fail detail
  in
  let save ?(ordinary_facts = fun ~keepers_dir:_ -> Ok []) config size =
    let root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
    Fs_compat.mkdir_p root;
    let source_path = "source.txt" in
    Fs_compat.save_file (Filename.concat root source_path) "source\n";
    Source.upsert_file_fact ~ordinary_facts ~config ~meta
      ~keepers_dir:(directory config) ~now:100.0 ~claim:(String.make size 'v') ~source_path ()
  in
  body ~keeper_id ~left ~right ~active ~stopped ~save
;;

let must_save = function
  | Ok snapshot -> snapshot
  | Error why -> fail (Source.write_error_to_string why)
;;

let test_source_notifies_only_its_workspace () =
  with_writer_pair @@ fun ~keeper_id ~left ~right:_ ~active ~stopped ~save ->
  let snapshot = must_save (save left 600) in
  let bytes =
    Masc.Keeper_memory_os_render.facts_payload_bytes ~ordinary_facts:[]
      ~source_lines:(Source.budget_lines (Some snapshot))
  in
  check (list string) "no reservation in the other workspace" [] (List.map fst (Writers.statuses stopped));
  (* The queued operator act is a barrier after the source wake. *)
  let _ = Writers.resume active keeper_id in
  match List.assoc_opt keeper_id (Writers.held active) with
  | Some (Held { pending_molt = { growth = Some { current_bytes; threshold_bytes }; _ }; _ }) ->
    check (pair int int) "only the source writer holds this work" (bytes, 500)
      (current_bytes, threshold_bytes)
  | _ -> fail "source growth was not latched"
;;

(* The source read of ordinary memory precedes its rename. Force an
   ordinary commit in that gap. Neither proposal exceeds 500 bytes on
   its own. The last visible pair must still wake the registered writer. *)
let test_overlapping_publications ~cancel () =
  with_writer_pair @@ fun ~keeper_id ~left ~right:_ ~active ~stopped:_ ~save ->
  let ordinary = String.make 180 'o' in
  let load keepers_dir =
    match Current.read_for_keepers_dir ~keepers_dir ~keeper_id with
    | Ok (Some snapshot) -> snapshot.facts
    | Ok None -> []
    | Error detail -> fail detail
  in
  let captured = ref false in
  let ordinary_facts ~keepers_dir =
    Eio.Fiber.check ();
    let prior = load keepers_dir in
    if not !captured then (
      captured := true;
      check int "neither snapshot was present" 0 (List.length prior);
      check string "ordinary commit precedes source publication"
        "written" (write left keeper_id ordinary));
    Ok prior
  in
  let dir = (Host.binding ~base_path:left.base_path).keepers_dir in
  let source =
    if not cancel then must_save (save ~ordinary_facts left 180)
    else (
      let module Events = Masc.Keeper_memory_commit_notifications in
      check_raises "the original cancellation reaches the caller" (Eio.Cancel.Cancelled Exit)
        (fun () ->
           Eio.Cancel.sub @@ fun cc ->
           let stop = Events.subscribe (fun event ->
             if event.store = Source_bound && String.equal event.keeper_id keeper_id then (
               Eio.Cancel.cancel cc Exit;
               Eio.Fiber.check ()))
           in
           Fun.protect ~finally:stop (fun () -> ignore (save ~ordinary_facts left 180)));
      match Source.read_for_keepers_dir ~keepers_dir:dir ~keeper_id with
      | Ok (Some snapshot) ->
        check int "exactly one source publication" 1 snapshot.revision;
        snapshot
      | Ok None -> fail "the interrupted notification lost the source"
      | Error detail -> fail detail)
  in
  let bytes = Masc.Keeper_memory_os_render.facts_payload_bytes
      ~ordinary_facts:(load dir) ~source_lines:(Source.budget_lines (Some source)) in
  check bool "visible pair exceeds the threshold" true (bytes > 500);
  let _ = Writers.resume active keeper_id in
  let held = match List.assoc_opt keeper_id (Writers.held active) with
    | Some (Held state) -> state.pending_molt.growth
    | Some Held_booting | Some Held_retired | None -> fail "expected a live writer"
  in
  check (option (pair int int)) "crossing retained even when both first samples fit"
    (Some (bytes, 500))
    (Option.map (fun (g : Masc.Pending_molt_lattice.growth) -> g.current_bytes, g.threshold_bytes) held)
;;

(* A blocking FIFO open would also prevent the original cancellation from
   escaping the cleanup. Run this case under the child process watchdog. *)
module Fresh = Masc_test_deps.Fresh_process

let compact_turn ?measure_message_bytes ~keepers_dir ~keeper_id ~on_epoch_committed turn =
  let open Agent_core.Types in
  let message role metadata text =
    { origin = Conversation; role; content = [ Text text ]; name = None; tool_call_id = None; metadata }
  in
  let metadata =
    (Masc.Keeper_turn_ref_metadata.canonical_key, `String turn)
    :: Masc.Keeper_input_speaker.(metadata (Person Owner))
  in
  let messages = [ message User metadata "question"; message Assistant [] "reply" ] in
  Masc.Keeper_compaction.compact_evicted_messages ~keepers_dir ~keeper_id ~messages ~frame:Message_history
    ~trigger:(Explicit_hard_limit { capacity_bytes = 64_000; observed_bytes = 70_000 })
    ~eviction:{ prefix = 2; later = [] }
    ?measure_message_bytes ~on_epoch_committed ()
;;

let compaction_observers () =
  with_writer_pair @@ fun ~keeper_id ~left ~right:_ ~active ~stopped ~save:_ ->
  let module C = Masc.Keeper_compaction in
  let keepers_dir = (Host.binding ~base_path:left.base_path).keepers_dir in
  let local = ref [] in
  let local_error = ref None in
  let compact turn =
    compact_turn ~keepers_dir ~keeper_id
      ~on_epoch_committed:(fun anchor ->
         Eio.Fiber.check ();
         local := anchor.epoch_id :: !local;
         Option.iter raise !local_error)
      turn
  in
  check_raises "the first observer cancels the committing fiber" (Eio.Cancel.Cancelled Exit)
    (fun () -> Eio.Cancel.sub @@ fun cc ->
       C.set_on_canonical_epoch_committed (Some (fun ~keepers_dir:_ ~keeper_id:_ _ ->
         Eio.Cancel.cancel cc Exit;
         Eio.Fiber.check ()));
       ignore (compact "notice#1"));
  let count () =
    match C.inspect_stats ~keepers_dir ~keeper_id with
    | Ok stats -> stats.epoch_count
    | Error err -> fail (C.store_error_to_string err)
  in
  check int "the SQLite epoch was committed" 1 (count ());
  check (list int) "the per-call observer received the epoch" [ 1 ] !local;
  ignore (Writers.resume active keeper_id : Machine.act_answer);
  (match List.assoc_opt keeper_id (Writers.held active) with
   | Some (Held state) ->
     check (option int) "the registered workspace received the epoch" (Some 1)
       state.pending_molt.compaction_epoch
   | _ -> fail "no structural notice");
  check bool "no delivery to the other workspace" true (List.is_empty (Writers.statuses stopped));
  let wrapped = Eio.Exn.Multiple
      [ (Eio.Cancel.Cancelled Exit, Printexc.get_callstack 2); (Exit, Printexc.get_callstack 2) ] in
  C.set_on_canonical_epoch_committed (Some (fun ~keepers_dir:_ ~keeper_id:_ _ -> raise wrapped));
  C.set_on_epoch_committed (Some (fun ~keepers_dir:_ ~keeper_id:_ _ -> raise Sys.Break));
  (match compact "notice#2" with
   | exception Eio.Exn.Multiple [ (first, _); (Sys.Break, _) ] when first == wrapped -> ()
   | _ -> fail "the two reserved errors must propagate in observer order");
  check int "two real commits" 2 (count ());
  check (list int) "both commits notified once" [ 2; 1 ] !local;
  C.set_on_canonical_epoch_committed (Some (fun ~keepers_dir:_ ~keeper_id:_ _ -> failwith "offline"));
  C.set_on_epoch_committed None;
  (match compact "notice#3" with
   | Ok (Some anchor) -> check int "an ordinary failure leaves the result intact" 3 anchor.epoch_id
   | _ -> fail "expected the third epoch");
  (match compact "notice#3" with
   | Ok None -> ()
   | _ -> fail "a duplicate did not stay a no-op");
  check (list int) "no notification for a no-op" [ 3; 2; 1 ] !local;
  C.set_on_canonical_epoch_committed None;
  local_error := Some Exit;
  check_raises "a local observer still propagates its own failure" Exit
    (fun () -> ignore (compact "notice#4"));
  check int "the local error cannot roll back the epoch" 4 (count ());
  check (list int) "one attempt per committed epoch" [ 4; 3; 2; 1 ] !local
;;

let cancelled_pool_commit () =
  with_writer_pair ~pool:true @@ fun ~keeper_id ~left ~right:_ ~active ~stopped:_ ~save:_ ->
  let module C = Masc.Keeper_compaction in
  let keepers_dir = (Host.binding ~base_path:left.base_path).keepers_dir in
  let caller = Domain.self () in
  let seen = ref [] in
  let record label (anchor : C.compaction_anchor) =
    Eio.Fiber.check ();
    check bool "delivery stays on the submitting domain" true (Domain.self () = caller);
    seen := (label, anchor.epoch_id) :: !seen
  in
  C.set_on_canonical_epoch_committed (Some (fun ~keepers_dir:_ ~keeper_id:_ -> record "watermark"));
  let attempt ?measure_message_bytes () =
    compact_turn ?measure_message_bytes ~keepers_dir ~keeper_id
      ~on_epoch_committed:(record "local") "pooled#1"
  in
  check_raises "an exception in the worker rolls back" Exit
    (fun () -> ignore (attempt ~measure_message_bytes:(fun _ -> raise Exit) ()));
  check (list (pair string int)) "rollback did not announce" [] !seen;
  let entered, signal_entry = Eio.Promise.create () in
  let release, allow_commit = Eio.Promise.create () in
  let context, signal_context = Eio.Promise.create () in
  let first = Atomic.make true in
  let measure_message_bytes _ =
    if Atomic.exchange first false then (
      Eio.Promise.resolve signal_entry (Domain.self ());
      Eio.Cancel.protect (fun () -> Eio.Promise.await release));
    1
  in
  Eio.Fiber.both
    (fun () ->
       check_raises "caller still observes cancellation" (Eio.Cancel.Cancelled Exit)
         (fun () -> Eio.Cancel.sub @@ fun cc ->
            Eio.Promise.resolve signal_context cc;
            ignore (attempt ~measure_message_bytes ())))
    (fun () ->
       Fun.protect ~finally:(fun () -> Eio.Promise.resolve allow_commit ()) @@ fun () ->
       let worker = Eio.Promise.await entered in
       check bool "real worker domain" true (worker <> caller);
       Eio.Cancel.cancel (Eio.Promise.await context) Exit;
       Eio.Fiber.yield ());
  (match C.inspect_stats ~keepers_dir ~keeper_id with
   | Ok stats -> check int "worker committed before cancellation escaped" 1 stats.epoch_count
   | Error err -> fail (C.store_error_to_string err));
  let expected = [ "watermark", 1; "local", 1 ] in
  check (list (pair string int)) "notify after joining" expected (List.rev !seen);
  ignore (Writers.resume active keeper_id : Machine.act_answer);
  (match List.assoc_opt keeper_id (Writers.held active) with
   | Some (Held state) ->
     check (option int) "worker commit reaches the workspace" (Some 1)
       state.pending_molt.compaction_epoch
   | _ -> fail "pooled commit lost its structural notice");
  (match attempt () with
   | Ok None -> ()
   | _ -> fail "retry after cancellation was not a no-op");
  check (list (pair string int)) "one dispatch per commit" expected (List.rev !seen)
;;

let isolated_cases =
  let recheck () =
    with_writer_pair @@ fun ~keeper_id ~left ~right:_ ~active ~stopped:_ ~save ->
    let module Events = Masc.Keeper_memory_commit_notifications in
    let dir = (Host.binding ~base_path:left.base_path).keepers_dir in
    let path = Current.path_for_keepers_dir ~keepers_dir:dir ~keeper_id in
    let stop = Events.subscribe (fun event ->
      if event.store = Source_bound && String.equal event.keeper_id keeper_id then
        Unix.mkfifo path 0o600)
    in
    Fun.protect ~finally:stop @@ fun () ->
    let failed = ref false in
    let ordinary_facts ~keepers_dir =
      let result = Current.read_for_keepers_dir ~keepers_dir ~keeper_id in
      failed := Result.is_error result;
      Result.map (function None -> [] | Some (row : Current.t) -> row.facts) result
    in
    let saved = must_save (save ~ordinary_facts left 180) in
    check int "save succeeded" 1 saved.revision;
    check bool "new pipe refused by post-save read" true !failed;
    check bool "no fictitious growth" true (List.is_empty (Writers.statuses active));
    match Current.read_classified ~keepers_dir:dir ~keeper_id with
    | Io_unreadable _ -> ()
    | No_snapshot | Undecodable _ | Readable _ -> fail "expected an I/O error"
  in
  let source_lock () =
    with_writer_pair @@ fun ~keeper_id ~left ~right:_ ~active ~stopped:_ ~save ->
    let module Events = Masc.Keeper_memory_commit_notifications in
    let dir = (Host.binding ~base_path:left.base_path).keepers_dir in
    let path = Source.path_for_keepers_dir ~keepers_dir:dir ~keeper_id in
    let lock = File_lock_eio.lock_file_path path in
    Fs_compat.mkdir_p dir;
    Unix.mkfifo lock 0o600;
    let seen = ref [] in
    let stop = Events.subscribe (fun event ->
      if event.store = Source_bound && String.equal event.keeper_id keeper_id then
        seen := event.revision :: !seen)
    in
    Fun.protect ~finally:stop @@ fun () ->
    (match save left 600 with
     | Error (Source.Store_write_failed _) -> ()
     | _ -> fail "expected a typed acquisition failure");
    let attempts = ref 0 in
    let release = Source.install_commit_observer (fun ~keepers_dir:_ ~keeper_id:_ ->
      incr attempts;
      raise (Eio.Cancel.Cancelled Exit)) in
    Fun.protect ~finally:release (fun () ->
      match save left 600 with
      | exception Eio.Exn.Multiple
          [ (Unix.Unix_error (Unix.ENXIO, _, _), _); (Eio.Cancel.Cancelled Exit, _) ] -> ()
      | _ -> fail "both acquisition and notification failures must propagate");
    check int "one final observer" 1 !attempts;
    check bool "no source was published" false (Sys.file_exists path);
    check (list int) "no source notification" [] !seen;
    check bool "no growth notification" true (List.is_empty (Writers.statuses active));
    Unix.unlink lock;
    let failure = Unix.Unix_error (Unix.EIO, "provider", "ordinary snapshot") in
    check_raises "a body exception is independent of acquisition" failure
      (fun () -> ignore (save ~ordinary_facts:(fun ~keepers_dir:_ -> raise failure) left 600));
    let saved = must_save (save left 600) in
    check int "first publication" 1 saved.revision;
    check (list int) "only the installed snapshot notified" [ 1 ] !seen
  in
  { Fresh.all = [ `Recheck; `Lock; `Epoch; `Pool ]
  ; name = (function `Recheck -> "source-recheck-fifo" | `Lock -> "source-lock-fifo"
                     | `Epoch -> "compaction-observers" | `Pool -> "cancelled-pool-commit")
  ; run = (function `Recheck -> recheck () | `Lock -> source_lock ()
                    | `Epoch -> compaction_observers () | `Pool -> cancelled_pool_commit ())
  }
;;

let test_after_save_recheck () =
  let exercise second =
    with_writer_pair @@ fun ~keeper_id ~left ~right:_ ~active ~stopped:_ ~save ->
    let samples = ref 0 in
    let read ~keepers_dir =
      incr samples;
      if !samples = 1 then Ok []
      else File_lock_eio.with_lock (Source.path_for_keepers_dir ~keepers_dir ~keeper_id) second
    in
    let saved = must_save (save ~ordinary_facts:read left 90) in
    check int "read again outside the lock" 2 !samples;
    check int "the installed write stays successful" 1 saved.revision;
    check bool "no invented crossing" true (List.is_empty (Writers.statuses active));
    samples := 0;
    ignore (must_save (save ~ordinary_facts:read left 30));
    check int "shrinking source does not recheck" 1 !samples;
    samples := 0;
    ignore (must_save (save ~ordinary_facts:read left 700));
    check int "already above the soft limit never requests twice" 1 !samples
  in
  exercise (fun () -> Error "read unavailable");
  exercise (fun () -> failwith "read failed")
;;

let test_source_wake_survives_callback_failure () =
  let exercise interrupt_notification =
    with_writer_pair @@ fun ~keeper_id ~left ~right:_ ~active ~stopped ~save ->
    let module Events = Masc.Keeper_memory_commit_notifications in
    let cancelled = Eio.Cancel.Cancelled Exit in
    let observed = ref 0 in
    let unsubscribe =
      Events.subscribe (fun event ->
        if event.store = Source_bound && String.equal event.keeper_id keeper_id then (
          incr observed;
          if interrupt_notification then raise cancelled))
    in
    let release =
      Source.install_commit_observer (fun ~keepers_dir:_ ~keeper_id:_ ->
        if not interrupt_notification then raise Exit)
    in
    Fun.protect ~finally:(fun () -> release (); unsubscribe ()) @@ fun () ->
    check_raises "callback exception is preserved" (if interrupt_notification then cancelled else Exit)
      (fun () -> ignore (save left 600));
    check int "one committed notification" 1 !observed;
    check (list string) "a committed source still wakes its writer"
      [ keeper_id ] (List.map fst (Writers.statuses active));
    check bool "no other mailbox" true (List.is_empty (Writers.statuses stopped));
    let _ = Writers.resume active keeper_id in
    match List.assoc_opt keeper_id (Writers.held active) with
    | Some (Held { pending_molt = { growth = Some _; _ }; _ }) -> ()
    | _ -> fail "a saved signal was dropped on unwind"
  in
  exercise false;
  exercise true
;;

(* Both failures retain their original causes when dispatch or a source
   read is cancelled. A failed observer never prevents the source wake. *)
let test_source_mixed_failures () =
  let module Events = Masc.Keeper_memory_commit_notifications in
  let rec causes = function
    | Eio.Exn.Multiple failures -> List.concat_map (fun (exn, _) -> causes exn) failures
    | exn -> [ exn ]
  in
  let exercise saved =
    with_writer_pair @@ fun ~keeper_id ~left ~right:_ ~active ~stopped:_ ~save ->
    let only_source f (event : Events.event) =
      if event.store = Source_bound && String.equal event.keeper_id keeper_id then f ()
    in
    let announced = ref 0 and attempts = ref 0 in
    let cancelled = Eio.Cancel.Cancelled Not_found in
    let wrapped = Fun.Finally_raised cancelled in
    let stop = Events.subscribe (only_source (fun () -> incr announced)) in
    let first = Events.subscribe (only_source (fun () -> raise cancelled)) in
    let second = Events.subscribe (only_source (fun () -> raise wrapped)) in
    let release =
      Source.install_commit_observer (fun ~keepers_dir:_ ~keeper_id:_ ->
        incr attempts;
        raise (if saved then Exit else cancelled))
    in
    Fun.protect ~finally:(fun () -> release (); second (); first (); stop ()) @@ fun () ->
    let ordinary_facts ~keepers_dir:_ = if saved then Ok [] else raise Exit in
    let failures =
      match save ~ordinary_facts left 600 with
      | _ -> fail "mixed failure did not reach the caller"
      | exception exn ->
        check bool "nested cancellation is visible" true
          (Llm_provider.Reserved_exn.contains_cancellation exn);
        causes exn
    in
    check int "all failures once" (if saved then 3 else 2) (List.length failures);
    check bool "primary and cleanup failure preserved" true
      (List.memq Exit failures && List.memq cancelled failures && (not saved || List.memq wrapped failures));
    check int "all subscribers see a saved row" (if saved then 1 else 0) !announced;
    check int "attempt observer runs once" 1 !attempts;
    check (list string) "growth follows a successful save only"
      (if saved then [ keeper_id ] else []) (List.map fst (Writers.statuses active))
  in
  exercise false;
  exercise true
;;

let check_pinned_tools ~config ~(meta : Masc.Keeper_meta_contract.keeper_meta) ~source_path ~a ~b =
  let module Runtime = Masc.Keeper_tool_memory_runtime in
  let module Health = Masc.Keeper_memory_writer_health in
  let open Yojson.Safe.Util in
  let keeper_id = meta.name in
  let write fields =
    let result = Runtime.keeper_memory_write_with_outcome ~config ~meta ~args:(`Assoc fields) in
    Yojson.Safe.from_string result.raw_output
  in
  let check_history expected output =
    let history = member "memory_id_history" output in
    check (pair int int) "history belongs to the writer" expected
      (member "inserted" history |> to_int, member "retracted" history |> to_int)
  in
  let result = write [ "content", `String "activity belongs in the first journal" ] in
  check_history (1, 0) result;
  let search query =
    Runtime.keeper_memory_search_json ~config ~meta
      ~ctx_work:(Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
      ~args:(`Assoc [ "query", `String query ])
    |> Yojson.Safe.from_string |> member "matches" |> to_list
  in
  check int "search reads the writer journal" 1 (List.length (search "first journal"));
  let memory_id = member "memory_id" result |> to_string in
  let args = `Assoc [ "memory_id", `String memory_id; "reason", `String "retired" ] in
  let retracted = Runtime.keeper_memory_retract_with_outcome ~config ~meta ~args in
  check_history (1, 1) (Yojson.Safe.from_string retracted.raw_output);
  let source = write [ "content", `String "verified text"; "source_path", `String source_path ] in
  check int "source follows the same table" 2 (member "revision" source |> to_int);
  let exists keepers_dir = Sys.file_exists (Source.path_for_keepers_dir ~keepers_dir ~keeper_id) in
  check bool "new target untouched" false (exists b);
  check int "source lookup reads the pinned file" 1 (List.length (search "verified text"));
  let path = Current.path_for_keepers_dir ~keepers_dir:a ~keeper_id in
  let external_bytes = Fs_compat.load_file path ^ " " in
  Fs_compat.save_file path external_bytes;
  ignore (write [ "content", `String "stop on diverged snapshot" ]);
  match Health.section ~config ~visible:(fun _ -> true) with
  | Section_running { keepers = [ _, { state = State_stopped _;
      snapshot_file = Some (Snapshot_present { sha; bytes }); _ } ]; _ } ->
    let digest = Agent_core.Checkpoint_objects.digest_of_bytes external_bytes in
    check string "adoption digest from the stopped writer" (digest :> string) sha;
    check int "exact stopped snapshot" (String.length external_bytes) bytes
  | _ -> fail "the operator needs the snapshot of the stopped writer"
;;

type change = New | Same | Link_only

let test_retargeted_directory () =
  let exercise replace =
    with_workspace @@ fun config ->
    Eio.Switch.run @@ fun sw ->
    let keeper_id = "relocated" in
    let base_path = config.Masc.Workspace.base_path in
    let link = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
    let a = Filename.concat base_path "a" in
    let b = Filename.concat base_path "b" in
    List.iter Fs_compat.mkdir_p [ a; b; Filename.dirname link ];
    if Sys.file_exists link then fail "test needs a fresh Keeper directory";
    Unix.symlink a link;
    let start () =
      Host.start ~sw ~ask:Masc_test_deps.never_asks ~ask_room:Masc_test_deps.never_makes_room
        ~start_turn_log:(fun _ -> Ok ()) ~config
    in
    register config keeper_id;
    start_turn_log config keeper_id;
    let original = start () in
    let meta =
      match Masc_test_deps.meta_of_json_fixture
        (`Assoc [ "name", `String keeper_id; "trace_id", `String "trace-pin" ])
      with
      | Ok meta -> meta
      | Error detail -> fail detail
    in
    let sandbox = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
    Fs_compat.mkdir_p sandbox;
    let source_path = "source.txt" in
    Fs_compat.save_file (Filename.concat sandbox source_path) "data";
    let module Events = Masc.Keeper_memory_commit_notifications in
    let changed = ref false in
    let unsubscribe =
      Events.subscribe (fun event ->
        if event.store = Source_bound && String.equal event.keeper_id keeper_id then (
          Unix.unlink link;
          Unix.symlink (match replace with Same -> a | New | Link_only -> b) link;
          (match replace with Link_only -> () | Same | New -> ignore (start ()));
          changed := true))
    in
    Fun.protect ~finally:unsubscribe @@ fun () ->
    let _ =
      Masc_test_deps.with_file_owned_values
        [ Env_config.KeeperMemoryOs.facts_max_bytes_env_key, "500" ] @@ fun () ->
      let ordinary_facts ~keepers_dir =
        check string "source and ordinary share A" a keepers_dir;
        Ok []
      in
      must_save (Source.upsert_file_fact ~ordinary_facts ~config ~meta
        ~keepers_dir:link ~now:100.0 ~claim:(String.make 600 'v') ~source_path ())
    in
    check bool "link changed before dispatch" true !changed;
    let current = table config in
    match replace with
    | New ->
      check bool "a new address cannot receive the old wake" true
        (List.is_empty (Writers.statuses current) && List.is_empty (Writers.statuses original))
    | Same | Link_only ->
      check (list string) "the current table for A owns the request"
        [ keeper_id ] (List.map fst (Writers.statuses current));
      check bool "table identity follows replacement" (replace = Link_only) (original == current);
      let _ = Writers.resume current keeper_id in
      let has_log keepers_dir = Sys.file_exists (Log_store.path_for_keepers_dir ~keepers_dir ~keeper_id) in
      check bool "writer opened the recorded target" true (has_log a);
      check bool "no other journal was created" false (has_log b);
      if replace = Link_only then check_pinned_tools ~config ~meta ~source_path ~a ~b
  in
  List.iter exercise [ New; Same; Link_only ]
;;

let test_replacement_during_verification () =
  let module Runtime = Masc.Keeper_tool_memory_runtime in
  let module Events = Masc.Keeper_memory_commit_notifications in
  let open Yojson.Safe.Util in
  let exercise scope =
    with_workspace @@ fun config ->
    Eio.Switch.run @@ fun sw ->
    let keeper_id = "revalidating" in
    let meta =
      match Masc_test_deps.meta_of_json_fixture
        (`Assoc [ "name", `String keeper_id; "trace_id", `String "trace-changed" ]) with
      | Ok meta -> meta
      | Error detail -> fail detail
    in
    let ctx_work = Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"" in
    let sandbox = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
    Fs_compat.mkdir_p sandbox;
    let source_paths = [ "a/choice.txt"; "b/choice.txt" ] in
    List.iter (fun source_path ->
      let path = Filename.concat sandbox source_path in
      Fs_compat.mkdir_p (Filename.dirname path);
      Fs_compat.save_file path "before";
      let args = `Assoc [ "source_path", `String source_path; "content", `String "matching" ] in
      let result = Runtime.keeper_memory_write_with_outcome ~config ~meta ~args in
      ignore (Yojson.Safe.from_string result.raw_output |> member "revision" |> to_int))
      source_paths;
    let cursor =
      match scope with
      | Some (source, true) ->
        let args = `Assoc [ "query", `String "choice.txt"; "source", `String source; "limit", `Int 1 ] in
        let page1 = Runtime.keeper_memory_search_with_outcome ~config ~meta ~ctx_work ~args () in
        Some (Yojson.Safe.from_string page1.raw_output |> member "next_cursor" |> to_string)
      | Some (_, false) | None -> None
    in
    List.iter (fun source_path ->
      Fs_compat.save_file (Filename.concat sandbox source_path) "after")
      source_paths;
    let replace event =
      if event.Events.store = Source_bound && String.equal event.keeper_id keeper_id then
        ignore (Host.start ~sw ~config ~ask:Masc_test_deps.never_asks
          ~ask_room:Masc_test_deps.never_makes_room ~start_turn_log:(fun _ -> Ok ()))
    in
    Fun.protect ~finally:(Events.subscribe replace) @@ fun () ->
    match scope with
    | None ->
      let execution =
        Masc.Keeper_tool_in_process_runtime.handle_context_status_with_outcome
          ~config ~meta ~ctx_work ~args:(`Assoc [])
      in
      let output = Yojson.Safe.from_string execution.raw_output in
      check string "store changed after status verification" "memory_store_changed"
        (member "error_kind" output |> to_string);
      check (option string) "status dependency unavailable class"
        (Some (Tool_result.tool_failure_class_to_string Tool_result.Dependency_unavailable))
        (match execution.disposition with
         | Tool_result.Failed class_ -> Some (Tool_result.tool_failure_class_to_string class_)
         | Tool_result.Completed () | Tool_result.Deferred () -> None);
      check bool "status removal committed" true
        (execution.failure_effect_disposition = Tool_result.Proven_post_effect);
      check bool "no status counts from a superseded store" true
        (member "memory_facts_total" output = `Null
         && member "source_memory_facts_total" output = `Null
         && member "source_memory_invalidations_total" output = `Null);
      let receipt = member "source_verification" output in
      check string "status verification marked incomplete" "incomplete"
        (member "status" receipt |> to_string);
      check int "status records two committed removals" 2
        (member "invalidated_sources_total" receipt |> to_int);
      check int "status carries both removals inline" 2
        (member "invalidated_sources" receipt |> to_list |> List.length)
    | Some (source, _) ->
      let cursor_field = match cursor with None -> [] | Some c -> [ "cursor", `String c ] in
      let args =
        `Assoc ([ "query", `String "choice.txt"; "source", `String source; "limit", `Int 1 ] @ cursor_field)
      in
      let execution = Runtime.keeper_memory_search_with_outcome ~config ~meta ~ctx_work ~args () in
      let output = Yojson.Safe.from_string execution.raw_output in
      check string "store changed after verification" "memory_store_changed" (member "error_kind" output |> to_string);
      check (option string) "dependency unavailable class"
        (Some (Tool_result.tool_failure_class_to_string Tool_result.Dependency_unavailable))
        (match execution.disposition with
         | Tool_result.Failed class_ -> Some (Tool_result.tool_failure_class_to_string class_)
         | Tool_result.Completed () | Tool_result.Deferred () -> None);
      check bool "the removal committed" true (execution.failure_effect_disposition = Tool_result.Proven_post_effect);
      check bool "no search verdict" true (member "matches" output = `Null && member "no_match" output = `Null);
      let receipt = member "source_verification" output in
      check string "verification marked incomplete" "incomplete" (member "status" receipt |> to_string);
      check int "two removals" 2 (member "invalidated_sources_total" receipt |> to_int);
      check int "one inline" 1 (member "invalidated_sources" receipt |> to_list |> List.length);
      let ref_json = member "invalidated_sources_artifact" receipt in
      match Tool_output.normalized_artifact_ref_of_json ref_json with
      | Tool_output.Decoded_normalized_artifact_ref reference ->
        check (list string) "same removal receipt retained" [reference.sha256]
          (List.map (fun (r : Tool_output.artifact_ref) -> r.sha256) execution.retained_artifacts)
      | _ -> fail "missing removal receipt"
  in
  List.iter exercise [ Some ("current", false); Some ("current", true); Some ("all", false); None ]
;;

(* Jobs of the function [name] that a worker took. Work done in place is not
   counted. *)
let jobs_on_the_pool name =
  let open Yojson.Safe.Util in
  let lanes = Pool_wait.to_json () in
  [ "read"; "background" ]
  |> List.concat_map (fun lane -> lanes |> member lane |> member "by_name" |> to_list)
  |> List.filter (fun job -> String.ends_with ~suffix:name (job |> member "name" |> to_string))
  |> List.fold_left (fun total job -> total + (job |> member "count" |> to_int)) 0
;;

let test_a_search_is_matched_on_the_pool () =
  let module Runtime = Masc.Keeper_tool_memory_runtime in
  let open Yojson.Safe.Util in
  with_writer_pair ~pool:true
  @@ fun ~keeper_id ~left:config ~right:_ ~active:_ ~stopped:_ ~save:_ ->
  let meta =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc [ "name", `String keeper_id; "trace_id", `String "trace-search" ])
    with
    | Ok meta -> meta
    | Error detail -> fail detail
  in
  let claim = "a worker reads this claim" in
  let (_ : Masc.Keeper_tool_execution.t) =
    Runtime.keeper_memory_write_with_outcome ~config ~meta
      ~args:(`Assoc [ "content", `String claim ])
  in
  let search source =
    Runtime.keeper_memory_search_json ~config ~meta
      ~ctx_work:
        (Masc.Keeper_context_runtime.append
           (Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"")
           (Agent_core.Types.make_message ~role:Agent_core.Types.User
              [ Agent_core.Types.Text claim ]))
      ~args:(`Assoc [ "query", `String "this claim"; "source", `String source ])
    |> Yojson.Safe.from_string
    |> member "matches"
    |> to_list
    |> List.length
  in
  let taken name f =
    let before = jobs_on_the_pool name in
    check int "matches" 1 (f ());
    jobs_on_the_pool name - before
  in
  check int "the claims" 1
    (taken "Keeper_memory_search_match.select" (fun () -> search "current"));
  check int "the revision of the page" 1
    (taken "keeper_memory_search_with_outcome.current_stores" (fun () -> search "current"));
  check int "the messages" 1 (taken "search_history" (fun () -> search "history"))
;;

let test_backstop_is_local () =
  with_writer_pair @@ fun ~keeper_id ~left ~right ~active:_ ~stopped ~save ->
  check string "other writer cannot open" "store stopped" (write right keeper_id "unavailable");
  check bool "stopped" true (Writers.is_stopped stopped keeper_id);
  let _ = must_save (save left 2100) in
  (match save right 2100 with
   | Error (Store_write_failed _) -> ()
   | _ -> fail "a different workspace cannot stand in for the stopped receiver");
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:right.base_path in
  match Source.read_for_keepers_dir ~keepers_dir ~keeper_id with
  | Ok None -> ()
  | _ -> fail "a refused source write reached the store"
;;

let test_source_location_required () =
  let module Render = Masc.Keeper_memory_os_render in
  with_writer_pair @@ fun ~keeper_id ~left ~right ~active ~stopped ~save:_ ->
  let directory (config : Masc.Workspace.config) =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  let check_unavailable location name =
    match Render.evaluate_facts_budget ~origin:(Source_proposal location) ~keeper_id:name
            ~previous_bytes:0 ~ordinary_facts:[] ~source_lines:[ String.make 2001 'x' ] with
    | Backstop_exceeded { reason = Receiver_uninstalled; _ } -> ()
    | _ -> fail "a table for a different address granted a live allowance"
  in
  check_unavailable { base_path = left.base_path; keepers_dir = directory right } keeper_id;
  check_unavailable { base_path = left.base_path; keepers_dir = directory left } "not-registered";
  check_unavailable { base_path = Filename.concat left.base_path "other"; keepers_dir = directory left }
    keeper_id;
  check bool "admission never creates a writer" true
    (List.is_empty (Writers.statuses active) && List.is_empty (Writers.statuses stopped))
;;

let test_recall_and_secondary_reads_follow_writer_binding () =
  let module Recall = Masc.Keeper_memory_os_recall in
  let module Digest_mod = Masc.Keeper_memory_digest in
  let module Formation = Masc.Keeper_memory_formation in
  let module Connector_recall = Masc.Keeper_connector_memory_recall in
  let module Attention = Masc.Keeper_external_attention in
  let module Context = Masc.Workspace_memory_context in
  let module Resource = Masc.Mcp_server_eio_resource in
  let module Acc = Masc.Keeper_run_tools_hook_accumulator in
  let open Yojson.Safe.Util in
  Masc_test_deps.with_file_owned_values
    [ Env_config.KeeperMemoryOs.recall_env_key, "true" ]
  @@ fun () ->
  with_workspace @@ fun config ->
  ignore (Masc.Workspace.init config ~agent_name:None);
  Eio.Switch.run @@ fun sw ->
  let keeper_id = "bound-recall" in
  let base_path = config.Masc.Workspace.base_path in
  let link = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let a = Filename.concat base_path "a" in
  let b = Filename.concat base_path "b" in
  List.iter Fs_compat.mkdir_p [ a; b; Filename.dirname link ];
  if Sys.file_exists link then fail "test needs a fresh Keeper directory";
  register config keeper_id;
  persist config keeper_id;
  start_turn_log config keeper_id;
  let meta =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc [ "name", `String keeper_id; "trace_id", `String "trace-bound-recall" ])
    with
    | Ok meta -> meta
    | Error detail -> fail detail
  in
  let sandbox = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p sandbox;
  let account = Option.get (Masc.Connector_account_ref.discord_user "200") in
  let surface : Attention.surface_ref =
    Discord
      { guild_id = Some "100"
      ; channel_id = "300"
      ; channel_name = None
      ; parent_channel_id = None
      ; thread_id = None
      }
  in
  let item : Attention.item =
    { event_id = "400"
    ; dedupe_key = "400"
    ; keeper_name = keeper_id
    ; conversation = { conversation_id = "300"; surface }
    ; external_message = Some { surface; message_id = "400"; reply_to_message_id = None }
    ; source_label = "discord"
    ; actor =
        { actor_id = Some "200"
        ; display_name = Some "tester"
        ; authority = External
        ; account = Some (Account_of_original_message account)
        }
    ; urgency = Mention
    ; content_preview = "discord preference"
    ; content_ref = None
    ; received_at = 100.0
    ; metadata = []
    ; attachments = None
    }
  in
  let start ~sw () =
    Host.start ~sw ~ask:Masc_test_deps.never_asks ~ask_room:Masc_test_deps.never_makes_room
      ~start_turn_log:(fun _ -> Ok ()) ~config
  in
  let seed_store ~dir ~ordinary_claim ~personal_claim ~source_path ~now =
    Masc_test_deps.declare_fixture_keeper
      ~sandbox_image:"base"
      ~base_path
      ~sandbox_profile:(Some Masc.Keeper_types_profile.Docker)
      keeper_id;
    check string "ordinary fact written" "written" (write config keeper_id ordinary_claim);
    let personal_write =
      match Direct.remember_personal ~claim:personal_claim ~category:Types.Constraint item with
      | Some w -> w
      | None -> fail "personal write fixture refused"
    in
    check string "personal fact written" "written"
      (answer_text (Writers.write (table config) keeper_id ~by:Effects.Keeper ~trace:"turn-2" personal_write));
    let host_source = Filename.concat sandbox source_path in
    Fs_compat.save_file host_source "before";
    let _ =
      must_save
        (Source.upsert_file_fact
           ~ordinary_facts:(fun ~keepers_dir:_ -> Ok [])
           ~config ~meta ~keepers_dir:dir ~now ~claim:("claim for " ^ source_path) ~source_path ())
    in
    Fs_compat.save_file host_source "after";
    match Source.revalidate ~config ~meta ~keepers_dir:dir ~now:(now +. 10.0) () with
    | Ok projection ->
      check int "seeded one pending source invalidation" 1 (List.length projection.invalidations)
    | Error detail -> fail detail
  in
  (* Populate B first inside a closed switch, then pin the live writer to A. *)
  Unix.symlink b link;
  Eio.Switch.run (fun b_sw ->
    ignore (start ~sw:b_sw ());
    seed_store ~dir:b ~ordinary_claim:"beta wrong store fact"
      ~personal_claim:"beta discord preference" ~source_path:"beta.txt" ~now:100.0);
  Unix.unlink link;
  Unix.symlink a link;
  ignore (start ~sw ());
  seed_store ~dir:a ~ordinary_claim:"alpha pinned fact"
    ~personal_claim:"alpha discord preference" ~source_path:"alpha.txt" ~now:150.0;
  (* Link_only shift: symlink now targets B while the running writer stays pinned to A. *)
  Unix.unlink link;
  Unix.symlink b link;
  (* 1. Automatic recall reads from A, caches digest in A, and matches dashboard internals + formation. *)
  let captured_dir, rendered =
    match
      Recall.render_if_enabled_for_workspace_with_delivered
        ~memory_search_available:true
        ~artifact_reader_available:false
        ~config
        ~meta
        ~keeper_id
        ~now:200.0
        ()
    with
    | Some pair -> pair
    | None -> fail "expected automatic recall result"
  in
  check string "auto-recall captures pinned writer directory A" a captured_dir;
  check bool "auto-recall includes A fact" true
    (String_util.string_contains_substring ~needle:"alpha pinned fact" rendered.text);
  check bool "auto-recall excludes B fact" false
    (String_util.string_contains_substring ~needle:"beta wrong store fact" rendered.text);
  check (list string) "auto-recall delivers A invalidation only" [ "alpha.txt" ]
    (List.map (fun issued -> (Source.delivered_notice issued).source_path) rendered.delivered_invalidations);
  check bool "digest cache written in A" true
    (Sys.file_exists (Digest_mod.path_for_keepers_dir ~keepers_dir:a ~keeper_id));
  check bool "digest cache absent in B" false
    (Sys.file_exists (Digest_mod.path_for_keepers_dir ~keepers_dir:b ~keeper_id));
  let internals =
    Masc.Keeper_memory_internals.(read ~config ~keeper:keeper_id |> to_json)
  in
  let internals_digest = internals |> member "memory_digest" in
  let cached_a = Digest_mod.read_cached_meta ~keepers_dir:a ~keeper_id in
  check bool "dashboard memory_os_internals sees digest in A" true
    (internals_digest |> member "present" |> to_bool);
  check (option string) "dashboard memory_os_internals digest matches A cache"
    cached_a.digest_sha256
    (Some (internals_digest |> member "digest_sha256" |> to_string));
  let proof =
    match rendered.ordinary_digest with
    | Some proof -> proof
    | None -> fail "expected ordinary_digest proof from A"
  in
  let formation_facts =
    List.map (fun (fact : Recall.ordinary_fact) -> fact.memory_id, fact.fact_version) proof.facts
  in
  let formation_resolved =
    Formation.resolve_many
      ~keepers_dir:(Host.binding ~base_path).keepers_dir
      ~turns_dir:(Masc.Workspace.keepers_runtime_dir config)
      ~keeper_id
      ~facts:formation_facts
      ~snapshot_sha256:(proof.snapshot_digest ())
      ~snapshot_revision:proof.snapshot_revision
  in
  check int "formation resolved every emitted ordinary fact on A"
    (List.length formation_facts) (List.length formation_resolved);
  List.iter
    (fun (claim_opt, outcome) ->
       check (option string) "formation claim matches A" (Some "alpha pinned fact") claim_opt;
       match outcome with
       | Ok _ -> ()
       | Error _ -> fail "formation proof on bound writer A returned unavailable")
    formation_resolved;
  (* 2. Connector personal recall follows writer binding A instead of B. *)
  let route =
    match
      Keeper_continuation_channel.discord ~guild_id:(Some "100")
        ~channel_id:"300" ~parent_channel_id:None ~thread_id:None
        ~reply_to_message_id:"400" ~user_id:"200" ()
    with
    | Ok route -> route
    | Error detail -> fail detail
  in
  let stimulus : Keeper_event_queue.stimulus =
    { post_id = "400"
    ; arrived_at = 100.0
    ; urgency = Low
    ; payload = Connector_attention { event_id = "400"; channel = route }
    }
  in
  let connector_req =
    match Connector_recall.select ~keeper_id ~route ~stimuli:[ stimulus ] ~recorded:[ "400", item ] with
    | Some req -> req
    | None -> fail "expected connector recall request"
  in
  (match Connector_recall.render_for_workspace ~base_path ~keeper_id connector_req with
   | Ok (Some text) ->
     check bool "connector recall reads A personal claim" true
       (String_util.string_contains_substring ~needle:"alpha discord preference" text);
     check bool "connector recall excludes B personal claim" false
       (String_util.string_contains_substring ~needle:"beta discord preference" text)
   | Ok None -> fail "expected connector recall text from A"
   | Error detail -> fail detail);
  (* 3. Workspace_memory_context reads A instead of B. *)
  let collected =
    match Context.collect ~base_path with
    | Ok ctx -> ctx
    | Error detail -> fail detail
  in
  let ctx_keeper =
    match
      List.find_opt (fun (k : Context.keeper) -> String.equal k.keeper_id keeper_id)
        (Context.keepers collected)
    with
    | Some row -> row
    | None -> fail "expected keeper in workspace memory context"
  in
  (match ctx_keeper.ordinary with
   | Context.Available snap ->
     let claims = List.map (fun (f : Types.fact) -> f.claim) snap.facts in
     check bool "workspace context reads A ordinary fact" true (List.mem "alpha pinned fact" claims);
     check bool "workspace context excludes B ordinary fact" false (List.mem "beta wrong store fact" claims)
   | Context.Missing | Context.Unavailable _ -> fail "expected readable ordinary snapshot in context");
  (match ctx_keeper.source_bound with
   | Context.Available ssnap ->
     check (list string) "workspace context reads A source invalidations" [ "alpha.txt" ]
       (List.map (fun (inv : Source.invalidation) -> inv.source_path) ssnap.invalidations)
   | Context.Missing | Context.Unavailable _ -> fail "expected readable source snapshot in context");
  (* 4. MCP keeper memory & memory/health resources read A instead of B. *)
  let server_state = Masc.Mcp_server_eio.For_testing.create_state ~base_path () in
  let read_mcp uri =
    let response =
      Resource.handle_read_resource_eio ~sender:Masc_test_deps.operator_principal server_state (`Int 1)
        (Some (`Assoc [ "uri", `String uri ]))
    in
    response |> member "result" |> member "contents" |> to_list |> List.hd |> member "text"
    |> to_string |> Yojson.Safe.from_string
  in
  let mcp_mem = read_mcp ("masc://keepers/" ^ keeper_id ^ "/memory") in
  let mcp_claims =
    mcp_mem |> member "ordinary" |> member "facts" |> to_list
    |> List.map (fun row -> row |> member "claim" |> to_string)
  in
  check bool "MCP keeper memory reads A fact" true (List.mem "alpha pinned fact" mcp_claims);
  check bool "MCP keeper memory excludes B fact" false (List.mem "beta wrong store fact" mcp_claims);
  let mcp_inv_paths =
    mcp_mem |> member "source_bound" |> member "invalidations" |> to_list
    |> List.map (fun row -> row |> member "source_path" |> to_string)
  in
  check (list string) "MCP keeper memory reads A invalidations" [ "alpha.txt" ] mcp_inv_paths;
  let mcp_health = read_mcp ("masc://keepers/" ^ keeper_id ^ "/memory/health") in
  let snapshot_sha256_in keepers_dir =
    match Current.read_classified_with_fingerprint ~keepers_dir ~keeper_id with
    | Current.Readable _, Some (_, sha) -> sha
    | Current.Readable _, None
    | Current.(No_snapshot | Undecodable _ | Io_unreadable _), (None | Some _) ->
      fail ("expected readable snapshot fingerprint in " ^ keepers_dir)
  in
  let a_sha256 = snapshot_sha256_in a in
  let b_sha256 = snapshot_sha256_in b in
  check bool "A and B ordinary snapshots have distinct fingerprints" false
    (String.equal a_sha256 b_sha256);
  check string "MCP memory health ordinary readable" "readable"
    (mcp_health |> member "ordinary" |> member "status" |> to_string);
  check string "MCP memory health ordinary snapshot fingerprint matches A" a_sha256
    (mcp_health |> member "ordinary" |> member "snapshot_sha256" |> to_string);
  check int "MCP memory health source invalidation count from A" 1
    (mcp_health |> member "source_bound" |> member "invalidation_count" |> to_int);
  check (float 0.001) "MCP memory health source updated_at matches A (160.0) not B (110.0)" 160.0
    (mcp_health |> member "source_bound" |> member "updated_at" |> to_float);
  (* 5. Turn-end retirement targets the turn-start captured directory A even if a new writer starts on B. *)
  let acc =
    Acc.create ~meta
      ~tool_surface:
        { Masc.Keeper_agent_tool_surface.turn_lane = Lane_tool_optional
        ; config_root = ""
        ; runtime_config_path = None
        }
      ~turn_started:(Mtime_clock.now ())
  in
  Acc.set_delivered_source_invalidations acc ~keepers_dir:captured_dir rendered.delivered_invalidations;
  (* Replace writer with B mid-turn before turn-end settlement. *)
  ignore (start ~sw ());
  let retire_dir, retire_delivered =
    match acc.delivered_source_invalidations with
    | Some { keepers_dir; invalidations } -> keepers_dir, invalidations
    | None -> fail "expected captured delivered invalidations in accumulator"
  in
  check string "accumulator preserves turn-start directory A after writer takeover" a retire_dir;
  (match
     Recall.retire_after_turn_settlement
       ~keepers_dir:retire_dir
       ~keeper_id
       ~settlement:Recall.Turn_committed
       ~delivered:retire_delivered
       ()
   with
   | Ok retired -> check int "retired 1 delivered invalidation in A" 1 retired
   | Error detail -> fail detail);
  let remaining keepers_dir =
    match Source.read_for_keepers_dir ~keepers_dir ~keeper_id with
    | Ok (Some snap) -> List.map (fun (inv : Source.invalidation) -> inv.source_path) snap.invalidations
    | Ok None -> fail "expected source snapshot"
    | Error detail -> fail detail
  in
  check (list string) "A invalidations retired" [] (remaining a);
  check (list string) "B invalidations untouched" [ "beta.txt" ] (remaining b)
;;

let test_recall_withholds_stale_cache_when_writer_changes () =
  let module Recall = Masc.Keeper_memory_os_recall in
  let module Digest_mod = Masc.Keeper_memory_digest in
  with_workspace @@ fun config ->
  Eio.Switch.run @@ fun sw ->
  let keeper_id = "stale-recall-cache" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
  in
  ignore
    (Host.start ~sw ~ask:Masc_test_deps.never_asks ~ask_room:Masc_test_deps.never_makes_room
       ~start_turn_log:(fun _ -> Ok ()) ~config);
  register config keeper_id;
  start_turn_log config keeper_id;
  check string "written" "written" (write config keeper_id "stale store claim");
  let digest_path = Digest_mod.path_for_keepers_dir ~keepers_dir ~keeper_id in
  if Sys.file_exists digest_path then Sys.remove digest_path;
  let observed =
    Masc.Keeper_recall_artifact.observe_current ~config ~keeper_id ~kind:Memory_os
  in
  let rendered =
    Recall.render_demand_notice_if_current
      ~writer_current:(fun () -> false)
      ~memory_select_route:Unavailable
      ~memory_search_available:true
      ~config
      ~keepers_dir
      ~keeper_id
      ~observed
  in
  check bool "stale writer suppresses ordinary digest proof" true
    (Option.is_none rendered.ordinary_digest);
  check (list string) "stale writer suppresses inline memory ids" [] rendered.inline_memory_ids;
  check int "stale writer suppresses delivered invalidations" 0
    (List.length rendered.delivered_invalidations);
  check bool "stale writer withholds stale claim from prompt" false
    (String_util.string_contains_substring ~needle:"stale store claim" rendered.text);
  check bool "stale writer does not write digest cache" false (Sys.file_exists digest_path)
;;

let test_context_status_writer_change_outcomes () =
  let module Runtime = Masc.Keeper_tool_memory_runtime in
  let open Yojson.Safe.Util in
  let exercise count =
    with_workspace @@ fun config ->
    Eio.Switch.run @@ fun sw ->
    let keeper_id = "status-outcome" in
    let meta =
      match
        Masc_test_deps.meta_of_json_fixture
          (`Assoc [ "name", `String keeper_id; "trace_id", `String "trace-status-outcome" ])
      with
      | Ok meta -> meta
      | Error detail -> fail detail
    in
    let ctx_work = Masc.Keeper_context_runtime.create ~eio:false ~system_prompt:"" in
    let sandbox = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
    Fs_compat.mkdir_p sandbox;
    let source_paths =
      List.init count (fun idx -> Printf.sprintf "f%d/status.txt" idx)
    in
    List.iter
      (fun source_path ->
         let path = Filename.concat sandbox source_path in
         Fs_compat.mkdir_p (Filename.dirname path);
         Fs_compat.save_file path "before";
         let args = `Assoc [ "source_path", `String source_path; "content", `String "tracked" ] in
         let result = Runtime.keeper_memory_write_with_outcome ~config ~meta ~args in
         ignore (Yojson.Safe.from_string result.raw_output |> member "revision" |> to_int))
      source_paths;
    List.iter
      (fun source_path -> Fs_compat.save_file (Filename.concat sandbox source_path) "after")
      source_paths;
    let release =
      Source.install_commit_observer (fun ~keepers_dir:_ ~keeper_id:observed_id ->
        if String.equal observed_id keeper_id
        then
          ignore
            (Host.start ~sw ~config ~ask:Masc_test_deps.never_asks
               ~ask_room:Masc_test_deps.never_makes_room ~start_turn_log:(fun _ -> Ok ())))
    in
    Fun.protect ~finally:release @@ fun () ->
    let execution = Runtime.keeper_context_status_with_outcome ~config ~meta ~ctx_work in
    let output = Yojson.Safe.from_string execution.raw_output in
    check string "memory_store_changed error kind" "memory_store_changed"
      (member "error_kind" output |> to_string);
    check (option string) "dependency unavailable class"
      (Some (Tool_result.tool_failure_class_to_string Tool_result.Dependency_unavailable))
      (match execution.disposition with
       | Tool_result.Failed class_ -> Some (Tool_result.tool_failure_class_to_string class_)
       | Tool_result.Completed () | Tool_result.Deferred () -> None);
    check bool "no stale counts returned" true
      (member "memory_facts_total" output = `Null
       && member "source_memory_facts_total" output = `Null
       && member "source_memory_invalidations_total" output = `Null);
    if count = 0
    then (
      check bool "no removals keeps Effect_outcome_unknown" true
        (execution.failure_effect_disposition = Tool_result.Effect_outcome_unknown);
      check bool "no source_verification when nothing removed" true
        (member "source_verification" output = `Null);
      check int "no retained artifacts" 0 (List.length execution.retained_artifacts))
    else (
      check bool "committed removals preserve Proven_post_effect" true
        (execution.failure_effect_disposition = Tool_result.Proven_post_effect);
      let receipt = member "source_verification" output in
      check string "verification marked incomplete" "incomplete" (member "status" receipt |> to_string);
      check int "all six removals counted" count (member "invalidated_sources_total" receipt |> to_int);
      check int "five removals inline" 5 (member "invalidated_sources" receipt |> to_list |> List.length);
      match Tool_output.normalized_artifact_ref_of_json (member "invalidated_sources_artifact" receipt) with
      | Tool_output.Decoded_normalized_artifact_ref reference ->
        check (list string) "overflow removal receipt retained" [ reference.sha256 ]
          (List.map (fun (r : Tool_output.artifact_ref) -> r.sha256) execution.retained_artifacts)
      | Tool_output.Not_normalized_artifact_ref
      | Tool_output.Invalid_normalized_artifact_ref _ ->
        fail "missing overflow removal receipt artifact")
  in
  List.iter exercise [ 0; 6 ]
;;

let () =
  Fresh.run_requested_case isolated_cases;
  run "keeper_memory_writers"
    [ ( "table"
      , [ (* First: the job counts name only the twenty longest jobs of the
             process, and no other case has given the pool work yet. *)
          test_case "a search is matched on the pool" `Quick test_a_search_is_matched_on_the_pool
        ; test_case "lives with its switch" `Quick test_table_lives_with_its_switch
        ; test_case "replace during source verification" `Quick test_replacement_during_verification
        ; test_case "context status writer change outcomes" `Quick
            test_context_status_writer_change_outcomes
        ; test_case "overlapping ordinary and source writes" `Quick
            (test_overlapping_publications ~cancel:false)
        ; test_case "cancel after overlapping publications" `Quick
            (test_overlapping_publications ~cancel:true)
        ; test_case "FIFO replacing ordinary snapshot after source publication" `Quick (fun () ->
            Fresh.check isolated_cases `Recheck ~within_s:5.0
              ~contract:"a source recheck must not wait on a pipe or reverse the save")
        ; test_case "unavailable source lock before save" `Quick (fun () ->
            Fresh.check isolated_cases `Lock ~within_s:5.0
              ~contract:"a source lock failure must return before publication")
        ; test_case "committed epochs reach remaining observers" `Quick (fun () ->
            Fresh.check isolated_cases `Epoch ~within_s:10.
              ~contract:"an observer interruption hid a committed compaction epoch")
        ; test_case "committed epoch outlives the cancelled caller" `Quick (fun () ->
            Fresh.check isolated_cases `Pool ~within_s:15.
              ~contract:"a worker commit must notify once even if pool submission is cancelled")
        ; test_case "recheck after the confirmed save" `Quick test_after_save_recheck
        ; test_case "one growth receiver" `Quick test_source_notifies_only_its_workspace
        ; test_case "source wake on callback failure" `Quick test_source_wake_survives_callback_failure
        ; test_case "source mixed failures" `Quick test_source_mixed_failures
        ; test_case "source location required" `Quick test_source_location_required
        ; test_case "directory pin" `Quick test_retargeted_directory
        ; test_case "recall and secondary reads follow writer binding" `Quick
            test_recall_and_secondary_reads_follow_writer_binding
        ; test_case "recall withholds stale cache when writer changes" `Quick
            test_recall_withholds_stale_cache_when_writer_changes
        ; test_case "local backstop" `Quick test_backstop_is_local
        ; test_case "a second start replaces it" `Quick test_a_second_start_replaces_the_table
        ] )
    ; ( "writers"
      , [ test_case "are the registry's" `Quick test_writers_are_the_registry_s
        ; test_case "write the workspace's files" `Quick test_files_are_the_workspace_s
        ; test_case "a Keeper without a turn log" `Quick test_a_keeper_without_a_turn_log
        ; test_case "open a store during turn preparation without waiting" `Quick
            test_open_during_turn_preparation
        ; test_case "a fleet turn requests its writer before building the prompt" `Quick
            test_fleet_prompt_already_has_a_writer
        ; test_case "a closed turn is told to the writer" `Quick
            test_a_closed_turn_is_told_to_the_writer
        ] )
    ]
;;
