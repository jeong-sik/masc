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

(* A workspace in a temporary directory. The configuration directory is
   named for the length of the case: one a shell exported would otherwise be
   the Memory directory. The Keeper registry is the process's, so what a
   case registers is taken out when the case ends. *)
let with_workspace body =
  let root = Unix.realpath (Filename.temp_dir "memory-writers" "") in
  let config_root =
    Filename.concat (Common.masc_dir_from_base_path ~base_path:root) Config_dir_resolver.config_dirname
  in
  Masc_test_deps.with_process_env "MASC_CONFIG_DIR" (Some config_root) (fun () ->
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

module Source = Masc.Keeper_memory_source_current

let with_writer_pair body =
  let root = Unix.realpath (Filename.temp_dir "writer-pair" "") in
  Fun.protect ~finally:(fun () ->
    Registry.For_testing.clear ();
    Fs_compat.remove_tree root)
  @@ fun () ->
  Masc_test_deps.with_process_env "MASC_CONFIG_DIR" None @@ fun () ->
  Masc_test_deps.with_file_owned_values
    [ Env_config.KeeperMemoryOs.facts_max_bytes_env_key, "500" ]
  @@ fun () ->
  Eio_main.run @@ fun (_ : Eio_unix.Stdenv.base) ->
  Eio.Switch.run @@ fun sw ->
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
      check_raises "no counts from a superseded store"
        (Failure "memory_store_changed")
        (fun () -> ignore (Runtime.keeper_context_status_json ~config ~meta ~ctx_work))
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

let () =
  run "keeper_memory_writers"
    [ ( "table"
      , [ test_case "lives with its switch" `Quick test_table_lives_with_its_switch
        ; test_case "replace during source verification" `Quick test_replacement_during_verification
        ; test_case "one growth receiver" `Quick test_source_notifies_only_its_workspace
        ; test_case "source wake on callback failure" `Quick test_source_wake_survives_callback_failure
        ; test_case "source mixed failures" `Quick test_source_mixed_failures
        ; test_case "source location required" `Quick test_source_location_required
        ; test_case "directory pin" `Quick test_retargeted_directory
        ; test_case "local backstop" `Quick test_backstop_is_local
        ; test_case "a second start replaces it" `Quick test_a_second_start_replaces_the_table
        ] )
    ; ( "writers"
      , [ test_case "are the registry's" `Quick test_writers_are_the_registry_s
        ; test_case "write the workspace's files" `Quick test_files_are_the_workspace_s
        ; test_case "a Keeper without a turn log" `Quick test_a_keeper_without_a_turn_log
        ; test_case "a closed turn is told to the writer" `Quick
            test_a_closed_turn_is_told_to_the_writer
        ] )
    ]
;;
