(** Optional observer lifecycle through the public dispatch surface. The fake
    package supplies barriers; no model response or Docker daemon is involved. *)
open Alcotest
open Masc
module Host_runtime = Runtime
module Runtime = struct
  include Lane_addon_runtime
  let dispatch ?caller ?access ~config ~operation args =
    let access = Option.value ~default:(match caller with
      | None -> Lane_addon_sources.Operator_configuration
      | Some keeper -> Lane_addon_sources.Keeper keeper) access in
    Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn ?caller ~access ~config ~operation args
    |> Result.map_error Lane_addon_operation.error_to_string
end
module Types = Lane_addon_types
module Store = Lane_addon_store
module Fake = Lane_addon_fake_engine
module Lifecycle = Lane_addon_lifecycle

open Result.Syntax
let unwrap = function Ok value -> value | Error message -> fail message
let member key json = Yojson.Safe.Util.member key json
let text key json = member key json |> Yojson.Safe.Util.to_string
let int key json = member key json |> Yojson.Safe.Util.to_int
let write path bytes =
  let channel = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out channel) (fun () -> output_string channel bytes)
type fake = {
  bindings : (string, Yojson.Safe.t) Hashtbl.t;
  calls : (string, int) Hashtbl.t;
  stops : (string, int) Hashtbl.t;
  modes : (string, string) Hashtbl.t;
  recovery : (string * string) list ref;
  principals : Lane_addon_call_context.principal list ref;
  models : string option list ref;
  export_arguments : Yojson.Safe.t list ref;
  controller : string option ref;
  admissions : Lane_addon_call_context.admission option list ref;
  call_hold : unit Eio.Promise.t option ref;
  reply : Mcp_protocol.Mcp_types.tool_result option ref;
  start_gate : unit Eio.Promise.t * unit Eio.Promise.u;
  teardown_gate : unit Eio.Promise.t * unit Eio.Promise.u;
  world : Fake.t;
  home : Fake.engine;
}

let fake_output : Types.output = {
  rows = [{ id = "raw-event"; lane_id = "fixture/observation"; kind = Types.Event;
    title = "Actual source bytes retained"; observed_at = 1.; subject_id = "target";
    clock = None; actor = None; fields = []; evidence = []; related_ids = [] }];
  coverage = [{source_id="fixture"; incarnation="run-1"; cursor=Some "1";
               complete=true; detail=None}];
}

(* What the fake worker declares on its private effect port, as the DOS worker
   declares masc_dos_screen and masc_dos_step. [hinted_read] has an MCP
   readOnlyHint true and no declaration. *)
let declared_read = "fixture_read"
let declared_write = "fixture_write"
let hinted_read = "fixture_hinted"
let declared_effects = [declared_read, Lane_addon_call_context.Reads_only;
  declared_write, Lane_addon_call_context.May_change]
let argument_set name arguments =
  match arguments with
  | `Assoc fields -> List.assoc_opt name fields = Some (`Bool true)
  | _ -> false

let make_backend ?observe_step () =
  let home = Fake.docker "engine-a" in
  let state = { bindings=Hashtbl.create 4; calls=Hashtbl.create 4; stops=Hashtbl.create 4; modes=Hashtbl.create 4;
                recovery=ref []; principals=ref []; models=ref []; export_arguments=ref []; controller=ref None; admissions=ref [];
                call_hold=ref None; reply=ref None;
                start_gate = Eio.Promise.create (); teardown_gate = Eio.Promise.create ();
                world = Fake.create home; home } in
  let proven ~engine work =
    Lane_addon_slot.proven (Fake.port state.world) ~expected:engine ~lift:Fun.id work in
  let backend : Runtime.For_testing.backend = {
    start = (fun ~sw ~state_owner:_ ~instance_id ~installation_id:_ ~(package : Types.package) ~binding ~on_authority ~is_live_instance:_ ~on_created ->
      let* container = Types.container package
        |> Result.map_error (fun detail -> Lifecycle.Worker_failed detail) in
      match (Fake.port state.world).read_engine () with
      | Error (Lifecycle.Unreachable detail) -> Error (Lifecycle.Engine_unreachable detail)
      | Error (Lifecycle.Identity_unreadable detail) -> Error (Lifecycle.Worker_failed detail)
      | Ok engine ->
      let released, release = Eio.Promise.create () in
      let stopped = ref false in
      Hashtbl.add state.modes instance_id package.id;
      Hashtbl.add state.bindings instance_id binding;
      (* Real workers retain the Tool objects from protocol initialization. *)
      let input_schema = match package.id with
        | "closed-export" -> `Assoc ["type",`String "object";"properties",`Assoc [];
            "additionalProperties",`Bool false]
        | _ -> `Assoc ["type",`String "object"] in
      let exported_tools = List.map (fun name ->
        let annotations = if name = hinted_read || (package.id = "studio" && name = declared_read)
          then ["annotations", `Assoc ["readOnlyHint", `Bool true]] else [] in
        match Mcp_protocol.Mcp_types.tool_of_yojson (`Assoc (["name",`String name;
          "inputSchema",input_schema] @ annotations)) with
        | Ok tool -> tool | Error message -> fail message) package.exported_tools in
      let connection : Runtime.For_testing.connection = {browser=None;
        await_exit = (fun () -> Eio.Fiber.await_cancel ());
        resolved_image = (match Lane_addon_engine.image_of_inspect Lane_addon_types.Docker ("sha256:" ^ String.make 64 'a') with
          | Ok image -> Some image | Error detail -> Alcotest.fail detail);
                resource = Lifecycle.Container_resource (Agent_core_sha256.hex instance_id);
        (* A package that waits on the host lists no requests; its host cycle
           only ends with the observation every cycle ends with. *)
        host = (if package.id = "declared-read-host" then
            Some {list_requests=(fun ~after:_ -> Ok (`Assoc ["requests", `List []]));
              deliver=(fun ~arguments:_ -> Error "the fixture lists no request")}
          else None);
        exported_tools = (fun () -> exported_tools);
        call_exported_tool = (fun ~on_result:_ ~on_dispatch ~authorize ~principal ~model ~name ~arguments ->
          state.principals := principal :: !(state.principals);
          state.models := model :: !(state.models);
          state.export_arguments := arguments :: !(state.export_arguments);
          let invoke admission =
            let* () = on_dispatch () |> Result.map_error (fun why -> Lane_addon_call_context.Host_refusal why) in
            state.admissions := admission :: !(state.admissions);
            if package.id = "export-hang" then begin
              Hashtbl.replace state.calls (instance_id ^ "/export") 1;
              Eio.Promise.await released
            end;
            Option.iter Eio.Promise.await !(state.call_hold);
            if package.id = "export-error" || argument_set "lose" arguments
               || (package.id = "studio" && name = declared_read
                   && arguments = `Assoc ["channel", `String "disconnected"]) then
              Error (Lane_addon_call_context.Transport_error "response lost after possible mutation")
            else if argument_set "refuse" arguments then
              Error (Lane_addon_call_context.Host_refusal (Lane_addon_call_context.Rejected "fixture refusal"))
            else if argument_set "fail" arguments then
              Ok {(Mcp_protocol.Mcp_types.tool_result_of_text instance_id) with
                  Mcp_protocol.Mcp_types.is_error = Some true}
            else if package.id = "studio" && name = declared_read then
              Ok {(Mcp_protocol.Mcp_types.tool_result_of_text instance_id) with
                  Mcp_protocol.Mcp_types.structured_content =
                    Some (`Assoc ["revision", `String instance_id; "queued", `List [`String "on-deck"]])}
            else if package.id = "program" then
              Ok {(Mcp_protocol.Mcp_types.tool_result_of_text instance_id) with
                  Mcp_protocol.Mcp_types.structured_content = Some arguments}
            else Ok (Option.value !(state.reply)
              ~default:(Mcp_protocol.Mcp_types.tool_result_of_text instance_id)) in
          match authorize with
          | None -> invoke None
          | Some authorize -> authorize ~release_controller:(fun ~holder:_ ~reason:_ ->
              Error (Lane_addon_call_context.Transport_error "release fixture unavailable"))
              ~snapshot:(fun () -> match on_dispatch () with
                | Error _ -> Error "snapshot was not admitted"
                | Ok () -> Ok !(state.controller)) ~invoke);
        explain=(fun ~principal:_ ~name:_ ~arguments:_ -> Ok None);
        operator_schema=(fun () -> if package.id = "machine-producer" then
          Some (`Assoc ["type",`String "object"]) else None);
        observation_effect=(fun name -> match List.assoc_opt name declared_effects with
          | Some declared -> declared
          | None -> Lane_addon_call_context.May_change);
        call_operator=(fun ~admit ~arguments ->
          let* () = admit () in
          Option.iter Eio.Promise.await !(state.call_hold);
          if argument_set "refuse" arguments then Error Lane_addon_worker_protocol.Operator_rejected
          else if argument_set "read" arguments then
            Ok (`Assoc ["io.github.jeong-sik/masc.observation-effect", `String "reads_only"])
          else Error Lane_addon_worker_protocol.Operator_unavailable);
        action_schema = (fun () -> None);
        act = (fun ~arguments:_ -> Error "read-only fixture");
        observe = (fun ~binding:_ ~sources:_ ->
          let call = 1 + Option.value ~default:0 (Hashtbl.find_opt state.calls instance_id) in
          Hashtbl.replace state.calls instance_id call;
          Option.iter (fun step -> step call) observe_step;
          match package.id with
          | "hang" -> Eio.Promise.await released; Error "observer stopped"
          | "error" -> Error "observation unavailable"
          | "rows-only" -> Ok {fake_output with coverage=[]}
          | _ -> Ok fake_output);
        stop = (fun () ->
          let count = 1 + Option.value ~default:0 (Hashtbl.find_opt state.stops instance_id) in
          Hashtbl.replace state.stops instance_id count;
          if package.id = "stop-retry" && count = 1 then Error (Masc.Lane_addon_lifecycle.Cleanup_unconfirmed "cleanup refused")
          else if package.id = "stop-cut-short" && count = 1 then Eio.Fiber.await_cancel ()
          else
            proven ~engine (fun () -> Fake.remove state.world (Agent_core_sha256.hex instance_id); Ok ())
            |> Result.map (fun () ->
              if not !stopped then (stopped := true; Eio.Promise.resolve release ());
              Lifecycle.Released {engine;container_id=Some (Agent_core_sha256.hex instance_id)}))
      } in
      if package.id = "start-error" then Error (Masc.Lane_addon_lifecycle.Worker_failed "startup unavailable")
      else if package.id = "start-gated" then begin
        (* The worker's own teardown outlives the failure it reports, as a real
           worker's container cleanup does. *)
        Eio.Fiber.fork ~sw (fun () -> Eio.Promise.await (fst state.teardown_gate));
        Eio.Promise.await (fst state.start_gate);
        Error (Masc.Lane_addon_lifecycle.Worker_failed "startup unavailable")
      end else begin
        (match on_authority (Lifecycle.Container_authority {runtime=container.runtime;engine}) with
         | Ok () -> ()
         | Error detail -> fail ("engine persistence: " ^ detail));
        ignore (Fake.add (Fake.current state.world) ~id:(Agent_core_sha256.hex instance_id)
          ~name:("masc-lane-" ^ Agent_core_sha256.hex instance_id)
          ~labels:["masc.lane.instance", instance_id] ());
        on_created connection;
        if package.id = "start-hang" then
          (Eio.Promise.await released; Error (Masc.Lane_addon_lifecycle.Worker_failed "initialization stopped"))
        else Ok connection
      end);
    package_ready = (fun ~package ->
      if package.id = "image-missing" then Error "image fixture/image is not on this host" else Ok ());
    acquire = (fun ~access:_ ~store:_ ~package:_ ~resolve_machine_output:_ ~resolve_lane_output:_ ~read_browser_document:_ ~binding:_ ->
      Ok (`List [`Assoc ["original_bytes", `String "captured source before rotation"]]));
    recover_stop = (fun ~state_owner:_ ~instance_id ~authority ~resource ->
      match authority,resource with
      | Lifecycle.Native_admission _,_ | Lifecycle.Container_authority _,Some (Lifecycle.Native_resource _) ->
          Error (Lifecycle.Cleanup_unconfirmed "container fixture requires container authority")
      | Lifecycle.Container_authority {engine;runtime=_},(None | Some (Lifecycle.Container_resource _)) ->
      let container_id = Option.bind resource Lifecycle.container_id in
      match container_id with
      | Some id when id = Agent_core_sha256.hex instance_id ->
          proven ~engine (fun () -> Fake.remove state.world id; Ok ())
          |> Result.map (fun () -> state.recovery := (instance_id, id) :: !(state.recovery);
              Lifecycle.Released {engine;container_id=Some id})
      | Some _ | None -> Error (Masc.Lane_addon_lifecycle.Cleanup_unconfirmed "owner mismatch"));
    condition_met = (fun ~runtime:_ condition -> Fake.condition_met state.world condition);
    sweep = (fun ~runtime:_ ~is_live_instance:_ -> Ok [])
  } in state, backend

let manifest ?refresh_policy ?(max_reply_bytes = 4096) dir mode =
  let path = Filename.concat dir (mode ^ ".toml") in
  write path (Printf.sprintf {|id = %S
revision = "fixture-1"
title = "Lifecycle fixture"
image = "fixture/image"
command = ["observer"]
contributions = ["observe"]
[resources]
cpus = 0.5
memory_bytes = 67108864
pids = 16
max_reply_bytes = %d
|} mode max_reply_bytes ^ Option.fold ~none:"" ~some:(fun policy ->
      "\n[interface]\nrefresh_policy = " ^ Printf.sprintf "%S" policy ^ "\n") refresh_policy);
  path

let dispatch config operation fields = Runtime.dispatch ~config ~operation (`Assoc fields)
let inspect config = unwrap (dispatch config Lane_addon_operation.Inspect [])
let instance config id =
  inspect config |> member "instances" |> Yojson.Safe.Util.to_list
  |> List.find (fun value -> text "instance_id" value = id)
let phase value = text "kind" (member "phase" value)
let attach config dir mode =
  unwrap (dispatch config Lane_addon_operation.Attach ["manifest_path", `String (manifest dir mode);
    "run_id", `String "world"; "binding", `Assoc ["sources", `List []]])
  |> text "instance_id"
let detach config id = ignore (unwrap (dispatch config Lane_addon_operation.Detach ["instance_id", `String id]))
let detach_refused config id = match dispatch config Lane_addon_operation.Detach ["instance_id", `String id] with
  | Error _ -> ()
  | Ok _ -> fail "a Detach whose cleanup is refused must report the failure"
let await clock predicate =
  let rec loop () = if predicate () then () else (Eio.Time.sleep clock 0.001; loop ()) in loop ()
let await_phase clock config id expected = await clock (fun () -> phase (instance config id) = expected)
(* A detached installation that never started keeps no history record, so
   Inspect stops listing it instead of reporting it "detached". *)
let await_unlisted clock config id = await clock (fun () ->
  not (List.exists (fun value -> text "instance_id" value = id)
    (inspect config |> member "instances" |> Yojson.Safe.Util.to_list)))
let machine_runtime_config ~enabled = Printf.sprintf {|[providers.local]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1/v1"
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "local", model = "sample" }]
[runtime.services.local.models.sample]
max-context = 1024
tools-support = false
[machines.msx]
enabled = %b
[machines.dos]
enabled = %b
|} enabled enabled

let with_fixture ?acquire ?observe_step ?(msx_worker=false) f =
  let dir = Filename.temp_file "lane-runtime-" ".fixture" in
  Sys.remove dir; Unix.mkdir dir 0o700;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () ->
    Eio_main.run (fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 15. (fun () ->
        Eio.Switch.run (fun sw ->
          Eio_context.with_test_env ~sw ~net:(Eio.Stdenv.net env)
            ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env) (fun () ->
              Runtime.For_testing.reset ();
              Lane_addon_fleet_broadcast.register_fleet_backend {snapshot=(fun ~config:_ ~caller:_ ~access:_ -> Ok (Masc.Lane_addon_broadcast_delivery.External_sender,[]));
                project=(fun ~config:_ ~sender_authority:_ ~delivery:_ ~recipient:_ -> Error "empty fixture fleet has no recipient")};
              let state, backend = make_backend ?observe_step () in
              let backend = match acquire with None -> backend | Some acquire -> {backend with acquire} in
              Runtime.For_testing.with_backend backend (fun () ->
                let saved_runtime = Runtime_config_commit.For_testing.snapshot () in
                Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore saved_runtime) (fun () ->
                  let path = Filename.concat dir "runtime-fixture.toml" in
                  write path (machine_runtime_config ~enabled:true);
                  ignore (unwrap (Host_runtime.init_default ~config_path:path));
                  let run () = f env sw (Workspace.default_config dir) dir state in
                  if msx_worker then
                    Machine_worker_fixture.with_msx ~other_backend:backend
                      ~clock:(Eio.Stdenv.clock env) ~sw ~base_path:dir
                      (fun ~invoke:_ ~detach -> run (); detach ())
                  else run ())))))))

let test_attach_uses_the_previewed_package () = with_fixture (fun _ _ config dir _ ->
  let path = manifest dir "good" in
  let attach_expected expected =
    dispatch config Lane_addon_operation.Attach ["manifest_path", `String path; "run_id", `String "world";
      "expected_execution_revision", expected; "binding", `Assoc ["sources", `List []]] in
  let package = Lane_addon_manifest.load ~path
    |> Result.map_error Lane_addon_manifest.error_to_string |> unwrap in
  let preview p = `String (Agent_core_sha256.to_hex (Types.execution_package_revision p)) in
  let instances () = member "instances" (inspect config) in
  let before = instances () in
  List.iter (fun expected ->
      check bool "stale or malformed preview rejected" true (Result.is_error (attach_expected expected));
      check bool "no instance started" true (Yojson.Safe.equal before (instances ())))
    [preview { package with id = "changed" }; preview { package with revision = "old" };
     preview { package with command = ["other"] }; `Null; `String ""];
  let attached = unwrap (attach_expected (preview package)) in
  let id = text "instance_id" attached in
  check bool "receipt belongs to the active instance and the preview used at attach" true
    (text "incarnation" attached = id && text "manifest_path" attached = path
     && text "run_id" attached = "world"
     && Yojson.Safe.equal (member "execution_revision" attached) (preview package)
     && Yojson.Safe.equal (member "binding" attached) (`Assoc ["sources", `List []]));
  detach config id)

let addon_entries_since since_seq =
  Log.Ring.recent ~since_seq ~limit:Log.Ring.capacity ~module_filter:"LaneAddon" ~order:`Oldest_first ()
  |> List.filter (fun (entry : Log.Ring.entry) -> String.equal entry.module_name "LaneAddon")

(* Keep the process-wide log sink untouched. Serialize the published entries
   into this fixture's daily file and use the dashboard's installation query. *)
let installation_reader dir entries =
  let now = Unix.gettimeofday () in
  let path = Log.Ring.log_file_path dir (Log.format_utc_date_of now) in
  Out_channel.with_open_bin path (fun channel ->
    List.iter (fun entry ->
      output_string channel (Yojson.Safe.to_string (Log.Ring.entry_to_json entry));
      output_char channel '\n') entries);
  fun installation ->
    let rows = unwrap (Server_logs_query.read_installation_rows ~logs_dir:dir ~now
      ~installation ~limit:Log.Ring.capacity ~min_level:(Log.level_to_int Log.Debug)) in
    List.rev rows.entries

let outcomes event entries =
  List.filter_map (fun (entry : Log.Ring.entry) ->
    if member "event" entry.details = `String event then Some (text "outcome" entry.details)
    else None) entries

let test_attach_and_its_refusal_are_logged () = with_fixture (fun env _ config dir _ ->
  let clock = Eio.Stdenv.clock env in
  let cursor = (Log.Ring.bounds ()).total - 1 in
  let id = attach config dir "good" in
  let other = attach config dir "good" in
  List.iter (fun id -> await clock (fun () -> int "observation_seq" (instance config id) = 1))
    [id; other];
  (match dispatch config Lane_addon_operation.Attach
     ["manifest_path", `String (Filename.concat dir "missing.toml");
      "run_id", `String "refused-run"; "binding", `Assoc []] with
   | Error (_ : string) -> ()
   | Ok _ -> fail "missing manifest was attached");
  ignore (unwrap (dispatch config Lane_addon_operation.Observe ["instance_id", `String id]));
  await clock (fun () -> int "observation_seq" (instance config id) = 2);
  List.iter (detach config) [id; other];
  let entries = addon_entries_since cursor in
  let read = installation_reader dir entries in
  List.iter (fun installation ->
    let rows = read installation in
    check (list string) "manual attach is retrievable" ["attached"] (outcomes "attach" rows);
    check (list string) "worker started" ["started"] (outcomes "start" rows);
    check (list string) "released worker remains retrievable" ["detached"] (outcomes "detach" rows);
    List.iter (fun (entry : Log.Ring.entry) ->
      check string "only this instance" installation (text "instance_id" entry.details)) rows)
    [id; other];
  check (list string) "only the requested installation observed" ["requested"] (outcomes "observe" (read id));
  check (list string) "other installation of the same package" [] (outcomes "observe" (read other));
  match List.filter (fun (entry : Log.Ring.entry) ->
    member "event" entry.details = `String "attach"
    && member "outcome" entry.details = `String "rejected") entries with
  | [rejected] ->
      check string "rejected run" "refused-run" (text "run_id" rejected.details);
      check bool "no installation was created" true (member "installation_id" rejected.details = `Null);
      check bool "no private manifest path" false
        (String_util.contains_substring (Yojson.Safe.to_string (Log.Ring.entry_to_json rejected)) dir);
      check bool "a refusal is a warning" true (rejected.level = Log.Warn)
  | [] | _ :: _ :: _ -> fail "expected a single attach refusal")

let test_hang_error_coalescing_and_primary_progress () = with_fixture (fun env sw config dir state ->
  let clock = Eio.Stdenv.clock env in
  let blocked = attach config dir "hang" in
  await clock (fun () -> Hashtbl.mem state.calls blocked);
  let good = attach config dir "good" in
  await clock (fun () -> int "observation_seq" (instance config good) = 1);
  let failed = attach config dir "error" in
  await_phase clock config failed "failed";
  let primary = Eio.Fiber.fork_promise ~sw (fun () -> "primary action completed") in
  check string "primary work completes before observer release"
    "primary action completed" (Eio.Promise.await_exn primary);
  check Alcotest.int "blocked observation has not been released" 0
    (Option.value ~default:0 (Hashtbl.find_opt state.stops blocked));
  List.iter (fun () -> ignore (unwrap (dispatch config Lane_addon_operation.Observe
    ["instance_id", `String blocked]))) [();();()];
  check bool "coalesced notifications are visible" true
    (int "coalesced_wakes" (instance config blocked) >= 2);
  detach config blocked;
  await_phase clock config blocked "detached";
  ignore (unwrap (dispatch config Lane_addon_operation.Observe ["instance_id", `String good]));
  await clock (fun () -> int "observation_seq" (instance config good) >= 2);
  detach config good; detach config failed;
  await_phase clock config good "detached";
  await_phase clock config failed "detached")

let test_start_and_cleanup_failures_remain_optional () = with_fixture (fun env _ config dir state ->
  let clock = Eio.Stdenv.clock env in
  let cursor = (Log.Ring.bounds ()).total - 1 in
  let initializing = attach config dir "start-hang" in
  await clock (fun () -> Hashtbl.mem state.modes initializing);
  detach config initializing;
  await_phase clock config initializing "detached";
  let startup_error = attach config dir "start-error" in
  await_phase clock config startup_error "failed";
  (* Its worker fiber may still be closing the independent switch. *)
  await clock (fun () -> Result.is_error
    (dispatch config Lane_addon_operation.Observe ["instance_id", `String startup_error]));
  let retry = attach config dir "stop-retry" in
  await clock (fun () -> int "observation_seq" (instance config retry) = 1);
  detach_refused config retry;
  await_phase clock config retry "failed";
  detach config retry;
  await_phase clock config retry "detached";
  let read = installation_reader dir (addon_entries_since cursor) in
  let warnings = List.filter (fun (entry : Log.Ring.entry) -> entry.level = Log.Warn) in
  check (list string) "startup warning belongs to the failed installation"
    ["failed"] (outcomes "start" (warnings (read startup_error)));
  check (list string) "a refused cleanup retains its typed cause"
    ["cleanup_unconfirmed"] (outcomes "cleanup" (warnings (read retry)));
  check (list string) "successful retry announces release"
    ["detached"] (outcomes "detach" (read retry)))

let test_observation_log_transitions () =
  let attempts = ref 0 in
  let private_detail = "private source location" in
  let acquire ~access:_ ~store:_ ~package:_ ~resolve_machine_output:_ ~resolve_lane_output:_
      ~read_browser_document:_ ~binding:_ =
    incr attempts;
    if !attempts <= 2 then Error private_detail else Ok (`List [])
  in
  with_fixture ~acquire (fun env _ config dir _ ->
    let clock = Eio.Stdenv.clock env in
    let cursor = (Log.Ring.bounds ()).total - 1 in
    let id = attach config dir "good" in
    let observe () =
      ignore (unwrap (dispatch config Lane_addon_operation.Observe ["instance_id", `String id]))
    in
    await_phase clock config id "failed";
    observe ();
    await clock (fun () -> !attempts = 2 && phase (instance config id) = "failed");
    List.iter (fun seq ->
      observe ();
      await clock (fun () -> int "observation_seq" (instance config id) = seq)) [1; 2];
    detach config id;
    let rows = installation_reader dir (addon_entries_since cursor) id in
    check (list string) "an outage and its recovery are reported once each"
      ["failed"; "recovered"] (outcomes "observe" rows |> List.filter ((<>) "requested"));
    List.iter (fun entry ->
      check bool "diagnostics stay private" false
        (String_util.contains_substring (Yojson.Safe.to_string (Log.Ring.entry_to_json entry)) private_detail)) rows)

let attach_exporting config dir mode names =
  let path = manifest dir mode in
  let original = In_channel.with_open_bin path In_channel.input_all in
  write path (original ^ "\n[world.tools]\nexport = "
    ^ Yojson.Safe.to_string (`List (List.map (fun name -> `String name) names)) ^ "\n");
  unwrap (dispatch config Lane_addon_operation.Attach ["manifest_path",`String path;
    "run_id",`String "world";"binding",`Assoc ["sources",`List []]]) |> text "instance_id"

(* Whether a Keeper that opens a turn now misses tools that are still coming. *)
let still_starting config =
  Lane_addon_configuration_pass.still_starting ~config ~access:(Lane_addon_sources.Keeper "reader")

(* A failed installation exports nothing, and the same read names it with its
   failure instead of leaving the callers to report that none exists. *)
let test_a_failed_installation_is_read_as_unready () = with_fixture (fun env _ config dir state ->
  let clock = Eio.Stdenv.clock env in
  let observed name = Lane_addon_exports.observation_for_export ~config ~access:Lane_addon_sources.Unauthenticated ~name in
  let toolless = attach config dir "start-hang" in
  await clock (fun () -> Hashtbl.mem state.modes toolless);
  check bool "a starting installation that exports nothing has no tools to come" false (still_starting config);
  detach config toolless;
  await_phase clock config toolless "detached";
  let starting = attach_exporting config dir "start-hang" ["masc_msx_screen"] in
  await clock (fun () -> Hashtbl.mem state.modes starting);
  check bool "a starting installation's observation is refused as starting, not failed" true
    (match observed "masc_msx_screen" with
     | Error (Lane_addon_exports.Unready_installations ({reason=Starting;_}, [])) -> true
     | Error (Lane_addon_exports.Unready_installations _ | Not_yet_observed _ | Ambiguous_installations _) | Ok _ -> false);
  check bool "a starting installation's tools are still coming" true (still_starting config);
  detach config starting;
  await_phase clock config starting "detached";
  check bool "a detached installation's tools are not" false (still_starting config);
  let id = attach_exporting config dir "start-error" ["masc_msx_step"] in
  await_phase clock config id "failed";
  check bool "a failed installation's tools are not" false (still_starting config);
  check bool "a failed installation's observation is refused with its failure" true
    (match observed "masc_msx_step" with
     | Error (Lane_addon_exports.Unready_installations ({reason=Failed _;_}, [])) -> true
     | Error (Lane_addon_exports.Unready_installations _ | Not_yet_observed _ | Ambiguous_installations _) | Ok _ -> false);
  let reading = Lane_addon_exports.tool_export_snapshot ~config
    ~access:Lane_addon_sources.Unauthenticated ~reserved:[] in
  check Alcotest.int "a failed installation exports nothing" 0 (List.length reading.exports);
  (match reading.unready with
   | [unready] ->
       check string "the unready installation is the failed one" id unready.installation;
       check bool "its reason is the failure" true (match unready.reason with
         | Lane_addon_unready.Failed _ -> true
         | Starting | Stopping | Detaching -> false);
       check bool "it is found by the tool it declares" true
         (Lane_addon_unready.declaring ~name:"masc_msx_step" reading.unready = [unready])
   | [] | _ :: _ :: _ -> fail "exactly the failed installation must be unready");
  detach config id;
  await_unlisted clock config id;
  check bool "a detached installation is no longer unready" true
    ((Lane_addon_exports.tool_export_snapshot ~config
      ~access:Lane_addon_sources.Unauthenticated ~reserved:[]).unready = []))

(* Until the first configuration pass after a server start ends, a declared
   installation may have no entry to read. *)
let test_tools_are_coming_until_the_first_pass_ends () = with_fixture (fun env sw config _ _ ->
  let clock = Eio.Stdenv.clock env in
  Fs_compat.mkdir_p (Lane_addon_declaration_files.configuration_directory config);
  check bool "without configuration maintenance nothing is coming" false (still_starting config);
  Lane_addon_configuration_pass.expect_configuration_service ~config;
  check bool "a server that will start it has tools to come" true (still_starting config);
  Lane_addon_configuration_pass.start_configuration_service ~config ~sw ~clock;
  check bool "the first pass has not ended" true (still_starting config);
  await clock (fun () -> not (still_starting config)))

(* A caller learns which installation failed, never the host facts of why:
   its text is the same whatever the failure. *)
let test_a_failure_is_named_but_not_explained () =
  let unready cause : Lane_addon_unready.t = {installation="work";instance_id="work-1";package_id="msx";
    declared_tools=["masc_msx_step"];tool_callers=Types.Any_caller;service=Types.Mcp_tools;
    reason=Lane_addon_unready.Failed {Lifecycle.cause;first=None}} in
  let exited = unready (Lifecycle.Worker_failed "worker exited with status 3")
  and unconfirmed = unready (Lifecycle.Cleanup_unconfirmed "socket directory is not private") in
  check string "a caller's text is the same whatever the failure"
    (Lane_addon_unready.message exited) (Lane_addon_unready.message unconfirmed);
  let refusal unready = Lane_addon_exports.Unready_installations (unready, []) in
  check string "a caller's refusal is the same whatever the failure"
    (Lane_addon_exports.export_refusal_message (refusal exited)) (Lane_addon_exports.export_refusal_message (refusal unconfirmed))

(* A browser document source reads the browser installation it names, and only
   when that browser's readers include every reader of the consumer's output,
   the rule lane_output follows, so an operator-only browser's page never lands
   in output a Keeper can read. *)
let test_a_document_source_reads_only_its_named_browser_that_covers_its_output () =
  let module T = Lane_addon_browser_service in
  let module O = Lane_addon_tool_request_owner in
  let choose ?(named="browser") ?(shared_storage=false) visibility candidate =
    T.choose_document_service ~shared_storage ~visibility ~installation_id:named candidate in
  let browser ?(installation=O.Configuration "browser") visibility = Some ("browser", installation, visibility) in
  check bool "a shared browser serves a shared consumer" true
    (choose Lane_addon_visibility.Shared (browser Lane_addon_visibility.Shared) = T.Document_service "browser");
  check bool "an operator-only browser does not serve a shared consumer" true
    (choose Lane_addon_visibility.Shared (browser Lane_addon_visibility.Operator_only) = T.Browser_narrower_than_consumer);
  check bool "a Keeper's browser does not serve a shared consumer" true
    (choose Lane_addon_visibility.Shared (browser (Lane_addon_visibility.Keeper_only "a")) = T.Browser_narrower_than_consumer);
  check bool "an operator-only browser serves an operator-only consumer" true
    (choose Lane_addon_visibility.Operator_only (browser Lane_addon_visibility.Operator_only) = T.Document_service "browser");
  check bool "a storage worker cannot take a Keeper browser as an input" true
    (choose ~shared_storage:true Lane_addon_visibility.Operator_only (browser (Lane_addon_visibility.Keeper_only "a")) = T.Browser_narrower_than_consumer);
  check bool "a storage worker can read an operator browser" true
    (choose ~shared_storage:true Lane_addon_visibility.Operator_only (browser Lane_addon_visibility.Operator_only) = T.Document_service "browser");
  check bool "another Keeper's browser does not serve a Keeper's consumer" true
    (choose (Lane_addon_visibility.Keeper_only "a") (browser (Lane_addon_visibility.Keeper_only "b")) = T.Browser_narrower_than_consumer);
  check bool "a browser of another declaration is not read for the named one" true
    (choose ~named:"browser-b" Lane_addon_visibility.Shared (browser Lane_addon_visibility.Shared) = T.Another_installation_serves);
  check bool "a manual attach is never the named declaration" true
    (choose Lane_addon_visibility.Shared (browser ~installation:(O.Manual "browser") Lane_addon_visibility.Shared) = T.Another_installation_serves);
  check bool "no browser is no browser" true (choose Lane_addon_visibility.Shared None = T.No_browser_service)

(* A document read goes to the service of
   its route's source, and a client of a live source two services serve is not
   read, since a client does not say which of them it came from. *)
let test_a_document_read_goes_to_the_service_of_its_source () =
  let module T = Lane_addon_browser_service in
  let module B = Browser_lane in
  let client n = match B.client_id_of_string (Printf.sprintf "0c000000-0000-4000-8000-%012d" n) with
    | Ok id -> id | Error detail -> fail detail in
  let info id space : B.client_info = {client_id=id;browser=B.Ego_lite;version="fixture";engine_version="fixture";
    transport=B.Ego_task_space;space=Some {id=space;name="fixture"}} in
  let ego=info (client 1) 51 and second=info (client 3) 52 in
  let service name backend listed = name,backend,Browser_addon_observation.Observed_clients listed in
  let read ?(unready=[]) services route = T.document_route_services ~services ~unready ~backend:(fun (_,backend,_) -> backend)
      ~clients:(fun (_,_,listed) -> listed) route |> Result.map (Option.map (fun (name,_,_) -> name)) in
  let ego_worker=service "ego" B.Backend.Ego [ego]
  and second_worker=service "second ego" B.Backend.Ego [second] in
  let all=[ego_worker;second_worker] in
  let route client=B.Live_route (Some client.B.client_id) in
  check bool "first Ego publisher is exact" true (read all (route ego)=Ok (Some "ego"));
  check bool "second Ego publisher is exact" true (read all (route second)=Ok (Some "second ego"));
  (* Of two browser installations, the source reads the one it names, and
     only for a client that installation publishes. *)
  let declared = function
    | "ego" -> Lane_addon_tool_request_owner.Configuration "browser-a"
    | _ -> Lane_addon_tool_request_owner.Configuration "browser-b" in
  let source ~named client = match read all (route client) with
    | Ok service -> T.choose_document_service ~shared_storage:false ~visibility:Lane_addon_visibility.Shared ~installation_id:named
        (Option.map (fun name -> name, declared name, Lane_addon_visibility.Shared) service)
    | Error detail -> fail detail in
  check bool "the named browser of two is read" true
    (source ~named:"browser-b" second = T.Document_service "second ego");
  check bool "the other browser's client is not read for the named one" true
    (source ~named:"browser-b" ego = T.Another_installation_serves);
  check bool "unknown client is never assigned to the only worker" true
    (read [service "empty ego" B.Backend.Ego []] (route ego)=Ok None);
  check bool "duplicate client is refused" true
    (Result.is_error (read [ego_worker;service "copy" B.Backend.Ego [ego]] (route ego)));
  let same_space={second with space=ego.space} in
  check bool "distinct client UUIDs cannot hide duplicate native Space" true
    (Result.is_error (read [ego_worker;service "copy" B.Backend.Ego [same_space]] (route same_space)));
  let hidden backend = "unreadable",backend,Browser_addon_observation.Unobserved_clients in
  check bool "unreadable live sibling cannot hide a native Space controller from an Ego read" true
    (Result.is_error (read [ego_worker;hidden B.Backend.Ego] (route ego)));
  check bool "an unready live sibling also blocks an Ego read" true
    (Result.is_error (read ~unready:[B.Backend.Ego,Browser_selection.Settling] [ego_worker] (route ego)));
  check bool "unreadable single live source is not empty-client success" true
    (Result.is_error (read [hidden B.Backend.Ego] (B.Live_route None)));
  check bool "a read without a client cannot choose between workers" true
    (Result.is_error (read all (B.Live_route None)));
  (* The two browsers number their Spaces apart, and one that is not read says
     nothing of the other's. *)
  let own={(info (client 4) 51) with browser=B.Masc_browser} in
  let own_worker=service "own" B.Backend.Masc [own] in
  check bool "the same number in another browser is another Space" true (read [ego_worker;own_worker] (route own)=Ok (Some "own"));
  check bool "an unreadable masc browser does not hide an ego controller" true
    (read ~unready:[B.Backend.Masc,Browser_selection.Settling] [ego_worker] (route ego)=Ok (Some "ego"));
  check bool "an unnamed read goes where an unnamed command goes" true
    (read [ego_worker;own_worker] (B.Live_route None)=Ok (Some "own")
     && read [ego_worker;hidden B.Backend.Masc] (B.Live_route None)=Ok (Some "ego")
     && Result.is_error (read ~unready:[B.Backend.Masc,Browser_selection.Settling] [ego_worker] (B.Live_route None)))

(* A failed DOS installation may still hold the controller in its state, so a
   release is not reported as done, and a shared call names the installation. *)
let test_a_failed_dos_installation_is_named_and_not_released () = with_fixture (fun env _ config dir _ ->
  let clock = Eio.Stdenv.clock env in
  let pass = Machine_controller_contract.(dos_tool_name Dos_pass) in
  let id = attach_exporting config dir "start-error" [pass] in
  await_phase clock config id "failed";
  let unready = match (Lane_addon_exports.tool_export_snapshot ~config
      ~access:Lane_addon_sources.Unauthenticated ~reserved:[]).unready with
    | [unready] -> unready
    | [] | _ :: _ :: _ -> fail "exactly the failed installation must be unready" in
  (match Machine_addon_host.call_shared ~principal:(Lane_addon_call_context.Host_actor "operator")
      ~config ~name:pass ~arguments:(`Assoc []) with
   | Error (Lane_addon_exports.Unavailable detail) ->
       check string "a shared call names the failed installation" (Lane_addon_unready.message unready) detail
   | Ok _ | Error (Lane_addon_exports.Outcome_unknown _ | Lane_addon_exports.Host_refusal _) ->
       fail "a shared call to a failed installation must be unavailable");
  let events = Machine_addon_host.dos_event_batch ~author:"operator" in
  let released = Fun.protect ~finally:(fun () -> Machine_addon_events.ready events) (fun () ->
    Machine_addon_host.release_shared_controller ~events ~config ~holder:"seat" ~by:"operator"
      ~reason:Machine_controller_contract.No_credential) in
  Machine_addon_events.drain ();
  (match released with
   | Error (Lane_addon_exports.Unavailable detail) ->
       check string "the release names the failed installation" (Lane_addon_unready.message unready) detail
   | Ok None | Ok (Some _) -> fail "a failed DOS installation must not report a released controller"
   | Error (Lane_addon_exports.Outcome_unknown _ | Lane_addon_exports.Host_refusal _) ->
       fail "a release refused before any call is unavailable");
  detach config id;
  await_unlisted clock config id;
  let events = Machine_addon_host.dos_event_batch ~author:"operator" in
  let released = Fun.protect ~finally:(fun () -> Machine_addon_events.ready events) (fun () ->
    Machine_addon_host.release_shared_controller ~events ~config ~holder:"seat" ~by:"operator"
      ~reason:Machine_controller_contract.No_credential) in
  Machine_addon_events.drain ();
  check bool "with no installation there is nothing to release" true
    (match released with Ok None -> true | Ok (Some _) | Error _ -> false))

(* A Detach that arrives while the start is still running must wait for the
   cleanup the start's failure leaves behind. The start's state turns Failed
   while its worker is still being torn down, and the Detach, woken at that
   moment, used to report that failure as its own and leave the declaration to
   be attached again. *)
let test_detach_waits_for_a_start_that_fails_under_it () =
  with_fixture (fun env sw config dir state ->
    let clock = Eio.Stdenv.clock env in
    let id = attach config dir "start-gated" in
    await clock (fun () -> Hashtbl.mem state.modes id);
    let outcome = Eio.Fiber.fork_promise ~sw (fun () ->
      dispatch config Lane_addon_operation.Detach ["instance_id", `String id]) in
    Eio.Promise.resolve (snd state.start_gate) ();
    await_phase clock config id "failed";
    Eio.Time.sleep clock 0.05;
    check bool "Detach is still waiting while the failed start winds down" true
      (Option.is_none (Eio.Promise.peek outcome));
    Eio.Promise.resolve (snd state.teardown_gate) ();
    (match Eio.Promise.await_exn outcome with
     | Ok _ -> ()
     | Error message -> failf "Detach reported a failure although the cleanup then succeeded: %s" message);
    (* The run fiber had already ended, so the released entry leaves the list. *)
    await clock (fun () ->
      List.for_all (fun value -> text "instance_id" value <> id)
        (inspect config |> member "instances" |> Yojson.Safe.Util.to_list)))

exception Cleanup_cut_short

(* A cleanup fiber can end without reaching its last lines: a step in its tail
   raises, or the switch it runs on is cancelled. Detach waits on the cleanup,
   and the exception is swallowed where the fiber is forked, so the cleanup
   must not stay marked as running. The test cuts the cleanup short at the one
   point a caller can reach, the end of the switch it runs on. *)
let test_a_cleanup_that_is_cut_short_can_run_again () =
  with_fixture (fun env sw config dir state ->
    let clock = Eio.Stdenv.clock env in
    let id = attach config dir "stop-cut-short" in
    await clock (fun () -> int "observation_seq" (instance config id) = 1);
    let cut = try
      Eio.Switch.run (fun owner ->
        Eio_context.set_switch owner;
        Eio.Fiber.fork ~sw:owner (fun () ->
          ignore (dispatch config Lane_addon_operation.Detach ["instance_id", `String id]));
        await clock (fun () -> Hashtbl.find_opt state.stops id = Some 1);
        Eio.Switch.fail owner Cleanup_cut_short);
      false
    with Cleanup_cut_short -> true in
    Eio_context.set_switch sw;
    check bool "the first cleanup was cut short" true cut;
    check Alcotest.int "it had started its stop" 1 (Hashtbl.find state.stops id);
    detach config id;
    await_phase clock config id "detached";
    check Alcotest.int "the second Detach ran the cleanup again" 2 (Hashtbl.find state.stops id))

let test_resolved_image_survives_detach_and_restart () =
  with_fixture (fun env _ config dir _ ->
    let clock = Eio.Stdenv.clock env in
    let expected = `Assoc ["runtime", `String "docker";
      "digest", `String ("sha256:" ^ String.make 64 'a')] in
    List.iter (fun mode ->
      let id = attach config dir mode in
      await clock (fun () -> member "resolved_image" (instance config id) <> `Null);
      if mode = "good" then
        await clock (fun () -> int "observation_seq" (instance config id) = 1);
      let captured = instance config id in
      check bool "resolved immutable image belongs to this generation" true
        (member "resolved_image" captured = expected);
      check string "requested reference is retained separately" "fixture/image"
        (text "image" (member "package" captured));
      if mode = "start-hang" then
        check Alcotest.int "resolution does not claim an observation or successful start" 0
          (int "observation_seq" captured);
      detach config id; await_phase clock config id "detached";
      check bool "detach preserves the resolution" true
        (member "resolved_image" (instance config id) = expected);
      Runtime.For_testing.reset ();
      check bool "retained record preserves the resolution after restart" true
        (member "resolved_image" (instance config id) = expected)) ["good"; "start-hang"])

let test_evidence_is_optional_retained_and_delivery_is_only_acceptance () =
  with_fixture (fun env _ config dir state ->
    let clock = Eio.Stdenv.clock env in
    let id = attach config dir "good" in
    await clock (fun () -> int "observation_seq" (instance config id) = 1);
    let selected = inspect config |> member "rows" |> Yojson.Safe.Util.to_list |> List.hd
      |> text "id" in
    let args = ["instance_id", `String id; "row_ids", `List [`String selected]] in
    let frozen = unwrap (dispatch config Lane_addon_operation.Evidence args) in
    check string "preservation receipt identifies its worker" id (text "instance_id" frozen);
    check bool "preservation receipt identifies its exact row selection" true
      (member "row_ids" frozen = `List [`String selected]);
    let evidence = member "evidence" frozen in
    let bytes = In_channel.with_open_bin (text "path" evidence) In_channel.input_all in
    check string "frozen bytes match evidence digest" (text "sha256" evidence) (Agent_core_sha256.hex bytes);
    let bundle = Yojson.Safe.from_string bytes in
    check string "package revision pinned in bundle" "fixture-1"
      (bundle |> member "binding" |> member "package" |> text "revision");
    check bool "raw source bytes retained" true
      (bundle |> member "observations" |> Yojson.Safe.Util.to_list <> []);
    (* Merely selecting or ignoring evidence creates no confirmation gate. *)
    ignore (unwrap (dispatch config Lane_addon_operation.Observe ["instance_id", `String id]));
    await clock (fun () -> int "observation_seq" (instance config id) = 2);
    let unavailable = unwrap (Runtime.dispatch ~caller:"operator" ~config ~operation:Lane_addon_operation.Evidence
      (`Assoc (("keeper_name", `String "keeper") :: args))) in
    check string "unavailable delivery stays explicit" "failed"
      (unavailable |> member "delivery" |> text "status");
    check string "failed delivery still identifies the requested Keeper" "keeper"
      (unavailable |> member "delivery" |> text "keeper_name");
    check bool "failed delivery retains evidence" true
      (Sys.file_exists (unavailable |> member "evidence" |> text "path"));
    let delivered = ref [] in
    Lane_addon_runtime.register_delivery_handler (fun ~config:_ ~caller ~keeper_caller:_ ~keeper_name ~prompt ->
      delivered := (caller, Keeper_id.Keeper_name.to_string keeper_name, prompt) :: !delivered;
      Ok (`Assoc ["request_id", `String "keeper-request"; "status", `String "deferred"]));
    let accepted = unwrap (Runtime.dispatch ~caller:"operator" ~config ~operation:Lane_addon_operation.Evidence
      (`Assoc (("keeper_name", `String "keeper") :: args))) in
    check Alcotest.int "one explicitly requested delivery" 1 (List.length !delivered);
    check string "accepted delivery identifies its actual destination" "keeper"
      (accepted |> member "delivery" |> text "keeper_name");
    check bool "published acceptance preserves the selected row coordinates" true
      (member "instance_id" accepted = member "instance_id" frozen
       && member "row_ids" accepted = member "row_ids" frozen);
    check string "acceptance keeps deferred receipt" "deferred"
      (accepted |> member "delivery" |> member "receipt" |> text "status");
    let sender, keeper, prompt = List.hd !delivered in
    check string "original authenticated sender preserved" "operator" sender;
    check string "explicitly selected Keeper preserved" "keeper" keeper;
    (match Tool_output.decode_from_agent_core prompt with
     | Tool_output.Decoded reference ->
         check string "message preserves the exact retention marker"
           (Tool_output.encode_for_agent_core (Tool_output.Stored reference)) prompt;
         check string "message names a traversable evidence manifest"
           Tool_output.artifact_manifest_mime reference.mime;
         check bool "result preserves the same normalized manifest reference" true
           (member "keeper_artifact" accepted = Tool_output.normalized_artifact_ref_to_json reference)
     | _ -> fail "Keeper evidence was not delivered as a readable artifact");
    detach config id; await_phase clock config id "detached";
    await clock (fun () ->
      inspect config |> member "rows" |> Yojson.Safe.Util.to_list = []);
    let historical_slice = unwrap (dispatch config Lane_addon_operation.Slice []) in
    check bool "detached rows leave active memory but remain queryable" true
      (historical_slice |> member "rows" |> Yojson.Safe.Util.to_list
       |> List.exists (fun row -> text "id" row = selected));
    let captured = instance config id in
    Runtime.For_testing.reset ();
    check string "confirmed detach survives process restart" "detached" (phase (instance config id));
    let retained = unwrap (dispatch config Lane_addon_operation.Evidence args) in
    check bool "historical evidence can still be opened" true
      (Sys.file_exists (retained |> member "evidence" |> text "path"));
    (* Replay a persisted running binding to model a host restart. No live
       worker exists; recovery must use its persisted exact ownership. *)
    let store = Store.create ~root:(Filename.concat (Workspace.masc_dir config) "lane-addons") in
    let fields = Yojson.Safe.Util.to_assoc captured in
    unwrap (Store.save_binding store ~instance_id:id
      (`Assoc (("phase", Types.phase_to_json Types.Attached)
        :: ("lifecycle", Masc.Lane_addon_lifecycle.state_to_json Masc.Lane_addon_lifecycle.Attached)
        :: List.remove_assoc "lifecycle" (List.remove_assoc "phase" fields))));
    detach config id; await_phase clock config id "detached";
    check Alcotest.int "one exact persisted-container recovery" 1 (List.length !(state.recovery)))

(* A record left by an earlier process says a container exists. The container
   is released only by the engine that holds it: asked through a context that
   reaches another, empty engine, the record stays failed and the container
   stays where it is. *)
let test_retained_record_is_released_only_by_its_recorded_engine () =
  with_fixture (fun env _sw config dir state ->
    let clock = Eio.Stdenv.clock env in
    let id = attach config dir "good" in
    await clock (fun () -> int "observation_seq" (instance config id) = 1);
    let captured = instance config id in
    let container = Agent_core_sha256.hex id in
    detach config id; await_phase clock config id "detached";
    (* The earlier release is taken back: the container is on its engine again. *)
    ignore (Fake.add (Fake.current state.world) ~id:container ~name:("masc-lane-" ^ container)
      ~labels:["masc.lane.instance", id] ());
    Runtime.For_testing.reset ();
    let store = Store.create ~root:(Filename.concat (Workspace.masc_dir config) "lane-addons") in
    let fields = Yojson.Safe.Util.to_assoc captured in
    unwrap (Store.save_binding store ~instance_id:id
      (`Assoc (("phase", Types.phase_to_json Types.Attached)
        :: ("lifecycle", Lifecycle.state_to_json Lifecycle.Attached)
        :: List.remove_assoc "lifecycle" (List.remove_assoc "phase" fields))));
    Fake.point_at state.world (Fake.docker "engine-b");
    detach_refused config id;
    await_phase clock config id "failed";
    check string "another engine's silence is a mismatch, not a release" "engine_mismatch"
      (instance config id |> member "lifecycle" |> member "failed" |> member "cause" |> text "kind");
    check bool "the container is still on its engine" true (Fake.holds state.home container);
    check Alcotest.int "no recovery was recorded" 0 (List.length !(state.recovery));
    Fake.point_at state.world state.home;
    detach config id;
    await_phase clock config id "detached";
    check bool "the recorded engine released the container" false (Fake.holds state.home container);
    let release = instance config id |> member "lifecycle" |> member "release" in
    check string "the release names the engine" "engine-a" (member "engine" release |> text "id");
    check string "the release names the container" container (text "container_id" release))

let test_request_refusals_preserve_runtime_failure_distinction () =
  with_fixture (fun _env _sw config dir _state ->
    let dispatch operation fields = Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
      ~access:Lane_addon_sources.Operator_configuration ~config ~operation (`Assoc fields) in
    let rejected label = function
      | Error (Lane_addon_operation.Request_rejected _) -> ()
      | Error (Lane_addon_operation.Policy_rejected detail) ->
          failf "%s became policy rejection: %s" label detail
      | Error (Runtime_failed detail) -> failf "%s became runtime failure: %s" label detail
      | Error (Authorization_unread detail) -> failf "%s was not judged: %s" label detail
      | Ok _ -> failf "%s was accepted" label in
    rejected "missing active instance" (dispatch Lane_addon_operation.Observe ["instance_id", `String "absent"]);
    rejected "missing retained instance" (dispatch Lane_addon_operation.Detach ["instance_id", `String "absent"]);
    rejected "missing evidence instance" (dispatch Lane_addon_operation.Evidence
      ["instance_id", `String "absent"; "row_ids", `List []]);
    rejected "missing action request" (dispatch Lane_addon_operation.Action_status
      ["instance_id", `String "absent"; "request_id", `String "absent"]);
    rejected "missing manifest" (dispatch Lane_addon_operation.Attach
      ["manifest_path", `String (Filename.concat dir "missing.toml");
       "run_id", `String "fixture-run"; "binding", `Assoc []]);
    rejected "missing action fields" (dispatch Lane_addon_operation.Act []);
    let action_fields = ["instance_id", `String "absent";
      "expected_incarnation", `String "absent"; "request_id", `String "request";
      "action", `Assoc []] in
    rejected "missing action target" (Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn ~caller:"fixture-caller"
      ~access:(Lane_addon_sources.Keeper "fixture-caller")
      ~config ~operation:Lane_addon_operation.Act (`Assoc action_fields));
    rejected "invalid slice timestamp" (dispatch Lane_addon_operation.Slice ["since", `String "bad"]);
    rejected "reversed slice range" (dispatch Lane_addon_operation.Slice ["since", `Int 2; "until", `Int 1]);
    let root = Filename.concat (Workspace.masc_dir config) "lane-addons" in
    Fs_compat.mkdir_p root;
    write (Filename.concat root "bindings") "a file cannot be a binding directory";
    let runtime_failed = function
      | Error (Lane_addon_operation.Runtime_failed _) -> ()
      | Error (Lane_addon_operation.Policy_rejected detail) ->
          failf "unreadable store became policy rejection: %s" detail
      | Error (Request_rejected detail) -> failf "unreadable store became input refusal: %s" detail
      | Error (Authorization_unread detail) -> failf "unreadable store was not judged: %s" detail
      | Ok _ -> fail "unreadable store was accepted" in
    runtime_failed (dispatch Lane_addon_operation.Detach ["instance_id", `String "absent"]);
    runtime_failed (dispatch Lane_addon_operation.Slice []))

let test_unreadable_retained_bindings_are_isolated () = with_fixture (fun env _ config dir _ ->
  let id = attach config dir "good" in
  let clock = Eio.Stdenv.clock env in
  await clock (fun () -> int "observation_seq" (instance config id) = 1);
  let current = instance config id |> Yojson.Safe.Util.to_assoc in
  let store = Store.create ~root:(Filename.concat (Workspace.masc_dir config) "lane-addons") in
  (* One record names no reader at all, one names a reader kind that does not exist. *)
  let unreadable_ids = List.mapi (fun index visibility ->
    let retained_id = "unreadable-" ^ string_of_int index in
    let fields = ("instance_id",`String retained_id) ::
      List.remove_assoc "instance_id" (List.remove_assoc "visibility"
        (List.remove_assoc "source_access" current)) in
    let fields = match visibility with
      | None -> fields
      | Some value -> ("visibility",value)::("source_access",
          Lane_addon_sources.access_to_json Lane_addon_sources.Unauthenticated)::fields in
    let fields = ("configuration",`Assoc ["id",`String ("invalid-producer-" ^ string_of_int index);
      "source_path",`String (Filename.concat dir "invalid.toml");"revision",`String "fixture"])
      :: List.remove_assoc "configuration" fields in
    unwrap (Store.save_binding store ~instance_id:retained_id (`Assoc fields));
    retained_id)
    [None; Some (`Assoc ["kind",`String "unknown"])] in
  let records = unwrap (Store.bindings store) in
  let record wanted = List.find (fun json -> text "instance_id" json = wanted) records in
  check Alcotest.int "unreadable retained records cannot hide a valid live installation" 1
    (inspect config |> member "instances" |> Yojson.Safe.Util.to_list |> List.length);
  List.iter (fun retained_id ->
    check bool "an unreadable record authorizes no read, even the operator's" true
      (Result.is_error (Lane_addon_retained_binding.authorize_retained_read ~keeper_caller:Keeper_access.Operator_keeper_turn
        ~bindings:records
        ~access:Lane_addon_sources.Operator_configuration (record retained_id)));
    check bool "an unreadable record cannot be requested directly" true
      (Result.is_error (Runtime.dispatch ~config ~operation:Lane_addon_operation.Inspect
        (`Assoc ["instance_id",`String retained_id])))) unreadable_ids;
  check bool "the live record keeps its own read authority" true
    (Result.is_ok (Lane_addon_retained_binding.authorize_retained_read ~keeper_caller:Keeper_access.Unresolved_turn ~bindings:records
      ~access:Lane_addon_sources.Unauthenticated (record id)));
  let refusal access instance_id =
    match Runtime.dispatch ~config ~access ~operation:Lane_addon_operation.Inspect
      (`Assoc ["instance_id", `String instance_id]) with
    | Error message -> message
    | Ok _ -> fail "an unreadable or absent instance is refused" in
  List.iter (fun retained_id ->
    List.iter (fun access ->
      check string "a caller that cannot operate gets the refusal of an absent instance"
        (refusal access "absent-instance") (refusal access retained_id))
      [Lane_addon_sources.Keeper "someone"; Lane_addon_sources.Unauthenticated];
    check bool "the operator is told why the record is unreadable" true
      (refusal Lane_addon_sources.Operator_configuration retained_id
       <> refusal Lane_addon_sources.Operator_configuration "absent-instance")) unreadable_ids;
  let slice_refusal access instance_id =
    match Runtime.dispatch ~config ~access ~operation:Lane_addon_operation.Slice
      (`Assoc ["instance_id", `String instance_id]) with
    | Error message -> message
    | Ok _ -> fail "an unreadable or absent instance has no slice" in
  List.iter (fun retained_id ->
    check string "another caller's slice does not tell an unreadable record from an absent one"
      (slice_refusal (Lane_addon_sources.Keeper "someone") "absent-instance")
      (slice_refusal (Lane_addon_sources.Keeper "someone") retained_id);
    check bool "the operator's slice says the record is unreadable" true
      (slice_refusal Lane_addon_sources.Operator_configuration retained_id
       <> slice_refusal Lane_addon_sources.Operator_configuration "absent-instance")) unreadable_ids;
  let slice access = unwrap (Runtime.dispatch ~config ~access ~operation:Lane_addon_operation.Slice (`Assoc [])) in
  let coverage_sources access =
    slice access |> member "coverage" |> Yojson.Safe.Util.to_list |> List.map (text "source_id") in
  List.iter (fun retained_id ->
    check bool "the operator's slice names each unreadable record" true
      (List.mem retained_id (coverage_sources Lane_addon_sources.Operator_configuration));
    List.iter (fun access ->
      check bool "another caller's slice does not name an unreadable record" false
        (List.mem retained_id (coverage_sources access))) 
      [Lane_addon_sources.Keeper "someone"; Lane_addon_sources.Unauthenticated]) unreadable_ids;
  List.iter (fun access ->
    check bool "a slice that skipped unreadable records is incomplete for every caller" false
      (member "complete" (slice access) = `Bool true))
    [Lane_addon_sources.Operator_configuration; Lane_addon_sources.Keeper "someone";
     Lane_addon_sources.Unauthenticated];
  check Alcotest.int "unreadable records stay in place for operator repair" 3
    (Store.bindings store |> unwrap |> List.length);
  detach config id; await_phase clock config id "detached")

(* A slice of every instance still holds what [good] saw. The line [refused]
   says that another instance could not be read, and why. *)
let check_evidence_beside_a_refusal config ~good ~refused access =
  let answer = unwrap (Runtime.dispatch ~config ~access ~operation:Lane_addon_operation.Slice (`Assoc [])) in
  let listed key = member key answer |> Yojson.Safe.Util.to_list in
  check (list string) "the other instance's evidence is in the answer" [good ^ "/fixture/observation"]
    (List.map (text "lane_id") (listed "rows"));
  check bool "one line names what could not be read, with the reason" true
    (List.exists (fun line -> text "source_id" line = refused && member "complete" line = `Bool false
      && member "detail" line <> `Null) (listed "coverage"));
  check bool "the answer says it is incomplete" true (member "complete" answer = `Bool false)

(* A manifest may name any positive limit, so an author who takes bytes for
   kilobytes attaches an Add-on that cannot say what was read of it. *)
let test_a_limit_too_small_to_answer_hides_no_other () = with_fixture (fun env _ config dir _ ->
  let clock = Eio.Stdenv.clock env in
  let good = attach config dir "good" in
  await clock (fun () -> int "observation_seq" (instance config good) = 1);
  let small = unwrap (dispatch config Lane_addon_operation.Attach
    ["manifest_path", `String (manifest ~max_reply_bytes:256 dir "small"); "run_id", `String "world";
     "binding", `Assoc ["sources", `List []]]) |> text "instance_id" in
  await_phase clock config small "failed";
  List.iter (fun access ->
    check_evidence_beside_a_refusal config ~good ~refused:("retained:" ^ small) access;
    check bool "a call that names it is refused" true
      (Result.is_error (Runtime.dispatch ~config ~access ~operation:Lane_addon_operation.Slice
        (`Assoc ["instance_id", `String small]))))
    [Lane_addon_sources.Operator_configuration; Lane_addon_sources.Keeper "someone"];
  detach config small; await_phase clock config small "detached";
  detach config good; await_phase clock config good "detached")

let test_a_record_without_its_limit_hides_no_other () = with_fixture (fun env _ config dir _ ->
  let clock = Eio.Stdenv.clock env in
  let good = attach config dir "good" in
  await clock (fun () -> int "observation_seq" (instance config good) = 1);
  let store = Store.create ~root:(Filename.concat (Workspace.masc_dir config) "lane-addons") in
  let damaged = "without-a-limit" in
  let current = instance config good |> Yojson.Safe.Util.to_assoc in
  let changed = ["instance_id", `String damaged; "incarnation", `String damaged;
    "package", `Assoc (List.assoc "package" current |> Yojson.Safe.Util.to_assoc |> List.remove_assoc "resources")] in
  unwrap (Store.save_binding store ~instance_id:damaged
    (`Assoc (changed @ List.filter (fun (key, _) -> not (List.mem_assoc key changed)) current)));
  check_evidence_beside_a_refusal config ~good ~refused:damaged Lane_addon_sources.Operator_configuration;
  check_evidence_beside_a_refusal config ~good ~refused:"unreadable-retained-bindings"
    (Lane_addon_sources.Keeper "someone");
  (* Inspect cannot show it as an instance, so it names the file as an issue. *)
  let directory = Lane_addon_declaration_files.configuration_directory config in
  Fs_compat.mkdir_p directory;
  ignore (unwrap (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory));
  check bool "the operator's Inspect names the file" true
    (inspect config |> member "configuration" |> member "issues" |> Yojson.Safe.Util.to_list
     |> List.exists (fun issue ->
       Filename.basename (text "source_path" issue) = Filename.basename (Store.binding_path damaged)));
  detach config good; await_phase clock config good "detached")

let test_direct_attach_validates_package_binding () =
  with_fixture (fun env _sw config dir state ->
    let path = manifest dir "binding-contract" in
    write path (Fs_compat.load_file path ^ {|
[interface]
binding_schema = '''{"type":"object","properties":{"sources":{"type":"array","items":{"type":"object","properties":{},"additionalProperties":false}},"limit":{"type":"integer","minimum":1}},"required":["sources","limit"],"additionalProperties":false}'''
|});
    let attach_binding binding = Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
      ~access:Lane_addon_sources.Operator_configuration ~config
      ~operation:Lane_addon_operation.Attach (`Assoc ["manifest_path",`String path;
        "run_id",`String "binding-run";"binding",`Assoc binding]) in
    List.iter (fun binding ->
      (match attach_binding binding with
       | Error (Lane_addon_operation.Request_rejected _) -> ()
       | Error (Lane_addon_operation.Policy_rejected detail) ->
           failf "invalid binding became policy rejection: %s" detail
       | Error (Runtime_failed detail) -> failf "invalid binding became runtime failure: %s" detail
       | Error (Authorization_unread detail) -> failf "invalid binding was not judged: %s" detail
       | Ok _ -> fail "direct attach bypassed the package binding schema");
      check Alcotest.int "invalid binding starts no worker" 0 (Hashtbl.length state.modes);
      check Alcotest.int "invalid binding creates no instance" 0
        (inspect config |> member "instances" |> Yojson.Safe.Util.to_list |> List.length))
      [["sources",`List []]; ["sources",`List [];"limit",`Int 0];
       ["sources",`List [];"limit",`String "2"]];
    let accepted = attach_binding ["sources",`List [];"limit",`Int 2]
      |> Result.map_error Lane_addon_operation.error_to_string |> unwrap in
    let id = text "instance_id" accepted in
    let clock = Eio.Stdenv.clock env in
    await clock (fun () -> Hashtbl.mem state.modes id);
    check bool "worker startup receives the exact validated installation binding" true
      (Hashtbl.find_opt state.bindings id=Some (`Assoc ["sources",`List [];"limit",`Int 2]));
    detach config id;
    await_phase clock config id "detached")

let test_direct_attach_looks_for_the_image_first () =
  with_fixture (fun env _sw config dir state ->
    let attach_missing () = Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
      ~access:Lane_addon_sources.Operator_configuration ~config ~operation:Lane_addon_operation.Attach
      (`Assoc ["manifest_path", `String (manifest dir "image-missing");
               "run_id", `String "world"; "binding", `Assoc ["sources", `List []]]) in
    (match attach_missing () with
     | Error (Lane_addon_operation.Runtime_failed _) -> ()
     | Error (Lane_addon_operation.Policy_rejected detail) ->
         failf "a missing image is not a policy rejection: %s" detail
     | Error (Request_rejected detail) -> failf "a missing image is not a rejected request: %s" detail
     | Error (Authorization_unread detail) -> failf "a missing image was not judged: %s" detail
     | Ok _ -> fail "direct attach created an instance although the image is missing");
    check Alcotest.int "a missing image starts no worker" 0 (Hashtbl.length state.modes);
    check Alcotest.int "a missing image leaves no instance behind" 0
      (inspect config |> member "instances" |> Yojson.Safe.Util.to_list |> List.length);
    (* The same refusal on every attempt: nothing accumulates between them. *)
    ignore (attach_missing ());
    check Alcotest.int "a repeated attempt still leaves no instance" 0
      (inspect config |> member "instances" |> Yojson.Safe.Util.to_list |> List.length);
    let clock = Eio.Stdenv.clock env in
    let id = attach config dir "good" in
    await clock (fun () -> int "observation_seq" (instance config id) = 1);
    detach config id;
    await_phase clock config id "detached")

let test_file_activity_preserves_explicit_observation () =
  with_fixture ~acquire:Lane_addon_sources.acquire (fun env _sw config dir _state ->
    let clock = Eio.Stdenv.clock env in
    let source_path = Filename.concat dir "source.json" in
    let snapshot cursor = `Assoc ["source_id",`String "file";"incarnation",`String "export";
      "cursor",`String cursor;"complete",`Bool true;"detail",`Null;"observations",`List []] in
    let replace cursor = write source_path (Yojson.Safe.to_string (snapshot cursor)) in
    replace "first";
    let file_id = unwrap (dispatch config Lane_addon_operation.Attach
      ["manifest_path",`String (manifest ~refresh_policy:"source_changes" dir "file-observer");"run_id",`String "files";
       "binding",`Assoc ["sources",`List [`Assoc ["source_id",`String "file";
         "kind",`String "snapshot_file";"path",`String source_path]]]]) |> text "instance_id" in
    let owned_id = attach config dir "owned-observer" in
    let stateful_id = unwrap (dispatch config Lane_addon_operation.Attach
      ["manifest_path",`String (manifest dir "stateful-file-observer");"run_id",`String "files";
       "binding",`Assoc ["sources",`List [`Assoc ["source_id",`String "file";
         "kind",`String "snapshot_file";"path",`String source_path]]]]) |> text "instance_id" in
    let sequence id = int "observation_seq" (instance config id) in
    await clock (fun () -> sequence file_id=1 && sequence owned_id=1 && sequence stateful_id=1);
    let refresh () = Lane_addon_instance.notify_activity ~config ~activity:Lane_addon_sources.Tool_completed in
    refresh ();
    await clock (fun () -> int "unchanged_source_refreshes" (instance config file_id)=1 && sequence stateful_id=2);
    check Alcotest.int "unchanged capture adds no retained output" 1 (sequence file_id);
    check Alcotest.int "unrelated tool completion does not sample an owned environment" 1 (sequence owned_id);
    check Alcotest.int "default file observer still receives equal captures" 2 (sequence stateful_id);
    refresh ();
    ignore (unwrap (dispatch config Lane_addon_operation.Observe ["instance_id",`String file_id]));
    await clock (fun () -> sequence file_id=2);
    replace "second";
    refresh ();
    await clock (fun () -> sequence file_id=3);
    write source_path "truncated source";
    refresh ();
    await clock (fun () -> sequence file_id=4);
    replace "second";
    refresh ();
    await clock (fun () -> sequence file_id=5);
    (* A recovered source must be observed even when its bytes equal those
       before the intervening unavailable capture. *)
    let retained = Store.create ~root:(Filename.concat (Workspace.masc_dir config) "lane-addons") in
    let records = Store.observations retained ~instance_id:file_id ~through:5 |> unwrap in
    check Alcotest.int "changed, failed and recovered captures are all retained" 5 (List.length records);
    let sources,_ = List.nth records 3 in
    check bool "capture failure reaches the worker as incomplete input" true
      (match sources with `List [`Assoc fields] -> List.assoc_opt "complete" fields=Some (`Bool false) | _ -> false);
    detach config file_id; detach config owned_id; detach config stateful_id;
    await_phase clock config file_id "detached";
    await_phase clock config owned_id "detached";
    await_phase clock config stateful_id "detached")

let test_capture_cannot_rewrite_detach_failure () =
  let entered, enter = Eio.Promise.create () in
  let released, release = Eio.Promise.create () in
  let returned, return = Eio.Promise.create () in
  let captures = ref 0 in
  let acquire ~access ~store ~package ~resolve_machine_output ~resolve_lane_output ~read_browser_document ~binding =
    incr captures;
    if !captures=2 then (Eio.Promise.resolve enter (); Eio.Promise.await released);
    let result = Lane_addon_sources.acquire ~access ~store ~package ~resolve_machine_output ~resolve_lane_output ~read_browser_document ~binding in
    if !captures=2 then Eio.Promise.resolve return ();
    result in
  with_fixture ~acquire (fun env _sw config dir state ->
    let clock = Eio.Stdenv.clock env in
    let source_path = Filename.concat dir "source.json" in
    write source_path {|{"source_id":"file","incarnation":"export","cursor":"1","complete":true,"detail":null,"observations":[]}|};
    let id = unwrap (dispatch config Lane_addon_operation.Attach
      ["manifest_path",`String (manifest ~refresh_policy:"source_changes" dir "stop-retry");
       "run_id",`String "files";"binding",`Assoc ["sources",`List [`Assoc
         ["source_id",`String "file";"kind",`String "snapshot_file";"path",`String source_path]]]])
      |> text "instance_id" in
    await clock (fun () -> int "observation_seq" (instance config id)=1);
    Lane_addon_instance.notify_activity ~config ~activity:Lane_addon_sources.Tool_completed;
    Eio.Promise.await entered;
    detach_refused config id;
    await_phase clock config id "failed";
    Eio.Promise.resolve release ();
    Eio.Promise.await returned;
    check string "capture does not overwrite cleanup failure with attached" "failed" (phase (instance config id));
    check Alcotest.int "retired worker receives no additional observation" 1 (Hashtbl.find state.calls id);
    detach config id;
    await_phase clock config id "detached")

(* An observer bound to the workspace machine. The fake backend's capture
   answers without reading the machine; only the wake path is under test. *)
let attach_machine_watcher config dir =
  unwrap (dispatch config Lane_addon_operation.Attach
    ["manifest_path",`String (manifest dir "machine-observer");"run_id",`String "machine";
     "binding",`Assoc ["sources",`List [`Assoc
       ["kind",`String "msx_capture";"source_id",`String "machine"]]]])
  |> text "instance_id"

(* Hold the next capture after a route wakes the watcher. A second route
   notification must now remain visible as pending or coalesced, with no timing
   guess about how long the worker needs to finish its capture. *)
let with_held_machine_observation f =
  let entered, enter = Eio.Promise.create () in
  let released, release = Eio.Promise.create () in
  let release_sent = ref false in
  let hold_next = ref false in
  let release_once () =
    if not !release_sent then (release_sent := true; Eio.Promise.resolve release ())
  in
  let observe_step _call =
    if !hold_next then begin
      hold_next := false;
      Eio.Promise.resolve enter (); Eio.Promise.await released
    end
  in
  with_fixture ~observe_step ~msx_worker:true (fun env sw config dir state ->
    Fun.protect ~finally:release_once (fun () ->
      f env sw config dir state ~entered ~hold_next:(fun () -> hold_next := true)
        ~release:release_once))

let check_no_extra_machine_wake config id =
  let current = instance config id in
  check bool "no second observation is pending" false
    (member "observation_pending" current |> Yojson.Safe.Util.to_bool);
  check Alcotest.int "no second wake was coalesced" 0
    (int "coalesced_wakes" current)

let await_machine_publication clock config =
  await clock (fun () ->
    match Lane_addon_exports.observation_for_export ~config
        ~access:Lane_addon_sources.Operator_configuration ~name:"masc_msx_screen" with
    | Ok (Some reading) -> not reading.refreshing
    | Ok None | Error _ -> false)

(* The load route boots an image, and an image needs a C-BIOS. These tests
   stock the attached worker's volume with one blank cartridge and a zero-filled
   BIOS in its bios/ inventory. A host that exports MSX_ROMS would hand the load
   its own C-BIOS instead, and a host without it would have none, so the variable
   is emptied for the run: the inventory is the only source. *)
let stage_fixture_cart config =
  let rec mkdir_p dir =
    if not (Sys.file_exists dir) then begin
      mkdir_p (Filename.dirname dir);
      Sys.mkdir dir 0o755
    end in
  let msx = Filename.concat (Workspace.masc_dir config) "msx" in
  let write dir name size =
    mkdir_p dir;
    Out_channel.with_open_bin (Filename.concat dir name) (fun channel ->
      output_string channel (String.make size '\000')) in
  write (Filename.concat msx "carts") "fixture.rom" 0x4000;
  let bios = Filename.concat msx "bios" in
  write bios "cbios_main_msx2.rom" 32768;
  write bios "cbios_logo_msx2.rom" 16384;
  write bios "cbios_sub.rom" 16384

let with_no_host_msx_roms f =
  let host_roms = Sys.getenv_opt "MSX_ROMS" in
  Unix.putenv "MSX_ROMS" "";
  Fun.protect ~finally:(fun () -> Unix.putenv "MSX_ROMS" (Option.value host_roms ~default:"")) f

let load_cart config cart =
  match
    Machine_addon_host.call_shared ~config
      ~principal:(Lane_addon_call_context.Host_actor "operator") ~name:"masc_msx_load"
      ~arguments:(`Assoc [ "roms_dir", `String ""; "cart", `String cart ])
  with
  | Ok result -> if result.is_error = Some true then `Refused else `Loaded
  | Error _ -> `Unanswered

let test_human_press_wakes_machine_watchers_once () =
  with_no_host_msx_roms @@ fun () ->
  with_held_machine_observation (fun env _sw config dir _state ~entered ~hold_next ~release ->
    let clock = Eio.Stdenv.clock env in
    let msx = function Ok value -> value | Error error -> fail (Msx_lane.error_to_string error) in
    Fun.protect ~finally:(fun () ->
      Msx_lane.install_activity_observer None;
      ignore (Msx_lane.eject ())) (fun () ->
      Msx_lane.install_activity_observer (Some (fun () -> Machine_configuration.Enabled));
      stage_fixture_cart config;
      check bool "attached worker loads the fixture machine" true
        (load_cart config "fixture.rom" = `Loaded);
      await_machine_publication clock config;
      let id = attach_machine_watcher config dir in
      let sequence () = int "observation_seq" (instance config id) in
      await clock (fun () -> sequence () = 1);
      let press body =
        fst (Server_routes_http_routes_msx.press_response ~config ~who:"operator" ~body) in
      let before = msx (Msx_lane.capture_with_identity ()) in
      check bool "a key the machine lacks is refused" true
        (press {|{"keys":["not-a-key"]}|} = `Bad_request);
      check bool "refused key leaves frame, identity and input ledger unchanged" true
        (msx (Msx_lane.capture_with_identity ()) = before);
      (* A completed worker refusal refreshes the producer, then its watcher.
         Settle that publication before measuring the accepted human action. *)
      await clock (fun () -> sequence () > 1 && phase (instance config id) = "attached");
      await_machine_publication clock config;
      let baseline = sequence () in
      hold_next ();
      check bool "a human press is accepted" true (press {|{"keys":["space"]}|} = `OK);
      Eio.Promise.await entered;
      check_no_extra_machine_wake config id;
      release ();
      await clock (fun () -> sequence () = baseline + 1 && phase (instance config id) = "attached");
      await_machine_publication clock config;
      check_no_extra_machine_wake config id;
      check Alcotest.int "one accepted press is one watcher publication" (baseline + 1) (sequence ());
      detach config id;
      await_phase clock config id "detached"))

let test_human_load_wakes_machine_watchers_once () =
  with_no_host_msx_roms @@ fun () ->
  with_held_machine_observation (fun env _sw config dir _state ~entered ~hold_next ~release ->
    let clock = Eio.Stdenv.clock env in
    ignore (Msx_lane.eject ());
    Fun.protect ~finally:(fun () ->
      Msx_lane.install_activity_observer None;
      ignore (Msx_lane.eject ())) (fun () ->
      Msx_lane.install_activity_observer (Some (fun () -> Machine_configuration.Enabled));
      await_machine_publication clock config;
      let id = attach_machine_watcher config dir in
      let sequence () = int "observation_seq" (instance config id) in
      await clock (fun () -> sequence () = 1);
      check bool "a missing cartridge is refused" true
        (load_cart config "missing.rom" = `Refused);
      check bool "missing cartridge leaves the machine unloaded" true
        (Msx_lane.live ~since:None = Msx_lane.Nothing_loaded);
      check Alcotest.int "missing cartridge creates no input ledger" 0
        (List.length (Msx_lane.ledger ()));
      await clock (fun () -> sequence () > 1 && phase (instance config id) = "attached");
      await_machine_publication clock config;
      let baseline = sequence () in
      hold_next ();
      stage_fixture_cart config;
      check bool "a human load is accepted" true
        (load_cart config "fixture.rom" = `Loaded);
      Eio.Promise.await entered;
      check_no_extra_machine_wake config id;
      release ();
      await clock (fun () -> sequence () = baseline + 1 && phase (instance config id) = "attached");
      await_machine_publication clock config;
      check_no_extra_machine_wake config id;
      check Alcotest.int "one accepted load is one watcher publication" (baseline + 1)
        (sequence ());
      detach config id;
      await_phase clock config id "detached"))

let test_activity_from_another_domain_reaches_the_owner () =
  with_fixture (fun env _sw config dir _state ->
    let clock = Eio.Stdenv.clock env in
    let id = attach_machine_watcher config dir in
    let sequence () = int "observation_seq" (instance config id) in
    await clock (fun () -> sequence () = 1);
    let caller_owned_root =
      Eio.Domain_manager.run (Eio.Stdenv.domain_mgr env) (fun () ->
        let owned = Eio_context.root_switch_on_current_domain () in
        Lane_addon_instance.notify_activity ~config ~activity:(Lane_addon_sources.Machine_changed Masc.Machine_lane.Msx);
        owned) in
    check bool "the notification came from off the owner domain" false caller_owned_root;
    await clock (fun () -> sequence () = 2);
    detach config id;
    await_phase clock config id "detached")

(* What makes an instance attached in run "world" private to [keeper]: its
   binding reads a declaration whose webhook carries that Keeper's identity.
   The declaration is off, so it needs no signing key and runs no worker. *)
let private_source config dir keeper =
  let directory = Filename.concat dir ".masc/config/lane-addons" in
  Fs_compat.mkdir_p directory;
  let package = Filename.concat dir "inbox.toml" in
  write package {|id="inbox"
revision="1"
title="Inbox"
image="fixture:1"
command=["fixture"]
contributions=["observe"]
[resources]
cpus=0.5
memory_bytes=67108864
pids=16
max_reply_bytes=4096
[world.outputs.received]
all_lanes=true
|};
  write (Filename.concat directory "inbox.toml") (Printf.sprintf {|id="inbox"
enabled=false
run_id="world"
manifest_path=%S
[binding]
sources=[]
[[webhooks]]
id="receive"
direction="inbound"
protocol="masc_v1"
identity={kind="keeper",keeper=%S}
output_id="received"
secret_name="signing"
|} package keeper);
  ignore (unwrap (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory));
  `Assoc ["sources",`List [`Assoc ["source_id",`String "inbox";"kind",`String "lane_output";
    "installation_id",`String "inbox";"selection",`String "latest_completed"]]]

let test_mcp_attribution_does_not_authorize_private_lane () =
  with_fixture (fun env sw config dir _state ->
    ignore (Workspace.init config ~agent_name:(Some "fixture-operator"));
    let owner = "lane-private-owner" in
    let meta = unwrap (Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name",`String owner;"trace_id",`String "trace-lane-owner"])) in
    let meta_path = Keeper_types_profile.keeper_meta_path config owner in
    Fs_compat.mkdir_p (Filename.dirname meta_path);
    Fs_compat.save_file meta_path (Yojson.Safe.to_string (Keeper_meta_json.meta_to_json meta));
    let id = unwrap (Runtime.dispatch ~caller:owner ~config ~operation:Lane_addon_operation.Attach
      (`Assoc ["manifest_path",`String (manifest dir "good");"run_id",`String "world";
        "binding",private_source config dir owner])) |> text "instance_id" in
    let clock = Eio.Stdenv.clock env in
    await clock (fun () -> int "observation_seq" (instance config id) = 1);
    let owner_view = unwrap (Runtime.dispatch ~caller:owner ~config
      ~operation:Lane_addon_operation.Inspect (`Assoc ["instance_id",`String id])) in
    let row_id = member "rows" owner_view |> Yojson.Safe.Util.to_list
      |> List.hd |> text "id" in
    let state = Mcp_server_eio.For_testing.create_state ~base_path:config.base_path () in
    let session_id = "untrusted-lane-" ^ Agent_core_sha256.hex dir in
    Fun.protect ~finally:(fun () -> Client_registry_eio.unregister_mcp_session session_id)
      (fun () ->
        (* A Worker no Keeper owns: it may name the owner, not act as it. *)
        let mcp ?(bearer = Masc_test_deps.gate_principal "unbound-lane-caller") name fields =
          Mcp_server_eio.execute_tool_eio
          ~sw ~clock
          ~mcp_session_id:session_id ~bearer
          state ~name ~arguments:(`Assoc fields) in
        let failed = mcp "masc_lane_observe" ["_agent_name",`String owner] in
        check bool "first attribution-only call fails" false (Tool_result.is_success failed);
        check bool "failed first call cached attribution" true
          (match Client_registry_eio.get_resolved_name session_id with
           | Some (name, false) -> String.equal name owner
           | Some _ | None -> false);
        List.iter (fun (name, fields) ->
          let result = mcp name fields in
          check bool (name ^ " cannot promote cached attribution to authority") false
            (Tool_result.is_success result))
          ["masc_lane_inspect", ["instance_id",`String id];
           "masc_lane_evidence", ["instance_id",`String id;
             "row_ids",`List [`String row_id]];
           "masc_lane_observe", ["instance_id",`String id];
           "masc_lane_detach", ["instance_id",`String id]];
        let owned = mcp ~bearer:(Masc_test_deps.gate_principal owner)
          "masc_lane_inspect" ["instance_id",`String id] in
        check bool ("verified owner reads private lane: " ^ Tool_result.message owned) true
          (Tool_result.is_success owned);
        let denied = mcp ~bearer:(Masc_test_deps.gate_principal "foreign-lane-reader")
          "masc_lane_inspect" ["instance_id",`String id] in
        check bool "foreign bearer cannot borrow cached owner" false (Tool_result.is_success denied);
        detach config id;
        await_phase clock config id "detached"))

let test_private_reads_survive_retirement () = with_fixture (fun env _sw config dir _state ->
  let owner = "private-owner" and foreign = "private-reader" in
  let call caller operation fields = Runtime.dispatch ~caller ~config ~operation (`Assoc fields) in
  let id = unwrap (call owner Lane_addon_operation.Attach ["manifest_path",`String (manifest dir "good");
    "run_id",`String "world";"binding",private_source config dir owner])
    |> text "instance_id" in
  let clock = Eio.Stdenv.clock env in
  await clock (fun () -> int "observation_seq" (instance config id) = 1);
  let view = unwrap (call owner Lane_addon_operation.Inspect ["instance_id",`String id]) in
  let row_id = member "rows" view |> Yojson.Safe.Util.to_list |> List.hd |> text "id" in
  let lane_id = member "rows" view |> Yojson.Safe.Util.to_list |> List.hd |> text "lane_id" in
  let package_lane = String.sub lane_id (String.length id + 1) (String.length lane_id - String.length id - 1) in
  let slice_of caller lane = call caller Lane_addon_operation.Slice ["lane_id",`String lane] in
  check (Alcotest.list string) "a lane named as its row carries it answers that row" [row_id]
    (unwrap (slice_of owner lane_id) |> member "rows" |> Yojson.Safe.Util.to_list |> List.map (text "id"));
  check bool "the package's own lane name is refused" true (Result.is_error (slice_of owner package_lane));
  check bool "an instance id alone is no lane" true (Result.is_error (slice_of owner id));
  check bool "a package lane with a slash is told the form of a lane_id" true
    (match slice_of owner "outputs/producer/count" with
     | Error message -> String.ends_with ~suffix:"as a row carries it" message
     | Ok _ -> false);
  let slice_instance caller instance = call caller Lane_addon_operation.Slice ["instance_id",`String instance] in
  check (Alcotest.list string) "an instance answers its rows" [row_id]
    (unwrap (slice_instance owner id) |> member "rows" |> Yojson.Safe.Util.to_list |> List.map (text "id"));
  check bool "another Keeper's instance is refused in the words of an absent one" true
    (match slice_instance foreign id, slice_instance owner "absent-instance" with
     | Error hidden, Error absent -> hidden = absent
     | (Ok _ | Error _), (Ok _ | Error _) -> false);
  let unverified = Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Unresolved_turn
    ~caller:owner ~config ~operation:Lane_addon_operation.Inspect (`Assoc [])
    |> Result.map_error Lane_addon_operation.error_to_string |> unwrap in
  check Alcotest.int "bare caller attribution never grants private access" 0
    (member "instances" unverified |> Yojson.Safe.Util.to_list |> List.length);
  let tool access name fields =
    let ctx : Tool_misc.context = {config;agent_name=owner;help_schemas=[]} in
    match Tool_misc.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn ~lane_access:access ctx ~name ~args:(`Assoc fields) with
    | Some result -> result | None -> fail "Lane tool was not dispatched" in
  let unverified_tool = tool Lane_addon_sources.Unauthenticated "masc_lane_inspect" [] in
  check Alcotest.int "MCP claimed Keeper name does not reveal private instances" 0
    (Tool_result.data unverified_tool |> member "instances" |> Yojson.Safe.Util.to_list |> List.length);
  check bool "unverified tool cannot export private evidence" false
    (Tool_result.is_success (tool Lane_addon_sources.Unauthenticated "masc_lane_evidence"
      ["instance_id",`String id;"row_ids",`List [`String row_id]]));
  check Alcotest.int "verified tool authority still sees its private instance" 1
    (tool (Lane_addon_sources.Keeper owner) "masc_lane_inspect" [] |> Tool_result.data
      |> member "instances" |> Yojson.Safe.Util.to_list |> List.length);
  let denied operation fields = match call foreign operation fields with
    | Error detail -> check string "uniform exact-instance denial" "Lane instance is unavailable to this caller" detail
    | Ok _ -> fail "foreign Keeper accessed private instance" in
  List.iter (fun operation -> denied operation ["instance_id",`String id])
    [Lane_addon_operation.Inspect;Lane_addon_operation.Observe;Lane_addon_operation.Detach;Lane_addon_operation.Act;Lane_addon_operation.Action_status];
  denied Lane_addon_operation.Evidence ["instance_id",`String id;"row_ids",`List [`String row_id]];
  let public = unwrap (call foreign Lane_addon_operation.Inspect []) in
  check Alcotest.int "unfiltered inspection exposes no private instances" 0
    (member "instances" public |> Yojson.Safe.Util.to_list |> List.length);
  check Alcotest.int "unfiltered inspection exposes no private rows" 0
    (member "rows" public |> Yojson.Safe.Util.to_list |> List.length);
  check Alcotest.int "foreign range query excludes private observations" 0
    (unwrap (call foreign Lane_addon_operation.Slice []) |> member "rows" |> Yojson.Safe.Util.to_list |> List.length);
  check bool "claimed owner with unauthenticated HTTP access is refused" true
    (Result.is_error (Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Unresolved_turn
      ~caller:owner ~access:Lane_addon_sources.Unauthenticated
      ~config ~operation:Lane_addon_operation.Inspect (`Assoc ["instance_id",`String id])));
  ignore (unwrap (call owner Lane_addon_operation.Evidence ["instance_id",`String id;"row_ids",`List [`String row_id]]));
  ignore (unwrap (call owner Lane_addon_operation.Detach ["instance_id",`String id]));
  await_phase clock config id "detached";
  Runtime.For_testing.reset ();
  check Alcotest.int "owner can read durable rows after host manager restart" 1
    (unwrap (call owner Lane_addon_operation.Slice []) |> member "rows" |> Yojson.Safe.Util.to_list |> List.length);
  denied Lane_addon_operation.Inspect ["instance_id",`String id];
  denied Lane_addon_operation.Action_status ["instance_id",`String id];
  denied Lane_addon_operation.Action_status ["instance_id",`String id; "request_id",`String "unrecorded"];
  check bool "the owner still needs a request id" true
    (Result.is_error (call owner Lane_addon_operation.Action_status ["instance_id",`String id]));
  denied Lane_addon_operation.Evidence ["instance_id",`String id;"row_ids",`List [`String row_id]];
  check Alcotest.int "historical inspection excludes private bindings" 0
    (unwrap (call foreign Lane_addon_operation.Inspect []) |> member "instances" |> Yojson.Safe.Util.to_list |> List.length))

(* The Keeper's own handler, so what it shows and whose text that is come out
   of one read. *)
let test_a_lane_read_names_the_installation_it_shows () =
  with_fixture (fun env _sw config dir _state ->
    let keeper = "lane-reader" and clock = Eio.Stdenv.clock env in
    let meta = unwrap (Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name",`String keeper;"trace_id",`String ("trace-" ^ keeper)])) in
    let id = attach config dir "good" in
    await clock (fun () -> int "observation_seq" (instance config id) = 1);
    let read name fields =
      let result : Keeper_tool_execution.t =
        Keeper_tool_in_process_runtime.handle_masc_misc_with_outcome ~config ~meta
          ~source_context:None ~continuation_channel:None
          ~release_post:(fun _ ~draft:_ -> Ok ()) ~name ~args:(`Assoc fields) () in
      match result.read_writers with
      | None -> fail (name ^ " named no writer")
      | Some writers -> List.map (fun writer ->
          Yojson.Safe.to_string (Outside_text_writer.identity_to_json writer)) writers in
    let unknown = {|{"kind":"unknown"}|} in
    let shown ?(of_ = id) tool = Yojson.Safe.to_string (`Assoc ["kind",`String "addon_output";
      "installation",`String of_;"output",`String tool]) in
    let names_it stage = List.iter (fun tool ->
      check (Alcotest.list string) (stage ^ ": " ^ tool) [unknown;shown tool]
        (read tool ["instance_id",`String id])) ["masc_lane_inspect";"masc_lane_slice"] in
    names_it "a running installation";
    check (Alcotest.list string) "a listing holds no Add-on text" [unknown]
      (read "masc_lane_inspect" []);
    let rows_only = attach config dir "rows-only" in
    await clock (fun () -> int "observation_seq" (instance config rows_only) = 1);
    let before_the_row instance =
      read "masc_lane_slice" ["instance_id",`String instance;"until",`Float 0.5] in
    check (Alcotest.list string) "a range without its rows shows nothing of an installation"
      [unknown] (before_the_row rows_only);
    check (Alcotest.list string) "the coverage it reported is its text"
      [unknown;shown "masc_lane_slice"] (before_the_row id);
    let failed = attach config dir "error" in
    await_phase clock config failed "failed";
    check (Alcotest.list string) "a range without rows tells why a worker failed"
      [unknown;shown ~of_:failed "masc_lane_slice"] (before_the_row failed);
    check (Alcotest.list string) "a listing tells it too"
      [unknown;shown ~of_:failed "masc_lane_inspect"] (read "masc_lane_inspect" []);
    List.iter (fun instance ->
      detach config instance;
      await_phase clock config instance "detached") [rows_only;failed;id];
    Runtime.For_testing.reset ();
    names_it "its records after a restart")

let test_mcp_attributed_name_is_not_private_lane_authority () =
  with_fixture (fun env sw config dir _state ->
    let owner = "mcp-private-owner" and foreign = "mcp-foreign-owner" in
    ignore (Workspace.init config ~agent_name:(Some owner));
    let register name =
      let meta = match Masc_test_deps.meta_of_json_fixture (`Assoc ["name", `String name]) with
        | Ok meta -> meta | Error reason -> fail reason in
      let path = Keeper_types_profile.keeper_meta_path config name in
      Fs_compat.mkdir_p (Filename.dirname path);
      Fs_compat.save_file path (Yojson.Safe.to_string (Keeper_meta_json.meta_to_json meta)) in
    register owner; register foreign;
    let anonymous_session = "lane-anonymous-" ^ Agent_core_sha256.hex dir in
    let owner_session = "lane-owner-" ^ Agent_core_sha256.hex dir in
    let foreign_session = "lane-foreign-" ^ Agent_core_sha256.hex dir in
    let operator_session = "lane-operator-" ^ Agent_core_sha256.hex dir in
    Fun.protect ~finally:(fun () ->
      List.iter Client_registry_eio.unregister_mcp_session
        [anonymous_session; owner_session; foreign_session; operator_session]) (fun () ->
      let id = unwrap (Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn ~caller:owner
        ~access:(Lane_addon_sources.Keeper owner) ~config ~operation:Lane_addon_operation.Attach
        (`Assoc ["manifest_path", `String (manifest dir "good");
          "run_id", `String "world"; "binding", private_source config dir owner])
        |> Result.map_error Lane_addon_operation.error_to_string)
        |> text "instance_id" in
      let clock = Eio.Stdenv.clock env in
      await clock (fun () -> int "observation_seq" (instance config id) = 1);
      let state = Mcp_server_eio.For_testing.create_state ~base_path:dir () in
      (* A Worker no Keeper owns: it may name the owner, not act as it. *)
      let execute ?(bearer = Masc_test_deps.gate_principal "unbound-lane-caller")
          ~session ~name arguments =
        Mcp_server_eio_execute.execute_tool_eio ~sw ~clock
          ~mcp_session_id:session ~bearer
          state ~name ~arguments in
      let inspect ?bearer session arguments =
        execute ?bearer ~session ~name:"masc_lane_inspect" arguments in
      let empty = `Assoc [] in
      let first = inspect anonymous_session
        (`Assoc ["_agent_name", `String owner]) in
      (* The MCP pre-hook removes transport markers before schema validation;
         attribution still must not authorize private Lane data. *)
      check bool "first attributed call can inspect shared Lane state" true
        (Tool_result.is_success first);
      check Alcotest.int "first attributed call exposes no private instance" 0
        (member "instances" (Tool_result.data first) |> Yojson.Safe.Util.to_list |> List.length);
      check bool "first call cached only an attributed name" true
        (match Client_registry_eio.get_resolved_name anonymous_session with
         | Some (name, false) -> String.equal name owner
         | Some _ | None -> false);
      let anonymous = inspect anonymous_session empty in
      check bool "cached-name follow-up can inspect shared Lane state" true
        (Tool_result.is_success anonymous);
      check Alcotest.int "cached attribution exposes no private instance" 0
        (member "instances" (Tool_result.data anonymous) |> Yojson.Safe.Util.to_list |> List.length);
      check bool "cached attribution cannot read the private instance" false
        (Tool_result.is_success (inspect anonymous_session (`Assoc ["instance_id", `String id])));
      let owned = inspect ~bearer:(Masc_test_deps.gate_principal owner) owner_session empty in
      check bool "valid Keeper credential reads its private instance" true
        (Tool_result.is_success owned);
      check bool "a listing leaves the package and the rows to the instance's own read" true
        (match member "instances" (Tool_result.data owned) |> Yojson.Safe.Util.to_list with
         | [listed] -> text "instance_id" listed = id && int "rows_count" listed = 1
             && member "package" listed = `Null && member "rows" (Tool_result.data owned) = `Null
         | [] | _ :: _ :: _ -> false);
      let owned_rows = inspect ~bearer:(Masc_test_deps.gate_principal owner) owner_session
          (`Assoc ["instance_id", `String id])
        |> Tool_result.data |> member "rows" |> Yojson.Safe.Util.to_list in
      check Alcotest.int "valid owner sees its private instance" 1
        (member "instances" (Tool_result.data owned) |> Yojson.Safe.Util.to_list |> List.length);
      check Alcotest.int "valid owner sees its private row" 1 (List.length owned_rows);
      let row_id = text "id" (List.hd owned_rows) in
      let anonymous_evidence = execute ~session:anonymous_session
        ~name:"masc_lane_evidence"
        (`Assoc ["instance_id", `String id; "row_ids", `List [`String row_id]]) in
      check bool "cached attribution cannot preserve private evidence" false
        (Tool_result.is_success anonymous_evidence);
      let foreign_view =
        inspect ~bearer:(Masc_test_deps.gate_principal foreign) foreign_session empty in
      check bool "foreign valid Keeper can inspect shared Lane state" true
        (Tool_result.is_success foreign_view);
      check Alcotest.int "foreign valid Keeper cannot see another Keeper's instance" 0
        (member "instances" (Tool_result.data foreign_view)
         |> Yojson.Safe.Util.to_list |> List.length);
      let operator_view =
        inspect ~bearer:(Masc_test_deps.gate_principal ~role:Masc_domain.Admin "lane-operator")
          operator_session empty in
      check bool "valid operator credential retains configuration authority" true
        (Tool_result.is_success operator_view);
      check Alcotest.int "operator sees private instance" 1
        (member "instances" (Tool_result.data operator_view)
         |> Yojson.Safe.Util.to_list |> List.length);
      detach config id;
      await_phase clock config id "detached"))
;;

let test_private_broadcast_retry_uses_saved_visibility () = with_fixture (fun env _ config dir _ ->
  let owner = "private-broadcast-owner" in
  ignore (Workspace.init config ~agent_name:(Some owner));
  let id = Runtime.dispatch ~caller:owner ~config ~operation:Lane_addon_operation.Attach
    (`Assoc ["manifest_path",`String (manifest dir "good");"run_id",`String "world";
      "binding",private_source config dir owner]) |> unwrap |> text "instance_id" in
  let clock = Eio.Stdenv.clock env in
  await clock (fun () -> int "observation_seq" (instance config id) = 1);
  let selected = Runtime.dispatch ~caller:owner ~config ~operation:Lane_addon_operation.Inspect
    (`Assoc ["instance_id",`String id]) |> unwrap |> member "rows"
    |> Yojson.Safe.Util.to_list |> List.hd |> text "id" in
  let args = `Assoc ["instance_id",`String id;"row_ids",`List [`String selected];
    "broadcast",`Bool true;"request_id",`String "private-send"] in
  let send caller access = Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn ~caller ~access ~config
    ~operation:Lane_addon_operation.Evidence args in
  let original = send owner (Lane_addon_sources.Keeper owner)
    |> Result.map_error Lane_addon_operation.error_to_string |> unwrap in
  check string "explicit private Broadcast commits" "committed"
    (member "delivery" original |> text "status");
  let alias_context : Tool_misc.context =
    {config;agent_name="bound-session-alias";help_schemas=[]} in
  let alias_args = `Assoc ["instance_id",`String id;"row_ids",`List [`String selected];
    "broadcast",`Bool true;"request_id",`String "verified-alias-send"] in
  let alias_result = match Tool_misc.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
    ~lane_access:(Lane_addon_sources.Keeper owner) alias_context
    ~name:"masc_lane_evidence" ~args:alias_args with
    | Some result -> result | None -> fail "Lane evidence facade was not dispatched" in
  check bool "verified Keeper alias can send as its canonical Lane owner" true
    (Tool_result.is_success alias_result);
  check string "alias Broadcast commits under the verified Keeper" "committed"
    (Tool_result.data alias_result |> member "delivery" |> text "status");
  let reference, presentation =
    Tool_bridge.artifact_manifest_reference alias_result |> unwrap in
  check bool "complete result is explicitly available inline" true
    (presentation = Tool_output.Inline_with_reference);
  let manifest = match Tool_blob_store.fetch
    (Tool_blob_store.create ~base_path:config.base_path) ~sha256:reference.sha256 with
    | Ok (Some bytes) ->
        check Alcotest.int "complete manifest length is exact" reference.bytes (String.length bytes);
        Yojson.Safe.from_string bytes
    | Ok None -> fail "complete result manifest is absent"
    | Error error -> fail (Tool_blob_store.fetch_error_to_string error) in
  check bool "durable outer manifest preserves the exact publication and delivery" true
    (Yojson.Safe.equal (Tool_result.data alias_result) (member "structured_content" manifest));
  let wire = match Tool_bridge.to_agent_core_typed_result
    ~base_path:config.base_path alias_result with
    | Ok output -> Yojson.Safe.from_string output.content
    | Error error -> fail error.message in
  check bool "Keeper model receives the original publication and committed receipt" true
    (Yojson.Safe.equal (Tool_result.data alias_result) (member "structured_content" wire));
  let blobs = Tool_blob_store.create ~base_path:config.base_path in
  let read_artifact (artifact : Tool_output.artifact_ref) =
    match Tool_blob_store.fetch blobs ~sha256:artifact.sha256 with
    | Ok (Some bytes) -> bytes
    | Ok None -> fail "recorded artifact is absent"
    | Error error -> fail (Tool_blob_store.fetch_error_to_string error) in
  let inner_reference = match Tool_output.normalized_artifact_ref_of_json
    (member "keeper_artifact" (Tool_result.data alias_result)) with
    | Tool_output.Decoded_normalized_artifact_ref artifact -> artifact
    | Tool_output.Not_normalized_artifact_ref
    | Tool_output.Invalid_normalized_artifact_ref _ -> fail "published evidence root is invalid" in
  check bool "inner publication differs from the complete result root" true
    (inner_reference.sha256 <> reference.sha256);
  let inner_bytes = read_artifact inner_reference in
  let outer_bytes = read_artifact reference in
  let outer_hex = Agent_core_sha256.to_hex reference.sha256 in
  let outer_path = Filename.concat
    (Filename.concat (Tool_blob_store.root_dir blobs) (String.sub outer_hex 0 2))
    outer_hex in
  let saved_path = Filename.temp_file ~temp_dir:(Filename.dirname outer_path)
    "lane-result-manifest-" ".saved" in
  let moved = ref false in
  Fun.protect ~finally:(fun () ->
    if !moved then
      Fun.protect ~finally:(fun () -> Unix.rename saved_path outer_path)
        (fun () -> if Sys.file_exists outer_path then Unix.rmdir outer_path)
    else Sys.remove saved_path) (fun () ->
    Unix.rename outer_path saved_path;
    moved := true;
    Unix.mkdir outer_path 0o700;
    let unavailable = match Tool_misc.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
      ~lane_access:(Lane_addon_sources.Keeper owner) alias_context
      ~name:"masc_lane_evidence" ~args:alias_args with
      | Some result -> result | None -> fail "completed Lane evidence retry was not dispatched" in
    (match unavailable with
     | Tool_result.Failed {class_=Tool_result.Runtime_failure;
         effect_disposition=Tool_result.Effect_outcome_unknown;_} -> ()
     | Tool_result.Failed _ | Tool_result.Completed _ | Tool_result.Deferred _ ->
         fail "outer manifest obstruction did not preserve unknown runtime failure");
    check bool "manifest failure retains the exact completed original result" true
      (Yojson.Safe.equal (Tool_result.data alias_result) (Tool_result.data unavailable));
    check bool "failed outer publication does not invent manifest metadata" true
      (Tool_result.metadata unavailable = None);
    check bool "outer address remains deterministically obstructed" true
      (Sys.is_directory outer_path);
    check string "published inner evidence remains accessible" inner_bytes
      (read_artifact inner_reference);
    (match Tool_bridge.to_agent_core_typed_result
      ~base_path:config.base_path unavailable with
     | Error error ->
         check bool "unknown storage failure is not recoverable" false error.recoverable;
         check bool "projection retains the generic storage error class" true
           (error.error_class = Some Agent_core.Types.Unknown)
     | Ok _ -> fail "failed result manifest became a successful model receipt"));
  check string "protected cleanup restores the exact complete manifest" outer_bytes
    (read_artifact reference);
  let store_root = Filename.concat (Workspace.masc_dir config) "lane-addons" in
  let store = Store.create ~root:store_root in
  let broadcast_id = member "delivery" original |> member "receipt" |> text "request_id" in
  let prepared = Store.load_broadcast store ~instance_id:id ~request_id:broadcast_id |> unwrap
    |> (function Some value -> value | None -> fail "prepared Broadcast record missing") in
  check string "prepared operation retains authoritative exact owner" owner
    (prepared |> member "visibility" |> text "keeper");
  ignore (Runtime.dispatch ~caller:owner ~config ~operation:Lane_addon_operation.Detach
    (`Assoc ["instance_id",`String id]) |> unwrap);
  await_phase clock config id "detached";
  unwrap (Store.remove_binding store ~instance_id:id);
  Fs_compat.remove_tree (Filename.concat store_root (Filename.concat "observations" (Agent_core_sha256.hex id)));
  Runtime.For_testing.reset ();
  Lane_addon_fleet_broadcast.register_fleet_backend {
    snapshot=(fun ~config:_ ~caller:_ ~access:_ -> fail "cached private retry must retain its accepted audience");
    project=(fun ~config:_ ~sender_authority:_ ~delivery:_ ~recipient:_ -> Error "private retry does not inline projection")};
  check bool "unverified claimed owner cannot retrieve cached private evidence" true
    (Result.is_error (send owner Lane_addon_sources.Unauthenticated));
  check bool "foreign caller cannot retrieve cached private evidence" true
    (Result.is_error (send "foreign" (Lane_addon_sources.Keeper "foreign")));
  check bool "access principal cannot impersonate saved caller" true
    (Result.is_error (send owner (Lane_addon_sources.Keeper "foreign")));
  let missing = `Assoc (List.remove_assoc "visibility" (Yojson.Safe.Util.to_assoc prepared)) in
  unwrap (Store.save_broadcast store ~instance_id:id ~request_id:broadcast_id missing);
  check bool "missing saved visibility fails closed without original binding" true
    (Result.is_error (send owner (Lane_addon_sources.Keeper owner)));
  unwrap (Store.save_broadcast store ~instance_id:id ~request_id:broadcast_id prepared);
  let recovered = send owner (Lane_addon_sources.Keeper owner)
    |> Result.map_error Lane_addon_operation.error_to_string |> unwrap in
  check bool "owner recovers exact committed receipt without original binding" true
    (member "delivery" recovered = member "delivery" original);
  check bool "owner recovers exact retained artifact" true
    (member "keeper_artifact" recovered = member "keeper_artifact" original))

let fleet_record config operation =
  let module Ledger = Masc.Lane_addon_broadcast_delivery in
  let ledger=Ledger.create ~root:(Filename.concat (Workspace.masc_dir config) "lane-addons/fleet-delivery") in
  let operation_id=Ledger.Request_id.of_string operation |> unwrap in
  match Eio_unix.run_in_systhread (fun () -> Ledger.find ledger ~caller:"fixture-operator" ~operation_id) with
  | Ok (Some receipt) -> receipt.record
  | Ok None -> fail "Fleet intention absent"
  | Error _ -> fail "Fleet intention lookup failed"

let fleet_recipient config operation recipient =
  List.assoc recipient (fleet_record config operation).recipients

let fleet_complete config operation =
  Masc.Lane_addon_broadcast_delivery.complete (fleet_record config operation)

let test_broadcast_retry_reconciles_receipt_during_slow_fanout () =
  with_fixture (fun env sw config dir _ ->
    ignore (Workspace.init config ~agent_name:(Some "fixture-operator"));
    let clock = Eio.Stdenv.clock env in
    let id = attach config dir "good" in
    await clock (fun () -> int "observation_seq" (instance config id) = 1);
    let selected = inspect config |> member "rows" |> Yojson.Safe.Util.to_list |> List.hd |> text "id" in
    let args = `Assoc ["instance_id",`String id;"row_ids",`List [`String selected];
      "broadcast",`Bool true;"request_id",`String "slow-send"] in
    let entered, mark_entered = Eio.Promise.create () in
    let release, mark_released = Eio.Promise.create () in
    let before_commit, mark_before_commit = Eio.Promise.create () in
    let allow_commit, mark_allow_commit = Eio.Promise.create () in
    let retry_waiting, mark_retry_waiting = Eio.Promise.create () in
    let cancelled_waiter, mark_cancelled_waiter = Eio.Promise.create () in
    let waiter_context, mark_waiter_context = Eio.Promise.create () in
    let waiters = ref 0 in
    let writes = ref 0 in
    let previous_write = Workspace_broadcast.For_testing.replace_write_json_commit
      (fun config path json ->
        incr writes;
        if !writes=1 then (
          Eio.Promise.resolve mark_before_commit ();
          Eio.Promise.await allow_commit);
        Workspace_utils.write_json_commit_result config path json) in
    let previous_wait = Workspace_broadcast.For_testing.replace_on_exact_request_wait
      (fun _request_id ->
        incr waiters;
        if !waiters=1 then Eio.Promise.resolve mark_cancelled_waiter ()
        else if !waiters=2 then Eio.Promise.resolve mark_retry_waiting ()) in
    let failed = ref true and block = ref true in
    let roster = ref ["keeper-a";"keeper-b"] in
    let sender_authority=ref Masc.Lane_addon_broadcast_delivery.Keeper_sender in
    let projected_authorities=ref [] in
    let calls = ref [] and immediate_calls = ref 0 in
    let install () = Lane_addon_fleet_broadcast.register_fleet_backend {
      snapshot=(fun ~config:_ ~caller:_ ~access:_ -> Ok (!sender_authority,!roster));
      project=(fun ~config:_ ~sender_authority ~delivery ~recipient ->
        projected_authorities:=sender_authority::!projected_authorities;
        calls := (recipient,delivery.Workspace_broadcast.request_id)::!calls;
        if recipient="keeper-a" && !block then (
          Eio.Promise.resolve mark_entered (); Eio.Promise.await release);
        if recipient="keeper-b" && !failed then Error "fixture recipient store unavailable" else Ok ())} in
    install ();
    let previous=Workspace_broadcast.For_testing.replace_on_broadcast_mention (fun _ ->
      incr immediate_calls; Workspace_broadcast.Passive) in
    Fun.protect ~finally:(fun () ->
      let (_ : Workspace_broadcast.broadcast_delivery -> Workspace_broadcast.mention_delivery) =
        Workspace_broadcast.For_testing.replace_on_broadcast_mention previous in
      let (_ : string -> unit) =
        Workspace_broadcast.For_testing.replace_on_exact_request_wait previous_wait in
      let (_ : Workspace_utils_backend_setup.config -> string -> Yojson.Safe.t ->
        (Workspace_utils.write_json_commit, string) result) =
        Workspace_broadcast.For_testing.replace_write_json_commit previous_write in
      if not (Eio.Promise.is_resolved allow_commit) then Eio.Promise.resolve mark_allow_commit ();
      if not (Eio.Promise.is_resolved release) then Eio.Promise.resolve mark_released ()) (fun () ->
      let send () = Runtime.dispatch ~caller:"fixture-operator" ~config ~operation:Lane_addon_operation.Evidence args |> unwrap in
      let first = Eio.Fiber.fork_promise ~sw send in
      Eio.Promise.await before_commit;
      let cancelled_retry = Eio.Fiber.fork_promise ~sw (fun () ->
        Eio.Cancel.sub (fun context ->
          Eio.Promise.resolve mark_waiter_context context;
          send ())) in
      Eio.Promise.await cancelled_waiter;
      Eio.Cancel.cancel (Eio.Promise.await waiter_context) Exit;
      (match Eio.Promise.await cancelled_retry with
       | Error (Eio.Cancel.Cancelled _) -> ()
       | Error error -> raise error
       | Ok _ -> Alcotest.fail "cancelled precommit retry must propagate cancellation");
      check bool "cancelled waiter leaves the original owner waiting" false (Eio.Promise.is_resolved first);
      let retry = Eio.Fiber.fork_promise ~sw send in
      Eio.Promise.await retry_waiting;
      check bool "retry arrived before the authoritative row" false (Eio.Promise.is_resolved retry);
      Eio.Promise.resolve mark_allow_commit ();
      let original=Eio.Promise.await_exn first in
      let precommit_replay=Eio.Promise.await_exn retry in
      check Alcotest.int "precommit retries create one authoritative message" 1 !writes;
      check bool "precommit retry preserves the committed receipt" true
        (member "delivery" original=member "delivery" precommit_replay);
      check string "durable message receipt returns before any recipient projection" "committed"
        (member "delivery" original |> text "status");
      check string "committed receipt transfers recovery to the durable recipient ledger" "durable_admitted"
        (member "delivery" original |> member "receipt" |> text "fanout_state");
      check Alcotest.int "publication does not run synchronous fleet handler" 0 !immediate_calls;
      check Alcotest.int "publication does not inline root recipient work" 0 (List.length !calls);
      unwrap (Lane_addon_fleet_broadcast.recover_fleet ~config ~sw);
      Eio.Promise.await entered;
      await clock (fun () -> match fleet_recipient config "slow-send" "keeper-b" with
        | Masc.Lane_addon_broadcast_delivery.Pending (Some _) -> true
        | Accepted | Pending None -> false);
      ignore (unwrap (dispatch config Lane_addon_operation.Observe ["instance_id",`String id]));
      await clock (fun () -> int "observation_seq" (instance config id) = 2);
      let replay=send () in
      check bool "first recipient remains blocked after scheduling returns" false (Eio.Promise.is_resolved release);
      check bool "same-key retry preserves exact committed receipt during drain" true
        (member "delivery" original = member "delivery" replay);
      check bool "retry preserves original artifact despite changed live metadata" true
        (member "keeper_artifact" original = member "keeper_artifact" replay);
      check Alcotest.int "both recipients progress independently without replay" 2 (List.length !calls);
      check bool "ordinary Broadcast still uses its existing synchronous behavior" true
        (Result.is_ok (Workspace_broadcast.broadcast_once config
          ~request_id:("wmsg-" ^ String.make 32 'b') ~from_agent:"fixture-operator" ~content:"independent message"));
      check Alcotest.int "ordinary caller still reaches existing handler" 1 !immediate_calls;
      block:=false; Eio.Promise.resolve mark_released ();
      await clock (fun () -> fleet_recipient config "slow-send" "keeper-a"
        = Masc.Lane_addon_broadcast_delivery.Accepted);
      check bool "partial recipient failure remains durably pending" true
        (match fleet_recipient config "slow-send" "keeper-b" with
         | Masc.Lane_addon_broadcast_delivery.Pending (Some _) -> true
         | Accepted | Pending None -> false);
      let receipt=member "delivery" original |> member "receipt" in
      let request_id=text "request_id" receipt in
      check bool "same identity cannot replace committed content" true
        (Result.is_error (Workspace_broadcast.broadcast_once config
          ~request_id ~from_agent:"fixture-operator" ~content:"different content"));
      detach config id; await_phase clock config id "detached";
      let store_root=Filename.concat (Workspace.masc_dir config) "lane-addons" in
      unwrap (Store.remove_binding (Store.create ~root:store_root) ~instance_id:id);
      Fs_compat.remove_tree (Filename.concat store_root (Filename.concat "observations" (Agent_core_sha256.hex id)));
      Runtime.For_testing.reset (); sender_authority:=Masc.Lane_addon_broadcast_delivery.External_sender; roster:=["keeper-a";"keeper-b";"new-keeper"]; failed:=false; install ();
      let recovered=send () in
      check bool "restart reconciles receipt after original source disappears" true
        (member "delivery" recovered = member "delivery" original);
      check bool "restart retains original artifact" true
        (member "keeper_artifact" recovered = member "keeper_artifact" original);
      unwrap (Lane_addon_fleet_broadcast.recover_fleet ~config ~sw);
      await clock (fun () -> fleet_complete config "slow-send");
      let count recipient=List.length (List.filter (fun (name,_) -> name=recipient) !calls) in
      check Alcotest.int "accepted recipient is not projected again after restart" 1 (count "keeper-a");
      check Alcotest.int "failed recipient is retried once using original identity" 2 (count "keeper-b");
      check Alcotest.int "new roster member is outside accepted audience" 0 (count "new-keeper");
      check bool "all recipient attempts share one authoritative message identity" true
        (List.for_all (fun (_,id) -> id=request_id) !calls);
      unwrap (Lane_addon_fleet_broadcast.recover_fleet ~config ~sw);
      check Alcotest.int "completed drain launches no further recipient work" 3 (List.length !calls);
      check bool "sender authority survives restart and registry change" true
        (List.for_all ((=) Masc.Lane_addon_broadcast_delivery.Keeper_sender) !projected_authorities)))

let test_fleet_service_isolates_blocked_recipient_and_admissions () =
  with_fixture (fun env sw config dir _ ->
    ignore (Workspace.init config ~agent_name:(Some "fixture-operator"));
    let clock=Eio.Stdenv.clock env in
    let id=attach config dir "good" in
    await clock (fun () -> int "observation_seq" (instance config id) = 1);
    let selected=inspect config |> member "rows" |> Yojson.Safe.Util.to_list |> List.hd |> text "id" in
    let send operation=Runtime.dispatch ~caller:"fixture-operator" ~config ~operation:Lane_addon_operation.Evidence
      (`Assoc ["instance_id",`String id;"row_ids",`List [`String selected];
        "broadcast",`Bool true;"request_id",`String operation]) |> unwrap in
    let first_request=ref None and blocked=ref true in
    let entered,mark_entered=Eio.Promise.create () in
    let release,_=Eio.Promise.create () in
    let calls=ref [] in
    Lane_addon_fleet_broadcast.register_fleet_backend {
      snapshot=(fun ~config:_ ~caller:_ ~access:_ -> Ok (Masc.Lane_addon_broadcast_delivery.Keeper_sender,
        ["keeper-a";"keeper-b"]));
      project=(fun ~config:_ ~sender_authority:_ ~delivery ~recipient ->
        calls:=(delivery.Workspace_broadcast.request_id,recipient)::!calls;
        if Some delivery.request_id = !first_request && recipient="keeper-a" && !blocked then begin
          ignore (Eio.Promise.try_resolve mark_entered ());
          Eio.Promise.await release
        end;
        Ok ())};
    let original=send "blocked-operation" in
    let first_id=member "delivery" original |> member "receipt" |> text "request_id" in
    first_request:=Some first_id;
    let ready,mark_ready=Eio.Promise.create () in
    let stay,_=Eio.Promise.create () in
    let exception Stop_fixture_service in
    let service=Eio.Fiber.fork_promise ~sw (fun () ->
      try Eio.Cancel.sub (fun cancellation ->
        Eio.Switch.run (fun service_sw ->
          Lane_addon_fleet_broadcast.start_fleet_service ~config ~sw:service_sw ~clock;
          Eio.Promise.resolve mark_ready (service_sw,cancellation);
          Eio.Promise.await stay))
      with Eio.Cancel.Cancelled Stop_fixture_service -> ()) in
    let service_sw,cancellation=Eio.Promise.await ready in
    (* Kick the real service after it owns the root. The admitted replay's
       nudge must dispatch a beat, not an awaited recipient drain. *)
    ignore (send "blocked-operation");
    Eio.Promise.await entered;
    await clock (fun () -> fleet_recipient config "blocked-operation" "keeper-b"
      = Masc.Lane_addon_broadcast_delivery.Accepted);
    check bool "first recipient is still blocked while second settles" true !blocked;
    let count request recipient=List.length (List.filter (fun pair -> pair=(request,recipient)) !calls) in
    (* Overlapping authoritative scans must share a still-owned projection,
       including when their snapshots were read before another acceptance. *)
    unwrap (Lane_addon_fleet_broadcast.recover_fleet ~config ~sw:service_sw);
    unwrap (Lane_addon_fleet_broadcast.recover_fleet ~config ~sw:service_sw);
    let later=send "separately-admitted-operation" in
    let later_id=member "delivery" later |> member "receipt" |> text "request_id" in
    (* No manual drain after this send: its production admission nudge must
       be handled even though the older recipient has not returned. *)
    await clock (fun () -> fleet_complete config "separately-admitted-operation");
    check Alcotest.int "duplicate scans launch blocked request/recipient once" 1 (count first_id "keeper-a");
    check Alcotest.int "accepted second recipient is not reprojected" 1 (count first_id "keeper-b");
    check Alcotest.int "separate admission delivers first recipient" 1 (count later_id "keeper-a");
    check Alcotest.int "separate admission delivers second recipient" 1 (count later_id "keeper-b");
    check bool "independent admission did not release blocked work" false (Eio.Promise.is_resolved release);
    Eio.Cancel.cancel cancellation Stop_fixture_service;
    Eio.Promise.await_exn service;
    check bool "cancelled projection retains its pending obligation" true
      (match fleet_recipient config "blocked-operation" "keeper-a" with
       | Masc.Lane_addon_broadcast_delivery.Pending _ -> true | Accepted -> false);
    check bool "independent completed message stays completed" true
      (fleet_complete config "separately-admitted-operation");
    blocked:=false;
    unwrap (Lane_addon_fleet_broadcast.recover_fleet ~config ~sw);
    await clock (fun () -> fleet_complete config "blocked-operation");
    check Alcotest.int "cancellation releases ownership for one retry" 2 (count first_id "keeper-a");
    check Alcotest.int "retry does not repeat its accepted sibling" 1 (count first_id "keeper-b");
    let replay=send "blocked-operation" in
    check bool "cancellation and retry preserve the original workspace receipt" true
      (member "delivery" original = member "delivery" replay);
    detach config id; await_phase clock config id "detached")

let test_fleet_recovery_isolates_locked_journal_and_concurrent_admission () =
  with_fixture (fun env sw config dir _ ->
    ignore (Workspace.init config ~agent_name:(Some "fixture-operator"));
    let clock = Eio.Stdenv.clock env in
    let id = attach config dir "good" in
    await clock (fun () -> int "observation_seq" (instance config id) = 1);
    let selected = inspect config |> member "rows" |> Yojson.Safe.Util.to_list |> List.hd |> text "id" in
    let send operation = Runtime.dispatch ~caller:"fixture-operator" ~config ~operation:Lane_addon_operation.Evidence
      (`Assoc ["instance_id", `String id; "row_ids", `List [`String selected];
        "broadcast", `Bool true; "request_id", `String operation]) |> unwrap in
    let calls = ref [] in
    Lane_addon_fleet_broadcast.register_fleet_backend {
      snapshot = (fun ~config:_ ~caller:_ ~access:_ ->
        Ok (Masc.Lane_addon_broadcast_delivery.Keeper_sender, ["keeper-a"; "keeper-b"]));
      project = (fun ~config:_ ~sender_authority:_ ~delivery ~recipient ->
        calls := (delivery.Workspace_broadcast.request_id, recipient) :: !calls;
        Ok ())};
    let _ = send "op-a" in
    let ledger_root = Filename.concat (Workspace.masc_dir config) "lane-addons/fleet-delivery" in
    let pending_dir = Filename.concat ledger_root "pending" in
    let markers_a = Sys.readdir pending_dir |> Array.to_list in
    check Alcotest.int "op-a creates one pending marker" 1 (List.length markers_a);
    let marker_a = List.hd markers_a in
    let journal_a = Filename.concat ledger_root marker_a in
    let entered_lock = Atomic.make false in
    let release_lock = Atomic.make false in
    let hold_fiber = Eio.Fiber.fork_promise ~sw (fun () ->
      Eio_unix.run_in_systhread (fun () ->
        Fs_compat.update_existing_private_file_durable_locked_result journal_a (fun _bytes ->
          Atomic.set entered_lock true;
          while not (Atomic.get release_lock) do
            Unix.sleepf 0.002
          done;
          (None, Ok ())))) in
    let hold_finished = ref false in
    let finish_hold () =
      if not !hold_finished then begin
        hold_finished := true;
        Atomic.set release_lock true;
        ignore (Eio.Promise.await_exn hold_fiber)
      end in
    Fun.protect ~finally:finish_hold (fun () ->
      await clock (fun () -> Atomic.get entered_lock);
      unwrap (Lane_addon_fleet_broadcast.recover_fleet ~config ~sw);
      let _ = send "op-b" in
      unwrap (Lane_addon_fleet_broadcast.recover_fleet ~config ~sw);
      await clock (fun () -> fleet_complete config "op-b");
      check bool "op-b completes while op-a journal lock is held" true (fleet_complete config "op-b");
      check bool "hold fiber is still holding op-a lock" false (Atomic.get release_lock);
      finish_hold ();
      unwrap (Lane_addon_fleet_broadcast.recover_fleet ~config ~sw);
      await clock (fun () -> fleet_complete config "op-a");
      check bool "op-a completes after journal lock is released" true (fleet_complete config "op-a");
      detach config id; await_phase clock config id "detached"))

let test_broadcast_pending_commit_recovers_same_identity () =
  with_fixture (fun env sw config dir _ ->
    ignore (Workspace.init config ~agent_name:(Some "fixture-operator"));
    let clock = Eio.Stdenv.clock env in
    let id = attach config dir "good" in
    await clock (fun () -> int "observation_seq" (instance config id) = 1);
    let selected = inspect config |> member "rows" |> Yojson.Safe.Util.to_list |> List.hd |> text "id" in
    let args = ["instance_id",`String id;"row_ids",`List [`String selected]] in
    let send_id = ["request_id",`String "failed-send"] in
    let attempts = ref 0 in
    let previous = Workspace_broadcast.For_testing.replace_write_json_commit
      (fun _ _ _ -> incr attempts; Error "fixture authoritative write rejected") in
    let result = Fun.protect ~finally:(fun () ->
      let (_ : Workspace_utils_backend_setup.config -> string -> Yojson.Safe.t ->
        (Workspace_utils.write_json_commit, string) result) =
        Workspace_broadcast.For_testing.replace_write_json_commit previous in
      ()) (fun () ->
        check bool "two destinations are refused before publication" true
          (Result.is_error (Runtime.dispatch ~caller:"fixture-operator" ~config ~operation:Lane_addon_operation.Evidence
            (`Assoc (args @ ["broadcast",`Bool true;"keeper_name",`String "someone"]))));
        check bool "nonboolean Broadcast is refused" true
          (Result.is_error (Runtime.dispatch ~caller:"fixture-operator" ~config ~operation:Lane_addon_operation.Evidence
            (`Assoc (args @ ["broadcast",`String "true"]))));
        let unauthenticated = dispatch config Lane_addon_operation.Evidence (args @ send_id @ ["broadcast",`Bool true]) |> unwrap in
        check string "sharing requires an authenticated caller" "failed"
          (member "delivery" unauthenticated |> text "status");
        check Alcotest.int "invalid requests never reach Broadcast" 0 !attempts;
        Runtime.dispatch ~caller:"fixture-operator" ~config ~operation:Lane_addon_operation.Evidence
          (`Assoc (args @ send_id @ ["broadcast",`Bool true])) |> unwrap) in
    check string "admitted intention remains queued while authoritative commit is rejected" "pending_commit"
      (member "delivery" result |> text "status");
    check bool "Broadcast does not invent a single Keeper destination" true
      (member "delivery" result |> member "keeper_name" = `Null);
    check bool "rejected workspace commit cannot transfer client retry ownership" true
      (member "delivery" result |> member "receipt" = `Null);
    let evidence = member "evidence" result in
    check bool "failed Broadcast retains the exact selected evidence" true
      (Sys.file_exists (text "path" evidence));
    check Alcotest.int "one explicit request attempts one message write" 1 !attempts;
    ignore (unwrap (dispatch config Lane_addon_operation.Inspect []));
    ignore (unwrap (dispatch config Lane_addon_operation.Evidence args));
    check Alcotest.int "inspection and preservation never rebroadcast" 1 !attempts;
    let projections = ref [] in
    Lane_addon_fleet_broadcast.register_fleet_backend {
      snapshot=(fun ~config:_ ~caller:_ ~access:_ -> fail "recovery must retain the admitted empty audience");
      project=(fun ~config:_ ~sender_authority:_ ~delivery:_ ~recipient -> projections:=recipient::!projections; Ok ())};
    unwrap (Lane_addon_fleet_broadcast.recover_fleet ~config ~sw);
    await clock (fun () -> fleet_complete config "failed-send");
    let recovered = Runtime.dispatch ~caller:"fixture-operator" ~config ~operation:Lane_addon_operation.Evidence
      (`Assoc (args @ send_id @ ["broadcast",`Bool true])) |> unwrap in
    check string "queued intention becomes committed after storage recovers" "committed"
      (member "delivery" recovered |> text "status");
    check bool "commit recovery retains the exact published artifact" true
      (member "keeper_artifact" recovered = member "keeper_artifact" result);
    let receipt = member "delivery" recovered |> member "receipt" in
    let found = Workspace_broadcast.find_broadcast ~request_id:(text "request_id" receipt)
      config ~from_agent:"fixture-operator" ~content:(text "message" recovered) in
    check bool "recovery finds the authoritative exact request without a new publication" true
      (match found with Ok (Some delivery) -> delivery.seq = int "seq" receipt | _ -> false);
    unwrap (Lane_addon_fleet_broadcast.recover_fleet ~config ~sw);
    check Alcotest.int "empty accepted audience stays empty despite the later backend" 0
      (List.length !projections);
    Lane_addon_runtime.register_delivery_handler (fun ~config:_ ~caller:_ ~keeper_caller:_ ~keeper_name:_ ~prompt:_ ->
      failwith "fixture recipient raised after accepting");
    let uncertain = Runtime.dispatch ~caller:"fixture-operator" ~config ~operation:Lane_addon_operation.Evidence
      (`Assoc (args @ ["keeper_name",`String "fixture-recipient"])) |> unwrap in
    check string "a recipient exception is uncertain, not a proven rejection" "outcome_unknown"
      (member "delivery" uncertain |> text "status");
    check string "uncertain receipt retains its intended Keeper" "fixture-recipient"
      (member "delivery" uncertain |> text "keeper_name");
    check bool "uncertain delivery preserves evidence" true
      (Sys.file_exists (member "evidence" uncertain |> text "path"));
    detach config id; await_phase clock config id "detached")

let test_replacement_rechecks_a_frozen_turn ?(declare_check=true) read () = with_fixture (fun env _sw config dir state ->
  let keeper_name = "studio-host" in
  let directory = Filename.concat dir "declarations" in
  Unix.mkdir directory 0o700;
  let path = manifest dir "studio" in
  let original = In_channel.with_open_bin path In_channel.input_all in
  let contract =
    if declare_check then Printf.sprintf
      {|replacement_check = {read=%S, scope="channel", revision="revision", tools=["fixture_write"]}|} read
    else "" in
  write path (original ^ Printf.sprintf {|
[world.state]
mode = "persistent"
[world.tools]
invocation = "host_context"
export = [%S, "fixture_write"]
%s
|} read contract);
  let file = Filename.concat directory "studio.toml" in
  let enable enabled run_id =
    write file (Printf.sprintf {|id = "studio"
operator_authority = true
enabled = %b
run_id = %S
manifest_path = %S
[binding]
sources = []
|} enabled run_id (Unix.realpath path)) in
  let exports () = (Keeper_lane_addon_runtime.snapshot ~config ~keeper_name).exports in
  let settle expected =
    await (Eio.Stdenv.clock env) (fun () ->
      ignore (unwrap (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory));
      List.length (exports ()) = expected) in
  enable true "show"; settle 2;
  let frozen = exports () in
  let tool name = List.find (fun (e:Lane_addon_exports.tool_export) -> e.tool.name=name) frozen in
  let snapshot = Skill_catalog_snapshot.config_unreadable ~detail:"fixture has no Skill sources" in
  let surface tools =
    Keeper_capability_surface.create_with_descriptors
      ~tool_descriptors:(List.map Keeper_lane_addon_descriptor.create tools)
      ~tool_deny:[] ~skill_names:None
      ~global_skill_catalog:Keeper_skill_catalog.empty
      ~skill_inventory:(Keeper_skill_inventory.of_snapshot snapshot) in
  let admitted = surface frozen in
  let call surface name args =
    Keeper_lane_addon_runtime.call_admitted ~model:None ~config ~keeper_name ~surface ~export:(tool name)
      ~arguments:(`Assoc args) in
  let completed (result:Keeper_tool_execution.t) =
    result.disposition = Tool_result.Completed () in
  let requires_new_turn (result:Keeper_tool_execution.t) =
    result.disposition = Tool_result.Failed Tool_result.Workflow_rejection
    && result.failure_effect_disposition = Tool_result.Proven_pre_effect
    && Option.exists (function
      | `Assoc fields -> List.assoc_opt "code" fields = Some (`String "addon_tool_requires_new_turn")
      | _ -> false) result.data in
  let scope = ["channel",`String "main"] in
  let args = ("text",`String "keep private until confirmed") :: scope in
  enable false "show"; settle 0;
  let absent = call admitted read scope in
  check bool "an absent installation cannot accept a read" false (completed absent);
  check bool "absence does not imply another worker" false (requires_new_turn absent);
  enable true "show"; settle 2;
  let current = (List.hd (exports ())).instance_id in
  check bool "the fixture really replaced the worker" true ((tool read).instance_id <> current);
  let denied = surface [tool declared_write] in
  check bool "cannot refresh through a withheld read" false (completed (call denied declared_write args));
  check bool "no RPC without both capabilities" true (!(state.export_arguments) = []);
  if read = hinted_read || not declare_check then (
    let write = call admitted declared_write args in
    check bool "old write is refused before effects with a new-turn explanation" true
      (requires_new_turn write);
    check bool "the old read also cannot switch workers" true
      (requires_new_turn (call admitted read scope));
    check bool "no hidden RPC without a private declaration" true (!(state.export_arguments) = []);
    let live = exports () in
    let reader = List.find (fun (e:Lane_addon_exports.tool_export) -> e.tool.name=read) live in
    let module Export = Lane_addon_tool_export in
    let unrelated ~installation_id ~package_id =
      let owner = Export.create_owner ~installation_id ~package_id ~instance_id:"elsewhere" in
      Export.create ~owner ~tool:reader.tool in
    let no_plan offers =
      Option.is_none (Keeper_addon_replacement.plan ~original:(tool read) ~arguments:(`Assoc scope)
        ~admitted:(fun name -> if name = read then Some (tool read) else None) ~live:offers) in
    let installation_id = Export.installation_id reader.owner in
    let package_id = Export.package_id reader.owner in
    check bool "same owner is not a replacement" true (no_plan frozen);
    check bool "same name from another installation stays unrelated" true
      (no_plan [unrelated ~installation_id:"elsewhere" ~package_id]);
    check bool "a new package under the same installation stays unrelated" true
      (no_plan [unrelated ~installation_id ~package_id:"elsewhere"]);
    check bool "conflicting names offer no recovery" true
      (no_plan [reader; unrelated ~installation_id ~package_id]);
    let fresh = Keeper_lane_addon_runtime.call_admitted ~model:(Some "fixture-model") ~config ~keeper_name
      ~surface:(surface live) ~export:reader ~arguments:(`Assoc scope) in
    check bool "a new turn can read the current worker" true (completed fresh);
    check (list (option string)) "the worker is told which model asked" [Some "fixture-model"] !(state.models);
    check bool "only the new turn's read was sent" true (!(state.export_arguments) = [`Assoc scope]))
  else (
    let malformed = call admitted declared_write (scope @ args) in
    check bool "duplicate fields do not require a different turn" false (requires_new_turn malformed);
    check bool "duplicate fields never reach a worker" true (!(state.export_arguments) = []);
    let refused = call admitted declared_write args in
    check bool "no automatic replay" false (completed refused);
    check bool "only the channel crossed the boundary" true (!(state.export_arguments) = [`Assoc scope]);
    check bool "the new queue is visible with the refusal" true
      (Option.map (fun data -> member "queued" (member "status" data)) refused.data =
       Some (`List [`String "on-deck"]));
    check bool "the same turn can explicitly read again" true (completed (call admitted read scope));
    let stale = ("revision",`String (tool read).instance_id) :: args in
    check bool "stale decision refused" false (completed (call admitted declared_write stale));
    let decided = ("revision",`String current) :: args in
    check bool "fresh decision accepted" true (completed (call admitted declared_write decided));
    check bool "only one confirmed write" true
      (List.filter (fun a -> a <> `Assoc scope) !(state.export_arguments) = [`Assoc decided]);
    let before_loss = !(state.export_arguments) in
    let lost_scope = ["channel", `String "disconnected"] in
    let lost = call admitted declared_write (("revision",`String current) :: lost_scope) in
    check bool "lost status response remains uncertain" true
      (lost.failure_effect_disposition = Tool_result.Effect_outcome_unknown && not (completed lost));
    check bool "a lost status response never sends the candidate" true
      (!(state.export_arguments) = `Assoc lost_scope :: before_loss));
  enable false "show"; settle 0;
  enable true "another-show"; settle 2;
  let before = !(state.export_arguments) in
  check bool "another run cannot take over" false (completed (call admitted read scope));
  check bool "no call reaches a different run" true (before = !(state.export_arguments));
  enable false "another-show"; settle 0)

let test_only_the_operators_package_names_a_read () = with_fixture (fun env _sw config dir _state ->
  let directory = Filename.concat dir "declarations" in
  Unix.mkdir directory 0o700;
  let path = manifest dir "reader" in
  let original = In_channel.with_open_bin path In_channel.input_all in
  write path (original ^ Printf.sprintf {|
[world.tools]
export = [%S, %S]
read_tools = [%S]
|} declared_read hinted_read declared_read);
  let declare ~enabled ~marked =
    write (Filename.concat directory "reader.toml") (Printf.sprintf {|id = "reader"
operator_authority = %b
enabled = %b
run_id = "show"
manifest_path = %S
[binding]
sources = []
|} marked enabled (Unix.realpath path)) in
  let exports () = (Keeper_lane_addon_runtime.snapshot ~config ~keeper_name:"listener").exports in
  let settle expected =
    await (Eio.Stdenv.clock env) (fun () ->
      ignore (unwrap (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory));
      List.length (exports ()) = expected) in
  let check_effect label expected name =
    let export = List.find (fun (e:Lane_addon_exports.tool_export) -> e.tool.name = name) (exports ()) in
    check bool label true (Lane_addon_tool_export.effect_kind export = expected) in
  declare ~enabled:true ~marked:true; settle 2;
  check_effect "the operator's package names its read" Outside_text_laws.Within declared_read;
  check_effect "the worker's hint names none" Outside_text_laws.Writes_outside hinted_read;
  declare ~enabled:false ~marked:true; settle 0;
  declare ~enabled:true ~marked:false; settle 2;
  check_effect "a file the operator did not mark names none" Outside_text_laws.Writes_outside declared_read;
  declare ~enabled:false ~marked:false; settle 0)

let test_keeper_only_tool_exports_stay_off_non_keeper_mcp () = with_fixture (fun env sw config dir state ->
  let clock = Eio.Stdenv.clock env in
  ignore (Workspace.init config ~agent_name:(Some "fixture-operator"));
  let keeper_name = "radio-host" in
  let meta = unwrap (Masc_test_deps.meta_of_json_fixture
    (`Assoc ["name",`String keeper_name;"trace_id",`String "trace-radio-host"])) in
  let meta_path = Keeper_types_profile.keeper_meta_path config keeper_name in
  Fs_compat.mkdir_p (Filename.dirname meta_path);
  Fs_compat.save_file meta_path (Yojson.Safe.to_string (Keeper_meta_json.meta_to_json meta));
  let attach_keeper_only mode tool_name =
    let path = manifest dir mode in
    let original = In_channel.with_open_bin path In_channel.input_all in
    write path (original ^ Printf.sprintf {|
[world.tools]
invocation = "host_context"
callers = "keeper"
export = [%S]
|} tool_name);
    unwrap (dispatch config Lane_addon_operation.Attach ["manifest_path",`String path;
      "run_id",`String "world";"binding",`Assoc ["sources",`List []]]) |> text "instance_id" in
  let live_tool = "fixture_keeper_only" in
  let live_id = attach_keeper_only "good" live_tool in
  await clock (fun () -> int "observation_seq" (instance config live_id) > 0);
  let server = Mcp_server_eio.For_testing.create_state ~base_path:config.base_path () in
  let request ~sender method_ params =
    let fields = match params with `Assoc fields -> fields | _ -> assert false in
    let metadata = `Assoc [
      "io.modelcontextprotocol/protocolVersion", `String "2026-07-28";
      "io.modelcontextprotocol/clientCapabilities", `Assoc [];
      "io.modelcontextprotocol/clientInfo", `Assoc [
        "name", `String "lane-addon-fixture"; "version", `String "1"]] in
    Mcp_server_eio.handle_request ~profile:Mcp_server_eio.Full ~clock ~sw ~sender server
      (Mcp_request_body.Json (`Assoc ["jsonrpc",`String "2.0"; "id",`Int 1;
        "method",`String method_; "params",`Assoc (("_meta",metadata)::fields)])) in
  let listed ~sender names =
    request ~sender "tools/list" (`Assoc ["names", `List (List.map (fun n -> `String n) names)])
    |> member "result" |> member "tools" |> Yojson.Safe.Util.to_list |> List.map (text "name") in
  let external_agent = Masc_test_deps.gate_principal ~role:Masc_domain.Worker "external-agent" in
  let keeper_bearer = Masc_test_deps.gate_principal ~role:Masc_domain.Worker keeper_name in
  (* Non-Keeper MCP callers (both Worker and Admin -> Authenticated_agent) neither see nor invoke the tool. *)
  List.iter (fun (label, sender) ->
    check (list string) (label ^ " hides keeper-only export in tools/list") []
      (listed ~sender [live_tool]);
    let before = List.length !(state.principals) in
    let denied = request ~sender "tools/call" (`Assoc ["name",`String live_tool;"arguments",`Assoc []]) in
    check bool (label ^ " refuses keeper-only tool call") true (member "error" denied <> `Null);
    check Alcotest.int (label ^ " never reaches the worker") before (List.length !(state.principals)))
    ["external agent", external_agent; "operator over MCP", Masc_test_deps.operator_principal];
  (* A verified Keeper discovers and invokes the tool with its Keeper principal. *)
  check (list string) "Keeper discovers keeper-only export in tools/list" [live_tool]
    (listed ~sender:keeper_bearer [live_tool]);
  let ok_reply = request ~sender:keeper_bearer "tools/call"
    (`Assoc ["name",`String live_tool;"arguments",`Assoc []]) in
  check bool "Keeper invokes keeper-only export" true
    (member "error" ok_reply = `Null && member "isError" (member "result" ok_reply) <> `Bool true);
  check bool "worker receives Keeper principal" true
    (List.hd !(state.principals) = Lane_addon_call_context.Keeper keeper_name);
  (* An unready keeper-only installation is also kept off non-Keeper callers. *)
  let unready_tool = "fixture_keeper_unready" in
  let failed_id = attach_keeper_only "start-error" unready_tool in
  await_phase clock config failed_id "failed";
  let ext_unready_msg = request ~sender:external_agent "tools/call"
    (`Assoc ["name",`String unready_tool;"arguments",`Assoc []])
    |> member "error" |> text "message" in
  let keeper_unready_msg = request ~sender:keeper_bearer "tools/call"
    (`Assoc ["name",`String unready_tool;"arguments",`Assoc []])
    |> member "error" |> text "message" in
  check bool "non-Keeper does not learn unready keeper-only installation id" false
    (String_util.contains_substring ext_unready_msg failed_id);
  check bool "Keeper learns unready keeper-only installation id" true
    (String_util.contains_substring keeper_unready_msg failed_id);
  detach config failed_id;
  await_unlisted clock config failed_id;
  (* A name can be ambiguous to a Keeper and still have exactly one
     provider for an external caller. Both the inventory and dispatch
     have to decide over the installations this caller can use. *)
  let call_live sender = request ~sender "tools/call"
    (`Assoc ["name",`String live_tool;"arguments",`Assoc []]) in
  let duplicate = attach_keeper_only "duplicate" live_tool in
  await clock (fun () -> int "observation_seq" (instance config duplicate) > 0);
  let before = List.length !(state.principals) in
  let hidden = call_live external_agent |> member "error" |> text "message" in
  let keeper_conflict = call_live keeper_bearer |> member "error" |> text "message" in
  List.iter (fun id ->
    check bool "an external conflict discloses no Keeper installation" false
      (String_util.contains_substring hidden id);
    check bool "the Keeper sees both conflicting providers" true
      (String_util.contains_substring keeper_conflict id)) [live_id; duplicate];
  check Alcotest.int "neither call reached a worker" before (List.length !(state.principals));
  detach config duplicate;
  await_phase clock config duplicate "detached";
  let shared = attach_exporting config dir "shared" [live_tool] in
  await clock (fun () -> int "observation_seq" (instance config shared) > 0);
  check (list string) "a hidden provider cannot mask an external tool" [live_tool]
    (listed ~sender:external_agent [live_tool]);
  check (list string) "both providers still conflict for a Keeper" []
    (listed ~sender:keeper_bearer [live_tool]);
  let served = call_live external_agent |> member "result" |> member "content"
    |> Yojson.Safe.Util.to_list |> List.map (text "text") in
  check (list string) "only the shared worker answers" [shared] served;
  check Alcotest.int "the external call ran exactly once" (before + 1) (List.length !(state.principals));
  detach config shared;
  await_phase clock config shared "detached";
  detach config live_id;
  await_phase clock config live_id "detached")

(* The settings of a Keeper are read at every listing and every call, so a turn that began with the tools loses
   them with the switch. Nobody answers for a run over MCP, so that way serves the look alone. *)
let test_mac_apps_go_to_the_keepers_that_have_the_switch () = with_fixture (fun env sw config dir state ->
  let clock = Eio.Stdenv.clock env in
  ignore (Workspace.init config ~agent_name:(Some "fixture-operator"));
  Lane_addon_instance.install_mac_apps_switch Keeper_lane_addon_runtime.may_use_mac_apps;
  let keeper name tools =
    let meta = unwrap (Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name",`String name;"trace_id",`String ("trace-" ^ name)])) in
    let record = Keeper_types_profile.keeper_meta_path config name in
    Fs_compat.mkdir_p (Filename.dirname record);
    Fs_compat.save_file record (Yojson.Safe.to_string (Keeper_meta_json.meta_to_json meta));
    let settings = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path:config.base_path name in
    Fs_compat.mkdir_p (Filename.dirname settings);
    write settings ("[keeper]\ninstructions = \"Look after the desk.\"\n" ^ tools) in
  let on = "[keeper.tools]\nmac_apps = true\n" and off = "[keeper.tools]\nmac_apps = false\n" in
  keeper "with-apps" on; keeper "turned-off" off; keeper "never-asked" "";
  let look = "fixture_mac_look" and run = "fixture_mac_run" in
  let path = manifest dir "good" in
  let original = In_channel.with_open_bin path In_channel.input_all in
  write path (original ^ Printf.sprintf {|
[world.tools]
invocation = "host_context"
callers = "keeper_with_mac_apps"
export = [%S, %S]
read_tools = [%S]
|} look run look);
  let directory = Filename.concat dir "declarations" in
  Unix.mkdir directory 0o700;
  let declare enabled =
    write (Filename.concat directory "apps.toml") (Printf.sprintf {|id = "apps"
operator_authority = true
enabled = %b
run_id = "this-mac"
manifest_path = %S
[binding]
sources = []
|} enabled (Unix.realpath path)) in
  let in_a_turn name = (Keeper_lane_addon_runtime.snapshot ~config ~keeper_name:name).exports in
  let settle expected =
    await clock (fun () ->
      ignore (unwrap (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory));
      List.length (in_a_turn "with-apps") = expected) in
  declare true; settle 2;
  let server = Mcp_server_eio.For_testing.create_state ~base_path:config.base_path () in
  let request sender method_ fields =
    let metadata = `Assoc [
      "io.modelcontextprotocol/protocolVersion", `String "2026-07-28";
      "io.modelcontextprotocol/clientCapabilities", `Assoc [];
      "io.modelcontextprotocol/clientInfo", `Assoc [
        "name", `String "lane-addon-fixture"; "version", `String "1"]] in
    Mcp_server_eio.handle_request ~profile:Mcp_server_eio.Full ~clock ~sw ~sender server
      (Mcp_request_body.Json (`Assoc ["jsonrpc",`String "2.0"; "id",`Int 1;
        "method",`String method_; "params",`Assoc (("_meta",metadata)::fields)])) in
  let bearer name = Masc_test_deps.gate_principal ~role:Masc_domain.Worker name in
  let over_mcp sender = request sender "tools/list" ["names",`List [`String look; `String run]]
    |> member "result" |> member "tools" |> Yojson.Safe.Util.to_list |> List.map (text "name") in
  let gets name ~in_turn ~served =
    check (list string) (name ^ " in a turn") in_turn
      (List.sort String.compare
         (List.map (fun (export : Lane_addon_exports.tool_export) -> export.tool.name) (in_a_turn name)));
    check (list string) (name ^ " over MCP") served (over_mcp (bearer name)) in
  gets "with-apps" ~in_turn:[look; run] ~served:[look];
  gets "turned-off" ~in_turn:[] ~served:[]; gets "never-asked" ~in_turn:[] ~served:[];
  check (list string) "the operator sets it up and has no such tool" [] (over_mcp Masc_test_deps.operator_principal);
  let reached call =
    let before = List.length !(state.principals) in
    let went = call () in
    went, List.length !(state.principals) - before in
  let export = List.find (fun (export : Lane_addon_exports.tool_export) -> export.tool.name = look)
    (in_a_turn "with-apps") in
  let in_turn name = reached (fun () ->
    match (Keeper_lane_addon_runtime.call ~config ~keeper_name:name ~export ~arguments:(`Assoc [])).disposition with
    | Tool_result.Completed () -> true | _ -> false) in
  let by_name name tool_name = reached (fun () ->
    let reply = request (bearer name) "tools/call" ["name",`String tool_name;"arguments",`Assoc []] in
    member "error" reply = `Null && member "isError" (member "result" reply) <> `Bool true) in
  let outcome = pair bool Alcotest.int in
  check outcome "the Keeper with the switch uses it" (true, 1) (in_turn "with-apps");
  check outcome "and over MCP" (true, 1) (by_name "with-apps" look);
  check outcome "where a run goes nowhere, by its name either" (false, 0) (by_name "with-apps" run);
  check outcome "a Keeper cannot use what another was handed" (false, 0) (in_turn "never-asked");
  check outcome "nor by its name" (false, 0) (by_name "never-asked" look);
  keeper "with-apps" off;
  gets "with-apps" ~in_turn:[] ~served:[];
  check outcome "a turn that has the tool loses it with the switch" (false, 0) (in_turn "with-apps");
  keeper "with-apps" on;
  gets "with-apps" ~in_turn:[look; run] ~served:[look];
  declare false; settle 0)

let test_tool_exports_bind_live_incarnations () = with_fixture (fun env sw config dir state ->
  let clock = Eio.Stdenv.clock env in
  let access = Lane_addon_sources.Operator_configuration in
  let exports () = (Lane_addon_exports.tool_export_snapshot ~config ~access ~reserved:[]).exports in
  List.iter (fun name ->
    check bool (name ^ " is absent from the static MCP inventory") false (Config.is_raw_tool_name name);
    check bool (name ^ " has no static Keeper descriptor") true
      (Keeper_tool_descriptor.find_public name = None)) ["masc_msx_step"; "masc_dos_step"];
  check Alcotest.int "no installation exposes nothing" 0 (List.length (exports ()));
  let attach_export ?(names = ["masc_msx_step"]) mode =
    let path = manifest dir mode in
    let original = In_channel.with_open_bin path In_channel.input_all in
    write path (original ^ "\n[world.tools]\nexport = "
      ^ Yojson.Safe.to_string (`List (List.map (fun name -> `String name) names)) ^ "\n");
    unwrap (dispatch config Lane_addon_operation.Attach ["manifest_path",`String path;
      "run_id",`String "world";"binding",`Assoc ["sources",`List []]]) |> text "instance_id" in
  ignore (Workspace.init config ~agent_name:(Some "fixture-operator"));
  let server = Mcp_server_eio.For_testing.create_state ~base_path:config.base_path () in
  let request ?(sender = Masc_test_deps.operator_principal) ?(profile=Mcp_server_eio.Full)
      method_ params =
    let fields = match params with `Assoc fields -> fields | _ -> assert false in
    let metadata = `Assoc [
      "io.modelcontextprotocol/protocolVersion", `String "2026-07-28";
      "io.modelcontextprotocol/clientCapabilities", `Assoc [];
      "io.modelcontextprotocol/clientInfo", `Assoc [
        "name", `String "lane-addon-fixture"; "version", `String "1"]] in
    Mcp_server_eio.handle_request ~profile ~clock ~sw
      ~sender server
      (Mcp_request_body.Json (`Assoc ["jsonrpc",`String "2.0"; "id",`Int 1;
        "method",`String method_; "params",`Assoc (("_meta",metadata)::fields)])) in
  let listed () =
    let result = request "tools/list"
        (`Assoc ["names",`List [`String "masc_msx_step"; `String "masc_machine_step"]])
      |> member "result" in
    check string "2026 list result is complete" "complete" (text "resultType" result);
    check string "caller-dependent list is private" "private" (text "cacheScope" result);
    check bool "list carries a freshness duration" true
      (match member "ttlMs" result with `Int n -> n >= 0 | _ -> false);
    result |> member "tools" |> Yojson.Safe.Util.to_list in
  let changes = ref [] in
  let subscription = Mcp_subscriptions.register ~subscription_id:(`String "addon-tools")
    ~filter:{ Mcp_transport_protocol.empty_subscription_filter with tools_list_changed = true }
    ~send:(function
      | Mcp_subscriptions.Notification notification -> changes := notification :: !changes; true
      | Mcp_subscriptions.Closing _ -> true) in
  Eio.Switch.on_release sw (fun () -> Mcp_subscriptions.unregister subscription);
  let invoked () = request "tools/call" (`Assoc ["name",`String "masc_machine_step";
    "arguments",`Assoc ["machine",`String "msx"]]) in
  check Alcotest.int "MCP has no tool before attach" 0 (List.length (listed ()));
  let first = attach_export "good" in
  await clock (fun () -> match exports () with [_] -> true | _ -> false);
  await clock (fun () -> int "observation_seq" (instance config first) > 0);
  let cached () = unwrap (Lane_addon_exports.observation_for_export ~config ~access ~name:"masc_msx_step"
    |> Result.map_error Lane_addon_exports.export_refusal_message) in
  let calls_before = Hashtbl.find state.calls first in
  let snapshot = match cached () with Some snapshot -> snapshot | None -> fail "missing attached observation" in
  check bool "completed observation is stable while worker remains alive" false snapshot.refreshing;
  check string "cached observation belongs to selected installation" first snapshot.instance_id;
  check Alcotest.int "cached read performs no worker observation" calls_before (Hashtbl.find state.calls first);
  check (list string) "MCP lists the attached machine's tool under the shared name" ["masc_machine_step"]
    (List.map (text "name") (listed ()));
  check bool "attach notifies opted-in tool subscriptions" true (!changes <> []);
  changes := [];
  let invoked_result = invoked () |> member "result" in
  check string "2026 call result is complete" "complete" (text "resultType" invoked_result);
  check bool "MCP invokes attached worker tool" true
    (member "isError" invoked_result <> `Bool true);
  check string "MCP preserves worker result content" first
    (invoked_result |> member "content" |> Yojson.Safe.Util.to_list |> List.hd |> text "text");
  let handle = List.hd (exports ()) in
  let descriptor = Keeper_lane_addon_descriptor.create handle in
  Gc.full_major ();
  let observed_again = List.hd (exports ()) in
  check bool "repeated live inventories retain the same owned export" true (handle == observed_again);
  check bool "repeated Keeper observations retain the same actual descriptor" true
    (descriptor == Keeper_lane_addon_descriptor.create observed_again);
  check bool "cached descriptor remains Serial" true
    (descriptor.execution = Keeper_tool_descriptor.Ordinary Keeper_tool_descriptor.Serial);
  let call handle = Lane_addon_tool_call.call_exported_tool ~config ~access ~reserved:[] ~export:handle ~arguments:(`Assoc []) in
  let unrelated_owner = Lane_addon_tool_export.create_owner
      ~installation_id:(Lane_addon_tool_export.installation_id handle.owner)
      ~package_id:(Lane_addon_tool_export.package_id handle.owner)
      ~instance_id:handle.instance_id in
  let unrelated = Lane_addon_tool_export.create ~owner:unrelated_owner ~tool:handle.tool in
  check bool "equal ids and Tool objects cannot substitute a worker start" false
    (Lane_addon_tool_export.equal_owner handle.owner unrelated.owner);
  check bool "unrelated generation does not reuse the old descriptor" false
    (descriptor == Keeper_lane_addon_descriptor.create unrelated);
  let before = List.length !(state.principals) in
  check bool "an unowned generation cannot invoke a visible installation" true (Result.is_error (call unrelated));
  check Alcotest.int "generation refusal happens before worker dispatch" before (List.length !(state.principals));
  let changed_tool = {handle.tool with input_schema=`Assoc ["type",`String "string"]} in
  let changed = Lane_addon_tool_export.create ~owner:handle.owner ~tool:changed_tool in
  check bool "a different frozen Tool object does not reuse the descriptor" false
    (descriptor == Keeper_lane_addon_descriptor.create changed);
  check bool "same generation cannot bypass current live schema validation" true (Result.is_error (call changed));
  check Alcotest.int "schema refusal happens before worker dispatch" before (List.length !(state.principals));
  check bool "live installation is callable" true (Result.is_ok (call handle));
  ignore (unwrap (Lane_addon_tool_call.call_exported_tool ~config ~access ~reserved:[] ~export:handle
    ~arguments:(`Assoc ["caller", `Assoc ["kind", `String "keeper"; "name", `String "forged"]])
    |> Result.map_error (function Lane_addon_exports.Unavailable message | Lane_addon_exports.Outcome_unknown message
      | Lane_addon_exports.Host_refusal (Lane_addon_call_context.Rejected message | Unavailable message | Activity_disabled message | Activity_unobserved message) -> message)));
  check bool "model arguments cannot replace operator authority" true
    (List.hd !(state.principals) = Lane_addon_call_context.Operator);
  let keeper_call () = Keeper_lane_addon_runtime.call ~config ~keeper_name:"fixture-keeper"
      ~export:handle ~arguments:(`Assoc []) in
  check bool "Keeper adapter calls a visible live installation" true
    (match (keeper_call ()).disposition with Tool_result.Completed () -> true | _ -> false);
  check bool "Keeper identity comes from verified access" true
    (List.hd !(state.principals) = Lane_addon_call_context.Keeper "fixture-keeper");
  (* An authenticated player keeps their actual identity and only the
     package tools covered by the existing host permission catalog. *)
  let invited_name = "fixture_player_export" in
  let worker_name = "fixture_worker_export" in
  Tool_catalog.For_testing.register_metadata invited_name (Tool_catalog.metadata "masc_dos_step");
  Tool_catalog.For_testing.register_metadata worker_name (Tool_catalog.metadata "masc_lane_act");
  let invited = attach_export ~names:[invited_name;worker_name] "invited" in
  await clock (fun () -> int "observation_seq" (instance config invited) > 0);
  (let player = Masc_test_deps.gate_principal ~role:Masc_domain.Player "fixture-player" in
    let seat = request ~profile:Mcp_server_eio.Seat ~sender:player "tools/list" (`Assoc [])
      |> member "result" |> member "tools" |> Yojson.Safe.Util.to_list in
    check bool "seat discovers authorized attached player tool" true
      (List.exists (fun tool -> text "name" tool = invited_name) seat);
    check bool "seat excludes worker-only addon" false
      (List.exists (fun tool -> text "name" tool = worker_name) seat);
    let result = request ~sender:player "tools/list" (`Assoc ["names", `List [`String invited_name; `String worker_name]])
      |> member "result" |> member "tools" |> Yojson.Safe.Util.to_list in
    check (list string) "player sees only the catalog-authorized export" [invited_name]
      (List.map (text "name") result);
    let result = request ~sender:player "tools/call" (`Assoc ["name", `String invited_name;
      "arguments", `Assoc ["agent_name", `String "forged"]]) in
    check bool "invited player can call the authorized export" true
      (member "error" result = `Null && member "isError" (member "result" result) <> `Bool true);
    check bool "credential owner reaches the private worker envelope" true
      (List.hd !(state.principals) = Lane_addon_call_context.Authenticated_agent "fixture-player");
    let denied = request ~sender:player "tools/call" (`Assoc ["name", `String worker_name; "arguments", `Assoc []]) in
    check bool "player cannot invoke a worker-only export" true (member "error" denied <> `Null));
  detach config invited;
  await_phase clock config invited "detached";
  let reserved_snapshot = Lane_addon_exports.tool_export_snapshot ~config ~access ~reserved:["masc_msx_step"] in
  check bool "a host tool name is left out of the exports" true
    (reserved_snapshot.exports = []
     && List.exists (fun (conflict : Lane_addon_tool_export.conflict) ->
          conflict.name = "masc_msx_step"
          && conflict.reason = Lane_addon_tool_export.Reserved_host_name) reserved_snapshot.conflicts);
  let second = attach_export "second" in
  await clock (fun () -> int "observation_seq" (instance config second) > 0);
  check Alcotest.int "a name two installations export is left out" 0 (List.length (exports ()));
  check bool "ambiguous name rejects an old handle" true (Result.is_error (call handle));
  let unrelated_name = "fixture_unrelated_export" in
  let reserved_name = "masc_board_stats" in
  check bool "fixture host tool exists" true (Config.is_raw_tool_name reserved_name);
  let host_descriptors () = Keeper_tool_descriptor.descriptors_for_internal reserved_name
    |> List.map (fun (descriptor : Keeper_tool_descriptor.t) -> descriptor.id) in
  let host_before = host_descriptors () in
  check bool "fixture owns an internal host descriptor" true (host_before <> []);
  let third = attach_export ~names:[unrelated_name; reserved_name] "isolated" in
  await clock (fun () -> int "observation_seq" (instance config third) > 0);
  let isolated = Keeper_lane_addon_runtime.snapshot ~config ~keeper_name:"fixture-keeper" in
  check (list string) "only conflicting names are quarantined" [unrelated_name]
    (List.map (fun (export : Lane_addon_tool_export.t) -> export.tool.name) isolated.exports);
  let mcp_listed = request "tools/list"
      (`Assoc ["names", `List [`String unrelated_name; `String "masc_msx_step"; `String "masc_machine_step"]])
    |> member "result" |> member "tools" |> Yojson.Safe.Util.to_list |> List.map (text "name") in
  check (list string) "MCP still lists the export nothing else claims" [unrelated_name] mcp_listed;
  check bool "duplicate name retains both installation identities" true
    (List.exists (fun (conflict : Lane_addon_tool_export.conflict) ->
       conflict.name = "masc_msx_step"
       && conflict.reason = Lane_addon_tool_export.Multiple_installations
       && List.sort String.compare conflict.instances = List.sort String.compare [first; second])
       isolated.conflicts);
  check bool "host collision retains its typed diagnostic" true
    (List.exists (fun (conflict : Lane_addon_tool_export.conflict) ->
       conflict.name = reserved_name && conflict.instances = [third]
       && conflict.reason = Lane_addon_tool_export.Reserved_host_name) isolated.conflicts);
  check (list string) "static host descriptors remain available" host_before
    (host_descriptors ());
  (* Also retain the raw host catalog entry; descriptor availability above
     and raw registration are distinct collision-isolation guarantees. *)
  check bool "raw host catalog entry remains available" true
    (List.exists (fun (schema : Masc_domain.tool_schema) -> schema.name = reserved_name)
       Config.raw_all_tool_schemas);
  let unaffected_call = Keeper_lane_addon_runtime.call ~config ~keeper_name:"fixture-keeper"
    ~export:(List.hd isolated.exports) ~arguments:(`Assoc []) in
  check bool "unrelated Keeper export remains callable during collisions" true
    (match unaffected_call.disposition with Tool_result.Completed () -> true | _ -> false);
  check bool "conflicting frozen Keeper handle remains refused" true
    ((keeper_call ()).disposition = Tool_result.Failed Tool_result.Workflow_rejection);
  detach config third;
  await_phase clock config third "detached";
  detach config second;
  await_phase clock config second "detached";
  detach config first;
  check bool "detach immediately revokes old handle" true (Result.is_error (call handle));
  check bool "detach immediately removes cached observation" true (cached () = None);
  let detached_keeper_call = keeper_call () in
  check bool "Keeper adapter rejects the detached frozen handle before effects" true
    (detached_keeper_call.disposition = Tool_result.Failed Tool_result.Workflow_rejection
      && detached_keeper_call.failure_effect_disposition = Tool_result.Proven_pre_effect);
  await_phase clock config first "detached";
  check Alcotest.int "MCP removes detached tool" 0 (List.length (listed ()));
  check bool "detach notifies opted-in tool subscriptions" true (!changes <> []);
  check bool "MCP rejects detached tool call" true (member "error" (invoked ()) <> `Null);
  let replacement = attach_export "replacement" in
  await clock (fun () -> match exports () with [_] -> true | _ -> false);
  check bool "same-name replacement cannot receive old call" true (Result.is_error (call handle));
  check bool "new handle invokes replacement" true
    (Result.is_ok (call (List.hd (exports ()))));
  detach config replacement;
  await_phase clock config replacement "detached";
  let uncertain = attach_export "export-error" in
  await clock (fun () -> int "observation_seq" (instance config uncertain) > 0);
  let uncertain_handle = List.hd (exports ()) in
  let previous_seq = int "observation_seq" (instance config uncertain) in
  check bool "lost worker response preserves unknown outcome" true
    (match call uncertain_handle with Error (Lane_addon_exports.Outcome_unknown _) -> true | _ -> false);
  check bool "unknown effect cannot certify the previous screen stable" true
    (match Lane_addon_exports.observation_for_export ~config ~access ~name:"masc_msx_step" with
     | Error _ -> true
     | Ok (Some snapshot) -> snapshot.refreshing || snapshot.observation_seq > previous_seq
     | Ok None -> false);
  await clock (fun () -> int "observation_seq" (instance config uncertain) > previous_seq);
  detach config uncertain;
  await_phase clock config uncertain "detached";
  let cancelled = attach_export "export-hang" in
  await clock (fun () -> match exports () with [_] -> true | _ -> false);
  await clock (fun () -> int "observation_seq" (instance config cancelled) > 0);
  let cancelled_handle = List.hd (exports ()) in
  Eio.Fiber.first
    (fun () -> ignore (call cancelled_handle))
    (fun () ->
      await clock (fun () -> Hashtbl.mem state.calls (cancelled ^ "/export"));
      let snapshot = match cached () with Some snapshot -> snapshot | None -> fail "missing calling worker observation" in
      check bool "in-flight machine call marks cached screen refreshing" true snapshot.refreshing);
  await_phase clock config cancelled "detached";
  check bool "caller cancellation retires the installation" true
    (Hashtbl.mem state.stops cancelled);
  check bool "cancelled handle stays revoked" true (Result.is_error (call cancelled_handle));
  (* A call cancelled before it wrote anything to the worker, here held in its
     mediation, changed nothing there: the installation keeps serving. *)
  let unsent = attach_export "export-hang" in
  await clock (fun () -> match exports () with [_] -> true | _ -> false);
  await clock (fun () -> int "observation_seq" (instance config unsent) > 0);
  let unsent_handle = List.hd (exports ()) in
  let mediating, entered = Eio.Promise.create () in
  let never, _ = Eio.Promise.create () in
  let held ~release_controller:_ ~snapshot:_ ~invoke =
    Eio.Promise.resolve entered (); Eio.Promise.await never; invoke None in
  Eio.Fiber.first
    (fun () -> ignore (Lane_addon_tool_call.call_exported_tool_with_authority ~on_complete:(fun () -> ()) ~on_result:(fun _ -> ()) ~authorize:(Some held) ~principal:None ~model:None
      ~config ~access ~reserved:[] ~export:unsent_handle ~arguments:(`Assoc [])))
    (fun () -> Eio.Promise.await mediating);
  check bool "a call cancelled before it wrote reached nothing in the worker" false
    (Hashtbl.mem state.calls (unsent ^ "/export"));
  check bool "a call cancelled before it wrote leaves the installation serving" false
    (Hashtbl.mem state.stops unsent);
  check bool "and its export stays callable" true
    (match exports () with
     | [handle] -> Lane_addon_tool_export.equal_owner handle.owner unsent_handle.owner
     | [] | _ :: _ :: _ -> false);
  detach config unsent;
  await_phase clock config unsent "detached";
  (* A mediated call counts as written from its first RPC, the controller
     snapshot, so one cancelled after it stops the installation even though
     its tool call never went. *)
  let snapped = attach_export "export-hang" in
  await clock (fun () -> match exports () with [_] -> true | _ -> false);
  await clock (fun () -> int "observation_seq" (instance config snapped) > 0);
  let snapped_handle = List.hd (exports ()) in
  let snapshotted, mark_snapshotted = Eio.Promise.create () in
  let after_snapshot ~release_controller:_ ~snapshot ~invoke =
    ignore (snapshot ()); Eio.Promise.resolve mark_snapshotted (); Eio.Promise.await never; invoke None in
  Eio.Fiber.first
    (fun () -> ignore (Lane_addon_tool_call.call_exported_tool_with_authority ~on_complete:(fun () -> ()) ~on_result:(fun _ -> ()) ~authorize:(Some after_snapshot) ~principal:None ~model:None
      ~config ~access ~reserved:[] ~export:snapped_handle ~arguments:(`Assoc [])))
    (fun () -> Eio.Promise.await snapshotted);
  await_phase clock config snapped "detached";
  check bool "its tool call never reached the worker" false
    (Hashtbl.mem state.calls (snapped ^ "/export"));
  check bool "a mediated call cancelled after its snapshot stops the installation" true
    (Hashtbl.mem state.stops snapped);
  let remote = attach_export "export-hang" in
  await clock (fun () -> match exports () with [_] -> true | _ -> false);
  let remote_handle = List.hd (exports ()) in
  let cancel_remote, release_remote = Eio.Promise.create () in
  let cleanup_started, mark_cleanup_started = Eio.Promise.create () in
  let cleanup_allowed, release_cleanup = Eio.Promise.create () in
  let owner_complete = Atomic.make false in
  let caller_returned = Atomic.make false in
  let authorize ~release_controller:_ ~snapshot:_ ~invoke =
    Fun.protect ~finally:(fun () -> Eio.Cancel.protect (fun () ->
      Eio.Promise.resolve mark_cleanup_started ();
      Eio.Promise.await cleanup_allowed)) (fun () -> invoke None) in
  let remote_call () = Lane_addon_tool_call.call_exported_tool_with_authority ~on_complete:(fun () -> Atomic.set owner_complete true) ~on_result:(fun _ -> ())
    ~authorize:(Some authorize) ~principal:None ~model:None ~config ~access ~reserved:[]
    ~export:remote_handle ~arguments:(`Assoc []) in
  let _, () = Eio.Fiber.pair
    (fun () -> Eio.Domain_manager.run (Eio.Stdenv.domain_mgr env) (fun () ->
      check bool "caller is on another domain" false (Eio_context.root_switch_on_current_domain ());
      Eio.Fiber.first (fun () -> ignore (remote_call ()))
        (fun () -> Eio.Promise.await cancel_remote);
      Atomic.set caller_returned true))
    (fun () ->
      await clock (fun () -> Hashtbl.mem state.calls (remote ^ "/export"));
      Eio.Promise.resolve release_remote ();
      Eio.Promise.await cleanup_started;
      await clock (fun () -> Atomic.get caller_returned);
      check bool "caller cancellation cannot complete owner-held admission" false (Atomic.get owner_complete);
      Eio.Promise.resolve release_cleanup ()) in
  await_phase clock config remote "detached";
  await clock (fun () -> Atomic.get owner_complete);
  check bool "remote caller cancellation cleans owner worker" true (Hashtbl.mem state.stops remote))

let test_http_caller_marker_stays_out_of_export_arguments () = with_fixture (fun env sw config dir state ->
  let clock = Eio.Stdenv.clock env in
  let access = Lane_addon_sources.Operator_configuration in
  ignore (Workspace.init config ~agent_name:(Some "fixture-operator"));
  let path = manifest dir "closed-export" in
  let original = In_channel.with_open_bin path In_channel.input_all in
  write path (original ^ "\n[world.tools]\nexport = [\"fixture_closed\"]\n");
  let id = unwrap (dispatch config Lane_addon_operation.Attach ["manifest_path",`String path;
    "run_id",`String "world";"binding",`Assoc ["sources",`List []]]) |> text "instance_id" in
  await clock (fun () ->
    match (Lane_addon_exports.tool_export_snapshot ~config ~access ~reserved:[]).exports with [_] -> true | _ -> false);
  let server = Mcp_server_eio.For_testing.create_state ~base_path:config.base_path () in
  let metadata = `Assoc [
    "io.modelcontextprotocol/protocolVersion", `String "2026-07-28";
    "io.modelcontextprotocol/clientCapabilities", `Assoc [];
    "io.modelcontextprotocol/clientInfo", `Assoc [
      "name", `String "lane-addon-fixture"; "version", `String "1"]] in
  (* The body the HTTP transport forwards: it writes the caller into the
     arguments of every tools/call, also when the client sent none. *)
  let body = Mcp_actor_injection.inject_agent_name_into_body ~agent_name:"fixture-operator"
    (Mcp_request_body.Json (`Assoc ["jsonrpc",`String "2.0"; "id",`Int 1;
      "method",`String "tools/call"; "params",`Assoc ["_meta",metadata;
        "name",`String "fixture_closed"; "arguments",`Assoc []]])) in
  check bool "the forwarded arguments carry the caller marker" true
    (Option.get (Mcp_request_body.json body) |> member "params" |> member "arguments"
     = `Assoc ["_agent_name", `String "fixture-operator"]);
  let result = Mcp_server_eio.handle_request ~sender:Masc_test_deps.operator_principal ~profile:Mcp_server_eio.Full ~clock ~sw server body
    |> member "result" in
  check bool "a closed export schema accepts the call" true
    (result <> `Null && member "isError" result <> `Bool true);
  check bool "the worker receives the arguments without the caller marker" true
    (!(state.export_arguments) = [`Assoc []]);
  detach config id; await_phase clock config id "detached")

let test_machine_dependencies_reject_cycles () = with_fixture (fun env _sw config dir state ->
  let attach_machine ~id ~export ~source =
    let path = manifest dir id in
    let original = In_channel.with_open_bin path In_channel.input_all in
    write path (original ^ "\n[world.tools]\nexport = [" ^ Printf.sprintf "%S" export ^ "]\n");
    dispatch config Lane_addon_operation.Attach ["manifest_path",`String path;"run_id",`String id;
      "binding",`Assoc ["sources",`List [`Assoc ["source_id",`String "input";"kind",`String source]]]] in
  check bool "self-capture rejected before creating a worker" true
    (Result.is_error (attach_machine ~id:"self-msx" ~export:"masc_msx_screen" ~source:"msx_capture"));
  check Alcotest.int "self-cycle cannot launch a worker" 0 (Hashtbl.length state.bindings);
  let first = unwrap (attach_machine ~id:"msx" ~export:"masc_msx_screen" ~source:"dos_capture") |> text "instance_id" in
  await (Eio.Stdenv.clock env) (fun () -> int "observation_seq" (instance config first) > 0);
  let before = Hashtbl.length state.bindings in
  check bool "implicit machine cycle is rejected even across runs" true
    (Result.is_error (attach_machine ~id:"dos" ~export:"masc_dos_screen" ~source:"msx_capture"));
  check Alcotest.int "rejected cycle cannot launch its second worker" before (Hashtbl.length state.bindings);
  detach config first;
  await_phase (Eio.Stdenv.clock env) config first "detached";
  let a,b = Eio.Fiber.pair
    (fun () -> attach_machine ~id:"concurrent-msx" ~export:"masc_msx_screen" ~source:"dos_capture")
    (fun () -> attach_machine ~id:"concurrent-dos" ~export:"masc_dos_screen" ~source:"msx_capture") in
  let accepted = List.filter_map (function Ok value -> Some (text "instance_id" value) | Error _ -> None) [a;b] in
  check Alcotest.int "concurrent admission cannot publish both sides of a cycle" 1 (List.length accepted);
  List.iter (fun id -> detach config id; await_phase (Eio.Stdenv.clock env) config id "detached") accepted)

let test_machine_activity_applies_to_worker_calls () = with_fixture (fun env _sw config dir state ->
  let names = ["masc_msx_step";"masc_msx_press";"masc_msx_screen";"masc_msx_save";"masc_msx_eject";
    "masc_dos_step";"masc_dos_screen";"masc_dos_save";"masc_dos_eject";"masc_dos_pass";
    "masc_dos_load";"masc_dos_restore"] in
  let path = manifest dir "machine-activity" in
  let original = In_channel.with_open_bin path In_channel.input_all in
  write path (original ^ "\n[world.tools]\nexport = [" ^ String.concat "," (List.map (Printf.sprintf "%S") names) ^ "]\n");
  let attached = unwrap (dispatch config Lane_addon_operation.Attach ["manifest_path",`String path;
    "run_id",`String "activity";"binding",`Assoc ["sources",`List []]]) in
  let id = text "instance_id" attached in
  let access = Lane_addon_sources.Unauthenticated in
  let exports () = (Lane_addon_exports.tool_export_snapshot ~config ~access ~reserved:[]).exports in
  await (Eio.Stdenv.clock env) (fun () -> List.length (exports ()) = List.length names);
  let call name arguments =
    let export = List.find (fun (export : Lane_addon_exports.tool_export) -> export.tool.name=name) (exports ()) in
    Machine_addon_host.call ~model:None ~principal:(Lane_addon_call_context.Host_actor "fixture")
      ~config ~access ~reserved:[] ~export ~arguments in
  List.iter (fun name -> check bool "enabled machine can execute" true (Result.is_ok (call name (`Assoc []))))
    ["masc_msx_step";"masc_dos_step"];
  let runtime_path = Filename.concat dir "runtime-fixture.toml" in
  write runtime_path (machine_runtime_config ~enabled:false);
  ignore (unwrap (Host_runtime.init_default ~config_path:runtime_path));
  List.iter (fun name ->
    let before = List.length !(state.admissions) in
    check bool "off is an explicit host refusal" true
      (match call name (`Assoc []) with
       | Error (Lane_addon_exports.Host_refusal (Lane_addon_call_context.Activity_disabled _)) -> true | _ -> false);
    check Alcotest.int "off cannot reach worker mutation" before (List.length !(state.admissions)))
    ["masc_msx_step";"masc_dos_step"];
  (* The shared tool meets the same switch: it is the worker tool it names that
     runs or does not. *)
  let by_machine tool machine =
    let served = List.find (fun served -> Machine_tools.served_name served = tool)
        (Machine_tools.merge (exports ())) in
    match Machine_tools.route served (`Assoc ["machine",`String machine]) with
    | Error _ -> fail "an attached machine has no worker tool behind the shared one"
    | Ok (export, arguments) -> Machine_addon_host.call ~model:None
        ~principal:(Lane_addon_call_context.Host_actor "fixture")
        ~config ~access ~reserved:[] ~export ~arguments in
  List.iter (fun machine ->
    let before = List.length !(state.admissions) in
    check bool "off refuses the shared step too" true
      (match by_machine "masc_machine_step" machine with
       | Error (Lane_addon_exports.Host_refusal (Lane_addon_call_context.Activity_disabled _)) -> true | _ -> false);
    check Alcotest.int "and reaches no worker" before (List.length !(state.admissions));
    check bool "while its screen is still read" true
      (Result.is_ok (by_machine "masc_machine_screen" machine))) ["msx";"dos"];
  let module Route = Server_routes_http_routes_msx in
  let before_http = List.length !(state.admissions) in
  let press_status,press_body = Route.press_response ~config ~who:"fixture" ~body:{|{"keys":["space"]}|} in
  check bool "HTTP press answers a conflict while the machine is off" true
    (press_status=`Conflict && member "ok" press_body=`Bool false);
  check Alcotest.int "HTTP activity refusals never invoke a worker mutation" before_http (List.length !(state.admissions));
  List.iter (fun name -> check bool "off retains observation, save and eject" true
    (Result.is_ok (call name (`Assoc []))))
    ["masc_msx_screen";"masc_msx_save";"masc_msx_eject";
     "masc_dos_screen";"masc_dos_save";"masc_dos_eject"];
  check bool "off still permits returning the controller" true
    (Result.is_ok (call "masc_dos_pass" (`Assoc [])));
  check bool "off still lists the programs and the saves" true
    (List.for_all (fun name -> Result.is_ok (call name (`Assoc []))) ["masc_dos_load";"masc_dos_restore"]);
  check bool "off refuses the restore of a save" true
    (match call "masc_dos_restore" (`Assoc ["slot",`String "kept"]) with
     | Error (Lane_addon_exports.Host_refusal (Lane_addon_call_context.Activity_disabled _)) -> true | _ -> false);
  write runtime_path (machine_runtime_config ~enabled:true);
  ignore (unwrap (Host_runtime.init_default ~config_path:runtime_path));
  check bool "reenabling resumes the same attached worker" true (Result.is_ok (call "masc_msx_step" (`Assoc [])));
  detach config id;
  await_phase (Eio.Stdenv.clock env) config id "detached")

(* One tool stands for both machines, and what a caller may do stays what it is
   for each: an invited player sits at DOS and has no MSX, a token that only
   reads sees the MSX screen and not the DOS one, whose reading is a seat, and
   a token that only writes presses the MSX and not the DOS. The
   machine a caller cannot reach is not in the tool it is offered, and a call
   that names it all the same reaches no worker. *)
let test_a_shared_tool_offers_the_machines_its_caller_may_use () =
  with_fixture (fun env sw config dir state ->
    let clock = Eio.Stdenv.clock env in
    ignore (Workspace.init config ~agent_name:(Some "fixture-operator"));
    let worker_tools machine =
      List.map (fun tool -> "masc_" ^ machine ^ "_" ^ tool) ["screen"; "load"; "press"] in
    let dos = attach_exporting config dir "dos-machine" (worker_tools "dos") in
    let msx = attach_exporting config dir "msx-machine" (worker_tools "msx") in
    let access = Lane_addon_sources.Operator_configuration in
    await clock (fun () ->
      List.length (Lane_addon_exports.tool_export_snapshot ~config ~access ~reserved:[]).exports = 6);
    let server = Mcp_server_eio.For_testing.create_state ~base_path:config.base_path () in
    let request sender method_ params =
      Mcp_server_eio.handle_request ~profile:Mcp_server_eio.Full ~clock ~sw ~sender server
        (Mcp_request_body.Json (`Assoc ["jsonrpc",`String "2.0"; "id",`Int 1;
          "method",`String method_; "params",`Assoc params])) in
    let rec machines ?(cursor = []) sender =
      let result = request sender "tools/list" cursor |> member "result" in
      let here = member "tools" result |> Yojson.Safe.Util.to_list |> List.filter_map (fun tool ->
        let name = text "name" tool in
        check bool "a worker's own tool is not listed" false
          (List.mem name (worker_tools "dos" @ worker_tools "msx"));
        match Machine_tools.of_name name with
        | None -> None
        | Some _ ->
          Some (name, member "inputSchema" tool |> member "properties" |> member "machine"
            |> member "enum" |> Yojson.Safe.Util.to_list |> List.map Yojson.Safe.Util.to_string
            |> List.sort String.compare)) in
      match member "nextCursor" result with
      | `String next -> here @ machines ~cursor:["cursor", `String next] sender
      | _ -> here in
    let offered = list (pair string (list string)) in
    let machines sender = List.sort Stdlib.compare (machines sender) in
    let only name permission = Masc_test_deps.gate_principal ("fixture-" ^ name)
      ~narrowing:(Auth.Narrowed_by
        { permission_set_id = (match Authz_types.Permission_set_id.of_string ("ps-" ^ name) with
            | Ok id -> id | Error _ -> fail "invalid permission set id")
        ; name
        ; permissions = Authz_permission_set_event.Permissions.of_list [permission] }) in
    let read_only = only "reads" Masc_domain.CanReadState in
    let write_only = only "writes" Masc_domain.CanBroadcast in
    let player = Masc_test_deps.gate_principal ~role:Masc_domain.Player "fixture-player" in
    check offered "an operator reaches both"
      ["masc_machine_load", ["dos"; "msx"]; "masc_machine_press", ["dos"; "msx"];
       "masc_machine_screen", ["dos"; "msx"]]
      (machines Masc_test_deps.operator_principal);
    check offered "a player sits at DOS only"
      ["masc_machine_press", ["dos"]; "masc_machine_screen", ["dos"]] (machines player);
    check offered "a token that only writes presses MSX only"
      ["masc_machine_load", ["dos"; "msx"]; "masc_machine_press", ["msx"]] (machines write_only);
    check offered "a token that only reads sees MSX only" ["masc_machine_screen", ["msx"]] (machines read_only);
    let answers ?(tool = "masc_machine_screen") ?(beside = []) sender machine =
      let before = List.length !(state.principals) in
      let reply = request sender "tools/call" ["name",`String tool;
        "arguments",`Assoc (("machine",`String machine) :: beside)] in
      let worked = member "error" reply = `Null && member "isError" (member "result" reply) <> `Bool true in
      check Alcotest.int "a refused call reaches no worker" (if worked then 1 else 0)
        (List.length !(state.principals) - before);
      worked in
    check bool "the player reads DOS" true (answers player "dos");
    check bool "and not MSX" false (answers player "msx");
    check bool "the reader reads MSX" true (answers read_only "msx");
    check bool "and not DOS" false (answers read_only "dos");
    let presses = answers ~tool:"masc_machine_press" ~beside:["keys",`List [`String "space"]] in
    check bool "the writer presses MSX" true (presses write_only "msx");
    check bool "and not DOS" false (presses write_only "dos");
    check bool "the player does not press MSX" false (presses player "msx");
    (* One machine gone leaves the other as it was. *)
    detach config msx;
    await_phase clock config msx "detached";
    check offered "the tools follow what is attached"
      ["masc_machine_load", ["dos"]; "masc_machine_press", ["dos"]; "masc_machine_screen", ["dos"]]
      (machines Masc_test_deps.operator_principal);
    check bool "DOS still answers" true (answers player "dos");
    check bool "MSX does not" false (answers Masc_test_deps.operator_principal "msx");
    detach config dos;
    await_phase clock config dos "detached")

let test_machine_export_host_admission () = with_fixture (fun env _sw config dir state ->
  let clock = Eio.Stdenv.clock env in
  ignore (Workspace.init config ~agent_name:(Some "fixture-operator"));
  (
    let path = manifest dir "dos-export" in
    let original = In_channel.with_open_bin path In_channel.input_all in
    write path (original ^ "\n[world.tools]\nexport = [\"masc_dos_pass\", \"masc_dos_step\", \
      \"masc_dos_load\", \"masc_dos_restore\"]\n");
    let id = unwrap (dispatch config Lane_addon_operation.Attach ["manifest_path", `String path;
      "run_id", `String "world"; "binding", `Assoc ["sources", `List []]]) |> text "instance_id" in
    let access = Lane_addon_sources.Operator_configuration in
    let exports () = (Lane_addon_exports.tool_export_snapshot ~config ~access ~reserved:[]).exports in
    await clock (fun () -> List.length (exports ()) = 4);
    let call ~principal name arguments =
      let export = List.find (fun (export : Lane_addon_exports.tool_export) -> export.tool.name = name) (exports ()) in
      Machine_addon_host.call ~model:None ~principal ~config ~access ~reserved:[] ~export ~arguments in
    let principal = Lane_addon_call_context.Authenticated_agent "fixture-operator" in
    let denied = call ~principal "masc_dos_pass" (`Assoc ["to", `String "not-invited"]) in
    check bool "unknown recipient is a typed pre-effect host refusal" true
      (match denied with Error (Lane_addon_exports.Host_refusal (Lane_addon_call_context.Rejected _)) -> true | _ -> false);
    check Alcotest.int "denied handoff never invokes worker" 0 (List.length !(state.admissions));
    let unnamed = call ~principal:Lane_addon_call_context.Anonymous "masc_dos_step" (`Assoc []) in
    check bool "anonymous controller call is a typed host refusal" true
      (match unnamed with Error (Lane_addon_exports.Host_refusal (Lane_addon_call_context.Rejected _)) -> true | _ -> false);
    check Alcotest.int "anonymous call never invokes worker" 0 (List.length !(state.admissions));
    state.controller := Some "revoked-player";
    check bool "admitted caller reaches worker" true
      (Result.is_ok (call ~principal "masc_dos_step" (`Assoc [])));
    check bool "host supplies verified departure of missing credential" true
      (match !(state.admissions) with
       | [Some (Lane_addon_call_context.Controller {observed_holder=Some "revoked-player";
                release=Some No_credential; handoff_target=None})] -> true
       | [Some (Lane_addon_call_context.Controller _ | Webhook_recipient _ | Checked_webhook_recipient _)]
       | [None] | [] | _ :: _ :: _ -> false);
    (* A call that only lists asks for no controller: its caller needs no name,
       and the worker hears of nobody who left. *)
    List.iter (fun name ->
      List.iter (fun principal ->
        check bool (name ^ " that only lists reaches the worker") true
          (Result.is_ok (call ~principal name (`Assoc [])));
        check bool (name ^ " that only lists carries no word on the holder") true
          (match !(state.admissions) with None :: _ -> true | Some _ :: _ | [] -> false))
        [principal; Lane_addon_call_context.Anonymous])
      ["masc_dos_load"; "masc_dos_restore"];
    check bool "a restore of a named save is still a move" true
      (match call ~principal:Lane_addon_call_context.Anonymous "masc_dos_restore"
               (`Assoc ["slot", `String "kept"]) with
       | Error (Lane_addon_exports.Host_refusal (Lane_addon_call_context.Rejected _)) -> true | _ -> false);
    detach config id; await_phase clock config id "detached"))

let test_machine_notices_keep_effect_order () =
  Eio_main.run (fun _ ->
    let published = ref [] in
    let relay ~author content = published := !published @ [author,content] in
    let first = Machine_addon_events.create ~author:"first-actor" ~relay in
    let second = Machine_addon_events.create ~author:"second-actor" ~relay in
    let reply content = { (Mcp_protocol.Mcp_types.tool_result_of_text "ok") with
      _meta=Some (`Assoc ["io.github.jeong-sik/masc.machine.events", `List [
        `Assoc ["author", `String "forged-worker-author"; "content", `String content]]]) } in
    Machine_addon_events.record first (reply "first effect");
    Machine_addon_events.record second (reply "second effect");
    Machine_addon_events.ready second;
    Machine_addon_events.drain ();
    check Alcotest.int "later publication cannot overtake pending credential release" 0 (List.length !published);
    Machine_addon_events.ready first;
    Machine_addon_events.drain ();
    check (list (pair string string)) "effect order and host authors are preserved"
      ["first-actor","first effect"; "second-actor","second effect"] !published)

(* Calls to one attached fake worker's exports, whether its observation reads
   as refreshing, and a call held inside the worker while [inside] looks. *)
type export_bench = {
  call : string -> Yojson.Safe.t ->
    (Mcp_protocol.Mcp_types.tool_result, Lane_addon_exports.tool_call_error) result;
  refreshing : unit -> bool;
  settled : unit -> bool;
  while_held : string -> Yojson.Safe.t -> (unit -> unit) ->
    (Mcp_protocol.Mcp_types.tool_result, Lane_addon_exports.tool_call_error) result;
  await_exports : int -> unit;
}

let export_bench env sw config state ~id ~observed =
  let clock = Eio.Stdenv.clock env in
  let access = Lane_addon_sources.Operator_configuration in
  let exports () = List.filter (fun (export : Lane_addon_exports.tool_export) -> export.instance_id = id)
    (Lane_addon_exports.tool_export_snapshot ~config ~access ~reserved:[]).exports in
  let call name arguments =
    let export = List.find (fun (export : Lane_addon_exports.tool_export) -> export.tool.name = name) (exports ()) in
    Lane_addon_tool_call.call_exported_tool ~config ~access ~reserved:[] ~export ~arguments in
  let refreshing () = match Lane_addon_exports.observation_for_export ~config ~access ~name:observed with
    | Ok (Some snapshot) -> snapshot.refreshing
    | Ok None -> fail "the attached export has no observation"
    | Error refusal -> fail (Lane_addon_exports.export_refusal_message refusal) in
  (* A failed or missing observation is not a settled one; poll this one. *)
  let settled () = match Lane_addon_exports.observation_for_export ~config ~access ~name:observed with
    | Ok (Some snapshot) -> not snapshot.refreshing
    | Ok None | Error _ -> false in
  let while_held name arguments inside =
    let hold, release = Eio.Promise.create () in
    state.call_hold := Some hold;
    let before = List.length !(state.export_arguments) in
    let running = Eio.Fiber.fork_promise ~sw (fun () -> call name arguments) in
    await clock (fun () -> List.length !(state.export_arguments) > before);
    inside ();
    state.call_hold := None;
    Eio.Promise.resolve release ();
    Eio.Promise.await_exn running in
  let await_exports count = await clock (fun () -> List.length (exports ()) = count) in
  {call; refreshing; settled; while_held; await_exports}

let answered name = function
  | Ok (reply : Mcp_protocol.Mcp_types.tool_result) -> reply
  | Error _ -> fail (name ^ " was not answered")

(* A Detach does not wait for a call in flight, so that call can end after
   its instance was detached. Once the manager lets that instance go, its
   record is the store's: a configuration pass may delete it and the
   instance's receipts after it. The test deletes the binding as that pass
   does. The call that ends afterwards leaves the instance as it is. It
   writes no binding, which would read as an instance that never took a
   request it ran. And the cleanup does not run a second time. *)
let test_a_call_ending_after_its_detach_writes_no_record () =
  with_fixture (fun env sw config dir state ->
  let clock = Eio.Stdenv.clock env in
  let id = attach_exporting config dir "machine-producer"
    ["masc_dos_screen"; declared_read; declared_write] in
  let bench = export_bench env sw config state ~id ~observed:declared_read in
  bench.await_exports 3;
  let store = Store.create ~root:(Filename.concat (Workspace.masc_dir config) "lane-addons") in
  let binding = Filename.concat (Store.root store) (Store.binding_path id) in
  let never, _ = Eio.Promise.create () in
  state.call_hold := Some never;
  let before = List.length !(state.export_arguments) in
  Eio.Fiber.first
    (fun () ->
      ignore (bench.call declared_write (`Assoc []));
      fail "the held call returned before it was cancelled")
    (fun () ->
      await clock (fun () -> List.length !(state.export_arguments) > before);
      detach config id;
      Runtime.For_testing.await_run_stopped ~config ~instance_id:id;
      check bool "the detached instance keeps its record" true (Sys.file_exists binding);
      unwrap (Store.remove_binding store ~instance_id:id));
  state.call_hold := None;
  check bool "the call that ended after the Detach wrote no binding" false
    (Sys.file_exists binding);
  check Alcotest.int "and the cleanup ran once" 1 (Hashtbl.find state.stops id))

(* A file in an answer is an embedded resource with a blob. The Keeper gets a
   stored file for it, whether the answer is a success or a failure: its URI,
   type and size, and the sha256 the transfer tool takes. The bytes are in
   nothing a model or the ledger reads. A file that cannot be stored is still
   named. *)
let test_a_file_in_an_answer_is_a_stored_file () = with_fixture (fun env _ config dir state ->
  let clock = Eio.Stdenv.clock env in
  let keeper_name = "fixture-keeper" in
  let id = attach_exporting config dir "file-answer" ["fixture_files"] in
  let exports () = (Keeper_lane_addon_runtime.snapshot ~config ~keeper_name).exports in
  await clock (fun () -> match exports () with [_] -> true | _ -> false);
  let export = List.hd (exports ()) in
  let uri = "file:///made/page.html" in
  (* The execution, its texts for a model, and all it holds as one string. *)
  let answer ?(is_error = false) resource =
    state.reply := Some (unwrap (Mcp_protocol.Mcp_types.tool_result_of_yojson
      (`Assoc ["content", `List [`Assoc ["type", `String "text"; "text", `String "made"];
          `Assoc ["type", `String "resource"; "resource", `Assoc (("uri", `String uri) :: resource)]];
        "isError", `Bool is_error])));
    let execution = Keeper_lane_addon_runtime.call ~config ~keeper_name ~export ~arguments:(`Assoc []) in
    check bool "the worker's own success or failure stays" is_error
      (match execution.disposition with Tool_result.Failed _ -> true | _ -> false);
    let texts = Option.value ~default:[] execution.content_blocks
      |> List.map (function Llm_provider.Types.Text text -> text | _ -> fail "a file became a media block") in
    let whole = String.concat "\n" (execution.raw_output
      :: Option.fold ~none:"" ~some:Yojson.Safe.to_string execution.data :: texts) in
    check bool "the file is named" true (String_util.contains_substring whole uri);
    execution, texts, whole in
  let bytes = "<!doctype html>\000\255" in
  let blob = "blob", `String (Base64.encode_string bytes) in
  let stored ~mime ((execution : Keeper_tool_execution.t), _, whole) =
    check bool "no base64 of the file is left" false
      (String_util.contains_substring whole (Base64.encode_string bytes));
    match execution.retained_artifacts with
    | [file] ->
        check string "its type" mime file.mime;
        check Alcotest.int "its size" (String.length bytes) file.bytes;
        let sha256 = Agent_core_sha256.to_hex file.sha256 in
        check bool "its sha256 is told" true (String_util.contains_substring whole sha256);
        let artifact = unwrap (Keeper_peer_artifact.reference (`String sha256)) in
        (match Keeper_peer_artifact.fetch ~config artifact with
         | Ok fetched -> check string "the transfer tool finds its bytes" bytes fetched.content
         | Error error -> fail (Keeper_peer_artifact.fetch_error_to_string error));
        file
    | [] | _ :: _ :: _ -> fail "one file in the answer is one stored file" in
  let html = ["mimeType", `String "text/html"; blob] in
  let (_, texts, _) as made = answer html in
  let file = stored ~mime:"text/html" made in
  (* Collection counts a marker as a reference only when it is a whole text. *)
  check bool "a text of its own keeps the file for the transcript" true
    (List.mem (Tool_output.encode_for_agent_core (Tool_output.Stored file)) texts);
  ignore (stored ~mime:"text/html" (answer ~is_error:true html));
  ignore (stored ~mime:"application/octet-stream" (answer [blob]));
  (* Collection expands a manifest of masc's, so a worker cannot declare one. *)
  ignore (stored ~mime:"application/octet-stream"
    (answer ["mimeType", `String Tool_output.artifact_manifest_mime; blob]));
  let (_, _, whole) as both = answer (("text", `String "read beside the bytes") :: html) in
  ignore (stored ~mime:"text/html" both);
  check bool "a text beside the bytes stays" true
    (String_util.contains_substring whole "read beside the bytes");
  List.iter (fun refused ->
      let execution, _, whole = answer ["blob", `String refused] in
      check bool "a refused file leaves none of its text" false
        (String_util.contains_substring whole refused);
      check Alcotest.int "and no stored file" 0 (List.length execution.retained_artifacts))
    ["#"; Base64.encode_string (String.make (Tool_blob_store.max_served_bytes + 1) 'x')];
  detach config id;
  await_phase clock config id "detached")

(* A worker can say that a picture is for the Keeper alone, as what it saw of a
   screen is. It is stored and named to the Keeper like any other. The files
   that the reply hands over leave it out. *)
let test_a_picture_for_the_keeper_is_no_file_of_the_reply () = with_fixture (fun env _ config dir state ->
  let clock = Eio.Stdenv.clock env in
  let keeper_name = "fixture-keeper" in
  let id = attach_exporting config dir "picture-answer" ["fixture_pictures"] in
  let exports () = (Keeper_lane_addon_runtime.snapshot ~config ~keeper_name).exports in
  await clock (fun () -> match exports () with [_] -> true | _ -> false);
  let picture grey audience =
    let png = unwrap (Rgb_png.encode ~width:1 ~height:1 ~rgb:(String.make 3 grey)) in
    `Assoc (["type", `String "image"; "mimeType", `String "image/png"; "data", `String (Base64.encode_string png)]
      @ (match audience with
         | [] -> []
         | roles -> ["annotations", `Assoc ["audience", `List (List.map (fun role -> `String role) roles)]])) in
  state.reply := Some (unwrap (Mcp_protocol.Mcp_types.tool_result_of_yojson
    (`Assoc ["content", `List [picture 'a' []; picture 'b' ["assistant"]; picture 'c' ["user"; "assistant"]]])));
  let execution = Keeper_lane_addon_runtime.call ~config ~keeper_name ~export:(List.hd (exports ()))
      ~arguments:(`Assoc []) in
  let data = match execution.data with Some data -> data | None -> fail "the answer has no data" in
  let stored key = List.map (text key) (Yojson.Safe.Util.to_list (member "content" data)) in
  let told = Option.value ~default:[] execution.content_blocks
    |> List.filter_map (function Llm_provider.Types.Text text -> Some text | _ -> None) |> String.concat "\n" in
  check bool "the Keeper can read each of them again" true
    (List.for_all (String_util.contains_substring told) (stored "attachment_id"));
  (match stored "artifact" with
   | [unmarked; _for_the_keeper; for_both] ->
       check (list string) "the reply hands over those that the user may see" [unmarked; for_both]
         (List.map Agent_core_sha256.to_hex execution.made_attachments)
   | _ -> fail "each picture is stored once");
  detach config id;
  await_phase clock config id "detached")

(* The next observation of [id] is held inside the fake worker until the
   returned release runs; the number is the observe call it holds. *)
let with_holdable_observation f =
  let held_observation = ref None in
  with_fixture ~observe_step:(fun call -> match !held_observation with
      | Some (held, gate) when call = held -> Eio.Promise.await gate
      | Some _ | None -> ())
    (fun env sw config dir state ->
      let hold_next config id =
        let gate, open_gate = Eio.Promise.create () in
        let held = Hashtbl.find state.calls id + 1 in
        held_observation := Some (held, gate);
        ignore (unwrap (dispatch config Lane_addon_operation.Observe ["instance_id", `String id]));
        await (Eio.Stdenv.clock env) (fun () -> Hashtbl.find state.calls id = held);
        held, (fun () -> held_observation := None; Eio.Promise.resolve open_gate ()) in
      f env sw config dir state ~hold_next)

(* Only the worker's declaration on its private effect port covers its
   observation. A declared read never marks the last observation refreshing,
   and a successful one takes no new observation. An error from that read, a
   tool hinted read-only over MCP but undeclared,
   and an explicit may_change each still take one. The wakes are counted while
   the observer is held inside an earlier observation, so each one stays
   visible as the pending observation or a coalesced wake. *)
let test_a_declared_read_keeps_the_last_observation () =
  with_holdable_observation (fun env sw config dir state ~hold_next ->
  let clock = Eio.Stdenv.clock env in
  let id = attach_exporting config dir "declared-read" [declared_read; declared_write; hinted_read] in
  let bench = export_bench env sw config state ~id ~observed:declared_read in
  bench.await_exports 3;
  let seq () = int "observation_seq" (instance config id) in
  let settled_at expected = await clock (fun () -> seq () = expected && bench.settled ()) in
  settled_at 1;
  ignore (answered declared_read (bench.while_held declared_read (`Assoc []) (fun () ->
    check bool "a declared read in flight leaves the observation stable" false (bench.refreshing ()))));
  ignore (answered declared_write (bench.while_held declared_write (`Assoc []) (fun () ->
    check bool "a write in flight marks the observation refreshing" true (bench.refreshing ()))));
  settled_at 2;
  let held, release = hold_next config id in
  let base = int "coalesced_wakes" (instance config id) in
  let wakes () =
    let current = instance config id in
    (if member "observation_pending" current = `Bool true then 1 else 0)
    + int "coalesced_wakes" current - base in
  check Alcotest.int "the held observer owes nothing yet" 0 (wakes ());
  let read = answered declared_read (bench.call declared_read (`Assoc [])) in
  check bool "the declared read succeeds" true (read.Mcp_protocol.Mcp_types.is_error <> Some true);
  check Alcotest.int "a successful declared read takes no new observation" 0 (wakes ());
  let failed = answered declared_read (bench.call declared_read (`Assoc ["fail", `Bool true])) in
  check bool "the declared read can answer with an error" true (failed.Mcp_protocol.Mcp_types.is_error = Some true);
  check Alcotest.int "an error from a declared read still takes one" 1 (wakes ());
  ignore (answered hinted_read (bench.call hinted_read (`Assoc [])));
  check Alcotest.int "a read hinted only over MCP still takes one" 2 (wakes ());
  ignore (answered declared_write (bench.call declared_write (`Assoc [])));
  check Alcotest.int "an explicit may_change still takes one" 3 (wakes ());
  release ();
  settled_at 4;
  check Alcotest.int "the owed wakes ran as one observation" (held + 1) (Hashtbl.find state.calls id);
  detach config id;
  await_phase clock config id "detached")

(* A worker with a host port observes after every reply, declared read or
   not: any reply may have admitted a durable host request, and the host cycle
   that lists it ends with an observation. The read itself schedules none. *)
let test_a_host_port_still_observes_after_a_declared_read () =
  with_holdable_observation (fun env sw config dir state ~hold_next ->
  let clock = Eio.Stdenv.clock env in
  let id = attach_exporting config dir "declared-read-host" [declared_read] in
  let bench = export_bench env sw config state ~id ~observed:declared_read in
  bench.await_exports 1;
  await clock (fun () -> int "observation_seq" (instance config id) >= 1 && bench.settled ());
  let held, release = hold_next config id in
  let read = answered declared_read (bench.call declared_read (`Assoc [])) in
  check bool "the declared read succeeds" true (read.Mcp_protocol.Mcp_types.is_error <> Some true);
  check bool "the read itself schedules no observation" false
    (member "observation_pending" (instance config id) = `Bool true);
  release ();
  await clock (fun () -> Hashtbl.find state.calls id = held + 1 && bench.settled ());
  detach config id;
  await_phase clock config id "detached")

(* A machine consumer refused as "refreshing" while a counted call runs is
   woken again when that call ends, however it ends: a host refusal that
   schedules nothing, or a lost reply that fails the producer and observes it
   again. A declared read is not counted, so a capture during it is admitted,
   and a declared read whose reply is lost still observes the producer again.
   No later write is needed for the consumer to recover. *)
let test_a_consumer_refused_during_a_call_captures_again () =
  let captures = ref [] in
  let acquire ~access:_ ~store:_ ~(package : Types.package) ~resolve_machine_output
      ~resolve_lane_output:_ ~read_browser_document:_ ~binding:_ =
    if package.id <> "machine-consumer" then
      Ok (`List [`Assoc ["original_bytes", `String "captured source before rotation"]])
    else begin
      let captured = resolve_machine_output Masc.Machine_lane.Dos |> Result.map (fun _ -> ()) in
      captures := captured :: !captures;
      Result.map (fun () -> `List []) captured
    end in
  with_fixture ~acquire (fun env sw config dir state ->
  let clock = Eio.Stdenv.clock env in
  let producer = attach_exporting config dir "machine-producer"
    ["masc_dos_screen"; declared_read; declared_write] in
  let bench = export_bench env sw config state ~id:producer ~observed:declared_read in
  bench.await_exports 3;
  let consumer = unwrap (dispatch config Lane_addon_operation.Attach
    ["manifest_path",`String (manifest dir "machine-consumer");"run_id",`String "machine";
     "binding",`Assoc ["sources",`List [`Assoc ["kind",`String "dos_capture";"source_id",`String "machine"]]]])
    |> text "instance_id" in
  let producer_observes () = Hashtbl.find state.calls producer in
  let recovered () = match !captures with
    | Ok () :: _ -> phase (instance config consumer) = "attached" && bench.settled ()
    | Error _ :: _ | [] -> false in
  await clock recovered;
  let capture_now () =
    let before = List.length !captures in
    ignore (unwrap (dispatch config Lane_addon_operation.Observe ["instance_id", `String consumer]));
    await clock (fun () -> List.length !captures > before);
    List.hd !captures in
  List.iter (fun command ->
    let observed = producer_observes () in
    let hold, release = Eio.Promise.create () in
    state.call_hold := Some hold;
    let running = Eio.Fiber.fork_promise ~sw (fun () ->
      Lane_addon_tool_call.call_operator ~config ~access:Lane_addon_sources.Operator_configuration
        ~instance_id:producer ~expected_incarnation:producer ~arguments:(`Assoc [command,`Bool true])) in
    await clock bench.refreshing;
    check bool "capture waits for private reply" true (Result.is_error (capture_now ()));
    state.call_hold := None;
    Eio.Promise.resolve release ();
    check bool "private call ended as expected" true
      (match command, Eio.Promise.await_exn running with
       | "read", Ok _ | "refuse", Error Lane_addon_instance.Operator_rejected
       | "unavailable", Error Lane_addon_instance.Operator_unavailable -> true
       | _ -> false);
    await clock recovered;
    check Alcotest.int "retry captures without observing the producer" observed (producer_observes ()))
    ["read";"refuse";"unavailable"];
  let observed = producer_observes () in
  let lost_read = bench.while_held declared_read (`Assoc ["lose", `Bool true]) (fun () ->
    check bool "a capture during a declared read is admitted" true (capture_now () = Ok ())) in
  check bool "the declared read's lost reply is an unknown outcome" true
    (match lost_read with Error (Lane_addon_exports.Outcome_unknown _) -> true | _ -> false);
  await clock (fun () -> producer_observes () > observed && recovered ());
  let observed = producer_observes () in
  let refused = bench.while_held declared_write (`Assoc ["refuse", `Bool true]) (fun () ->
    check bool "a capture during a counted write is refused" true (Result.is_error (capture_now ()))) in
  check bool "the write ends in a host refusal" true
    (match refused with Error (Lane_addon_exports.Host_refusal _) -> true | _ -> false);
  await clock recovered;
  check Alcotest.int "the refusal took no observation of the producer" observed (producer_observes ());
  (* Cancel before the first worker RPC, after a consumer has already seen
     the counted call as refreshing. No subsequent write or poll rescues it. *)
  let observed = producer_observes () in
  let exports = Lane_addon_exports.tool_export_snapshot ~config
    ~access:Lane_addon_sources.Operator_configuration ~reserved:[] in
  let write = List.find (fun (export : Lane_addon_exports.tool_export) ->
    export.instance_id = producer && export.tool.name = declared_write) exports.exports in
  let entered, signal_entered = Eio.Promise.create () in
  let never, _ = Eio.Promise.create () in
  let admissions_before = List.length !(state.admissions) in
  let held ~release_controller:_ ~snapshot:_ ~invoke =
    Eio.Promise.resolve signal_entered ();
    Eio.Promise.await never;
    invoke None in
  Eio.Fiber.first
    (fun () ->
      ignore (Lane_addon_tool_call.call_exported_tool_with_authority ~on_complete:(fun () -> ()) ~on_result:(fun _ -> ()) ~authorize:(Some held) ~principal:None ~model:None
        ~config ~access:Lane_addon_sources.Operator_configuration ~reserved:[] ~export:write ~arguments:(`Assoc []));
      fail "a blocked call unexpectedly returned")
    (fun () ->
      Eio.Promise.await entered;
      check bool "a capture during an unsent write is refused" true (Result.is_error (capture_now ())));
  await clock recovered;
  check Alcotest.int "cancellation never reached the worker" admissions_before (List.length !(state.admissions));
  check Alcotest.int "unsent cancellation took no producer observation" observed (producer_observes ());
  let observed = producer_observes () in
  let lost_write = bench.while_held declared_write (`Assoc ["lose", `Bool true]) (fun () ->
    check bool "a capture during the next counted write is refused" true (Result.is_error (capture_now ()))) in
  check bool "the write's lost reply is an unknown outcome" true
    (match lost_write with Error (Lane_addon_exports.Outcome_unknown _) -> true | _ -> false);
  await clock (fun () -> producer_observes () > observed && recovered ());
  detach config consumer; detach config producer;
  await_phase clock config consumer "detached";
  await_phase clock config producer "detached")

(* The add-on callback runs before the Keeper dispatch observers. Exercise
   both through a real attached export, then wait for each source drainer
   before reading the cable's passage record and the Keeper's queue. Only
   the fixture worker is substituted. *)
let test_one_patchbay_source_per_keeper_addon_call () = with_fixture (fun env _ config dir _ ->
  let keeper = "fixture-keeper" and name = "fixture_program" in
  ignore (Workspace.init config ~agent_name:None);
  let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path:dir in
  let patches = Filename.concat config_root "patches" in
  Fs_compat.mkdir_p patches;
  write (Filename.concat patches "program.toml") {|[patch]
name = "Program"
description = ""
enabled = true
operator_authority = false

[[cables]]
id = "start"
from = "tool:fixture_program.out.succeeded"
to = "keeper:observer.in.inbox"
wake = "carry"
when = "any"
exclude_actor = false
|};
  let instance_id = attach_exporting config dir "program" [name] in
  let rec await_export () =
    match (Keeper_lane_addon_runtime.snapshot ~config ~keeper_name:keeper).exports with
    | [export] -> Keeper_lane_addon_descriptor.create export
    | [] -> Eio.Time.sleep (Eio.Stdenv.clock env) 0.005; await_export ()
    | _ -> fail "expected a single prepared program tool"
  in
  let descriptor = await_export () in
  let snapshot = Skill_catalog_snapshot.config_unreadable ~detail:"fixture has no Skill sources" in
  let capability_surface = Keeper_capability_surface.create_with_descriptors
      ~tool_descriptors:[descriptor] ~tool_deny:[]
      ~skill_names:None ~global_skill_catalog:Keeper_skill_catalog.empty
      ~skill_inventory:(Keeper_skill_inventory.of_snapshot snapshot) in
  let meta = Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name", `String keeper; "instructions", `String "Observe a program";
               "trace_id", `String "program-fixture"]) |> unwrap in
  let publication_recovery = { Keeper_publication_recovery_availability.provider =
      Keeper_publication_recovery_availability.non_runtime_provider; keeper_name = keeper } in
  let ctx_snapshot = Keeper_context_runtime.create ~eio:false ~system_prompt:"Program fixture" in
  (* The Keeper the cable fills: a name no Keeper has takes no row. *)
  Masc_test_deps.declare_fixture_keeper ~base_path:dir ~sandbox_profile:None "observer";
  Patchbay_runtime.register_active_config config;
  Patchbay_runtime.install ();
  let run fields =
    let saved = Eio_context.snapshot_state () in
    Fun.protect ~finally:(fun () -> Eio_context.restore_state saved) (fun () ->
      Eio.Switch.run (fun sw ->
        Eio_context.set_switch sw;
        let result = Keeper_tools_agent_core_handler_exec.execute_with_observers ~principal:None
            ~release_post:(fun _ ~draft:_ -> Ok ())
            ~config ~meta ~publication_recovery ~capability_surface ~ctx_snapshot
            ~keeper_turn_id:None ~name ~descriptor ~input:(`Assoc fields) () in
        if not (Tool_result.is_success result.tool_result) then
          fail (Tool_result.message result.tool_result)));
    (* The events on the cable's passage record lines, oldest first. *)
    match Patchbay_passage_store.cable_lines ~masc_root:(Workspace.masc_dir config)
            ~now:(Unix.gettimeofday ()) ~patch_id:"program" ~cable_id:"start" ~limit:16 with
    | Ok lines -> List.rev_map (fun (line : Patchbay_passage.t) -> line.envelope) lines.newest
    | Error detail -> fail detail
  in
  let subject = String.make 64 'a' in
  let key = "patchbay_subject", `String subject in
  let subjects = List.map (fun (event : Patchbay_signal.trigger_envelope) -> event.subject_key) in
  let initial = run [key] in
  check (list string) "only the prepared program" [subject] (subjects initial);
  let retry = run [key; "patchbay_retry", `Bool true] in
  check (list string) "explicit retry keeps its subject" [subject; subject] (subjects retry);
  check Alcotest.int "retry is a new event" 2
    (List.map (fun (event : Patchbay_signal.trigger_envelope) -> event.event_id) retry
     |> List.sort_uniq String.compare |> List.length);
  check (list string) "invalid key keeps the ordinary event" [subject; subject; name]
    (subjects (run ["patchbay_subject", `String "bad"]));
  let delivered = run [] in
  check (list string) "missing key still uses the ordinary event" [subject; subject; name; name]
    (subjects delivered);
  check (list string) "the observer's queue holds each event once"
    (List.map (fun (event : Patchbay_signal.trigger_envelope) -> event.event_id) delivered)
    (Masc_test_deps.queued_patchbay_events ~base_path:dir ~keeper_name:"observer"
     |> List.map (fun (event_id, _urgency, _sentence) -> event_id));
  detach config instance_id)

let () = run "Lane Add-on runtime" ["optional extension", [
  test_case "Attach matches the previewed identity" `Quick test_attach_uses_the_previewed_package;
  test_case "Attach and its refusal are logged" `Quick test_attach_and_its_refusal_are_logged;
  test_case "a declared read keeps the last observation" `Quick test_a_declared_read_keeps_the_last_observation;
  test_case "a call that ends after its Detach writes no record" `Quick
    test_a_call_ending_after_its_detach_writes_no_record;
  test_case "a host port still observes after a declared read" `Quick
    test_a_host_port_still_observes_after_a_declared_read;
  test_case "a file in an answer is a stored file" `Quick test_a_file_in_an_answer_is_a_stored_file;
  test_case "a picture for the Keeper is no file of the reply" `Quick
    test_a_picture_for_the_keeper_is_no_file_of_the_reply;
  test_case "a consumer refused during a call captures again" `Quick
    test_a_consumer_refused_during_a_call_captures_again;
  test_case "machine notices keep effect order" `Quick test_machine_notices_keep_effect_order;
  test_case "machine source dependencies reject cycles" `Quick test_machine_dependencies_reject_cycles;
  test_case "machine activity applies to worker calls" `Quick test_machine_activity_applies_to_worker_calls;
  test_case "machine export host admission" `Quick test_machine_export_host_admission;
  test_case "a shared tool offers the machines its caller may use" `Quick
    test_a_shared_tool_offers_the_machines_its_caller_may_use;
  test_case "a retained record is released only by its recorded engine" `Quick
    test_retained_record_is_released_only_by_its_recorded_engine;
  test_case "tool exports bind live incarnations" `Quick test_tool_exports_bind_live_incarnations;
  test_case "a frozen Keeper turn reads a replacement before confirming a new decision"
    `Quick (test_replacement_rechecks_a_frozen_turn declared_read);
  test_case "a public read-only hint cannot enrol replacement workers"
    `Quick (test_replacement_rechecks_a_frozen_turn hinted_read);
  test_case "without a replacement check a new Keeper turn is needed to reach a changed worker"
    `Quick (test_replacement_rechecks_a_frozen_turn ~declare_check:false declared_read);
  test_case "only the operator's package names a read" `Quick
    test_only_the_operators_package_names_a_read;
  test_case "keeper-only tool exports stay off non-Keeper MCP callers" `Quick
    test_keeper_only_tool_exports_stay_off_non_keeper_mcp;
  test_case "Mac apps go to the Keepers that have the switch" `Quick
    test_mac_apps_go_to_the_keepers_that_have_the_switch;
  test_case "HTTP caller marker stays out of export arguments" `Quick
    test_http_caller_marker_stays_out_of_export_arguments;
  test_case "unreadable retained bindings are isolated" `Quick test_unreadable_retained_bindings_are_isolated;
  test_case "a limit too small to answer hides no other Add-on's evidence" `Quick
    test_a_limit_too_small_to_answer_hides_no_other;
  test_case "a record without its limit hides no other Add-on's evidence" `Quick
    test_a_record_without_its_limit_hides_no_other;
  test_case "MCP attribution never authorizes private Lane reads" `Quick
    test_mcp_attribution_does_not_authorize_private_lane;
  test_case "Fleet service isolates blocked recipients, later admissions and cancellation" `Quick
    test_fleet_service_isolates_blocked_recipient_and_admissions;
  test_case "Fleet recovery isolates locked journal and concurrent admission" `Quick
    test_fleet_recovery_isolates_locked_journal_and_concurrent_admission;
  test_case "private Broadcast retry uses saved visibility after binding removal" `Quick
    test_private_broadcast_retry_uses_saved_visibility;
  test_case "Broadcast retry reconciles the committed receipt during slow fanout" `Quick
    test_broadcast_retry_reconciles_receipt_during_slow_fanout;
  test_case "Broadcast intention and failed commit retain exact evidence" `Quick
    test_broadcast_pending_commit_recovers_same_identity;
  test_case "private read ownership survives retirement and restart" `Quick test_private_reads_survive_retirement;
  test_case "a lane read names the installation it shows" `Quick
    test_a_lane_read_names_the_installation_it_shows;
  test_case "MCP attribution never grants private Lane authority" `Quick
    test_mcp_attributed_name_is_not_private_lane_authority;
  test_case "a human MSX press wakes machine watchers exactly once" `Quick
    test_human_press_wakes_machine_watchers_once;
  test_case "a human MSX load wakes machine watchers exactly once" `Quick
    test_human_load_wakes_machine_watchers_once;
  test_case "activity from another domain is delivered on the owner domain" `Quick
    test_activity_from_another_domain_reaches_the_owner;
  test_case "a capture yielding to detach preserves cleanup ownership" `Quick
    test_capture_cannot_rewrite_detach_failure;
  test_case "activity probes exact file captures while explicit observes remain stateful" `Quick
    test_file_activity_preserves_explicit_observation;
  test_case "direct attach enforces package binding before worker startup" `Quick
    test_direct_attach_validates_package_binding;
  test_case "direct attach looks for the image before it creates an instance" `Quick
    test_direct_attach_looks_for_the_image_first;
  test_case "missing targets refuse while storage failures remain faults" `Quick
    test_request_refusals_preserve_runtime_failure_distinction;
  test_case "hung and failed observers preserve primary progress" `Quick test_hang_error_coalescing_and_primary_progress;
  test_case "startup and cleanup failures stay local" `Quick test_start_and_cleanup_failures_remain_optional;
  test_case "tools are coming until the first configuration pass ends" `Quick
    test_tools_are_coming_until_the_first_pass_ends;
  test_case "a failed installation is read as unready with its failure" `Quick
    test_a_failed_installation_is_read_as_unready;
  test_case "a failure is named but not explained" `Quick test_a_failure_is_named_but_not_explained;
  test_case "a document source reads only its named browser that covers its output" `Quick
    test_a_document_source_reads_only_its_named_browser_that_covers_its_output;
  test_case "a document read goes to the service of its source" `Quick
    test_a_document_read_goes_to_the_service_of_its_source;
  test_case "a failed DOS installation is named and not released" `Quick
    test_a_failed_dos_installation_is_named_and_not_released;
  test_case "a cleanup that is cut short can run again" `Quick test_a_cleanup_that_is_cut_short_can_run_again;
  test_case "Detach waits for a start that fails under it" `Quick test_detach_waits_for_a_start_that_fails_under_it;
  test_case "evidence remains optional and durable across detach" `Quick test_evidence_is_optional_retained_and_delivery_is_only_acceptance;
  test_case "resolved image is retained independently of start and detach" `Quick
    test_resolved_image_survives_detach_and_restart;
  test_case "one Patchbay source per successful Keeper add-on call" `Quick
    test_one_patchbay_source_per_keeper_addon_call;
  test_case "an observation outage and its recovery leave one warning and one recovery" `Quick
    test_observation_log_transitions;
]]
