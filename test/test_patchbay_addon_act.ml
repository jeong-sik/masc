(** A patch cable into [addon:<run>/<installation>.in.act:<action_id>] through
    the real engine, runtime, Lane add-on runtime and receipt ledger: patch
    TOML, declaration, reconcile, action queue and receipts are real. Only the
    worker is replaced, and its action can be held on a barrier. *)
open Alcotest
open Masc
module Runtime = Lane_addon_runtime
module AC = Patchbay_addon_chain

let () = Mirage_crypto_rng_unix.use_default ()

let unwrap = function Ok value -> value | Error message -> fail message

let emit ~config envelope =
  Patchbay_runtime.emit_trigger ~config envelope
  |> Result.map_error Patchbay_runtime.emit_error_to_string
  |> unwrap
let member = Yojson.Safe.Util.member
let text key json = member key json |> Yojson.Safe.Util.to_string
let write path bytes =
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun channel -> output_string channel bytes)
let with_env name value f =
  let previous = Sys.getenv_opt name in Unix.putenv name value;
  Fun.protect ~finally:(fun () -> Unix.putenv name (Option.value ~default:"" previous)) f

let obj fields = `Assoc fields
let str value = `String value
let object_schema properties =
  obj [ "type", str "object"; "properties", obj properties
      ; "required", `List (List.map (fun (name, _) -> str name) properties)
      ; "additionalProperties", `Bool false ]
let string_schema = obj [ "type", str "string" ]
(* The action body a patch cable sends (RFC patch-cable §2 rule 4). A worker
   whose schema asks for anything else refuses the cable's action. *)
let action_schema =
  object_schema
    [ "context", object_schema [ "instance_id", string_schema; "incarnation", string_schema ]
    ; "request_id", string_schema
    ; "action", object_schema
        [ "action_id", string_schema
        ; "refs", obj [ "type", str "array"; "items", object_schema
            [ "kind", string_schema; "id", string_schema; "revision_digest", string_schema ] ]
        ; "subject_key", string_schema
        ; "source_event_id", string_schema
        ; "patch_id", string_schema
        ; "cable_id", string_schema ] ]

let package_manifest ~action_tool = Printf.sprintf {|id="composer-package"
revision="1"
title="Patch cable act fixture"
contributions=["observe","act"]
image="fixture/image"
command=["fixture"]
[world.actions]
tool="%s"
[world.outputs.rows]
all_lanes = true
[resources]
cpus=0.5
memory_bytes=67108864
pids=16
max_reply_bytes=65536
|} action_tool
let manifest = package_manifest ~action_tool:"lane_act"
let declaration ~enabled =
  Printf.sprintf "id=\"composer\"\nenabled=%b\nrun_id=\"desk\"\nmanifest_path=\"../../package.toml\"\n[binding]\nsources=[]\n"
    enabled

let patch = {|[patch]
name = "Act chain"
description = ""
enabled = true
operator_authority = true

[[cables]]
id = "submitted-acts"
from = "domain:tasks.out.task_submitted"
to = "addon:desk/composer.in.act:compose"
wake = "now"
exclude_actor = false

[[cables]]
id = "composed-tells-reader"
from = "addon:desk/composer.out.action_completed:compose"
to = "keeper:reader.in.inbox"
wake = "carry"
when = "any"
exclude_actor = false
|}

(* A second patch: the installation's [rows] output tells the reader. *)
let output_patch = {|[patch]
name = "Output chain"
description = ""
enabled = true
operator_authority = false

[[cables]]
id = "rows-tell-reader"
from = "addon:desk/composer.out.rows"
to = "keeper:reader.in.inbox"
wake = "carry"
when = "any"
exclude_actor = false
|}

(* The worker: the arguments of every action it ran, newest first, and a
   barrier its action waits on. *)
type worker = { calls : Yojson.Safe.t list ref; barrier : unit Eio.Promise.t option ref;
                observations : int ref; observation_barrier : unit Eio.Promise.t option ref }

let output : Lane_addon_types.output = { rows = []; coverage = [] }

let observed_output package sequence =
  let row lane_id : Lane_addon_types.row =
    {id=lane_id;lane_id;kind=Value;title=lane_id ^ string_of_int sequence;
     observed_at=float_of_int sequence;subject_id="sample";clock=None;actor=None;
     fields=[];evidence=[];related_ids=[]} in
  if List.mem_assoc "review" package.Lane_addon_types.outputs then
    {output with rows=[row "selected";row "private"]}
  else output

let backend ?(before_creation=Fun.id) ?(before_start=Fun.id) worker : Runtime.For_testing.backend = {
  start = (fun ~sw:_ ~state_owner:_ ~instance_id ~installation_id:_ ~package ~binding:_ ~on_authority ~is_live_instance:_ ~on_created ->
    let connection : Runtime.For_testing.connection = {browser=None;
        await_exit = (fun () -> Eio.Fiber.await_cancel ());
        resolved_image = (match Lane_addon_engine.image_of_inspect Lane_addon_types.Docker ("sha256:" ^ String.make 64 'a') with
          | Ok image -> Some image | Error detail -> Alcotest.fail detail);
      observe = (fun ~binding:_ ~sources:_ ->
        incr worker.observations;
        Option.iter Eio.Promise.await !(worker.observation_barrier);
        Ok (observed_output package !(worker.observations)));
      exported_tools = (fun () ->
        List.map (fun name -> Mcp_protocol.Mcp_types.tool_of_yojson
          (obj ["name",str name;"description",str "fixture export";"inputSchema",object_schema []]) |> unwrap)
          package.exported_tools);
      call_exported_tool = (fun ~on_result:_ ~on_dispatch:_ ~authorize:_ ~principal:_ ~name:_ ~arguments:_ ->
        Error (Lane_addon_call_context.Transport_error "no exported tools"));
      operator_schema=(fun () -> None);
      observation_effect=(fun _ -> Lane_addon_call_context.May_change);
      call_operator=(fun ~admit:_ ~arguments:_ -> Error Lane_addon_worker_protocol.Operator_unavailable);
      action_schema = (fun () -> Option.map (fun _ -> action_schema) package.action_tool);
      act = (fun ~arguments ->
        worker.calls := arguments :: !(worker.calls);
        Option.iter Eio.Promise.await !(worker.barrier);
        (* Store a different key order than the canonical result that the
           Patchbay receipt hashes when the worker confirms. *)
        Ok { Lane_addon_action.status = Package_confirmed;
             result = obj [ "composed", `Bool true; "accepted", `Bool true ]; output });
      stop = (fun () -> Ok (Lane_addon_lifecycle.Released
        { engine = Lane_addon_lifecycle.Docker_engine "fixture-engine"; container_id = Some instance_id }));
      resource = Lane_addon_lifecycle.Container_resource instance_id; host = None } in
    ignore (on_authority (Lane_addon_lifecycle.Container_authority
      { runtime = Lane_addon_types.Docker; engine = Lane_addon_lifecycle.Docker_engine "fixture-engine" }));
    before_creation ();
    on_created connection;
    before_start ();
    Ok connection);
  package_ready = (fun ~package:_ -> Ok ());
  acquire = (fun ~access:_ ~store:_ ~package:_ ~resolve_machine_output:_ ~resolve_lane_output:_ ~read_browser_document:_ ~binding:_ -> Ok (`List []));
  recover_stop = (fun ~state_owner:_ ~instance_id:_ ~authority ~resource ->
    match authority, resource with
    | Lane_addon_lifecycle.Container_authority { engine; _ }, None ->
      Ok (Lane_addon_lifecycle.Released { engine; container_id = None })
    | Lane_addon_lifecycle.Container_authority { engine; _ },
        Some (Lane_addon_lifecycle.Container_resource id) ->
      Ok (Lane_addon_lifecycle.Released { engine; container_id = Some id })
    | Lane_addon_lifecycle.Container_authority _, Some (Lane_addon_lifecycle.Native_resource _)
    | Lane_addon_lifecycle.Native_admission _, (None | Some _) ->
      Error (Lane_addon_lifecycle.Cleanup_unconfirmed "container fixture cannot release native resources"));
  condition_met = (fun ~runtime:_ _ -> true);
  sweep = (fun ~runtime:_ ~is_live_instance:_ -> Ok []) }

let await clock predicate =
  let rec loop () = if predicate () then () else (Eio.Time.sleep clock 0.001; loop ()) in loop ()

let live_instance config =
  let inventory = Runtime.inventory ~config in
  List.find_map (fun (instance : Runtime.inventory_instance) ->
    match instance.presence, instance.configuration with
    | Runtime.Live, Some owner when String.equal owner.id "composer" -> Some instance.instance_id
    | (Runtime.Live | Runtime.Retained), (Some _ | None) -> None) inventory.instances

let first_observation config instance =
  let store = Lane_addon_store.of_config config in
  match (Lane_addon_store.read_binding store ~instance_id:instance |> unwrap).readable with
  | [json] -> let _, seq, _ = Lane_addon_store.binding_sequence json |> unwrap in seq > 0
  | [] | _ :: _ :: _ -> false

(* A task submission carrying one revision of the task. *)
let submitted ~task ~revision : Patchbay_signal.trigger_envelope =
  { causes = []; event_id = "ev-" ^ task ^ "-" ^ revision
  ; source = Patchbay_first_class.Mod_tasks
  ; subject_key = task
  ; fact = Patchbay_signal.Task_submitted
  ; refs = [ { Patchbay_first_class.kind = Patchbay_first_class.Task_ref; id = task; revision_digest = revision } ]
  ; actor = Some "submitter" }

(* Routes the submission and returns the request id of the one act it fired. *)
let fire config envelope =
  let effects = emit ~config envelope in
  match List.filter_map (function
      | Patchbay_engine.Trigger_addon_act { request_id; cable_id; _ } -> Some (cable_id, request_id)
      | Patchbay_engine.Wake_keeper _ | Patchbay_engine.Enqueued_group_inbox _
      | Patchbay_engine.Emit_derived_trigger _ | Patchbay_engine.Quorum_understaffed _
      | Patchbay_engine.Trigger_addon_refresh _ | Patchbay_engine.Trigger_fusion_deliberate _ -> None) effects with
  | [ "submitted-acts", request_id ] -> request_id
  | acts -> failf "expected one act on submitted-acts, got %d" (List.length acts)

type closed = Open | Confirmed | Aborted | Missing

let ledger config request_id =
  match AC.read_receipt ~masc_dir:(Workspace.masc_dir config) ~request_id |> unwrap with
  | None -> Missing
  | Some (receipt : AC.chain_receipt) ->
    match receipt.phase with
    | AC.Emitted (AC.Action_confirmed _) -> Confirmed
    | AC.Emitted (AC.Action_aborted _) -> Aborted
    | AC.Waiting_for_worker | AC.Preparing_dispatch | AC.Dispatched_to_worker | AC.Settled_pending_emit _ -> Open

let closed = testable (fun ppf value -> Format.pp_print_string ppf (match value with
  | Open -> "open" | Confirmed -> "confirmed" | Aborted -> "aborted" | Missing -> "missing")) ( = )

let confirmed_pending_emit config request_id =
  match AC.read_receipt ~masc_dir:(Workspace.masc_dir config) ~request_id |> unwrap with
  | Some {phase=AC.Settled_pending_emit (AC.Action_confirmed _);_} -> true
  | None | Some {phase=AC.Emitted _ | AC.Waiting_for_worker | AC.Preparing_dispatch | AC.Dispatched_to_worker
                       | AC.Settled_pending_emit (AC.Action_aborted _);_} -> false

(* What the reader's inbox carries, as stored. *)
let carried ~config_root =
  let path = Patchbay_runtime.carry_file_path ~config_root ~keeper_name:"reader" |> unwrap in
  if not (Sys.file_exists path) then []
  else
    In_channel.with_open_bin path In_channel.input_all |> Yojson.Safe.from_string
    |> member "items" |> Yojson.Safe.Util.to_list

(* The reader's carried deliveries: the cable and the pointer each one holds. *)
let told_reader ~config_root =
  carried ~config_root |> List.map (fun item ->
    text "cable_id" item,
    member "refs" item |> Yojson.Safe.Util.to_list |> List.map (fun ref_ -> text "kind" ref_, text "id" ref_))

(* The completion carries the act's output and, after it, the Task the act
   answered, so a Join keys it under that Task. *)
let completion_for subject =
  [ "composed-tells-reader", [ "addon_output", "desk/composer:act:compose"; subject ] ]
let completion ~task = completion_for ("task", task)
let rows_committed = "rows-tell-reader", [ "addon_output", "desk/composer:rows" ]
let delivery = list (pair string (list (pair string string)))

(* A declared installation [composer] on run [desk] with a live worker, the
   patch above, and the runtime installed as the server installs it. *)
let with_chain_env ?(manifest = manifest) ?(declaration = declaration) ?(initial_patch = patch)
    ?before_creation ?before_start
    ?(with_workspace = fun _root f -> f ())
    ?(with_runtime = fun ~root:_ ~env:_ ~sw:_ f -> f ()) f =
  let root = Filename.temp_dir "patchbay-addon-act-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    Masc_test_deps.with_private_home ~root @@ fun () ->
    let config_root = Filename.concat root ".masc/config" in
    let directory = Filename.concat config_root "lane-addons" in
    write (Filename.concat root ".masc/package.toml") manifest;
    write (Filename.concat directory "composer.toml") (declaration ~enabled:true);
    write (Filename.concat config_root "patches/act-chain.toml") initial_patch;
    with_env "MASC_BASE_PATH" root (fun () ->
    with_env "MASC_CONFIG_DIR" config_root (fun () ->
    with_env "MASC_TEST_ALLOW_CONFIG_PATH_OVERRIDE" "true" (fun () ->
      Eio_main.run (fun env ->
        Masc_test_deps.with_server_eio_ready @@ fun () ->
        Fs_compat.set_fs (Eio.Stdenv.fs env);
        let clock = Eio.Stdenv.clock env in
        Eio.Time.with_timeout_exn clock 20. (fun () -> Eio.Switch.run (fun sw ->
          Eio_context.with_test_env ~sw ~net:(Eio.Stdenv.net env) ~clock
            ~mono_clock:(Eio.Stdenv.mono_clock env) (fun () ->
              with_runtime ~root ~env ~sw @@ fun () ->
              Runtime.For_testing.reset ();
              let config = Workspace.default_config root in
              ignore (Workspace.init config ~agent_name:(Some "test"));
              Patchbay_runtime.register_active_config config;
              Patchbay_runtime.install ();
              let worker = { calls = ref []; barrier = ref None; observations = ref 0; observation_barrier = ref None } in
              let reconcile () = ignore (Runtime.reconcile_configuration ~config ~directory |> unwrap) in
              let declare ~enabled =
                write (Filename.concat directory "composer.toml") (declaration ~enabled);
                reconcile () in
              with_workspace root @@ fun () ->
              Runtime.For_testing.with_backend (backend ?before_creation ?before_start worker) (fun () ->
                reconcile ();
                await clock (fun () -> Option.is_some (live_instance config));
                let instance = Runtime.inventory ~config |> fun inventory ->
                  List.find (fun (row:Runtime.inventory_instance) ->
                    Some row.instance_id = live_instance config) inventory.instances in
                let applied = Option.get instance.configuration in
                (* Reconcile is not sufficient when the server's Eio runtime
                   has not been enabled: current-revision ownership deliberately
                   refuses that state before a host credential is selected. *)
                ignore (Runtime.installation_keeper_owner_at_revision ~config
                  ~installation_id:applied.id ~run_id:instance.run_id
                  ~configuration_revision:applied.revision |> unwrap);
                (* The live entry exists before the backend starts. Its
                   first committed observation follows actual startup.
                   Only the explicit startup test owns those barriers. *)
                if Option.is_none before_creation && Option.is_none before_start then
                  await clock (fun () -> first_observation config instance.instance_id);
                f ~env ~sw ~clock ~config ~config_root ~worker ~declare;
                Sys.remove (Filename.concat directory "composer.toml");
                reconcile ())))))))))

let with_chain ?manifest ?declaration ?initial_patch ?with_workspace ?with_runtime f =
  with_chain_env ?manifest ?declaration ?initial_patch ?with_workspace ?with_runtime
    (fun ~env:_ ~sw:_ -> f)

let start_recovery ~sw process_mgr ?stdout ?(arguments=[]) mode base_path =
  let exe = Unix.realpath Sys.executable_name in
  Eio.Process.spawn ~sw process_mgr ?stdout (exe :: mode :: base_path :: arguments)

let await_recovery process expected =
  match Eio.Process.await process with
  | `Exited actual -> check int "fresh recovery exited at its expected boundary" expected actual
  | `Signaled signal -> failf "fresh recovery interrupted by signal %d" signal

let test_a_cable_into_in_act_runs_the_action_and_publishes_its_completion () =
  with_chain (fun ~clock ~config ~config_root ~worker ~declare:_ ->
    let hold, release = Eio.Promise.create () in
    worker.barrier := Some hold;
    let envelope = submitted ~task:"task-1" ~revision:"rev-1" in
    let request_id = fire config envelope in
    await clock (fun () -> List.length !(worker.calls) = 1);
    let arguments = List.hd !(worker.calls) in
    check string "the worker is asked under the engine's request id" request_id (text "request_id" arguments);
    let action = member "action" arguments in
    check (list string) "the action names its cable and what fired it"
      [ "compose"; "task-1"; envelope.event_id; "act-chain"; "submitted-acts" ]
      (List.map (fun key -> text key action) [ "action_id"; "subject_key"; "source_event_id"; "patch_id"; "cable_id" ]);
    check (list (pair string string)) "and carries the pointer, not the task's text" [ "task", "task-1" ]
      (member "refs" action |> Yojson.Safe.Util.to_list |> List.map (fun ref_ -> text "kind" ref_, text "id" ref_));
    check closed "the receipt stays open while the worker runs" Open (ledger config request_id);
    check delivery "nothing is published before the worker finishes" [] (told_reader ~config_root);
    Eio.Promise.resolve release ();
    await clock (fun () -> ledger config request_id = Confirmed);
    check delivery "the completion reaches the cable after it" (completion ~task:"task-1")
      (told_reader ~config_root);
    check int "the worker ran the action once" 1 (List.length !(worker.calls)))

let test_a_worker_that_ends_first_closes_the_receipt_and_publishes_nothing () =
  with_chain (fun ~clock ~config ~config_root ~worker ~declare ->
    let hold, _ = Eio.Promise.create () in
    worker.barrier := Some hold;
    let request_id = fire config (submitted ~task:"task-2" ~revision:"rev-1") in
    await clock (fun () -> List.length !(worker.calls) = 1);
    declare ~enabled:false;
    await clock (fun () -> ledger config request_id = Aborted);
    check delivery "an action whose outcome is unknown publishes no completion" [] (told_reader ~config_root);
    declare ~enabled:true;
    await clock (fun () -> Option.is_some (live_instance config));
    Patchbay_runtime.recover_addon_acts ~config;
    check int "and it is not sent to the next worker" 1 (List.length !(worker.calls)))

let test_recovery_settles_a_receipt_a_stopped_server_left_open () =
  with_chain (fun ~clock ~config ~config_root ~worker ~declare:_ ->
    (* A server that stops before it hears the worker finish leaves the receipt
       as it was when the action was handed over. *)
    let request_id =
      Runtime.For_testing.with_action_settled_observer
        (fun ~base_path:_ ~instance_id:_ ~request_id:_ ~requester:_ -> ())
        (fun () ->
          let request_id = fire config (submitted ~task:"task-3" ~revision:"rev-1") in
          let instance_id = Option.get (live_instance config) in
          await clock (fun () ->
            match Runtime.retained_action ~config ~instance_id ~request_id |> unwrap with
            | Some receipt -> receipt.state = Lane_addon_action.Confirmed
            | None -> false);
          request_id) in
    check closed "the receipt is still open" Open (ledger config request_id);
    check delivery "and its completion was never published" [] (told_reader ~config_root);
    Patchbay_runtime.recover_addon_acts ~config;
    check closed "recovery reads the worker's answer" Confirmed (ledger config request_id);
    check delivery "and publishes the completion" (completion ~task:"task-3") (told_reader ~config_root);
    Patchbay_runtime.recover_addon_acts ~config;
    check delivery "a second recovery owes nothing" (completion ~task:"task-3")
      (told_reader ~config_root);
    check int "the worker ran the action once" 1 (List.length !(worker.calls)))

(* A settle told by the worker and one made by recovery can both read the same
   owed completion and publish it. The second carries the same event and the
   same revision, and the cable must not deliver it again. *)
let test_a_completion_published_twice_is_delivered_once () =
  with_chain (fun ~clock ~config ~config_root ~worker:_ ~declare:_ ->
    let request_id = fire config (submitted ~task:"task-4" ~revision:"rev-1") in
    await clock (fun () -> ledger config request_id = Confirmed);
    check delivery "the completion is delivered" (completion ~task:"task-4") (told_reader ~config_root);
    let item = List.hd (carried ~config_root) in
    let pointer ref_ : Patchbay_first_class.payload_ref =
      match Patchbay_first_class.payload_ref_kind_of_string (text "kind" ref_) with
      | Some kind -> { kind; id = text "id" ref_; revision_digest = text "revision_digest" ref_ }
      | None -> Alcotest.fail ("unknown ref kind " ^ text "kind" ref_) in
    let again : Patchbay_signal.trigger_envelope =
      { causes = []; event_id = text "event_id" item
      ; source = Patchbay_first_class.Mod_addon { run_id = "desk"; installation_id = "composer" }
      ; subject_key = text "subject_key" item
      ; fact = Patchbay_signal.Addon_action_completed { action_id = "compose" }
      ; refs = member "refs" item |> Yojson.Safe.Util.to_list |> List.map pointer
      ; actor = None } in
    ignore (emit ~config again);
    check delivery "the same completion published again is not delivered again" (completion ~task:"task-4")
      (told_reader ~config_root))

(* The action's result carries an output, and the installation commits it as
   its next observation. The attach observation may or may not come after the
   patch is written, so the deliveries are compared as a set: each commit names
   the same cable and the same pointer id. *)
let test_a_committed_observation_reaches_the_cable_from_its_output () =
  with_chain (fun ~clock ~config ~config_root ~worker:_ ~declare:_ ->
    write (Filename.concat config_root "patches/out-chain.toml") output_patch;
    let request_id = fire config (submitted ~task:"task-5" ~revision:"rev-1") in
    await clock (fun () -> ledger config request_id = Confirmed);
    await clock (fun () -> List.mem rows_committed (told_reader ~config_root));
    check delivery "the output and the completion each reach their own cable"
      (List.sort_uniq compare (rows_committed :: completion ~task:"task-5"))
      (List.sort_uniq compare (told_reader ~config_root));
    let revisions = carried ~config_root |> List.filter_map (fun item ->
      if String.equal (text "cable_id" item) "rows-tell-reader"
      then Some (text "event_id" item, member "refs" item |> Yojson.Safe.Util.to_list |> List.map (text "revision_digest"))
      else None) in
    check int "each commit delivered is its own event" (List.length revisions)
      (List.length (List.sort_uniq compare (List.map fst revisions)));
    check int "and its own revision" (List.length revisions)
      (List.length (List.sort_uniq compare (List.map snd revisions))))

let test_with_no_live_worker_nothing_is_sent_and_no_receipt_is_written () =
  with_chain (fun ~clock ~config ~config_root ~worker ~declare ->
    declare ~enabled:false;
    await clock (fun () -> Option.is_none (live_instance config));
    let request_id = fire config (submitted ~task:"task-4" ~revision:"rev-1") in
    check closed "no receipt" Missing (ledger config request_id);
    check int "no action" 0 (List.length !(worker.calls));
    check delivery "no completion" [] (told_reader ~config_root))

let goal_refresh config config_root =
  write (Filename.concat config_root "patches/refresh.toml")
    "[patch]\nname=\"Refresh\"\nenabled=true\noperator_authority=false\n\n[[cables]]\nid=\"ask-observation\"\nfrom=\"goal:obs-goal.out.criterion_reviewed\"\nto=\"addon:desk/composer.in.refresh\"\n";
  let env = Patchbay_producer.envelope (Goal_recorded { event_id="goal-observe-1";
    goal_id="obs-goal"; move=Criterion_reviewed; revision_digest="revision-1"; actor=None }) in
  Patchbay_runtime.emit_goal_row ~config ~now:45. env
  |> Result.map_error Patchbay_runtime.emit_error_to_string |> unwrap |> ignore

let pending config_root =
  let path = Patchbay_runtime.state_file_path ~config_root in
  Fs_compat.load_file path |> Yojson.Safe.from_string |> Patchbay_engine.state_of_yojson |> unwrap
  |> Patchbay_engine.pending_deliveries

let retry config = Patchbay_runtime.retry_pending_deliveries ~config
  |> Result.map_error Patchbay_runtime.emit_error_to_string |> unwrap

let test_live_retry_after_interrupted_settlement () =
  with_chain (fun ~clock ~config ~config_root ~worker ~declare:_ ->
    let hold, release = Eio.Promise.create () in
    worker.barrier := Some hold;
    let settled, signal = Eio.Promise.create () in
    let request_id = Runtime.For_testing.with_action_settled_observer
      (fun ~base_path:_ ~instance_id:_ ~request_id ~requester:_ ->
        Eio.Promise.resolve signal request_id) (fun () ->
        let id = fire config (submitted ~task:"interrupted-result" ~revision:"one") in
        await clock (fun () -> !(worker.calls) <> []);
        check bool "the engine handed off the action" true (pending config_root = []);
        retry config;
        check closed "a worker still running remains responsible" Open (ledger config id);
        worker.barrier := None;
        Eio.Promise.resolve release ();
        check string "the worker durably committed the same request" id (Eio.Promise.await settled);
        id) in
    let path = AC.receipt_path ~masc_dir:(Workspace.masc_dir config) ~request_id |> unwrap in
    let original = Fs_compat.load_file path in
    Fun.protect ~finally:(fun () -> write path original) (fun () ->
      write path "{";
      Patchbay_addon_host.settle ~config ~request_id;
      Patchbay_addon_host.retry_publications ~config;
      Sys.remove path;
      Patchbay_addon_host.retry_publications ~config;
      check delivery "neither unreadability nor absence proves a terminal" [] (told_reader ~config_root));
    retry config;
    check closed "ordinary retry reconciled the original worker" Confirmed (ledger config request_id);
    retry config;
    check delivery "one original completion" (completion ~task:"interrupted-result") (told_reader ~config_root);
    check int "the worker was never asked again" 1 (List.length !(worker.calls)))

(* A fresh process can only observe the native ledger and the engine file.
   [cut] exits after every original receiver accepted, before the source ACK.
   A competing process runs while this publisher still owns that exact request. *)
let terminal_child ~cut base_path =
  Eio_main.run (fun env ->
    Masc_test_deps.with_server_eio_ready @@ fun () ->
    Masc_test_deps.init_eio_clock env;
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let clock = Eio.Stdenv.clock env in
    Eio.Switch.run (fun sw ->
      Eio_context.with_test_env ~sw ~net:(Eio.Stdenv.net env) ~clock
        ~mono_clock:(Eio.Stdenv.mono_clock env) (fun () ->
          let config = Workspace.default_config base_path in
          Patchbay_runtime.register_active_config config;
          Patchbay_runtime.install ();
          let recover () =
            Patchbay_runtime.recover_addon_acts ~config;
            retry config in
          if cut then Patchbay_addon_host.For_testing.with_before_terminal_ack (fun () ->
            write (Filename.concat base_path "terminal-receivers-accepted") "accepted";
            Eio.Time.with_timeout_exn clock 12. (fun () ->
              await clock (fun () -> Sys.file_exists (Filename.concat base_path "terminal-end-process")));
            Unix._exit 73) recover
          else recover ())))

(* Preserve the engine under its real writer lock. A concurrent named output
   can replace malformed file contents by atomic rename; a directory at the
   state pathname refuses both admission and those competing writers. *)
let with_unavailable_terminal_engine path f =
  let locked action =
    match File_lock_eio.with_durable_lock_observed
        ~lock_path:(File_lock_eio.lock_file_path path) action with
    | Lock_not_acquired error -> fail (File_lock_eio.durable_lock_error_to_string error)
    | Body_completed {value;release_error=None} -> value
    | Body_completed {release_error=Some error;_} -> fail (File_lock_eio.durable_lock_error_to_string error) in
  let backup = path ^ ".fixture-original" in
  locked (fun () -> Unix.rename path backup; Unix.mkdir path 0o700);
  Fun.protect
    ~finally:(fun () -> locked (fun () -> Unix.rmdir path; Unix.rename backup path)) f

let test_confirmed_terminal_crosses_a_receiver_ack_crash () =
  with_chain_env (fun ~env ~sw ~clock ~config ~config_root ~worker ~declare:_ ->
    let base = config.Workspace.base_path in
    let config_path = Filename.concat config_root "patches/act-chain.toml" in
    let state_path = Patchbay_runtime.state_file_path ~config_root in
    let state () = Fs_compat.load_file state_path |> Yojson.Safe.from_string
      |> Patchbay_engine.state_of_yojson |> unwrap in
    let schedules () =
      let s = Schedule_store.read_state_result config |> Result.map_error Schedule_store.read_error_to_string |> unwrap in
      List.filter (fun (row:Schedule_domain.schedule_request) ->
        String.starts_with ~prefix:"patchbay:act-chain/" row.requested_by.id) s.schedules in
    let cable id keeper wake = Printf.sprintf
      "\n[[cables]]\nid = \"%s\"\nfrom = \"addon:desk/composer.out.action_completed:compose\"\nto = \"keeper:%s.in.inbox\"\nwake = \"%s\"\nexclude_actor = false\n" id keeper wake in
    let active = String.split_on_char '\n' patch |> List.map (function
      | "wake = \"carry\"" -> "wake = \"now\"" | line -> line) |> String.concat "\n" in
    write config_path (active ^ cable "original-carry" "slow-reader" "carry");
    let held_path = Patchbay_runtime.carry_file_path ~config_root ~keeper_name:"slow-reader" |> unwrap in
    write held_path "unavailable original carry receiver";
    let source = submitted ~task:"terminal-cut" ~revision:"before" in
    let held,release = Eio.Promise.create () in
    worker.barrier := Some held;
    let awaiting = confirmed_pending_emit config in
    let request_id = Runtime.For_testing.with_action_settled_observer
      (fun ~base_path:_ ~instance_id:_ ~request_id:_ ~requester:_ -> ()) (fun () ->
        let id = fire config source in
        let instance_id = Option.get (live_instance config) in
        await clock (fun () -> List.length !(worker.calls) = 1);
        (* The actual request is already owned by the native worker, but it
           cannot complete before the engine obstruction is in place. *)
        with_unavailable_terminal_engine state_path (fun () ->
          worker.barrier := None;
          Eio.Promise.resolve release ();
          await clock (fun () -> match Runtime.retained_action ~config ~instance_id ~request_id:id |> unwrap with
            | Some row -> row.state = Lane_addon_action.Confirmed | None -> false);
          Patchbay_runtime.recover_addon_acts ~config;
          check bool "the confirmed native source survives failed engine admission" true (awaiting id);
          check bool "no concurrent writer can replace the engine obstruction" true (Sys.is_directory state_path);
          check int "no receiver is selected before durable engine admission" 0 (List.length (schedules ())));
        id) in
    let event_id = AC.completed_event_id ~request_id |> unwrap in
    let awaiting () = awaiting request_id in
    retry config;
    let original = match schedules () with [row] -> row | [] | _::_::_ -> fail "expected one original active schedule" in
    let remaining = Patchbay_engine.terminal_source_deliveries (state ()) ~event_id in
    (match remaining with
     | [row] ->
         (match row.target with
          | Keeper {name; wake;_} ->
              check string "the committed plan retains its original recipient" "slow-reader" name;
              check bool "the refused delivery is still carry" true (wake = Wake_carry)
          | Addon_refresh _ | Addon_observation _ | Addon_act _ | Fusion _ -> fail "expected the original Keeper")
     | rows -> failf "the committed plan must own only the refused original carry, got %d receivers" (List.length rows));
    check bool "one of two original receivers is outstanding" true (awaiting ());
    write config_path (active ^ cable "installed-later" "new-reader" "now");
    Sys.remove held_path;
    await clock (fun () -> Time_compat.now () > original.due_at +. 1.1);
    let start mode = start_recovery ~sw (Eio.Stdenv.process_mgr env) mode base in
    let first = start "--cut-addon-terminal" in
    Fun.protect ~finally:(fun () -> write (Filename.concat base "terminal-end-process") "release"; await_recovery first 73)
      (fun () ->
        await clock (fun () -> Sys.file_exists (Filename.concat base "terminal-receivers-accepted"));
        await_recovery (start "--recover-addon-terminal") 0;
        check bool "competing recovery cannot close the emitter owning this publication" true (awaiting ());
        let ready = Patchbay_engine.ready_terminal_sources (state ()) in
        (match ready with
         | [event] ->
             check string "the retained source is the original completion" event_id event.event_id;
             check bool "the original Task is still a cause of that completion" true
               (List.exists (fun (root:Patchbay_signal.causal_root) -> root.root_event_id = source.event_id) event.causes)
         | _ -> fail "both native receiver ACKs must leave one original source waiting for its own ACK"));
    await_recovery (start "--recover-addon-terminal") 0;
    await_recovery (start "--recover-addon-terminal") 0;
    check closed "the restarted publisher durably acknowledged the original completion" Confirmed (ledger config request_id);
    check int "the producer ACK releases its engine custody" 0 (List.length (Patchbay_engine.ready_terminal_sources (state ())));
    check (list (pair string (float 0.))) "no new due time and no newly wired recipient on replay"
      [original.schedule_id,original.due_at] (schedules () |> List.map (fun (r:Schedule_domain.schedule_request) -> r.schedule_id,r.due_at));
    let held = Fs_compat.load_file held_path |> Yojson.Safe.from_string |> member "items" |> Yojson.Safe.Util.to_list in
    check (list string) "the removed cable still delivered its original work exactly once" [event_id] (List.map (text "event_id") held);
    check int "recovering never ran the original action again" 1 (List.length !(worker.calls));
    let next = fire config (submitted ~task:"next-independent" ~revision:"after") in
    await clock (fun () -> ledger config next = Confirmed);
    check int "the existing and newly installed cables both receive the independent action" 3 (List.length (schedules ()));
    check int "one actual worker action per original source" 2 (List.length !(worker.calls)))

let test_last_receiver_ack_hands_off_to_the_released_publisher () =
  with_chain_env (fun ~env ~sw ~clock ~config ~config_root ~worker ~declare:_ ->
    let path = Patchbay_runtime.carry_file_path ~config_root ~keeper_name:"reader" |> unwrap in
    write path "receiver initially unavailable";
    let request_id = Runtime.For_testing.with_action_settled_observer
      (fun ~base_path:_ ~instance_id:_ ~request_id:_ ~requester:_ -> ()) (fun () ->
        let id = fire config (submitted ~task:"late-receiver" ~revision:"confirmed") in
        let instance_id = Option.get (live_instance config) in
        await clock (fun () -> match Runtime.retained_action ~config ~instance_id ~request_id:id |> unwrap with
          | Some row -> row.state = Lane_addon_action.Confirmed | None -> false);
        id) in
    let event_id = AC.completed_event_id ~request_id |> unwrap in
    let ready () =
      Fs_compat.load_file (Patchbay_runtime.state_file_path ~config_root) |> Yojson.Safe.from_string
      |> Patchbay_engine.state_of_yojson |> unwrap |> fun state ->
         Option.is_some (Patchbay_engine.ready_terminal_source state ~event_id) in
    let offered = ref 0 in
    Patchbay_addon_host.For_testing.with_pending_terminal (fun () ->
      incr offered;
      check bool "the original publisher observed a still-pending receiver" false (ready ());
      Sys.remove path;
      await_recovery (start_recovery ~sw (Eio.Stdenv.process_mgr env)
                        "--recover-addon-terminal" config.base_path) 0;
      check bool "the second process committed the last receiver under the first process's claim" true (ready ());
      check closed "the second process left the producer claim with its owner" Open (ledger config request_id))
      (fun () -> Patchbay_runtime.recover_addon_acts ~config);
    check int "only the original publisher observed the pending receiver" 1 !offered;
    check closed "dropping its claim settles the exact now-ready event without a global retry" Confirmed (ledger config request_id);
    check bool "its producer ACK released the ready event" false (ready ());
    check delivery "the real receiver was offered once" (completion ~task:"late-receiver") (told_reader ~config_root);
    check int "no second producer action" 1 (List.length !(worker.calls)))

let test_terminal_ack_uses_its_own_routing_result () =
  let routes = patch ^ {|
[[cables]]
id = "task-claim"
from = "domain:tasks.out.task_claimed"
to = "group:task-readers.in.broadcast"
wake = "carry"
[[cables]]
id = "completion-group"
from = "addon:desk/composer.out.action_completed:compose"
to = "group:completion-readers.in.broadcast"
wake = "carry"
|} in
  with_chain ~initial_patch:routes (fun ~clock ~config ~config_root ~worker ~declare:_ ->
    let hold, release = Eio.Promise.create () in
    worker.barrier := Some hold;
    let request_id = Runtime.For_testing.with_action_settled_observer
      (fun ~base_path:_ ~instance_id:_ ~request_id:_ ~requester:_ -> ()) (fun () ->
        let id = fire config (submitted ~task:"independent-action" ~revision:"confirmed") in
        let instance_id = Option.get (live_instance config) in
        worker.barrier := None;
        Eio.Promise.resolve release ();
        await clock (fun () -> match Runtime.retained_action ~config ~instance_id ~request_id:id |> unwrap with
          | Some row -> row.state = Lane_addon_action.Confirmed | None -> false);
        id) in
    let group name = Filename.concat (Filename.concat config_root "groups") (name ^ ".toml") in
    let restore name = Unix.rmdir (group name); write (group name) "[group]\nname=\"Readers\"\n" in
    let declarations = Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path in
    write (Filename.concat declarations "task-reader.toml")
      "[keeper]\nname=\"task-reader\"\ngroup=\"task-readers\"\ninstructions=\"Read the Task\"\n";
    Fs_compat.mkdir_p (group "task-readers");
    Fs_compat.mkdir_p (group "completion-readers");
    let task_id = Workspace.add_task_with_result config ~title:"Independent claim" ~priority:2 ~description:""
      |> Result.map_error Workspace.add_task_error_to_string |> unwrap |> fun row -> row.Workspace.task_id in
    Workspace_task.claim_task_r config ~agent_name:"claimant" ~task_id ()
      |> Result.map_error Masc_domain.masc_error_to_string |> unwrap |> ignore;
    let state () = Fs_compat.load_file (Patchbay_runtime.state_file_path ~config_root) |> Yojson.Safe.from_string
      |> Patchbay_engine.state_of_yojson |> unwrap in
    (match Patchbay_runtime.retry_pending_deliveries ~config with
     | Error error when Patchbay_runtime.equal_emit_refusal error.refusal Routing_inputs_unavailable -> ()
     | Error error -> fail (Patchbay_runtime.emit_error_to_string error)
     | Ok () -> fail "the unreadable Task group must keep the claimed Task pending");
    let held_task () = match Patchbay_engine.first_source (state ()) with
      | Some row when row.envelope.subject_key = task_id
          && Patchbay_signal.out_port_matches_fact Patchbay_first_class.Out_task_claimed row.envelope.fact ->
          row.envelope.event_id
      | Some _ | None -> fail "the original Task claim is missing" in
    let claim = held_task () in
    let settle () = Patchbay_addon_host.settle ~config ~request_id in
    settle ();
    check bool "an unavailable terminal route retains its native confirmation" true
      (confirmed_pending_emit config request_id);
    check delivery "the terminal published no partial carry" [] (told_reader ~config_root);
    restore "completion-readers";
    settle ();
    check closed "the publisher immediately acknowledges its own completed delivery" Confirmed (ledger config request_id);
    check string "the independent claim still awaits its own declaration" claim (held_task ());
    check delivery "the selected Keeper received the terminal once" (completion ~task:"independent-action") (told_reader ~config_root);
    restore "task-readers";
    retry config;
    let task_carry = Patchbay_runtime.carry_file_path ~config_root ~keeper_name:"task-reader" |> unwrap in
    let task_ids = Fs_compat.load_file task_carry |> Yojson.Safe.from_string |> member "items"
      |> Yojson.Safe.Util.to_list |> List.map (text "event_id") in
    check (list string) "recovery delivers the exact retained Task claim" [claim] task_ids;
    check delivery "Task recovery does not replay the completed terminal" (completion ~task:"independent-action") (told_reader ~config_root);
    check int "only one native worker action ran" 1 (List.length !(worker.calls)))

let named_receipts store =
  let directory = Filename.concat (Lane_addon_store.root store) "observation-requests" in
  Array.to_list (Sys.readdir directory) |> List.concat_map (fun instance ->
    let dir = Filename.concat directory instance in
    Array.to_list (Sys.readdir dir) |> List.filter_map (fun file ->
      if Filename.check_suffix file ".json" then
        Some (Fs_compat.load_file (Filename.concat dir file) |> Yojson.Safe.from_string)
      else None))

let test_goal_refresh_survives_both_handoffs () =
  with_chain (fun ~clock ~config ~config_root ~worker ~declare:_ ->
    let module E = Patchbay_engine in
    let module R = Lane_addon_observation_request in
    let instance = Option.get (live_instance config) in
    await clock (fun () -> first_observation config instance);
    let baseline = !(worker.observations) in
    let store = Lane_addon_store.of_config config in
    let blocker = Filename.concat (Lane_addon_store.root store) "observation-requests" in
    write blocker "native receipt directory unavailable";
    goal_refresh config config_root;
    let state_path = Patchbay_runtime.state_file_path ~config_root in
    let committed = Fs_compat.load_file state_path in
    (match pending config_root with
     | [{E.target=Addon_observation {instance_id; _}; status=Receiver_refused _; _}] ->
         check string "engine kept the chosen frozen instance" instance instance_id
     | _ -> fail "native receiver refused before admission");
    check int "no worker call before handoff" baseline !(worker.observations);
    Sys.remove blocker;
    let hold, release = Eio.Promise.create () in
    worker.observation_barrier := Some hold;
    retry config;
    await clock (fun () -> !(worker.observations) > baseline);
    let calling = match named_receipts store with
      | [json] -> json | _ -> fail "expected one native receipt" in
    let request = text "request_id" calling in
    retry config;
    check int "an in-flight retry did not invoke again" (baseline + 1) !(worker.observations);
    Eio.Promise.resolve release ();
    await clock (fun () -> match Runtime.offer_named_observation ~config ~instance_id:instance ~request_id:request |> unwrap with
      | R.Terminal {phase=Observed _;_} -> true
      | Terminal _ | Waiting_for_worker | Running -> false);
    retry config;
    check int "receiver acknowledgement cleared the engine delivery" 0 (List.length (pending config_root));
    write state_path committed;
    (* The worker had committed its binding; neither its receipt update nor
       the engine's acknowledgement survived in this crash image. *)
    Lane_addon_store.save_observation_request store ~instance_id:instance ~request_id:request calling |> unwrap;
    retry config;
    (match Runtime.offer_named_observation ~config ~instance_id:instance ~request_id:request |> unwrap with
     | R.Terminal {phase=Observed _;_} -> ()
     | R.Terminal _ | Waiting_for_worker | Running -> fail "the committed observation was lost on recovery");
    check int "lost engine ack consumed the same native receipt" 0 (List.length (pending config_root));
    check int "one worker call across both windows" (baseline+1) !(worker.observations))

let test_a_started_observation_with_unknown_outcome_is_not_reissued () =
  with_chain (fun ~clock ~config ~config_root ~worker ~declare ->
    let module R = Lane_addon_observation_request in
    let instance = Option.get (live_instance config) in
    await clock (fun () -> first_observation config instance);
    let baseline = !(worker.observations) in
    let blocker, _ = Eio.Promise.create () in
    worker.observation_barrier := Some blocker;
    goal_refresh config config_root;
    await clock (fun () -> !(worker.observations) > baseline);
    let store = Lane_addon_store.of_config config in
    let request = match named_receipts store with [json] -> text "request_id" json | _ -> fail "expected one native receipt" in
    declare ~enabled:false;
    await clock (fun () -> Option.is_none (live_instance config));
    let status = Runtime.offer_named_observation ~config ~instance_id:instance ~request_id:request |> unwrap in
    (match status with R.Terminal {phase=Outcome_unknown _;_} -> ()
     | R.Terminal _ | Waiting_for_worker | Running -> fail "expected an indeterminate durable outcome");
    retry config;
    check int "a lost worker call is not repeated" (baseline+1) !(worker.observations);
    let kept () = match pending config_root with
      | [{Patchbay_engine.target=Addon_observation {instance_id; _}; status=Outcome_unknown _; _}] ->
          String.equal instance_id instance
      | _ -> false in
    check bool "the delivery stays with the receiver's uncertainty" true (kept ());
    retry config;
    check bool "a later pass leaves it as it is" true (kept ());
    check int "and does not call the worker again" (baseline+1) !(worker.observations))

(* Review 6293958257: an observation the instance never ran, because the
   instance ended first (a restart retires it and attaches a new one), goes
   to the installation's next live instance. While none is live, the
   delivery waits with the reason. *)
let test_an_observation_an_ended_instance_never_ran_goes_to_the_next_instance () =
  with_chain (fun ~clock ~config ~config_root ~worker ~declare ->
    let module E = Patchbay_engine in
    let instance = Option.get (live_instance config) in
    await clock (fun () -> first_observation config instance);
    let baseline = !(worker.observations) in
    let store = Lane_addon_store.of_config config in
    let blocker = Filename.concat (Lane_addon_store.root store) "observation-requests" in
    write blocker "native receipt directory unavailable";
    goal_refresh config config_root;
    (match pending config_root with
     | [{E.target=Addon_observation {instance_id; _}; status=Receiver_refused _; _}] ->
         check string "the request is bound to the first instance" instance instance_id
     | _ -> fail "expected the request to wait for the first instance");
    Sys.remove blocker;
    declare ~enabled:false;
    await clock (fun () -> Option.is_none (live_instance config));
    (* The entry leaves before its binding reads Detached. A pass in between
       leaves the request Queued; the next one finds the instance ended. *)
    await clock (fun () ->
      retry config;
      match pending config_root with
      | [{E.target=Addon_refresh _; status=Receiver_refused _; _}] -> true
      | _ -> false);
    check int "the ended instance was not called" baseline !(worker.observations);
    let phase_of json = match member "phase" json with
      | `List (`String phase :: _) -> phase
      | _ -> fail "a receipt names its phase" in
    check (list (pair string string)) "the ended instance's receipt says it never ran"
      [ instance, "Instance_ended" ]
      (List.map (fun json -> text "instance_id" json, phase_of json) (named_receipts store));
    declare ~enabled:true;
    await clock (fun () -> match live_instance config with
      | Some next -> not (String.equal next instance) | None -> false);
    let next = Option.get (live_instance config) in
    await clock (fun () -> first_observation config next);
    let attached = !(worker.observations) in
    await clock (fun () -> retry config; !(worker.observations) > attached);
    await clock (fun () -> List.exists (fun json ->
      String.equal (text "instance_id" json) next && String.equal (phase_of json) "Observed")
      (named_receipts store));
    retry config;
    check int "the next instance's acknowledgement settles the delivery" 0 (List.length (pending config_root));
    check int "the next instance ran the request once" (attached + 1) !(worker.observations))

let test_one_rotated_goal_row_reaches_both_receivers () =
  let module E = Patchbay_engine in
  let module F = Patchbay_fusion_receipt in
  let module C = Patchbay_goal_source.Cursor in
  let module O = Lane_addon_observation_request in
  with_chain (fun ~clock ~config ~config_root ~worker ~declare:_ ->
    let instance = Option.get (live_instance config) in
    await clock (fun () -> first_observation config instance);
    let baseline = !(worker.observations) in
    let store = Lane_addon_store.of_config config in
    let masc_dir = Workspace.masc_dir config in
    let catch_up () = Patchbay_goal_producer.catch_up ~config ()
      |> Result.map_error Patchbay_goal_producer.error_to_string |> unwrap |> ignore in
    let actor = Goal_event_row.Person "fixture-operator" in
    let committed x = Result.map_error Goal_store.write_error_to_string x |> unwrap in
    let goal, _, _ = Goal_store.upsert_goal_with_events config ~actor ~title:"Receiver custody"
      ~measure:(Goal_measure_fixture.done_when "1") ~procedure:"evaluate" () |> committed in
    let flush () = Goal_store.flush_pending_events config |> unwrap in
    let move action phase =
      Goal_store.transact_goal config ~goal_id:goal.id
        ~effects:(fun _ () -> [Goal_event_row.Phase_changed (Public_action {action;by=actor})])
        (fun current -> Ok ({current with phase}, ())) |> committed |> ignore;
      flush () in
    let ledger = Goal_store.goal_events_path config in
    let last_line () =
      Fs_compat.load_file ledger |> String.split_on_char '\n' |> List.rev
      |> function "" :: line :: _ -> line | _ -> fail "missing complete Goal ledger row" in
    let cursor_path = Patchbay_runtime.goal_producer_file_path ~config_root in
    let cursor () = Fs_compat.load_file cursor_path |> Yojson.Safe.from_string |> member "cursor"
      |> C.of_yojson |> unwrap in
    flush ();
    catch_up ();
    move Goal_phase.Public_action.Pause (Goal_phase.Paused Resume_executing);
    catch_up ();
    let anchor = last_line () and previous = cursor () in
    let jack = Patchbay_first_class.(module_addr_to_string (Mod_goal (Specific_goal goal.id))) in
    let cable id target extra = Printf.sprintf
      "\n[[cables]]\nid=%S\nfrom=%S\nto=%S\n%s" id (jack ^ ".out.executing") target extra in
    write (Filename.concat config_root "patches/joint-goal.toml")
      ("[patch]\nname=\"Goal custody\"\nenabled=true\noperator_authority=true\n"
       ^ cable "observe" "addon:desk/composer.in.refresh" ""
       ^ cable "deliberate" "fusion:fixture.in.deliberate" ""
       ^ cable "notify" "keeper:joint-reader.in.inbox" "wake=\"carry\"\n");
    let runtime_path = Fusion_config_loader.runtime_toml_path ~base_path:config.base_path in
    if not (String.starts_with ~prefix:(config.base_path ^ "/") runtime_path) then
      fail "runtime config must be inside the temporary workspace";
    write runtime_path "[fusion]\nenabled=true\ndefault_preset=\"fixture\"\n[fusion.presets.fixture]\npanel=[\"model-a\"]\njudge=\"judge-b\"\npanel_system_prompt=\"read evidence\"\njudge_system_prompt=\"decide\"\n";
    let addon_dir = Filename.concat (Lane_addon_store.root store) "observation-requests" in
    let fusion_dir = F.receipts_dir ~masc_dir in
    List.iter (fun path -> write path "receiver cannot claim the request yet") [addon_dir;fusion_dir];
    move Goal_phase.Public_action.Resume Goal_phase.Executing;
    let resumed = last_line () in
    let event_id = (Goal_event_row.ledger_row_of_line resumed |> unwrap).event_id in
    let relocated = anchor ^ "\n" ^ resumed ^ "\n" in
    write ledger relocated;
    check bool "old cursor byte position differs from its relocated predecessor" false
      (C.equal previous (C.after_line ~position:(String.length anchor + 1) anchor));
    catch_up ();
    check bool "cursor reached the actual resumed Goal after finding the old complete row" true
      (C.equal (C.after_line ~position:(String.length relocated) resumed) (cursor ()));
    let obligations = pending config_root in
    check int "both unavailable owners retain an obligation after the cursor advances" 2 (List.length obligations);
    List.iter (fun (d : E.pending_delivery) ->
      check string "the selected effect retains the ledger occurrence" event_id d.event.event_id;
      match d.status with
      | Receiver_refused _ -> ()
      | Ready | Addon_act_held _ | Awaiting_receipt _ | Outcome_unknown _ -> fail "wrong receiver status")
      obligations;
    let delivery_on cable_id =
      List.find (fun (d : E.pending_delivery) -> d.primary.ref_cable_id = cable_id) obligations in
    let addon = delivery_on "observe" and fusion = delivery_on "deliberate" in
    check bool "the two delivery obligations have separate engine identities" true (addon.id <> fusion.id);
    (match addon.target with
     | Addon_observation {instance_id;_} -> check string "frozen worker instance" instance instance_id
     | Keeper _ | Addon_refresh _ | Addon_act _ | Fusion _ -> fail "expected named observation");
    let run_id = match fusion.target with
      | Fusion {preset;revision_digest;_} -> F.make_request_id ~patch_id:fusion.primary.ref_patch_id
          ~cable_id:fusion.primary.ref_cable_id ~preset_slug:(Patchbay_first_class.slug_to_string preset)
          ~subject_key:fusion.event.subject_key ~input_revision_digest:revision_digest |> unwrap
      | Keeper _ | Addon_refresh _ | Addon_observation _ | Addon_act _ -> fail "expected Fusion obligation" in
    let carried_event_ids () =
      let path = Patchbay_runtime.carry_file_path ~config_root ~keeper_name:"joint-reader" |> unwrap in
      Fs_compat.load_file path |> Yojson.Safe.from_string |> member "items" |> Yojson.Safe.Util.to_list
      |> List.map (text "event_id") in
    check (list string) "the third receiver already carries that one event" [event_id] (carried_event_ids ());
    check int "no additional worker calls while admission is unavailable" baseline !(worker.observations);
    let state_path = Patchbay_runtime.state_file_path ~config_root in
    let pre_ack = Fs_compat.load_file state_path in
    List.iter Sys.remove [addon_dir;fusion_dir];
    let panel_calls = ref 0 and judge_calls = ref 0 in
    let module Panel = struct
      let run ~base_dir:_ ~sw:_ ~net:_ ~groups:_ ~prompt ?on_tool_trace:_ ?on_seat_routes:_ () =
        incr panel_calls;
        let refs = Yojson.Safe.from_string prompt |> member "evidence" |> Yojson.Safe.Util.to_list in
        check (list string) "the panel sees the immutable resumed row" [event_id]
          (List.map (fun row -> row |> member "record" |> text "event_id") refs);
        [Fusion_types.Answered {model="model-a";answer="read";usage={input_tokens=1;output_tokens=1}}]
    end in
    let module Judge = struct
      let run ~base_dir:_ ~sw:_ ~net:_ ?max_tokens:_ ?timeout_s:_ ~judge_system_prompt:_ ~judge_model:_
          ~question:_ ~panel:_ ~web_tools:_ ?tool_trace:_ ?seat_route:_ () =
        incr judge_calls;
        Ok ({Fusion_types.consensus=[];contradictions=[];partial_coverage=[];unique_insights=[];blind_spots=[];
            resolved_answer="confirmed";decision=Answer "confirmed"}, {Fusion_types.input_tokens=1;output_tokens=1})
      let run_refine ~base_dir:_ ~sw:_ ~net:_ ?max_tokens:_ ?timeout_s:_ ~judge_system_prompt:_ ~judge_model:_
          ~question:_ ~panel:_ ~prior:_ ~web_tools:_ ?tool_trace:_ ?seat_route:_ () = fail "unexpected refine"
      let run_meta ~base_dir:_ ~sw:_ ~net:_ ?max_tokens:_ ?timeout_s:_ ~judge_system_prompt:_ ~judge_model:_
          ~question:_ ~panel:_ ~priors:_ ~web_tools:_ ?tool_trace:_ ?seat_route:_ () = fail "unexpected meta"
    end in
    let module Compute = Fusion_orchestrator.For_testing.Make(Panel)(Judge) in
    Patchbay_fusion_host.For_testing.with_compute Compute.compute_for_patch (fun () ->
      catch_up ();
      await clock (fun () -> retry config; pending config_root = []);
      let request_id = match named_receipts store with
        | [row] -> text "request_id" row | _ -> fail "expected exactly one durable named observation" in
      let observed_seq () =
        match Runtime.offer_named_observation ~config ~instance_id:instance ~request_id |> unwrap with
        | O.Terminal {phase=Observed seq;_} -> seq
        | Terminal _ | Running | Waiting_for_worker -> fail "native observation was not committed" in
      let seq = observed_seq () in
      let evidence () = Fusion_evidence_store.read_terminal ~masc_dir ~run_id () |> unwrap in
      let first = evidence () in
      (match first.record.body with Settled_evidence _ -> ()
       | Degraded_terminal _ -> fail "the real Fusion owner did not settle the resumed evidence");
      check int "the current engine snapshot has acknowledged both receivers" 0 (List.length (pending config_root));
      write state_path pre_ack;
      check int "the restored engine lost both acknowledgements" 2 (List.length (pending config_root));
      catch_up ();
      check int "the original receiver acknowledgements clear both reoffered effects" 0 (List.length (pending config_root));
      check int "unchanged committed observation sequence after replay" seq (observed_seq ());
      check string "identical durable Fusion evidence after replay" first.revision_digest (evidence ()).revision_digest;
      check (list string) "the acknowledged Keeper carry remains unique" [event_id] (carried_event_ids ());
      check (triple int int int) "named observation, panel and judge were each called once"
        (1,1,1) (!(worker.observations)-baseline,!panel_calls,!judge_calls);
      Printf.printf "A10 joint event=%s delivery_addon=%d delivery_fusion=%d cursor_bytes=%d pending_before=2 committed=0 restored=2 after_replay=0 observation_seq=%d observe_calls=%d panel_calls=%d judge_calls=%d carry=1\n%!"
        event_id addon.id fusion.id (String.length relocated) seq (!(worker.observations)-baseline) !panel_calls !judge_calls))

(* The final result is already immutable when emission starts. Exercise both
   closed result variants through real routing, carry and the native Act queue,
   with a failed receiver and the crash cut after receiver ACK / before producer
   ACK. Each pass reopens the actual state and receipt from disk. *)
let fusion_terminal_recovery ?(prior_v1=false) ?(delayed_ack=false) result () =
  let module F = Patchbay_fusion_receipt in
  let module E = Patchbay_engine in
  let module S = Patchbay_signal in
  with_chain_env (fun ~env ~sw ~clock ~config ~config_root ~worker ~declare:_ ->
    await clock (fun () -> first_observation config (Option.get (live_instance config)));
    let port = match result with S.Fusion_settled -> "settled" | Fusion_degraded -> "degraded" in
    write (Filename.concat config_root "patches/act-chain.toml") (Printf.sprintf
      "[patch]\nname=\"Terminal receivers\"\nenabled=true\noperator_authority=true\n\n[[cables]]\nid=\"result-carry\"\nfrom=\"fusion:fixture.out.%s\"\nto=\"keeper:reader.in.inbox\"\nwake=\"carry\"\n\n[[cables]]\nid=\"result-act\"\nfrom=\"fusion:fixture.out.%s\"\nto=\"addon:desk/composer.in.act:compose\"\n" port port);
    let masc_dir = Workspace.masc_dir config in
    let origin = submitted ~task:"task-terminal" ~revision:"source-revision" in
    let origin = match result with
      | S.Fusion_settled -> origin
      | S.Fusion_degraded -> {origin with causes=[{S.root_event_id="inherited-source";
            revision_digest="inherited-revision";visits=[]}]} in
    let revision = S.envelope_revision_digest origin in
    let row = F.enqueue ~masc_dir ~patch_id:"original" ~cable_id:"deliberate" ~preset_slug:"fixture"
      ~subject_key:origin.subject_key ~input_revision_digest:revision ~inputs:[] ~event:origin |> unwrap |> Option.get in
    F.acquire_dispatch ~masc_dir ~patch_id:row.patch_id ~cable_id:row.cable_id ~preset_slug:row.preset_slug
      ~subject_key:row.subject_key ~input_revision_digest:revision |> unwrap |> ignore;
    let _,stored = match result with
      | S.Fusion_degraded -> F.record_degraded ~masc_dir ~request_id:row.request_id
          ~reason:Fusion_evidence_store.Interrupted_unknown_outcome |> unwrap
      | Fusion_settled ->
          let open Fusion_types in
          let synthesis = {consensus=[];contradictions=[];partial_coverage=[];unique_insights=[];
            blind_spots=[];resolved_answer="accepted";decision=Answer "accepted"} in
          let usage = {input_tokens=1;output_tokens=1} in
          let evidence : deliberation_evidence = {question="original question";
            panel=[Answered {model="panel";answer="answer";usage}];judge=Ok synthesis;
            judges=[Synthesized {role=Single;synthesis;usage}];judge_usage=usage;
            tool_trace=empty_tool_trace;seat_routes=[]} in
          F.record_settled ~masc_dir ~request_id:row.request_id ~evidence |> unwrap in
    let evidence_path = Fusion_evidence_store.evidence_path ~masc_dir ~run_id:row.request_id |> unwrap in
    let original_evidence = Fs_compat.load_file evidence_path in
    if prior_v1 then begin
      let path = F.receipt_path ~masc_dir ~request_id:row.request_id |> unwrap in
      let json = Fs_compat.load_file path |> Yojson.Safe.from_string in
      let json = match json with `Assoc fields -> `Assoc (List.remove_assoc "source_event" fields)
        | _ -> fail "receipt is not an object" in
      write path (Yojson.Safe.to_string json);
      let older = F.read_receipt ~masc_dir ~request_id:row.request_id |> unwrap |> Option.get in
      check bool "an existing terminal receipt has no invented provenance" true (older.source_event=None)
    end;
    let carry_path = Patchbay_runtime.carry_file_path ~config_root ~keeper_name:"reader" |> unwrap in
    write carry_path "unreadable receiver record";
    let hold,release = Eio.Promise.create () in
    worker.barrier := Some hold;
    let event_id = F.terminal_event_id row.request_id in
    let read_state () = Fs_compat.load_file (Patchbay_runtime.state_file_path ~config_root)
      |> Yojson.Safe.from_string |> E.state_of_yojson |> unwrap in
    let phase () = F.read_receipt ~masc_dir ~request_id:row.request_id |> unwrap |> Option.get |> fun row -> row.F.phase in
    let pending_phase () = match phase () with
      | F.Terminal_pending_emit _ -> () | _ -> fail "terminal was acknowledged before every receiver" in
    Eio.Switch.run (fun sw ->
      let compute ~base_dir:_ ~sw:_ ~net:_ ~policy:_ ~invocation:_ = fail "recovery invoked models again" in
      let pass () = Patchbay_fusion_host.For_testing.run_once ~config ~sw
        ~net:(Option.get (Eio_context.get_net_opt ())) ~compute ~request_id:row.request_id in
      write evidence_path "damaged evidence";
      (match pass () with Error _ -> () | Ok () -> fail "corrupt evidence was published");
      check int "corrupt evidence reached no Act" 0 (List.length !(worker.calls));
      pending_phase ();
      write evidence_path original_evidence;
      pass () |> unwrap;
      await clock (fun () -> List.length !(worker.calls) = 1);
      pending_phase ();
      check bool "failed carry and outstanding Act keep source custody" false
        (E.terminal_source_ready (read_state ()) ~event_id);
      let deliveries = E.terminal_source_deliveries (read_state ()) ~event_id in
      let pending = List.hd deliveries in
      let incoming_roots = E.roots_of_event origin in
      let carries_origin = List.for_all (fun root ->
          List.mem root pending.event.causes) incoming_roots in
      check bool "an original source keeps its causal identity and a prior receipt invents none"
        (not prior_v1) carries_origin;
      let args = List.hd !(worker.calls) in
      let action = member "action" args in
      check string "Act retains the original business subject" origin.subject_key (text "subject_key" action);
      let refs = member "refs" action |> Yojson.Safe.Util.to_list in
      check int "the result exposes one evidence pointer" 1 (List.length refs);
      check (triple string string string) "exact Fusion evidence reaches the real worker"
        ("fusion_run",row.request_id,stored.revision_digest)
        (text "kind" (List.hd refs),text "id" (List.hd refs),text "revision_digest" (List.hd refs));
      let finish_receivers () =
        Sys.remove carry_path;
        Eio.Promise.resolve release ();
        let act_request = text "request_id" args in
        await clock (fun () -> ledger config act_request = Confirmed) in
      if delayed_ack then begin
        let observed, signal_observed = Eio.Promise.create () in
        let resume, release_publisher = Eio.Promise.create () in
        let hold_publisher ack =
          check bool "the live publisher read the incomplete receiver set" false ack;
          Eio.Promise.resolve signal_observed ();
          Eio.Promise.await resume;
          Ok () in
        let publisher = Eio.Fiber.fork_promise ~sw (fun () ->
          Patchbay_fusion_host.For_testing.with_terminal_ack hold_publisher pass |> unwrap) in
        Eio.Promise.await observed;
        let reoffered = Patchbay_fusion_host.offer ~config ~patch_id:row.patch_id
            ~cable_id:row.cable_id ~preset_slug:row.preset_slug
            ~revision_digest:revision ~inputs:[] origin |> unwrap in
        (match reoffered with
         | Patchbay_fusion_host.Pending id -> check string "unpublished result retains its input obligation" row.request_id id
         | Terminal _ -> fail "the original input was released before its result was acknowledged");
        pending_phase ();
        finish_receivers ();
        retry config;
        check bool "ordinary retry returns while the publisher still owns its claim" false
          (Eio.Promise.is_resolved publisher);
        check bool "the complete receiver set is durable while the publisher owns its claim" true
          (E.terminal_source_ready (read_state ()) ~event_id);
        pending_phase ();
        Eio.Promise.resolve release_publisher ();
        Eio.Promise.await_exn publisher;
        (match phase () with F.Emitted _ -> () | _ -> fail "the last delayed receiver ACK did not finish its producer");
        check bool "publisher release finishes the exact durable receiver ACK without another retry" false
          (E.terminal_source_ready (read_state ()) ~event_id);
        check (list string) "the delayed receiver carries the original output exactly once" [event_id]
          (carried ~config_root |> List.map (text "event_id"));
        let delivered = Fs_compat.load_file carry_path in
        retry config;
        check string "further normal retry does not rewrite that delivery" delivered (Fs_compat.load_file carry_path);
        check int "delayed ACK does not send the native Act again" 1 (List.length !(worker.calls));
        check string "delayed ACK does not recompute evidence" original_evidence (Fs_compat.load_file evidence_path)
      end else begin
      finish_receivers ();
      let cut = Patchbay_fusion_host.For_testing.with_terminal_ack (fun ack ->
        check bool "the cut is after all receiver ACKs" true ack;
        Error "fixture process stop before producer ACK") pass in
      (match cut with Error _ -> () | Ok () -> fail "the crash cut was not reached");
      pending_phase ();
      check bool "engine ACK is durable across state reload" true (E.terminal_source_ready (read_state ()) ~event_id);
      let delivered = Fs_compat.load_file carry_path in
      check (list string) "exact original output event is carried" [event_id]
        (carried ~config_root |> List.map (text "event_id"));
      let recovery = start_recovery ~sw env#process_mgr ~arguments:[row.request_id]
          "--recover-fusion-terminal" config.base_path in
      await_recovery recovery 0;
      (match phase () with F.Emitted _ -> () | _ -> fail "recovery did not acknowledge the terminal");
      check string "ACK recovery did not rewrite the delivered carry" delivered (Fs_compat.load_file carry_path);
      check int "ACK recovery did not repeat the real Act" 1 (List.length !(worker.calls));
      check string "recovery reused immutable evidence" original_evidence (Fs_compat.load_file evidence_path);
      check bool "producer ACK releases its live source custody" false (E.terminal_source_ready (read_state ()) ~event_id);
      pass () |> unwrap;
      check int "an acknowledged producer does not emit again" 1 (List.length !(worker.calls))
      end))

type terminal_route_read = Directory_unreadable | File_unreadable | Readable_empty | Disabled_routes | Invalid_routes

let test_fusion_terminal_route_recovery routing () =
  let module F = Patchbay_fusion_receipt in
  let module E = Patchbay_engine in
  with_chain_env ~initial_patch:output_patch (fun ~env ~sw ~clock ~config ~config_root ~worker ~declare:_ ->
    let read_state () = Fs_compat.load_file (Patchbay_runtime.state_file_path ~config_root)
        |> Yojson.Safe.from_string |> E.state_of_yojson |> unwrap in
    await clock (fun () -> List.mem rows_committed (told_reader ~config_root)
        && E.pending_deliveries (read_state ()) = []);
    let attach_event, attach_revision = match carried ~config_root with
      | [item] ->
          (match member "refs" item with
           | `List [pointer] -> text "event_id" item, text "revision_digest" pointer
           | _ -> fail "the installation's rows observation must name its one output")
      | _ -> fail "expected the installation's original rows observation" in
    let patches = Filename.concat config_root "patches" in
    let first = Filename.concat patches "act-chain.toml" and second = Filename.concat patches "second.toml" in
    let patch enabled keeper = Printf.sprintf
      "[patch]\nname=\"Terminal receiver\"\nenabled=%b\noperator_authority=false\n[[cables]]\nid=\"result\"\nfrom=\"fusion:fixture.out.degraded\"\nto=\"keeper:%s.in.inbox\"\nwake=\"carry\"\n" enabled keeper in
    let ordinary = "\n[[cables]]\nid=\"ordinary\"\nfrom=\"domain:tasks.out.task_submitted\"\nto=\"keeper:ordinary-reader.in.inbox\"\nwake=\"carry\"\n" in
    let observation_route = "\n[[cables]]\nid=\"observed\"\nfrom=\"addon:desk/composer.out.rows\"\nto=\"keeper:observation-reader.in.inbox\"\nwake=\"carry\"\n" in
    let save_routes () = write first (patch true "first-reader" ^ ordinary ^ observation_route); write second (patch true "second-reader") in
    save_routes ();
    let restore,io_failure = match routing with
      | Directory_unreadable ->
          let retained = Filename.concat config_root "retained-terminal-patches" in
          Unix.rename patches retained;
          write patches "temporarily not a directory";
          (fun () -> Sys.remove patches; Unix.rename retained patches),true
      | File_unreadable ->
          Sys.remove second; Unix.mkdir second 0o700;
          (fun () -> Unix.rmdir second; save_routes ()),true
      | Readable_empty -> Sys.remove first; Sys.remove second; save_routes,false
      | Disabled_routes -> write first (patch false "first-reader"); write second (patch false "second-reader"); save_routes,false
      | Invalid_routes ->
          write first "[patch]\nname=\"Invalid loop\"\nenabled=true\noperator_authority=true\n[[cables]]\nid=\"loop\"\nfrom=\"fusion:fixture.out.degraded\"\nto=\"fusion:fixture.in.deliberate\"\n";
          Sys.remove second; save_routes,false in
    let scan = Patchbay_toml.scan_dir ~config_root in
    let refused expected = List.exists (fun (row:Patchbay_toml.refused_patch) -> row.reason=expected) scan.refused_patches in
    (match routing with
     | Directory_unreadable -> check bool "fixture produces a real directory read refusal" true (refused Refused_dir_error)
     | File_unreadable ->
         check bool "fixture produces a real per-file read refusal" true (refused Refused_io_error);
         check int "another original receiver remains readable" 1 (List.length scan.active_patches)
     | Invalid_routes -> check bool "known invalid graph remains a policy refusal" true (refused Refused_invalid_graph)
     | Readable_empty | Disabled_routes -> check int "readable configuration has no IO refusal" 0 (List.length scan.refused_patches));
    let ready_events state =
      let rec collect deferred events =
        match E.first_ready_source ~deferred state with
        | None -> List.rev events
        | Some source -> collect (source.sequence :: deferred) (source.envelope :: events)
      in collect [] [] in
    let observation = if not io_failure then None else begin
      let instance = Option.get (live_instance config) in
      let calls = !(worker.observations) in
      ignore (Runtime.dispatch ~config ~caller:"test" ~access:Lane_addon_sources.Operator_configuration
        ~operation:Runtime.Observe (`Assoc ["instance_id", `String instance])
        |> Result.map_error Runtime.error_to_string |> unwrap);
      let rows () = ready_events (read_state ()) |> List.filter (fun (event:Patchbay_signal.trigger_envelope) ->
        event.source = Patchbay_first_class.Mod_addon {run_id="desk"; installation_id="composer"}
        && Patchbay_signal.out_port_matches_fact (Patchbay_first_class.Out_addon_output "rows") event.fact) in
      await clock (fun () -> rows () <> []);
      match rows () with
      | [event] ->
          check int "one new worker observation committed during the refusal" (calls + 1) !(worker.observations);
          check bool "the retained observation has its own occurrence" true (event.event_id <> attach_event);
          (match event.refs with
           | [{kind=Patchbay_first_class.Addon_output_ref; id="desk/composer:rows"; revision_digest}] ->
               check bool "the new rows pointer names a different committed revision" true
                 (revision_digest <> attach_revision)
           | _ -> fail "the retained worker observation lost its named rows pointer");
          Some event
      | _ -> fail "expected exactly one new committed rows observation"
    end in
    let masc_dir = Workspace.masc_dir config in
    let origin = submitted ~task:"task-route-recovery" ~revision:"unchanged" in
    let revision = Patchbay_signal.envelope_revision_digest origin in
    let row = F.enqueue ~masc_dir ~patch_id:"source" ~cable_id:"review" ~preset_slug:"fixture"
      ~subject_key:origin.subject_key ~input_revision_digest:revision ~inputs:[] ~event:origin |> unwrap |> Option.get in
    F.acquire_dispatch ~masc_dir ~patch_id:row.patch_id ~cable_id:row.cable_id ~preset_slug:row.preset_slug
      ~subject_key:row.subject_key ~input_revision_digest:revision |> unwrap |> ignore;
    let _,evidence = F.record_degraded ~masc_dir ~request_id:row.request_id
      ~reason:Fusion_evidence_store.Interrupted_unknown_outcome |> unwrap in
    let phase () = (F.read_receipt ~masc_dir ~request_id:row.request_id |> unwrap |> Option.get).phase in
    let event_id = F.terminal_event_id row.request_id in
    let carries keeper =
      let path = Patchbay_runtime.carry_file_path ~config_root ~keeper_name:keeper |> unwrap in
      if Sys.file_exists path then Fs_compat.load_file path |> Yojson.Safe.from_string
        |> member "items" |> Yojson.Safe.Util.to_list else [] in
    Eio.Switch.run (fun sw ->
      let compute ~base_dir:_ ~sw:_ ~net:_ ~policy:_ ~invocation:_ = fail "route recovery repeated Fusion models" in
      Patchbay_fusion_host.For_testing.run_once ~config ~sw ~net:(Option.get (Eio_context.get_net_opt ()))
        ~compute ~request_id:row.request_id |> unwrap);
    List.iter (fun keeper -> check int "no partial delivery of either producer" 0 (List.length (carries keeper)))
      ["first-reader";"second-reader";"observation-reader"];
    (match io_failure,phase () with
     | true,F.Terminal_pending_emit _ ->
         let state = read_state () in
         check int "failed scan stages no partial receiver obligations" 0 (List.length (E.pending_deliveries state));
         let observed = Option.get observation in
         check (list string) "both original producer occurrences still await a routing decision"
           (List.sort String.compare [event_id; observed.event_id])
           (ready_events state |> List.map (fun (event:Patchbay_signal.trigger_envelope) -> event.event_id)
                               |> List.sort String.compare)
     | false,F.Emitted _ -> ()
     | _ -> fail "routing availability was confused with a deliberate no-route policy");
    (match routing with
     | File_unreadable ->
         (match Patchbay_runtime.emit_trigger ~config origin with
          | Error error -> check bool "ordinary callers receive the graph read refusal" true
              (Patchbay_runtime.equal_emit_refusal error.refusal Routing_inputs_unavailable)
          | Ok _ -> fail "ordinary input routed through a partial graph");
         check int "ordinary callers also deliver no partial work" 0 (List.length (carries "ordinary-reader"))
     | Directory_unreadable | Readable_empty | Disabled_routes | Invalid_routes -> ());
    let observe_calls = !(worker.observations) in
    restore ();
    let restart () =
      let recovery = start_recovery ~sw env#process_mgr ~arguments:[row.request_id]
          "--recover-fusion-terminal" config.base_path in
      await_recovery recovery 0 in
    restart (); restart ();
    (match phase () with F.Emitted _ -> () | _ -> fail "restored routes did not acknowledge the original terminal");
    List.iter (fun keeper ->
      let rows = carries keeper in
      check int "each original receiver gets one event, known empty decisions never replay" (if io_failure then 1 else 0) (List.length rows);
      List.iter (fun item -> check string "same event after restart" event_id (text "event_id" item)) rows)
      ["first-reader";"second-reader"];
    check int "recovery never invokes another observation" observe_calls !(worker.observations);
    Option.iter (fun (event:Patchbay_signal.trigger_envelope) ->
      match carries "observation-reader" with
      | [item] ->
          check string "both restarts deliver the original observation once" event.event_id (text "event_id" item);
          check bool "the observation retains its original public reference and revision" true
            (Yojson.Safe.equal (member "refs" item) (member "refs" (E.envelope_to_yojson event)))
      | _ -> fail "the original observation must reach its own receiver once") observation;
    (match routing with
     | File_unreadable ->
         ignore (emit ~config origin);
         check (list string) "the caller can reoffer its original input after repair" [origin.event_id]
           (List.map (text "event_id") (carries "ordinary-reader"))
     | Directory_unreadable | Readable_empty | Disabled_routes | Invalid_routes -> ());
    let recovered = Fusion_evidence_store.read_terminal ~masc_dir ~run_id:row.request_id () |> unwrap in
    check string "route repair reuses the same evidence revision" evidence.revision_digest recovered.revision_digest)

let webhook_url = "https://receiver.example.test/events"
let webhook_label = "compose-deliver"
let fixture_key = "isolated outbound fixture signing key"

let webhook_declaration ?keeper ?(action_id = "compose") ?(destination = webhook_url) ~enabled () =
  let identity = match keeper with None -> {|{ kind="installation" }|}
    | Some keeper -> Printf.sprintf {|{ kind="keeper", keeper="%s" }|} keeper in
  Printf.sprintf {|id="composer"
enabled=%b
run_id="desk"
operator_authority=true
manifest_path="../../package.toml"
[binding]
sources=[]
[[webhooks]]
id="%s"
protocol="masc_v1"
direction="outbound"
action_id="%s"
destination="%s"
secret_name="signing"
identity=%s
|} enabled webhook_label action_id destination identity

let install_secret root key =
  let directory = Filename.concat root ".masc/secrets/lane-webhooks" in
  let path = List.fold_left Filename.concat directory ["composer"; webhook_label; "signing"] in
  write path key;
  Unix.chmod path 0o600

let with_webhook ?with_runtime ?(manifest = package_manifest ~action_tool:"compose") ?(declaration = fun ~enabled -> webhook_declaration ~enabled ())
    ?(with_workspace = fun root f -> install_secret root fixture_key; f ()) f =
  with_chain ~manifest ~declaration ~with_workspace ?with_runtime f

type posted = { destination : string; headers : (string * string) list; bytes : string;
                pins : Eio.Net.Ipaddr.v4v6 list; response_limit : int }

let with_receiver ?(on_resolve = fun _uri -> ()) answer f =
  let requests = ref [] in
  let pins = [Eio.Net.Ipaddr.V4.loopback] in
  let transport : Patchbay_webhook_outbound.For_testing.transport = {
    resolve = (fun uri -> on_resolve uri; Ok pins);
    post = (fun ~resolved_addresses ~url ~headers ~body ~max_reply_bytes ->
      requests := {destination = url; headers; bytes = body; pins = resolved_addresses;
                   response_limit = max_reply_bytes} :: !requests;
      answer ());
  } in
  Patchbay_webhook_outbound.For_testing.with_transport transport (fun () -> f requests)

let accepted () : (Masc_http_client.response, Masc_http_client.failure) result =
  Ok {status = 202; headers = []; body = {|{"state":"retained"}|}}

let retained config ~instance_id ~request_id =
  Runtime.retained_action ~config ~instance_id ~request_id |> unwrap

let header name headers =
  List.find_map (fun (key, value) ->
    if String.equal (String.lowercase_ascii key) (String.lowercase_ascii name)
    then Some value else None) headers

let check_posted ~key ~request_id (envelope : Patchbay_signal.trigger_envelope) posts =
  let request = match !posts with [request] -> request | requests ->
    failf "expected one outbound HTTP exchange, observed %d" (List.length requests) in
  check string "the configured HTTPS destination" webhook_url request.destination;
  check bool "the transport receives precisely the one admitted address" true
    (request.pins = [Eio.Net.Ipaddr.V4.loopback]);
  check int "the package owns the response bound" 65536 request.response_limit;
  check (option string) "the HTTP idempotency key is the engine delivery" (Some request_id)
    (header "Idempotency-Key" request.headers);
  let signature = "sha256=" ^ Digestif.SHA256.(to_hex (hmac_string ~key request.bytes)) in
  check (option string) "the connection signed the exact posted bytes" (Some signature)
    (header "X-MASC-Signature" request.headers);
  let body = Yojson.Safe.from_string request.bytes in
  check string "delivery ID is signed in the body" request_id (text "delivery_id" body);
  let payload = member "payload" body in
  check string "source is the original committed occurrence" envelope.event_id (text "source_event_id" payload);
  check (list string) "the actual patch, cable, action and subject are signed"
    ["act-chain"; "submitted-acts"; "compose"; envelope.subject_key]
    (List.map (fun field -> text field payload) ["patch_id"; "cable_id"; "action_id"; "subject_key"]);
  check bool "every public ref includes its original revision"
    true (Yojson.Safe.equal (Yojson.Safe.sort (member "refs" payload))
      (Yojson.Safe.sort (`List (List.map Patchbay_addon_chain.payload_ref_to_yojson envelope.refs))));
  payload

let webhook_activity config owner =
  let page = match External_activity.page ~base_path:config.Workspace.base_path
      ~readers:[owner] ~before:None with
    | Ok page -> page
    | Error _ -> fail "could not read webhook activity" in
  member "entries" page |> Yojson.Safe.Util.to_list
  |> List.filter (fun row -> text "kind" row = "webhook_out")

let check_webhook_activity ?(owner = External_activity.Installation) config expected code =
  let rows = webhook_activity config owner in
  check int "one user-visible dispatch" 1 (List.length rows);
  let row = List.hd rows in
  check string "transport outcome" expected (text "state" row);
  check (option int) "HTTP status" code (member "http_status" row |> Yojson.Safe.Util.to_int_option);
  check string "webhook binding" webhook_label (text "label" row)

let test_webhook_confirmed_recovery () =
  with_webhook (fun ~clock ~config ~config_root ~worker ~declare:_ ->
    with_receiver accepted (fun posts ->
      let instance_id = Option.get (live_instance config) in
      let envelope = submitted ~task:"task-webhook-confirmation" ~revision:"revision-abc" in
      let request_id =
        Runtime.For_testing.with_action_settled_observer
          (fun ~base_path:_ ~instance_id:_ ~request_id:_ ~requester:_ -> ())
          (fun () ->
            let request_id = fire config envelope in
            await clock (fun () -> match retained config ~instance_id ~request_id with
              | Some receipt -> receipt.state = Lane_addon_action.Confirmed | None -> false);
            request_id) in
      let payload = check_posted ~key:fixture_key ~request_id envelope posts in
      check_webhook_activity config "confirmed" (Some 202);
      let connection = member "connection" payload in
      check (list string) "the receiving installation's declared connection" ["desk";"composer";webhook_label]
        (List.map (fun field -> text field connection) ["run_id";"installation_id";"binding_id"]);
      check string "the connection signs as its installation" "installation"
        (connection |> member "identity" |> text "kind");
      let receipt = Option.get (retained config ~instance_id ~request_id) in
      check bool "durable input has the signed event" true
        (Yojson.Safe.equal (Yojson.Safe.sort (member "payload" receipt.action)) (Yojson.Safe.sort payload));
      check int "worker custody retains the grant fingerprint" 64
        (String.length (text "authority_revision" receipt.action));
      check int "remote HTTP acceptance is recorded" 202
        (Option.get receipt.result |> member "http_status" |> Yojson.Safe.Util.to_int);
      check bool "the worker was not named as the HTTP executor" true (Option.is_none receipt.executor);
      check closed "the completion callback was interrupted" Open (ledger config request_id);
      retry config;
      check closed "a live retry settles the original POST without a callback" Confirmed (ledger config request_id);
      retry config;
      Patchbay_runtime.recover_addon_acts ~config;
      check delivery "exactly one downstream completion" (completion ~task:"task-webhook-confirmation") (told_reader ~config_root);
      check int "recovery issued no second POST" 1 (List.length !posts);
      check int "package action does not also execute on this port" 0 (List.length !(worker.calls));
      let forged = obj ["instance_id",str instance_id;"expected_incarnation",str instance_id;
        "request_id",str request_id;"action",receipt.action] in
      match Runtime.dispatch ~config ~caller:Patchbay_addon_host.requester
        ~access:Lane_addon_sources.Operator_configuration ~operation:Runtime.Act forged with
      | Error (Runtime.Policy_rejected _) -> ()
      | Ok _ | Error (Runtime.Request_rejected _ | Runtime.Runtime_failed _) ->
          fail "generic Act accepted or misclassified a forged native delivery ID"))

let provision_owner_connection accounts ~root ~keeper ~key =
  let path = "/api/v1/keepers/" ^ keeper ^ "/webhook-credentials" in
  let declaration = Filename.concat root ".masc/config/lane-addons/composer.toml" in
  let source_revision = Fs_compat.load_file declaration |> AC.sha256_hex in
  let body = Yojson.Safe.to_string (obj ["installation_id",str "composer";"binding_id",str webhook_label;
    "expected_source_revision",str source_revision;"key",str key]) in
  let previous = Server_auth.For_testing.snapshot_server_state () in
  Fun.protect ~finally:(fun () -> Server_auth.For_testing.restore_server_state previous) (fun () ->
    Server_auth.For_testing.restore_server_state (Some (Mcp_server.For_testing.create_state ~base_path:root));
    let sw = Option.get (Eio_context.get_switch_opt ()) and clock = Option.get (Eio_context.get_clock_opt ()) in
    let router = Server_routes_http_routes_keepers.add_routes ~sw ~clock (Http_server_eio.Router.create ()) in
    let authority = match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
      | Ok authority -> authority | Error `Malformed -> fail "invalid local request authority" in
    Server_request_authority.with_current authority (fun () ->
      let headers = Masc_test_rbac_fixture.worker_headers ~unsafe:true accounts
        |> List.map (fun (name,value) -> name ^ ": " ^ value ^ "\r\n") |> String.concat "" in
      let raw = Printf.sprintf "POST %s HTTP/1.1\r\nHost: 127.0.0.1:8935\r\nConnection: close\r\n%sContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s"
        path headers (String.length body) body in
      let client = Httpun.Server_connection.create (fun reqd ->
        Http_server_eio.Router.dispatch router (Httpun.Reqd.request reqd) (Http_reqd.of_httpun reqd)) in
      let input = Bigstringaf.of_string ~off:0 ~len:(String.length raw) raw in
      ignore (Httpun.Server_connection.read_eof client input ~off:0 ~len:(Bigstringaf.length input));
      let bytes = Buffer.create 128 in
      let rec collect () = match Httpun.Server_connection.next_write_operation client with
        | `Write vectors ->
            let written = List.fold_left (fun size (v : Bigstringaf.t Httpun.IOVec.t) ->
              Buffer.add_string bytes (Bigstringaf.substring v.buffer ~off:v.off ~len:v.len);
              size + v.len) 0 vectors in
            Httpun.Server_connection.report_write_result client (`Ok written);
            collect ()
        | `Yield ->
            let ready, resolver = Eio.Promise.create () in
            Httpun.Server_connection.yield_writer client (fun () -> Eio.Promise.resolve resolver ());
            Eio.Promise.await ready;
            collect ()
        | `Close _ -> () in
      collect ();
      let status = match String.split_on_char ' ' (Buffer.contents bytes) with
        | _version :: status :: _ -> int_of_string status
        | _ -> fail "owner provisioning route did not return HTTP" in
      check int "the owner's authenticated POST provisioned the exact connection" 200 status))

let with_person_connection ?(operator_keepers=[]) ~keeper ~personal_key root f =
  Masc_test_rbac_fixture.with_fixture ~base_path:root ~operator_keepers (fun accounts ->
    Masc_test_rbac_fixture.create_person_keeper accounts ~owner:accounts.worker_user_id
      ~keeper_id:"webhook-owner" ~engine_name:keeper;
    install_secret root "different installation fixture key";
    provision_owner_connection accounts ~root ~keeper ~key:personal_key;
    f ())

let submit_committed_task ?(title="A real Task reaches the personal webhook") config =
  let actor = "task-author" in
  let task_id = Workspace.add_task_with_result ~created_by:actor config
    ~title ~priority:2 ~description:"local fixture"
    |> Result.map_error Workspace.add_task_error_to_string |> unwrap
    |> fun added -> added.Workspace.task_id in
  let moved result = result |> Result.map_error Masc_domain.masc_error_to_string |> unwrap |> ignore in
  moved (Workspace_task.claim_task_r config ~agent_name:actor ~task_id ~auto_start:true ());
  (* Observe the original writer's post-primary callback. Its normal receiver
     and the independent outbox/engine acknowledgement still run. *)
  let previous = Atomic.get Workspace_hooks.prepare_patchbay_task_source_fn in
  let captured = ref None in
  let observe workspace observation =
    Option.map (fun (input,after_commit) ->
      input, (fun (row : Patchbay_task_input.committed) -> captured := Some row; after_commit row))
      (previous workspace observation) in
  Fun.protect ~finally:(fun () -> Atomic.set Workspace_hooks.prepare_patchbay_task_source_fn previous) (fun () ->
    Atomic.set Workspace_hooks.prepare_patchbay_task_source_fn observe;
    moved (Workspace_task.transition_task_r config ~agent_name:actor ~task_id
      ~action:Masc_domain.Submit_for_verification
      ~prepare_verification_request:(Verification_protocol.create_submit_request ~config)
      ~notes:"note: isolated webhook acceptance" ()));
  let row = match !captured with Some row -> row | None -> fail "Task authority retained no submitted row" in
  let input = row.Patchbay_task_input.input in
  check string "the committed Task owns the source row" task_id input.task_id;
  check bool "the primary Task transition was submitted" true (input.work = Patchbay_task_input.Submitted);
  let goal_ids = match input.goal_ids with
    | Known ids -> ids | Awaiting_index -> fail "Task authority cannot resolve Goal links" in
  Patchbay_producer.envelope (Task_moved {event_id=input.event_id;task_id=input.task_id;
    move=Submitted;goal_ids;revision_digest=input.revision_digest;actor=input.actor})

let deliver_committed_goal ~config ~config_root =
  let actor = Goal_event_row.Person "goal-reviewer" in
  let committed x = Result.map_error Goal_store.write_error_to_string x |> unwrap in
  let goal, _, _ = Goal_store.upsert_goal_with_events config ~actor ~title:"Announce outside"
    ~measure:(Goal_measure_fixture.done_when "1") ~procedure:"measure" () |> committed in
  Goal_store.flush_pending_events config |> unwrap;
  let catch_up () = Patchbay_goal_producer.catch_up ~config ()
    |> Result.map_error Patchbay_goal_producer.error_to_string |> unwrap in
  ignore (catch_up ());
  let source = Patchbay_first_class.(module_addr_to_string (Mod_goal (Specific_goal goal.id))) in
  write (Filename.concat config_root "patches/goal-webhook.toml")
    (Printf.sprintf {|[patch]
name="External Goal record"
enabled=true
operator_authority=true
[[cables]]
id="goal-paused"
from="%s.out.paused"
to="addon:desk/composer.in.act:compose"
|} source);
  ignore (Goal_store.transact_goal config ~goal_id:goal.id
    ~effects:(fun _ () -> [Goal_event_row.Phase_changed (Public_action {action=Pause;by=actor})])
    (fun current -> Ok ({current with phase=Goal_phase.Paused Resume_executing}, ())) |> committed);
  Goal_store.flush_pending_events config |> unwrap;
  let row = match Fs_compat.load_file (Goal_store.goal_events_path config)
                    |> String.split_on_char '\n' |> List.rev with
    | "" :: line :: _ -> Goal_event_row.ledger_row_of_line line |> unwrap
    | _ -> fail "missing committed Goal row" in
  let actions = List.filter_map (function
    | Patchbay_engine.Trigger_addon_act {cable_id;request_id;envelope;_} when String.equal cable_id "goal-paused" ->
        Some (request_id,envelope)
    | Trigger_addon_act _ | Wake_keeper _ | Enqueued_group_inbox _ | Emit_derived_trigger _
    | Quorum_understaffed _ | Trigger_addon_refresh _ | Trigger_fusion_deliberate _ -> None) (catch_up ()) in
  match actions with
  | [request_id,envelope] ->
      check string "Goal producer used the ledger's committed event ID" row.event_id envelope.event_id;
      (match envelope.refs with
       | [pointer] ->
           check bool "the cable carries a Goal_ref" true
             (Patchbay_first_class.equal_payload_ref_kind pointer.kind Goal_ref);
           check string "the original Goal is referenced" goal.id pointer.id;
           check bool "Goal reference carries a revision" true (String.trim pointer.revision_digest <> "")
       | [] | _ :: _ :: _ -> fail "the Goal cable lacked its original typed reference");
      request_id,envelope
  | _ -> fail "Goal catch-up did not dispatch its exact webhook action"

(* Delay the native handoff until a later observation has committed or the
   original Goal ledger has rotated. The next offer reads only saved state. *)
let hold_fusion root f =
  Masc_test_rbac_fixture.with_fixture ~base_path:root (fun _ ->
    let masc_dir = Workspace.masc_dir (Workspace.default_config root) in
    write (Patchbay_fusion_receipt.receipts_dir ~masc_dir) "receiver unavailable";
    f ())

let fusion_refusals config_root =
  if not (Sys.file_exists (Patchbay_runtime.state_file_path ~config_root)) then []
  else pending config_root |> List.filter_map (fun (row:Patchbay_engine.pending_delivery) ->
      match row.target,row.status with
      | Fusion _, Receiver_refused _ -> Some row.event
      | Fusion _, (Ready | Addon_act_held _ | Awaiting_receipt _ | Outcome_unknown _)
      | (Keeper _ | Addon_act _ | Addon_refresh _ | Addon_observation _),_ -> None)

(* The worker publishing an action and the caller retrying a delivery run
   on separate fibers. Install the same panel before either fiber starts. *)
let with_held_fusion ?manifest ~initial_patch f =
  let module F = Patchbay_fusion_receipt in
  let prompted = ref [] in
  let compute ~base_dir:_ ~sw:_ ~net:_ ~policy:_ ~(invocation:F.patchbay_fusion_invocation) =
    prompted := (Yojson.Safe.from_string invocation.prompt |> member "evidence"
                 |> Yojson.Safe.Util.to_list) :: !prompted;
    Fusion_orchestrator.Compute_denied Fusion_types.Disabled in
  let with_runtime ~root:_ ~env:_ ~sw:_ run = Patchbay_fusion_host.For_testing.with_compute compute run in
  with_chain ?manifest ~initial_patch ~with_runtime ~with_workspace:hold_fusion
    (fun ~clock ~config ~config_root ~worker ~declare:_ ->
      let resume () =
        Sys.remove (F.receipts_dir ~masc_dir:(Workspace.masc_dir config));
        await clock (fun () -> retry config; pending config_root = []);
        retry config;
        !prompted in
      f ~clock ~config ~config_root ~worker ~resume)

let observation_review = {|[patch]
name="Review each observation"
enabled=true
operator_authority=true
[[cables]]
id="inspect"
from="addon:desk/composer.out.review"
to="fusion:fixture.in.deliberate"
|}

let review_manifest = manifest ^ "\n[world.outputs.review]\nlanes=[\"selected\"]\n"

let with_observation_review f =
  with_held_fusion ~manifest:review_manifest ~initial_patch:observation_review f

let test_fusion_reads_the_selected_rows_of_each_commit () =
  with_observation_review
    (fun ~clock ~config ~config_root ~worker ~resume ->
      await clock (fun () -> List.length (fusion_refusals config_root) = 1);
      goal_refresh config config_root;
      await clock (fun () -> List.length (fusion_refusals config_root) = 2);
      let prompts = resume () in
      let selected = List.map (function
        | [item] ->
            check string "exact declared port" "desk/composer:review" (text "id" item);
            let record = member "record" item in
            check bool "no worker sources in the prompt" true (member "sources" record = `Null);
            (match member "rows" record |> Yojson.Safe.Util.to_list with
             | [row] -> text "title" row
             | _ -> fail "the named port must select exactly its own lane")
        | _ -> fail "one reference per observation") prompts in
      check (list string) "attach and named refresh retain their own row across handoff"
        ["selected1";"selected2"] (List.sort String.compare selected);
      check int "no additional observation on evidence replay" 2 !(worker.observations))

let test_fusion_rejects_uncommitted_observation () =
  with_observation_review (fun ~clock ~config ~config_root ~worker:_ ~resume ->
    let module Store = Lane_addon_store in
    await clock (fun () -> List.length (fusion_refusals config_root) = 1);
    let instance_id = Option.get (live_instance config) in
    let store = Store.of_config config in
    let binding = List.hd (Store.read_binding store ~instance_id |> unwrap).readable in
    let _,_,fields = Store.binding_sequence binding |> unwrap in
    (* A sequence file alone is not a commit. Its publication authority must
       still cover that immutable sequence when the receiver reads it. *)
    let before = obj (("observation_seq",`Int 0) :: List.remove_assoc "observation_seq" fields) in
    Store.save_binding store ~instance_id before |> unwrap;
    let prompts = resume () in
    Store.save_binding store ~instance_id binding |> unwrap;
    check int "no model receives an uncommitted row" 0 (List.length prompts);
    let masc_dir = Workspace.masc_dir config in
    let run_id = match Patchbay_fusion_receipt.request_ids ~masc_dir |> unwrap with
      | [id] -> id | _ -> fail "expected one original request" in
    let evidence = Fusion_evidence_store.read_terminal ~masc_dir ~run_id () |> unwrap in
    check bool "the original pointer received a terminal refusal" true
      (match evidence.record.body with
       | Degraded_terminal (Ref_resolution_failed {ref_id;_}) -> ref_id = "desk/composer:review"
       | Degraded_terminal _ | Settled_evidence _ -> false))

(* Take the real receiver obligation through native enqueue without waking
   the worker. The next pass starts from the persisted receipt alone. *)
let queue_observation ~config ~config_root ~clock =
  let module E = Patchbay_engine in
  let module F = Patchbay_fusion_receipt in
  await clock (fun () -> List.length (fusion_refusals config_root) = 1);
  let masc_dir = Workspace.masc_dir config in
  Sys.remove (F.receipts_dir ~masc_dir);
  let state = Fs_compat.load_file (Patchbay_runtime.state_file_path ~config_root)
    |> Yojson.Safe.from_string |> E.state_of_yojson |> unwrap in
  let delivery = match E.pending_deliveries state with
    | [delivery] -> delivery
    | [] | _ :: _ :: _ -> fail "expected one held observation" in
  match delivery.target with
  | E.Fusion {preset;graph;revision_digest;_} ->
      let event = delivery.event and primary = delivery.primary in
      let inputs = E.frozen_inputs_for_event state ~event_id:event.event_id in
      F.enqueue_for_graph ~graph ~masc_dir ~patch_id:primary.ref_patch_id ~cable_id:primary.ref_cable_id
        ~preset_slug:(Patchbay_first_class.slug_to_string preset) ~subject_key:event.subject_key
        ~input_revision_digest:(F.revision_for_wiring ~graph revision_digest) ~inputs ~event
      |> unwrap |> Option.get
  | Keeper _ | Addon_refresh _ | Addon_observation _ | Addon_act _ -> fail "expected a Fusion receiver"

let test_unreadable_observation_stays_queued () =
  let module F = Patchbay_fusion_receipt in
  let module Store = Lane_addon_store in
  with_chain_env ~manifest:review_manifest ~initial_patch:observation_review ~with_workspace:hold_fusion
    (fun ~env:_ ~sw ~clock ~config ~config_root ~worker:_ ~declare:_ ->
      let row = queue_observation ~config ~config_root ~clock in
      let root = Store.root (Store.of_config config) in
      let path = Filename.concat root (Store.binding_path (Option.get (live_instance config))) in
      let original = Fs_compat.load_file path in
      let calls = ref 0 in
      let compute ~base_dir:_ ~sw:_ ~net:_ ~policy:_ ~invocation:_ =
        incr calls;
        Fusion_orchestrator.Compute_denied Fusion_types.Disabled in
      let pass () = Patchbay_fusion_host.For_testing.run_once ~config ~sw
          ~net:(Option.get (Eio_context.get_net_opt ())) ~compute ~request_id:row.request_id in
      write path "{";
      check bool "no terminal refusal on an unreadable binding" true (Result.is_error (pass ()));
      let masc_dir = Workspace.masc_dir config in
      let held = F.read_receipt ~masc_dir ~request_id:row.request_id |> unwrap |> Option.get in
      check bool "the original queued request stayed intact" true (F.equal_receipt row held);
      check int "the unreadable binding never reached a panel" 0 !calls;
      write path original;
      let sibling = Filename.concat root (Store.binding_path "unrelated") in
      write sibling "{";
      pass () |> unwrap;
      Sys.remove sibling;
      check int "only the selected binding had to recover" 1 !calls)

let test_observation_survives_fusion_action_recovery () =
  let module F = Patchbay_fusion_receipt in
  let initial_patch = {|[patch]
name="Two reviews of one observation"
enabled=true
operator_authority=true
[[cables]]
id="first-review"
from="addon:probe/survey.out.review"
to="fusion:fixture.in.deliberate"
[[cables]]
id="compose"
from="fusion:fixture.out.degraded"
to="addon:desk/composer.in.act:compose"
[[cables]]
id="second-review"
from="addon:desk/composer.out.action_completed:compose"
to="fusion:followup.in.deliberate"
|} in
  let survey root = Filename.concat root ".masc/config/lane-addons/survey.toml" in
  let with_workspace root f =
    write (survey root) {|id="survey"
enabled=true
run_id="probe"
manifest_path="../../package.toml"
[binding]
sources=[]
|};
    hold_fusion root f in
  let prompts = ref [] in
  let compute ~base_dir:_ ~sw:_ ~net:_ ~policy:_ ~(invocation:F.patchbay_fusion_invocation) =
    prompts := (Yojson.Safe.from_string invocation.prompt |> member "evidence"
                |> Yojson.Safe.Util.to_list) :: !prompts;
    Fusion_orchestrator.Compute_denied Fusion_types.Disabled in
  let with_runtime ~root:_ ~env:_ ~sw:_ f = Patchbay_fusion_host.For_testing.with_compute compute f in
  with_chain ~manifest:review_manifest ~initial_patch ~with_workspace ~with_runtime
    (fun ~clock ~config ~config_root ~worker ~declare:_ ->
      let masc_dir = Workspace.masc_dir config in
      let first = queue_observation ~config ~config_root ~clock in
      let event = Option.get first.source_event in
      F.acquire_dispatch ~masc_dir ~patch_id:first.patch_id ~cable_id:first.cable_id
        ~preset_slug:first.preset_slug ~subject_key:first.subject_key
        ~input_revision_digest:first.input_revision_digest |> unwrap |> ignore;
      let read () = F.read_receipt ~masc_dir ~request_id:first.request_id |> unwrap |> Option.get in
      let check_inputs phase = check (list string) phase [event.event_id]
          (List.map Patchbay_frozen_input.event_id (read ()).subject_inputs) in
      check_inputs "dispatch retains the selected observation";
      F.record_degraded ~masc_dir ~request_id:first.request_id
        ~reason:Fusion_evidence_store.Interrupted_unknown_outcome |> unwrap |> ignore;
      check_inputs "the terminal can recover after a crash";
      let terminal = read () in
      let shifted = match Patchbay_frozen_input.addons terminal.subject_inputs with
        | [{origin=Observation {instance_id;sequence;output_id};pointer;_}] ->
            let sequence = sequence + 1 in
            let event_id,revision_digest =
              Patchbay_addon_input.observation_identity ~instance_id ~sequence ~output_id in
            let event = {event with event_id;refs=[{pointer with revision_digest}]} in
            Patchbay_addon_input.observation ~instance_id ~sequence ~event |> unwrap
        | [] | [{origin=Completion;_}] | _ :: _ :: _ -> fail "the original observation was not retained" in
      let altered = {terminal with subject_inputs=[Patchbay_frozen_input.Addon shifted]} in
      check bool "another revision cannot enter the recovered terminal" true
        (Result.is_error (F.receipt_of_yojson (F.receipt_to_yojson altered)));
      await clock (fun () ->
        retry config;
        List.exists (fun id -> id <> first.request_id) (F.request_ids ~masc_dir |> unwrap)
        && pending config_root = []);
      check bool "the acknowledged producer released its private inputs" true ((read ()).subject_inputs = []);
      check int "both reviews committed exactly one result" 2 (List.length (F.request_ids ~masc_dir |> unwrap));
      check int "one action between the two reviews" 1 (List.length !(worker.calls));
      let action = member "action" (List.hd !(worker.calls)) in
      check bool "the worker saw only the public Fusion output" true
        (match member "refs" action with
         | `List [pointer] -> text "kind" pointer = "fusion_run" && text "id" pointer = first.request_id
         | _ -> false);
      (match !prompts with
       | [items] ->
           let find id = List.find (fun item -> text "id" item = id) items |> member "record" in
           check bool "the second review read the confirmed action" true
             (member "composed" (find "desk/composer:act:compose") = `Bool true);
           let original = find "probe/survey:review" in
           check bool "the original observation retained its output scope" true
             (match member "rows" original with
              | `List [row] -> String.starts_with ~prefix:"selected" (text "title" row)
              | _ -> false)
       | _ -> fail "only the second review should invoke a panel");
      Sys.remove (survey config.base_path))

let test_rejection_survives_action () =
  let initial_patch = {|[patch]
name="Review a rejected Task after an action"
enabled=true
operator_authority=true
[[cables]]
id="compose"
from="domain:verifier.out.verdict_rejected"
to="addon:desk/composer.in.act:compose"
[[cables]]
id="second-review"
from="addon:desk/composer.out.action_completed:compose"
to="fusion:fixture.in.deliberate"
|} in
  with_held_fusion ~initial_patch
    (fun ~clock ~config ~config_root ~worker ~resume ->
      let task_id = (submit_committed_task config).subject_key in
      let verification_id = match Workspace_backlog.find_task_in_backlog_opt
          (Workspace_backlog.read_backlog config) task_id with
        | Some {task_status=Masc_domain.AwaitingVerification pending;_} -> pending.verification_id
        | Some {task_status=(Todo | Claimed _ | InProgress _ | Done _ | Cancelled _);_} | None ->
            fail "no submitted Task" in
      let reason = "missing reproducible evidence" in
      Workspace_task.commit_verdict_r config ~task_id ~verification_id
        ~authority:(Masc_domain.Human_operator {operator_id="reviewer"})
        ~verdict:(Masc_domain.Verdict_rejected {reason}) ~notes:"" ()
      |> Result.map_error Masc_domain.masc_error_to_string |> unwrap |> ignore;
      await clock (fun () -> List.length (fusion_refusals config_root) = 1);
      let action = List.hd !(worker.calls) |> member "action" in
      check bool "worker receives no private decision" true (member "subject_inputs" action = `Null);
      match resume () with
      | [items] ->
          let record = List.find (fun item -> text "id" item = task_id) items |> member "record" in
          check string "retained immutable submission" verification_id (text "id" (member "request" record));
          let decision = member "verdict" record in
          check string "original rejection reason" reason (text "reason" decision);
          check string "original producer" "task-author" (text "producer" decision);
          check string "original authority" "reviewer" (text "authority_actor" decision)
      | _ -> fail "the rejection did not reach Fusion exactly once")

let test_fusion_reads_action_and_goal_across_join () =
  let initial_patch = {|[patch]
name="Review action with its Goal"
enabled=true
operator_authority=true
[[utilities]]
id="pair"
kind="join"
slots=["goal","result"]
[[cables]]
id="goal"
from="domain:goals.out.paused"
to="utility:pair.in.slot:goal"
[[cables]]
id="result"
from="addon:desk/composer.out.action_completed:compose"
to="utility:pair.in.slot:result"
[[cables]]
id="joined"
from="utility:pair.out.fire"
to="fusion:fixture.in.deliberate"
[[cables]]
id="direct"
from="addon:desk/composer.out.action_completed:compose"
to="fusion:fixture.in.deliberate"
|} in
  with_held_fusion ~initial_patch
    (fun ~clock ~config ~config_root ~worker ~resume ->
      let hold,release = Eio.Promise.create () in
      worker.barrier := Some hold;
      let request_id,goal = deliver_committed_goal ~config ~config_root in
      await clock (fun () -> !(worker.calls) <> []);
      let receipt = AC.read_receipt ~masc_dir:(Workspace.masc_dir config) ~request_id |> unwrap |> Option.get in
      check (list string) "native action retains only its original private subject" [goal.event_id]
        (List.map Patchbay_frozen_input.event_id receipt.subject_inputs);
      let worker_request = List.hd !(worker.calls) |> member "action" in
      check bool "the worker sees references only" true (member "subject_inputs" worker_request = `Null);
      Sys.remove (Goal_store.goal_events_path config);
      Eio.Promise.resolve release ();
      await clock (fun () -> List.length (fusion_refusals config_root) = 2);
      let events = fusion_refusals config_root in
      check bool "one original terminal, one derived Join" true
        (List.exists Patchbay_signal.is_addon_action_terminal events
         && List.exists (fun (event:Patchbay_signal.trigger_envelope) -> Patchbay_signal.out_port_matches_fact Patchbay_first_class.Out_utility_fire event.fact) events);
      let prompts = resume () in
      check int "both receivers resolved every input before the model boundary" 2 (List.length prompts);
      List.iter (fun items ->
        let find id = List.find (fun item -> text "id" item = id) items |> member "record" in
        check string "original Goal occurrence" goal.event_id (find goal.subject_key |> text "event_id");
        check bool "confirmed action result" true (member "composed" (find "desk/composer:act:compose") = `Bool true))
        prompts;
      check closed "the confirmed source was acknowledged" Confirmed (ledger config request_id);
      check int "no duplicate worker execution" 1 (List.length !(worker.calls)))

let held_engine_message = "named-output recovery observed the parent's engine lock"

let witness_engine_owner state_path =
  let lock_path = File_lock_eio.lock_file_path state_path in
  match File_lock_eio.try_with_durable_lock_observed ~lock_path (fun () -> ()) with
  | Lock_held_elsewhere -> print_endline held_engine_message
  | Lock_attempted (Lock_not_acquired error | Body_completed {release_error = Some error; _}) ->
      fail (File_lock_eio.durable_lock_error_to_string error)
  | Lock_attempted (Body_completed {release_error = None; _}) ->
      fail "the recovery child expected the engine lock to have a live owner"

let recover_named_outputs_in_child ~expect_held_engine base_path =
  Eio_main.run (fun env ->
    Masc_test_deps.with_server_eio_ready @@ fun () ->
    Masc_test_deps.init_eio_clock env;
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    Eio.Switch.run (fun sw ->
      Eio_context.with_test_env ~sw ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env)
        ~mono_clock:(Eio.Stdenv.mono_clock env) (fun () ->
        let config = Workspace.default_config base_path in
        Patchbay_runtime.register_active_config config;
        Patchbay_runtime.install ();
        if expect_held_engine then
          witness_engine_owner (Patchbay_runtime.state_file_path ~config_root:(Sys.getenv "MASC_CONFIG_DIR"));
        Patchbay_runtime.recover_addon_acts ~config)))

(* The action can already be Emitted while its publisher still needs to
   finish a write under the engine lock. Keep that lock on the parent Eio
   domain until the exec'd child has observed it. The parent can then release
   the lock while its main fiber waits for the child's recovery to finish. *)
let recover_with_live_engine_owner process_mgr ~base_path ~state_path =
  Eio.Switch.run (fun sw ->
    let messages, child_stdout = Eio.Process.pipe ~sw process_mgr in
    let held, signal_held = Eio.Promise.create () in
    let release, signal_release = Eio.Promise.create () in
    let release_lock () = ignore (Eio.Promise.try_resolve signal_release ()) in
    Eio.Fiber.fork ~sw (fun () ->
      File_lock_eio.with_durable_lock ~lock_path:(File_lock_eio.lock_file_path state_path) (fun () ->
        Eio.Promise.resolve signal_held ();
        Eio.Promise.await release)
      |> Result.map_error File_lock_eio.durable_lock_error_to_string |> unwrap);
    Fun.protect ~finally:release_lock (fun () ->
      Eio.Promise.await held;
      let child = start_recovery ~sw process_mgr ~stdout:child_stdout "--recover-named-output-with-owner" base_path in
      Eio.Flow.close child_stdout;
      Eio.Fiber.both (fun () -> await_recovery child 0) (fun () ->
        let reader = Eio.Buf_read.of_flow messages ~max_size:Sys.max_string_length in
        let witnessed = Eio.Buf_read.lines reader |> Seq.exists (String.equal held_engine_message) in
        check bool "the fresh process observed the live engine owner" true witnessed;
        release_lock ();
        Eio.Buf_read.skip_while (fun _ -> true) reader)))

let current_refresh_json store ~instance_id ~request_id =
  match Lane_addon_store.observe_observation_request store ~instance_id ~request_id |> unwrap with
  | Record_current json -> json
  | Record_missing | Record_republished _ -> fail "expected the worker's current named refresh receipt"

let exercise_refresh_republication store ~config ~config_root ~instance_id ~request_id ~calling =
  let module R = Lane_addon_observation_request in
  let terminal = current_refresh_json store ~instance_id ~request_id in
  let expected,seq = match R.read store ~instance_id ~request_id |> unwrap with
    | Some ({phase=Observed seq; input_causes=Some (_::_); _} as row) -> row,seq
    | Some _ | None -> fail "the real worker did not settle the original causal refresh" in
  let save json = Lane_addon_store.save_observation_request store ~instance_id ~request_id json |> unwrap in
  let read_across before publish =
    save before;
    let published = ref false in
    let sync_file fd =
      Unix.fsync fd;
      if not !published then (published := true; publish ()) in
    let result = R.For_testing.read ~sync_file ~sync_parent:Unix.fsync store ~instance_id ~request_id in
    check bool "publication occurred with the first generation still open" true !published;
    result in
  let change field value = function
    | `Assoc fields -> `Assoc ((field,value) :: List.remove_assoc field fields)
    | _ -> fail "expected the native receipt object" in
  Fun.protect ~finally:(fun () -> save terminal) (fun () ->
    let finish () =
      match R.offer store ~instance_id ~request_id ~retired:false |> unwrap with
      | Terminal row when row = expected -> ()
      | Terminal _ | Running | Waiting_for_worker -> fail "the committed sequence did not settle this request" in
    check bool "the reader follows the native Calling to Observed rename with exactly the original roots" true
      (read_across calling finish = Ok (Some expected));
    let queued = change "phase" (`List [`String "Queued"]) calling in
    check bool "a reader may miss the intermediate Calling generation" true
      (read_across queued (fun () -> save calling; finish ()) = Ok (Some expected));
    let reject label before publish expected_error =
      match read_across before publish with
      | Error detail -> check string label expected_error detail
      | Ok _ -> fail label in
    let changed = "republished named observation changed its original input or did not advance" in
    let unrelated : Patchbay_signal.causal_root = {root_event_id="unrelated-task"; revision_digest="elsewhere"; visits=[]} in
    reject "a replacement cannot take another Task's roots" calling
      (fun () -> save (change "input_causes" (Patchbay_engine.causal_roots_to_yojson [unrelated]) terminal)) changed;
    reject "a replacement cannot change the worker's assigned sequence" calling
      (fun () -> save (change "phase" (`List [`String "Observed"; `Int (seq+1)]) terminal)) changed;
    reject "another instance's logical receipt is refused" calling
      (fun () -> save (change "instance_id" (`String "unrelated-instance") terminal))
      "named observation receipt disagrees with its identity";
    let path = Filename.concat (Lane_addon_store.root store) (Lane_addon_store.observation_request_path ~instance_id ~request_id) in
    let checkpoint () =
      let state = Fs_compat.load_file (Patchbay_runtime.state_file_path ~config_root)
        |> Yojson.Safe.from_string |> Patchbay_engine.state_of_yojson |> unwrap in
      Patchbay_engine.addon_observation_checkpoint state ~instance_id in
    let before_damage = checkpoint () in
    reject "different bytes on the opened inode are refused" calling
      (fun () -> write path (String.make (String.length (Yojson.Safe.to_string calling)) '?'))
      "retained file changed during sync";
    (match Patchbay_runtime.retry_pending_deliveries ~config with
     | Error error -> check bool "the engine refuses the damaged pending source" true
          (Patchbay_runtime.equal_emit_refusal error.refusal Addon_output_unavailable)
     | Ok () -> fail "the corrupt receipt cannot authorize the output");
    check bool "the damaged receipt did not advance the source checkpoint" true (before_damage = checkpoint ());
    let other_path = path ^ ".other" in
    write other_path (Yojson.Safe.to_string terminal);
    Fun.protect ~finally:(fun () -> Sys.remove other_path) (fun () ->
      reject "a symlink to a matching terminal receipt is refused" calling
        (fun () -> Sys.remove path; Unix.symlink other_path path)
        "retained path is not a regular file";
      Sys.remove path))

let test_requested_named_output_feedback mode () =
  let module B = Lane_addon_output_source in
  let module Q = Keeper_registry_event_queue in
  let keeper = "output-reader" and other = "output-auditor" in
  let with_workspace root f = Masc_test_rbac_fixture.with_fixture ~base_path:root
    ~operator_keepers:[keeper;other] (fun _ -> f ()) in
  with_chain_env ~initial_patch:output_patch ~with_workspace (fun ~env ~sw ~clock ~config ~config_root ~worker ~declare:_ ->
    let instance = Option.get (live_instance config) in
    await clock (fun () -> List.mem rows_committed (told_reader ~config_root));
    let store = Lane_addon_store.of_config config in
    let target = match mode with `Act -> "addon:desk/composer.in.act:compose" | `Refresh -> "addon:desk/composer.in.refresh" in
    let cable id from target wake = Printf.sprintf
      "[[cables]]\nid=%S\nfrom=%S\nto=%S\nwake=%S\nexclude_actor=false\n" id from target wake in
    write (Filename.concat config_root "patches/act-chain.toml")
      ("[patch]\nname=\"Worker output return\"\nenabled=true\noperator_authority=true\n" ^
       cable "seed" "domain:tasks.out.task_submitted" target "now" ^
       cable "request" ("keeper:"^keeper^".out.turn_closed") target "now" ^
       cable "return" "addon:desk/composer.out.rows" ("keeper:"^keeper^".in.inbox") "now" ^
       cable "audit" "addon:desk/composer.out.rows" ("keeper:"^other^".in.inbox") "now" ^
       cable "held" ("keeper:"^keeper^".out.stalled") "keeper:reader.in.inbox" "carry");
    let schedules who = (Schedule_store.read_state_result config |> Result.map_error Schedule_store.read_error_to_string |> unwrap).schedules
      |> List.filter (fun row -> Schedule_payload_projection.wake_keeper_name row = Some who) in
    let wake row = Schedule_payload_projection.patchbay_wake_receipt row |> unwrap |> Option.get in
    let seed = submit_committed_task ~title:"Seed named output" config in
    await clock (fun () -> List.length (schedules keeper)=1 && List.length (schedules other)=1);
    let first = List.hd (schedules keeper) in
    let roots = (wake first).event.causes in
    check bool "the named output carries the actual Task source" true
      (List.exists (fun (r:Patchbay_signal.causal_root) -> r.root_event_id=seed.event_id) roots);
    let digest = Schedule_domain.payload_digest first.payload in
    let occurrence_id = Schedule_occurrence_id.make ~schedule_instance_id:first.schedule_instance_id
      ~schedule_id:first.schedule_id ~due_at:first.due_at ~payload_digest:digest |> Schedule_occurrence_id.to_string in
    let recipient,stimulus = Keeper_schedule_input.for_occurrence ~request:first ~occurrence_id
      ~due_at:first.due_at ~arrived_at:first.due_at |> unwrap in
    check string "real scheduled recipient" keeper recipient;
    let base_path = config.Workspace.base_path in
    let meta = Masc_test_deps.meta_of_json_fixture (`Assoc ["name",`String keeper]) |> unwrap in
    ignore (Keeper_registry.For_testing.register ~base_path keeper meta);
    Fun.protect ~finally:(fun () -> Keeper_registry.For_testing.unregister ~base_path keeper) (fun () ->
      (match Q.enqueue_stimulus_durable_result ~base_path keeper stimulus with
       | Stimulus_enqueued -> () | _ -> fail "the named output schedule did not reach Keeper intake");
      let selections = Q.intake_selections_result ~base_path keeper |> unwrap in
      let turn = Ids.Turn_ref.make ~trace_id:"named-output-return" ~absolute_turn:1 in
      let started,_ = Patchbay_runtime.on_keeper_turn_started_with_sources ~config ~keeper_name:keeper ~turn selections in
      let closed = Patchbay_runtime.prepare_turn_closure ~now:(Time_compat.now ()) ~keeper_name:keeper ~started:(Some started) in
      let visit : Patchbay_signal.cable_visit = {patch_id="act-chain";cable_id="return";recipient=Keeper_visit keeper} in
      check bool "the empty close keeps the actual return cable" true
        (closed.event.causes<>[] && List.for_all (fun (r:Patchbay_signal.causal_root) -> List.mem visit r.visits) closed.event.causes);
      let latest_request () =
        let binding = Lane_addon_store.read_binding store ~instance_id:instance |> unwrap in
        let _,rows = B.of_binding (List.hd binding.readable) |> unwrap in
        List.hd (List.rev rows) in
      let calling = ref None in
      let signal, committed = Eio.Promise.create () in
      Runtime.For_testing.with_output_request_observer (fun ~base_path:_ ~instance_id:id ->
        check string "fixture cut at the real instance binding" instance id;
        (match (latest_request ()).origin with
         | B.Refresh request_id -> calling := Some (current_refresh_json store ~instance_id:id ~request_id)
         | B.Action _ -> ());
        Eio.Promise.resolve committed ()) (fun () ->
        Patchbay_runtime.on_keeper_turn_finished ~config ~keeper_name:keeper ~started:(Some started)
          ~outcome:(Some Keeper_transition_audit.Turn_substantive);
        Eio.Promise.await signal);
      let pending = latest_request () in
      (match mode,pending.origin with
       | `Act, B.Action id -> await clock (fun () -> ledger config id=Confirmed)
       | `Refresh, B.Refresh request_id ->
           await clock (fun () -> match Runtime.offer_named_observation ~config ~instance_id:instance ~request_id |> unwrap with
             | Lane_addon_observation_request.Terminal {phase=Observed seq; _} -> seq=pending.sequence
             | Terminal _ | Waiting_for_worker | Running -> false);
           exercise_refresh_republication store ~config ~config_root ~instance_id:instance ~request_id
             ~calling:(Option.get !calling)
       | _ -> fail "the original named request kind was lost");
      let count_calls () = match mode with `Act -> List.length !(worker.calls) | `Refresh -> !(worker.observations) in
      let calls = count_calls () in
      let process_mgr = Eio.Stdenv.process_mgr env in
      let restart () = await_recovery (start_recovery ~sw process_mgr "--recover-named-outputs" base_path) 0 in
      let patches = Patchbay_toml.patches_dir ~config_root in
      let original = patches ^ ".original" in
      Sys.rename patches original;
      write patches "temporarily unreadable patch directory";
      Fun.protect ~finally:(fun () -> Sys.remove patches; Sys.rename original patches) (fun () ->
        recover_with_live_engine_owner process_mgr ~base_path ~state_path:(Patchbay_runtime.state_file_path ~config_root);
        let state = Fs_compat.load_file (Patchbay_runtime.state_file_path ~config_root)
          |> Yojson.Safe.from_string |> Patchbay_engine.state_of_yojson |> unwrap in
        check bool "the exact accepted output waits while routing is unreadable" true
          (match Patchbay_engine.first_ready_source state with
           | Some source -> source.order=Patchbay_engine.Requested_addon_output
           | None -> false);
        check int "no partial receiver set was dispatched" 1 (List.length (schedules other)));
      restart (); restart ();
      check int "the returned named output did not start another empty Keeper turn" 1 (List.length (schedules keeper));
      check int "the other recipient receives each source exactly once across restart" 2 (List.length (schedules other));
      check int "the native worker was not asked again by recovery" calls (count_calls ());
      check int "a stalled pulse identifies the held return" 1
        (List.length (List.filter (fun row -> text "cable_id" row="held") (carried ~config_root)));
      let received = List.find (fun row -> (wake row).event.event_id<>(wake first).event.event_id) (schedules other) in
      let event = (wake received).event in
      check bool "the recovered output retains only its original input visits for the returning Keeper" true
        (List.exists (fun (r:Patchbay_signal.causal_root) -> r.root_event_id=seed.event_id) event.causes
         && List.for_all (fun (r:Patchbay_signal.causal_root) -> List.mem visit r.visits) event.causes);
      let independent = submit_committed_task ~title:"Independent named output" config in
      await clock (fun () -> List.length (schedules keeper)=2 && List.length (schedules other)=3);
      check bool "fresh Task on the same physical return cable is delivered" true
        (List.exists (fun row -> List.exists (fun (r:Patchbay_signal.causal_root) -> r.root_event_id=independent.event_id)
           (wake row).event.causes) (schedules keeper));
      ignore (Runtime.dispatch ~config ~caller:"test" ~access:Lane_addon_sources.Operator_configuration
        ~operation:Runtime.Observe (`Assoc ["instance_id", `String instance])
        |> Result.map_error Runtime.error_to_string |> unwrap);
      await clock (fun () -> List.length (schedules keeper)=3);
      check bool "an independent Observe retains its ordinary source" true
        (List.exists (fun row -> (wake row).event.causes=[]) (schedules keeper))))

let test_named_and_terminal_outputs_converge_in_one_keeper_cohort () =
  let module S = Patchbay_signal in
  let module Q = Keeper_registry_event_queue in
  let keeper = "paired-reader" and auditor = "paired-auditor" in
  let with_workspace root f =
    Masc_test_rbac_fixture.with_fixture ~base_path:root ~operator_keepers:[keeper;auditor] (fun _ -> f ()) in
  with_chain ~initial_patch:output_patch ~with_workspace (fun ~clock ~config ~config_root ~worker ~declare:_ ->
    (* Let the worker's independent initial observation finish on the initial patch. *)
    await clock (fun () -> List.mem rows_committed (told_reader ~config_root));
    let act = "addon:desk/composer.in.act:compose" in
    let rows = "addon:desk/composer.out.rows" and completed = "addon:desk/composer.out.action_completed:compose" in
    let inbox name = "keeper:" ^ name ^ ".in.inbox" in
    let cable id from to_ = Printf.sprintf
      "[[cables]]\nid=%S\nfrom=%S\nto=%S\nwake=\"now\"\nexclude_actor=false\n" id from to_ in
    write (Filename.concat config_root "patches/act-chain.toml")
      ("[patch]\nname=\"Paired returns\"\nenabled=true\noperator_authority=true\n"
       ^ cable "start" "domain:tasks.out.task_submitted" act
       ^ cable "close" ("keeper:" ^ keeper ^ ".out.turn_closed") act
       ^ cable "rows-return" rows (inbox keeper) ^ cable "completion-return" completed (inbox keeper)
       ^ cable "audit-rows" rows (inbox auditor) ^ cable "audit-completion" completed (inbox auditor));
    let schedules who =
      let all = Schedule_store.read_state_result config |> Result.map_error Schedule_store.read_error_to_string |> unwrap in
      List.filter (fun r -> Schedule_payload_projection.wake_keeper_name r = Some who) all.schedules in
    let wake r = Schedule_payload_projection.patchbay_wake_receipt r |> unwrap |> Option.get in
    let finish_actions count =
      await clock (fun () ->
        List.length !(worker.calls) = count && List.length (schedules auditor) = 2 * count
        && List.for_all (fun call -> ledger config (text "request_id" call) = Confirmed) !(worker.calls));
      retry config in
    let new_since old =
      let id (r:Schedule_domain.schedule_request) = r.schedule_id in
      schedules keeper |> List.filter (fun r -> not (List.exists (fun prior -> id prior=id r) old)) in
    let cable_ids = ["completion-return";"rows-return"] in
    let base_path = config.Workspace.base_path in
    let meta = Masc_test_deps.meta_of_json_fixture (obj ["name", str keeper]) |> unwrap in
    ignore (Keeper_registry.For_testing.register ~base_path keeper meta);
    Fun.protect ~finally:(fun () -> Keeper_registry.For_testing.unregister ~base_path keeper) (fun () ->
      Eio.Switch.run (fun sw ->
        let ctx : _ Keeper_types_profile.context = {
          config; agent_name=keeper; sw; clock; proc_mgr=None; net=None;
          publication_recovery_provider=Masc_test_deps.non_runtime_publication_recovery_provider } in
        let close_cohort absolute_turn requests =
          check (list string) "the cohort contains the two original output cables" cable_ids
            (requests |> List.map (fun r -> (wake r).primary.ref_cable_id) |> List.sort String.compare);
          List.iter (fun (r:Schedule_domain.schedule_request) ->
            let occurrence_id = Schedule_occurrence_id.make ~schedule_instance_id:r.schedule_instance_id
              ~schedule_id:r.schedule_id ~due_at:r.due_at ~payload_digest:(Schedule_domain.payload_digest r.payload)
              |> Schedule_occurrence_id.to_string in
            let destination,stimulus = Keeper_schedule_input.for_occurrence ~request:r ~occurrence_id
              ~due_at:r.due_at ~arrived_at:r.due_at |> unwrap in
            check string "original concrete Keeper" keeper destination;
            match Q.enqueue_stimulus_durable_result ~base_path keeper stimulus with
            | Stimulus_enqueued -> ()
            | Stimulus_storage_error detail -> fail detail
            | Stimulus_already_present | Stimulus_shutdown_reserved _ -> fail "a new occurrence was not admitted") requests;
          let intake = Keeper_heartbeat_stimulus_intake.heartbeat_event_intake ~ctx
              ~meta_after_triage:meta ~pending_board_events:[] in
          Option.iter (fun error -> fail (Keeper_heartbeat_stimulus_intake.event_queue_intake_error_to_string error))
            intake.event_queue_intake_error;
          let selected = Keeper_heartbeat_source_batch.selections intake.source_batch in
          check int "one actual Keeper heartbeat selected both schedule occurrences" 2 (List.length selected);
          Patchbay_runtime.with_selected_turn_causality ~keeper_name:keeper selected (fun () ->
            let turn = Ids.Turn_ref.make ~trace_id:"paired-addon-returns" ~absolute_turn in
            let started,_ = Patchbay_runtime.on_keeper_turn_started_with_sources ~config ~keeper_name:keeper ~turn selected in
            let closure = Patchbay_runtime.prepare_turn_closure ~now:(Time_compat.now ()) ~keeper_name:keeper ~started:(Some started) in
            Patchbay_runtime.on_keeper_turn_finished ~config ~keeper_name:keeper ~started:(Some started)
              ~outcome:(Some Keeper_transition_audit.Turn_substantive);
            List.iter (fun selection -> Q.ack_pending_result ~base_path keeper ~selection |> unwrap) selected;
            S.merge_causal_roots closure.event.causes) in
        let seed = submit_committed_task ~title:"Start both native output cables" config in
        finish_actions 1;
        let first = schedules keeper in
        let parents = close_cohort 1 first in
        List.iter (fun request ->
          let receipt = wake request in
          let root = List.find (fun (r:S.causal_root) -> r.root_event_id=receipt.event.event_id) parents in
          let own : S.cable_visit = {patch_id="act-chain";cable_id=receipt.primary.ref_cable_id;recipient=Keeper_visit keeper} in
          check bool "each input has only its own first visit" true (root.visits=[own])) first;
        check bool "both original effects still name the committed Task" true
          (List.exists (fun (r:S.causal_root) -> r.root_event_id=seed.event_id) parents);
        finish_actions 2;
        let second = new_since first in
        let after_crossing = close_cohort 2 second in
        finish_actions 3;
        check int "each previously unvisited parent crossed its other cable, then both feedback paths stopped"
          4 (List.length (schedules keeper));
        check bool "both return edges have now been visited by every input" true
          (List.for_all (fun (root:S.causal_root) -> List.for_all (fun cable_id ->
             List.mem {S.patch_id="act-chain";cable_id;recipient=Keeper_visit keeper} root.visits) cable_ids) after_crossing);
        let before_fresh = schedules keeper in
        let fresh = submit_committed_task ~title:"Independent work after the two returns settled" config in
        finish_actions 4;
        let resumed = new_since before_fresh in
        check (list string) "the new Task independently wakes the same Keeper over both original cables" cable_ids
          (resumed |> List.map (fun r -> (wake r).primary.ref_cable_id) |> List.sort String.compare);
        check bool "both real effects retain the new Task identity" true
          (List.for_all (fun r -> List.exists (fun (root:S.causal_root) -> root.root_event_id=fresh.event_id)
             (wake r).event.causes) resumed))))

let check_tls_feedback_return ~config ~config_root ~clock ~keeper ~observed ~check_received =
  let module S = Patchbay_signal in
  let module Queue = Keeper_registry_event_queue in
  let cable id source target wake = Printf.sprintf
      "[[cables]]\nid=%S\nfrom=%S\nto=%S\nwake=%S\nexclude_actor=false\n" id source target wake in
  let output = "addon:desk/composer.out.action_completed:compose" in
  let send = "addon:desk/composer.in.act:compose" in
  let target = "keeper:" ^ keeper in
  let patch = "[patch]\nname=\"Return the webhook result\"\nenabled=true\noperator_authority=true\n" ^
    String.concat "\n" [ cable "task-sends" "domain:tasks.out.task_submitted" send "now";
      cable "close-sends" (target ^ ".out.turn_closed") send "now";
      cable "return" output (target ^ ".in.inbox") "now";
      cable "audit" output "keeper:close-auditor.in.inbox" "now";
      cable "held" (target ^ ".out.stalled") "keeper:reader.in.inbox" "carry" ] in
  write (Filename.concat config_root "patches/act-chain.toml") patch;
  let received event_id = List.filter_map (fun (signed, bytes) ->
    let body = Yojson.Safe.from_string bytes in
    if signed && text "source_event_id" (member "payload" body) = event_id
    then Some (text "delivery_id" body) else None) !observed in
  let posted event_id =
    await clock (fun () -> received event_id <> []);
    match received event_id with [id] -> id | [] | _::_::_ -> fail "expected one TLS request from this source" in
  let schedules cable_id =
    let st = Schedule_store.read_state_result config |> Result.map_error Schedule_store.read_error_to_string |> unwrap in
    let requester = "patchbay:act-chain/" ^ cable_id in
    List.filter (fun (r:Schedule_domain.schedule_request) -> String.equal requester r.requested_by.id) st.schedules in
  let observer cable_id = carried ~config_root |> List.filter (fun row -> text "cable_id" row = cable_id) in
  let before = List.length !observed in
  let task = submit_committed_task ~title:"Start the webhook feedback fixture" config in
  let seed_id = posted task.event_id in
  check_received seed_id task;
  let schedule = match schedules "return" with [r] -> r | [] | _::_::_ -> fail "the confirmed Task did not schedule the first return" in
  let payload_digest = Schedule_domain.payload_digest schedule.payload in
  let occurrence_id = Schedule_occurrence_id.make ~schedule_instance_id:schedule.schedule_instance_id
      ~schedule_id:schedule.schedule_id ~due_at:schedule.due_at ~payload_digest |> Schedule_occurrence_id.to_string in
  let recipient, stimulus = Keeper_schedule_input.for_occurrence ~request:schedule ~occurrence_id
      ~due_at:schedule.due_at ~arrived_at:schedule.due_at |> unwrap in
  check string "the return is addressed to the Keeper whose turn will close" keeper recipient;
  let base_path = config.Workspace.base_path in
  let meta = Masc_test_deps.meta_of_json_fixture (`Assoc ["name", `String keeper]) |> unwrap in
  ignore (Keeper_registry.For_testing.register ~base_path keeper meta);
  Fun.protect ~finally:(fun () -> Keeper_registry.For_testing.unregister ~base_path keeper) (fun () ->
    (match Queue.enqueue_stimulus_durable_result ~base_path keeper stimulus with
     | Stimulus_enqueued -> ()
     | Stimulus_already_present -> fail "the original schedule was already accepted"
     | Stimulus_shutdown_reserved _ -> fail "the selected Keeper was stopping"
     | Stimulus_storage_error detail -> fail detail);
    let selected = Queue.intake_selections_result ~base_path keeper |> unwrap in
    check (list string) "the original scheduled occurrence is the only admitted input" [occurrence_id]
      (List.map (fun (s:Keeper_event_queue_state.pending_selection) -> s.source.post_id) selected);
    let turn = Ids.Turn_ref.make ~trace_id:"trace-webhook-return" ~absolute_turn:1 in
    let started,_ = Patchbay_runtime.on_keeper_turn_started_with_sources ~config ~keeper_name:keeper ~turn selected in
    let closure = Patchbay_runtime.prepare_turn_closure ~now:(Time_compat.now ()) ~keeper_name:keeper ~started:(Some started) in
    let visit : S.cable_visit = {patch_id="act-chain"; cable_id="return"; recipient=Keeper_visit keeper} in
    let visited root = List.mem visit root.S.visits in
    check bool "the exact Task and confirmed result entered this otherwise empty turn" true
      (List.exists (fun (r:S.causal_root) -> r.root_event_id = task.event_id) closure.event.causes
       && List.for_all visited closure.event.causes);
    let instance_id = Option.get (live_instance config) in
    let close_id = Runtime.For_testing.with_action_settled_observer
        (fun ~base_path:_ ~instance_id:_ ~request_id:_ ~requester:_ -> ()) (fun () ->
      Patchbay_runtime.on_keeper_turn_finished ~config ~keeper_name:keeper ~started:(Some started)
        ~outcome:(Some Keeper_transition_audit.Turn_substantive);
      let id = posted closure.event.event_id in
      await clock (fun () -> match retained config ~instance_id ~request_id:id with
        | Some row -> row.state = Lane_addon_action.Confirmed | None -> false);
      id) in
    let native = AC.read_receipt ~masc_dir:(Workspace.masc_dir config) ~request_id:close_id |> unwrap |> Option.get in
    check bool "the confirmed POST retains exactly the admitted parents before its callback" true
      (native.input_causes = Some (S.merge_causal_roots closure.event.causes));
    check closed "the native callback was interrupted after the peer accepted" Open (ledger config close_id);
    Patchbay_runtime.recover_addon_acts ~config;
    check_received close_id closure.event;
    check int "the already visited completion cable cannot schedule this Keeper again" 1 (List.length (schedules "return"));
    check int "the empty return emitted stalled from the selected Keeper" 1 (List.length (observer "held"));
    check int "the other active recipient still gets both actual completions" 2 (List.length (schedules "audit"));
    let fresh = submit_committed_task ~title:"Independent work after the empty webhook return" config in
    let fresh_id = posted fresh.event_id in
    check_received fresh_id fresh;
    check bool "new Task input and request identities" true (fresh.event_id <> task.event_id && fresh_id <> seed_id);
    check int "a fresh Task reaches the very same Keeper and its original cable" 2 (List.length (schedules "return"));
    Patchbay_runtime.recover_addon_acts ~config;
    check int "three source occurrences produced three settled HTTPS requests" (before + 3) (List.length !observed))

let tls_webhook_keeper = "tls-outbound-person"

let with_tls_webhook_receiver ?(action_id = "compose") ?(before_response = fun () -> ())
    ?(read_payload = fun (_ : Yojson.Safe.t) -> ()) f =
  let destination = ref webhook_url in
  let observed = ref [] in
  let keeper = tls_webhook_keeper and personal_key = "isolated TLS person credential" in
  let declaration ~enabled = webhook_declaration ~enabled ~keeper ~action_id ~destination:!destination () in
  let with_workspace = with_person_connection ~operator_keepers:["close-auditor"] ~keeper ~personal_key in
  let receiver_path root delivery_id =
    Filename.concat root ("tls-receiver-" ^ AC.sha256_hex delivery_id ^ ".json") in
  let with_runtime ~root ~env ~sw run =
    let module Material = Server_tls_material in
    let now = Ptime.of_float_s (Unix.gettimeofday ()) |> Option.get in
    let material = Material.load_or_generate ~now ~base_path:root ~bind_host:"127.0.0.1"
      ~cert_file:None ~key_file:None |> Result.map_error Material.error_to_string |> unwrap in
    let tls = match Tls.Config.server ~certificates:(`Single (material.chain, material.key))
      ~version:(`TLS_1_3,`TLS_1_3) ~alpn_protocols:[Material.alpn_http1] () with
      | Ok tls -> tls | Error (`Msg detail) -> fail detail in
    let cert_path, _ = Material.self_signed_paths ~base_path:root in
    let listener = Eio.Net.listen ~sw ~reuse_addr:true ~backlog:8 (Eio.Stdenv.net env)
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
    let port = match Eio.Net.listening_addr listener with
      | `Tcp (_, port) -> port | `Unix _ -> fail "fixture requires a TCP listener" in
    let authority = Printf.sprintf "localhost:%d" port in
    destination := "https://" ^ authority ^ "/events";
    write (Filename.concat root ".masc/config/lane-addons/composer.toml") (declaration ~enabled:true);
    let handler _peer (gluten : Httpun.Reqd.t Gluten.Reqd.t) =
      let reqd = gluten.reqd in
      let request = Httpun.Reqd.request reqd in
      let reader = Httpun.Reqd.request_body reqd in
      let buffer = Buffer.create 256 in
      let finish () =
        let bytes = Buffer.contents buffer and headers = Httpun.Headers.to_list request.headers in
        let signature = "sha256=" ^ Digestif.SHA256.(to_hex (hmac_string ~key:personal_key bytes)) in
        let signed_id = try Some (text "delivery_id" (Yojson.Safe.from_string bytes))
          with Yojson.Json_error _ | Yojson.Safe.Util.Type_error _ -> None in
        let verified = request.meth = `POST && String.equal request.target "/events"
          && header "Host" headers = Some authority
          && header "X-MASC-Signature" headers = Some signature
          && Option.is_some signed_id && signed_id = header "Idempotency-Key" headers in
        observed := (verified, bytes) :: !observed;
        let status =
          match signed_id with
          | Some id when verified ->
              read_payload (Yojson.Safe.from_string bytes |> member "payload");
              (match Fs_compat.save_file_atomic_strict_staged (receiver_path root id) bytes with
               | Ok () -> `Accepted | Error _ -> `Internal_server_error)
          | Some _ | None -> `Unauthorized in
        let headers = Httpun.Headers.of_list ["content-length","0"] in
        before_response ();
        Httpun.Reqd.respond_with_string reqd (Httpun.Response.create ~headers status) "" in
      let rec read () = Httpun.Body.Reader.schedule_read reader ~on_eof:finish
        ~on_read:(fun chunk ~off ~len ->
          Buffer.add_string buffer (Bigstringaf.substring chunk ~off ~len); read ()) in
      read () in
    let resolve uri =
      if String.equal (Uri.to_string uri) !destination then Ok [Eio.Net.Ipaddr.V4.loopback]
      else Error Outbound_address.Local_host_name in
    Eio.Fiber.first
      (fun () -> Eio.Switch.run (fun server_sw ->
         Server_bootstrap_http.serve_tls ~sw:server_sw ~clock:(Eio.Stdenv.clock env)
           ~socket:listener ~addr_label:authority ~tls ~request_handler:handler
           ~h2_request_handler:(fun ~stream_end:_ _peer _request -> fail "fixture negotiated HTTP/2")
           ~h2_error_handler:(fun _peer ?request:_ _error _respond -> fail "unexpected HTTP/2 error")))
      (fun () -> Masc_test_deps.with_process_env "SSL_CERT_FILE" (Some cert_path) (fun () ->
         Masc_http_client.with_scoped_pool ~sw ~env (fun () ->
           Patchbay_webhook_outbound.For_testing.with_resolver resolve run))) in
  with_webhook ~with_runtime ~manifest:(package_manifest ~action_tool:action_id) ~declaration ~with_workspace
    (fun ~clock ~config ~config_root ~worker ~declare:_ ->
    let instance_id = Option.get (live_instance config) in
    let subject = Lane_webhook_binding.keeper_subject keeper
      |> Result.map_error Lane_webhook_binding.error_to_string |> unwrap in
    let check_received request_id (envelope : Patchbay_signal.trigger_envelope) =
      await clock (fun () -> match ledger config request_id with
        | Confirmed | Aborted -> true | Open | Missing -> false);
      let receipt = Option.get (retained config ~instance_id ~request_id) in
      check closed (Option.value ~default:"TLS receiver acknowledgement" receipt.detail) Confirmed (ledger config request_id);
      let bytes = In_channel.with_open_bin (receiver_path config.Workspace.base_path request_id) In_channel.input_all in
      check bool "receiver verified and committed the signed bytes" true (List.mem (true,bytes) !observed);
      let body = Yojson.Safe.from_string bytes in
      let payload = member "payload" body in
      check string "same engine ID on disk at the receiver" request_id (text "delivery_id" body);
      check string "same source occurrence on disk at the receiver" envelope.event_id (text "source_event_id" payload);
      check bool "same complete public refs and revisions" true
        (Yojson.Safe.equal (Yojson.Safe.sort (member "refs" payload))
          (Yojson.Safe.sort (`List (List.map Patchbay_addon_chain.payload_ref_to_yojson envelope.refs))));
      check string "the receiving side saw the authenticated owner of this personal connection" subject
        (payload |> member "connection" |> text "principal_fingerprint");
      check int "Lane retained the real peer's HTTP response" 202
        (Option.get receipt.result |> member "http_status" |> Yojson.Safe.Util.to_int) in
    f ~clock ~config ~config_root ~worker ~observed ~check_received)

let test_tls_receiver_commits_before_lane_acceptance () =
  let read_payload payload =
    check bool "non-Fusion delivery keeps the pointer-only schema" false
      (List.mem_assoc "fusion_result" (Yojson.Safe.Util.to_assoc payload)) in
  with_tls_webhook_receiver ~read_payload (fun ~clock ~config ~config_root ~worker ~observed ~check_received ->
    let task = submit_committed_task config in
    await clock (fun () -> !observed <> []);
    let task_delivery_id = match !observed with
      | [true,bytes] -> text "delivery_id" (Yojson.Safe.from_string bytes)
      | _ -> fail "the Task did not reach the receiver as one authentic POST" in
    let chain = match AC.read_receipt ~masc_dir:(Workspace.masc_dir config) ~request_id:task_delivery_id |> unwrap with
      | Some receipt -> receipt | None -> fail "the externally observed Task ID lacked its native cable receipt" in
    check string "the committed Task's cable owns that receipt" "submitted-acts" chain.cable_id;
    check_received task_delivery_id task;
    let owner = match External_activity.keeper tls_webhook_keeper with
      | Some owner -> owner
      | None -> fail "the verified TLS sender has no activity scope" in
    check_webhook_activity ~owner config "confirmed" (Some 202);
    check int "a personal POST stays out of installation activity" 0
      (List.length (webhook_activity config Installation));
    let goal_delivery_id,goal = deliver_committed_goal ~config ~config_root in
    check_received goal_delivery_id goal;
    check bool "distinct cable requests have distinct retained identities" true
      (not (String.equal task_delivery_id goal_delivery_id));
    Patchbay_runtime.recover_addon_acts ~config;
    check int "one actual POST per committed Task or Goal" 2 (List.length !observed);
    check int "the package did not send anything" 0 (List.length !(worker.calls));
    check delivery "each confirmed POST reached the downstream cable"
      (completion ~task:task.subject_key @ completion_for ("goal", goal.subject_key))
      (told_reader ~config_root);
    check_tls_feedback_return ~config ~config_root ~clock ~keeper:tls_webhook_keeper ~observed ~check_received)

(* Fusion's Emitted receipt acknowledges native receiver custody. A host Act
   can still be queued then; only the independently retained 202 plus the exact
   signed bytes committed by this TLS peer prove HTTP acceptance. *)
let test_fusion_terminal_reaches_tls_webhook result () =
  let module F = Patchbay_fusion_receipt in
  let module S = Patchbay_signal in
  let module FC = Patchbay_first_class in
  let port, expected = match result with
    | S.Fusion_settled -> "settled", obj ["outcome",str "settled"; "resolved_answer",str "accepted";
        "decision",obj ["kind",str "recommend";"action",str "publish";"rationale",str "review complete"]]
    | S.Fusion_degraded -> "degraded", obj ["outcome",str "degraded";
        "reason",obj ["kind",str "ref_resolution_failed";"ref_kind",str "task"]] in
  let read_payload payload =
    match text "cable_id" payload with
    | "fusion-send" ->
        check bool "HTTPS recipient reads precisely the public terminal result before its 202" true
          (Yojson.Safe.equal (Yojson.Safe.sort (member "fusion_result" payload)) (Yojson.Safe.sort expected))
    | "joined-send" ->
        check bool "a Join did not grant access to the decision" false
          (List.mem_assoc "fusion_result" (Yojson.Safe.Util.to_assoc payload));
        check bool "the Join still sent the Fusion reference" true
          (List.exists (fun ref_ -> String.equal (text "kind" ref_) "fusion_run")
             (Yojson.Safe.Util.to_list (member "refs" payload)))
    | other -> fail ("unexpected receiving cable: " ^ other) in
  let response_ready,release_response = Eio.Promise.create () in
  with_tls_webhook_receiver ~action_id:"send" ~read_payload ~before_response:(fun () -> Eio.Promise.await response_ready)
    (fun ~clock ~config ~config_root ~worker ~observed ~check_received ->
      write (Filename.concat config_root "patches/act-chain.toml") (Printf.sprintf {|[patch]
name="Send Fusion result"
enabled=true
operator_authority=true
[[cables]]
id="fusion-send"
from="fusion:fixture.out.%s"
to="addon:desk/composer.in.act:send"
|} port);
      let origin = submit_committed_task config in
      check int "the original Task is not itself an outbound send" 0 (List.length !observed);
      let masc_dir = Workspace.masc_dir config in
      let revision = S.envelope_revision_digest origin in
      let row = F.enqueue ~masc_dir ~patch_id:"review" ~cable_id:"deliberate" ~preset_slug:"fixture"
        ~subject_key:origin.subject_key ~input_revision_digest:revision ~inputs:[] ~event:origin
        |> unwrap |> Option.get in
      F.acquire_dispatch ~masc_dir ~patch_id:row.patch_id ~cable_id:row.cable_id ~preset_slug:row.preset_slug
        ~subject_key:row.subject_key ~input_revision_digest:revision |> unwrap |> ignore;
      let evidence : Fusion_types.deliberation_evidence =
        let open Fusion_types in
        let synthesis = {consensus=[];contradictions=[];partial_coverage=[];unique_insights=[];
          blind_spots=["private analysis"];resolved_answer="accepted";
          decision=Recommend {action="publish";rationale="review complete"}} in
        let usage = {input_tokens=1;output_tokens=1} in
        {question="review the committed Task";
         panel=[Answered {model="panel";answer="answer";usage}];judge=Ok synthesis;
         judges=[Synthesized {role=Single;synthesis;usage}];judge_usage=usage;
         tool_trace=empty_tool_trace;seat_routes=[]} in
      let _,stored = match result with
        | S.Fusion_settled -> F.record_settled ~masc_dir ~request_id:row.request_id ~evidence |> unwrap
        | S.Fusion_degraded -> F.record_degraded ~masc_dir ~request_id:row.request_id
            ~reason:(Fusion_evidence_store.Ref_resolution_failed
              {ref_kind="task";ref_id="private-task-id";detail="private source body"}) |> unwrap in
      let source_event_id = F.terminal_event_id row.request_id in
      let event = Patchbay_producer.envelope (Fusion_finished {event_id=source_event_id;
        preset=FC.validate_slug "fixture" |> unwrap;subject_key=origin.subject_key;
        subject_ref=Patchbay_engine.subject_pointer origin;result;
        output_ref={FC.kind=Fusion_run_ref;id=row.request_id;revision_digest=stored.revision_digest};causes=[]}) in
      Eio.Switch.run (fun sw ->
        let compute ~base_dir:_ ~sw:_ ~net:_ ~policy:_ ~invocation:_ = fail "terminal retry must not compute again" in
        let publish () = Patchbay_fusion_host.For_testing.run_once ~config ~sw
          ~net:(Option.get (Eio_context.get_net_opt ())) ~compute ~request_id:row.request_id |> unwrap in
        let action_for cable effects =
          match List.filter_map (function
            | Patchbay_engine.Trigger_addon_act act when String.equal act.cable_id cable ->
                Some (act.request_id, act.envelope)
            | Trigger_addon_act _ | Wake_keeper _ | Enqueued_group_inbox _ | Emit_derived_trigger _
            | Quorum_understaffed _ | Trigger_addon_refresh _ | Trigger_fusion_deliberate _ -> None) effects with
          | [one] -> one
          | [] | _ :: _ :: _ -> fail ("expected a single selected action on " ^ cable) in
        let pending_id = match result with
          | S.Fusion_settled -> None
          | Fusion_degraded ->
              let path = Fusion_evidence_store.evidence_path ~masc_dir ~run_id:row.request_id |> unwrap in
              let original = In_channel.with_open_bin path In_channel.input_all in
              let pending = Fun.protect ~finally:(fun () -> write path original) (fun () ->
                write path (original ^ " ");
                let id,_ = action_for "fusion-send" (emit ~config event) in
                Patchbay_runtime.retry_pending_deliveries ~config
                  |> Result.map_error Patchbay_runtime.emit_error_to_string |> unwrap;
                check bool "digest mismatch leaves the selected delivery before native Act custody" true
                  (Option.is_none (AC.read_receipt ~masc_dir ~request_id:id |> unwrap));
                check int "unverified evidence never reached HTTPS" 0 (List.length !observed);
                id) in
              Patchbay_runtime.retry_pending_deliveries ~config
                |> Result.map_error Patchbay_runtime.emit_error_to_string |> unwrap;
              Some pending in
        publish ();
        await clock (fun () -> !observed <> []);
        let delivery_id,bytes = match !observed with
          | [true,bytes] -> text "delivery_id" (Yojson.Safe.from_string bytes),bytes
          | _ -> fail "the terminal did not arrive as one authentic HTTPS request" in
        Option.iter (fun id -> check string "repair delivered the original admitted action" id delivery_id) pending_id;
        (match (F.read_receipt ~masc_dir ~request_id:row.request_id |> unwrap |> Option.get).phase with
         | F.Emitted _ -> () | _ -> fail "the Lane receiver did not take native custody");
        let instance_id = Option.get (live_instance config) in
        let awaiting_response = retained config ~instance_id ~request_id:delivery_id |> Option.get in
        check bool "native custody is not HTTP confirmation while the peer holds its reply" true
          (awaiting_response.state = Lane_addon_action.Running && awaiting_response.result=None);
        Eio.Promise.resolve release_response ();
        check_received delivery_id event;
        let payload = Yojson.Safe.from_string bytes |> member "payload" in
        check (list string) "the received request names the actual settled cable and installed send port"
          ["act-chain";"fusion-send";"send";origin.subject_key]
          (List.map (fun name -> text name payload) ["patch_id";"cable_id";"action_id";"subject_key"]);
        let receipt = AC.read_receipt ~masc_dir ~request_id:delivery_id |> unwrap |> Option.get in
        check string "HTTPS ID is the native action receipt's stable ID" delivery_id receipt.request_id;
        check string "native action receipt keeps the original input revision"
          (S.envelope_revision_digest event) receipt.input_revision_digest;
        let retained_action = awaiting_response.action in
        check bool "ordinary Lane status stores only the result pointer" false
          (List.mem_assoc "fusion_result" (retained_action |> member "payload" |> Yojson.Safe.Util.to_assoc));
        publish ();
        Patchbay_runtime.recover_addon_acts ~config;
        publish ();
        check int "terminal replay and native receipt recovery send one HTTPS request" 1 (List.length !observed);
        check int "the package worker never performs the external transport" 0 (List.length !(worker.calls));
        (match (F.read_receipt ~masc_dir ~request_id:row.request_id |> unwrap |> Option.get).phase with
         | F.Emitted _ -> () | _ -> fail "native custody was not acknowledged");
        match result with
        | S.Fusion_degraded -> ()
        | Fusion_settled ->
            write (Filename.concat config_root "patches/act-chain.toml") {|[patch]
name="Join the original Task and its Fusion result"
enabled=true
operator_authority=true
[[utilities]]
id="both"
kind="join"
slots=["task","terminal"]
[[cables]]
id="task-slot"
from="domain:tasks.out.task_submitted"
to="utility:both.in.slot:task"
[[cables]]
id="fusion-slot"
from="fusion:fixture.out.settled"
to="utility:both.in.slot:terminal"
[[cables]]
id="joined-send"
from="utility:both.out.fire"
to="addon:desk/composer.in.act:send"
|};
            ignore (emit ~config origin);
            let joined_id,joined = action_for "joined-send" (emit ~config event) in
            check bool "the second source is the actual released barrier" true (S.out_port_matches_fact Patchbay_first_class.Out_utility_fire joined.fact);
            check_received joined_id joined;
            check int "one signed POST for each distinct source" 2 (List.length !observed);
            write (Filename.concat config_root "patches/act-chain.toml") {|[patch]
name="Only the selected Fusion profile is authorized"
enabled=true
operator_authority=true
[[cables]]
id="other-profile"
from="fusion:other.out.settled"
to="addon:desk/composer.in.act:send"
|};
            let other_profile = FC.validate_slug "other" |> unwrap in
            let borrowed = {event with source=FC.Mod_fusion other_profile} in
            let refused,_ = action_for "other-profile" (emit ~config borrowed) in
            check bool "another profile cannot claim the real terminal receipt" true
              (Option.is_none (AC.read_receipt ~masc_dir ~request_id:refused |> unwrap));
            check int "a valid digest alone grants no new external POST" 2 (List.length !observed)))

let test_plugin_export_without_action_tool () =
  let manifest = {|id="export-only"
revision="1"
title="Export-only plugin"
image="fixture/image"
command=["fixture"]
contributions=["observe"]
[world.tools]
export=["compose","other"]
[resources]
cpus=0.5
memory_bytes=67108864
pids=16
max_reply_bytes=65536
|} in
  with_webhook ~manifest (fun ~clock ~config ~config_root ~worker ~declare:_ ->
    with_receiver accepted (fun posts ->
      let envelope = submitted ~task:"task-from-plugin-export" ~revision:"rev" in
      let request_id = fire config envelope in
      await clock (fun () -> ledger config request_id = Confirmed);
      ignore (check_posted ~key:fixture_key ~request_id envelope posts);
      check delivery "the selected completion rang through the cable" (completion ~task:envelope.subject_key) (told_reader ~config_root);
      check int "there is no package action tool to execute" 0 (List.length !(worker.calls));
      let instance_id = Option.get (live_instance config) in
      let other = obj ["instance_id",str instance_id;"expected_incarnation",str instance_id;
        "request_id",str "ordinary-nonpatch-delivery";"action",obj ["action_id",str "other"]] in
      match Runtime.dispatch ~config ~caller:"fixture" ~access:Lane_addon_sources.Operator_configuration
              ~operation:Runtime.Act other with
      | Error (Runtime.Request_rejected _) ->
          check int "unbound export obtained no HTTP authority" 1 (List.length !posts)
      | Ok _ | Error (Runtime.Policy_rejected _ | Runtime.Runtime_failed _) ->
          fail "an unbound plugin export was treated as a host action"))

let test_webhook_unknown_is_not_replayed () =
  with_webhook (fun ~clock ~config ~config_root ~worker ~declare:_ ->
    let lost () = Error (Masc_http_client.Request_failed (Masc_http_client.Pool.Exchange_failed "reply lost")) in
    with_receiver lost (fun posts ->
      let instance_id = Option.get (live_instance config) in
      let envelope = submitted ~task:"task-webhook-lost-response" ~revision:"rev-lost" in
      let request_id = fire config envelope in
      await clock (fun () -> ledger config request_id = Aborted);
      let receipt = Option.get (retained config ~instance_id ~request_id) in
      check bool "the peer may already have committed the POST" true
        (receipt.state = Lane_addon_action.Outcome_unknown);
      ignore (check_posted ~key:fixture_key ~request_id envelope posts);
      Patchbay_runtime.recover_addon_acts ~config;
      check int "the ambiguous external request was sent once" 1 (List.length !posts);
      check_webhook_activity config "unconfirmed" None;
      check int "the ordinary worker did not run" 0 (List.length !(worker.calls));
      check delivery "an ambiguous response publishes no acceptance" [] (told_reader ~config_root)))

let test_webhook_revoked_after_dns () =
  with_webhook (fun ~clock ~config ~config_root:_ ~worker ~declare:_ ->
    let on_resolve _uri = install_secret config.Workspace.base_path "replacement test credential" in
    with_receiver ~on_resolve accepted (fun posts ->
      let instance_id = Option.get (live_instance config) in
      let envelope = submitted ~task:"task-webhook-revoked" ~revision:"rev" in
      let request_id = fire config envelope in
      await clock (fun () -> ledger config request_id = Aborted);
      let receipt = Option.get (retained config ~instance_id ~request_id) in
      check bool "the rotated grant was refused before HTTP" true
        (receipt.state = Lane_addon_action.Failed_before_effect);
      check (option string) "the retained refusal identifies the changed authority"
        (Some (Lane_webhook_binding.error_to_string Authority_changed)) receipt.detail;
      Patchbay_runtime.recover_addon_acts ~config;
      check int "neither credential was sent" 0 (List.length !posts);
      check_webhook_activity config "not_sent" None;
      check int "no ordinary fallback" 0 (List.length !(worker.calls))))

let check_act_hold ~config ~config_root ~request_id reason =
  let module E = Patchbay_engine in
  check closed "no dispatch receipt before admission" Missing (ledger config request_id);
  match List.find_map (fun (item : E.pending_delivery) -> match item.target with
    | Addon_act target when String.equal target.request_id request_id -> Some (target.executor, item.status)
    | Addon_act _ | Keeper _ | Addon_refresh _ | Addon_observation _ | Fusion _ -> None)
      (pending config_root) with
  | Some (executor, E.Addon_act_held actual) when actual = reason -> executor
  | Some _ | None -> fail "expected the original Act and its typed hold on disk"

let maintenance_pass config =
  Patchbay_goal_producer.catch_up ~config ()
  |> Result.map_error Patchbay_goal_producer.error_to_string |> unwrap |> ignore

let test_act_waits_for_worker_start () =
  let before, enter = Eio.Promise.create () and create, allow_creation = Eio.Promise.create () in
  let created, announce = Eio.Promise.create () and start, allow_start = Eio.Promise.create () in
  let before_creation () = Eio.Promise.resolve enter (); Eio.Promise.await create in
  let before_start () = Eio.Promise.resolve announce (); Eio.Promise.await start in
  let declaration ~enabled = webhook_declaration ~enabled () in
  let with_workspace root f = install_secret root fixture_key; f () in
  with_chain_env ~manifest:(package_manifest ~action_tool:"compose") ~declaration ~with_workspace
    ~before_creation ~before_start (fun ~env:_ ~sw:_ ~clock ~config ~config_root ~worker ~declare:_ ->
      with_receiver accepted (fun posts ->
        Eio.Promise.await before;
        let envelope = submitted ~task:"startup" ~revision:"one" in
        let request_id = fire config envelope in
        let waiting () = check_act_hold ~config ~config_root ~request_id Worker_not_ready in
        let plan = waiting () in
        Eio.Promise.resolve allow_creation ();
        Eio.Promise.await created;
        maintenance_pass config;
        check bool "creating the connection does not finish startup or change authority" true (waiting () = plan);
        check int "no HTTP exchange during startup" 0 (List.length !posts);
        Eio.Promise.resolve allow_start ();
        await clock (fun () -> first_observation config (Option.get (live_instance config)));
        maintenance_pass config;
        await clock (fun () -> ledger config request_id = Confirmed);
        maintenance_pass config;
        ignore (check_posted ~key:fixture_key ~request_id envelope posts);
        check int "one POST after recovery without another Goal row" 1 (List.length !posts);
        check int "package never received the host action" 0 (List.length !(worker.calls))))

let test_act_pins_connection_before_attachment () =
  let envelope = submitted ~task:"first-plan" ~revision:"one" in
  let planned = ref None in
  let with_workspace root f =
    let config = Workspace.default_config root and config_root = Filename.concat root ".masc/config" in
    install_secret root fixture_key;
    with_receiver accepted (fun posts ->
      let request_id = fire config envelope in
      let executor = check_act_hold ~config ~config_root ~request_id Worker_not_ready in
      let revision = match executor with
        | Webhook_action digest -> digest
        | Package_action _ | Unverified_action -> fail "the declaration and key should be verifiable before attachment" in
      let path = Patchbay_runtime.state_file_path ~config_root in
      let original = Fs_compat.load_file path in
      let row = member "pending_deliveries" (Yojson.Safe.from_string original) |> Yojson.Safe.Util.to_list |> List.hd in
      check bool "only the digest is persisted for the webhook" true
        (Yojson.Safe.equal (member "executor" (member "target" row)) (obj ["webhook_authority_revision", str revision]));
      planned := Some (request_id, revision, original);
      check int "absent worker has no transport" 0 (List.length !posts));
    write (Filename.concat config_root "lane-addons/composer.toml")
      (webhook_declaration ~enabled:true ~destination:"https://replacement.example.test/events" ());
    f () in
  with_webhook ~with_workspace (fun ~clock ~config ~config_root ~worker ~declare:_ ->
    with_receiver accepted (fun posts ->
      let request_id, revision, original = Option.get !planned in
      await clock (fun () -> first_observation config (Option.get (live_instance config)));
      let check_changed () =
        maintenance_pass config;
        let executor = check_act_hold ~config ~config_root ~request_id Authority_changed in
        check bool "the first digest survives retry" true (executor = Webhook_action revision);
        check int "no former input reaches the new authority" 0 (List.length !posts) in
      check_changed ();
      write (Filename.concat config_root "lane-addons/composer.toml") (webhook_declaration ~enabled:true ());
      install_secret config.Workspace.base_path "";
      maintenance_pass config;
      ignore (check_act_hold ~config ~config_root ~request_id Authority_unavailable);
      install_secret config.Workspace.base_path "rotated while waiting";
      check_changed ();
      install_secret config.Workspace.base_path fixture_key;
      maintenance_pass config;
      await clock (fun () -> ledger config request_id = Confirmed);
      ignore (check_posted ~key:fixture_key ~request_id envelope posts);
      (* A lost engine ACK after the native worker accepted does not require
         renewed authority and cannot submit the action twice. *)
      install_secret config.Workspace.base_path "changed after acceptance";
      write (Patchbay_runtime.state_file_path ~config_root) original;
      maintenance_pass config;
      check int "native confirmation clears stale engine custody" 0 (List.length (pending config_root));
      check int "only the restored, original authority transmitted" 1 (List.length !posts);
      check int "no fallback to the package" 0 (List.length !(worker.calls))))

let test_act_cannot_inherit_a_later_keeper_grant () =
  let keeper = "late-owner" and key = "late private connection grant" in
  let declaration ~enabled = webhook_declaration ~keeper ~enabled () in
  let initial = submitted ~task:"grant" ~revision:"before" and missing = ref None and replaced = ref None in
  let with_workspace root f =
    Masc_test_rbac_fixture.with_fixture ~base_path:root ~operator_keepers:[] (fun accounts ->
      Masc_test_rbac_fixture.create_person_keeper accounts ~owner:accounts.worker_user_id
        ~keeper_id:"late-keeper" ~engine_name:keeper;
      let config = Workspace.default_config root and config_root = Filename.concat root ".masc/config" in
      with_receiver accepted (fun posts ->
        let request_id = fire config initial in
        missing := Some request_id;
        let executor = check_act_hold ~config ~config_root ~request_id Authority_unverified in
        check bool "no active grant at routing" true (executor = Unverified_action);
        provision_owner_connection accounts ~root ~keeper ~key:"first personal credential";
        let prior = fire config (submitted ~task:"original-grant" ~revision:"one") in
        replaced := Some prior;
        ignore (check_act_hold ~config ~config_root ~request_id:prior Worker_not_ready);
        check int "no transport without a grant" 0 (List.length !posts));
      provision_owner_connection accounts ~root ~keeper ~key;
      f ()) in
  with_webhook ~declaration ~with_workspace (fun ~clock ~config ~config_root ~worker ~declare:_ ->
    with_receiver accepted (fun posts ->
      await clock (fun () -> first_observation config (Option.get (live_instance config)));
      maintenance_pass config;
      let request_id = Option.get !missing in
      ignore (check_act_hold ~config ~config_root ~request_id Authority_unverified);
      ignore (check_act_hold ~config ~config_root ~request_id:(Option.get !replaced) Authority_changed);
      let fresh = submitted ~task:"grant" ~revision:"after" in
      let next = fire config fresh in
      await clock (fun () -> ledger config next = Confirmed);
      check string "the first request ID remains stable after intervening work" request_id (fire config initial);
      maintenance_pass config;
      ignore (check_act_hold ~config ~config_root ~request_id Authority_unverified);
      check int "each held request has one original plan" 2 (List.length (pending config_root));
      ignore (check_posted ~key ~request_id:next fresh posts);
      check int "only a new operation can use the new grant" 1 (List.length !posts);
      check int "no unverified action reached the package" 0 (List.length !(worker.calls))))

let test_act_executor_cannot_switch_to_or_from_a_webhook () =
  let ordinary ~enabled = "operator_authority=true\n" ^ declaration ~enabled in
  let webhook ~enabled = webhook_declaration ~enabled () in
  let run declaration replacement =
    let planned = ref None in
    let with_workspace root f =
      let config = Workspace.default_config root in
      install_secret root fixture_key;
      with_receiver accepted (fun posts ->
        planned := Some (fire config (submitted ~task:"executor-change" ~revision:"one"));
        check int "no send before attachment" 0 (List.length !posts));
      write (Filename.concat root ".masc/config/lane-addons/composer.toml") (replacement ~enabled:true);
      f () in
    with_webhook ~declaration ~with_workspace (fun ~clock ~config ~config_root ~worker ~declare:_ ->
      with_receiver accepted (fun posts ->
        await clock (fun () -> first_observation config (Option.get (live_instance config)));
        maintenance_pass config;
        ignore (check_act_hold ~config ~config_root ~request_id:(Option.get !planned) Authority_changed);
        check int "no HTTP fallback" 0 (List.length !posts);
        check int "no worker fallback" 0 (List.length !(worker.calls)))) in
  run ordinary webhook;
  run webhook ordinary

let test_rewired_cable_cannot_reuse_an_act () =
  let module E = Patchbay_engine in
  let patch_for action = Printf.sprintf {|[patch]
name = "Rewired cable"
enabled = true
operator_authority = true

[[cables]]
id = "submitted-acts"
from = "domain:tasks.out.task_submitted"
to = "addon:desk/composer.in.act:%s"
wake = "now"
exclude_actor = false
|} action in
  let rewire config_root action =
    write (Filename.concat config_root "patches/act-chain.toml") (patch_for action) in
  let route config revision event_id =
    let event = submitted ~task:"rewired" ~revision in
    fire config {event with event_id} in
  let conflicts config_root =
    pending config_root |> List.filter_map (fun (item : E.pending_delivery) ->
      match item.target, item.status with
      | E.Addon_act act, E.Addon_act_held E.Request_target_conflict ->
          Some (act.action_id, act.request_id, item.event.event_id)
      | _ -> None) in
  let planned = ref None in
  let with_workspace root f =
    let config = Workspace.default_config root and config_root = Filename.concat root ".masc/config" in
    let original = route config "one" "first" in
    rewire config_root "publish";
    let fresh = route config "two" "second" in
    check bool "a different input has a distinct operation" false (String.equal original fresh);
    check string "replayed input still names the original operation" original (route config "one" "retarget");
    check bool "a pending plan cannot acknowledge a different port" true
      (conflicts config_root = ["publish", original, "retarget"]);
    planned := Some (original, fresh);
    f () in
  with_chain ~initial_patch:(patch_for "compose") ~with_workspace
    (fun ~clock ~config ~config_root ~worker ~declare:_ ->
      let original, fresh = Option.get !planned in
      maintenance_pass config;
      await clock (fun () -> ledger config original = Confirmed && ledger config fresh = Confirmed);
      rewire config_root "compose";
      check string "the new target's receipt remains its own" fresh (route config "two" "reverse");
      check string "the first target can recover its own result" original (route config "one" "return");
      rewire config_root "publish";
      check string "the second target can recover its own result" fresh (route config "two" "again");
      check string "a repeat conflict is still held" original (route config "one" "retarget-again");
      maintenance_pass config;
      check bool "each conflict holds its own receiver once across recovery" true
        (conflicts config_root = ["publish", original, "retarget"; "compose", fresh, "reverse"]
         && List.length (pending config_root) = 2);
      let calls = !(worker.calls) |> List.map (fun body ->
        let action = member "action" body in
        text "action_id" action, text "source_event_id" action, text "request_id" body) in
      check bool "each input reached only its first port, once" true
        (List.sort compare calls = ["compose", "first", original; "publish", "second", fresh]))

let test_selection_lost_before_lane_admission () =
  with_webhook (fun ~clock ~config ~config_root ~worker ~declare ->
    let original = Option.get (live_instance config) and masc_dir = Workspace.masc_dir config in
    await clock (fun () -> first_observation config original);
    with_receiver accepted (fun posts ->
      let retire () =
        (match AC.recover_all ~masc_dir |> unwrap with
         | [AC.Reconcile_preparing reservation] ->
             check string "the first worker was durably selected" original reservation.instance_id
         | _ -> fail "expected exactly one reserved action before Lane admission");
        declare ~enabled:false;
        await clock (fun () -> Option.is_none (live_instance config)) in
      let event = submitted ~task:"selection-lost" ~revision:"one" in
      let request_id = Patchbay_addon_host.For_testing.with_before_act_admission retire
        (fun () -> fire config event) in
      let waiting reason =
        (match AC.read_receipt ~masc_dir ~request_id |> unwrap with
         | Some {phase=AC.Waiting_for_worker; instance_id; _} ->
             check string "retired worker did not take custody" original instance_id
         | _ -> fail "the original request must be waiting for admission");
        (match pending config_root with
         | [{target=Addon_act target; status=Addon_act_held actual; _}]
           when target.request_id=request_id && reason=actual -> ()
         | _ -> fail "engine lost the waiting request");
        check bool "no native receipt on the first worker" true
          (Option.is_none (retained config ~instance_id:original ~request_id));
        check int "not transmitted before admission" 0 (List.length !posts) in
      Patchbay_runtime.recover_addon_acts ~config;
      waiting Worker_not_ready;
      install_secret config.Workspace.base_path "other grant";
      declare ~enabled:true;
      let directory = Filename.concat config_root "lane-addons" in
      await clock (fun () ->
        ignore (Runtime.reconcile_configuration ~config ~directory |> unwrap);
        match live_instance config with
        | Some id -> not (String.equal original id) && first_observation config id
        | None -> false);
      let next = Option.get (live_instance config) in
      maintenance_pass config;
      waiting Authority_changed;
      install_secret config.Workspace.base_path fixture_key;
      maintenance_pass config;
      await clock (fun () -> ledger config request_id = Confirmed);
      maintenance_pass config;
      check string "only the new ready worker took custody" next
        (Option.get (AC.read_receipt ~masc_dir ~request_id |> unwrap)).instance_id;
      ignore (check_posted ~key:fixture_key ~request_id event posts);
      check int "no package fallback" 0 (List.length !(worker.calls))))

let test_package_action_keeps_its_execution_revision () =
  let original = submitted ~task:"planned-package" ~revision:"one" in
  let planned = ref None in
  let replacement = manifest |> String.split_on_char '\n'
    |> List.map (function "revision=\"1\"" -> "revision=\"2\"" | line -> line)
    |> String.concat "\n" in
  let with_workspace root f =
    let config = Workspace.default_config root and config_root = Filename.concat root ".masc/config" in
    let request_id = fire config original in
    let executor = check_act_hold ~config ~config_root ~request_id Worker_not_ready in
    (match executor with
     | Package_action revision -> planned := Some (request_id, revision)
     | Webhook_action _ | Unverified_action -> fail "missing initial package revision");
    write (Filename.concat root ".masc/package.toml") replacement;
    f () in
  with_chain ~with_workspace (fun ~clock ~config ~config_root ~worker ~declare:_ ->
    with_receiver accepted (fun posts ->
      let request_id, revision = Option.get !planned and other = Option.get (live_instance config) in
      await clock (fun () -> first_observation config other);
      let check_held reason =
        maintenance_pass config;
        let current = check_act_hold ~config ~config_root ~request_id reason in
        check bool "the first package revision is frozen" true (current = Package_action revision);
        check int "a replacement cannot consume the old input" 0 (List.length !(worker.calls)) in
      check_held Authority_changed;
      (* Restoring the declaration alone cannot authorize the running B worker. *)
      write (Filename.concat config.Workspace.base_path ".masc/package.toml") manifest;
      check_held Worker_not_ready;
      let directory = Filename.concat config_root "lane-addons" in
      await clock (fun () ->
        ignore (Runtime.reconcile_configuration ~config ~directory |> unwrap);
        match live_instance config with
        | Some instance -> not (String.equal instance other) && first_observation config instance
        | None -> false);
      maintenance_pass config;
      await clock (fun () -> ledger config request_id = Confirmed);
      maintenance_pass config;
      check (list string) "only the original package processed the one request" [request_id]
        (List.map (text "request_id") !(worker.calls));
      check int "no HTTP transport" 0 (List.length !posts)))

let test_retired_worker_cannot_replay_host_acts () =
  with_webhook (fun ~clock ~config ~config_root:_ ~worker ~declare ->
    let instance_id = Option.get (live_instance config) in
    await clock (fun () -> first_observation config instance_id);
    let entered, announce = Eio.Promise.create () in
    let on_resolve _uri = Eio.Promise.resolve announce (); Eio.Fiber.await_cancel () in
    with_receiver ~on_resolve accepted (fun posts ->
      let running = fire config (submitted ~task:"running-host" ~revision:"one") in
      Eio.Promise.await entered;
      let queued = fire config (submitted ~task:"queued-host" ~revision:"one") in
      let state request_id = (Option.get (retained config ~instance_id ~request_id)).state in
      check bool "the original worker owns both requests" true
        (state running = Lane_addon_action.Running && state queued = Lane_addon_action.Queued);
      declare ~enabled:false;
      await clock (fun () -> ledger config running = Aborted && ledger config queued = Aborted);
      check bool "in-flight outcome remains unknown" true (state running = Lane_addon_action.Outcome_unknown);
      check bool "unstarted request failed before dispatch" true (state queued = Lane_addon_action.Failed_before_effect);
      declare ~enabled:true;
      await clock (fun () -> match live_instance config with
        | Some current -> not (String.equal instance_id current) && first_observation config current
        | None -> false);
      Patchbay_runtime.recover_addon_acts ~config;
      maintenance_pass config;
      check int "no replay by the new worker" 0 (List.length !posts);
      check int "no package action" 0 (List.length !(worker.calls))))

let test_reconcile_adds_and_removes_a_live_webhook_port () =
  let ordinary ~enabled = "operator_authority=true\n" ^ declaration ~enabled in
  with_webhook ~declaration:ordinary (fun ~clock ~config ~config_root ~worker ~declare:_ ->
    let directory = Filename.concat config_root "lane-addons" in
    let replace bytes =
      let current = Option.get (live_instance config) in
      write (Filename.concat directory "composer.toml") bytes;
      await clock (fun () ->
        ignore (Runtime.reconcile_configuration ~config ~directory |> unwrap);
        match live_instance config with
        | Some next -> not (String.equal next current) && first_observation config next
        | None -> false) in
    with_receiver accepted (fun posts ->
      let send task =
        let request_id = fire config (submitted ~task ~revision:"rev") in
        await clock (fun () -> match ledger config request_id with
          | Confirmed | Aborted -> true | Missing | Open -> false);
        check closed "each chosen executor answered" Confirmed (ledger config request_id) in
      send "ordinary-before-connection";
      check int "the initial declared worker ran" 1 (List.length !(worker.calls));
      replace (webhook_declaration ~enabled:true ());
      send "admitted-webhook";
      check int "same package, newly applied host port" 1 (List.length !posts);
      check int "the worker did not also run" 1 (List.length !(worker.calls));
      replace (ordinary ~enabled:true);
      send "ordinary-after-removal";
      check int "the removed host port was not reused" 1 (List.length !posts);
      check int "the original worker action is available again" 2 (List.length !(worker.calls))))

let test_person_keeper_uses_only_its_bound_connection () =
  let keeper = "outbound-person" and personal_key = "isolated person-only fixture key" in
  let declaration ~enabled = webhook_declaration ~keeper ~enabled () in
  let with_workspace = with_person_connection ~keeper ~personal_key in
  with_webhook ~declaration ~with_workspace (fun ~clock ~config ~config_root:_ ~worker:_ ~declare:_ ->
    with_receiver accepted (fun posts ->
      let envelope = submitted ~task:"task-owned-connection" ~revision:"rev-person" in
      let request_id = fire config envelope in
      await clock (fun () -> ledger config request_id = Confirmed);
      let payload = check_posted ~key:personal_key ~request_id envelope posts in
      let identity = payload |> member "connection" |> member "identity" in
      check string "the connection identifies the registered personal Keeper" keeper (text "keeper" identity);
      check string "the installed grant is a Keeper grant" "keeper" (text "kind" identity);
      let principal = Lane_webhook_binding.keeper_subject keeper
        |> Result.map_error Lane_webhook_binding.error_to_string |> unwrap in
      check string "the authenticated account owns that Keeper" principal
        (payload |> member "connection" |> text "principal_fingerprint");
      check bool "the submitted task's actor was a different principal" true
        (envelope.actor <> Some keeper)))

let recover_fusion_terminal_in_new_process base_path request_id =
  Eio_main.run (fun env ->
    Masc_test_deps.init_eio_clock env;
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    Eio.Switch.run (fun sw ->
      let clock = Eio.Stdenv.clock env and net = Eio.Stdenv.net env in
      Eio_context.with_test_env ~sw ~clock ~net ~mono_clock:(Eio.Stdenv.mono_clock env) (fun () ->
        let config = Workspace.default_config base_path in
        Patchbay_runtime.install ();
        let compute ~base_dir:_ ~sw:_ ~net:_ ~policy:_ ~invocation:_ = fail "restart repeated models" in
        Patchbay_fusion_host.For_testing.run_once ~config ~sw ~net ~compute ~request_id |> unwrap)))

let () =
  match Array.to_list Sys.argv with
  | [_; "--recover-named-outputs"; base] -> recover_named_outputs_in_child ~expect_held_engine:false base
  | [_; "--recover-named-output-with-owner"; base] -> recover_named_outputs_in_child ~expect_held_engine:true base
  | [_; "--cut-addon-terminal"; base] -> terminal_child ~cut:true base
  | [_; "--recover-addon-terminal"; base] -> terminal_child ~cut:false base
  | [_; "--recover-fusion-terminal"; base; request_id] -> recover_fusion_terminal_in_new_process base request_id
  | _ -> run "Patchbay_addon_act"
    [ ( "in.act",
        [ test_case "a cable into in.act runs the action and publishes its completion" `Quick
            test_a_cable_into_in_act_runs_the_action_and_publishes_its_completion
        ; test_case "a worker that ends first closes the receipt and publishes nothing" `Quick
            test_a_worker_that_ends_first_closes_the_receipt_and_publishes_nothing
        ; test_case "recovery settles a receipt a stopped server left open" `Quick
            test_recovery_settles_a_receipt_a_stopped_server_left_open
        ; test_case "a live retry settles the worker after an interrupted receipt read" `Quick
            test_live_retry_after_interrupted_settlement
        ; test_case "confirmed output retains only its original receivers through a publisher crash" `Quick
            test_confirmed_terminal_crosses_a_receiver_ack_crash
        ; test_case "the last receiver ACK crosses the still-held publication claim" `Quick
            test_last_receiver_ack_hands_off_to_the_released_publisher
        ; test_case "a completion published twice is delivered once" `Quick
            test_a_completion_published_twice_is_delivered_once
        ; test_case "with no live worker nothing is sent and no receipt is written" `Quick
            test_with_no_live_worker_nothing_is_sent_and_no_receipt_is_written
        ; test_case "a native terminal ACK can complete while an independent Task is held" `Quick
            test_terminal_ack_uses_its_own_routing_result ] )
    ; ( "webhook delivery",
        [ test_case "a signed Act POST and its settled receipt survive lost notification" `Quick
            test_webhook_confirmed_recovery
        ; test_case "a loopback TLS receiver commits the signed POST and returns 202" `Quick
            test_tls_receiver_commits_before_lane_acceptance
        ; test_case "a settled Fusion result reaches the installed send port over real TLS" `Quick
            (test_fusion_terminal_reaches_tls_webhook Patchbay_signal.Fusion_settled)
        ; test_case "a degraded Fusion result reaches the installed send port over real TLS" `Quick
            (test_fusion_terminal_reaches_tls_webhook Patchbay_signal.Fusion_degraded)
        ; test_case "an export-only plugin has one declared host port" `Quick
            test_plugin_export_without_action_tool
        ; test_case "the original HTTP exchange is not replayed after a lost response" `Quick
            test_webhook_unknown_is_not_replayed
        ; test_case "the original grant is rechecked after address resolution" `Quick
            test_webhook_revoked_after_dns
        ; test_case "Act waits for startup through creation and resumes on maintenance" `Quick
            test_act_waits_for_worker_start
        ; test_case "a pending Act keeps its endpoint and key before worker attachment" `Quick
            test_act_pins_connection_before_attachment
        ; test_case "a grant issued later cannot authorize an existing Act" `Quick
            test_act_cannot_inherit_a_later_keeper_grant
        ; test_case "the package and a webhook cannot inherit each other's Act" `Quick
            test_act_executor_cannot_switch_to_or_from_a_webhook
        ; test_case "a rewired cable cannot inherit another port's pending or accepted Act" `Quick
            test_rewired_cable_cannot_reuse_an_act
        ; test_case "a worker lost before Lane admission releases only its selection" `Quick
            test_selection_lost_before_lane_admission
        ; test_case "a package Act requires the declared and applied execution revision" `Quick
            test_package_action_keeps_its_execution_revision
        ; test_case "a retired worker never replays queued or running host Acts" `Quick
            test_retired_worker_cannot_replay_host_acts
        ; test_case "reconciliation applies and removes the port without changing the package" `Quick
            test_reconcile_adds_and_removes_a_live_webhook_port
        ; test_case "a personal Keeper signs through the actual installation owner" `Quick
            test_person_keeper_uses_only_its_bound_connection ] )
    ; ( "goal refresh", [ test_case "a named native observation survives both handoffs" `Quick
            test_goal_refresh_survives_both_handoffs
        ; test_case "a started observation with unknown outcome is not reissued" `Quick
            test_a_started_observation_with_unknown_outcome_is_not_reissued
        ; test_case "an observation an ended instance never ran goes to the next instance" `Quick
            test_an_observation_an_ended_instance_never_ran_goes_to_the_next_instance ] )
    ; ( "Fusion Add-on inputs", [
          test_case "a later commit cannot change the selected observation" `Quick
            test_fusion_reads_the_selected_rows_of_each_commit;
          test_case "an uncommitted observation never reaches the model" `Quick
            test_fusion_rejects_uncommitted_observation;
          test_case "an unreadable target binding keeps Fusion queued" `Quick
            test_unreadable_observation_stays_queued;
          test_case "an observation survives a recovered Fusion terminal and another Add-on" `Quick
            test_observation_survives_fusion_action_recovery;
          test_case "an action retains the original private rejection for Fusion" `Quick
            test_rejection_survives_action;
          test_case "action and Goal evidence survive Join and delayed delivery" `Quick
            test_fusion_reads_action_and_goal_across_join ] )
    ; ( "Fusion terminal routing", [
          test_case "unreadable directory retains the original terminal through restart" `Quick
            (test_fusion_terminal_route_recovery Directory_unreadable);
          test_case "one unreadable file cannot discard either original receiver" `Quick
            (test_fusion_terminal_route_recovery File_unreadable);
          test_case "readable empty routing is a completed decision" `Quick
            (test_fusion_terminal_route_recovery Readable_empty);
          test_case "disabled routing is a completed decision" `Quick
            (test_fusion_terminal_route_recovery Disabled_routes);
          test_case "known invalid graph keeps its existing quarantine policy" `Quick
            (test_fusion_terminal_route_recovery Invalid_routes) ] )
    ; ( "Fusion terminal output", [
          test_case "ordinary delayed receiver retry acknowledges Fusion without restarting" `Quick
            (fusion_terminal_recovery ~delayed_ack:true Patchbay_signal.Fusion_settled);
          test_case "settled reaches carry and Act and recovers both ACK boundaries" `Quick
            (fusion_terminal_recovery Patchbay_signal.Fusion_settled);
          test_case "degraded reaches carry and Act and recovers both ACK boundaries" `Quick
            (fusion_terminal_recovery Patchbay_signal.Fusion_degraded);
          test_case "an existing v1 terminal delivers its original result without invented provenance" `Quick
            (fusion_terminal_recovery ~prior_v1:true Patchbay_signal.Fusion_degraded) ] )
    ; ( "joint Goal receivers", [ test_case "a rotated Goal survives both receiver acknowledgements" `Quick
            test_one_rotated_goal_row_reaches_both_receivers ] )
    ; ( "out.<output_id>",
        [ test_case "a committed observation reaches the cable from its output" `Quick
            test_a_committed_observation_reaches_the_cable_from_its_output
        ; test_case "a package Act named output preserves an empty returning Keeper through restart" `Quick
            (test_requested_named_output_feedback `Act)
        ; test_case "an explicit refresh named output preserves an empty returning Keeper through restart" `Quick
            (test_requested_named_output_feedback `Refresh)
        ; test_case "named output and completion converge after the same Keeper admits both" `Quick
            test_named_and_terminal_outputs_converge_in_one_keeper_cohort ] ) ]
