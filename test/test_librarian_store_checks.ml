(* What the deploy check and the blob sweep make of a Keeper's turn log and
   Memory commit log (RFC librarian-call-only-proposes §20): both read the
   files before the first build that writes them. *)

open Alcotest
module D = Masc.Keeper_durable_store
module Writer = Masc.Librarian_writer
module Machine = Masc.Librarian_machine
module Log_store = Masc.Librarian_log_store
module Direct = Masc.Librarian_direct
module Effects = Masc.Librarian_effects
module Types = Masc.Keeper_memory_os_types
module Turn_log = Masc.Keeper_turn_log
module Turn_store = Masc.Keeper_turn_log_store
module Digest = Agent_core.Checkpoint_objects

let keeper_id = "keeper-a"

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

let private_dir path =
  Fs_compat.mkdir_p path;
  Unix.chmod path 0o700
;;

(* A workspace with the directories a server keeps Memory and turn logs in,
   and no Keeper yet. The configuration directory is named for the length of
   the case: one a shell exported would otherwise be the Memory directory. *)
let with_workspace body =
  let base_path = Unix.realpath (Filename.temp_dir "librarian-store-checks" "") in
  let masc_dir = Common.masc_dir_from_base_path ~base_path in
  let config_root = Filename.concat masc_dir Config_dir_resolver.config_dirname in
  private_dir masc_dir;
  private_dir config_root;
  Masc_test_deps.with_process_env "MASC_CONFIG_DIR" (Some config_root) (fun () ->
    let place : Machine.place =
      { memory_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path
      ; turns_dir = Common.keepers_runtime_dir_of_base ~base_path
      ; keeper_id
      }
    in
    private_dir place.memory_dir;
    private_dir place.turns_dir;
    body ~base_path place)
;;

let turn_log_path (place : Machine.place) =
  Turn_store.path_for_keepers_dir ~keepers_dir:place.turns_dir ~keeper_id
;;

let log_path (place : Machine.place) =
  Log_store.path_for_keepers_dir ~keepers_dir:place.memory_dir ~keeper_id
;;

let snapshot_path (place : Machine.place) =
  Masc.Keeper_memory_os_current_layout.path_for_keepers_dir ~keepers_dir:place.memory_dir
    ~keeper_id
;;

let start_turn_log place =
  match
    Turn_store.append ~path:(turn_log_path place) ~at_end:0
      (Turn_log.Log_started { id = turn_log; at = 50.0; mark }, [])
  with
  | Ok (_ : Turn_store.appended) -> ()
  | Error (_ : Turn_store.append_error) -> fail "the turn log of the fixture was not written"
;;

let file_bytes path = In_channel.with_open_bin path In_channel.input_all

let append_raw path text =
  Out_channel.with_open_gen [ Open_wronly; Open_append; Open_binary ] 0o600 path (fun channel ->
    Out_channel.output_string channel text)
;;

let remember claim =
  Direct.Remember { claim; category = Types.Constraint; basis = Types.Observed Types.Transcript }
;;

(* What the deploy check says of one store: rows read, rows refused, and the
   first refusal. *)
let checked id ~base_path =
  match D.preflight_scan id with
  | None -> fail "the deploy check does not read the store"
  | Some scan ->
    (match D.run scan ~base_path with
     | Ok (report : D.report) -> (report.rows, report.refused), report.first_refusal
     | Error detail -> failf "the scan failed: %s" detail)
;;

let outcome = pair (pair int int) (option string)

let test_turn_log () =
  with_workspace
  @@ fun ~base_path place ->
  check outcome "no turn log is no line" ((0, 0), None) (checked D.Id.Turn_log ~base_path);
  start_turn_log place;
  check outcome "the line that starts the log" ((1, 0), None)
    (checked D.Id.Turn_log ~base_path);
  let path = turn_log_path place in
  let at = String.length (file_bytes path) in
  append_raw path "not json\n";
  append_raw path {|{"line":|};
  check outcome
    "a line that does not decode is refused where it starts; an append that was cut short is \
     not a line"
    ((2, 1), Some (Printf.sprintf "%s offset %d: not JSON" keeper_id at))
    (checked D.Id.Turn_log ~base_path)
;;

let test_memory_log () =
  with_workspace
  @@ fun ~base_path place ->
  start_turn_log place;
  check outcome "no commit log is no line" ((0, 0), None) (checked D.Id.Memory_log ~base_path);
  let booted ~at = Machine.booted place ~at ~lane:None ~last_ask:0 (Machine.boot place ~at) in
  (match
     Machine.write place (booted ~at:100.0) ~at:201.0 ~by:Effects.Keeper ~trace:"turn"
       (remember "the port is 8935")
   with
   | (_ : Machine.t), Written (_ : Masc.Librarian_log.commit) -> ()
   | ( (_ : Machine.t)
     , (Already_held | Already_done | Already_absent | Refused _ | Not_a_snapshot _ | Recovery_required _ | Unavailable _)
     ) -> fail "the write of the fixture was not committed");
  check outcome "the line that starts the log and one commit" ((2, 0), None)
    (checked D.Id.Memory_log ~base_path);
  let path = log_path place in
  let commit_text =
    match String.split_on_char '\n' (file_bytes path) with
    | [ (_ : string); commit; "" ] -> commit
    | [] | [ _ ] | [ _; _ ] | _ :: _ :: _ :: _ -> fail "the commit log of the fixture is not two lines"
  in
  let tail_at = String.length (file_bytes path) in
  append_raw path "not json\n";
  check outcome "a last line that does not decode is refused where it starts"
    ((3, 1), Some (Printf.sprintf "%s offset %d: not JSON" keeper_id tail_at))
    (checked D.Id.Memory_log ~base_path);
  (match
     Machine.adopt place (booted ~at:300.0) ~at:301.0 ~by:"operator-1"
       ~observed:(Digest.digest_of_bytes (file_bytes (snapshot_path place)))
   with
   | (_ : Machine.t), Done -> ()
   | (_ : Machine.t), Not_done (_ : Machine.act_refusal) ->
     fail "the snapshot of the fixture was not adopted");
  check outcome "the tail an operator adopted past stays in the file and is a row"
    ((4, 0), None)
    (checked D.Id.Memory_log ~base_path);
  let middle_at = String.length (file_bytes path) in
  append_raw path ("{\"line\":\"finished\"}\n" ^ commit_text ^ "\n");
  check outcome "a line that does not decode with a commit after it is refused"
    ( (6, 1)
    , Some
        (Printf.sprintf "%s offset %d: %s" keeper_id middle_at
           (Types.wire_error_to_string
              { path = [ Wire_field "line" ]; reason = Unknown_token "finished" })) )
    (checked D.Id.Memory_log ~base_path)
;;

let test_formation_uses_only_the_captured_generation () =
  with_workspace
  @@ fun ~base_path:_ place ->
  let module Formation = Masc.Keeper_memory_formation in
  let module Store = Masc.Librarian_store in
  let module Plan = Masc.Librarian_plan in
  let trace = "trace-1" in
  let first, last, next =
    match Masc_test_deps.write_closed_turn_log
            ~keepers_dir:place.turns_dir ~keeper_name:keeper_id ~trace_id:trace [ 1; 2; 3 ] with
    | [ first; last; next ] -> first, last, next
    | _ -> fail "expected three source units"
  in
  let store =
    match Store.boot ~memory_dir:place.memory_dir ~turns_dir:place.turns_dir ~keeper_id ~at:100. with
    | Ok store -> store
    | Error _ -> fail "the fixture store did not boot"
  in
  let committed = function
    | Store.Committed { store; _ } -> store
    | Store.Recovery_required _ | Store.Stopped _ | Store.Not_a_snapshot _ ->
      fail "the fixture did not publish its commit"
  in
  let direct at store write =
    let by = Effects.Keeper in
    match Direct.plan ~by ~at ~trace_id:trace (Store.memory store).facts write with
    | Direct.Writes { effects; _ } ->
      Store.commit_direct store ~at ~by ~trace write effects |> committed
    | Direct.Already_held | Direct.Already_done | Direct.Already_absent | Direct.Refused _ ->
      fail "the fixture direct write was refused"
  in
  let claim = "deployment requires a 20 ms timeout" in
  let updated_claim = "deployment requires a 30 ms timeout" in
  let release_claim = "release requires two reviewers" in
  let store = direct 110. store (remember release_claim) in
  let store = direct 120. store (remember claim) in
  let initial_id = Types.memory_id_of_claim claim in
  let at = 130. in
  let id =
    match Masc.Librarian_question_id.of_halves ~front:(String.make 32 'c') ~back:(String.make 32 'd') with
    | Some id -> id
    | None -> fail "invalid fixture question id"
  in
  let question : Masc.Librarian_read_result.question =
    { id
    ; shown = Plan.Range { memory = [ "prior", initial_id ]; units = [ "a", first.line; "b", last.line ] }
    ; shown_memory = None
    ; personal_sources = []
    ; basis = Masc.Librarian_log.snapshot_after (Store.tail store)
    ; reach = { line = last.line; within = Whole
              ; covered = Masc_test_deps.turn_log_mark ~trace_id:trace ~closed_messages:last.closed_messages
              ; turn_log_offset = last.line_end }
    ; trace
    ; missing = []
    ; offered = { units = 2; head_items = 1 }
    }
  in
  let answer : Masc.Librarian_answer.t =
    { question = id
    ; ops = [ Revise { ref_ = "prior"; into =
        { claim = updated_claim; category = Types.Constraint; basis = Types.Observed Types.Transcript
        ; from_units = [ "a" ] } } ]
    ; working_state = Keep
    }
  in
  let plan =
    Plan.of_answer ~shown:(Read question.shown) ~facts:(Store.memory store).facts
      ~removed_since:[] ~at ~trace_id:trace answer
  in
  let store = Store.commit_read store ~at ~question ~slot:"fixture.librarian" plan |> committed in
  let memory_id = Types.memory_id_of_claim updated_claim in
  let version_pair (facts : Types.fact list) id =
    match List.find_opt (fun fact -> String.equal (Types.memory_id fact) id) facts with
    | None -> fail "expected the captured fact"
    | Some fact ->
      (match Masc.Keeper_tool_memory_runtime.ordinary_fact_version fact with
       | Some version -> id, version
       | None -> fail "expected an ordinary fact version")
  in
  let captured store =
    let snapshot = Store.memory store in
    let _, fact_version = version_pair snapshot.facts memory_id in
    let snapshot_sha256 = Digest.digest_of_bytes (file_bytes (snapshot_path place)) in
    fun () ->
      Formation.resolve ~keepers_dir:place.memory_dir ~turns_dir:place.turns_dir ~keeper_id
        ~memory_id ~fact_version ~snapshot_sha256 ~snapshot_revision:snapshot.revision
  in
  let captured_batch store ~extra =
    let snapshot = Store.memory store in
    let snapshot_sha256 = Digest.digest_of_bytes (file_bytes (snapshot_path place)) in
    let release = version_pair snapshot.facts (Types.memory_id_of_claim release_claim) in
    let updated = version_pair snapshot.facts memory_id in
    let inputs = release :: updated :: extra (release, updated) in
    fun () ->
      Formation.resolve_many ~keepers_dir:place.memory_dir ~turns_dir:place.turns_dir ~keeper_id
        ~facts:inputs ~snapshot_sha256 ~snapshot_revision:snapshot.revision
  in
  let older = captured store in
  let older_batch = captured_batch store ~extra:(fun ((_, other_version), (id, _)) -> [ id, other_version ]) in
  let older_bytes = file_bytes (snapshot_path place) in
  let store = direct 140. store (remember updated_claim) in
  let formation capture =
    match capture () with
    | Ok formation -> formation
    | Error _ -> fail "expected recorded formation"
  in
  let revised : Formation.event =
    { kind = Revised; at = 130.; cause = Librarian_read; slot = Some "fixture.librarian"
    ; units = [ Turn (Ids.Turn_ref.make ~trace_id:trace ~absolute_turn:1) ]
    }
  in
  let reobserved : Formation.event =
    { kind = Reobserved; at = 140.; cause = Direct; slot = None; units = [] }
  in
  let original = formation older in
  check bool "the historical capture only links its cited first unit" true
    (original.coverage = Formation.Retained && original.events = [ revised ]);
  let released =
    { Formation.kind = Materialized; at = 110.; cause = Direct; slot = None; units = [] }
  in
  let original_batch =
    [ Some release_claim, Ok { Formation.coverage = Retained; events = [ released ] }
    ; Some updated_claim, Ok original
    ; None, Error Formation.Fact_version_unproved
    ]
  in
  check bool "a batch preserves fact order and rejects only the mismatched version" true
    (older_batch () = original_batch);
  check bool "the later capture adds the actual reobservation" true
    ((formation (captured store)).events = [ revised; reobserved ]);
  let predecessor = "deployment also uses a 30 ms deadline" in
  let store = direct 141. store (remember predecessor) in
  let predecessor_version =
    version_pair (Store.memory store).facts (Types.memory_id_of_claim predecessor)
  in
  let merge_id =
    Masc.Librarian_question_id.of_digests
      ~front:(Agent_core_sha256.digest_string "with precedent")
      ~back:(Agent_core_sha256.digest_string "third unit")
  in
  let merge_question : Masc.Librarian_read_result.question =
    { question with
      id = merge_id
    ; shown = Plan.Range { memory = [ "other", Types.memory_id_of_claim predecessor
                                   ; "current", memory_id ]; units = [ "c", next.line ] }
    ; basis = Masc.Librarian_log.snapshot_after (Store.tail store)
    ; reach = { line = next.line; within = Whole
              ; covered = Masc_test_deps.turn_log_mark ~trace_id:trace ~closed_messages:next.closed_messages
              ; turn_log_offset = next.line_end }
    ; offered = { units = 1; head_items = 1 }
    }
  in
  let merge_answer : Masc.Librarian_answer.t =
    { question = merge_id
    ; ops = [ Merge { refs = [ "other" ]; into =
        { claim = updated_claim; category = Types.Constraint; basis = Types.Observed Types.Transcript
        ; from_units = [ "c" ] } } ]
    ; working_state = Keep
    }
  in
  let at = 145. in
  let merge_plan =
    Plan.of_answer ~shown:(Read merge_question.shown) ~facts:(Store.memory store).facts
      ~removed_since:[] ~at ~trace_id:trace merge_answer
  in
  check int "the existing merge target remains in place" 0 (List.length merge_plan.effects.added);
  let store =
    Store.commit_read store ~at ~question:merge_question ~slot:"fixture.librarian" merge_plan
    |> committed
  in
  let merged : Formation.event =
    { kind = Merged; at = 145.; cause = Librarian_read; slot = Some "fixture.librarian"
    ; units = [ Turn (Ids.Turn_ref.make ~trace_id:trace ~absolute_turn:3) ]
    }
  in
  check bool "an existing target keeps its history and the merge's source" true
    ((formation (captured store)).events = [ revised; reobserved; merged ]);
  check bool "an existing merge target and removed predecessor resolve independently" true
    (captured_batch store ~extra:(fun _ -> [ predecessor_version ]) ()
     = [ Some release_claim, Ok { Formation.coverage = Retained; events = [ released ] }
       ; Some updated_claim, Ok { Formation.coverage = Retained; events = [ revised; reobserved; merged ] }
       ; None, Error Formation.Fact_version_unproved
       ]);
  let lane : Masc.Librarian_memory_lane.question_side =
    { prompt = "fixture"
    ; answer_schemas = { range = `Null; item_alone = `Null; room = `Null }
    ; max_output_tokens = 1024
    ; thinking = None
    }
  in
  let memory = Store.memory store in
  let room = Masc.Librarian_question.make_room ~lane ~from:(Store.tail store) ~memory ~trace () in
  let ref_ = fst (List.find (fun (_, id) -> String.equal memory_id id) room.question.memory) in
  let at = 146. in
  let plan = Plan.of_answer ~shown:(Room { memory = room.question.memory })
    ~facts:memory.facts ~removed_since:[] ~at ~trace_id:trace
    { question = room.question.id
    ; ops = [ Promote_to_world
        { refs = [ ref_ ]; claim = updated_claim; category = Types.Constraint
        ; facets = [ "deployment" ]; scope = "workspace" } ]
    ; working_state = Keep
    }
  in
  (match Store.commit_room store ~at ~question:room.question ~slot:"fixture.librarian" plan with
    | Store.Committed { line; _ } ->
      (match line.effects.promotions with
       | [ { receipt = Some { sources = [ source ]; _ }; _ } ] ->
         check (list string) "the receipt keeps only the exact contributing turns in order"
           (List.map (fun absolute_turn -> Ids.Turn_ref.make ~trace_id:trace ~absolute_turn
               |> Ids.Turn_ref.to_string) [ 1; 3 ])
           (List.map Ids.Turn_ref.to_string source.turn_refs)
       | [] | [ _ ] | _ :: _ :: _ -> fail "expected the promotion's original source proof")
    | Store.Recovery_required _ | Store.Stopped _ | Store.Not_a_snapshot _ ->
      fail "the fixture promotion did not commit");
  let journal_path = log_path place in
  let complete_journal = file_bytes journal_path in
  append_raw journal_path {|{"line":"committed","cause":|};
  check bool "an unterminated fragment is outside the committed history" true
    ((formation older).events = [ revised ]);
  check bool "a partial tail leaves the entire earlier batch anchored" true
    (older_batch () = original_batch);
  append_raw journal_path "\n";
  (match older () with
   | Error Journal_unreadable -> ()
   | Ok _ | Error (Snapshot_not_retained | Snapshot_ambiguous | Fact_version_unproved) ->
     fail "an unreadable complete row after the anchor can hide an adoption");
  check bool "a complete malformed row invalidates every result in the batch" true
    (older_batch () = List.map (fun _ -> None, Error Formation.Journal_unreadable) original_batch);
  Fs_compat.save_file journal_path complete_journal;
  let open_store at =
    match Store.boot ~memory_dir:place.memory_dir ~turns_dir:place.turns_dir ~keeper_id ~at with
    | Ok store -> store
    | Error _ -> fail "the fixture could not reopen the memory store"
  in
  let compact store at =
    match Store.compact_log store ~at with
    | Ok (store, _) -> store
    | Error _ -> fail "the fixture could not compact the live journal"
  in
  let store = open_store 147. in
  let before_checkpoint = captured store in
  let store = compact store 148. in
  check bool "a checkpoint preserves past captures and checks mismatched versions" true
    (older_batch () = original_batch);
  check bool "a checkpoint preserves the current lifecycle without a new formation event" true
    ((formation (captured store)).events = [ revised; reobserved; merged ]);
  let store = direct 149. store (remember updated_claim) in
  let latest = captured store in
  let latest_events = [ revised; reobserved; merged; { reobserved with at = 149. } ] in
  let store = compact store 149.5 in
  ignore (open_store 149.6 : Store.t);
  check bool "linked segments and a restart preserve both exact versions and cited turns" true
    ((formation before_checkpoint).events = [ revised; reobserved; merged ]
     && (formation latest).events = latest_events);
  let archive_dir = Masc.Librarian_formation_archive.directory_for_keepers_dir
      ~keepers_dir:place.memory_dir ~keeper_id in
  let segment =
    match Masc.Librarian_formation_archive.previous_segment (Store.tail store) with
    | None -> fail "the new checkpoint lost its formation segment"
    | Some digest -> Filename.concat archive_dir ((digest :> string) ^ ".json")
  in
  let bytes = file_bytes segment in
  Fs_compat.save_file segment (bytes ^ " ");
  check bool "a substituted segment cannot prove historical versions" true
    (older () = Error Formation.Journal_unreadable);
  Fs_compat.save_file segment bytes;
  Fs_compat.save_file (snapshot_path place) older_bytes;
  (match Store.adopt ~memory_dir:place.memory_dir ~turns_dir:place.turns_dir ~keeper_id ~at:150.
           ~by:"fixture.operator" ~observed:(Digest.digest_of_bytes older_bytes) with
   | Ok _ -> ()
   | Error _ -> fail "fixture did not adopt its old bytes");
  check bool "a repeated captured generation invalidates every result in the batch" true
    (older_batch () = List.map (fun _ -> None, Error Formation.Snapshot_ambiguous) original_batch);
  match older () with
  | Error Snapshot_ambiguous -> ()
  | Ok _ | Error (Snapshot_not_retained | Journal_unreadable | Fact_version_unproved) ->
    fail "reusing the exact old snapshot in a second generation is ambiguous"
;;

(* The sweep deletes nothing while a name in the Memory directory has no
   rule. A writer that has committed leaves its lock and the commit log
   there. *)
let test_the_blob_sweep_has_a_rule_for_each_file () =
  with_workspace
  @@ fun ~base_path place ->
  start_turn_log place;
  Eio_main.run (fun (_ : Eio_unix.Stdenv.base) ->
    Eio.Switch.run (fun sw ->
      let writer =
        Writer.create ~now:(fun () -> 200.0) ~registered:(fun () -> true)
          ~declared:(fun () -> None) ~stores:(Masc_test_deps.stores_of_place place)
          ~ask:Masc_test_deps.never_asks ~ask_room:Masc_test_deps.never_makes_room
          ~start_turn_log:(fun () -> Ok ()) place
      in
      Eio.Fiber.fork_daemon ~sw (fun () ->
        Writer.run writer;
        `Stop_daemon);
      match
        Writer.write writer ~by:Effects.Keeper ~trace:"turn" (remember "the port is 8935")
      with
      | Answered (Written (_ : Masc.Librarian_log.commit)) -> ()
      | Answered
          (Already_held | Already_done | Already_absent | Refused _ | Not_a_snapshot _ | Recovery_required _ | Unavailable _)
      | Ended -> fail "the write of the fixture was not committed"));
  check bool "the commit log is there" true (Sys.file_exists (log_path place));
  check bool "the writer's lock is there" true
    (Sys.file_exists (Filename.concat place.memory_dir (keeper_id ^ Writer.lock_suffix)));
  (match Masc.Librarian_store.boot ~memory_dir:place.memory_dir ~turns_dir:place.turns_dir ~keeper_id ~at:201. with
   | Error _ -> fail "the fixture could not reopen the memory store"
   | Ok store ->
     match Masc.Librarian_store.compact_log store ~at:202. with
     | Error _ -> fail "the fixture could not publish a formation segment"
     | Ok _ -> ());
  let (Tool_output.Stored (_ : Tool_output.artifact_ref)) =
    Tool_blob_store.put (Tool_blob_store.create ~base_path) ~bytes:"an output" ~mime:"text/plain"
  in
  match Tool_blob_sweep.observe ~base_path ~scope:Server_tool_blob_scope.scope with
  | Ok report -> check (list string) "every name has a rule" [] report.unclassified
  | Error error -> failf "the sweep failed: %s" (Tool_blob_sweep.error_to_string error)
;;

let () =
  run "librarian_store_checks"
    [ ( "deploy check"
      , [ test_case "the turn log" `Quick test_turn_log
        ; test_case "the Memory commit log" `Quick test_memory_log
        ] )
    ; ( "formation"
      , [ test_case "captured generation and selected unit" `Quick
            test_formation_uses_only_the_captured_generation ] )
    ; ( "blob sweep"
      , [ test_case "a rule for each file" `Quick test_the_blob_sweep_has_a_rule_for_each_file ] )
    ]
;;
