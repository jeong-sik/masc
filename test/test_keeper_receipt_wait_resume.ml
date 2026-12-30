(** A conversation that ended its turn on a background receipt resumes when
    the receipt arrives, or when its run is gone. One that stopped for an
    approval goes on or ends once the approval has its answer.

    Each case runs the Owner of a Keeper with a real chat operation store: the
    first claim ends with the wait recorded, the second claim is the resumed
    run. What the cases drive is what production drives:
    [Keeper_client_tool_outbox_wake.notify] for an arrived receipt,
    [Keeper_receipt_wait_sweep] for a receipt that will not come,
    [Keeper_direct_gate_continuation.reconcile] for an approval and
    [Keeper_heartbeat_stimulus_intake] for the row of its decision. *)

open Alcotest
open Masc

module Registry = Keeper_owner_registry
module Chat_operation = Keeper_owner.Chat_operation
module Outbox = Keeper_client_tool_outbox
module Background = Keeper_execute_background.For_testing

let () = Mirage_crypto_rng_unix.use_default ()
let keeper_id = Keeper_id.Uid.generate ()
let get = function Ok value -> value | Error detail -> fail detail

let owner_ok = function
  | Ok value -> value
  | Error error -> fail (Keeper_owner_error.error_to_string error)
;;

let command_ok = function
  | Ok value -> value
  | Error error -> fail (Registry.command_error_to_string error)
;;

let keeper_name = "wait-resume-keeper"

let notify (config : Workspace.config) =
  get
    (Keeper_client_tool_outbox_wake.notify ~base_path:config.base_path ~keeper_name
     |> Result.map_error Keeper_client_tool_outbox_wake.notify_error_to_string)
;;

let with_workspace f =
  let base_path = Filename.temp_file "masc_receipt_wait_resume_" "" in
  Unix.unlink base_path;
  let base_path = (Unix.mkdir base_path 0o700; try Unix.realpath base_path with Unix.Unix_error _ -> base_path) in
  let config = Workspace.default_config base_path in
  let runtime_snapshot = Runtime_config_commit.For_testing.snapshot () in
  let catalog_snapshot = Llm_provider.Catalog_snapshot.current () in
  let path = Filename.concat base_path "runtime.toml" in
  let toml = {|[providers.codex]
protocol = "codex-app-server"
command = "/bin/false"
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "codex", model = "codex" }]
[runtime.services.codex.models.codex]
max-context = 400000
|} in
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore runtime_snapshot;
      Llm_provider.Catalog_snapshot.publish catalog_snapshot;
      Keeper_registry.For_testing.unregister ~base_path keeper_name;
      ignore (Workspace.reset config))
    (fun () ->
       Eio_main.run (fun env ->
         Eio.Switch.run (fun sw ->
           Masc_test_deps.init_eio_clock ~sw env;
           Fs_compat.set_fs (Eio.Stdenv.fs env);
           Fun.protect ~finally:Fs_compat.clear_fs (fun () ->
             Fs_compat.save_file path toml;
             get (Runtime.init_default ~config_path:path);
             Masc_test_deps.declare_fixture_keeper ~base_path ~sandbox_image:"base"
               ~sandbox_profile:(Some Keeper_types_profile.Docker) keeper_name;
             let meta =
               get (Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String keeper_name ]))
             in
             let meta = { meta with keeper_id = Some keeper_id } in
             let meta = get (Keeper_meta_contract.effective_meta_result ~base_path meta) in
             ignore (get (Keeper_meta_store.replace_snapshot config meta));
             ignore (Keeper_registry.register_offline ~base_path keeper_name meta);
             f ~sw ~clock:(Eio.Stdenv.clock env) config))))
;;

let operation_id value =
  match Chat_operation.Operation_id.of_string value with
  | Ok id -> id
  | Error detail -> fail detail
;;

let await ~clock promise =
  Eio.Time.with_timeout_exn clock 15. (fun () -> Eio.Promise.await promise)
;;

(* The task waits for [request_ids]. The first claim records the waits with its
   checkpoint and ends; the second claim is the resumed run. [attempts] counts
   the claims, [resumed] resolves when the resumed run has started, and
   [finished] when it settled. [hold_resume] keeps the resumed run from going
   on until it resolves. *)
type waiting_task =
  { attempts : int ref
  ; resumed : unit Eio.Promise.t
  ; finished : unit Eio.Promise.t
  ; scope : Keeper_execution_scope_id.t
  }

let start_waiting_task ?hold_resume ~sw ~clock (config : Workspace.config) ~request_ids =
  let base_path = config.base_path in
  let id = operation_id "kmsg-receipt-resume" in
  let attempts = ref 0 in
  let deferred, deferred_resolver = Eio.Promise.create () in
  let resumed, resumed_resolver = Eio.Promise.create () in
  let finished, finished_resolver = Eio.Promise.create () in
  let scope = Keeper_execution_scope_id.direct_operation id in
  let frame =
    Keeper_repetition_snapshot.admit
      Keeper_repetition_snapshot.empty
      (Keeper_repetition_snapshot.Fresh scope)
    |> Result.get_ok
  in
  let checkpoint =
    Keeper_semantic_execution.Official_client
      { client_kind = Codex
      ; runtime_id = "codex.resume"
      ; session_id = "resume-session"
      ; turn_id = "resume-turn"
      ; tool_surface_sha256 = Agent_core_sha256.digest_string "resume tools"
      ; frame
      }
  in
  let waits =
    List.map
      (fun request_id ->
         Keeper_semantic_execution.receipt_obligation
           ~request_id
           ~state:Keeper_semantic_execution.Pending
         |> Result.get_ok)
      request_ids
  in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    let operation : Chat_operation.t = claim () |> owner_ok |> Option.get in
    incr attempts;
    match !attempts with
    | 1 ->
      ignore
        (command_ok
           (Registry.defer_direct_checkpoint
              ~base_path
              ~keeper_name
              ~operation_id:id
              ~execution_digest:operation.execution_digest
              ~checkpoint
              ~receipt_waits:waits));
      Eio.Promise.resolve deferred_resolver ();
      Keeper_operation_runner.Operation_deferred
    | 2 ->
      Eio.Promise.resolve resumed_resolver ();
      Option.iter Eio.Promise.await hold_resume;
      let owner = Registry.get ~base_path ~keeper_name |> Result.get_ok in
      Keeper_owner.resume_direct_checkpoint owner ~operation_id:id ~observed:checkpoint |> owner_ok;
      Keeper_owner.enter_direct_preparation
        owner
        ~operation_id:id
        ~execution_digest:operation.execution_digest
      |> owner_ok;
      Keeper_operation_runner.Operation_succeeded { outcome_ref = "resumed with its receipt" }
    | _ -> fail "the task was claimed a third time"
  in
  let runner =
    Keeper_operation_runner.
      { ready = (fun ~keeper_name:_ -> true)
      ; execute
      ; on_execution_settled =
          (fun ~keeper_name:_ ~claimed_operation_id ~operations:_ ~execution:_ ->
             match claimed_operation_id with
             | Some current
               when Chat_operation.Operation_id.equal current id && !attempts = 2 ->
               Eio.Promise.resolve finished_resolver ()
             | Some _ | None -> ())
      ; on_interrupted_by_restart = (fun ~keeper_name:_ ~operations:_ -> ()); on_queued_operation_cancelled = (fun ~keeper_name:_ ~operations:_ -> ())
      }
  in
  ignore
    (Registry.install_from_store
       ~sw
       ~operation_runner:(Some runner)
       config
     |> Result.map_error Registry.install_error_to_string
     |> get);
  let owner = Registry.get ~base_path ~keeper_name |> Result.get_ok in
  Keeper_owner.submit_operation
    owner
    ~operation_id:id
    ~source:(`Assoc [ "kind", `String "dashboard" ])
    ~input:(`Assoc [ "message", `String "Wait for the background run" ])
  |> owner_ok
  |> ignore;
  await ~clock deferred;
  { attempts; resumed; finished; scope }
;;

let receipt_for ~request_id =
  Background.receipt
    ~request_id
    ~arguments:(`Assoc [ "command", `String "sleep 30" ])
    (Keeper_msg_async.Cut_off { reason = "The server stopped." })
;;

let outbox_has config ~viewer request_id =
  Outbox.contains_call
    (get (Outbox.load ~base_path:config.Workspace.base_path ~keeper_name ~viewer))
    ~call_id:request_id
;;

let queued_receipt_hints config =
  get
    (Keeper_registry_event_queue.pending_selections_result
       ~base_path:config.Workspace.base_path
       keeper_name)
;;

(* The receipt is in the outbox, so the wait arrives. The owned receipt gets no
   stimulus, because a stimulus asks any run to read it and no other run may. *)
let test_notify_resumes_the_waiting_task () =
  with_workspace (fun ~sw ~clock config ->
    let request_id = "kmsg-arrived" in
    let task = start_waiting_task ~sw ~clock config ~request_ids:[ request_id ] in
    notify config;
    check int "no receipt yet: nothing resumed" 1 !(task.attempts);
    get (Outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt") ~base_path:config.base_path ~keeper_name (receipt_for ~request_id));
    check bool "the owner's run reads it" true
      (outbox_has config ~viewer:(Outbox.Owner_and_unowned task.scope) request_id);
    check bool "another run does not" false
      (outbox_has config ~viewer:Outbox.Unowned_only request_id);
    notify config;
    await ~clock task.finished;
    check int "the task was claimed again after its receipt arrived" 2 !(task.attempts);
    check int "the owned receipt got no stimulus" 0 (List.length (queued_receipt_hints config)))
;;

let test_owned_delivery_survives_unreadable_automatic_wakes () =
  with_workspace (fun ~sw ~clock config ->
    let module Wake = Keeper_client_tool_outbox_wake in
    let request_id = "kmsg-owner" in
    let base_path = config.Workspace.base_path in
    let task = start_waiting_task ~sw ~clock config ~request_ids:[ request_id ] in
    List.iter (fun request_id ->
      get (Outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt")
             ~base_path ~keeper_name (receipt_for ~request_id)))
      [ request_id; "unowned" ];
    let directory = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
    let path = Filename.concat directory Keeper_event_queue_persistence.snapshot_filename in
    Fs_compat.save_file path "{broken";
    check bool "the automatic notification reports its own failure" true
      (Result.is_error (Wake.notify ~base_path ~keeper_name));
    await ~clock task.finished;
    check int "the owned conversation resumes once" 2 !(task.attempts);
    check bool "the other result remains available" true
      (outbox_has config ~viewer:Outbox.Unowned_only "unowned"))
;;

let test_arrived_is_safe_to_repeat () =
  with_workspace (fun ~sw ~clock config ->
    let request_id = "kmsg-repeated" in
    let task = start_waiting_task ~sw ~clock config ~request_ids:[ request_id ] in
    get (Outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt") ~base_path:config.base_path ~keeper_name (receipt_for ~request_id));
    get (Keeper_receipt_wait_resolution.arrived ~base_path:config.base_path ~keeper_name);
    get (Keeper_receipt_wait_resolution.arrived ~base_path:config.base_path ~keeper_name);
    await ~clock task.finished;
    check int "two notices resumed the task once" 2 !(task.attempts);
    get (Keeper_receipt_wait_resolution.arrived ~base_path:config.base_path ~keeper_name))
;;

let pending_requests config =
  List.sort
    String.compare
    (get
       (Keeper_receipt_wait_resolution.pending_requests
          ~base_path:config.Workspace.base_path
          ~keeper_name))
;;

(* A turn that waited for two requests owns both from the moment it ends, and
   it resumes only when the last receipt has arrived. *)
let test_a_task_waits_for_every_request () =
  with_workspace (fun ~sw ~clock config ->
    let first = "kmsg-first" in
    let second = "kmsg-second" in
    let task = start_waiting_task ~sw ~clock config ~request_ids:[ first; second ] in
    check (list string) "both requests are owned and pending" [ first; second ]
      (pending_requests config);
    get (Outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt") ~base_path:config.base_path ~keeper_name (receipt_for ~request_id:first));
    notify config;
    check int "one receipt is not enough" 1 !(task.attempts);
    check (list string) "the other request is still pending" [ second ]
      (pending_requests config);
    check bool "the first receipt is hidden from other runs" false
      (outbox_has config ~viewer:Outbox.Unowned_only first);
    get (Outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt") ~base_path:config.base_path ~keeper_name (receipt_for ~request_id:second));
    check bool "the second receipt is hidden from other runs" false
      (outbox_has config ~viewer:Outbox.Unowned_only second);
    notify config;
    await ~clock task.finished;
    check int "the last receipt resumed the task" 2 !(task.attempts);
    check bool "the resumed run reads the first receipt" true
      (outbox_has config ~viewer:(Outbox.Owner_and_unowned task.scope) first);
    check bool "and the second" true
      (outbox_has config ~viewer:(Outbox.Owner_and_unowned task.scope) second))
;;

(* The receipt as it lies in the outbox: the arguments it carries and the text
   the model reads. *)
let receipt_arguments config ~request_id =
  let directory =
    get (Keeper_official_client_paths.outbox_dir ~base_path:config.Workspace.base_path ~keeper_name)
  in
  let carrying =
    List.filter_map
      (fun name ->
         if not (Filename.check_suffix name ".json")
         then None
         else (
           let json =
             Yojson.Safe.from_string
               (In_channel.with_open_bin (Filename.concat directory name) In_channel.input_all)
           in
           match Yojson.Safe.Util.member "call_id" json with
           | `String call_id when String.equal call_id request_id ->
             Some (Yojson.Safe.Util.member "arguments" json)
           | `String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
             None))
      (Array.to_list (Sys.readdir directory))
  in
  match carrying with
  | [ field ] -> get (Keeper_client_tool_outbox_codec.arguments_of_json field)
  | [] -> fail "no receipt carries the request"
  | _ :: _ :: _ -> fail "two receipts carry the request"
;;

let answer body : Keeper_msg_async.answer =
  { disposition = Tool_result.Completed (); output = `String body }
;;

(* A background Execute request as the Keeper records it: the arguments are in
   its request record. Its receipt is written nowhere, as one that another turn
   read and acknowledged. *)
let recorded_command = `Assoc [ "command", `String "sleep 30" ]

let submit_background_request ?(keeper_id = keeper_id) ~sw (config : Workspace.config) ~f =
  match
    Keeper_msg_async.submit
      ~request_context:
        (Background.request_context
           { keeper_id
           ; arguments = recorded_command
           ; origin = Keeper_continuation_channel.unrouted "wait resume fixture"
           ; made_in = None
           })
      ~tell:(fun _ -> Ok ())
      ~wake:ignore
      ~background_sw:sw
      ~base_path:config.base_path
      ~caller:keeper_name
      ~f
      ~keeper_name
      ()
  with
  | Ok request_id -> request_id
  | Error _ -> fail "the request was not accepted"
;;

(* The worker has finished and the run is closed. *)
let await_done ~clock (config : Workspace.config) request_id =
  let rec sample () =
    match
      Keeper_msg_async.load_canonical_request
        ~base_path:config.base_path
        ~caller:keeper_name
        request_id
    with
    | Keeper_msg_async.Found (Closed _) -> ()
    | Keeper_msg_async.Found (Open _)
    | Keeper_msg_async.Absent
    | Keeper_msg_async.Unreadable _
    | Keeper_msg_async.Rejected _ ->
      Eio.Time.sleep clock 0.01;
      sample ()
  in
  Eio.Time.with_timeout_exn clock 15. sample
;;

(* Pause a real background worker at the point its command would run.
   No process, network, or external messenger is involved. *)
let test_worker_after_replacement () =
  with_workspace (fun ~sw:_ ~clock config ->
    let base_path = config.Workspace.base_path in
    let meta =
      match get (Keeper_meta_store.read_effective_meta config keeper_name) with
      | Some meta -> meta
      | None -> fail "missing fixture Keeper"
    in
    let run ~turn_sandbox_factory:_ = Keeper_tool_execution.success_data (`Assoc []) in
    let defer meta run =
      Keeper_execute_background.defer ~made_in:None ~config ~meta ~args:recorded_command run
    in
    let refused = defer { meta with keeper_id = None } (fun ~turn_sandbox_factory:_ ->
      fail "an unidentified Keeper started a worker") in
    check bool "refused before starting" true
      (refused.disposition = Tool_result.Failed Tool_result.Dependency_unavailable
       && refused.failure_effect_disposition = Tool_result.Proven_pre_effect);
    let started, signal = Eio.Promise.create () in
    let release, finish = Eio.Promise.create () in
    let with_command command = `Assoc [ "command", `String command; "timeout_sec", `Int 5 ] in
    let result =
      Keeper_execute_background.defer ~made_in:None ~config ~meta
        ~args:(with_command "tool --password fakepw1; run1") (fun ~turn_sandbox_factory ->
        Eio.Promise.resolve signal ();
        Eio.Promise.await release;
        run ~turn_sandbox_factory)
    in
    let request_id =
      match result.data with
      | Some data -> Yojson.Safe.Util.(to_string (member "request_id" data))
      | None -> fail result.raw_output
    in
    await ~clock started;
    (match Keeper_msg_async.load_canonical_request ~base_path ~caller:keeper_name request_id with
     | Found (Open run) ->
       check bool "worker recorded the original recipient" true
         (Option.exists (Keeper_execute_background.belongs_to meta)
            (Keeper_execute_background.request run));
       check bool "the record masks the password the command is given" true
         (match Keeper_execute_background.request run with
          | Some request ->
            Yojson.Safe.equal request.arguments (with_command "tool --password [REDACTED]; run1")
          | None -> false)
     | Found (Closed _) | Absent | Unreadable _ | Rejected _ ->
       fail "missing accepted run");
    ignore (get (Keeper_meta_store.replace_snapshot config
                   { meta with keeper_id = Some (Keeper_id.Uid.generate ()) }));
    Eio.Promise.resolve finish ();
    await_done ~clock config request_id;
    check bool "no delivery to the new Keeper" false
      (outbox_has config ~viewer:Outbox.Every_receipt request_id);
    check int "no wake for the new Keeper" 0 (List.length (queued_receipt_hints config)))
;;

let test_a_stale_wait_carries_no_old_command () =
  with_workspace (fun ~sw ~clock config ->
    let request_id =
      submit_background_request ~keeper_id:(Keeper_id.Uid.generate ()) ~sw config
        ~f:(fun ~request_id:_ _ -> answer "done")
    in
    await_done ~clock config request_id;
    let task = start_waiting_task ~sw ~clock config ~request_ids:[ request_id ] in
    get (Keeper_receipt_wait_sweep.settle_lost ~base_path:config.base_path ~keeper_name);
    await ~clock task.finished;
    check bool "no prior command in the pending conversation" true
      (receipt_arguments config ~request_id = Keeper_client_tool_outbox_codec.Unknown))
;;

(* A closed run whose receipt another turn took: the wait gets the receipt once
   more, with the recorded end and the arguments its request record kept. *)
let test_a_closed_run_without_a_receipt_is_told_again () =
  with_workspace (fun ~sw ~clock config ->
    let request_id =
      submit_background_request ~sw config ~f:(fun ~request_id:_ _ ->
        answer "done")
    in
    await_done ~clock config request_id;
    let task = start_waiting_task ~sw ~clock config ~request_ids:[ request_id ] in
    check bool "no receipt before the sweep" false
      (outbox_has config ~viewer:Outbox.Every_receipt request_id);
    get (Keeper_receipt_wait_sweep.settle_lost ~base_path:config.base_path ~keeper_name);
    await ~clock task.finished;
    check int "the task resumed" 2 !(task.attempts);
    let receipt_text =
      String.concat ""
        (Outbox.developer_context
           (get
              (Outbox.load
                 ~base_path:config.base_path
                 ~keeper_name
                 ~viewer:Outbox.Every_receipt)))
    in
    check bool "the receipt shows the recorded command" true
      (Astring.String.is_infix ~affix:"sleep 30" receipt_text);
    check bool "and the recorded end" true
      (Astring.String.is_infix ~affix:{|"outcome":"completed"|} receipt_text);
    check bool "and carries it as known arguments" true
      (receipt_arguments config ~request_id
       = Keeper_client_tool_outbox_codec.Known recorded_command);
    get (Keeper_receipt_wait_sweep.settle_lost ~base_path:config.base_path ~keeper_name);
    check int "a second pass resumes nothing more" 2 !(task.attempts))
;;

(* No record of the request means no arguments to echo. The receipt says
   [Unknown]: no value stands in for them, and the text the model reads has no
   empty arguments. *)
let test_run_without_a_record_is_settled_with_unknown_arguments () =
  with_workspace (fun ~sw ~clock config ->
    let request_id = "kmsg-never-recorded" in
    let task = start_waiting_task ~sw ~clock config ~request_ids:[ request_id ] in
    get (Keeper_receipt_wait_sweep.settle_lost ~base_path:config.base_path ~keeper_name);
    await ~clock task.finished;
    check int "the task resumed" 2 !(task.attempts);
    check bool "the receipt carries unknown arguments" true
      (receipt_arguments config ~request_id = Keeper_client_tool_outbox_codec.Unknown);
    let text =
      String.concat ""
        (Outbox.developer_context
           (get
              (Outbox.load
                 ~base_path:config.base_path
                 ~keeper_name
                 ~viewer:Outbox.Every_receipt)))
    in
    check bool "the model reads that they are unknown" true
      (Astring.String.is_infix ~affix:{|"arguments":{"unknown":true}|} text);
    check bool "and the message says why" true
      (Astring.String.is_infix ~affix:"has no record of the run" text);
    check bool "no empty arguments reach the model" false
      (Astring.String.is_infix ~affix:{|"arguments":{}|} text
       || Astring.String.is_infix ~affix:{|"known":{}|} text);
    get (Keeper_receipt_wait_sweep.settle_lost ~base_path:config.base_path ~keeper_name);
    check int "a second pass resumes nothing more" 2 !(task.attempts))
;;

(* The sweep reads the wait, the request record and the outbox, and some time
   later asks the Owner to write the receipt. Meanwhile the wait can arrive
   and the run that waited can read and acknowledge its receipt. The Owner
   writes only while the wait is still pending, so that late sweep writes
   nothing: a second receipt would reach a run that never asked for it. *)
let settle_lost config ~request_id ~writes =
  command_ok
    (Registry.settle_lost_receipt
       ~base_path:config.Workspace.base_path
       ~keeper_name
       ~request_id
       ~retain:(fun () ->
         incr writes;
         Keeper_execute_background.retain_for_wait
           ~base_path:config.base_path
           ~keeper_name
           ~request_id
           ~run:None))
;;

let test_a_late_sweep_after_the_receipt_was_consumed_writes_nothing () =
  with_workspace (fun ~sw ~clock config ->
    let request_id = "kmsg-consumed" in
    let task = start_waiting_task ~sw ~clock config ~request_ids:[ request_id ] in
    get (Outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt") ~base_path:config.base_path ~keeper_name (receipt_for ~request_id));
    notify config;
    await ~clock task.finished;
    get
      (Outbox.acknowledge
         (get
            (Outbox.load
               ~base_path:config.base_path
               ~keeper_name
               ~viewer:(Outbox.Owner_and_unowned task.scope))));
    check bool "the run consumed the receipt" false
      (outbox_has config ~viewer:Outbox.Every_receipt request_id);
    let writes = ref 0 in
    (match settle_lost config ~request_id ~writes with
     | Keeper_chat_receipts.Receipt_without_owner -> ()
     | Keeper_chat_receipts.Receipt_resolved
     | Keeper_chat_receipts.Receipt_already_arrived ->
       fail "a settled execution still owned the request");
    check int "the late sweep wrote nothing" 0 !writes;
    check bool "so no receipt is left for an unrelated run" false
      (outbox_has config ~viewer:Outbox.Unowned_only request_id))
;;

let test_a_late_sweep_while_the_resumed_run_works_writes_nothing () =
  with_workspace (fun ~sw ~clock config ->
    let request_id = "kmsg-in-use" in
    let release, resolve_release = Eio.Promise.create () in
    let task =
      start_waiting_task ~hold_resume:release ~sw ~clock config ~request_ids:[ request_id ]
    in
    get (Outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt") ~base_path:config.base_path ~keeper_name (receipt_for ~request_id));
    notify config;
    await ~clock task.resumed;
    get
      (Outbox.acknowledge
         (get
            (Outbox.load
               ~base_path:config.base_path
               ~keeper_name
               ~viewer:(Outbox.Owner_and_unowned task.scope))));
    let writes = ref 0 in
    (match settle_lost config ~request_id ~writes with
     | Keeper_chat_receipts.Receipt_already_arrived -> ()
     | Keeper_chat_receipts.Receipt_resolved
     | Keeper_chat_receipts.Receipt_without_owner ->
       fail "the arrived wait was not reported as arrived");
    check int "the late sweep wrote nothing" 0 !writes;
    check bool "so no receipt is left for an unrelated run" false
      (outbox_has config ~viewer:Outbox.Every_receipt request_id);
    Eio.Promise.resolve resolve_release ();
    await ~clock task.finished)
;;

(* Two sweeps that overlap, the one a turn starts when it ends and the one the
   maintenance tick starts, ask for the same receipt. One of them writes it. *)
let test_overlapping_sweeps_write_one_receipt () =
  with_workspace (fun ~sw ~clock config ->
    let request_id = "kmsg-overlap" in
    let task = start_waiting_task ~sw ~clock config ~request_ids:[ request_id ] in
    let writes = ref 0 in
    let resolved = ref 0 in
    let sweep () =
      match settle_lost config ~request_id ~writes with
      | Keeper_chat_receipts.Receipt_resolved -> incr resolved
      | Keeper_chat_receipts.Receipt_already_arrived
      | Keeper_chat_receipts.Receipt_without_owner -> ()
    in
    Eio.Fiber.both sweep sweep;
    await ~clock task.finished;
    check int "one sweep wrote the receipt" 1 !writes;
    check int "and one resolved the wait" 1 !resolved)
;;

(* A receipt that cannot be written, by an error or an exception, leaves the
   wait pending and the Owner answering. A later sweep settles it. *)
let test_a_failed_receipt_write_leaves_the_wait_pending () =
  with_workspace (fun ~sw ~clock config ->
    let request_id = "kmsg-write-fails" in
    let task = start_waiting_task ~sw ~clock config ~request_ids:[ request_id ] in
    let settle retain =
      Registry.settle_lost_receipt
        ~base_path:config.Workspace.base_path
        ~keeper_name
        ~request_id
        ~retain
    in
    (match settle (fun () -> Error "disk full") with
     | Error _ -> ()
     | Ok _ -> fail "a write that failed was reported as settled");
    (match settle (fun () -> failwith "boom") with
     | Error _ -> ()
     | Ok _ -> fail "a write that raised was reported as settled");
    check (list string) "the wait is still pending" [ request_id ] (pending_requests config);
    check int "the task did not resume" 1 !(task.attempts);
    get (Keeper_receipt_wait_sweep.settle_lost ~base_path:config.base_path ~keeper_name);
    await ~clock task.finished;
    check int "a sweep that can write settled it" 2 !(task.attempts))
;;

(* The tool reads who owns the request before it answers. A request another
   conversation already waits for is refused with a message the model reads,
   and the owner's record stays as it was. The execution that owns it can call
   again, and a request nobody waits for is accepted. *)
let wait_call config ~execution_scope request_id =
  let meta =
    match
      Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String keeper_name ])
    with
    | Ok meta -> { meta with keeper_id = Some keeper_id }
    | Error detail -> fail detail
  in
  Keeper_tool_receipt_wait.handle
    ~config
    ~meta
    ~execution_scope:(Some execution_scope)
    ~args:(`Assoc [ "request_id", `String request_id ])
;;

let expect_completed label (execution : Keeper_tool_execution.t) =
  match execution.disposition with
  | Tool_result.Completed () -> ()
  | Tool_result.Deferred () | Tool_result.Failed _ ->
    fail (label ^ ": the call did not complete: " ^ execution.raw_output)
;;

let test_a_request_another_conversation_waits_for_is_refused () =
  with_workspace (fun ~sw ~clock config ->
    let release, resolve_release = Eio.Promise.create () in
    let owned =
      submit_background_request ~sw config ~f:(fun ~request_id:_ _ ->
        Eio.Promise.await release;
        answer "done")
    in
    let task = start_waiting_task ~sw ~clock config ~request_ids:[ owned ] in
    let other = Keeper_execution_scope_id.direct_operation (operation_id "kmsg-other-chat") in
    let owner_of request_id =
      get
        (Keeper_receipt_wait_resolution.request_owner
           ~base_path:config.Workspace.base_path
           ~keeper_name
           ~request_id)
    in
    let refused = wait_call config ~execution_scope:other owned in
    (match refused.disposition with
     | Tool_result.Failed Tool_result.Workflow_rejection -> ()
     | Tool_result.Failed _ | Tool_result.Completed () | Tool_result.Deferred () ->
       fail "another conversation's wait was not refused as a workflow rejection");
    check bool "the model reads that another conversation waits" true
      (Astring.String.is_infix ~affix:"Another conversation" refused.raw_output);
    check bool "the refusal records no wait" true
      (Option.is_none refused.terminal_effect_receipt);
    check bool "the owner's record is unchanged" true
      (owner_of owned = Some task.scope);
    check (list string) "and still pending" [ owned ] (pending_requests config);
    expect_completed "the owning execution calls again"
      (wait_call config ~execution_scope:task.scope owned);
    check bool "the repeat does not move the owner" true (owner_of owned = Some task.scope);
    let free =
      submit_background_request ~sw config ~f:(fun ~request_id:_ _ ->
        Eio.Promise.await release;
        answer "done")
    in
    expect_completed "a request nobody waits for"
      (wait_call config ~execution_scope:other free);
    check bool "accepting it records nothing yet" true (owner_of free = None);
    Eio.Promise.resolve resolve_release ())
;;

(* The receipt of an open run is still to come. The sweep reads the request
   record, never a clock. *)
let test_run_with_a_worker_is_left_waiting () =
  with_workspace (fun ~sw ~clock config ->
    let release, resolve_release = Eio.Promise.create () in
    let request_id =
      submit_background_request ~sw config ~f:(fun ~request_id:_ _ ->
        Eio.Promise.await release;
        answer "done")
    in
    let task = start_waiting_task ~sw ~clock config ~request_ids:[ request_id ] in
    get (Keeper_receipt_wait_sweep.settle_lost ~base_path:config.base_path ~keeper_name);
    check int "the sweep left the wait alone" 1 !(task.attempts);
    check bool "and wrote no receipt" false
      (outbox_has config ~viewer:Outbox.Every_receipt request_id);
    Eio.Promise.resolve resolve_release ())
;;

(* A schedule is waited for under its receipt key. The sweep reads the row that
   holds the key, never a clock: a receipt wake that has not ended is left
   alone, and one that ended without its receipt, or that no row holds any more,
   gets an [unfinished] receipt. *)
let actor kind id : Schedule_domain.actor = { id; kind; display_name = None }

let receipt_key_of schedule_id = "schedule-receipt:resume:" ^ schedule_id

let create_receipt_schedule config ~schedule_id =
  match
    Schedule_service.create
      config
      ~now:100.0
      ~runner_tick_sec:1.0
      ~schedule_id
      ~requested_at:100.0
      ~requested_by:(actor Schedule_domain.Human_operator "operator")
      ~scheduled_by:(actor Schedule_domain.Automated_actor keeper_name)
      ~due_at:10_000.0
      ~payload:
        (`Assoc
          [ "kind", `String "masc.keeper_wake"
          ; ( "body"
            , `Assoc
                [ "keeper_name", `String keeper_name
                ; "title", `String "Run result"
                ; "message", `String "check the run"
                ; "delivery", `String "receipt"
                ; "receipt_key", `String (receipt_key_of schedule_id)
                ] )
          ])
      ~source:Schedule_domain.Operator_request
      ()
  with
  | Ok _ -> ()
  | Error err -> fail ("create failed: " ^ Schedule_service.service_error_to_string err)
;;

let cancel_schedule config ~schedule_id =
  match
    Schedule_service.cancel
      config
      ~authority:Schedule_store.Operator_authority
      ~schedule_id
      ~cancelled_by:(actor Schedule_domain.Human_operator "operator")
      ~reason:"fixture"
      ~withdraw_queued_wakes:(fun _ _ -> Ok ())
  with
  | Ok _ -> ()
  | Error err -> fail ("cancel failed: " ^ Schedule_service.service_error_to_string err)
;;

let prune_schedules config =
  match Schedule_service.prune ~scope:All_terminal config with
  | Ok _ -> ()
  | Error err -> fail ("prune failed: " ^ Schedule_service.service_error_to_string err)
;;

let settles_an_ended_schedule ~schedule_id ~prune =
  with_workspace (fun ~sw ~clock config ->
    let receipt_key = receipt_key_of schedule_id in
    create_receipt_schedule config ~schedule_id;
    cancel_schedule config ~schedule_id;
    if prune then prune_schedules config;
    let task = start_waiting_task ~sw ~clock config ~request_ids:[ receipt_key ] in
    check bool "no receipt before the sweep" false
      (outbox_has config ~viewer:Outbox.Every_receipt receipt_key);
    get (Keeper_receipt_wait_sweep.settle_lost ~base_path:config.base_path ~keeper_name);
    await ~clock task.finished;
    check int "the task resumed" 2 !(task.attempts);
    let text =
      String.concat ""
        (Outbox.developer_context
           (get
              (Outbox.load
                 ~base_path:config.base_path
                 ~keeper_name
                 ~viewer:Outbox.Every_receipt)))
    in
    check bool "the receipt says it will not come" true
      (Astring.String.is_infix ~affix:"The receipt will not come" text);
    get (Keeper_receipt_wait_sweep.settle_lost ~base_path:config.base_path ~keeper_name);
    check int "a second pass resumes nothing more" 2 !(task.attempts))
;;

let test_a_schedule_that_ended_without_a_receipt_is_settled () =
  settles_an_ended_schedule ~schedule_id:"sched-ended-without-receipt" ~prune:false
;;

(* The row that held the key was pruned. Nothing will write the receipt, and the
   Keeper's schedule id may be any text. *)
let test_a_key_no_schedule_holds_any_more_is_settled () =
  settles_an_ended_schedule ~schedule_id:"배포 결과 #12" ~prune:true
;;

let test_a_schedule_that_has_not_ended_is_left_waiting () =
  with_workspace (fun ~sw ~clock config ->
    let schedule_id = "sched-still-waiting" in
    create_receipt_schedule config ~schedule_id;
    let receipt_key = receipt_key_of schedule_id in
    let task = start_waiting_task ~sw ~clock config ~request_ids:[ receipt_key ] in
    get (Keeper_receipt_wait_sweep.settle_lost ~base_path:config.base_path ~keeper_name);
    check int "the sweep left the wait alone" 1 !(task.attempts);
    check bool "and wrote no receipt" false
      (outbox_has config ~viewer:Outbox.Every_receipt receipt_key))
;;

module Session = Keeper_official_client_session_store

(* One turn that a client started in its own conversation. *)
let start_client_turn config ~owner_epoch ~client_kind ~runtime_id ~session_id ~turn_id
    ~tools ~at =
  let base_path = config.Workspace.base_path in
  let expected =
    Session.load_reconciled_for_runtime ~base_path ~keeper_name ~client_kind ~runtime_id
      ~current_owner_epoch:(Session.process_epoch ()) ~required_at:at
    |> Result.map_error Agent_core.Error.to_string
    |> get
  in
  let claimed =
    get
      (Session.claim ~base_path ~keeper_name ~expected ~client_kind ~owner_epoch ~runtime_id
         ~tool_surface_sha256:tools ~updated_at:at)
  in
  let active =
    get
      (Session.mark_active ~base_path ~keeper_name ~expected:claimed ~session_id
         ~updated_at:at)
  in
  let starting =
    get
      (Session.mark_turn_starting ~base_path ~keeper_name ~expected:active ~session_id
         ~updated_at:at)
  in
  get
    (Session.mark_turn_started ~base_path ~keeper_name ~expected:starting ~session_id
       ~turn_id ~turn_count:starting.turn_count ~updated_at:at)
;;

let settle_client_turn config ~client_kind ~runtime_id ~session_id ~turn_id ~tools ~at =
  let started =
    start_client_turn config ~owner_epoch:(Session.process_epoch ()) ~client_kind
      ~runtime_id ~session_id ~turn_id ~tools ~at
  in
  ignore
    (get
       (Session.settle ~base_path:config.Workspace.base_path ~keeper_name ~expected:started
          ~session_id ~turn_id ~updated_at:at)
     : Session.t)
;;

(* An earlier process started the turn and stopped before its end. *)
let cut_client_turn config ~client_kind ~runtime_id ~session_id ~turn_id ~tools ~at =
  ignore
    (start_client_turn config ~owner_epoch:"11111111-1111-4111-8111-111111111111"
       ~client_kind ~runtime_id ~session_id ~turn_id ~tools ~at
     : Session.t)
;;

(* A turn on another client takes the primary place in the session store,
   whether it settled or a server stop cut it. The conversation that waits is
   still kept for its own runtime. *)
let test_a_turn_on_another_client_does_not_end_the_wait () =
  with_workspace (fun ~sw ~clock config ->
    ignore
      (start_waiting_task ~sw ~clock config ~request_ids:[ "kmsg-other-client" ]
       : waiting_task);
    settle_client_turn config ~client_kind:Keeper_semantic_execution.Codex
      ~runtime_id:"codex.resume" ~session_id:"resume-session" ~turn_id:"resume-turn"
      ~tools:(Agent_core_sha256.digest_string "resume tools") ~at:1.;
    let goes_on_after turn =
      let admission =
        get
          (Keeper_direct_checkpoint_continuation.load
             ~base_path:config.Workspace.base_path
             ~keeper_name
             ~operation_id:(operation_id "kmsg-receipt-resume")
             ~session_dir:""
             ~session_id:""
             ~from:(fun () -> fail "an official client keeps its own history"))
      in
      check (option string) ("the request goes on in its own conversation after " ^ turn)
        (Some "resume-session")
        (Option.bind admission Keeper_direct_checkpoint_continuation.official_client
         |> Option.map (fun (checkpoint : Keeper_semantic_execution.official_client_checkpoint) ->
           checkpoint.session_id))
    in
    let other_client_turn write ~turn_id ~at =
      write config ~client_kind:Keeper_semantic_execution.Claude_code
        ~runtime_id:"claude.other" ~session_id:"other-session" ~turn_id
        ~tools:(Agent_core_sha256.digest_string "other tools") ~at
    in
    other_client_turn settle_client_turn ~turn_id:"settled-turn" ~at:2.;
    goes_on_after "a turn that settled";
    other_client_turn cut_client_turn ~turn_id:"cut-turn" ~at:3.;
    goes_on_after "a turn that a server stop cut")
;;

(* Requests wait for one approval each. No record answers the first, the
   conversation of the second went on with another turn, and the conversation
   of the third stands where it was left. The server stopped in a later turn on
   a client that none of them uses. One pass answers all of them: the first two
   end and the third goes on. The second ended before it received its decision,
   so a turn takes that one. The third also asked for something that it does not
   stop for, and a turn takes that decision once the request has stopped. The
   answers come before the third has stopped, when nobody can tell yet which of
   its two it stops for. A fourth request was called off with its answer
   there: no turn takes that one, and its approval ends with it. *)
let test_every_approval_wait_gets_its_answer () =
  with_workspace (fun ~sw ~clock config ->
    let base_path = config.Workspace.base_path in
    let module Approval = Keeper_approval_queue in
    let module Semantic = Keeper_semantic_execution in
    ignore
      (get
         (Approval.install_persistence ~base_path
          |> Result.map_error Keeper_approval_queue_result.install_error_to_string)
       : Keeper_approval_queue_result.install_report);
    let meta =
      match get (Keeper_meta_store.read_effective_meta config keeper_name) with
      | Some meta -> meta
      | None -> fail "missing fixture Keeper"
    in
    let tools = Agent_core_sha256.digest_string "approval tools" in
    let storage result =
      get (Result.map_error Keeper_approval_queue_result.storage_error_to_string result)
    in
    (* The Keeper makes this call itself, so the end of a turn is enough to
       settle its approval. *)
    let tool_name = "external-effect" in
    let ask ?command name =
      let submitted =
        storage
          (Approval.submit_pending
             ~keeper_name
             ~tool_name
             ~input:(`Assoc [ "command", `String (Option.value command ~default:name) ])
             ~call_summary:None
             ~base_path
             ~origin:
               (Keeper_approval_origin.direct_operation
                  ~operation_id:(operation_id name)
                  ~turn_ref:(Ids.Turn_ref.make ~trace_id:"trace-waits" ~absolute_turn:1))
             ())
      in
      let stored =
        storage (Approval.observe_waiting_request ~base_path ~id:submitted.approval_id)
        |> Option.get
      in
      submitted.approval_id, stored.waiting_request.input_hash
    in
    let decide decision approval_id =
      ignore
        (get
           (Approval.resolve_with_policy
              ~base_path
              ~id:approval_id
              ~decision
              ~source:Keeper_approval_queue_rules_types.Auto_judge
              ()
            |> Result.map_error Approval.resolve_error_to_string)
         : Keeper_approval_queue_result.resolution_result)
    in
    let approve = decide Keeper_approval_queue_rules_types.Decision.Approve in
    let request name ~client_kind ~runtime_id (approval_id, input_hash) =
      let id = operation_id name in
      let frame =
        Keeper_repetition_snapshot.admit
          Keeper_repetition_snapshot.empty
          (Keeper_repetition_snapshot.Fresh (Keeper_execution_scope_id.direct_operation id))
        |> Result.get_ok
      in
      let obligation =
        get (Semantic.gate_obligation ~approval_id ~tool_name
               ~input_hash:(Agent_core_sha256.of_hex input_hash |> Result.get_ok))
      in
      let waiting =
        get
          (Semantic.official_client_gate_wait
             ~checkpoint:
               { client_kind
               ; runtime_id
               ; session_id = runtime_id
               ; turn_id = "asked"
               ; tool_surface_sha256 = tools
               ; frame
               }
             ~obligations:[ obligation ])
      in
      id, (obligation, waiting)
    in
    let settle ~client_kind ~runtime_id ~turn_id ~at =
      settle_client_turn config ~client_kind ~runtime_id ~session_id:runtime_id ~turn_id
        ~tools ~at
    in
    settle ~client_kind:Semantic.Codex ~runtime_id:"codex.moved" ~turn_id:"asked" ~at:1.;
    settle ~client_kind:Semantic.Codex ~runtime_id:"codex.moved" ~turn_id:"later" ~at:2.;
    settle ~client_kind:Semantic.Claude_code ~runtime_id:"claude.stands" ~turn_id:"asked"
      ~at:3.;
    cut_client_turn config ~client_kind:Semantic.Codex ~runtime_id:"codex.cut"
      ~session_id:"codex.cut" ~turn_id:"cut" ~tools ~at:4.;
    let moved = ask "kmsg-moved" in
    let stands = ask "kmsg-stands" in
    let post = ask ~command:"post a question" "kmsg-stands" in
    let called_off = ask "kmsg-called-off" in
    let refused = ask "kmsg-refused" in
    let module Intake = Keeper_heartbeat_stimulus_intake in
    let lent () =
      Intake.ready_hitl_resolution_peek ~base_path ~keeper_name
      |> Option.map (fun (resolution : Keeper_event_queue.hitl_resolution) ->
        resolution.approval_id)
    in
    let lent_before_it_stopped = ref (Some "not looked") in
    let opens_a_turn (approval_id, (_ : string)) =
      let selection =
        List.find
          (fun (selection : Keeper_event_queue_state.pending_selection) ->
             match selection.source.payload with
             | Keeper_event_queue.Hitl_resolved resolution ->
               String.equal resolution.approval_id approval_id
             | _ -> false)
          (get (Keeper_registry_event_queue.pending_selections_result ~base_path keeper_name))
      in
      match get (Intake.reconcile_spent_selection ~config ~keeper_name selection) with
      | Intake.Selection_actionable -> true
      | Intake.Spent_grant_replay_acknowledged -> false
      | Intake.Tool_result_hint_retired | Intake.Absent_grant_retired _ ->
        fail "an answered approval was retired as something else"
    in
    let answered =
      [ request "kmsg-lost" ~client_kind:Semantic.Codex ~runtime_id:"codex.moved"
          ("approval-without-a-record", String.make 64 'a')
      ; request "kmsg-moved" ~client_kind:Semantic.Codex ~runtime_id:"codex.moved" moved
      ; request "kmsg-stands" ~client_kind:Semantic.Claude_code ~runtime_id:"claude.stands"
          stands
      ]
    in
    let dropped =
      List.map
        (fun (name, asked) ->
           request name ~client_kind:Semantic.Codex ~runtime_id:"codex.moved" asked)
        [ "kmsg-called-off", called_off; "kmsg-refused", refused ]
    in
    let requests = answered @ dropped in
    let every_one count ~of_ (resolver : unit Eio.Promise.u) =
      incr count;
      if !count = List.length of_ then Eio.Promise.resolve resolver ()
    in
    let deferred = ref 0 in
    let ended = ref 0 in
    let not_resumed = ref [] in
    let handed_over = ref [] in
    let all_wait, resolve_all_wait = Eio.Promise.create () in
    let all_ended, resolve_all_ended = Eio.Promise.create () in
    let execute ~sw:_ ~keeper_name:_ ~claim =
      let operation : Chat_operation.t = claim () |> owner_ok |> Option.get in
      let id = operation.operation_id in
      let _, (obligation, waiting) =
        List.find (fun (known, _) -> Chat_operation.Operation_id.equal known id) requests
      in
      match
        command_ok (Registry.direct_gate_state ~base_path ~keeper_name ~operation_id:id)
      with
      | None ->
        if Chat_operation.Operation_id.equal id (operation_id "kmsg-stands")
        then (
          List.iter (fun (approval_id, _) -> approve approval_id) [ moved; stands; post ];
          lent_before_it_stopped := lent ());
        ignore
          (command_ok
             (Registry.defer_direct_gate
                ~base_path
                ~keeper_name
                ~operation_id:id
                ~execution_digest:operation.execution_digest
                ~waiting)
           : Chat_operation.t);
        Keeper_operation_runner.Operation_deferred
      | Some _ ->
        (match
           Keeper_direct_gate_continuation.load ~config ~meta ~operation_id:id ~session_dir:""
             ~from:(fun () -> fail "an official client keeps its own history")
         with
         | Ok (Some admission) ->
           (* The end of a client turn, as [finish_run] writes it. *)
           (match
              get
                (Approval.ensure_settled_continuation_chat_projection
                   ~base_path
                   ~keeper_name
                   ~keep_unused:false
                   ~resolution:(Keeper_direct_gate_continuation.resolution admission))
            with
            | Approval.Continuation_projection_recorded -> ()
            | Approval.(Continuation_projection_not_ready | Continuation_projection_left_for_next_turn) ->
              fail "the slot stayed open");
           command_ok
             (Registry.discharge_direct_gate ~base_path ~keeper_name ~operation_id:id
                ~obligation);
           Keeper_operation_runner.Operation_succeeded { outcome_ref = "went on with its answer" }
         | Ok None -> fail "a claimed request has no wait"
         | Error why ->
           not_resumed := (Chat_operation.Operation_id.to_string id, why) :: !not_resumed;
           (match why with
            | Keeper_direct_gate_continuation.(Next_turn_goes_on (Conversation_elsewhere _)) ->
              Keeper_operation_runner.Operation_handed_over { outcome_ref = "left to the next turn" }
            | Keeper_direct_gate_continuation.(
                Next_turn_goes_on (Could_not_go_on detail)
                | Wait_unreadable detail | Decision_unusable detail) ->
              Keeper_operation_runner.Operation_failed
                { kind = Chat_operation.Turn_invariant
                ; detail
                ; outcome_ref = None
                ; issue = None
                }))
    in
    let runner =
      Keeper_operation_runner.
        { ready = (fun ~keeper_name:_ -> true)
        ; execute
        ; on_execution_settled =
            (fun ~keeper_name:_ ~claimed_operation_id ~operations:_ ~execution ->
               match execution with
               | Operation_deferred -> every_one deferred ~of_:requests resolve_all_wait
               | Operation_handed_over _ ->
                 handed_over := Option.to_list claimed_operation_id @ !handed_over;
                 every_one ended ~of_:answered resolve_all_ended
               | Operation_succeeded _ | Operation_failed _ ->
                 every_one ended ~of_:answered resolve_all_ended)
        ; on_interrupted_by_restart = (fun ~keeper_name:_ ~operations:_ -> ())
        ; on_queued_operation_cancelled = (fun ~keeper_name:_ ~operations:_ -> ())
        }
    in
    get
      (Registry.install_from_store ~sw ~operation_runner:(Some runner) config
       |> Result.map_error Registry.install_error_to_string)
    |> ignore;
    List.iter
      (fun (id, _) ->
         ignore
           (command_ok
              (Registry.submit_operation ~base_path ~keeper_name ~operation_id:id
                 ~source:(`Assoc [ "kind", `String "dashboard" ])
                 ~input:(`Assoc [ "message", `String "Ask before the command" ]))
            : Keeper_operation_inventory.operation_acceptance))
      requests;
    await ~clock all_wait;
    check (option string) "no turn borrows what a request may still stop for" None
      !lent_before_it_stopped;
    check (option string) "a turn borrows what no request stopped for"
      (Some (fst post)) (lent ());
    approve (fst called_off);
    decide (Keeper_approval_queue_rules_types.Decision.Reject "not now") (fst refused);
    List.iter2
      (fun (id, _) asked ->
         ignore
           (command_ok (Registry.cancel_queued_operation ~base_path ~keeper_name id)
            : Chat_operation.t);
         check bool "no turn opens for a request that was called off" false
           (opens_a_turn asked);
         check bool "no start sends its decision again" true
           (Approval.continuation_settled_chat_projection_present ~base_path ~keeper_name
              ~approval_id:(fst asked)))
      dropped
      [ called_off; refused ];
    check bool "its approval ended with it" true
      ((get
          (Approval.approved_resolution_delivery ~base_path ~id:(fst called_off)
           |> Result.map_error Keeper_approval_queue_result.grant_error_to_string))
         .progress
       = Spent None);
    (match Keeper_direct_gate_continuation.reconcile ~config ~meta with
     | Ok () -> ()
     | Error Keeper_direct_gate_continuation.Owner_stopping -> fail "the Owner is stopping"
     | Error (Keeper_direct_gate_continuation.Not_reconciled detail) -> fail detail);
    await ~clock all_ended;
    let outcome (id, _) =
      match command_ok (Registry.exact_operation ~base_path ~keeper_name id) with
      | Some { Chat_operation.state = Chat_operation.Succeeded _; _ } -> "no failure"
      | Some { Chat_operation.state = Chat_operation.Failed _; _ } -> "failed"
      | Some
          { Chat_operation.state =
              Chat_operation.(Queued | Running _ | Cancelled _)
          ; _
          }
      | None -> "no outcome"
    in
    check (list string) "lost, moved on, still there" [ "failed"; "no failure"; "no failure" ]
      (List.map outcome answered);
    check (list string) "the Owner reports the one that is left to the next turn" [ "kmsg-moved" ]
      (List.map Chat_operation.Operation_id.to_string !handed_over);
    let sender_asks_again name =
      match List.assoc_opt name !not_resumed with
      | Some (Keeper_direct_gate_continuation.Decision_unusable _) -> true
      | Some (Keeper_direct_gate_continuation.Next_turn_goes_on _) -> false
      | Some (Keeper_direct_gate_continuation.Wait_unreadable why) -> fail why
      | None -> fail (name ^ " did not end with a reason")
    in
    check bool "nobody can decide the first, so its sender asks again" true
      (sender_asks_again "kmsg-lost");
    check bool "a turn goes on with the decision of the second" false
      (sender_asks_again "kmsg-moved");
    check (list bool) "what no request received opens a turn"
      [ true; false; true ]
      (List.map opens_a_turn [ moved; stands; post ]);
    check (option string) "a turn borrows what the ended request left"
      (Some (fst moved)) (lent ());
    (* A start sends the decisions again that nobody is known to have
       received. *)
    Approval.For_testing.reset_runtime_state ();
    let restarted =
      get
        (Approval.install_persistence ~base_path
         |> Result.map_error Keeper_approval_queue_result.install_error_to_string)
    in
    check int "a received decision is not sent again" 2
      restarted.Keeper_approval_queue_result.replayed_deliveries;
    check bool "what the ended request left opens a turn after a start" true
      (opens_a_turn moved))
;;

let () =
  run
    "keeper receipt wait resume"
    [ ( "arrival"
      , [ test_case "notify resumes the waiting task" `Quick
            test_notify_resumes_the_waiting_task
        ; test_case "one broken automatic wake cannot block an owned receipt" `Quick
            test_owned_delivery_survives_unreadable_automatic_wakes
        ; test_case "a repeated notice changes nothing" `Quick test_arrived_is_safe_to_repeat
        ; test_case "a task waits for every request it named" `Quick
            test_a_task_waits_for_every_request
        ; test_case "a turn on another client does not end the wait" `Quick
            test_a_turn_on_another_client_does_not_end_the_wait
        ] )
    ; ( "approval"
      , [ test_case "every waiting request gets its own answer" `Quick
            test_every_approval_wait_gets_its_answer
        ] )
    ; ( "recipient"
      , [ test_case "a worker finishes after replacement" `Quick test_worker_after_replacement
        ; test_case "a stale wait carries no old command" `Quick
            test_a_stale_wait_carries_no_old_command
        ] )
    ; ( "late sweep"
      , [ test_case "a sweep after the receipt was consumed writes nothing" `Quick
            test_a_late_sweep_after_the_receipt_was_consumed_writes_nothing
        ; test_case "a sweep while the resumed run works writes nothing" `Quick
            test_a_late_sweep_while_the_resumed_run_works_writes_nothing
        ; test_case "overlapping sweeps write one receipt" `Quick
            test_overlapping_sweeps_write_one_receipt
        ; test_case "a failed receipt write leaves the wait pending" `Quick
            test_a_failed_receipt_write_leaves_the_wait_pending
        ] )
    ; ( "lost run"
      , [ test_case "a closed run without a receipt is told again" `Quick
            test_a_closed_run_without_a_receipt_is_told_again
        ; test_case "a run without a record is settled with unknown arguments" `Quick
            test_run_without_a_record_is_settled_with_unknown_arguments
        ; test_case "a run with a worker is left waiting" `Quick
            test_run_with_a_worker_is_left_waiting
        ; test_case "a schedule that ended without a receipt is settled" `Quick
            test_a_schedule_that_ended_without_a_receipt_is_settled
        ; test_case "a key no schedule holds any more is settled" `Quick
            test_a_key_no_schedule_holds_any_more_is_settled
        ; test_case "a schedule that has not ended is left waiting" `Quick
            test_a_schedule_that_has_not_ended_is_left_waiting
        ; test_case "a request another conversation waits for is refused" `Quick
            test_a_request_another_conversation_waits_for_is_refused
        ] )
    ]
;;
