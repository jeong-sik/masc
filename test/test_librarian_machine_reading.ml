open Alcotest
open Test_librarian_machine_fixture

module Machine = Masc.Librarian_machine

module Store = Masc.Librarian_store

module Direct = Masc.Librarian_direct

module Answer = Masc.Librarian_answer

module Types = Masc.Keeper_memory_os_types
module Turn_log = Masc.Keeper_turn_log

module Digest = Agent_core.Checkpoint_objects

(* {1 Boot} *)

let test_boot () =
  check string "a Keeper with a turn log" "idle, holding: "
    (state_text (booted (started_place ()) ~at:100.0));
  check string "a Keeper without one" "stopped: store unwritable"
    (state_text (booted (new_place ()) ~at:100.0));
  let place = started_place () in
  close_turn place ~from:0 ~until:64;
  check string "a turn to read and no lane value" "idle, holding: "
    (state_text (booted place ~at:100.0));
  check string "with a lane value, the first ask" "asking #1, holding: "
    (state_text (booted ~lane:(declared [ fast ]) place ~at:100.0))
;;

(* One source line and one ordinary line each fit, and their joined
   payload exceeds the limit. *)
let test_combined_growth () =
  let module Source = Masc.Keeper_memory_source_current in
  let module Render = Masc.Keeper_memory_os_render in
  let claim = String.make 180 'o' in
  let source : Source.t =
    { revision = 1; updated_at = 12.; trace_id = "bound"
    ; facts =
        [ { claim = String.make 180 's'; first_seen = 10.
          ; source =
              { path = "plan.txt"
              ; sha256 = Masc.Keeper_memory_file.(digest_to_wire (digest "v1"))
              }
          } ]
    ; invalidations = [] }
  in
  let source_lines = Source.budget_lines (Some source) in
  let source_bytes = String.length (String.concat "\n" source_lines) in
  let run read =
    let place, state =
      if read then asking_place () else
        let place = started_place () in
        place, booted place ~at:100.
    in
    Fun.protect ~finally:(fun () ->
      Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
    @@ fun () ->
    let path = Source.path_for_keepers_dir ~keepers_dir:place.memory_dir ~keeper_id in
    write_file path (Yojson.Safe.to_string (Source.to_json source));
    let commit () =
      if read then
        Machine.decide place state ~at:220.
          (ended state 1 (answered (question place state) [ Add (stated claim) ]))
      else
        let next, answer = write place state ~at:220. (remember ~category:Types.Fact claim) in
        check string "ordinary commit" "written as commit 1" (write_text answer);
        next
    in
    let after = Masc_test_deps.with_file_owned_values
        [ Env_config.KeeperMemoryOs.facts_max_bytes_env_key, "500" ] commit in
    let facts = (Store.memory (open_store after)).facts in
    let ordinary_bytes = String.length (Render.render_facts facts) in
    let total = ordinary_bytes + 1 + source_bytes in
    check bool "neither part triggers alone" true
      (ordinary_bytes < 500 && source_bytes < 500 && 500 < total);
    let growth (state : Machine.t) =
      match state.state with
      | Asking { asking = { asked = Room { molt_trigger = Some
          (Memory_growth_molt_requested { current_bytes; threshold_bytes }); _ }; _ }; _ } ->
        Some (current_bytes, threshold_bytes)
      | Asking _ | Idle _ | Resting _ | Refused_at_bottom _ | Stopped _ -> None
    in
    if read then
      check (option (pair int int)) "a read commit starts consolidation with the aggregate"
        (Some (total, 500)) (growth after)
    else (
      let held = Option.map (fun (g : Masc.Pending_molt_lattice.growth) ->
          g.current_bytes, g.threshold_bytes) after.pending_molt.growth in
      check (option (pair int int)) "direct commit latches aggregate growth" (Some (total, 500)) held;
      let activate () =
        Machine.decide place after ~at:221. (Declaration_changed (Some (declared [ fast ])))
      in
      check (option (pair int int)) "the same pair still qualifies" held (growth (activate ()));
      let oversized = Source.to_json
          { source with facts = List.map (fun (f : Source.fact) ->
            { f with first_seen = 1e18 }) source.facts } in
      let int_seen =
        match oversized with
        | `Assoc fields ->
          (match List.assoc "facts" fields with
           | `List [ `Assoc fact ] ->
             let fact = ("first_seen", `Int Int.max_int) :: List.remove_assoc "first_seen" fact in
             `Assoc (("facts", `List [ `Assoc fact ]) :: List.remove_assoc "facts" fields)
           | _ -> fail "missing source fact")
        | _ -> fail "missing source snapshot"
      in
      List.iter (fun raw ->
        write_file path raw;
        check (option (pair int int)) "source failure does not discharge pending work" held
          (growth (activate ()));
        check bool "invalid source is reported" true
          (Result.is_error (Source.read_budget_lines ~keepers_dir:place.memory_dir ~keeper_id)))
        [ "{"; Yojson.Safe.to_string int_seen; Yojson.Safe.to_string oversized ];
      Sys.remove path;
      let reduced = activate () in
      check bool "the source was removed before activation" true
        (growth reduced = None && Masc.Pending_molt_lattice.is_bottom reduced.pending_molt);
      let raw = Yojson.Safe.to_string oversized in
      write_file path raw;
      let next, receipt =
        Masc_test_deps.with_file_owned_values
          [ Env_config.KeeperMemoryOs.facts_max_bytes_env_key, "500" ] (fun () ->
            write place after ~at:222. (remember ~category:Types.Fact (String.make 520 'x')))
      in
      check string "a broken source cannot obscure a receipt" "written as commit 2"
        (write_text receipt);
      let ordinary = String.length (Render.render_facts (Store.memory (open_store next)).facts) in
      check (option int) "ordinary bytes alone establish growth" (Some ordinary)
        (Option.map (fun (g : Masc.Pending_molt_lattice.growth) -> g.current_bytes)
           next.pending_molt.growth);
      check string "the stored source is untouched" raw (Fs_compat.load_file path))
  in
  run false;
  run true
;;

let test_growth_expires_before_delivery () =
  let place, held = holding_port () in
  let bytes state =
    Masc.Keeper_memory_os_render.facts_payload_bytes
      ~ordinary_facts:(Store.memory (open_store state)).facts ~source_lines:[]
  in
  let current_bytes = bytes held in
  let ready = Machine.decide place held ~at:210.0 (Declaration_changed (Some (declared [ fast ]))) in
  let shrunk, _ =
    write place ready ~at:212.0 (Direct.Retract { id = Types.memory_id_of_claim port; reason = "moved" })
  in
  let threshold_bytes = bytes shrunk in
  check bool "the previous measurement would qualify" true (current_bytes > threshold_bytes);
  let growth =
    Masc.Pending_molt_lattice.of_trigger (Memory_growth_molt_requested { current_bytes; threshold_bytes })
  in
  let next = Machine.decide place shrunk ~at:213.0 (Molts_requested growth) in
  check string "a delayed growth request cannot ask about a shrunken store"
    "idle, holding: " (state_text next);
  check bool "the expired request left no pending work" true
    (Masc.Pending_molt_lattice.is_bottom next.pending_molt);
  let both =
    Masc.Pending_molt_lattice.latch growth (Compaction_epoch_advanced { epoch_id = 9 })
  in
  let next = Machine.decide place next ~at:214.0 (Molts_requested both) in
  check bool "the epoch still runs on a mixed wake" true
    (match next.state with
     | Asking
         { asking =
             { asked = Room { molt_trigger = Some (Compaction_epoch_advanced { epoch_id = 9 }); _ }
             ; _
             }
         ; _
         } -> true
     | _ -> false)
;;

let test_commit_through_mailbox_handover () =
  let module Batch = Masc.Pending_molt_lattice in
  let module Box = Batch.Mailbox in
  let place = started_place () in
  Fun.protect ~finally:(fun () ->
    Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
  @@ fun () ->
  Masc_test_deps.with_file_owned_values
    [ Env_config.KeeperMemoryOs.facts_max_bytes_env_key, "200" ] @@ fun () ->
  let held, _ =
    write place (booted place ~at:100.) ~at:201. (remember (String.make 240 'w')) in
  let growth = match Batch.triggers held.pending_molt with
    | [Memory_growth_molt_requested _ as request] -> request
    | _ -> fail "the committed growth must be pending" in
  let prior, initial = Box.create Batch.bottom in
  check bool "an empty writer needs no wake" false initial;
  let epoch = Masc.Librarian_lifecycle.Compaction_epoch_advanced { epoch_id = 7 } in
  check (option bool) "the first epoch wakes the writer" (Some true) (Box.send prior epoch);
  check (option bool) "the same epoch shares the wake" (Some false) (Box.send prior epoch);
  Box.seal prior ~pending:held.pending_molt;
  check (option bool) "the retired mailbox cannot accept work" None (Box.send prior growth);
  let successor, wake = Box.create (Box.carry prior) in
  check bool "the successor receives a wake" true wake;
  let taken = Box.take successor in
  check bool "one wake drains the mailbox" true (Batch.is_bottom (Box.take successor));
  let both = Batch.latch held.pending_molt epoch in
  check bool "growth from the writer and epoch from the mailbox" true (Batch.equal both taken);
  let boot = booted place ~at:202. in
  let newer = Masc.Librarian_lifecycle.Compaction_epoch_advanced { epoch_id = 3 } in
  check (option bool) "a later offer owns a separate wake" (Some true)
    (Box.send successor newer);
  let before = Machine.decide place boot ~at:203. (Molts_requested taken) in
  check bool "no request starts on an undeclared lane" true
    (match before.state with Idle _ -> true | _ -> false);
  check bool "the initial wake has no lane yet" true (Batch.equal both before.pending_molt);
  let declare = Machine.Declaration_changed (Some (declared [fast])) in
  let published = Machine.decide place before ~at:204. declare in
  (match published.state with
   | Asking { asking = { asked = Room { molt_trigger = Some actual; _ }; _ }; _ } ->
     check bool "the epoch names the consolidation" true (actual = epoch)
   | _ -> fail "the successor must start a room request");
  let interrupted phase =
    (Machine.interrupted phase ~before ~taken:Batch.bottom ~published Store.Store_unwritable).pending_molt
  in
  let restored = interrupted Before_follow in
  check bool "a pre-dispatch failure recovers both growth and epoch" true
    (Batch.equal both restored);
  let followed = interrupted Followed in
  check bool "a post-dispatch failure cannot replay the batch" true (Batch.is_bottom followed);
  Box.seal successor ~pending:followed;
  check bool "only the later offer survives dispatch and another seal" true
    (Batch.equal (Batch.latch Batch.bottom newer) (Box.carry successor));
  let recovered = Machine.decide place boot ~at:205. (Molts_requested restored) in
  let retried = Machine.decide place recovered ~at:206. declare in
  check bool "the recovered batch can launch" true
    (match Machine.fiber_change ~before:recovered ~after:retried with Start _ -> true | _ -> false)
;;

let test_growth_after_confirmed_read () =
  let place, reading = asking_place () in
  Fun.protect ~finally:(fun () ->
    Fs_compat.remove_tree place.memory_dir;
    Fs_compat.remove_tree place.turns_dir)
  @@ fun () ->
  Masc_test_deps.with_file_owned_values
    [ Env_config.KeeperMemoryOs.facts_max_bytes_env_key, "200" ]
  @@ fun () ->
  let log = log_path place in
  let snapshot = snapshot_path place in
  let contents () = file_bytes log, file_bytes snapshot in
  let initial = contents () in
  let answer state =
    let q = question place state in
    ended state state.last_ask (answered q [ Add (stated (String.make 220 'x')) ])
  in
  let old = answer reading in
  let alias = log ^ ".alias" in
  Unix.link log alias;
  let stopped =
    Fun.protect ~finally:(fun () -> Sys.remove alias)
      (fun () -> Machine.decide place reading ~at:210. old)
  in
  (match stopped.state with
   | Stopped Store_unwritable -> ()
   | _ -> fail "an unconfirmed append must stop this read");
  check bool "no growth notice for the failed attempt" true
    (Masc.Pending_molt_lattice.is_bottom stopped.pending_molt);
  check (pair string string) "this append did not land" initial (contents ());
  let _, adoption =
    Machine.adopt place stopped ~at:211. ~by:"operator"
      ~observed:(Digest.digest_of_bytes (snd initial))
  in
  (match adoption with
   | Not_done (Act_unavailable (Store_stopped Store_unwritable)) -> ()
   | _ -> fail "an unconfirmed append requires a new boot");
  let retry, resumed = resume place stopped ~at:212. in
  (match resumed with Done -> () | _ -> fail "resume failed");
  let held = Machine.decide place retry ~at:213. old in
  (match Machine.fiber_change ~before:retry ~after:held with
   | Keep -> ()
   | _ -> fail "an answer from before the stop replaced the new read");
  check (pair string string) "late answer left both files alone" initial (contents ());
  let next = Machine.decide place held ~at:214. (answer held) in
  let line = last_commit next in
  check int "one successful read" 1 line.seq;
  (match line.cause with
   | Read { question = committed; slot; _ } ->
     check bool "that line names the question that was asked" true
       (Masc.Librarian_question_id.equal committed question_id);
     check string "through the slot that answered" fast.id slot
   | _ -> fail "the confirmed append is not a read");
  check bool "the snapshot named by that read is visible" true
    (line.after = Digest.digest_of_bytes (file_bytes snapshot));
  let expected =
    Masc.Keeper_memory_os_render.facts_payload_bytes
      ~ordinary_facts:(Store.memory (open_store next)).facts ~source_lines:[]
  in
  check bool "the published facts exceed the threshold" true (expected > 200);
  match Machine.fiber_change ~before:held ~after:next with
  | Cancel_then_start { asked = Room { molt_trigger = Some
      (Memory_growth_molt_requested { current_bytes; threshold_bytes }); _ }; _ } ->
    check (pair int int) "only published growth launches the next job"
      (expected, 200) (current_bytes, threshold_bytes)
  | _ -> fail "expected a growth request after the confirmed read"
;;

let test_dispatch_after_read_growth () =
  let module Lattice = Masc.Pending_molt_lattice in
  let place, reading = asking_place () in
  let before = Machine.decide place reading ~at:211. (compaction_molt 12) in
  let published =
    Masc_test_deps.with_file_owned_values
      [ Env_config.KeeperMemoryOs.facts_max_bytes_env_key, "200" ] @@ fun () ->
    Machine.decide place before ~at:212.
      (ended before 1 (answered (question place before) [ Add (stated (String.make 220 'x')) ]))
  in
  (match Machine.fiber_change ~before ~after:published with
   | Cancel_then_start { asked = Room { molt_trigger = Some
         (Compaction_epoch_advanced { epoch_id = 12 }); _ }; _ } -> ()
   | _ -> fail "the read must replace its ticket with an epoch-labelled molt");
  let interrupt phase state =
    (Machine.interrupted phase ~before:state ~taken:Lattice.bottom ~published Store.Store_unwritable)
      .pending_molt
  in
  let restored = interrupt Before_follow before in
  check (option int) "the structural label remains" (Some 12) restored.compaction_epoch;
  check bool "the read's new growth is present too" true (Option.is_some restored.growth);
  check bool "a dispatched batch is spent" true (Lattice.is_bottom (interrupt Followed before));
  check bool "keeping the current ticket cannot resurrect a batch" true
    (Lattice.is_bottom (interrupt Before_follow published))
;;

let test_compaction_when_an_alone_read_loses_its_head () =
  let place = started_place () in
  let header = length place in
  close_turn place ~from:0 ~until:64;
  let first = booted ~lane:(declared [ fast ]) place ~at:100.0 in
  let offered = question place first in
  let pending = Machine.decide place first ~at:201.0 (compaction_molt 7) in
  Unix.truncate (turns_path place) header;
  let next =
    Machine.decide place pending ~at:202.0
      (ended pending 1 (No_answer { question = offered; slots = sized Input_too_large }))
  in
  match next.state with
  | Asking { asking =
      { ask; asked = Room { molt_trigger = Some (Compaction_epoch_advanced { epoch_id = 7 }); _ }; _ }
      ; _ } ->
    let idle = Machine.decide place next ~at:203.0 (room_ended ask (Room_failed Raised)) in
    check string "read queue drained" "idle, holding: " (state_text idle);
    check bool "no pending work" true (Masc.Pending_molt_lattice.is_bottom idle.pending_molt)
  | _ -> fail "an idle transition after the cut stranded a pending epoch"
;;

let test_compaction_during_a_parked_read () =
  let run why result =
    let place, first = asking_place () in
    let pending = Machine.decide place first ~at:201.0 (compaction_molt 5) in
    let pending = Machine.decide place pending ~at:202.0 (compaction_molt 7) in
    let molting =
      Machine.decide place pending ~at:203.0 (ended pending 1 (result (question place pending)))
    in
    let ticket =
      match molting.state with
      | Asking { asking =
          { ask
          ; asked = Room { molt_trigger = Some (Compaction_epoch_advanced { epoch_id = 7 })
                         ; category_filter = None; _ }
          ; _ }; _ } -> ask
      | _ -> failf "%s left a requested compaction stranded: %s" why (state_text molting)
    in
    check bool "the issued question owns all held reasons" true
      (Masc.Pending_molt_lattice.is_bottom molting.pending_molt);
    let reading =
      Machine.decide place molting ~at:204.0 (room_ended ticket (Room_failed Raised))
    in
    check string "the outstanding head gets one new read" "the item with Memory" (asked_of reading);
    let parked =
      Machine.decide place reading ~at:205.0 (ended reading 3 (result (question place reading)))
    in
    check string "no second consolidation without another request" "no ask out" (asked_of parked)
  in
  run "all slots sized" (fun question -> No_answer { question; slots = sized Output_over_reserve });
  run "busy" (fun question -> No_answer { question; slots = [ fast, Silent Busy ] });
  run "failed" (fun _ -> Ask_failed Raised)
;;

let test_fits_none_triggers_per_category_chunked_molt () =
  let place = started_place () in
  let v = booted place ~lane:(declared [ fast ]) ~at:100.0 in
  let add_fact v ~at ~category claim =
    fst
      (write place v ~at
         (Direct.Remember { claim; category; basis = Types.Observed Types.Transcript }))
  in
  let v = add_fact v ~at:101.0 ~category:Types.Constraint "keep WAL mode enabled" in
  let v = add_fact v ~at:102.0 ~category:Types.Fact "server port is 8935" in
  let v = add_fact v ~at:103.0 ~category:Types.Lesson "batch tool reads in parallel" in
  (* Trigger a full-memory structural molt *)
  let molting =
    Machine.decide place v ~at:200.0 (compaction_molt 1)
  in
  let ask_num, q =
    match molting.state with
    | Asking { asking = { ask; asked = Room { category_filter = None; _ }; _ }; _ } ->
      ask, room_question molting
    | _ -> fail "expected unchunked molt Asking state"
  in
  (* Full-memory molt hits Fits_none (every slot refused Input_too_large) ->
     machine must immediately fall back to per-category chunked molt! *)
  let chunk1 =
    Machine.decide place molting ~at:201.0
      (room_ended ask_num (Room_not_answered { question = q; slots = sized Input_too_large }))
  in
  let ask1 =
    match chunk1.state with
    | Asking { asking = { ask; asked = Room { category_filter = Some Types.Constraint; _ }; _ }; _ } ->
      ask
    | _ -> fail "expected first chunked molt for Constraint category"
  in
  let interrupted =
    Machine.interrupted Before_follow ~before:molting ~taken:Masc.Pending_molt_lattice.bottom
      ~published:chunk1 Store.Store_unwritable
  in
  check bool "a chunk transition cannot replay the issued full epoch" true
    (Masc.Pending_molt_lattice.is_bottom interrupted.pending_molt);
  check bool "remaining categories queued in pending_molt_categories" true
    (match chunk1.pending_molt_categories with
     | Some (Some (Masc.Librarian_lifecycle.Compaction_epoch_advanced { epoch_id = 1 }), [ Types.Fact; Types.Lesson ]) ->
       true
     | _ -> false);
  (* Answer chunk 1 -> automatically advances to chunk 2 (Fact) *)
  let chunk2 =
    Machine.decide place chunk1 ~at:202.0
      (room_ended ask1 (room_answered (room_question chunk1) []))
  in
  let ask2 =
    match chunk2.state with
    | Asking { asking = { ask; asked = Room { category_filter = Some Types.Fact; _ }; _ }; _ } ->
      ask
    | _ -> fail "expected second chunked molt for Fact category"
  in
  (* Even if chunk 2 ALSO hits Fits_none, it must NOT re-expand infinitely; it advances to chunk 3 (Lesson) *)
  let chunk3 =
    Machine.decide place chunk2 ~at:203.0
      (room_ended ask2
         (Room_not_answered { question = room_question chunk2; slots = sized Input_too_large }))
  in
  let ask3 =
    match chunk3.state with
    | Asking { asking = { ask; asked = Room { category_filter = Some Types.Lesson; _ }; _ }; _ } ->
      ask
    | _ -> fail "expected third chunked molt for Lesson category"
  in
  check bool "pending_molt_categories empty once final chunk dispatched" true
    (Option.is_none chunk3.pending_molt_categories);
  (* Answer chunk 3 -> returns cleanly to Idle (no spin, not trapped in Refused_at_bottom) *)
  let done_state =
    Machine.decide place chunk3 ~at:204.0
      (room_ended ask3 (room_answered (room_question chunk3) []))
  in
  match done_state.state with
  | Idle _ -> ()
  | _ -> failf "expected Idle after draining all chunked molt categories, got %s" (state_text done_state)
;;

let check_redaction ~external_config =
  let base_path = Filename.temp_dir "lib-machine-sec-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let keepers_dir =
    Filename.concat
      (Filename.concat (Common.masc_dir_from_base_path ~base_path) "config")
      "keepers"
  in
  Fs_compat.mkdir_p keepers_dir;
  let redaction_dir =
    Filename.concat (Filename.concat (Common.masc_dir_from_base_path ~base_path) "ssh") "redaction"
  in
  Fs_compat.mkdir_p redaction_dir;
  let opaque_secret = "OPAQUE_LIBRARIAN_TOKEN_77889900" in
  ignore
    (Fs_compat.save_file_atomic
       (Filename.concat redaction_dir (keeper_id ^ ".token"))
       opaque_secret
     : (unit, string) result);
  let place : Machine.place =
    { memory_dir = (if external_config then Filename.concat base_path "external-config" else keepers_dir)
    ; turns_dir = Filename.concat (Common.masc_dir_from_base_path ~base_path) "turns"
    ; keeper_id
    }
  in
  Fs_compat.mkdir_p place.memory_dir;
  Fs_compat.mkdir_p place.turns_dir;
  let (_ : int) =
    append place ~at_end:0 (Turn_log.Log_started { id = turn_log; at = 50.0; mark = mark 0 })
  in
  let v = booted place ~lane:(declared [ fast ]) ~at:100.0 in
  let v =
    fst
      (write place v ~at:101.0
         (Direct.Remember
            { claim = "deploy credential noted"
            ; category = Types.Fact
            ; basis = Types.Observed Types.Transcript
            }))
  in
  let molting =
    Machine.decide place v ~at:110.0 (compaction_molt 1)
  in
  let ask_num =
    match molting.state with
    | Asking { asking = { ask; _ }; _ } -> ask
    | _ -> fail "expected Asking for molt"
  in
  let q = room_question molting in
  let promo_op =
    Answer.Promote_to_world
      { refs = [ "m1" ]; replaces = []
      ; scope = "workspace"
      ; claim = "shared config uses " ^ opaque_secret
      ; category = Types.Validated_approach
      ; facets = [ "ops" ]
      }
  in
  let after_promo =
    Machine.decide place molting ~at:111.0 (room_ended ask_num (room_answered q [ promo_op ]))
  in
  let store_after =
    match after_promo.state with
    | Idle { store; _ } -> store
    | _ -> failf "expected Idle after promotion molt, got %s" (state_text after_promo)
  in
  (match Store.last_promotions store_after with
   | Some (_seq, [ promo ]) ->
     check bool "opaque per-keeper secret stripped from Promote_to_world claim" false
       (String_util.contains_substring promo.claim opaque_secret);
     check bool "[REDACTED] marker present in Promote_to_world claim" true
       (String_util.contains_substring promo.claim "[REDACTED]")
   | Some (_, promos) -> failf "expected 1 promotion, got %d" (List.length promos)
   | None -> fail "expected committed promotion with redacted opaque secret")
;;

let test_redaction () =
  check_redaction ~external_config:false;
  check_redaction ~external_config:true
;;

let test_pending_molt_categories_reset () =
  let p2 = started_place () in
  let v2 = booted p2 ~lane:(declared [ fast ]) ~at:100.0 in
  let add_f v ~at ~category claim =
    fst
      (write p2 v ~at
         (Direct.Remember { claim; category; basis = Types.Observed Types.Transcript }))
  in
  let v2 = add_f v2 ~at:101.0 ~category:Types.Constraint "rule-a" in
  let v2 = add_f v2 ~at:102.0 ~category:Types.Fact "fact-b" in
  let v2 = add_f v2 ~at:103.0 ~category:Types.Lesson "lesson-c" in
  let m2 = Machine.decide p2 v2 ~at:200.0 (compaction_molt 1) in
  let ask_m2 =
    match m2.state with
    | Asking { asking = { ask; _ }; _ } -> ask
    | _ -> fail "expected Asking"
  in
  let chunked =
    Machine.decide p2 m2 ~at:201.0
      (room_ended ask_m2
         (Room_not_answered { question = room_question m2; slots = sized Input_too_large }))
  in
  check bool "chunked molt populated pending_molt_categories" true
    (Option.is_some chunked.pending_molt_categories);
  (* (a) Pause via Declaration_changed None (Idle) then start a fresh full molt ->
         start_molt must clear stale pending_molt_categories! *)
  let ask_c1 =
    match chunked.state with
    | Asking { asking = { ask; _ }; _ } -> ask
    | _ -> fail "expected chunked Asking"
  in
  let paused = Machine.decide p2 chunked ~at:202.0 (Declaration_changed None) in
  let paused_idle =
    Machine.decide p2 paused ~at:203.0
      (room_ended ask_c1 (room_answered (room_question chunked) []))
  in
  let resumed_lane =
    Machine.decide p2 paused_idle ~at:204.0 (Declaration_changed (Some (declared [ fast ])))
  in
  (* Note: resuming lane while pending_molt_categories was present starts next chunk or
     a fresh start_molt from Stopped/Idle clears it. Test Stopped + adopt explicitly: *)
  let _ = resumed_lane in
  let diverged =
    Machine.decide p2 chunked ~at:205.0
      (room_ended ask_c1
         (Room_memory_diverged
            { expected = Digest.digest_of_bytes (file_bytes (snapshot_path p2))
            ; observed = Digest.digest_of_bytes (other_snapshot ())
            }))
  in
  check bool "Stopped transition clears pending_molt_categories" true
    (Option.is_none diverged.pending_molt_categories);
  (* Also verify start_molt clears pending_molt_categories directly when Idle with a stale queue *)
  let stale_idle =
    { paused_idle with
      lane = Some (declared [ fast ])
    ; pending_molt_categories = Some (None, [ Types.Lesson ])
    }
  in
  let fresh_molt =
    Machine.decide p2 stale_idle ~at:206.0 (compaction_molt 2)
  in
  check bool "start_molt clears stale pending_molt_categories" true
    (Option.is_none fresh_molt.pending_molt_categories);
  (* Also verify adopt clears any pending_molt_categories on Stopped *)
  let stale_stopped =
    { diverged with pending_molt_categories = Some (None, [ Types.Lesson ]) }
  in
  let adopted, adopt_act =
    Machine.adopt p2 stale_stopped ~at:207.0 ~by:"op-1"
      ~observed:(Digest.digest_of_bytes (file_bytes (snapshot_path p2)))
  in
  (match adopt_act with
   | Machine.Done -> ()
   | Machine.Not_done _ -> fail "expected adopt to succeed");
  check bool "adopt clears stale pending_molt_categories" true
    (Option.is_none adopted.pending_molt_categories)
;;

let suites =
  [ ( "boot"
    , [ test_case "opens or stops, and asks" `Quick test_boot
      ] )
  ; ( "chunked molt"
    , [ test_case "growth after a confirmed read and a new ticket" `Quick test_growth_after_confirmed_read
      ; test_case "aggregate growth on direct and read commits" `Quick test_combined_growth
      ; test_case "growth expires before delivery" `Quick test_growth_expires_before_delivery
      ; test_case "commit through mailbox handover" `Quick test_commit_through_mailbox_handover
      ; test_case "dispatch after a growing read" `Quick test_dispatch_after_read_growth
      ; test_case "compaction after a cut" `Quick test_compaction_when_an_alone_read_loses_its_head
      ; test_case "compaction during a parked read" `Quick test_compaction_during_a_parked_read
      ; test_case "Fits_none falls back to per-category chunked molt without looping" `Quick
            test_fits_none_triggers_per_category_chunked_molt
      ; test_case "workspace redaction with local and external config" `Quick test_redaction
      ; test_case "pending categories reset" `Quick test_pending_molt_categories_reset
      ] )
  ]
