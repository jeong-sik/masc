(** The message counter is recovered from the store, not restarted at zero.

    Message files are the authority on what has been said; the counter in
    workspace state only says where to continue. Rebuilding that state beside
    a store that already holds messages used to restart the counter, and every
    message written afterwards took a number below the ones already filed. A
    reader paging in sequence order never reaches them, however far back it
    asks — [select_recent_message_names] compares sequences, so a lower number
    is always older to it.

    On 2026-08-25 that happened on the live workspace: state was rebuilt at
    04:38:42Z with 2,604 messages on disk, and the following eight and a half
    hours of broadcasts landed at sequences 1-75. Keepers asked each other for
    help there and the requests were unreadable. Seven numbers were issued
    twice. *)

open Alcotest

module Paths = Workspace_utils_paths_backend
module Bootstrap = Workspace_bootstrap
module Setup = Workspace_utils_backend_setup

let with_store_env f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs env#fs;
  Time_compat.set_clock (Eio.Stdenv.clock env);
  Fun.protect ~finally:(fun () -> Time_compat.clear_clock (); Fs_compat.clear_fs ())
    (fun () -> Setup.with_scratch_config ~fs:env#fs (f env))

let with_store f = with_store_env (fun _ -> f)

let with_workspace_env f =
  with_store_env (fun env config ->
    let messages = Paths.messages_dir config in
    Unix.mkdir messages 0o700;
    f env config messages)

let with_workspace f = with_workspace_env (fun _ -> f)

let file_a_message dir seq =
  let name =
    Printf.sprintf "%09d_keeper-alpha-agent_wmsg-%d_broadcast.json" seq seq
  in
  let out = open_out (Filename.concat dir name) in
  output_string out "{}";
  close_out out

let test_a_name_yields_its_sequence () =
  check (option int) "as the writer pads it" (Some 75)
    (Paths.message_seq_of_filename
       "000000075_keeper-alpha-agent_wmsg-abc_broadcast.json");
  (* Any width, so a change to the padding cannot make a filed message
     invisible to the counter. The assertion is about the parser. *)
  check (option int) "and at any width" (Some 1664)
    (Paths.message_seq_of_filename "1664_keeper-alpha-agent_broadcast.json")

let test_a_name_that_is_not_ours_yields_none () =
  check (option int) "no sequence" None
    (Paths.message_seq_of_filename "notes_keeper-alpha_broadcast.json");
  check (option int) "empty leader" None
    (Paths.message_seq_of_filename "_alpha_broadcast.json");
  check (option int) "no separator" None
    (Paths.message_seq_of_filename "000000075.json");
  check (option int) "zero itself" None
    (Paths.message_seq_of_filename "000000000_alpha_wmsg-x_broadcast.json")

let test_an_empty_store_starts_at_zero () =
  with_workspace (fun config _messages ->
    check int "nothing said yet" 0
      (Bootstrap.default_workspace_state config).message_seq)

let test_a_missing_store_starts_at_zero () =
  with_store (fun config ->
    check int "no messages directory" 0
      (Bootstrap.default_workspace_state config).message_seq)

(* The regression itself: state rebuilt beside a store that already holds
   messages. Before this fix the answer was 0 and the next broadcast was
   filed below everything already there. *)
let test_a_rebuilt_state_resumes_above_the_store () =
  with_workspace (fun config messages ->
    List.iter (file_a_message messages) [ 1; 2; 2603; 2604 ];
    check int "continues after the highest filed" 2604
      (Bootstrap.default_workspace_state config).message_seq)

let test_the_highest_wins_whatever_the_order_on_disk () =
  with_workspace (fun config messages ->
    List.iter (file_a_message messages) [ 2604; 7; 1200 ];
    check int "not the first read, not the last" 2604
      (Bootstrap.default_workspace_state config).message_seq)

let test_a_stray_file_does_not_lift_the_counter () =
  with_workspace (fun config messages ->
    List.iter (file_a_message messages) [ 12 ];
    let out = open_out (Filename.concat messages "README.md") in
    output_string out "not a message";
    close_out out;
    check int "only ours counts" 12
      (Bootstrap.default_workspace_state config).message_seq)

(* Boot reconciliation: a workspace that already reset does not pass through
   [default_workspace_state] again, so raising the counter has to happen where
   the store and the counter are both at rest. Without this a reset workspace
   stays broken until someone edits state.json, which is what 2026-08-25
   required. *)

let state_path config = Paths.state_path config

let write_state_with config seq =
  Workspace_utils_ops.write_json config (state_path config)
    (`Assoc
      [ "protocol_version", `String "0.1.0"
      ; "project", `String "p"
      ; "started_at", `String "t"
      ; "message_seq", `Int seq
      ; "active_agents", `List []
      ]);
  state_path config

let recorded_seq config path =
  match Workspace_utils_ops.read_json config path with
  | `Assoc fields -> (
      match List.assoc_opt "message_seq" fields with
      | Some (`Int seq) -> seq
      | Some _ | None -> -1)
  | _ -> -1

let with_memory f =
  with_workspace (fun config messages ->
    let backend = Backend.Memory.create () in
    let config = { config with Setup.backend = Memory backend } in
    let commit name =
      let path = Filename.concat messages name in
      let key = Option.get (Paths.key_of_path config path) in
      match Backend.Memory.set backend key "{}" with
      | Ok () -> ()
      | Error e -> fail (Backend_types.show_error e)
    in
    f config messages commit)

let test_resume_after_unmirrored_message () =
  with_memory (fun config messages commit ->
    file_a_message messages 12;
    commit "24_keeper_wmsg-memory_broadcast.json";
    commit "99_parent/nested_broadcast.json";
    check int "unmirrored message, no descendant" 24
      (Bootstrap.default_workspace_state config).message_seq;
    let path = write_state_with config 6 in
    Bootstrap.reconcile_message_seq config path;
    check int "existing state raised" 24 (recorded_seq config path);
    file_a_message messages 40;
    check int "rebuilding retains the existing on-disk floor" 40
      (Bootstrap.default_workspace_state config).message_seq)

let test_recovery_never_drops_below_the_store () =
  with_workspace (fun config messages ->
    file_a_message messages 41;
    Workspace_utils_ops.write_json config (state_path config) (`Assoc [ "message_seq", `Int 3 ]);
    check int "first number after incomplete state" 42 (Workspace_state.next_seq config))

let test_no_reset_after_a_failed_listing () =
  with_workspace (fun config messages ->
    Unix.rmdir messages;
    Out_channel.with_open_bin messages (fun oc -> output_string oc "unreadable inventory");
    match Bootstrap.default_workspace_state config with
    | exception Sys_error _ -> ()
    | _ -> fail "an unreadable message inventory is not an empty inventory")

let test_refused_boot_publication () =
  with_workspace (fun config messages ->
    file_a_message messages 97;
    let path = write_state_with config 3 in
    let stage = Masc_test_deps.write_stage path in
    Unix.mkdir stage 0o700;
    (match Workspace_init.init config ~agent_name:None with
     | exception Workspace_init.Initialization_failed _ -> ()
     | _ -> fail "boot acknowledged a counter that was never committed");
    check int "original counter survives" 3 (recorded_seq config path);
    Unix.rmdir stage;
    ignore (Workspace_init.init config ~agent_name:None);
    check int "boot retries after repair" 97 (recorded_seq config path))

let test_refused_reservation () =
  with_workspace (fun config messages ->
    ignore (Workspace_init.init config ~agent_name:None);
    let path = write_state_with config 23 in
    let stage = Masc_test_deps.write_stage path in
    Unix.mkdir stage 0o700;
    let broadcast content =
      Workspace_broadcast.broadcast ~audience:Workspace_broadcast.System_record config
        ~from_agent:"claude" ~content in
    let outcome text =
      match broadcast text with
      | Error (Workspace_broadcast.Broadcast_not_persisted _) -> None
      | Error err -> fail (Workspace_broadcast.broadcast_error_to_string err)
      | Ok delivery -> Some delivery.seq
    in
    let first = outcome "one" in
    let second = outcome "@gemini two" in
    check (pair (option int) (option int)) "no receipt for an uncommitted number"
      (None, None) (first, second);
    check int "no messages" 0 (Array.length (Sys.readdir messages));
    let outbox = Filename.concat (Paths.masc_dir config) Workspace_broadcast.mention_outbox_dirname in
    check bool "no pending acceptance" true
      (not (Sys.file_exists outbox) || Sys.readdir outbox = [||]);
    check int "counter untouched" 23 (recorded_seq config path);
    Unix.rmdir stage;
    check (option int) "the first available number" (Some 24) (outcome "three"))

let test_unreadable_state_cannot_be_overwritten () =
  with_workspace (fun config messages ->
    file_a_message messages 5;
    let path = write_state_with config 100 in
    (* A broken link is an unreadable entry even under a privileged test
       user. The failed read may not authorize replacing the name. *)
    let original = path ^ ".original" in
    Unix.rename path original;
    Unix.symlink "unavailable" path;
    (match Workspace_state.next_seq config with
     | exception Sys_error _ -> ()
     | seq -> failf "issued %d from an unreadable document" seq);
    check string "the name has not been replaced" "unavailable" (Unix.readlink path);
    Unix.unlink path;
    Unix.rename original path;
    check int "counter after recovery" 101 (Workspace_state.next_seq config))

let test_counter_bounds () =
  with_workspace (fun config messages ->
    let path = write_state_with config max_int in
    (match Workspace_state.next_seq config with
     | exception Sys_error _ -> ()
     | seq -> failf "wrapped the counter to %d" seq);
    check int "exhausted counter survives" max_int (recorded_seq config path);
    file_a_message messages 5;
    ignore (write_state_with config (-4));
    check int "negative counters recover from filed numbers" 6 (Workspace_state.next_seq config))

let test_fifos_are_not_documents () =
  with_workspace (fun config _ ->
    let path = state_path config in
    Unix.mkfifo path 0o600;
    (match Workspace_utils_ops.read_json_doc config path with
     | Error (Workspace_utils_ops.Json_doc_unreadable _) -> ()
     | _ -> fail "a pipe is an unreadable state document");
    Unix.unlink path;
    let dir = Filename.concat (Paths.masc_dir config) Workspace_broadcast.mention_outbox_dirname in
    Unix.mkdir dir 0o700;
    let request_id = Workspace_request_id.(create () |> to_string) in
    let pipe = Filename.concat dir (request_id ^ ".json") in
    Unix.mkfifo pipe 0o600;
    (match Bootstrap.default_workspace_state config with
     | exception Sys_error _ -> ()
     | _ -> fail "a pipe cannot yield a counter");
    check bool "marker left for repair" true ((Unix.lstat pipe).st_kind = Unix.S_FIFO))

let test_repeated_counter_stays_available_for_repair () =
  with_workspace (fun config messages ->
    file_a_message messages 7;
    let path = write_state_with config 30 in
    let fields = match Workspace_utils_ops.read_json config path with
      | `Assoc fields -> fields
      | _ -> fail "expected state object" in
    Workspace_utils_ops.write_json config path (`Assoc (("message_seq", `Int 8) :: fields));
    let raw () = In_channel.with_open_bin path In_channel.input_all in
    let before = raw () in
    (match Workspace_state.next_seq config with
     | exception Sys_error _ -> ()
     | seq -> failf "issued %d from two counters" seq);
    check string "original data retained" before (raw ()))

let test_wrong_counter_representation_stays_available_for_repair () =
  with_workspace (fun config messages ->
    file_a_message messages 5;
    let path = write_state_with config 900 in
    List.iter (fun value ->
      Workspace_utils_ops.write_json config path (`Assoc ["message_seq", value]);
      let before = In_channel.with_open_bin path In_channel.input_all in
      (match Workspace_state.next_seq config with
       | exception Sys_error _ -> ()
       | issued -> failf "issued %d from %s" issued before);
      check string "preserved original bytes" before (In_channel.with_open_bin path In_channel.input_all))
      [`String "900"; `Float 900.; `Intlit "9223372036854775808"])

let test_mirror_failure_keeps_the_issued_number () =
  with_memory (fun config _ _ ->
    let path = write_state_with config 12 in
    Unix.unlink path;
    Unix.mkdir path 0o700;
    check int "committed despite mirror failure" 13 (Workspace_state.next_seq config);
    check int "never repeated" 14 (Workspace_state.next_seq config);
    check int "state in the authoritative store" 14 (recorded_seq config path))

let test_boot_lifts_a_counter_that_fell_behind () =
  with_workspace (fun config messages ->
    List.iter (file_a_message messages) [ 1; 84; 2604 ];
    let path = write_state_with config 84 in
    ignore (Workspace_init.init config ~agent_name:None : string);
    check int "raised to the store" 2604 (recorded_seq config path))

let test_boot_leaves_a_counter_that_is_ahead () =
  with_workspace (fun config messages ->
    List.iter (file_a_message messages) [ 12 ];
    let path = write_state_with config 900 in
    ignore (Workspace_init.init config ~agent_name:None : string);
    check int "untouched" 900 (recorded_seq config path))

let test_boot_leaves_a_counter_that_matches () =
  with_workspace (fun config messages ->
    List.iter (file_a_message messages) [ 2604 ];
    let path = write_state_with config 2604 in
    ignore (Workspace_init.init config ~agent_name:None : string);
    check int "untouched" 2604 (recorded_seq config path))

let test_boot_leaves_the_counter_when_nothing_is_filed () =
  with_workspace (fun config _messages ->
    let path = write_state_with config 7 in
    ignore (Workspace_init.init config ~agent_name:None : string);
    check int "an empty store says nothing about the counter" 7
      (recorded_seq config path))

(* Unreadable state belongs to [read_state], which has the typed recovery.
   Rewriting it here would throw away whatever that recovery could still
   salvage from the file. *)
let test_boot_does_not_touch_unreadable_state () =
  with_workspace (fun config messages ->
    List.iter (file_a_message messages) [ 2604 ];
    let path = state_path config in
    Workspace_utils_ops.write_json config path (`String "not a state object");
    ignore (Workspace_init.init config ~agent_name:None : string);
    check string "left for the typed recovery" {|"not a state object"|}
      (Yojson.Safe.to_string (Workspace_utils_ops.read_json config path)))

let test_boot_does_not_rewrite_an_invalid_counter () =
  with_workspace (fun config messages ->
    List.iter (file_a_message messages) [ 2604 ];
    let path = write_state_with config 84 in
    let damaged =
      match Workspace_utils_ops.read_json config path with
      | `Assoc fields ->
          `Assoc (("message_seq", `String "broken") :: List.remove_assoc "message_seq" fields)
      | _ -> fail "fixture state is not an object"
    in
    Workspace_utils_ops.write_json config path damaged;
    ignore (Workspace_init.init config ~agent_name:None : string);
    check string "invalid counter remains available for recovery"
      (Yojson.Safe.to_string damaged)
      (Yojson.Safe.to_string (Workspace_utils_ops.read_json config path)))

let hang_guard_seconds = 60.0

(* A fiber can yield on its way to acquiring the lease. Starting it first
   says nothing about who owns the state when recovery starts. Signal from
   inside the critical section, then wait for the repair to stand at this
   exact lease. The timeout only bounds a broken test. *)
let with_repair_waiting ~while_locked ~after =
  with_workspace_env (fun env config messages ->
    file_a_message messages 2604;
    let path = write_state_with config 84 in
    let clock = Eio.Stdenv.clock env in
    Eio.Switch.run @@ fun sw ->
    Eio_context.with_test_env
      ~net:(Eio.Stdenv.net env) ~clock ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw
    @@ fun () ->
    Eio.Time.with_timeout_exn clock hang_guard_seconds @@ fun () ->
    let held, acquired = Eio.Promise.create () in
    let finished, returned = Eio.Promise.create () in
    let holder () =
      match Workspace_utils_ops.with_named_file_lock_r config path (fun ~lock_name ->
        Eio.Promise.resolve acquired ();
        while Workspace_lease_line.For_testing.standing ~name:lock_name = 0 do
          if Eio.Promise.is_resolved finished then fail "repair bypassed the state lock";
          Eio.Fiber.yield ()
        done;
        check int "held while recovery waits at the state lock" 84 (recorded_seq config path);
        while_locked config)
      with
      | Ok () -> ()
      | Error reason -> fail (Masc_domain.masc_error_to_string reason)
    in
    let repair () =
      Eio.Promise.await held;
      Bootstrap.reconcile_message_seq config path;
      Eio.Promise.resolve returned ()
    in
    Eio.Fiber.both holder repair;
    check int "counter after the holder releases the state" after (recorded_seq config path))

let test_boot_waits_for_the_state_lock () =
  with_repair_waiting ~while_locked:(fun _ -> ()) ~after:2604

(* Recovery has read the store but must still read the counter under the
   lease, after the holder issued a number beyond the store. *)
let test_boot_keeps_a_number_issued_while_it_waited () =
  with_repair_waiting
    ~while_locked:(fun config -> ignore (write_state_with config 2605 : string))
    ~after:2605

(* Before the Eio context is installed the second fiber has no local line
   to stand in. Check contention against the filesystem lease itself, then
   let the holder advance the state and the repair run to completion. *)
let test_early_boot_keeps_a_concurrent_number () =
  with_workspace_env (fun env config messages ->
    file_a_message messages 2604;
    let path = write_state_with config 84 in
    let held, acquired = Eio.Promise.create () in
    let contended, checked = Eio.Promise.create () in
    Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) hang_guard_seconds @@ fun () ->
    Eio.Fiber.both
      (fun () ->
        Workspace_utils_ops.with_file_lock config path (fun () ->
          Eio.Promise.resolve acquired ();
          Eio.Promise.await contended;
          ignore (write_state_with config 2605 : string)))
      (fun () ->
        Eio.Promise.await held;
        (match Workspace_utils_ops.try_with_file_lock config path Fun.id with
         | Workspace_utils_ops.Lock_acquired () -> fail "both fibers acquired the same state lease"
         | Lock_unavailable detail -> fail detail
         | Lock_contended -> Eio.Promise.resolve checked ());
        Bootstrap.reconcile_message_seq config path);
    check int "counter issued by the first holder survives early boot" 2605
      (recorded_seq config path))

let () =
  run "workspace message seq resume"
    [ ( "filename"
      , [ test_case "a name yields its sequence" `Quick
            test_a_name_yields_its_sequence
        ; test_case "a name that is not ours yields none" `Quick
            test_a_name_that_is_not_ours_yields_none
        ] )
    ; ( "resume"
      , [ test_case "resume above an unmirrored commitment" `Quick test_resume_after_unmirrored_message
        ; test_case "partial state keeps the store floor" `Quick test_recovery_never_drops_below_the_store
        ; test_case "a failed listing cannot reset the counter" `Quick test_no_reset_after_a_failed_listing
        ; test_case "an empty store starts at zero" `Quick
            test_an_empty_store_starts_at_zero
        ; test_case "a missing store starts at zero" `Quick
            test_a_missing_store_starts_at_zero
        ; test_case "a rebuilt state resumes above the store" `Quick
            test_a_rebuilt_state_resumes_above_the_store
        ; test_case "the highest wins whatever the order on disk" `Quick
            test_the_highest_wins_whatever_the_order_on_disk
        ; test_case "a stray file does not lift the counter" `Quick
            test_a_stray_file_does_not_lift_the_counter
        ] )
    ; ( "boot"
      , [ test_case "boot repair has to commit" `Quick test_refused_boot_publication
        ; test_case "refused reservation is not published" `Quick test_refused_reservation
        ; test_case "unreadable state stays intact" `Quick test_unreadable_state_cannot_be_overwritten
        ; test_case "counter bounds" `Quick test_counter_bounds
        ; test_case "pipes never supply workspace documents" `Quick test_fifos_are_not_documents
        ; test_case "unusable counter keeps its original bytes" `Quick
            test_wrong_counter_representation_stays_available_for_repair
        ; test_case "repeated counter is never overwritten" `Quick test_repeated_counter_stays_available_for_repair
        ; test_case "failed mirror keeps the issued number" `Quick test_mirror_failure_keeps_the_issued_number
        ; test_case "boot lifts a counter that fell behind" `Quick
            test_boot_lifts_a_counter_that_fell_behind
        ; test_case "boot leaves a counter that is ahead" `Quick
            test_boot_leaves_a_counter_that_is_ahead
        ; test_case "boot leaves a counter that matches" `Quick
            test_boot_leaves_a_counter_that_matches
        ; test_case "boot leaves the counter when nothing is filed" `Quick
            test_boot_leaves_the_counter_when_nothing_is_filed
        ; test_case "boot does not touch unreadable state" `Quick
            test_boot_does_not_touch_unreadable_state
        ; test_case "boot does not rewrite an invalid counter" `Quick
            test_boot_does_not_rewrite_an_invalid_counter
        ; test_case "boot waits for the state lock" `Quick
            test_boot_waits_for_the_state_lock
        ; test_case "boot keeps a number issued while it waited" `Quick
            test_boot_keeps_a_number_issued_while_it_waited
        ; test_case "early boot keeps the state lease holder's number" `Quick
            test_early_boot_keeps_a_concurrent_number
        ] )
    ]
