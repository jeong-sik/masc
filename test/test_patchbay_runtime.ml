(** Stage 2 live runtime unit tests for [Masc.Patchbay_runtime]. *)

module Patchbay_runtime = Masc.Patchbay_runtime
module Workspace = Masc.Workspace

let temp_dir () =
  let dir = Filename.temp_file "test_patchbay_runtime_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  let rec rm path =
    if Sys.file_exists path then
      if Sys.is_directory path then begin
        Array.iter (fun name -> rm (Filename.concat path name)) (Sys.readdir path);
        Unix.rmdir path
      end else
        Unix.unlink path
  in
  try rm dir with _ -> ()

let rec mkdir_p path =
  if path = "" || path = "/" || path = "." then ()
  else if Sys.file_exists path then ()
  else begin
    mkdir_p (Filename.dirname path);
    try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let write_raw path content =
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun oc -> output_string oc content)

let read_raw path =
  In_channel.with_open_bin path In_channel.input_all

let with_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      let config_root =
        Config_dir_resolver.config_root_path_for_base_path ~base_path
      in
      f ~base_path ~config_root ~config)

let json_member key = function
  | `Assoc fields -> (
      match List.assoc_opt key fields with Some v -> v | None -> `Null)
  | other ->
      Alcotest.failf "expected JSON object for %S, got %s" key
        (Yojson.Safe.to_string other)

let json_string = function
  | `String s -> s
  | other ->
      Alcotest.failf "expected JSON string, got %s"
        (Yojson.Safe.to_string other)

let json_list = function
  | `List items -> items
  | other ->
      Alcotest.failf "expected JSON list, got %s" (Yojson.Safe.to_string other)

let read_schedules config =
  match Schedule_store.read_state_result config with
  | Ok st -> st.schedules
  | Error err ->
      Alcotest.failf "Schedule_store.read_state_result failed: %s"
        (Schedule_store.read_error_to_string err)

let slug name =
  match Patchbay_first_class.validate_slug name with
  | Ok slug -> slug
  | Error err -> Alcotest.fail err

(* Write a state whose group inbox holds one item, made the way routing makes
   it: a [review-loop] cable sends submitted Tasks to the group, leaves the
   sender out, and finds no member idle. *)
let seed_queued_item ~state_path ~group_id ~members
    (envelope : Patchbay_signal.trigger_envelope) =
  let patch =
    match
      Patchbay_toml.parse_toml ~id:"review-loop"
        (Printf.sprintf
           "[patch]\nname = \"Review Loop\"\ndescription = \"\"\n\
            enabled = true\noperator_authority = false\n\n\
            [[cables]]\nid = \"c-rev\"\n\
            from = \"domain:tasks.out.task_submitted\"\n\
            to = \"group:%s.in.dispatch_one\"\nwake = \"now\"\n\
            when = \"any\"\nexclude_actor = true\n"
           group_id)
    with
    | Ok patch -> patch
    | Error err -> Alcotest.fail (Patchbay_toml.parse_error_to_string err)
  in
  let roster : Patchbay_engine.group_roster =
    {
      group_id = slug group_id;
      members =
        List.map (fun name -> (name, Patchbay_engine.Member_busy)) members;
    }
  in
  let state, effects =
    Patchbay_engine.step_trigger ~patches:[ patch ]
      ~eval_gate:(fun _ -> true)
      ~rosters:[ roster ]
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      ~wakes:(fun ~keeper_name:_ ~event_id:_ -> Patchbay_wake_guard.Wake_gone)
      Patchbay_engine.empty_state envelope
  in
  (match effects with
  | [ Patchbay_engine.Enqueued_group_inbox _ ] -> ()
  | _ ->
      Alcotest.failf "the seed queued no item (%d effects)"
        (List.length effects));
  write_raw state_path
    (Yojson.Safe.to_string (Patchbay_engine.state_to_yojson state))

let submitted ~event_id ~subject_key ~actor : Patchbay_signal.trigger_envelope =
  {
    event_id;
    source = Patchbay_first_class.Mod_tasks;
    subject_key;
    fact = Patchbay_signal.Task_submitted;
    refs = [];
    actor = Some actor;
  }

module Keepalive = Env_config_keeper.KeeperKeepalive
module Signal = Masc.Keeper_keepalive_signal

(* Sets the tick length for [f] and puts the default back, so a later test
   reads the runtime.toml again. *)
let with_turn_tick tick f =
  let param = Masc.Runtime_settings.keeper_turn_tick_sec in
  Fun.protect
    ~finally:(fun () -> Runtime_params.clear param)
    (fun () ->
       (match Runtime_params.set param tick with
        | Ok () -> ()
        | Error detail -> Alcotest.failf "the turn tick was refused: %s" detail);
       f ())
;;

let test_turn_tick_boundary_and_carry_path () =
  (* An at_tick wake is due at the receiving Keeper's next tick boundary on
     the tick the setting names, and at once when the tick is off. *)
  with_turn_tick (Keepalive.Every 60.0) (fun () ->
      let boundary = Signal.next_turn_tick ~now:601.5 ~keeper_name:"beta" in
      Alcotest.(check bool) "sixty second tick: the boundary is after now"
        true (boundary > 601.5);
      Alcotest.(check bool) "sixty second tick: the boundary is within sixty seconds"
        true (boundary <= 661.5);
      let offset = Signal.stagger_offset_sec ~keeper_name:"beta" ~tick_interval_sec:60.0 in
      Alcotest.(check (float 0.001))
        "sixty second tick: the boundary is a whole number of ticks past the offset"
        0.0 (Float.rem (boundary -. offset) 60.0));
  with_turn_tick Keepalive.Off (fun () ->
      Alcotest.(check (float 0.001)) "no tick: the wake is due now" 601.5
        (Signal.next_turn_tick ~now:601.5 ~keeper_name:"beta"));
  (match
     Patchbay_runtime.carry_file_path ~config_root:"/tmp/cfg"
       ~keeper_name:"../escape"
   with
  | Error _ -> ()
  | Ok p -> Alcotest.failf "expected traversal rejection, got %s" p);
  match
    Patchbay_runtime.carry_file_path ~config_root:"/tmp/cfg"
      ~keeper_name:"alpha"
  with
  | Ok p ->
      Alcotest.(check string)
        "valid carry path" "/tmp/cfg/patchbay-carry/alpha.json" p
  | Error err -> Alcotest.fail err

let test_emit_trigger_wake_modes_and_persistence () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let patch_path = Filename.concat (Filename.concat config_root "patches") "wakes.toml" in
  write_raw patch_path
    "[patch]\nname = \"Wake Modes\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-now\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:alpha.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n\n\
     [[cables]]\nid = \"c-tick\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:beta.in.inbox\"\nwake = \"at_tick\"\nwhen = \"any\"\n\
     exclude_actor = false\n\n\
     [[cables]]\nid = \"c-carry\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:gamma.in.inbox\"\nwake = \"carry\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  let now = 1_700_000_050.0 in
  let env : Patchbay_signal.trigger_envelope =
    {
      event_id = "ev-wake-1";
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "task-42";
      fact = Patchbay_signal.Task_submitted;
      refs =
        [
          {
            Patchbay_first_class.kind = Patchbay_first_class.Task_ref;
            id = "task-42";
            revision_digest = "rev-1";
          };
        ];
      actor = Some "submitter";
    }
  in
  let effects =
    match Patchbay_runtime.emit_trigger ~config ~now env with
    | Ok effs -> effs
    | Error err -> Alcotest.failf "emit_trigger failed: %s" err
  in
  Alcotest.(check int) "3 Wake_keeper effects dispatched" 3 (List.length effects);
  (* Durable patchbay-state.json exists and records cable_last_activity with now_unix. *)
  let state_path = Patchbay_runtime.state_file_path ~config_root in
  Alcotest.(check bool) "state file created" true (Sys.file_exists state_path);
  let persisted =
    match Patchbay_engine.state_of_yojson (Yojson.Safe.from_string (read_raw state_path)) with
    | Ok st -> st
    | Error err -> Alcotest.failf "state_of_yojson failed: %s" err
  in
  (match
     Patchbay_engine.cable_last_activity persisted ~patch_id:"wakes"
       ~cable_id:"c-now"
   with
  | Some (subj, _digest, Some fired_at) ->
      Alcotest.(check string) "activity subject" "task-42" subj;
      Alcotest.(check (float 0.001)) "activity fired_at" now fired_at
  | Some (_, _, None) -> Alcotest.fail "expected Some fired_at"
  | None -> Alcotest.fail "expected cable_last_activity for c-now");
  (* Only Wake_now and Wake_at_tick create durable schedules (Wake_carry does not). *)
  let schedules = read_schedules config in
  Alcotest.(check int) "2 schedules created (no schedule for Wake_carry)" 2
    (List.length schedules);
  let due_times =
    List.map (fun (r : Schedule_domain.schedule_request) -> r.due_at) schedules
    |> List.sort Float.compare
  in
  let expected_tick = Signal.next_turn_tick ~now ~keeper_name:"beta" in
  (* The shipped tick is 300 seconds, so the wake is within one tick. *)
  Alcotest.(check bool) "the at_tick wake is after now" true (expected_tick > now);
  (match Runtime_params.get Masc.Runtime_settings.keeper_turn_tick_sec with
   | Keepalive.Every seconds ->
       Alcotest.(check bool) "the at_tick wake is within one tick" true
         (expected_tick <= now +. seconds)
   | Keepalive.Off -> Alcotest.fail "the shipped tick is 300 seconds, not off");
  Alcotest.(check (list (float 0.001)))
    "Wake_now = now, Wake_at_tick = the Keeper's next tick boundary"
    [ now; expected_tick ] due_times;
  List.iter
    (fun (r : Schedule_domain.schedule_request) ->
      Alcotest.(check bool)
        "source is System_request" true
        (r.source = Schedule_domain.System_request);
      Alcotest.(check bool)
        "recurrence is One_shot" true
        (r.recurrence = Schedule_domain.One_shot))
    schedules;
  (* Wake_carry wrote durable receipt under patchbay-carry/gamma.json. *)
  let carry_path =
    match Patchbay_runtime.carry_file_path ~config_root ~keeper_name:"gamma" with
    | Ok p -> p
    | Error err -> Alcotest.fail err
  in
  Alcotest.(check bool) "carry file created" true (Sys.file_exists carry_path);
  let carry_doc = Yojson.Safe.from_string (read_raw carry_path) in
  let items = json_list (json_member "items" carry_doc) in
  Alcotest.(check int) "1 carry item persisted" 1 (List.length items);
  Alcotest.(check string)
    "carry item cable_id" "c-carry"
    (json_string (json_member "cable_id" (List.hd items)))

(* Carry: a receipt rides the target Keeper's next turn context and never
   makes a turn or a schedule (stages RFC §7.7). *)

module Audit = Masc.Keeper_transition_audit

let carry_cable ~id ~from ~to_ =
  Printf.sprintf
    "[[cables]]\nid = \"%s\"\nfrom = \"%s\"\nto = \"%s\"\nwake = \"carry\"\n\
     when = \"any\"\nexclude_actor = false\n"
    id from to_

let write_carry_patch ~config_root ~name cables =
  write_raw
    (Filename.concat (Filename.concat config_root "patches") (name ^ ".toml"))
    ("[patch]\nname = \"" ^ name
   ^ "\"\ndescription = \"\"\nenabled = true\noperator_authority = false\n\n"
    ^ String.concat "\n" cables)

let task_carry_cable =
  carry_cable ~id:"c-carry" ~from:"domain:tasks.out.task_submitted"
    ~to_:"keeper:gamma.in.inbox"

let task_submitted ~event_id ~task_id : Patchbay_signal.trigger_envelope =
  {
    event_id;
    source = Patchbay_first_class.Mod_tasks;
    subject_key = task_id;
    fact = Patchbay_signal.Task_submitted;
    refs =
      [
        {
          Patchbay_first_class.kind = Patchbay_first_class.Task_ref;
          id = task_id;
          revision_digest = "rev-1";
        };
      ];
    actor = Some "submitter";
  }

let emit ~config ~now envelope =
  match Patchbay_runtime.emit_trigger ~config ~now envelope with
  | Ok (_ : Patchbay_engine.dispatched_effect list) -> ()
  | Error err -> Alcotest.failf "emit_trigger failed: %s" err

(* The line a Keeper reads for a task "submitter" submitted. *)
let task_line task_id =
  Printf.sprintf "- Task %s was submitted for verification by submitter."
    task_id

(* The lines of a carry block, without its heading. *)
let carry_lines = function
  | None -> []
  | Some block -> (
      match String.split_on_char '\n' block with
      | "--- Since your last turn ---" :: lines -> lines
      | _ -> Alcotest.failf "carry block without its heading: %S" block)

let read_carry_items path =
  match Yojson.Safe.from_string (read_raw path) |> json_member "items" with
  | `List items -> items
  | other ->
      Alcotest.failf "expected carry items array, got %s"
        (Yojson.Safe.to_string other)

let carry_path ~config_root keeper_name =
  match Patchbay_runtime.carry_file_path ~config_root ~keeper_name with
  | Ok path -> path
  | Error err -> Alcotest.fail err

(* The cable and event ids of [keeper_name]'s pending receipts, in recorded
   order. The Keeper's text names neither; the receipt keeps both. *)
let pending_receipt_ids ~config_root keeper_name =
  read_carry_items (carry_path ~config_root keeper_name)
  |> List.filter (fun item -> json_member "consumed_at" item = `Null)
  |> List.map (fun item ->
         ( json_string (json_member "cable_id" item),
           json_string (json_member "event_id" item) ))

let check_receipt_ids label expected ids =
  Alcotest.(check (list (pair string string))) label expected ids

(* A receipt as [Patchbay_runtime] writes one, on cable [c-every]. Its source
   is not read for the Keeper's text. *)
let receipt ~event_id ~fact ~subject ~refs ~actor : Yojson.Safe.t =
  `Assoc
    [ ("cable_id", `String "c-every")
    ; ("event_id", `String event_id)
    ; ("source", `String "domain:tasks")
    ; ("subject_key", `String subject)
    ; ("fact", `String fact)
    ; ("revision_digest", `String "rev")
    ; ( "refs"
      , `List
          (List.map
             (fun (kind, id) ->
               `Assoc
                 [ ( "kind"
                   , `String
                       (Patchbay_first_class.payload_ref_kind_to_string kind) )
                 ; ("id", `String id)
                 ; ("revision_digest", `String "rev")
                 ])
             refs) )
    ; ("actor", match actor with Some actor -> `String actor | None -> `Null)
    ; ("recorded_at", `Float 1_700_000_100.0)
    ]

let write_receipts ~config_root keeper_name receipts =
  write_raw
    (carry_path ~config_root keeper_name)
    (Yojson.Safe.to_string
       (`Assoc
          [ ("version", `Int 1)
          ; ("keeper_name", `String keeper_name)
          ; ("items", `List receipts)
          ]))

(* The ref of a turn of [keeper_name]: the Keeper's trace and the turn's
   number, as the turn paths build it. *)
let turn_ref keeper_name =
  Ids.Turn_ref.make ~trace_id:("trace-" ^ keeper_name) ~absolute_turn:1

(* A turn of [keeper_name] starting: what it carries, and its pointer lines. *)
let start ~config keeper_name =
  let started, block =
    Patchbay_runtime.on_keeper_turn_started ~config ~keeper_name
      ~turn:(turn_ref keeper_name)
  in
  (started, carry_lines block)

(* The pointer lines a turn starting now would carry. *)
let pending_lines ~config keeper_name = snd (start ~config keeper_name)

let finish ~config keeper_name outcome started =
  Patchbay_runtime.on_keeper_turn_finished ~config ~keeper_name
    ~started:(Some started) ~outcome

let check_lines label expected lines =
  Alcotest.(check (list string)) label expected lines

let schedule_count config = List.length (read_schedules config)

(* Runs [f] with the runtime installed for [config] and an Eio root switch, so
   a finished turn's routing runs, and returns once that routing finished.
   Puts back the Eio context, and the hooks as [install] left them: the
   runtime stays installed for the rest of this executable. *)
let with_installed_runtime ~config f =
  let eio_snap = Eio_context.snapshot_state () in
  let saved_task = ref None in
  let saved_verdict = ref None in
  Fun.protect
    ~finally:(fun () ->
      Eio_context.restore_state eio_snap;
      Option.iter
        (Atomic.set Workspace_hooks.observe_task_transition_fn)
        !saved_task;
      Option.iter
        (Atomic.set Workspace_hooks.verification_notify_verdict_fn)
        !saved_verdict)
    (fun () ->
      Patchbay_runtime.register_active_config config;
      Patchbay_runtime.install ();
      saved_task := Some (Atomic.get Workspace_hooks.observe_task_transition_fn);
      saved_verdict :=
        Some (Atomic.get Workspace_hooks.verification_notify_verdict_fn);
      Eio.Switch.run (fun sw ->
          Eio_context.set_switch sw;
          f ()))

(* Recorded-at times for these tests. *)
let t0 = 1_700_000_100.0

(* Four events reach the Keeper before it turns. None of them makes a turn or
   a schedule. The one next turn carries all four, in arrival order, and a
   turn that did its work consumes them as it finishes. The settle runs on the
   finishing turn's fiber, so it needs no patchbay routing running: this test
   sets no root switch. *)
let test_carry_receipts_ride_one_turn () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"carry" [ task_carry_cable ];
  let tasks = [ "task-1"; "task-2"; "task-3"; "task-4" ] in
  List.iteri
    (fun i task_id ->
      emit ~config ~now:(t0 +. float_of_int i)
        (task_submitted ~event_id:(Printf.sprintf "ev-%d" (i + 1)) ~task_id))
    tasks;
  Alcotest.(check int) "carry makes no schedule" 0 (schedule_count config);
  let turn, lines = start ~config "gamma" in
  check_lines "the next turn carries all four, in order"
    (List.map task_line tasks) lines;
  check_receipt_ids "the receipts keep the cable and event ids"
    (List.mapi (fun i _ -> ("c-carry", Printf.sprintf "ev-%d" (i + 1))) tasks)
    (pending_receipt_ids ~config_root "gamma");
  finish ~config "gamma" (Some Audit.Turn_substantive) turn;
  check_lines "the finished turn consumed all four" []
    (pending_lines ~config "gamma");
  Alcotest.(check int) "settling makes no schedule" 0 (schedule_count config)

(* A turn that rested on a provider limit did not do the work, nor did a
   deferred turn or one with no outcome. The receipt waits, and the next turn
   carries it once. *)
let test_carry_rested_turn_leaves_the_receipt () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"carry" [ task_carry_cable ];
  emit ~config ~now:t0 (task_submitted ~event_id:"ev-1" ~task_id:"task-1");
  List.iter
    (fun (label, outcome) ->
      let turn, _ = start ~config "gamma" in
      finish ~config "gamma" outcome turn;
      check_lines label
        [ task_line "task-1" ]
        (pending_lines ~config "gamma"))
    [
      ("a rested turn leaves it for the next turn once", Some Audit.Turn_rested);
      ("a deferred turn leaves it", Some Audit.Turn_deferred);
      ("a turn with no outcome leaves it", None);
    ];
  let next, _ = start ~config "gamma" in
  finish ~config "gamma" (Some Audit.Turn_substantive) next;
  check_lines "the turn that did the work consumes it" []
    (pending_lines ~config "gamma")

(* After a failed turn the receipt rides the next turn exactly once, and once
   that turn consumes it, it does not come back. *)
let test_carry_failed_turn_rides_again_once () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"carry" [ task_carry_cable ];
  emit ~config ~now:t0 (task_submitted ~event_id:"ev-1" ~task_id:"task-1");
  let failed, _ = start ~config "gamma" in
  finish ~config "gamma" (Some Audit.Turn_failed) failed;
  let next, lines = start ~config "gamma" in
  check_lines "the next turn carries it once"
    [ task_line "task-1" ]
    lines;
  finish ~config "gamma" (Some Audit.Turn_substantive) next;
  check_lines "a consumed receipt does not ride again" []
    (pending_lines ~config "gamma");
  (* Without engine state the engine routes the same event again. The carry
     file still holds the consumed receipt, so it is not recorded twice. *)
  Sys.remove (Patchbay_runtime.state_file_path ~config_root);
  emit ~config ~now:(t0 +. 2.0)
    (task_submitted ~event_id:"ev-1" ~task_id:"task-1");
  check_lines "routing the same event again adds no receipt" []
    (pending_lines ~config "gamma")

(* Which receipts a turn carried lives only in that turn's memory. A restart
   drops the turn before it finishes, which leaves what this test leaves: a
   started turn that never finishes. The receipt is still pending, and the
   first turn after the restart carries it. *)
let test_carry_unsettled_turn_leaves_the_receipt () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"carry" [ task_carry_cable ];
  emit ~config ~now:t0 (task_submitted ~event_id:"ev-1" ~task_id:"task-1");
  let (_cut_off : Patchbay_runtime.started_turn), (_ : string list) =
    start ~config "gamma"
  in
  let after_restart, lines = start ~config "gamma" in
  check_lines "the first turn after the restart carries it"
    [ task_line "task-1" ] lines;
  finish ~config "gamma" (Some Audit.Turn_substantive) after_restart;
  check_lines "that turn consumes it" [] (pending_lines ~config "gamma")

(* A carry cable from a Keeper's own turn_closed back to its inbox. Finishing
   the turn settles what the turn carried and records one receipt for the
   next turn, and makes no turn: no schedule. *)
let test_carry_turn_closed_to_self_makes_no_turn () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"self"
    [
      task_carry_cable;
      carry_cable ~id:"c-self" ~from:"keeper:gamma.out.turn_closed"
        ~to_:"keeper:gamma.in.inbox";
    ];
  emit ~config ~now:t0 (task_submitted ~event_id:"ev-1" ~task_id:"task-1");
  let turn, _ = start ~config "gamma" in
  (* The settle runs before [on_keeper_turn_finished] returns. *)
  with_installed_runtime ~config (fun () ->
      finish ~config "gamma" (Some Audit.Turn_substantive) turn);
  Alcotest.(check int) "finishing the turn makes no schedule" 0
    (schedule_count config);
  check_lines "only the turn_closed receipt waits for the next turn"
    [ "- gamma finished a turn. Check whether there is work for you." ]
    (pending_lines ~config "gamma");
  check_receipt_ids "its receipt names the event by the turn's ref"
    [ ("c-self", "trace-gamma#1") ]
    (pending_receipt_ids ~config_root "gamma")

(* A turn that ended before it built its first request passed no ref, so its
   turn_closed event gets a minted id. *)
let test_turn_closed_before_the_first_request_gets_a_minted_id () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"self"
    [
      carry_cable ~id:"c-self" ~from:"keeper:gamma.out.turn_closed"
        ~to_:"keeper:gamma.in.inbox";
    ];
  with_installed_runtime ~config (fun () ->
      Patchbay_runtime.on_keeper_turn_finished ~config ~keeper_name:"gamma"
        ~started:None ~outcome:None);
  check_lines "the Keeper reads that the turn finished"
    [ "- gamma finished a turn. Check whether there is work for you." ]
    (pending_lines ~config "gamma");
  let minted = Printf.sprintf "pb-%s-turn-" Patchbay_runtime.boot_nonce in
  match pending_receipt_ids ~config_root "gamma" with
  | [ ("c-self", event_id) ] ->
      Alcotest.(check bool) "the turn_closed event has a minted id" true
        (String.starts_with ~prefix:minted event_id)
  | ids ->
      Alcotest.failf "expected only the turn_closed receipt, got %d"
        (List.length ids)

(* A verification is answered once, so the verdict event is named by the
   verification's id. *)
let test_verdict_event_is_named_by_its_verification () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"verdict"
    [
      carry_cable ~id:"c-verdict" ~from:"domain:verifier.out.verdict_approved"
        ~to_:"keeper:lead.in.inbox";
    ];
  with_installed_runtime ~config (fun () ->
      (Atomic.get Workspace_hooks.verification_notify_verdict_fn)
        config ~task_id:"task-v1" ~producer:"builder-a"
        ~authority:(Masc_domain.System_llm_agent { agent_run_id = "judge-9" })
        ~verification_id:"vrf-1" ~decision:(`Approve "shipped"));
  check_lines "the lead reads which task was approved, and by whom"
    [ "- Task task-v1 was approved in verification by judge-9." ]
    (pending_lines ~config "lead");
  check_receipt_ids "the verdict's receipt names the verification"
    [ ("c-verdict", "vrf-1") ]
    (pending_receipt_ids ~config_root "lead")

(* A wake's title and message and a carry line come from one renderer: the
   Keeper woken for a group member's task submission and the Keeper that
   carries it read the same sentence, which names the task, what happened to
   it and who did it. *)
let test_wake_and_carry_read_one_event_the_same () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  write_raw
    (Filename.concat (Filename.concat config_root "groups") "builders.toml")
    "[group]\nname = \"Builders\"\ndescription = \"\"\ninstructions = \"\"\n\
     goals = []\n";
  write_raw (Filename.concat keepers_dir "builder-a.toml")
    "[keeper]\nname = \"builder-a\"\ngroup = \"builders\"\ninstructions = \"build\"\n";
  write_carry_patch ~config_root ~name:"heard"
    [
      "[[cables]]\nid = \"c-wake\"\nfrom = \"group:builders.out.task_submitted\"\n\
       to = \"keeper:reviewer.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
       exclude_actor = false\n";
      carry_cable ~id:"c-carry" ~from:"group:builders.out.task_submitted"
        ~to_:"keeper:lead.in.inbox";
    ];
  with_installed_runtime ~config (fun () ->
      (Atomic.get Workspace_hooks.observe_task_transition_fn)
        config ~agent_name:"builder-a" ~task_id:"task-g1"
        ~transition:Masc_domain.Submit_for_verification
        ~details:(`Assoc [ ("notes", `String "ship") ]));
  let wake_body =
    match read_schedules config with
    | [ (schedule : Schedule_domain.schedule_request) ] ->
        Schedule_domain.payload_to_yojson schedule.payload |> json_member "body"
    | schedules ->
        Alcotest.failf "expected one wake, got %d" (List.length schedules)
  in
  let sentence = "Task task-g1 was submitted for verification by builder-a." in
  Alcotest.(check string) "the wake's title names the task" "Task task-g1"
    (json_string (json_member "title" wake_body));
  Alcotest.(check string) "the wake's message says what happened and who"
    sentence
    (json_string (json_member "message" wake_body));
  check_lines "the carry line reads the same sentence" [ "- " ^ sentence ]
    (pending_lines ~config "lead")

module S = Patchbay_signal
module FC = Patchbay_first_class

(* Every fact as a Keeper reads it, from a receipt the runtime wrote: the
   Work it is about, what happened and who did it. A Task or Goal change says
   what changed; any other event says what happened and asks the Keeper to
   look for work. The Work is the Task or Goal a ref names, else the event's
   subject as it is. Each receipt's fact is the label
   [Patchbay_signal.trigger_fact_to_string] writes, so every label also reads
   back here. *)
let test_every_fact_reads_as_work () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let look = " Check whether there is work for you." in
  let task = [ (FC.Task_ref, "task-1") ] in
  let cases =
    [ (S.Task_submitted, "task-1", task, Some "ana",
       "Task task-1 was submitted for verification by ana.")
    ; (S.Task_submitted, "task-9", [], Some "ana",
       "task-9 was submitted for verification by ana.")
    ; (S.Task_transitioned S.Task_claimed, "task-1", task, Some "ana",
       "Task task-1 was claimed by ana.")
    ; (S.Task_transitioned S.Task_started, "task-1", task, Some "ana",
       "Task task-1 was started by ana.")
    ; (S.Task_transitioned S.Task_done, "task-1", task, Some "ana",
       "Task task-1 was marked done by ana.")
    ; (S.Task_transitioned S.Task_cancelled, "task-1", task, None,
       "Task task-1 was cancelled.")
    ; (S.Task_transitioned S.Task_released, "task-1", task, Some "ana",
       "Task task-1 was released back to todo by ana.")
    ; (S.Verification_verdict { verdict = S.Verdict_approved; producer = Some "ana" },
       "task-1", [ (FC.Task_ref, "task-1"); (FC.Verification_ref, "vrf-1") ],
       Some "judge", "Task task-1 was approved in verification by judge.")
    ; (S.Verification_verdict { verdict = S.Verdict_rejected; producer = None },
       "task-1", [ (FC.Task_ref, "task-1"); (FC.Verification_ref, "vrf-2") ],
       Some "judge", "Task task-1 was rejected in verification by judge.")
    ]
    @ List.map
        (fun (phase, words) ->
          (S.Goal_phase_changed phase, "goal-1", [ (FC.Goal_ref, "goal-1") ],
           Some "ana", "Goal goal-1 moved to " ^ words ^ " by ana."))
        [ (S.Goal_executing, "executing")
        ; (S.Goal_verifying, "verifying")
        ; (S.Goal_awaiting_confirmation, "awaiting confirmation")
        ; (S.Goal_completed, "completed")
        ; (S.Goal_dropped, "dropped")
        ; (S.Goal_paused, "paused")
        ; (S.Goal_blocked, "blocked")
        ]
    @ [ (S.Turn_opened, "gamma", [], Some "gamma", "gamma started a turn." ^ look)
      ; (S.Turn_closed, "gamma", [], Some "gamma", "gamma finished a turn." ^ look)
      ; (S.Tool_called { tool_name = "masc_transition" }, "masc_transition", [],
         Some "ana", "A masc_transition call by ana started." ^ look)
      ; (S.Tool_succeeded { tool_name = "masc_transition" }, "masc_transition",
         [], Some "ana", "A masc_transition call by ana succeeded." ^ look)
      ; (S.Tool_failed { tool_name = "masc_transition" }, "masc_transition", [],
         None, "A masc_transition call failed." ^ look)
      ; (S.Artifact_published, "art-1", [ (FC.Artifact_ref, "art-1") ],
         Some "ana", "An artifact was published for art-1 by ana." ^ look)
      ; (S.Addon_output_committed { output_id = "summary" },
         "run-1/inst-1:summary", [ (FC.Addon_output_ref, "run-1/inst-1:summary") ],
         None, "Add-on output summary was updated." ^ look)
      ; (S.Addon_action_completed { action_id = "lint" }, "task-42",
         [ (FC.Addon_output_ref, "run-1/inst-1:act:lint") ], None,
         "Add-on action lint finished for task-42." ^ look)
      ; (S.Group_all_idle, "builders", [], None,
         "Every Keeper in group builders is idle." ^ look)
      ; (S.Group_all_idle, "builders",
         [ (FC.Task_ref, "task-2"); (FC.Goal_ref, "goal-1") ], None,
         "Every Keeper in group builders is idle. They were woken for Task \
          task-2, Goal goal-1." ^ look)
      ; (S.Patch_stalled, "task-1", task, Some "ana",
         "No progress on Task task-1 by ana." ^ look)
      ; (S.Barrier_released, "task-1", task @ [ (FC.Task_ref, "task-2") ],
         Some "ana", "Everything Task task-1 was waiting for has arrived." ^ look)
      ; (S.Quorum_settled, "q-1", [], None, "A quorum on q-1 was reached." ^ look)
      ]
  in
  write_receipts ~config_root "gamma"
    (List.mapi
       (fun i (fact, subject, refs, actor, _) ->
         receipt ~event_id:(Printf.sprintf "ev-%d" i)
           ~fact:(S.trigger_fact_to_string fact) ~subject ~refs ~actor)
       cases);
  check_lines "each receipt reads as its sentence, in recorded order"
    (List.map (fun (_, _, _, _, sentence) -> "- " ^ sentence) cases)
    (pending_lines ~config "gamma")

(* A receipt that does not read back, here a fact no label names, is left out
   of the Keeper's text. The turn does not consume it, so it stays pending,
   while the readable receipt rides and is consumed. *)
let test_carry_unreadable_receipt_is_left_out () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let receipt_for ~event_id ~fact =
    receipt ~event_id ~fact ~subject:"task-1" ~refs:[ (FC.Task_ref, "task-1") ]
      ~actor:(Some "submitter")
  in
  write_receipts ~config_root "gamma"
    [ receipt_for ~event_id:"ev-0" ~fact:"task_teleported"
    ; receipt_for ~event_id:"ev-1" ~fact:"task_submitted"
    ];
  let turn, lines = start ~config "gamma" in
  check_lines "only the readable receipt rides" [ task_line "task-1" ] lines;
  finish ~config "gamma" (Some Audit.Turn_substantive) turn;
  check_receipt_ids "the unreadable receipt still waits"
    [ ("c-every", "ev-0") ]
    (pending_receipt_ids ~config_root "gamma")

(* A server always installs the patchbay. With no patch written, a Keeper
   turn's start and finish carry nothing, route nothing and write no
   patchbay file. *)
let test_installed_runtime_without_patches_writes_nothing () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  with_installed_runtime ~config (fun () ->
      let turn, lines = start ~config "gamma" in
      check_lines "the turn carries nothing" [] lines;
      finish ~config "gamma" (Some Audit.Turn_substantive) turn);
  Alcotest.(check bool) "no patchbay state is written" false
    (Sys.file_exists (Patchbay_runtime.state_file_path ~config_root));
  Alcotest.(check bool) "no carry directory is made" false
    (Sys.file_exists (Filename.concat config_root "patchbay-carry"));
  Alcotest.(check int) "no wake is scheduled" 0 (schedule_count config)

(* A carry cable into a group's broadcast jack gives each member a receipt of
   its own. Each member's next turn carries it, and one member's turn
   consumes only that member's receipt. *)
let test_carry_group_broadcast_rides_each_member () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  write_raw
    (Filename.concat (Filename.concat config_root "groups") "builders.toml")
    "[group]\nname = \"Builders\"\ndescription = \"\"\ninstructions = \"\"\n\
     goals = []\n";
  List.iter
    (fun name ->
      write_raw
        (Filename.concat keepers_dir (name ^ ".toml"))
        ("[keeper]\nname = \"" ^ name
       ^ "\"\ngroup = \"builders\"\ninstructions = \"build\"\n"))
    [ "builder-a"; "builder-b" ];
  write_carry_patch ~config_root ~name:"broadcast"
    [
      carry_cable ~id:"c-all" ~from:"domain:tasks.out.task_submitted"
        ~to_:"group:builders.in.broadcast";
    ];
  emit ~config ~now:t0 (task_submitted ~event_id:"ev-1" ~task_id:"task-1");
  Alcotest.(check int) "a carry broadcast makes no schedule" 0
    (schedule_count config);
  let pointer = task_line "task-1" in
  let turn_a, lines_a = start ~config "builder-a" in
  check_lines "builder-a's next turn carries it" [ pointer ] lines_a;
  check_lines "builder-b's next turn carries it" [ pointer ]
    (pending_lines ~config "builder-b");
  finish ~config "builder-a" (Some Audit.Turn_substantive) turn_a;
  check_lines "builder-a's turn consumed its own receipt" []
    (pending_lines ~config "builder-a");
  check_lines "builder-b's receipt still waits for builder-b's turn" [ pointer ]
    (pending_lines ~config "builder-b")

(* A receipt recorded while a turn runs is not in that turn's context. The
   turn consumes only what it carried, so the newer receipt rides the next
   turn. *)
let test_carry_receipt_arriving_mid_turn_waits () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"carry" [ task_carry_cable ];
  emit ~config ~now:t0 (task_submitted ~event_id:"ev-1" ~task_id:"task-1");
  let turn, _ = start ~config "gamma" in
  emit ~config ~now:(t0 +. 1.0)
    (task_submitted ~event_id:"ev-2" ~task_id:"task-2");
  finish ~config "gamma" (Some Audit.Turn_substantive) turn;
  check_lines "the turn consumed only what it carried"
    [ task_line "task-2" ] (pending_lines ~config "gamma")

(* A Keeper with no carry file has nothing pending, and reading it makes no
   directory. A carry file that cannot be read carries nothing, and settling
   and routing refuse it instead of writing over it. *)
let test_carry_file_missing_or_unreadable () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  check_lines "no carry file: nothing pending" [] (pending_lines ~config "gamma");
  Alcotest.(check bool) "reading made no carry directory" false
    (Sys.file_exists (Filename.concat config_root "patchbay-carry"));
  write_carry_patch ~config_root ~name:"carry" [ task_carry_cable ];
  emit ~config ~now:t0 (task_submitted ~event_id:"ev-1" ~task_id:"task-1");
  let turn, lines = start ~config "gamma" in
  check_lines "the receipt is pending"
    [ task_line "task-1" ]
    lines;
  let path =
    match Patchbay_runtime.carry_file_path ~config_root ~keeper_name:"gamma" with
    | Ok path -> path
    | Error err -> Alcotest.fail err
  in
  let unreadable = "{\"items\": [" in
  write_raw path unreadable;
  check_lines "an unreadable file carries nothing" []
    (pending_lines ~config "gamma");
  finish ~config "gamma" (Some Audit.Turn_substantive) turn;
  emit ~config ~now:(t0 +. 1.0)
    (task_submitted ~event_id:"ev-2" ~task_id:"task-2");
  Alcotest.(check string) "neither settling nor routing wrote over it"
    unreadable (read_raw path)

let test_on_keeper_idle_drains_group_inbox () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let groups_dir = Filename.concat config_root "groups" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  write_raw (Filename.concat groups_dir "reviewers.toml")
    "[group]\nname = \"Reviewers\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n";
  write_raw (Filename.concat keepers_dir "rev-a.toml")
    "[keeper]\nname = \"rev-a\"\ngroup = \"reviewers\"\ninstructions = \"review\"\n";
  let state_path = Patchbay_runtime.state_file_path ~config_root in
  seed_queued_item ~state_path ~group_id:"reviewers" ~members:[ "rev-a" ]
    (submitted ~event_id:"ev-inbox-1" ~subject_key:"task-99" ~actor:"author-b");
  let now = 1_700_000_600.0 in
  Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
  let schedules = read_schedules config in
  Alcotest.(check int) "drained inbox item enqueues 1 wake" 1
    (List.length schedules);
  let gid =
    match Patchbay_first_class.validate_slug "reviewers" with
    | Ok g -> g
    | Error e -> Alcotest.fail e
  in
  let after_state =
    match Patchbay_engine.state_of_yojson (Yojson.Safe.from_string (read_raw state_path)) with
    | Ok st -> st
    | Error e -> Alcotest.fail e
  in
  Alcotest.(check int)
    "group inbox empty after drain" 0
    (List.length (Patchbay_engine.group_inbox after_state ~group_id:gid))

let test_corrupt_state_refused_without_overwrite () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let state_path = Patchbay_runtime.state_file_path ~config_root in
  let corrupt = "{corrupt-patchbay-state" in
  write_raw state_path corrupt;
  let env : Patchbay_signal.trigger_envelope =
    {
      event_id = "ev-corrupt";
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "task-1";
      fact = Patchbay_signal.Task_submitted;
      refs = [];
      actor = None;
    }
  in
  (* Fast path: with 0 enabled patches, emit_trigger skips locking/reading
     patchbay-state.json and returns Ok [] without touching the corrupt file. *)
  (match Patchbay_runtime.emit_trigger ~config ~now:1_700_000_100.0 env with
  | Ok [] -> ()
  | Ok (_ :: _) -> Alcotest.fail "expected empty effects with 0 enabled patches"
  | Error detail ->
      Alcotest.failf "expected fast-path Ok [] with 0 enabled patches, got %s"
        detail);
  Alcotest.(check string)
    "corrupt file untouched on fast path" corrupt (read_raw state_path);
  (* Once at least one enabled patch exists, corrupt state is refused without
     overwriting patchbay-state.json. *)
  let patch_path =
    Filename.concat (Filename.concat config_root "patches") "corrupt-check.toml"
  in
  write_raw patch_path
    "[patch]\nname = \"Corrupt Check\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n";
  (match Patchbay_runtime.emit_trigger ~config ~now:1_700_000_100.0 env with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected Error on corrupt patchbay-state.json");
  Alcotest.(check string) "corrupt file untouched" corrupt (read_raw state_path)

let test_concurrent_emit_trigger_fibers () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let patch_path =
    Filename.concat (Filename.concat config_root "patches") "concurrent.toml"
  in
  write_raw patch_path
    "[patch]\nname = \"Concurrent\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-conc\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:watcher.in.inbox\"\nwake = \"carry\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  let tasks =
    List.init 4 (fun i () ->
        let task_id = Printf.sprintf "task-conc-%d" i in
        let env : Patchbay_signal.trigger_envelope =
          {
            event_id = Printf.sprintf "ev-conc-%d" i;
            source = Patchbay_first_class.Mod_tasks;
            subject_key = task_id;
            fact = Patchbay_signal.Task_submitted;
            refs =
              [
                {
                  Patchbay_first_class.kind = Patchbay_first_class.Task_ref;
                  id = task_id;
                  revision_digest = "rev-1";
                };
              ];
            actor = Some "worker-1";
          }
        in
        match
          Patchbay_runtime.emit_trigger ~config
            ~now:(1_700_000_200.0 +. float_of_int i)
            env
        with
        | Ok (_ :: _) -> ()
        | Ok [] -> Alcotest.failf "expected dispatched effect for %s" task_id
        | Error detail ->
            Alcotest.failf "concurrent emit_trigger failed for %s: %s" task_id
              detail)
  in
  Eio.Fiber.all tasks;
  let carry_path =
    match
      Patchbay_runtime.carry_file_path ~config_root ~keeper_name:"watcher"
    with
    | Ok p -> p
    | Error e -> Alcotest.fail e
  in
  Alcotest.(check int)
    "all 4 concurrent carry receipts preserved without lost update" 4
    (List.length (read_carry_items carry_path))

let test_install_chains_prior_task_transition_hook () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let patch_path = Filename.concat (Filename.concat config_root "patches") "hook.toml" in
  write_raw patch_path
    "[patch]\nname = \"Hook\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-hook\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:watcher.in.inbox\"\nwake = \"carry\"\nwhen = \"any\"\n\
     exclude_actor = false\n\n\
     [[cables]]\nid = \"c-tool\"\nfrom = \"tool:demo_tool.out.succeeded\"\n\
     to = \"keeper:toolwatch.in.inbox\"\nwake = \"carry\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  let prior_calls = ref 0 in
  (* The hook [install] puts in place, built on a counting hook. Calling it
     directly checks the chaining whichever case installed first, and leaves
     the process-wide hooks as they are. *)
  let hook =
    Patchbay_runtime.chain_task_transition
      (fun _cfg ~agent_name:_ ~task_id:_ ~transition:_ ~details:_ ->
        incr prior_calls)
  in
  (* [install] chains once per process: a second call changes no hook and
     registers no second tool observer (one receipt per tool call below). *)
  Patchbay_runtime.register_active_config config;
  Patchbay_runtime.install ();
  let installed_hook = Atomic.get Workspace_hooks.observe_task_transition_fn in
  Patchbay_runtime.install ();
  Alcotest.(check bool) "a second install changes no hook" true
    (Atomic.get Workspace_hooks.observe_task_transition_fn == installed_hook);
  let details =
    `Assoc
      [ ("from_status", `String "in_progress")
      ; ("to_status", `String "awaiting_verification")
      ; ("notes", `String "rev-1")
      ; ("duration_ms", `Int 120)
      ]
  in
  let submit () =
    hook config ~agent_name:"worker-1" ~task_id:"task-7"
      ~transition:Masc_domain.Submit_for_verification ~details
  in
  submit ();
  Alcotest.(check int) "prior hook invoked once" 1 !prior_calls;
  let carry_path =
    match
      Patchbay_runtime.carry_file_path ~config_root ~keeper_name:"watcher"
    with
    | Ok p -> p
    | Error e -> Alcotest.fail e
  in
  Alcotest.(check int) "the submission wrote 1 receipt" 1
    (List.length (read_carry_items carry_path));
  (* Each move is a new value, so the same notes submitted again deliver
     again under their own event: whether a loop of moves went anywhere is
     the loop guard's to judge. *)
  submit ();
  Alcotest.(check int) "prior hook invoked twice" 2 !prior_calls;
  let items = read_carry_items carry_path in
  Alcotest.(check int) "the same notes submitted again deliver again" 2
    (List.length items);
  let revision n =
    json_string (json_member "revision_digest" (List.nth items n))
  in
  Alcotest.(check bool) "each receipt names its own move" false
    (String.equal (revision 0) (revision 1));
  (* Tool_result.Deferred must NOT collapse into Tool_succeeded. *)
  let tool_carry_path =
    match
      Patchbay_runtime.carry_file_path ~config_root ~keeper_name:"toolwatch"
    with
    | Ok p -> p
    | Error e -> Alcotest.fail e
  in
  let deferred_res =
    Tool_result.make_deferred ~tool_name:"demo_tool"
      ~start_time:(Tool_timing.start ()) ()
  in
  Tool_dispatch.run_dispatch_observers Dispatch_outcome.Handled
    (Some deferred_res);
  Alcotest.(check bool)
    "Deferred tool result does not trigger out.succeeded" false
    (Sys.file_exists tool_carry_path);
  let ok_res =
    Tool_result.make_ok ~tool_name:"demo_tool"
      ~start_time:(Tool_timing.start ()) ()
  in
  Tool_dispatch.run_dispatch_observers Dispatch_outcome.Handled (Some ok_res);
  Alcotest.(check int)
    "Completed tool result triggers out.succeeded" 1
    (List.length (read_carry_items tool_carry_path))

let test_tool_dispatch_async_under_root_switch () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let patch_path =
    Filename.concat (Filename.concat config_root "patches") "async-tool.toml"
  in
  write_raw patch_path
    "[patch]\nname = \"Async Tool\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-async-tool\"\nfrom = \"tool:async_tool.out.succeeded\"\n\
     to = \"keeper:asyncwatch.in.inbox\"\nwake = \"carry\"\nwhen = \"any\"\n\
     exclude_actor = false\n\n\
     [[cables]]\nid = \"c-async-tool-b\"\n\
     from = \"tool:async_tool_b.out.succeeded\"\n\
     to = \"keeper:asyncwatch.in.inbox\"\nwake = \"carry\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  let carry_path =
    match
      Patchbay_runtime.carry_file_path ~config_root ~keeper_name:"asyncwatch"
    with
    | Ok p -> p
    | Error e -> Alcotest.fail e
  in
  let eio_snap = Eio_context.snapshot_state () in
  (* Capture after [install]: it chains once per process, so putting back
     hooks captured before it could unchain the cases after this one. *)
  let saved_task = ref None in
  let saved_verdict = ref None in
  Fun.protect
    ~finally:(fun () ->
      Eio_context.restore_state eio_snap;
      Option.iter
        (Atomic.set Workspace_hooks.observe_task_transition_fn)
        !saved_task;
      Option.iter
        (Atomic.set Workspace_hooks.verification_notify_verdict_fn)
        !saved_verdict)
    (fun () ->
      Patchbay_runtime.register_active_config config;
      Patchbay_runtime.install ();
      saved_task :=
        Some (Atomic.get Workspace_hooks.observe_task_transition_fn);
      saved_verdict :=
        Some (Atomic.get Workspace_hooks.verification_notify_verdict_fn);
      Eio.Switch.run (fun sw ->
          Eio_context.set_switch sw;
          let ok_res =
            Tool_result.make_ok ~tool_name:"async_tool"
              ~start_time:(Tool_timing.start ()) ()
          in
          Tool_dispatch.run_dispatch_observers Dispatch_outcome.Handled
            (Some ok_res);
          (* Drainer yields before running file I/O, so caller returns first. *)
          Alcotest.(check bool)
            "observer returns before background carry write" false
            (Sys.file_exists carry_path));
      Alcotest.(check int)
        "background drainer persisted first carry receipt" 1
        (List.length (read_carry_items carry_path));
      (* A subsequent root switch spawns a fresh drainer cleanly. The second
         call is another tool: the same tool again, with nothing new left
         in between, is an empty loop the cable blocks. *)
      Eio.Switch.run (fun sw2 ->
          Eio_context.set_switch sw2;
          let ok_res2 =
            Tool_result.make_ok ~tool_name:"async_tool_b"
              ~start_time:(Tool_timing.start ()) ()
          in
          Tool_dispatch.run_dispatch_observers Dispatch_outcome.Handled
            (Some ok_res2));
      Alcotest.(check int)
        "fresh switch drainer persisted second carry receipt" 2
        (List.length (read_carry_items carry_path)))

let test_runtime_heard_at_keeper_and_group_jacks () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let groups_dir = Filename.concat config_root "groups" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  write_raw (Filename.concat groups_dir "builders.toml")
    "[group]\nname = \"Builders\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n";
  write_raw (Filename.concat keepers_dir "builder-a.toml")
    "[keeper]\nname = \"builder-a\"\ngroup = \"builders\"\ninstructions = \"build\"\n";
  write_raw
    (Filename.concat (Filename.concat config_root "patches") "heard-live.toml")
    "[patch]\nname = \"Live Heard-At\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-k-sub\"\nfrom = \"keeper:builder-a.out.task_submitted\"\n\
     to = \"keeper:reviewer.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n\n\
     [[cables]]\nid = \"c-g-sub\"\nfrom = \"group:builders.out.task_submitted\"\n\
     to = \"keeper:reviewer.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n\n\
     [[cables]]\nid = \"c-g-verdict\"\n\
     from = \"group:builders.out.verdict_approved\"\n\
     to = \"keeper:lead.in.inbox\"\nwake = \"carry\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  let saved_task = ref None in
  let saved_verdict = ref None in
  Fun.protect
    ~finally:(fun () ->
      Option.iter
        (Atomic.set Workspace_hooks.observe_task_transition_fn)
        !saved_task;
      Option.iter
        (Atomic.set Workspace_hooks.verification_notify_verdict_fn)
        !saved_verdict)
    (fun () ->
      Patchbay_runtime.register_active_config config;
      Patchbay_runtime.install ();
      saved_task :=
        Some (Atomic.get Workspace_hooks.observe_task_transition_fn);
      saved_verdict :=
        Some (Atomic.get Workspace_hooks.verification_notify_verdict_fn);
      (Atomic.get Workspace_hooks.observe_task_transition_fn) config
        ~agent_name:"builder-a" ~task_id:"task-h1"
        ~transition:Masc_domain.Submit_for_verification
        ~details:(`Assoc [ ("notes", `String "ship") ]);
      (* Both keeper:builder-a and group:builders cables match, but reviewer is
         woken at most once for that event_id. *)
      Alcotest.(check int)
        "reviewer woken once across keeper+group cables" 1
        (List.length (read_schedules config));
      (Atomic.get Workspace_hooks.verification_notify_verdict_fn) config
        ~task_id:"task-h1" ~producer:"builder-a"
        ~authority:(Masc_domain.System_llm_agent { agent_run_id = "judge-9" })
        ~verification_id:"ver-h1" ~decision:(`Approve "shipped");
      let lead_carry =
        match
          Patchbay_runtime.carry_file_path ~config_root ~keeper_name:"lead"
        with
        | Ok p -> p
        | Error e -> Alcotest.fail e
      in
      Alcotest.(check int)
        "verdict producer fires group:builders.out.verdict_approved" 1
        (List.length (read_carry_items lead_carry)))

let test_boot_nonce_event_ids_and_group_all_idle () =
  let is_lower_hex16 s =
    String.length s = 16
    && String.for_all
         (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false)
         s
  in
  Alcotest.(check bool)
    "boot_nonce is 16 lowercase hex chars" true
    (is_lower_hex16 Patchbay_runtime.boot_nonce);
  let n1 = Patchbay_runtime.fresh_boot_nonce () in
  let n2 = Patchbay_runtime.fresh_boot_nonce () in
  Alcotest.(check bool) "fresh nonce 1 is 16-hex" true (is_lower_hex16 n1);
  Alcotest.(check bool) "fresh nonce 2 is 16-hex" true (is_lower_hex16 n2);
  Alcotest.(check bool) "fresh nonces differ" false (String.equal n1 n2);
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let groups_dir = Filename.concat config_root "groups" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  write_raw (Filename.concat groups_dir "reviewers.toml")
    "[group]\nname = \"Reviewers\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n";
  write_raw (Filename.concat keepers_dir "rev-a.toml")
    "[keeper]\nname = \"rev-a\"\ngroup = \"reviewers\"\ninstructions = \"review\"\n";
  write_raw (Filename.concat keepers_dir "rev-b.toml")
    "[keeper]\nname = \"rev-b\"\ngroup = \"reviewers\"\ninstructions = \"review\"\n";
  write_raw
    (Filename.concat (Filename.concat config_root "patches") "idle-watch.toml")
    "[patch]\nname = \"Group All Idle\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-all-idle\"\nfrom = \"group:reviewers.out.all_idle\"\n\
     to = \"keeper:coordinator.in.inbox\"\nwake = \"carry\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  let coord_carry =
    match
      Patchbay_runtime.carry_file_path ~config_root ~keeper_name:"coordinator"
    with
    | Ok p -> p
    | Error e -> Alcotest.fail e
  in
  (* Seed 1 pending work-stealing item excluded for rev-a. *)
  let state_path = Patchbay_runtime.state_file_path ~config_root in
  seed_queued_item ~state_path ~group_id:"reviewers"
    ~members:[ "rev-a"; "rev-b" ]
    (submitted ~event_id:"ev-q-1" ~subject_key:"task-101" ~actor:"rev-a");
  let now = 1_700_000_900.0 in
  (* 1. rev-a is excluded from draining the item, so inbox is non-empty -> no all_idle. *)
  Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-a" ();
  Alcotest.(check bool)
    "non-empty inbox suppresses group all_idle" false
    (Sys.file_exists coord_carry);
  (* 2. rev-b drains the item and is woken for it -> still no all_idle on drain pass. *)
  Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-b" ();
  Alcotest.(check bool)
    "draining inbox item suppresses group all_idle" false
    (Sys.file_exists coord_carry);
  (* 3. Now inbox is empty and both rev-a & rev-b are Member_idle -> emits Group_all_idle! *)
  Patchbay_runtime.on_keeper_idle ~config ~now ~keeper_name:"rev-b" ();
  Alcotest.(check bool)
    "empty inbox + all members idle emits Group_all_idle" true
    (Sys.file_exists coord_carry);
  match read_carry_items coord_carry with
  | [ row ] ->
      let ev_id = json_string (json_member "event_id" row) in
      let expected_prefix = "pb-" ^ Patchbay_runtime.boot_nonce ^ "-idle-" in
      Alcotest.(check bool)
        "event_id carries pb-<boot_nonce>-idle-<n> prefix" true
        (String.starts_with ~prefix:expected_prefix ev_id);
      Alcotest.(check string)
        "source is group:reviewers" "group:reviewers"
        (json_string (json_member "source" row));
      Alcotest.(check string)
        "fact is group_all_idle" "group_all_idle"
        (json_string (json_member "fact" row))
  | items ->
      Alcotest.failf "expected 1 carry item for coordinator, got %d"
        (List.length items)

(* Where a sent wake stands is read from the server (RFC §7.14). While the
   wake's schedule waits, and while the wake sits in the Keeper's queue, the
   same value joins it. Once the wake left the queue, the same value is a
   stall. *)
let test_a_sent_wake_waits_while_the_server_holds_it () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  write_raw
    (Filename.concat (Filename.concat config_root "patches") "loop.toml")
    "[patch]\nname = \"Loop\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-loop\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:alpha.in.inbox\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  let now = 1_700_000_050.0 in
  (* The same Task revision each time: one value, new envelopes. *)
  let emit n =
    let envelope : Patchbay_signal.trigger_envelope =
      {
        event_id = Printf.sprintf "ev-loop-%d" n;
        source = Patchbay_first_class.Mod_tasks;
        subject_key = "task-42";
        fact = Patchbay_signal.Task_submitted;
        refs =
          [
            {
              Patchbay_first_class.kind = Patchbay_first_class.Task_ref;
              id = "task-42";
              revision_digest = "rev-1";
            };
          ];
        actor = Some "submitter";
      }
    in
    match Patchbay_runtime.emit_trigger ~config ~now envelope with
    | Ok effects -> effects
    | Error err -> Alcotest.failf "emit_trigger failed: %s" err
  in
  let outcome effects =
    List.fold_left
      (fun (woke, stalled) -> function
        | Patchbay_engine.Wake_keeper _ -> (woke + 1, stalled)
        | Patchbay_engine.Announce_stall _ -> (woke, stalled + 1)
        | Patchbay_engine.Enqueued_group_inbox _
        | Patchbay_engine.Emit_derived_trigger _
        | Patchbay_engine.Quorum_understaffed _
        | Patchbay_engine.Trigger_addon_refresh _
        | Patchbay_engine.Trigger_addon_act _
        | Patchbay_engine.Trigger_fusion_deliberate _ ->
            (woke, stalled))
      (0, 0) effects
  in
  let woke_stalled = Alcotest.(pair int int) in
  Alcotest.check woke_stalled "the first value wakes alpha" (1, 0)
    (outcome (emit 1));
  let schedule_id =
    Patchbay_wake_fate.schedule_id ~keeper_name:"alpha" ~event_id:"ev-loop-1"
  in
  let request () =
    match
      List.find_opt
        (fun (r : Schedule_domain.schedule_request) ->
          String.equal r.schedule_id schedule_id)
        (read_schedules config)
    with
    | Some request -> request
    | None -> Alcotest.failf "no schedule %s" schedule_id
  in
  Alcotest.check woke_stalled "while the schedule waits the value joins it"
    (0, 0) (outcome (emit 2));
  let store_ok label = function
    | Ok value -> value
    | Error err ->
        Alcotest.failf "%s: %s" label (Schedule_store.store_error_to_string err)
  in
  let due_at = (request ()).due_at in
  ignore
    (store_ok "due"
       (Schedule_store.refresh_due config ~now:(due_at +. 1.0)
          ~retention_days:7));
  let started =
    store_ok "start"
      (Schedule_store.start_due_candidate config ~now:(due_at +. 1.0)
         ~candidate:(request ()))
  in
  (* The schedule's consumer puts the wake in alpha's queue, then accepts. *)
  let wake : Keeper_event_queue.scheduled_wake =
    {
      occurrence_id = "schedule-occurrence:loop-1";
      schedule_instance_id = (request ()).schedule_instance_id;
      schedule_id;
      due_at;
      payload_digest = "digest-loop-1";
      title = None;
      message = "loop";
      result_delivery = None;
    }
  in
  (match
     Masc.Keeper_registry_event_queue.enqueue_durable_result ~base_path "alpha"
       {
         Keeper_event_queue.post_id = wake.occurrence_id;
         urgency = Keeper_event_queue.Immediate;
         arrived_at = due_at;
         payload = Keeper_event_queue.Schedule_due wake;
       }
   with
  | Ok () -> ()
  | Error err -> Alcotest.failf "enqueue failed: %s" err);
  ignore
    (store_ok "accept"
       (Schedule_store.accept_running config ~now:(due_at +. 2.0)
          ~attempt:started.attempt ()));
  Alcotest.(check bool) "the schedule succeeded" true
    ((request ()).status = Schedule_domain.Succeeded);
  Alcotest.check woke_stalled "while the queue holds the wake the value joins it"
    (0, 0) (outcome (emit 3));
  (* The wake leaves the queue, as it does once a turn that read it ends. *)
  (match
     Masc.Keeper_registry_event_queue.cancel_scheduled_wakes_result ~base_path
       "alpha" ~applied_at:(due_at +. 3.0) ~schedule_ids:[ schedule_id ]
       ~reason:"read by a turn"
   with
  | Ok 1 -> ()
  | Ok removed -> Alcotest.failf "expected one wake to leave, %d did" removed
  | Error err -> Alcotest.failf "the wake did not leave the queue: %s" err);
  Alcotest.check woke_stalled "once the wake left the queue the value stalls"
    (0, 1) (outcome (emit 4));
  Alcotest.(check int) "alpha was woken once" 1
    (List.length
       (List.filter
          (fun (r : Schedule_domain.schedule_request) ->
            String.starts_with ~prefix:"patchbay-wake-" r.schedule_id)
          (read_schedules config)))

(* The deploy preflight reads patchbay-state.json with the decoder the
   runtime uses, so a file this build refuses stops validate-stores before a
   restart instead of silencing every cable after it. *)
let test_validate_stores_reads_the_patchbay_state () =
  with_workspace @@ fun ~base_path ~config_root ~config:_ ->
  let module D = Masc.Keeper_durable_store in
  let scan =
    match D.preflight_scan D.Id.Patchbay_state with
    | Some scan -> scan
    | None -> Alcotest.fail "the patchbay state has no preflight scan"
  in
  let counts () =
    match D.run scan ~base_path with
    | Ok (report : D.report) -> (report.rows, report.refused, report.first_refusal)
    | Error detail -> Alcotest.failf "the scan could not run: %s" detail
  in
  let rows_refused (rows, refused, _) = (rows, refused) in
  Alcotest.(check (pair int int)) "no file: nothing to read" (0, 0)
    (rows_refused (counts ()));
  let state_path = Patchbay_runtime.state_file_path ~config_root in
  write_raw state_path
    (Yojson.Safe.to_string
       (Patchbay_engine.state_to_yojson Patchbay_engine.empty_state));
  Alcotest.(check (pair int int)) "a v3 file reads" (1, 0)
    (rows_refused (counts ()));
  write_raw state_path
    {|{"version":2,"next_seq":1,"join_arrivals":[],"sample_hold_digests":[],"turn_feedback_digests":[],"cable_activity":[],"group_rr_cursor":[],"group_inboxes":[]}|};
  let refused = counts () in
  Alcotest.(check (pair int int)) "a v2 file is refused" (1, 1)
    (rows_refused refused);
  let _, _, first_refusal = refused in
  Alcotest.(check bool) "and the refusal names both versions" true
    (match first_refusal with
     | Some detail ->
         String.ends_with
           ~suffix:"unsupported patchbay state version 2 (this build reads 3)"
           detail
     | None -> false)

let () =
  Alcotest.run "Patchbay_runtime"
    [ ( "helpers"
      , [ Alcotest.test_case "tick boundary and carry path validation" `Quick
            test_turn_tick_boundary_and_carry_path
        ] )
    ; ( "routing"
      , [ Alcotest.test_case "emit_trigger wake modes, schedule, carry, activity"
            `Quick test_emit_trigger_wake_modes_and_persistence
        ; Alcotest.test_case "carry: four receipts ride one turn, no schedule"
            `Quick test_carry_receipts_ride_one_turn
        ; Alcotest.test_case "carry: a rested turn leaves the receipt" `Quick
            test_carry_rested_turn_leaves_the_receipt
        ; Alcotest.test_case "carry: after a failed turn it rides once more"
            `Quick test_carry_failed_turn_rides_again_once
        ; Alcotest.test_case
            "carry: a turn dropped before it settles (a restart) leaves it"
            `Quick test_carry_unsettled_turn_leaves_the_receipt
        ; Alcotest.test_case "carry: turn_closed to the same Keeper makes no turn"
            `Quick test_carry_turn_closed_to_self_makes_no_turn
        ; Alcotest.test_case
            "a turn closed before its first request gets a minted id" `Quick
            test_turn_closed_before_the_first_request_gets_a_minted_id
        ; Alcotest.test_case "a verdict event is named by its verification"
            `Quick test_verdict_event_is_named_by_its_verification
        ; Alcotest.test_case "a wake and a carry line read one event the same"
            `Quick test_wake_and_carry_read_one_event_the_same
        ; Alcotest.test_case "carry: every event reads as the Work it is about"
            `Quick test_every_fact_reads_as_work
        ; Alcotest.test_case
            "carry: a receipt that does not read back is left out and waits"
            `Quick test_carry_unreadable_receipt_is_left_out
        ; Alcotest.test_case
            "carry: an installed runtime with no patch writes nothing"
            `Quick test_installed_runtime_without_patches_writes_nothing
        ; Alcotest.test_case "carry: a group broadcast rides each member" `Quick
            test_carry_group_broadcast_rides_each_member
        ; Alcotest.test_case "carry: a receipt arriving mid-turn waits" `Quick
            test_carry_receipt_arriving_mid_turn_waits
        ; Alcotest.test_case "carry: a missing or unreadable file" `Quick
            test_carry_file_missing_or_unreadable
        ; Alcotest.test_case "on_keeper_idle drains durable group inbox" `Quick
            test_on_keeper_idle_drains_group_inbox
        ; Alcotest.test_case "corrupt patchbay-state.json refused without overwrite"
            `Quick test_corrupt_state_refused_without_overwrite
        ; Alcotest.test_case "concurrent Eio fibers serialize without deadlock"
            `Quick test_concurrent_emit_trigger_fibers
        ; Alcotest.test_case
            "install chains hooks, each Task move is a new value, ignores Deferred"
            `Quick test_install_chains_prior_task_transition_hook
        ; Alcotest.test_case
            "observe_tool_dispatch drains asynchronously under Eio root switch"
            `Quick test_tool_dispatch_async_under_root_switch
        ; Alcotest.test_case
            "live task_submitted and verdict producer heard at keeper and group"
            `Quick test_runtime_heard_at_keeper_and_group_jacks
        ; Alcotest.test_case
            "16-hex boot_nonce event_ids and group out.all_idle emission"
            `Quick test_boot_nonce_event_ids_and_group_all_idle
        ; Alcotest.test_case "a sent wake waits while the server holds it"
            `Quick test_a_sent_wake_waits_while_the_server_holds_it
        ] )
    ; ( "preflight"
      , [ Alcotest.test_case "validate-stores reads the patchbay state" `Quick
            test_validate_stores_reads_the_patchbay_state
        ] )
    ]
