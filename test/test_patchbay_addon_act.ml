(** A patch cable into [addon:<run>/<installation>.in.act:<action_id>] through
    the real engine, runtime, Lane add-on runtime and receipt ledger: patch
    TOML, declaration, reconcile, action queue and receipts are real. Only the
    worker is replaced, and its action can be held on a barrier. *)
open Alcotest
open Masc
module AC = Patchbay_addon_chain

let () = Mirage_crypto_rng_unix.use_default ()

let unwrap = function Ok value -> value | Error message -> fail message

let emit ~config envelope = Patchbay_routing.emit_trigger ~config envelope
let member = Yojson.Safe.Util.member
let text key json = member key json |> Yojson.Safe.Util.to_string
let write path bytes =
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun channel -> output_string channel bytes)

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

let package_manifest ?(world = "") ~action_tool () = Printf.sprintf {|id="composer-package"
revision="1"
title="Patch cable act fixture"
contributions=["observe","act"]
image="fixture/image"
command=["fixture"]
%s[world.actions]
tool="%s"
[world.outputs.rows]
all_lanes = true
[resources]
cpus=0.5
memory_bytes=67108864
pids=16
max_reply_bytes=65536
|} world action_tool
let manifest = package_manifest ~action_tool:"lane_act" ()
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

(* A patch that has the installation read again when a task is made. [belongs]
   is the lines that say whose patch it is. *)
let refresh_on_creation belongs = Printf.sprintf {|[patch]
name = "Refresh chain"
description = ""
enabled = true
%s

[[cables]]
id = "created-refreshes"
from = "domain:tasks.out.task_created"
to = "addon:desk/composer.in.refresh"
wake = "now"
exclude_actor = false
|} belongs
let the_operators = "operator_authority = true"
let a_persons user =
  Printf.sprintf "operator_authority = false\nowner = %S" (Authz_types.User_id.to_string user)
let nobodys = "operator_authority = false"
let write_refresh_patch ~root patch_id belongs =
  write (Filename.concat root (".masc/config/patches/" ^ patch_id ^ ".toml")) (refresh_on_creation belongs)

(* The worker: the arguments of every action it ran, newest first, and a
   barrier its action waits on. *)
type worker = { calls : Yojson.Safe.t list ref; barrier : unit Eio.Promise.t option ref;
                observations : int ref; observation_barrier : unit Eio.Promise.t option ref }

let output : Lane_addon_types.output = { rows = []; coverage = [] }

(* What the worker's action leaves in the installation's output: a row its
   observations do not have. An output is announced when its rows changed, so
   the commit of an action announces [rows]. *)
let composed : Lane_addon_types.output =
  { rows = [ { id = "composed"; lane_id = "composed"; kind = Lane_addon_types.Value;
               title = "composed"; observed_at = 1.; subject_id = "sample"; clock = None;
               actor = None; fields = []; evidence = []; related_ids = [] } ];
    coverage = [] }

let backend worker : Lane_addon_runtime.For_testing.backend = {
  start = (fun ~sw:_ ~state_owner:_ ~instance_id ~installation_id:_ ~package ~binding:_ ~on_authority ~is_live_instance:_ ~on_created ->
    let connection : Lane_addon_runtime.For_testing.connection = {browser=None;
        await_exit = (fun () -> Eio.Fiber.await_cancel ());
        resolved_image = (match Lane_addon_engine.image_of_inspect Lane_addon_types.Docker ("sha256:" ^ String.make 64 'a') with
          | Ok image -> Some image | Error detail -> Alcotest.fail detail);
      observe = (fun ~binding:_ ~sources:_ ->
        incr worker.observations;
        Option.iter Eio.Promise.await !(worker.observation_barrier);
        Ok output);
      exported_tools = (fun () ->
        List.map (fun name -> Mcp_protocol.Mcp_types.tool_of_yojson
          (obj ["name",str name;"description",str "fixture export";"inputSchema",object_schema []]) |> unwrap)
          package.exported_tools);
      call_exported_tool = (fun ~on_result:_ ~on_dispatch:_ ~authorize:_ ~principal:_ ~model:_ ~name:_ ~arguments:_ ->
        Error (Lane_addon_call_context.Transport_error "no exported tools"));
      explain=(fun ~principal:_ ~name:_ ~arguments:_ -> Ok None);
      operator_schema=(fun () -> None);
      observation_effect=(fun _ -> Lane_addon_call_context.May_change);
      call_operator=(fun ~admit:_ ~arguments:_ -> Error Lane_addon_worker_protocol.Operator_unavailable);
      action_schema = (fun () -> Option.map (fun _ -> action_schema) package.action_tool);
      act = (fun ~arguments ->
        worker.calls := arguments :: !(worker.calls);
        Option.iter Eio.Promise.await !(worker.barrier);
        Ok { Lane_addon_action.status = Package_confirmed; result = obj [ "composed", `Bool true ];
             output = Some composed });
      stop = (fun () -> Ok (Lane_addon_lifecycle.Released
        { engine = Lane_addon_lifecycle.Docker_engine "fixture-engine"; container_id = Some instance_id }));
      resource = Lane_addon_lifecycle.Container_resource instance_id; host = None } in
    ignore (on_authority (Lane_addon_lifecycle.Container_authority
      { runtime = Lane_addon_types.Docker; engine = Lane_addon_lifecycle.Docker_engine "fixture-engine" }));
    on_created connection; Ok connection);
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
  List.find_map (fun (instance : Lane_addon_inventory.inventory_instance) ->
    match instance.configuration with
    | Some owner when String.equal owner.id "composer" -> Some instance.instance_id
    | Some _ | None -> None) (Lane_addon_inventory.live_instances ~config)

(* Whether [instance] committed an observation. The live entry exists before
   the backend starts, and the first commit follows the actual start: an
   action sent before it finds no worker. *)
let first_observation config instance =
  let store = Lane_addon_store.of_config config in
  match (Lane_addon_store.read_binding store ~instance_id:instance |> unwrap).readable with
  | [json] -> let _, seq, _ = Lane_addon_store.binding_sequence json |> unwrap in seq > 0
  | [] | _ :: _ :: _ -> false

(* A task submission carrying one revision of the task. *)
let submitted ~task ~revision : Patchbay_signal.trigger_envelope =
  { event_id = "ev-" ^ task ^ "-" ^ revision
  ; source = Patchbay_first_class.Mod_tasks
  ; subject_key = task
  ; fact = Patchbay_signal.Task_submitted
  ; refs = [ { Patchbay_first_class.kind = Patchbay_first_class.Task_ref; id = task; revision_digest = revision } ]
  ; actor = Some "submitter" }

let created ~task : Patchbay_signal.trigger_envelope =
  { (submitted ~task ~revision:"rev-1") with
    event_id = "ev-created-" ^ task; fact = Patchbay_signal.Task_created }

(* Routes the submission and returns the request id of the one act it fired. *)
let fire config envelope =
  let effects = emit ~config envelope in
  match List.filter_map (function
      | Patchbay_engine.Trigger_addon_act { request_id; cable_id; _ } -> Some (cable_id, request_id)
      | Patchbay_engine.Wake_keeper _ | Patchbay_engine.Withheld_from_keeper _ | Patchbay_engine.Withheld_goal_links_unread _
      | Patchbay_engine.Withheld_delivery_unread _ | Patchbay_engine.Withheld_no_member _
      | Patchbay_engine.Withheld_loop _
      | Patchbay_engine.Withheld_quorum_short _ | Patchbay_engine.Withheld_gate_unread _ | Patchbay_engine.Withheld_gate_shut _ | Patchbay_engine.Passed_on _
      | Patchbay_engine.Trigger_addon_refresh _ | Patchbay_engine.Trigger_panel_deliberate _ | Patchbay_engine.Trigger_patch_walk _ -> None) effects with
  | [ "submitted-acts", request_id ] -> request_id
  | acts -> failf "expected one act on submitted-acts, got %d" (List.length acts)

type closed = Open | Owed | Confirmed | Aborted | Missing

let ledger config request_id =
  match AC.read_receipt ~masc_dir:(Workspace.masc_dir config) ~request_id |> unwrap with
  | None -> Missing
  | Some (receipt : AC.chain_receipt) ->
    match receipt.phase with
    | AC.Emitted (AC.Action_confirmed _) -> Confirmed
    | AC.Emitted (AC.Action_aborted _) -> Aborted
    | AC.Settled_pending_emit _ -> Owed
    | AC.Preparing_dispatch | AC.Dispatched_to_worker -> Open

let closed = testable (fun ppf value -> Format.pp_print_string ppf (match value with
  | Open -> "open" | Owed -> "owed" | Confirmed -> "confirmed" | Aborted -> "aborted"
  | Missing -> "missing")) ( = )

(* What the reader's queue holds from the patchbay: each row's event id and
   sentence. *)
let carried (config : Workspace.config) =
  Masc_test_deps.queued_patchbay_events ~base_path:config.base_path ~keeper_name:"reader"
  |> List.map (fun (event_id, _urgency, sentence) -> event_id, sentence)

(* The sentences the reader was told. *)
let told_reader config = List.map snd (carried config)

let look = " Check whether there is work for you."
(* What the reader is told when the composer's action on [task] finished, and
   when the installation committed its [rows] output. *)
let completion ~task = [ "Add-on action compose finished for " ^ task ^ "." ^ look ]
let rows_committed = "Add-on output rows was updated." ^ look
let delivery = list string

(* The completion a confirmed request published: the event the reader holds,
   with the pointer the request's receipt records. *)
let published_completion config request_id : Patchbay_signal.trigger_envelope =
  let event_id =
    match carried config with
    | [ event_id, _ ] -> event_id
    | rows -> failf "expected one row for the reader, got %d" (List.length rows) in
  match AC.read_receipt ~masc_dir:(Workspace.masc_dir config) ~request_id |> unwrap with
  | Some ({ AC.phase = AC.Emitted (AC.Action_confirmed { result_revision_digest }); _ } as receipt) ->
    { event_id
    ; source = Patchbay_first_class.Mod_addon
        { run_id = receipt.AC.run_id; installation_id = receipt.AC.installation_id }
    ; subject_key = receipt.AC.subject_key
    ; fact = Patchbay_signal.Addon_action_completed { action_id = receipt.AC.action_id }
    ; refs = [ AC.make_action_completed_ref ~run_id:receipt.AC.run_id
                 ~installation_id:receipt.AC.installation_id ~action_id:receipt.AC.action_id
                 ~revision_digest:result_revision_digest ]
    ; actor = None }
  | Some _ | None -> fail "the request has no confirmed receipt that was published"

let composer_instance config =
  match live_instance config with
  | Some instance_id -> instance_id
  | None -> fail "the composer has no live instance"

let rows_event_id ~instance_id ~seq = AC.observation_event_id ~instance_id ~seq ~output_id:"rows"

(* The [rows] commit [seq] of [instance_id], as its producer names it. *)
let rows_commit ~instance_id ~seq : Patchbay_signal.trigger_envelope =
  Patchbay_producer.envelope
    (Patchbay_producer.Addon_output_committed
       { event_id = rows_event_id ~instance_id ~seq
       ; run_id = "desk"
       ; installation_id = "composer"
       ; output_id = "rows"
       ; output_ref =
           AC.make_observation_output_ref ~run_id:"desk" ~installation_id:"composer" ~output_id:"rows"
             ~revision_digest:(AC.observation_revision ~instance_id ~seq) })

(* The commit the reader was told of. The reader's row carries only the event
   id, so the commit is the one of the live instance that this id names. *)
let committed_rows config =
  let instance_id = composer_instance config in
  let told = List.map fst (carried config) in
  match List.find_opt (fun seq -> List.mem (rows_event_id ~instance_id ~seq) told) (List.init 8 succ) with
  | None -> fail "the reader holds no row for an early commit of the live instance"
  | Some seq -> rows_commit ~instance_id ~seq

(* What a deliberation is given for [pointer] of [event]. *)
let evidence config (event : Patchbay_signal.trigger_envelope) pointer =
  match Patchbay_addon_evidence.read ~config ~event pointer with
  | Ok (Some record) -> Ok (Yojson.Safe.to_string record)
  | Ok None -> fail "the event was not read as an Add-on event"
  | Error (Patchbay_addon_evidence.Absent detail | Patchbay_addon_evidence.Unreadable detail) -> Error detail

(* A declared installation [composer] on run [desk] with a live worker, the
   patch above, and the runtime installed as the server installs it. *)
let with_chain_env ?(manifest = manifest) ?(declaration = declaration) ?(initial_patch = patch)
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
    Masc_test_deps.with_workspace root (fun () ->
      Eio_main.run (fun env ->
        Masc_test_deps.with_server_eio_ready @@ fun () ->
        Fs_compat.set_fs (Eio.Stdenv.fs env);
        let clock = Eio.Stdenv.clock env in
        Eio.Time.with_timeout_exn clock 20. (fun () -> Eio.Switch.run (fun sw ->
          Eio_context.with_test_env ~sw ~net:(Eio.Stdenv.net env) ~clock
            ~mono_clock:(Eio.Stdenv.mono_clock env) (fun () ->
              with_runtime ~root ~env ~sw @@ fun () ->
              Lane_addon_runtime.For_testing.reset ();
              let config = Workspace.default_config root in
              ignore (Workspace.init config ~agent_name:(Some "test"));
              (* The Keeper the completion cables tell. *)
              Masc_test_deps.declare_fixture_keeper ~base_path:root
                ~sandbox_profile:None "reader";
              Patchbay_runtime.register_active_config config;
              Patchbay_runtime.install ();
              let worker = { calls = ref []; barrier = ref None; observations = ref 0; observation_barrier = ref None } in
              let reconcile () = ignore (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> unwrap) in
              let declare ~enabled =
                write (Filename.concat directory "composer.toml") (declaration ~enabled);
                reconcile () in
              with_workspace root @@ fun () ->
              Lane_addon_runtime.For_testing.with_backend (backend worker) (fun () ->
                reconcile ();
                await clock (fun () -> Option.is_some (live_instance config));
                let instance = List.find (fun (row:Lane_addon_inventory.inventory_instance) ->
                    Some row.instance_id = live_instance config) (Lane_addon_inventory.live_instances ~config) in
                let applied = Option.get instance.configuration in
                (* Reconcile is not sufficient when the server's Eio runtime
                   has not been enabled: current-revision ownership deliberately
                   refuses that state before a host credential is selected. *)
                ignore (Lane_addon_installation_keeper.installation_keeper_owner_at_revision ~config
                  ~installation_id:applied.id ~run_id:instance.run_id
                  ~configuration_revision:applied.revision |> unwrap);
                await clock (fun () -> first_observation config instance.instance_id);
                f ~env ~sw ~clock ~config ~config_root ~worker ~declare;
                Sys.remove (Filename.concat directory "composer.toml");
                reconcile ())))))))

let with_chain ?manifest ?declaration ?initial_patch ?with_workspace ?with_runtime f =
  with_chain_env ?manifest ?declaration ?initial_patch ?with_workspace ?with_runtime
    (fun ~env:_ ~sw:_ -> f)

let test_a_cable_into_in_act_runs_the_action_and_publishes_its_completion () =
  with_chain (fun ~clock ~config ~config_root:_ ~worker ~declare:_ ->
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
    check delivery "nothing is published before the worker finishes" [] (told_reader config);
    Eio.Promise.resolve release ();
    await clock (fun () -> ledger config request_id = Confirmed);
    check delivery "the completion reaches the cable after it" (completion ~task:"task-1")
      (told_reader config);
    check int "the worker ran the action once" 1 (List.length !(worker.calls));
    let completed = published_completion config request_id in
    check (result string string) "a deliberation is given the result the worker confirmed"
      (Ok {|{"composed":true}|})
      (evidence config completed (List.hd completed.Patchbay_signal.refs)))

let refresh_patch ~authority = Printf.sprintf {|[patch]
name = "Refresh on submission"
description = ""
enabled = true
%s

[[cables]]
id = "submitted-refreshes"
from = "domain:tasks.out.task_submitted"
to = "addon:desk/composer.in.refresh"
wake = "now"
exclude_actor = false
|} authority

(* What the refresh cable of [patch_id] did with [event]. *)
let refresh_outcomes config ~patch_id (event : Patchbay_signal.trigger_envelope) =
  let lines =
    Patchbay_passage_store.cable_lines ~masc_root:(Workspace.masc_dir config)
      ~now:(Unix.gettimeofday ()) ~patch_id ~cable_id:"submitted-refreshes" ~limit:8 |> unwrap in
  List.filter_map (fun (line : Patchbay_passage.t) ->
    if String.equal line.envelope.Patchbay_signal.event_id event.event_id
    then Some line.outcome else None) lines.Patchbay_passage_store.newest

(* An add-on with shared storage is one only the operator reads. *)
let test_only_an_operators_cable_reaches_a_private_add_on () =
  let manifest = package_manifest ~world:"[world]\nshared_storage=true\n" ~action_tool:"lane_act" () in
  let declaration ~enabled = "operator_authority=true\n" ^ declaration ~enabled in
  let person = ref None in
  let with_workspace root f =
    Masc_test_rbac_fixture.with_fixture ~base_path:root ~operator_keepers:["reader"] (fun accounts ->
      person := Some (Authz_types.User_id.to_string accounts.worker_user_id);
      f ()) in
  with_chain ~manifest ~declaration ~with_workspace (fun ~clock ~config ~config_root ~worker ~declare:_ ->
    let place name ~authority =
      write (Filename.concat config_root ("patches/" ^ name ^ ".toml")) (refresh_patch ~authority) in
    place "operator-refresh" ~authority:"operator_authority = true";
    place "shared-refresh" ~authority:"operator_authority = false";
    place "persons-refresh" ~authority:(Printf.sprintf "owner = %S" (Option.get !person));
    let envelope = submitted ~task:"task-private" ~revision:"rev-1" in
    let request_id = fire config envelope in
    await clock (fun () -> ledger config request_id = Confirmed);
    check int "the operator's act cable ran the action" 1 (List.length !(worker.calls));
    let completed = published_completion config request_id in
    check (result string string) "a deliberation is given the private result"
      (Ok {|{"composed":true}|})
      (evidence config completed (List.hd completed.Patchbay_signal.refs));
    let first = rows_commit ~instance_id:(composer_instance config) ~seq:1 in
    check bool "and the private rows of a commit" true
      (Result.is_ok (evidence config first (List.hd first.Patchbay_signal.refs)));
    check bool "the operator's refresh cable reaches it" true
      (refresh_outcomes config ~patch_id:"operator-refresh" envelope
       = [ Patchbay_passage.Delivered { row_id = None } ]);
    List.iter (fun patch_id ->
      match refresh_outcomes config ~patch_id envelope with
      | [ Patchbay_passage.Refused _ ] -> ()
      | [] | Patchbay_passage.(Delivered _ | Already_held _ | Refused _ | Not_delivered _) :: _ ->
        failf "%s, which no operator vouched for, was not refused" patch_id)
      [ "shared-refresh"; "persons-refresh" ])

let test_a_worker_that_ends_first_closes_the_receipt_and_publishes_nothing () =
  with_chain (fun ~clock ~config ~config_root:_ ~worker ~declare ->
    let hold, _ = Eio.Promise.create () in
    worker.barrier := Some hold;
    let request_id = fire config (submitted ~task:"task-2" ~revision:"rev-1") in
    await clock (fun () -> List.length !(worker.calls) = 1);
    declare ~enabled:false;
    await clock (fun () -> ledger config request_id = Aborted);
    check delivery "an action whose outcome is unknown publishes no completion" [] (told_reader config);
    declare ~enabled:true;
    await clock (fun () -> Option.is_some (live_instance config));
    Patchbay_runtime.recover_addon_acts ~config;
    check int "and it is not sent to the next worker" 1 (List.length !(worker.calls)))

let settled_without_notice ~clock ~config ~task =
  Lane_addon_runtime.For_testing.with_action_settled_observer
    (fun ~base_path:_ ~instance_id:_ ~request_id:_ ~requester:_ -> ())
    (fun () ->
      let request_id = fire config (submitted ~task ~revision:"rev-1") in
      let instance_id = Option.get (live_instance config) in
      await clock (fun () ->
        match Lane_addon_action_dispatch.retained_action ~config ~instance_id ~request_id |> unwrap with
        | Lane_addon_action_dispatch.Action_held receipt -> receipt.state = Lane_addon_action.Confirmed
        | Lane_addon_action_dispatch.No_action_held | Lane_addon_action_dispatch.No_instance_record -> false);
      request_id)

let test_retry_settlement () =
  with_chain (fun ~clock ~config ~config_root:_ ~worker ~declare:_ ->
    let request_id = settled_without_notice ~clock ~config ~task:"task-retry" in
    let other = settled_without_notice ~clock ~config ~task:"task-other" in
    let masc_dir = Workspace.masc_dir config in
    let path = AC.receipt_path ~masc_dir ~request_id |> unwrap in
    let saved = In_channel.with_open_bin path In_channel.input_all in
    let emit = Patchbay_routing.emit_for_addon ~config in
    write path "{";
    Patchbay_addon_host.settle ~config ~emit ~request_id;
    Patchbay_addon_host.publish_owed ~config ~emit;
    check delivery "an unreadable receipt cannot publish a completion" [] (told_reader config);
    write path saved;
    Patchbay_kept_sources.recover_sources ~config;
    await clock (fun () -> ledger config request_id = Confirmed);
    Patchbay_addon_host.publish_owed ~config ~emit;
    check delivery "one completed signal after the read recovers"
      (completion ~task:"task-retry") (told_reader config);
    check closed "maintenance only reads requests it knows about" Open (ledger config other);
    check int "neither action was dispatched twice" 2 (List.length !(worker.calls)))

let test_recovery_settles_a_receipt_a_stopped_server_left_open () =
  with_chain (fun ~clock ~config ~config_root:_ ~worker ~declare:_ ->
    (* A server that stops before it hears the worker finish leaves the receipt
       as it was when the action was handed over. *)
    let request_id = settled_without_notice ~clock ~config ~task:"task-3" in
    check closed "the receipt is still open" Open (ledger config request_id);
    check delivery "and its completion was never published" [] (told_reader config);
    Patchbay_runtime.recover_addon_acts ~config;
    check closed "recovery reads the worker's answer" Confirmed (ledger config request_id);
    check delivery "and publishes the completion" (completion ~task:"task-3") (told_reader config);
    Patchbay_runtime.recover_addon_acts ~config;
    check delivery "a second recovery owes nothing" (completion ~task:"task-3") (told_reader config);
    check int "the worker ran the action once" 1 (List.length !(worker.calls)))

(* A completion owed while the patches folder cannot be read is not closed by
   a pass that reached no patch: the receipt keeps owing it, and the first
   maintenance tick after the folder comes back publishes it. *)
let test_a_completion_owed_while_no_patch_is_read_stays_owed () =
  with_chain (fun ~clock ~config ~config_root ~worker ~declare:_ ->
    let request_id = settled_without_notice ~clock ~config ~task:"task-7" in
    let patches = Filename.concat config_root "patches" in
    let aside = patches ^ ".aside" in
    Sys.rename patches aside;
    write patches "";
    Patchbay_runtime.recover_addon_acts ~config;
    check closed "recovery reads the worker's answer and the completion stays owed" Owed
      (ledger config request_id);
    check delivery "nothing is published while no patch is read" [] (told_reader config);
    Sys.remove patches;
    Sys.rename aside patches;
    Patchbay_kept_sources.recover_sources ~config;
    await clock (fun () -> ledger config request_id = Confirmed);
    check delivery "the next maintenance tick publishes the completion"
      (completion ~task:"task-7") (told_reader config);
    check int "the worker ran the action once" 1 (List.length !(worker.calls)))

(* A settle told by the worker and one made by recovery can both read the same
   owed completion and publish it. The second carries the same event id, and
   the reader's queue takes an event id once. *)
let test_a_completion_published_twice_is_delivered_once () =
  with_chain (fun ~clock ~config ~config_root:_ ~worker:_ ~declare:_ ->
    let request_id = fire config (submitted ~task:"task-4" ~revision:"rev-1") in
    await clock (fun () -> ledger config request_id = Confirmed);
    check delivery "the completion is delivered" (completion ~task:"task-4") (told_reader config);
    ignore (emit ~config (published_completion config request_id));
    check delivery "the same completion published again adds no row"
      (completion ~task:"task-4") (told_reader config))

(* The action's result carries an output, and the installation commits it as
   its next observation. The attach observation may or may not come after the
   patch is written, so the deliveries are compared as a set: each commit reads
   as the same sentence. *)
let test_a_committed_observation_reaches_the_cable_from_its_output () =
  with_chain (fun ~clock ~config ~config_root ~worker:_ ~declare:_ ->
    write (Filename.concat config_root "patches/out-chain.toml") output_patch;
    let request_id = fire config (submitted ~task:"task-5" ~revision:"rev-1") in
    await clock (fun () -> ledger config request_id = Confirmed);
    await clock (fun () -> List.mem rows_committed (told_reader config));
    check delivery "the output and the completion each reach their own cable"
      (List.sort_uniq compare (rows_committed :: completion ~task:"task-5"))
      (List.sort_uniq compare (told_reader config));
    let committed = committed_rows config in
    let pointer = List.hd committed.Patchbay_signal.refs in
    check bool "a deliberation is given the rows of that commit" true
      (Result.is_ok (evidence config committed pointer));
    let elsewhere =
      { pointer with
        Patchbay_first_class.revision_digest = AC.observation_revision ~instance_id:"another-instance" ~seq:1 } in
    check bool "and nothing for a revision no commit of the Add-on has" true
      (Result.is_error (evidence config committed elsewhere)))

let test_with_no_live_worker_nothing_is_sent_and_no_receipt_is_written () =
  with_chain (fun ~clock ~config ~config_root:_ ~worker ~declare ->
    declare ~enabled:false;
    await clock (fun () -> Option.is_none (live_instance config));
    let request_id = fire config (submitted ~task:"task-4" ~revision:"rev-1") in
    check closed "no receipt" Missing (ledger config request_id);
    check int "no action" 0 (List.length !(worker.calls));
    check delivery "no completion" [] (told_reader config))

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

let with_webhook ?with_runtime ?(manifest = package_manifest ~action_tool:"compose" ()) ?(declaration = fun ~enabled -> webhook_declaration ~enabled ())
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
  match Lane_addon_action_dispatch.retained_action ~config ~instance_id ~request_id |> unwrap with
  | Lane_addon_action_dispatch.Action_held receipt -> Some receipt
  | Lane_addon_action_dispatch.No_action_held | Lane_addon_action_dispatch.No_instance_record -> None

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
  with_webhook (fun ~clock ~config ~config_root:_ ~worker ~declare:_ ->
    with_receiver accepted (fun posts ->
      let instance_id = Option.get (live_instance config) in
      let envelope = submitted ~task:"task-webhook-confirmation" ~revision:"revision-abc" in
      let request_id =
        Lane_addon_runtime.For_testing.with_action_settled_observer
          (fun ~base_path:_ ~instance_id:_ ~request_id:_ ~requester:_ -> ())
          (fun () ->
            let request_id = fire config envelope in
            await clock (fun () -> match retained config ~instance_id ~request_id with
              | Some receipt -> receipt.state = Lane_addon_action.Confirmed | None -> false);
            request_id) in
      let payload = check_posted ~key:fixture_key ~request_id envelope posts in
      check_webhook_activity config "confirmed" (Some 202);
      (match External_activity.webhook_receipts ~base_path:config.Workspace.base_path
               ~installation_id:"composer" ~run_id:"desk" ~readers:[Installation] with
       | Ok [row] ->
           check string "host receipt direction" "OUTBOUND" row.direction;
           check string "host receipt outcome" "confirmed" row.status;
           check (option int) "host receipt HTTP status" (Some 202) row.http_status
       | Ok _ | Error _ -> fail "expected exactly one host dispatch receipt");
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
      Patchbay_runtime.recover_addon_acts ~config;
      Patchbay_runtime.recover_addon_acts ~config;
      check closed "recovery settles the original cable" Confirmed (ledger config request_id);
      check delivery "exactly one downstream completion" (completion ~task:"task-webhook-confirmation") (told_reader config);
      check int "recovery issued no second POST" 1 (List.length !posts);
      check int "package action does not also execute on this port" 0 (List.length !(worker.calls));
      let forged = obj ["instance_id",str instance_id;"expected_incarnation",str instance_id;
        "request_id",str request_id;"action",receipt.action] in
      match Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn ~config ~caller:Patchbay_addon_host.requester
        ~access:Lane_addon_sources.Operator_configuration ~operation:Lane_addon_operation.Act forged with
      | Error (Lane_addon_operation.Policy_rejected _) -> ()
      | Ok _
      | Error (Lane_addon_operation.Request_rejected _ | Lane_addon_operation.Runtime_failed _ | Lane_addon_operation.Authorization_unread _) ->
          fail "generic Act accepted or misclassified a forged native delivery ID"))

let provision_owner_connection accounts ~root ~keeper ~key =
  let path = "/api/v1/keepers/" ^ keeper ^ "/webhook-credentials" in
  let declaration = Filename.concat root ".masc/config/lane-addons/composer.toml" in
  let source_revision = Fs_compat.load_file declaration |> Agent_core_sha256.hex in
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

let with_person_connection ?(operator_keepers=[]) ?(prepare = fun (_ : Masc_test_rbac_fixture.t) -> ())
    ~keeper ~personal_key root f =
  Masc_test_rbac_fixture.with_fixture ~base_path:root ~operator_keepers (fun accounts ->
    Masc_test_rbac_fixture.create_person_keeper accounts ~owner:accounts.worker_user_id
      ~keeper_id:"webhook-owner" ~engine_name:keeper;
    prepare accounts;
    install_secret root "different installation fixture key";
    provision_owner_connection accounts ~root ~keeper ~key:personal_key;
    f ())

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
  with_webhook ~manifest (fun ~clock ~config ~config_root:_ ~worker ~declare:_ ->
    with_receiver accepted (fun posts ->
      let envelope = submitted ~task:"task-from-plugin-export" ~revision:"rev" in
      let request_id = fire config envelope in
      await clock (fun () -> ledger config request_id = Confirmed);
      ignore (check_posted ~key:fixture_key ~request_id envelope posts);
      check delivery "the selected completion rang through the cable" (completion ~task:envelope.subject_key) (told_reader config);
      check int "there is no package action tool to execute" 0 (List.length !(worker.calls));
      let instance_id = Option.get (live_instance config) in
      let other = obj ["instance_id",str instance_id;"expected_incarnation",str instance_id;
        "request_id",str "ordinary-nonpatch-delivery";"action",obj ["action_id",str "other"]] in
      match Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
        ~config ~caller:"fixture" ~access:Lane_addon_sources.Operator_configuration
              ~operation:Lane_addon_operation.Act other with
      | Error (Lane_addon_operation.Request_rejected _) ->
          check int "unbound export obtained no HTTP authority" 1 (List.length !posts)
      | Ok _
      | Error (Lane_addon_operation.Policy_rejected _ | Lane_addon_operation.Runtime_failed _ | Lane_addon_operation.Authorization_unread _) ->
          fail "an unbound plugin export was treated as a host action"))

let test_webhook_unknown_is_not_replayed () =
  with_webhook (fun ~clock ~config ~config_root:_ ~worker ~declare:_ ->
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
      check delivery "an ambiguous response publishes no acceptance" [] (told_reader config)))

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

let test_reconcile_adds_and_removes_a_live_webhook_port () =
  let ordinary ~enabled = "operator_authority=true\n" ^ declaration ~enabled in
  with_webhook ~declaration:ordinary (fun ~clock ~config ~config_root ~worker ~declare:_ ->
    let directory = Filename.concat config_root "lane-addons" in
    let replace bytes =
      let current = Option.get (live_instance config) in
      write (Filename.concat directory "composer.toml") bytes;
      await clock (fun () ->
        ignore (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> unwrap);
        match live_instance config with
        | Some next -> not (String.equal next current) && first_observation config next
        | None -> false) in
    with_receiver accepted (fun posts ->
      let send task =
        let request_id = fire config (submitted ~task ~revision:"rev") in
        await clock (fun () -> match ledger config request_id with
          | Confirmed | Aborted -> true | Missing | Open | Owed -> false);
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

(* What each patch's refresh cable made of [event], from the passage record. *)
let refreshes config (event : Patchbay_signal.trigger_envelope) patch_ids =
  List.map (fun patch_id ->
    let lines =
      Patchbay_passage_store.cable_lines ~masc_root:(Workspace.masc_dir config) ~now:(Time_compat.now ())
        ~patch_id ~cable_id:"created-refreshes" ~limit:8 |> unwrap in
    let answers = List.filter_map (fun (line : Patchbay_passage.t) ->
      if String.equal line.envelope.event_id event.event_id then Some line.outcome else None) lines.newest in
    patch_id, match answers with
      | [ Patchbay_passage.Delivered _ ] -> "read again"
      | [ Patchbay_passage.Refused _ ] -> "refused"
      | [ Patchbay_passage.Already_held _ | Patchbay_passage.Not_delivered _ ] | [] | _ :: _ :: _ ->
        failf "%s has no one answer for the event" patch_id) patch_ids

(* An installation that holds the connection of a person's Keeper is that
   person's. The same event reaches it through every patch below. *)
let test_a_persons_patch_has_their_own_keepers_add_on_read_again () =
  let keeper = "refreshed-person" in
  let declaration ~enabled = webhook_declaration ~keeper ~enabled () in
  let with_workspace root f =
    with_person_connection ~keeper ~personal_key:"isolated person-only fixture key" root f
      ~prepare:(fun accounts ->
        write_refresh_patch ~root "own" (a_persons accounts.worker_user_id);
        write_refresh_patch ~root "neighbours" (a_persons accounts.admin_user_id);
        write_refresh_patch ~root "operators" the_operators;
        write_refresh_patch ~root "shared" nobodys) in
  with_webhook ~declaration ~with_workspace (fun ~clock ~config ~config_root:_ ~worker ~declare:_ ->
    let read = !(worker.observations) in
    let event = created ~task:"task-11" in
    ignore (emit ~config event);
    check (list (pair string string)) "only the owner's patch has it read again"
      [ "own", "read again"; "neighbours", "refused"; "operators", "refused"; "shared", "refused" ]
      (refreshes config event [ "own"; "neighbours"; "operators"; "shared" ]);
    await clock (fun () -> !(worker.observations) > read))

(* The reason an aborted request's receipt closed with. *)
let aborted_reason config request_id =
  match AC.read_receipt ~masc_dir:(Workspace.masc_dir config) ~request_id |> unwrap with
  | Some { AC.phase = AC.Emitted (AC.Action_aborted { reason }); _ } -> reason
  | Some _ | None -> fail "the request has no receipt that closed as aborted"

(* Whether [instance] still has its binding record. *)
let recorded config instance =
  let reading =
    Lane_addon_store.read_binding (Lane_addon_store.of_config config) ~instance_id:instance |> unwrap in
  reading.readable <> [] || reading.unreadable <> []

(* The worker ran a request whose answer never reached the receipt, and then
   the instance's records were removed: a newer instance of the declaration
   stands, and the pass after it deleted the older one's binding and receipts.
   Nothing on disk says any more whether the older instance took the request,
   so the receipt must not close as a request that never reached a worker.

   The receipt is put back by hand to where it stood before [Act] was sent.
   This test does not walk a path that loses the answer; it starts from the
   files such a path leaves. *)
let test_a_receipt_whose_instance_records_were_removed_does_not_close_as_never_reached () =
  with_chain (fun ~clock ~config ~config_root ~worker ~declare ->
    let masc_dir = Workspace.masc_dir config in
    let older = Option.get (live_instance config) in
    let request_id =
      Lane_addon_runtime.For_testing.with_action_settled_observer
        (fun ~base_path:_ ~instance_id:_ ~request_id:_ ~requester:_ -> ())
        (fun () ->
          let request_id = fire config (submitted ~task:"task-8" ~revision:"rev-1") in
          await clock (fun () -> match retained config ~instance_id:older ~request_id with
            | Some receipt -> receipt.state = Lane_addon_action.Confirmed | None -> false);
          request_id) in
    let (receipt : AC.chain_receipt) =
      match AC.read_receipt ~masc_dir ~request_id |> unwrap with
      | Some receipt -> receipt
      | None -> fail "the dispatch wrote no receipt" in
    check string "the receipt names the instance that ran the action" older receipt.instance_id;
    Sys.remove (AC.receipt_path ~masc_dir ~request_id |> unwrap);
    (match
       AC.acquire_dispatch ~masc_dir ~request_id ~patch_id:receipt.patch_id ~cable_id:receipt.cable_id
         ~run_id:receipt.run_id ~installation_id:receipt.installation_id ~instance_id:receipt.instance_id
         ~action_id:receipt.action_id ~subject_key:receipt.subject_key
         ~input_revision_digest:receipt.input_revision_digest |> unwrap
     with
     | AC.Opened _ -> ()
     | AC.Held _ -> fail "the receipt was not put back to before Act");
    declare ~enabled:false;
    await clock (fun () -> Option.is_none (live_instance config));
    declare ~enabled:true;
    await clock (fun () -> match live_instance config with
      | Some newer -> not (String.equal newer older) | None -> false);
    let directory = Filename.concat config_root "lane-addons" in
    await clock (fun () ->
      ignore (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> unwrap);
      not (recorded config older));
    check bool "the older instance's receipt went with its records" true
      (Option.is_none (retained config ~instance_id:older ~request_id));
    Patchbay_runtime.recover_addon_acts ~config;
    check string "the receipt closes without saying the request never reached a worker"
      "outcome_unknown:the instance's records were removed" (aborted_reason config request_id);
    check delivery "no completion is published" [] (told_reader config);
    check int "the worker ran the action once, and it is not sent again" 1 (List.length !(worker.calls)))

(* An Add-on's ids and output names are free text, and a cable from [out.all]
   listens to every output. An event's subject tells its output from every
   other. *)
let test_every_committed_output_is_published () =
  let publish ~installation_id output_ids =
    let events = ref [] in
    Patchbay_addon_host.publish_outputs ~emit:(fun event -> events := event :: !events)
      ~run_id:"home" ~installation_id ~instance_id:"instance-1" ~seq:1 ~output_ids;
    List.rev !events in
  let output_ids = ["rows"; "act:rows"; "pull.request"] in
  let radio = publish ~installation_id:"kitchen:radio" output_ids in
  check (list string) "each output is published" output_ids
    (List.concat_map (fun (event : Patchbay_signal.trigger_envelope) ->
         List.map Patchbay_first_class.out_port_to_string (Patchbay_signal.out_ports_of_fact event.fact))
       radio);
  let subjects =
    List.map (fun (event : Patchbay_signal.trigger_envelope) -> event.subject_key)
      (radio @ publish ~installation_id:"kitchen" ["rows"; "radio:rows"]) in
  check (list string) "no two outputs share a subject"
    (List.sort_uniq String.compare subjects) (List.sort String.compare subjects)

(* What a judge wired to [out.exact:grade] is given: the question the add-on
   asked and the schema the host checks the answer against. A pointer at
   another revision, a request nothing keeps and a question with a picture give
   no text, so no judge answers something else than was asked. *)
let test_a_judge_is_given_the_question_and_its_schema () =
  let module Exact = Lane_addon_exact in
  let module Brief = Patchbay_panel_brief in
  let world =
    Printf.sprintf
      "[world]\nexact_protocol=%d\n[world.exact_outputs.grade]\nschema=\"grade.json\"\n"
      Lane_addon_types.exact_protocol in
  let schema = object_schema [ "passed", obj [ "type", str "boolean" ] ] in
  let with_workspace root f =
    write (Filename.concat root ".masc/grade.json") (Yojson.Safe.to_string schema);
    f () in
  with_chain ~manifest:(package_manifest ~world ~action_tool:"lane_act" ()) ~with_workspace
    (fun ~clock:_ ~config ~config_root:_ ~worker:_ ~declare:_ ->
    let turn role text extra = obj ([ "role", str role; "text", str text ] @ extra) in
    let request ~id messages =
      Exact.request_of_json
        (obj [ "kind", str "exact_output"; "request_id", str id; "output", str "grade"
             ; "system", str "Grade the answer."; "messages", `List messages ])
      |> unwrap in
    let keep (request : Exact.request) =
      let record =
        obj [ "declaration_id", str "composer"; "request_id", str request.request_id
            ; "digest", str (Exact.digest request); "request", Exact.request_to_json request
            ; "attempts", `List []; "final", `Null ] in
      Lane_addon_store.save_exact_request (Lane_addon_store.of_config config)
        ~declaration_id:"composer" ~request_id:request.request_id
        (Lane_addon_action.canonical record |> unwrap)
      |> unwrap in
    let brief ~request_id ~revision_digest =
      let event =
        Patchbay_producer.envelope
          (Patchbay_producer.Addon_exact_requested
             { event_id = "ring-" ^ request_id; run_id = "desk"; installation_id = "composer"
             ; output_id = "grade"; request_id
             ; request_ref =
                 AC.make_exact_request_ref ~run_id:"desk" ~installation_id:"composer" ~request_id
                   ~revision_digest }) in
      Brief.read ~config ~headline:"Judge" ~event (List.hd event.refs) [] in
    let refused label want = function
      | Ok (_ : string) -> failf "%s: a prompt was given" label
      | Error ({ cause; _ } : Brief.unread) ->
          check string label (Brief.cause_to_string want) (Brief.cause_to_string cause) in
    let asked =
      request ~id:"r1"
        [ turn "user" "What is the capital of Peru?" []; turn "assistant" "Lima." []
        ; turn "user" "The operator answered Cusco." [] ] in
    keep asked;
    (match brief ~request_id:"r1" ~revision_digest:(Exact.digest asked) with
     | Error unread -> fail (Brief.cause_to_string unread.cause)
     | Ok prompt ->
         List.iter
           (fun part -> check bool ("the prompt holds: " ^ part) true (String_util.contains_substring prompt part))
           [ "Grade the answer."; "What is the capital of Peru?"; "Lima."
           ; "The operator answered Cusco."; Yojson.Safe.pretty_to_string schema ]);
    refused "a pointer at another revision" Brief.Record_unreadable
      (brief ~request_id:"r1" ~revision_digest:"another");
    refused "a request nothing keeps" Brief.Record_absent
      (brief ~request_id:"r2" ~revision_digest:(Exact.digest asked));
    let one_pixel_png =
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC" in
    let pictured =
      request ~id:"r3"
        [ turn "user" "Which candle is brighter?"
            [ "images", `List [ obj [ "media_type", str "image/png"; "data", str one_pixel_png ] ] ] ] in
    keep pictured;
    refused "a question with a picture" Brief.Record_unreadable
      (brief ~request_id:"r3" ~revision_digest:(Exact.digest pictured)))

let () =
  run "Patchbay_addon_act"
    [ ( "in.act",
        [ test_case "a cable into in.act runs the action and publishes its completion" `Quick
            test_a_cable_into_in_act_runs_the_action_and_publishes_its_completion
        ; test_case "only an operator's cable reaches an add-on the operator alone reads" `Quick
            test_only_an_operators_cable_reaches_a_private_add_on
        ; test_case "a worker that ends first closes the receipt and publishes nothing" `Quick
            test_a_worker_that_ends_first_closes_the_receipt_and_publishes_nothing
        ; test_case "maintenance retries only a failed settlement check" `Quick test_retry_settlement
        ; test_case "recovery settles a receipt a stopped server left open" `Quick
            test_recovery_settles_a_receipt_a_stopped_server_left_open
        ; test_case "a completion owed while no patch is read stays owed" `Quick
            test_a_completion_owed_while_no_patch_is_read_stays_owed
        ; test_case "a completion published twice is delivered once" `Quick
            test_a_completion_published_twice_is_delivered_once
        ; test_case "with no live worker nothing is sent and no receipt is written" `Quick
            test_with_no_live_worker_nothing_is_sent_and_no_receipt_is_written
        ; test_case "a receipt whose instance records were removed does not close as never reached" `Quick
            test_a_receipt_whose_instance_records_were_removed_does_not_close_as_never_reached ] )
    ; ( "in.refresh",
        [ test_case "a person's patch has their own Keeper's add-on read again" `Quick
            test_a_persons_patch_has_their_own_keepers_add_on_read_again ] )
    ; ( "webhook delivery",
        [ test_case "a signed Act POST and its settled receipt survive lost notification" `Quick
            test_webhook_confirmed_recovery
        ; test_case "an export-only plugin has one declared host port" `Quick
            test_plugin_export_without_action_tool
        ; test_case "the original HTTP exchange is not replayed after a lost response" `Quick
            test_webhook_unknown_is_not_replayed
        ; test_case "the original grant is rechecked after address resolution" `Quick
            test_webhook_revoked_after_dns
        ; test_case "reconciliation applies and removes the port without changing the package" `Quick
            test_reconcile_adds_and_removes_a_live_webhook_port
        ; test_case "a personal Keeper signs through the actual installation owner" `Quick
            test_person_keeper_uses_only_its_bound_connection ] )
    ; ( "out.<output_id>",
        [ test_case "a committed observation reaches the cable from its output" `Quick
            test_a_committed_observation_reaches_the_cable_from_its_output
        ; test_case "every committed output is published under its own subject" `Quick
            test_every_committed_output_is_published ] )
    ; ( "out.exact:<output>",
        [ test_case "a judge is given the question and its schema" `Quick
            test_a_judge_is_given_the_question_and_its_schema ] ) ]
