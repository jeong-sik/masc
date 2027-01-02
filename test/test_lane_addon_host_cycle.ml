(** The host request cycle of a declared installation (RFC operator-quiz
    §4.4): TOML declaration, reconcile, the instance fiber, retention and the
    registry subscription are real. Only the worker and the exact runner are
    replaced. *)
open Alcotest
open Masc
module Exact = Lane_addon_exact

(* These fixtures exercise host publication, not real provider capture. Their
   explicit synthetic CLI walk never claims API-only failure coverage. *)
let synthetic_cli_receipt ~slot output =
  let module Slots = Masc.Exact_lane_slots in
  let cli = Slots.Cli_slot {runtime_id = slot; runtime = None} in
  Masc.Keeper_exact_walk_receipt.of_walk ~callback_error_to_string:Fun.id ~rejection_to_string:Fun.id
    ~declared:[cli] ~excluded:[]
    (Masc.Exact_lane_walk.Answered {slot = cli; value = Slots.Cli_answered {runtime_id = slot; accepted = output}; passed = []})
let executed outcome =
  let receipt = match outcome with
    | Exact.Call_ended (Exact.Answered {answered_by = Exact.Slot slot; output; _}) -> synthetic_cli_receipt ~slot output
    | Exact.Call_ended (Exact.Answered {answered_by = Exact.Patch_walk _; _}) -> fail "a slot answers a call"
    | Exact.Call_ended (Exact.Invalid_output _ | Exact.Input_refused _ | Exact.Output_limit_reached _)
    | Exact.Call_refused _ ->
      Masc.Keeper_exact_walk_receipt.of_walk ~callback_error_to_string:Fun.id ~rejection_to_string:Fun.id
        ~declared:[] ~excluded:[]
        (Masc.Exact_lane_walk.Exhausted {passed = []; standing = Masc.Exact_lane_walk.Not_every_slot_resting}) in
  match receipt with
  | Ok receipt -> {Exact.outcome; receipt}
  | Error detail -> Alcotest.fail detail
module F = Exact_output_fixture

let member = Yojson.Safe.Util.member
let text key json = member key json |> Yojson.Safe.Util.to_string
let unwrap = function Ok v -> v | Error message -> fail message
let write path bytes =
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun channel -> output_string channel bytes)

let fixture_frame = 4096
let carried_packages (config : Workspace.config) = Config_dir_resolver.packages_dir ~base_path:config.base_path
let manifest_with_world ?(acting=false) world = Printf.sprintf {|id="quiz-package"
revision="1"
title="Host request fixture"
contributions=%s
image="fixture/image"
command=["fixture"]
[world]
exact_protocol=1
%s[world.exact_outputs.author]
schema="schemas/author.json"
[resources]
cpus=0.5
memory_bytes=67108864
pids=16
max_reply_bytes=%d
|} (if acting then {|["observe","act"]|} else {|["observe"]|}) world fixture_frame
let manifest = manifest_with_world ""
let author_schema = {|{"type":"object","properties":{"question":{"type":"string"}},"required":["question"],"additionalProperties":false}|}
let declaration = {|id="quiz"
run_id="quiz-world"
manifest_path="../../package.toml"
[binding]
sources=[]
|}

let exact id = `Assoc [ "kind", `String "exact_output"; "request_id", `String id; "output", `String "author"
                      ; "messages", `List [ `Assoc [ "role", `String "user"; "text", `String "Write one question." ] ] ]

(* What the fake worker lists and what it received. *)
type worker = {
  listing : Yojson.Safe.t list ref;
  delivered : Yojson.Safe.t list ref;
  consume : bool ref;  (** Whether a delivery removes the request and answers accepted. *)
  observations : int ref;
  observe_rows : (unit -> Lane_addon_types.row list) ref;
  observe_error : string option ref;
  on_deliver : (Yojson.Safe.t -> unit) ref;  (** What the package does with a delivered result. *)
}

(* What the fake runner does: answer with this value, or report the lane off. *)
type runner_mode = Answer of Yojson.Safe.t | Off
type runner_state = { mode : runner_mode ref; resolutions : int ref }

let runner state : Exact.runner = fun ~before_dispatch:_ ~after_failed_call:_ ~lane_key:_ ~schema:_ ~size_refused:_ _ ->
  incr state.resolutions;
  match !(state.mode) with
  | Off -> Error Exact.Lane_off
  | Answer json ->
      Ok (fun ~validate ->
        match validate json with
        | Ok output -> executed (Exact.Call_ended (Exact.Answered { output; answered_by = Exact.Slot "fixture"; usage = None }))
        | Error detail -> executed (Exact.Call_ended (Exact.Invalid_output { detail })))

(* A worker that answers once with everything it waits for. *)
let one_answer ~after:(_ : string option) requests = `Assoc [ "requests", `List requests ]

(* A worker that answers in pages of [size]: the requests it waits for in
   rising id order, after the cursor it is asked with. *)
let pages_of size ~after requests =
  let id = text "request_id" in
  let rising = List.sort (fun left right -> String.compare (id left) (id right)) requests in
  let waiting = List.filter (fun request -> match after with
    | None -> true
    | Some cursor -> String.compare (id request) cursor > 0) rising in
  `Assoc [ "requests", `List (List.filteri (fun index _ -> index < size) waiting) ]

let port ?deliver_reply ?(during_delivery=fun _ -> ()) ?(before_listing = fun _ -> ()) ?(page = one_answer) worker : Lane_addon_runtime.For_testing.host_port = {
  list_requests = (fun ~after ->
    let requests= !(worker.listing) in
    before_listing requests;
    let answer = page ~after requests in
    (* The production port waits for the worker's answer over a pipe, so a
       listing is a point where other fibers run. Without it, a walk that
       never ends also never lets the case's timeout fire. *)
    Eio.Fiber.yield ();
    Ok answer);
  deliver = (fun ~arguments ->
    during_delivery true;
    Fun.protect ~finally:(fun () -> during_delivery false) (fun () ->
    worker.delivered := arguments :: !(worker.delivered);
    let request_id = text "request_id" arguments in
    if !(worker.consume) then
      worker.listing := List.filter (fun request -> text "request_id" request <> request_id) !(worker.listing);
    !(worker.on_deliver) arguments;
    match deliver_reply with
    | None -> Ok (`Assoc [ "accepted", `Bool !(worker.consume) ])
    | Some reply -> reply arguments));
}

let backend ?(before_observe = fun () -> ()) ?action ?deliver_reply ?during_delivery ?before_listing ?page ?exported_tool ?reader_observed ?(before_stop = fun () -> ()) worker : Lane_addon_runtime.For_testing.backend = {
  start = (fun ~sw:_ ~state_owner:_ ~instance_id ~installation_id ~package:_ ~binding:_ ~on_authority ~is_live_instance:_ ~on_created ->
    let connection : Lane_addon_runtime.For_testing.connection = {browser=None;
        await_exit = (fun () -> Eio.Fiber.await_cancel ());
        resolved_image = (match Lane_addon_engine.image_of_inspect Lane_addon_types.Docker ("sha256:" ^ String.make 64 'a') with
          | Ok image -> Some image | Error detail -> Alcotest.fail detail);
      observe = (fun ~binding:_ ~sources:_ ->
        incr worker.observations;
        before_observe ();
        match !(worker.observe_error) with
        | Some detail -> Error detail
        | None -> Ok { rows = !(worker.observe_rows) (); coverage = [] });
      exported_tools = (fun () -> match exported_tool with
        | None -> [] | Some (tool, _) -> [tool]);
      call_exported_tool = (fun ~on_result ~on_dispatch ~authorize:_ ~principal:_ ~model:_ ~name:_ ~arguments ->
        match exported_tool with
        | None -> Error (Lane_addon_call_context.Transport_error "no exported tools")
        | Some (_, invoke) ->
          let open Result.Syntax in
          let* () = on_dispatch () |> Result.map_error (fun why -> Lane_addon_call_context.Host_refusal why) in
          let result = invoke arguments in
          (match result with Ok reply -> on_result reply | Error _ -> ());
          result);
      explain=(fun ~principal:_ ~name:_ ~arguments:_ -> Ok None);
      operator_schema=(fun () -> None);
      observation_effect=(fun _ -> Lane_addon_call_context.May_change);
      call_operator=(fun ~admit:_ ~arguments:_ -> Error Lane_addon_worker_protocol.Operator_unavailable);
      action_schema = (fun () -> Option.map fst action);
      act = (fun ~arguments ->
        match action with None -> Error "read-only" | Some (_, perform) -> perform arguments);
      stop = (fun () -> before_stop (); Ok (Lane_addon_lifecycle.Released
        { engine = Lane_addon_lifecycle.Docker_engine "fixture-engine"; container_id = Some instance_id }));
      resource = Lane_addon_lifecycle.Container_resource instance_id;
      host = Some (port ?deliver_reply ?during_delivery ?before_listing ?page worker) } in
    let connection = match reader_observed with
      | Some observed when installation_id <> "quiz" ->
          { connection with host = None; observe = (fun ~binding:_ ~sources ->
              observed installation_id sources; Ok { rows = []; coverage = [] }) }
      | Some _ | None -> connection in
    ignore (on_authority (Lane_addon_lifecycle.Container_authority
      { runtime = Lane_addon_types.Docker; engine = Lane_addon_lifecycle.Docker_engine "fixture-engine" }));
    on_created connection; Ok connection);
  package_ready = (fun ~package:_ -> Ok ());
  acquire = Lane_addon_sources.acquire;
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

let snapshot config =
  Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
    ~access:Lane_addon_sources.Operator_configuration ~config ~operation:Lane_addon_operation.Inspect (`Assoc [])
  |> Result.map_error Lane_addon_operation.error_to_string |> unwrap

let question_reader access : Lane_addon_visibility.reader =
  { access; keeper_caller = Keeper_access.Unresolved_turn }

let operator_reader = question_reader Lane_addon_sources.Operator_configuration

let reconcile config directory =
  Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> unwrap;
  Lane_addon_snapshot.configuration_json (Lane_addon_instance.manager config) ~reader:operator_reader

let host_requests config =
  match snapshot config
    |> member "instances" |> Yojson.Safe.Util.to_list
    |> List.filter (fun item -> text "kind" (member "phase" item) <> "detached")
  with
  | [ live ] -> member "host_requests" live
  | _ -> `Null

let cycles config = match member "cycles" (host_requests config) with `Int n -> n | _ -> 0

let await clock predicate =
  let rec loop () = if predicate () then () else (Eio.Time.sleep clock 0.001; loop ()) in loop ()

let with_installation ?before_observe ?observe_error ?action ?deliver_reply ?during_delivery ?owner_setup ?before_listing ?page ?before_stop ?exported_tool ?reader_observed ?(make_runner = runner) ?(manifest = manifest) ?(declaration = declaration) ?(listing = []) ?(mode = Answer (`Assoc [ "question", `String "Q?" ])) ?(consume = true) f =
  let root = Filename.temp_dir "lane-host-cycle-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    let config_root = Filename.concat root ".masc/config" in
    let directory = Filename.concat config_root "lane-addons" in
    write (Filename.concat root ".masc/package.toml") manifest;
    write (Filename.concat root ".masc/schemas/author.json") author_schema;
    write (Filename.concat directory "quiz.toml") declaration;
    Masc_test_deps.with_workspace root (fun () ->
        Eio_main.run (fun env ->
          Fs_compat.set_fs (Eio.Stdenv.fs env);
          let clock = Eio.Stdenv.clock env in
          Eio.Time.with_timeout_exn clock 15. (fun () -> Eio.Switch.run (fun sw ->
            Eio_context.with_test_env ~sw ~net:(Eio.Stdenv.net env) ~clock
              ~mono_clock:(Eio.Stdenv.mono_clock env) (fun () ->
                Lane_addon_runtime.For_testing.reset ();
                let worker = { listing = ref listing; delivered = ref []; consume = ref consume; observations = ref 0
                             ; observe_rows = ref (fun () -> []); observe_error = ref observe_error; on_deliver = ref ignore } in
                Board.reset_global_for_test ();
                Board_dispatch.reset_for_test ();
                Result.get_ok (Board_dispatch.init_jsonl
                  ~base_path:(Env_config_core.base_path ())
                  ~recipient_lookup:Recipient_lookup.none_declared ());
                let state = { mode = ref mode; resolutions = ref 0 } in
                Lane_addon_host_cycle.register_exact_runner (make_runner state);
                let config = Workspace.default_config root in
                Lane_addon_runtime.For_testing.with_backend (backend ?before_observe ?action ?deliver_reply ?during_delivery ?before_listing ?page ?before_stop ?exported_tool ?reader_observed worker) (fun () ->
                  let unsubscribe=match owner_setup with None -> (fun () -> ()) | Some setup -> setup clock config in
                  Fun.protect ~finally:unsubscribe (fun () ->
                  ignore (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> unwrap);
                  f clock config worker state root;
                  let source = Filename.concat directory "quiz.toml" in
                  if Sys.file_exists source then Sys.remove source;
                  ignore (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> unwrap);
                  await clock (fun () -> host_requests config = `Null)))))))))

(* Event 4. The registry is process-wide, so each call names a new slot: a
   publication that changes nothing about the lane wakes no one. *)
let publications = ref 0
let publish_lane_change () =
  incr publications;
  let slot = Printf.sprintf "slot-%d" !publications in
  let snapshot = F.resolver_snapshot ~source:"host-cycle" [ { F.id = slot; base_url = "http://127.0.0.1:9" } ] in
  ignore (F.publish_registry ~lane_id:"quiz/author" ~slot_ids:[ slot ] snapshot : Runtime_exact_output_registry.t)

let delivered id worker = List.exists (fun arguments -> text "request_id" arguments = id) !(worker.delivered)
let delivered_status arguments = text "status" (member "result" arguments)

(* Review 5612102961: a submit that lands between the retirement of one
   worker and the attach of its replacement never reaches a worker. Runtime
   refuses it before sending ([Unavailable] or a host refusal, never
   [Outcome_unknown]), so the next pass can submit the same request to the
   reattached worker. *)
let test_submit_in_the_replacement_gap_is_not_sent_and_reaches_the_next_worker () =
  let calls=ref 0 in
  let tool=Mcp_protocol.Mcp_types.tool_of_yojson (`Assoc ["name",`String "queue_question";
    "inputSchema",`Assoc ["type",`String "object"]]) |> unwrap in
  with_installation ~manifest:(manifest ^ "[world.tools]\nexport=[\"queue_question\"]\n")
    ~exported_tool:(tool,(fun _ -> incr calls;Ok (Mcp_protocol.Mcp_types.tool_result_of_text "admitted")))
    (fun clock config _worker _state root ->
      let directory=Filename.concat root ".masc/config/lane-addons" in
      let source=Filename.concat directory "quiz.toml" in
      let export ()=(Lane_addon_exports.tool_export_snapshot ~config ~access:Lane_addon_sources.Operator_configuration ~reserved:[]).exports
        |> List.find_opt (fun (export : Lane_addon_exports.tool_export) -> export.tool.name="queue_question") in
      let submit export=Lane_addon_tool_call.call_exported_tool_with_principal ~principal:(Some Lane_addon_call_context.Operator)
        ~config ~access:Lane_addon_sources.Operator_configuration ~reserved:[] ~export ~arguments:(`Assoc []) in
      await clock (fun () -> Option.is_some (export ()));
      let retired=match export () with Some export -> export | None -> fail "the original tool must be exported" in
      write source ("enabled=false\n" ^ declaration);
      ignore (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> unwrap);
      await clock (fun () -> Option.is_none (export ()));
      (match submit retired with
       | Error (Lane_addon_exports.Unavailable _ | Lane_addon_exports.Host_refusal _) -> ()
       | Error (Lane_addon_exports.Outcome_unknown _) | Ok _ ->
         fail "a submit in the replacement gap must be refused before sending");
      check int "the retired worker received nothing" 0 !calls;
      (* An absent export only proves that retirement started. The entry can
         still be publishing cleanup; wait for actual removal before the one
         explicit replacement beat used by this service-free fixture. *)
      await clock (fun () ->
        Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
          ~access:Lane_addon_sources.Operator_configuration ~config
          ~operation:Lane_addon_operation.Inspect (`Assoc [])
        |> Result.map_error Lane_addon_operation.error_to_string |> unwrap
        |> member "instances" |> Yojson.Safe.Util.to_list
        |> List.exists (fun instance -> text "runtime_presence" instance = "live"
          && text "instance_id" instance = retired.instance_id)
        |> not);
      write source declaration;
      ignore (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> unwrap);
      await clock (fun () -> Option.is_some (export ()));
      let attached=match export () with Some export -> export | None -> fail "the replacement must export the tool" in
      (match submit attached with
       | Ok _ -> ()
       | Error (Lane_addon_exports.Unavailable _ | Lane_addon_exports.Host_refusal _ | Lane_addon_exports.Outcome_unknown _) ->
         fail "the reattached worker must receive the next submit");
      check int "the next pass delivers exactly one submit" 1 !calls)

(* The main domain waits in [Domain.join], so an answer that needed it would
   never come. *)
let test_a_taken_moment_answers_on_a_domain_that_owns_nothing () =
  let name="queue_question" in
  let tool=Mcp_protocol.Mcp_types.tool_of_yojson (`Assoc ["name",`String name;
    "inputSchema",`Assoc ["type",`String "object"]]) |> unwrap in
  with_installation ~manifest:(manifest ^ "[world.tools]\nexport=[\"queue_question\"]\n")
    ~exported_tool:(tool,(fun _ -> Ok (Mcp_protocol.Mcp_types.tool_result_of_text "admitted")))
    (fun clock config _worker _state root ->
      let access=Lane_addon_sources.Operator_configuration in
      let directory=Filename.concat root ".masc/config/lane-addons" in
      let exports_now ()=(Lane_addon_exports.tool_export_snapshot ~config ~access ~reserved:[]).exports in
      await clock (fun () -> not (List.is_empty (exports_now ())));
      let serving=Lane_addon_exports.serving_now ~config ~access in
      let elsewhere ~reserved=Domain.join (Domain.spawn (fun () ->
        Lane_addon_exports.exports_of_serving ~reserved serving)) in
      let call ~reserved export=Lane_addon_tool_call.call_exported_tool_with_principal
        ~principal:(Some Lane_addon_call_context.Operator) ~config ~access ~reserved ~export ~arguments:(`Assoc []) in
      let refused label=function
        | Error (Lane_addon_exports.Unavailable _) -> ()
        | Error (Lane_addon_exports.Host_refusal _ | Lane_addon_exports.Outcome_unknown _) | Ok _ -> fail label in
      let export=match (elsewhere ~reserved:[]).exports with
        | [ export ] -> export
        | [] | _ :: _ :: _ -> fail "the installation serves one tool" in
      check bool "both domains make the very same export" true
        (List.equal ( == ) (exports_now ()) [ export ]);
      check (list string) "a name the host keeps is a conflict there as well" [ name ]
        (List.map (fun (conflict : Lane_addon_tool_export.conflict) -> conflict.name)
           (elsewhere ~reserved:[ name ]).conflicts);
      (match call ~reserved:[] export with
       | Ok _ -> ()
       | Error _ -> fail "an export made elsewhere is called like any other");
      refused "a name the host keeps is not called" (call ~reserved:[ name ] export);
      write (Filename.concat directory "quiz.toml") ("enabled=false\n" ^ declaration);
      ignore (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> unwrap);
      await clock (fun () -> List.is_empty (exports_now ()));
      check bool "the moment keeps what served then" true
        (List.equal ( == ) (elsewhere ~reserved:[]).exports [ export ]);
      refused "the call asks what serves now" (call ~reserved:[] export))

let test_scoped_owner_wakes_preserve_mcp_and_metadata_publication () =
  let events=ref [] and ready=ref false and other_scope=ref 0 and other_package=ref 0 and peer=ref 0 in
  let stop=ref (fun () -> ()) and mcp=ref 0 in
  let tool=Mcp_protocol.Mcp_types.tool_of_yojson (`Assoc ["name",`String "queue_question";
    "inputSchema",`Assoc ["type",`String "object"]]) |> unwrap in
  let owner_setup clock config =
    let unsubscribe=Lane_addon_instance.subscribe_owner_events ~config ~package_id:"quiz-package" (fun event ->
      events:=event :: !events;
      match event with Lane_addon_instance.Export_inventory_changed -> ready:=true
      | Configuration_observed | Exact_result_delivered _ -> ()) in
    stop:=unsubscribe;
    let peer=Lane_addon_instance.subscribe_owner_events ~config ~package_id:"quiz-package" (fun _ -> incr peer) in
    let other=Lane_addon_instance.subscribe_owner_events ~config:{config with Workspace.base_path=Filename.concat config.base_path "another"}
      ~package_id:"quiz-package" (fun _ -> incr other_scope) in
    let package=Lane_addon_instance.subscribe_owner_events ~config ~package_id:"another-package" (fun _ -> incr other_package) in
    (* Hold actual metadata publication until the worker's export-ready event.
       This orders the real startup race without a timer or fake metadata. *)
    Lane_addon_exports.register_skill_export_handler (fun ~config:_ _ -> await clock (fun () -> !ready);Ok ());
    fun () -> unsubscribe ();peer ();other ();package () in
  Lane_addon_runtime.For_testing.with_tool_change_handler (fun () -> incr mcp) (fun () ->
    with_installation ~owner_setup ~manifest:(manifest ^ "[world.tools]\nexport=[\"queue_question\"]\n")
      ~exported_tool:(tool,(fun _ -> Ok (Mcp_protocol.Mcp_types.tool_result_of_text "unused")))
      (fun clock config _ _ _ ->
        await clock (fun () -> cycles config>=1);
        check bool "the original MCP bridge still receives export changes" true (!mcp>0);
        check bool "worker readiness is followed by actual metadata publication" true
          (List.take 2 (List.rev !events) = [Lane_addon_instance.Export_inventory_changed;Lane_addon_instance.Configuration_observed]);
        let metadata ()=List.filter (function Lane_addon_instance.Configuration_observed -> true
          | Export_inventory_changed | Exact_result_delivered _ -> false) !events |> List.length in
        let before=metadata () in
        ignore (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory:(Lane_addon_declaration_files.configuration_directory config) |> unwrap);
        check int "an unchanged reconciliation does not signal metadata again" before (metadata ());
        let count=List.length !events and previous_peer= !peer in
        (!stop) ();(!stop) ();
        let source=Filename.concat (Lane_addon_declaration_files.configuration_directory config) "quiz.toml" in
        write source ("enabled=false\n" ^ declaration);
        ignore (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory:(Lane_addon_declaration_files.configuration_directory config) |> unwrap);
        await clock (fun () -> !peer>previous_peer);
        check int "unsubscribe removes only its original registration" count (List.length !events);
        check int "another workspace receives no hint" 0 !other_scope;
        check int "another package receives no hint" 0 !other_package))

let test_exact_result_wakes_after_rpc_and_isolates_observer_failure () =
  let received=ref [] and inside_rpc=ref false in
  let owner_setup _clock config =
    let collect=Lane_addon_instance.subscribe_owner_events ~config ~package_id:"quiz-package" (function
      | Lane_addon_instance.Exact_result_delivered receipt ->
        check bool "owner callback runs after the worker RPC returns" false !inside_rpc;
        received:=(receipt.installation_id,receipt.instance_id,receipt.request_id) :: !received
      | Export_inventory_changed | Configuration_observed -> ()) in
    let failed=Lane_addon_instance.subscribe_owner_events ~config ~package_id:"quiz-package" (function
      | Lane_addon_instance.Exact_result_delivered _ -> raise Exit
      | Export_inventory_changed | Configuration_observed -> ()) in
    let cancelled=Lane_addon_instance.subscribe_owner_events ~config ~package_id:"quiz-package" (function
      | Lane_addon_instance.Exact_result_delivered _ -> Eio.Cancel.sub (fun context ->
          Eio.Cancel.cancel context Exit;Eio.Fiber.check ())
      | Export_inventory_changed | Configuration_observed -> ()) in
    fun () -> collect ();failed ();cancelled () in
  with_installation ~owner_setup ~during_delivery:(fun state -> inside_rpc:=state)
    ~listing:[exact "original-owner-result"] (fun clock config worker state _ ->
      await clock (fun () -> cycles config>=1);
      let expected=Lane_addon_tool_request_owner.installation_id (Lane_addon_tool_request_owner.Configuration "quiz") in
      (match !received with
       | [(installation,instance,request)] ->
         check string "accepted receipt retains configured installation identity" expected installation;
         check string "accepted receipt retains original request" "original-owner-result" request;
         check bool "receipt names the actual instance" true (instance<>"")
       | _ -> fail "an accepted result must reach the healthy owner despite observer failure");
      worker.listing:=[exact "original-owner-result"];
      publish_lane_change ();
      await clock (fun () -> List.length !received=2);
      check int "retained result restoration does not rerun the model" 1 !(state.resolutions);
      check bool "restored delivery retains original instance and request" true
        (match !received with [restored;original] -> restored=original | _ -> false))

type owner_delivery = Unaccepted | Malformed | Transport_failed | Non_exact
let test_only_accepted_exact_results_wake_owner kind () =
  let received=ref 0 in
  let owner_setup _clock config = Lane_addon_instance.subscribe_owner_events ~config ~package_id:"quiz-package" (function
    | Lane_addon_instance.Exact_result_delivered _ -> incr received
    | Export_inventory_changed | Configuration_observed -> ()) in
  let listing=match kind with
    | Non_exact -> [`Assoc ["kind",`String "read_records";"request_id",`String "original-read";"source_id",`String "missing"]]
    | Unaccepted | Malformed | Transport_failed -> [exact "original-unaccepted"] in
  let deliver_reply _=match kind with
    | Unaccepted -> Ok (`Assoc ["accepted",`Bool false])
    | Malformed -> Ok (`Assoc ["accepted",`String "true"])
    | Transport_failed -> Error "simulated lost result receipt"
    | Non_exact -> Ok (`Assoc ["accepted",`Bool true]) in
  with_installation ~owner_setup ~deliver_reply ~listing (fun clock config _ _ _ ->
    await clock (fun () -> cycles config>=1);
    check int "no successful Exact delivery fact is invented" 0 !received)


let test_retirement_cancels_exact_before_worker_cleanup_finishes () =
  let entered, enter = Eio.Promise.create () and finished, finish = Eio.Promise.create () in
  let cleaning, clean = Eio.Promise.create () and released, release = Eio.Promise.create () in
  let make_runner state ~before_dispatch:_ ~after_failed_call:_ ~lane_key:_ ~schema:_ ~size_refused:_ _ =
    incr state.resolutions;
    Ok (fun ~validate:_ ->
      Fun.protect ~finally:(fun () -> Eio.Promise.resolve finish ()) (fun () ->
        Eio.Promise.resolve enter ();
        (* Only retirement can end this provider call. *)
        Eio.Promise.await (fst (Eio.Promise.create ())))) in
  let before_stop () =
    Eio.Promise.await finished;
    Eio.Promise.resolve clean ();
    Eio.Promise.await released in
  with_installation ~make_runner ~before_stop ~listing:[exact "retiring-1";exact "retiring-2"]
    (fun _clock config worker state _root ->
      Fun.protect ~finally:(fun () -> ignore (Eio.Promise.try_resolve release ())) (fun () ->
      Eio.Promise.await entered;
      let detached, detach = Eio.Promise.create () in
      let sw = match Eio_context.get_switch_opt () with
        | Some sw -> sw | None -> fail "fixture switch is unavailable" in
      Eio.Switch.check sw;
      Eio.Fiber.fork ~sw (fun () ->
        let source = Filename.concat (Lane_addon_declaration_files.configuration_directory config) "quiz.toml" in
        Sys.remove source;
        Eio.Promise.resolve detach (Lane_addon_configuration_pass.reconcile_configuration ~config
          ~directory:(Filename.dirname source)));
      Eio.Promise.await cleaning;
      check int "no second request starts while worker cleanup is pending" 1 !(state.resolutions);
      check int "no result is delivered to a retiring worker" 0 (List.length !(worker.delivered));
      Eio.Promise.resolve release ();
      ignore (Eio.Promise.await detached |> unwrap)))

(* An installation
   that declares a count of two runs two exact calls together, and retirement
   cancels both. *)
let side_by_side_declaration = "max_exact_in_flight=2\n" ^ declaration

let test_retirement_cancels_every_exact_call_running_side_by_side () =
  let entered = ref 0 and causes = ref [] in
  let together, reached = Eio.Promise.create () and both_ended, ended = Eio.Promise.create () in
  let make_runner state ~before_dispatch:_ ~after_failed_call:_ ~lane_key:_ ~schema:_ ~size_refused:_ _ =
    incr state.resolutions;
    Ok (fun ~validate:_ ->
      incr entered;
      if !entered = 2 then Eio.Promise.resolve reached ();
      (* Only a cancellation can end this provider call. *)
      try Eio.Fiber.await_cancel () with Eio.Cancel.Cancelled cause as cancelled ->
        causes := cause :: !causes;
        if List.length !causes = 2 then Eio.Promise.resolve ended ();
        raise cancelled) in
  (* The worker's cleanup waits for both calls. The worker's own cancellation
     comes after cleanup, so it cannot be what ends them. *)
  let before_stop () = Eio.Promise.await both_ended in
  with_installation ~make_runner ~before_stop ~declaration:side_by_side_declaration
    ~listing:[exact "beside-1"; exact "beside-2"; exact "beside-3"]
    (fun _clock config worker state _root ->
      Eio.Promise.await together;
      check int "the third request waits for a free place" 2 !(state.resolutions);
      let source = Filename.concat (Lane_addon_declaration_files.configuration_directory config) "quiz.toml" in
      Sys.remove source;
      let sw = match Eio_context.get_switch_opt () with
        | Some sw -> sw | None -> fail "fixture switch is unavailable" in
      let detached, detach = Eio.Promise.create () in
      Eio.Fiber.fork ~sw (fun () ->
        Eio.Promise.resolve detach
          (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory:(Filename.dirname source)));
      Eio.Promise.await both_ended;
      ignore (Eio.Promise.await detached |> unwrap);
      (* A call the retirement did not cancel itself would be cancelled by the
         call beside it stopping the cycle, which is another cause. *)
      check bool "the retirement cancelled each call itself" true
        (match !causes with [first; second] -> first == second | [] | [_] | _ :: _ :: _ :: _ -> false);
      check int "the third request never starts" 2 !(state.resolutions);
      check int "no result is delivered to a retiring worker" 0 (List.length !(worker.delivered)))

(* RFC 3.2: the count is outside the revision, so an edit of the declaration
   reaches the worker that is already running. *)
let test_a_declared_count_reaches_the_running_worker () =
  let blocking = ref false and entered = ref 0 in
  let make_runner state ~before_dispatch:_ ~after_failed_call:_ ~lane_key:_ ~schema:_ ~size_refused:_ _ =
    incr state.resolutions;
    if not !blocking then Error Exact.Lane_off
    else Ok (fun ~validate:_ -> incr entered; Eio.Fiber.await_cancel ()) in
  with_installation ~make_runner ~listing:[exact "beside-1"; exact "beside-2"]
    (fun clock config _worker state root ->
      await clock (fun () -> cycles config >= 1);
      check int "each request was asked once" 2 !(state.resolutions);
      let live_instance () =
        match
          Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
            ~access:Lane_addon_sources.Operator_configuration ~config ~operation:Lane_addon_operation.Inspect (`Assoc [])
          |> Result.map_error Lane_addon_operation.error_to_string |> unwrap
          |> member "instances" |> Yojson.Safe.Util.to_list
          |> List.filter (fun item -> text "runtime_presence" item = "live")
        with
        | [instance] -> text "instance_id" instance
        | [] | _::_::_ -> fail "one live instance" in
      let worker_before = live_instance () in
      let directory = Filename.concat root ".masc/config/lane-addons" in
      write (Filename.concat directory "quiz.toml") side_by_side_declaration;
      ignore (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> unwrap);
      check string "the same worker goes on" worker_before (live_instance ());
      blocking := true;
      publish_lane_change ();
      await clock (fun () -> !entered = 2))

let test_a_started_worker_gets_its_final_result_once () =
  with_installation ~listing:[ exact "r1" ] (fun clock config worker state  _root->
    await clock (fun () -> cycles config >= 1);
    (match !(worker.delivered) with
     | [ arguments ] ->
       check string "for the listed request" "r1" (text "request_id" arguments);
       check string "the final result" "answered" (delivered_status arguments)
     | delivered -> failf "expected one delivery, got %d" (List.length delivered));
    check int "the runner was asked once" 1 !(state.resolutions);
    check bool "the cycle settled" true (member "issue" (host_requests config) = `Null);
    await clock (fun () -> !(worker.observations) >= 1))

(* A request for an output the package does not declare ends as not_allowed,
   and the rest of the listing still runs in the same cycle (#45223). *)
let test_an_undeclared_output_ends_and_the_cycle_goes_on () =
  let undeclared = match exact "undeclared" with
    | `Assoc fields -> `Assoc (("output", `String "grade") :: List.remove_assoc "output" fields)
    | _ -> fail "a listed request is an object" in
  with_installation ~listing:[ undeclared; exact "declared" ] (fun clock config worker state _root ->
    await clock (fun () -> List.length !(worker.delivered) >= 2);
    let status request_id = match List.find_opt (fun arguments -> text "request_id" arguments = request_id) !(worker.delivered) with
      | Some arguments -> delivered_status arguments
      | None -> failf "%s was not delivered" request_id in
    check string "the undeclared output ends as not_allowed" "not_allowed" (status "undeclared");
    check string "the request listed after it is still answered" "answered" (status "declared");
    check int "only the declared output reaches the runner" 1 !(state.resolutions);
    check bool "the cycle settled" true (member "issue" (host_requests config) = `Null);
    check int "both requests leave the listing" 0 (List.length !(worker.listing)))

let test_an_exported_reply_starts_its_pending_host_work ~is_error () =
  let tool = Mcp_protocol.Mcp_types.tool_of_yojson (`Assoc [
    "name", `String "queue_question";
    "inputSchema", `Assoc ["type", `String "object"]]) |> unwrap in
  let current_worker = ref None in
  let invoke arguments =
    let worker = match !current_worker with
      | Some worker -> worker | None -> fail "the installation is not ready" in
    worker.listing := [exact (text "request_id" arguments)];
    Ok { (Mcp_protocol.Mcp_types.tool_result_of_text "request retained") with
      is_error = Some is_error } in
  let manifest = manifest ^ {|[world.tools]
export=["queue_question"]
|} in
  with_installation ~manifest ~exported_tool:(tool, invoke)
    (fun clock config worker state _root ->
      current_worker := Some worker;
      (* Finish initialization before submitting, so startup cannot discover
         this request. There is no registry event or reconcile. *)
      await clock (fun () -> cycles config >= 1 && !(worker.observations) >= 1);
      let before = cycles config in
      let export = match (Lane_addon_exports.tool_export_snapshot ~config
        ~access:Lane_addon_sources.Operator_configuration ~reserved:[]).exports with
        | [export] -> export | _ -> fail "the original tool must be exported" in
      let reply = match Lane_addon_tool_call.call_exported_tool ~config
        ~access:Lane_addon_sources.Operator_configuration ~reserved:[] ~export
        ~arguments:(`Assoc ["request_id", `String "submitted-after-startup"]) with
        | Ok reply -> reply | Error _ -> fail "the admitted worker call failed" in
      check bool "retain the original worker error flag" is_error (reply.is_error = Some true);
      await clock (fun () -> List.length !(worker.delivered) = 1);
      check string "deliver to the submitted original request" "submitted-after-startup"
        (text "request_id" (List.hd !(worker.delivered)));
      check string "the host retained an answer" "answered"
        (delivered_status (List.hd !(worker.delivered)));
      check int "one model resolution after the exported reply" 1 !(state.resolutions);
      check bool "a host cycle followed the exported reply" true (cycles config > before))

let test_original_tool_destination_survives_replacement_and_reattachment () =
  let tool = Mcp_protocol.Mcp_types.tool_of_yojson (`Assoc [
    "name", `String "queue_question"; "inputSchema", `Assoc ["type",`String "object"]]) |> unwrap in
  let calls = ref 0 in
  let invoke _ = incr calls; Ok (Mcp_protocol.Mcp_types.tool_result_of_text "unused") in
  let manifest = manifest ^ "[world.tools]\nexport=[\"queue_question\"]\n" in
  with_installation ~manifest ~exported_tool:(tool,invoke) (fun clock config _worker _state root ->
    let access = Lane_addon_sources.Operator_configuration in
    let current () = match (Lane_addon_exports.tool_export_snapshot ~config ~access ~reserved:[]).exports with
      | [export] -> Some export | _ -> None in
    await clock (fun () -> Option.is_some (current ()));
    let original = Option.get (current ()) in
    let bind export = Lane_addon_tool_call.retain_tool_request_owner ~config ~access ~reserved:[] ~export
      ~scope:"original-consumer" ~request_id:"original-request" ~summary:`Null
      ~request:(`Assoc ["input",`String "original"]) in
    let accepted = function Ok () -> () | Error _ -> fail "the original installation lost its binding" in
    accepted (bind original);
    let directory = Filename.concat root ".masc/config/lane-addons" in
    let source = Filename.concat directory "quiz.toml" in
    write source {|id="replacement"
run_id="quiz-world"
manifest_path="../../package.toml"
[binding]
sources=[]
|};
    ignore (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> unwrap);
    await clock (fun () -> match current () with
      | Some export -> not (Lane_addon_tool_export.equal_owner original.owner export.owner)
      | None -> false);
    let replacement = Option.get (current ()) in
    (match bind replacement with
     | Error (Lane_addon_exports.Host_refusal (Lane_addon_call_context.Rejected _)) -> ()
     | Ok () | Error (Lane_addon_exports.Unavailable _ | Lane_addon_exports.Outcome_unknown _ | Lane_addon_exports.Host_refusal _) ->
       fail "a replacement installation claimed original request ownership");
    write source declaration;
    ignore (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> unwrap);
    await clock (fun () -> match current () with
      | Some export -> not (Lane_addon_tool_export.equal_owner replacement.owner export.owner)
      | None -> false);
    accepted (bind (Option.get (current ())));
    (match bind original with
     | Error (Lane_addon_exports.Unavailable _) -> ()
     | Ok () | Error (Lane_addon_exports.Outcome_unknown _ | Lane_addon_exports.Host_refusal _) -> fail "a stale worker handle retained authority");
    check int "binding never invokes a worker tool" 0 !calls)

(* A payout asks all its questions through one runner. When another
   installation takes over between two of them, the first one's runner asks
   nobody else, and the next runner asks the new one under request IDs of its
   own. *)
let test_a_candle_runner_asks_only_the_appraiser_of_its_first_question () =
  let module A = Candle_appraisal in
  let module Intent = Candle_appraisal_intent in
  Prompt_defaults.init ();
  Prompt_registry.set_markdown_dir "../config/prompts";
  let tool = Mcp_protocol.Mcp_types.tool_of_yojson (`Assoc [
    "name", `String "candle_appraise"; "inputSchema", `Assoc ["type",`String "object"]]) |> unwrap in
  let submitted = ref [] in
  let reply id state = Ok { (Mcp_protocol.Mcp_types.tool_result_of_text state) with
    structured_content = Some (`Assoc ["request_id", `String id; "state", `String state]) } in
  let invoke arguments = match text "kind" arguments with
    | "submit" ->
      let request = member "request" arguments in
      submitted := !submitted @ [request];
      reply (text "request_id" request) "pending"
    | _ ->
      let id = text "request_id" arguments in
      let held = List.exists (fun request -> String.equal id (text "request_id" request)) !submitted in
      reply id (if held then "pending" else "absent") in
  let identity : A.identity = {goal_id="goal";request_id="payout";verification_run_id="proof"} in
  let question task_id = A.Relation {task_id;task_title="Connect the feature";
    goal={title="Ship the connected feature";measure=Goal_measure_fixture.measure;procedure="tests"}} in
  let ask (runner : A.runner) task_id = match runner ~identity (question task_id) with
    | Error (A.Transport_unavailable _) -> ()
    | Ok _ | Error (A.Asked_again _ | A.Invalid_response _ | A.Execution_rejected _ | A.Judgment_refused _) ->
      fail "a question without an answer waits" in
  let id_at installation task_id ~prompt =
    let appraiser = {Intent.installation;package="quiz-package"} in
    Intent.request_id (Intent.attempt (Intent.question ~appraiser ~identity ~prompt (question task_id) |> unwrap) 0) in
  with_installation ~manifest:(manifest ^ "[world.tools]\nexport=[\"candle_appraise\"]\n") ~exported_tool:(tool,invoke)
    (fun clock config _worker _state root ->
      let directory = Filename.concat root ".masc/config/lane-addons" in
      let attached installation = await clock (fun () ->
        match (Lane_addon_exports.tool_export_snapshot ~config
          ~access:Lane_addon_sources.Operator_configuration ~reserved:[]).exports with
        | [export] -> String.equal installation (Lane_addon_tool_export.installation_id export.owner)
        | _ -> false) in
      let runner () = Server_candle_appraiser.run ~config Candle_payout_laws.Event in
      attached "quiz";
      let first = runner () in
      ask first "first-task";
      write (Filename.concat directory "quiz.toml") {|id="replacement"
run_id="quiz-world"
manifest_path="../../package.toml"
[binding]
sources=[]
|};
      ignore (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> unwrap);
      attached "replacement";
      ask first "second-task";
      check int "the first runner asks no other appraiser" 1 (List.length !submitted);
      ask (runner ()) "first-task";
      check (list string) "each appraiser is asked under its own request ID"
        (List.map2 (fun installation request -> id_at installation "first-task" ~prompt:(text "prompt" request))
          ["quiz";"replacement"] !submitted)
        (List.map (text "request_id") !submitted))

let test_category_edit_preserves_original_export_and_worker () =
  let tool = Mcp_protocol.Mcp_types.tool_of_yojson (`Assoc ["name",`String "queue_question";
    "inputSchema",`Assoc ["type",`String "object"]]) |> unwrap in
  let calls = ref 0 in
  let invoke _ = incr calls; Ok (Mcp_protocol.Mcp_types.tool_result_of_text "original worker") in
  let body = manifest ^ "[world.tools]\nexport=[\"queue_question\"]\n" in
  let categorized category = "ui_category=\"" ^ category ^ "\"\n" ^ body in
  with_installation ~manifest:(categorized "analysis") ~exported_tool:(tool,invoke)
    (fun clock config _worker _state root ->
      let access = Lane_addon_sources.Operator_configuration in
      let current () = match (Lane_addon_exports.tool_export_snapshot ~config ~access ~reserved:[]).exports with
        | [export] -> Some export | _ -> None in
      await clock (fun () -> Option.is_some (current ()));
      let original = Option.get (current ()) in
      let snapshot () = Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
        ~access ~config ~operation:Lane_addon_operation.Inspect (`Assoc [])
        |> Result.map_error Lane_addon_operation.error_to_string |> unwrap in
      let worker () = snapshot () |> member "instances" |> Yojson.Safe.Util.to_list
        |> List.find (fun item -> text "instance_id" item=original.instance_id) in
      let source = Filename.concat (Lane_addon_declaration_files.configuration_directory config) "quiz.toml" in
      let before = Lane_addon_config.load_file ~packages:(carried_packages config) ~workspace:config.Workspace.base_path ~path:source |> unwrap in
      let bind ~reserved = Lane_addon_tool_call.retain_tool_request_owner ~config ~access ~reserved ~export:original
        ~scope:"original-consumer" ~request_id:"original-request" ~summary:`Null
        ~request:(`Assoc ["input",`String "original"]) in
      let admit () = match bind ~reserved:[] with
        | Ok () -> ()
        | Error _ -> fail "category edit revoked the original configured destination" in
      let call () = match Lane_addon_tool_call.call_exported_tool ~config ~access ~reserved:[] ~export:original
          ~arguments:(`Assoc []) with
        | Ok reply -> check bool "the original handler still reaches its worker" false (reply.is_error=Some true)
        | Error _ -> fail "category edit revoked the original tool handler" in
      admit (); call ();
      write (Filename.concat root ".masc/package.toml") (categorized "memory_judgment");
      let observed = reconcile config (Lane_addon_declaration_files.configuration_directory config) in
      let declared = observed |> member "declarations" |> Yojson.Safe.Util.to_list in
      (match declared with
       | [declaration] -> check string "reconciliation publishes the current declared category"
           "memory_judgment" (text "ui_category" declaration)
       | _ -> fail "category rewrite lost the actual declaration");
      let after = Lane_addon_config.load_file ~packages:(carried_packages config) ~workspace:config.Workspace.base_path ~path:source |> unwrap in
      check string "navigation edit preserves the configuration authority" before.revision after.revision;
      let updated = Option.to_result ~none:"category rewrite lost the original export" (current ()) |> unwrap in
      check string "navigation edit preserves the live incarnation" original.instance_id updated.instance_id;
      check bool "navigation edit preserves the exact tool owner" true
        (Lane_addon_tool_export.equal_owner original.owner updated.owner);
      check string "worker history keeps its original immutable package category" "analysis"
        (worker () |> member "package" |> text "ui_category");
      admit (); call ();
      check int "both original handler calls reached the original worker" 2 !calls;
      (match bind ~reserved:["queue_question"] with
       | Error (Lane_addon_exports.Unavailable _) -> ()
       | Ok _ | Error (Lane_addon_exports.Outcome_unknown _ | Lane_addon_exports.Host_refusal _) ->
           fail "category changed reserved-name authority");
      write (Filename.concat root ".masc/package.toml") (categorized "unsupported");
      let invalid = reconcile config (Lane_addon_declaration_files.configuration_directory config) in
      check bool "invalid category remains a configuration issue" true
        (Yojson.Safe.Util.to_list (member "issues" invalid)<>[]);
      check int "invalid current declaration does not borrow worker metadata" 0
        (List.length (Yojson.Safe.Util.to_list (member "declarations" invalid)));
      check int "refusals send no extra worker calls" 2 !calls)

(* A declaration revision sorts object keys, so a schema saved with its keys in
   another order names the same worker inputs. *)
let reordered_author_schema = {|{"additionalProperties":false,"required":["question"],"properties":{"question":{"type":"string"}},"type":"object"}|}

let test_schema_key_order_edit_preserves_original_export_and_worker () =
  let tool = Mcp_protocol.Mcp_types.tool_of_yojson (`Assoc ["name",`String "queue_question";
    "inputSchema",`Assoc ["type",`String "object"]]) |> unwrap in
  let calls = ref 0 in
  let invoke _ = incr calls; Ok (Mcp_protocol.Mcp_types.tool_result_of_text "original worker") in
  with_installation ~manifest:(manifest ^ "[world.tools]\nexport=[\"queue_question\"]\n")
    ~exported_tool:(tool,invoke)
    (fun clock config _worker _state root ->
      let access = Lane_addon_sources.Operator_configuration in
      let current () = match (Lane_addon_exports.tool_export_snapshot ~config ~access ~reserved:[]).exports with
        | [export] -> Some export | _ -> None in
      await clock (fun () -> Option.is_some (current ()));
      let original = Option.get (current ()) in
      let source = Filename.concat (Lane_addon_declaration_files.configuration_directory config) "quiz.toml" in
      let before = Lane_addon_config.load_file ~packages:(carried_packages config) ~workspace:config.Workspace.base_path ~path:source |> unwrap in
      let admit () = match Lane_addon_tool_call.retain_tool_request_owner ~config ~access ~reserved:[] ~export:original
          ~scope:"original-consumer" ~request_id:"original-request" ~summary:`Null
          ~request:(`Assoc ["input",`String "original"]) with
        | Ok () -> ()
        | Error _ -> fail "schema key order revoked the original configured destination" in
      let call () = match Lane_addon_tool_call.call_exported_tool ~config ~access ~reserved:[] ~export:original
          ~arguments:(`Assoc []) with
        | Ok reply -> check bool "the original handler still reaches its worker" false (reply.is_error=Some true)
        | Error _ -> fail "schema key order revoked the original tool handler" in
      admit (); call ();
      write (Filename.concat root ".masc/schemas/author.json") reordered_author_schema;
      Lane_addon_configuration_pass.reconcile_configuration ~config
        ~directory:(Lane_addon_declaration_files.configuration_directory config) |> unwrap;
      let after = Lane_addon_config.load_file ~packages:(carried_packages config) ~workspace:config.Workspace.base_path ~path:source |> unwrap in
      check string "key order keeps the configuration authority" before.revision after.revision;
      let schema_text (declaration : Lane_addon_config.declaration) =
        match declaration.package.exact_outputs with
        | [output] -> Yojson.Safe.to_string output.Lane_addon_types.schema
        | [] | _ :: _ :: _ -> fail "the fixture declares one exact output" in
      check bool "the reread package holds the schema in its new key order" false
        (String.equal (schema_text before) (schema_text after));
      let updated = Option.to_result ~none:"schema rewrite lost the original export" (current ()) |> unwrap in
      check string "key order keeps the live incarnation" original.instance_id updated.instance_id;
      admit (); call ();
      check int "both original handler calls reached the original worker" 2 !calls)

let test_export_reading_retains_typed_provider_wait_without_dispatch () =
  let tool=Mcp_protocol.Mcp_types.tool_of_yojson (`Assoc ["name",`String "queue_question";
    "inputSchema",`Assoc ["type",`String "object"]]) |> unwrap in
  let make_runner state : Exact.runner = fun ~before_dispatch:_ ~after_failed_call:_ ~lane_key:_ ~schema:_ ~size_refused:_ _ ->
    incr state.resolutions;
    Ok (fun ~validate:_ -> executed
      (Exact.Call_refused (Exact.Provider_unavailable {detail="fixture 429 in text only"}))) in
  with_installation ~listing:[exact "original-pending"] ~make_runner
    ~manifest:(manifest ^ "[world.tools]\nexport=[\"queue_question\"]\n")
    ~exported_tool:(tool,(fun _ -> fail "a health read invoked the exported tool"))
    (fun clock config worker state _root ->
      await clock (fun () -> cycles config >= 1);
      let before= !(state.resolutions) in
      let snapshot=Lane_addon_exports.tool_execution_snapshot ~config ~reserved:[]
          ~access:Lane_addon_sources.Operator_configuration in
      (match snapshot.serving with
       | [entry] ->
         check (option string) "the declaration owns this route" (Some "quiz") entry.installation_id;
         check string "the package is observed" "quiz-package" entry.package_id;
         check bool "cycle has a measured boundary" true (Option.is_some entry.last_cycle_at);
         (match entry.exact_waiting with
          | [{Lane_addon_instance.request_id;output;reason=Waiting_not_final (Exact.Provider_refused (Provider_unavailable {detail}));
              model_attempt = Some {job; http_429_observed; http_401_observed; http_403_observed}}] ->
            check string "original request id" "original-pending" request_id;
            check string "original output" "author" output;
            check string "typed original cause" "fixture 429 in text only" detail;
            check string "the resolved job, not the package" "quiz/author" job;
            check bool "text alone proves no HTTP status" false
              (http_429_observed || http_401_observed || http_403_observed)
          | [] | _::_ -> fail "typed provider wait was lost")
       | [] | _::_::_ -> fail "one live export was expected");
      check int "observation does not rerun the provider" before !(state.resolutions);
      check int "no fabricated terminal reached the worker" 0 (List.length !(worker.delivered)))

let test_http_refusals_belong_to_one_wait () =
  let posts = ref (fun () -> fail "fixture server is not listening") in
  let owner_setup clock (config : Workspace.config) =
    let sw = match Eio_context.get_switch_opt () with Some sw -> sw | None -> fail "fixture switch" in
    let net = match Eio_context.get_net_opt () with Some net -> net | None -> fail "fixture network" in
    let limited = F.start_server ~sw ~net ~clock (F.Reply_with (fun _ _ ->
      `Too_many_requests, {|{"error":{"message":"fixture refusal","type":"rate_limit_error"}}|})) in
    let auth = F.start_server ~sw ~net ~clock (F.Reply_with (fun _ _ ->
      `Unauthorized, {|{"error":{"message":"fixture refusal","type":"authentication_error"}}|})) in
    let denied = F.start_server ~sw ~net ~clock (F.Reply_with (fun _ _ ->
      `Forbidden, {|{"error":{"message":"fixture refusal","type":"permission_error"}}|})) in
    posts := (fun () -> List.map F.post_count [limited; auth; denied]);
    let snapshot = F.resolver_snapshot ~source:config.base_path
      [ { F.id = "limited"; base_url = limited.base_url }
      ; { F.id = "auth"; base_url = auth.base_url }
      ; { F.id = "denied"; base_url = denied.base_url } ] in
    ignore (F.publish_registry ~lane_id:"quiz/author" ~slot_ids:["limited"; "auth"; "denied"] snapshot
      : Runtime_exact_output_registry.t);
    Lane_addon_host_cycle.register_exact_runner (Server_lane_addon_exact.runner ~base_path:config.base_path);
    fun () -> () in
  let check_wait config reason observed =
    match member "waiting" (host_requests config) with
    | `List [ wait ] ->
        let model = member "model" wait in
        check string "the same request" "limited-request" (text "request_id" wait);
        check string "the configured route" "quiz/author" (text "job" model);
        List.iter (fun code ->
          let field = Printf.sprintf "http_%d_observed" code in
          check bool field observed (member field model |> Yojson.Safe.Util.to_bool)) [429; 401; 403];
        check string "the original reason survives" reason (text "reason" (member "reason" wait));
        check bool "no invented retry time" true (member "until" (member "reason" wait) = `Null)
    | _ -> fail "expected one original wait" in
  with_installation ~owner_setup ~listing:[exact "limited-request"] ~mode:Off (fun clock config worker state _ ->
    await clock (fun () -> cycles config >= 1);
    check_wait config "provider_unavailable" true;
    let sent = !posts () in
    check bool "every provider received the request" true (List.for_all (fun n -> n > 0) sent);
    Lane_addon_host_cycle.register_exact_runner (runner state);
    let before = cycles config in
    publish_lane_change ();
    await clock (fun () -> cycles config > before);
    check_wait config "lane_off" false;
    check (list int) "the host read sent no additional HTTP request" sent (!posts ());
    check int "the package received no invented result" 0 (List.length !(worker.delivered)))

let test_a_request_that_is_not_final_waits_for_the_next_event () =
  with_installation ~listing:[ exact "r2" ] ~mode:Off (fun clock config worker state  _root->
    await clock (fun () -> cycles config >= 1);
    check int "nothing was delivered" 0 (List.length !(worker.delivered));
    (match member "waiting" (host_requests config) with
     | `List [ waiting ] ->
       check string "the waiting request" "r2" (text "request_id" waiting);
       check string "and why" "lane_off" (text "reason" (member "reason" waiting))
     | _ -> fail "the not-final request must show as waiting");
    Eio.Time.sleep clock 0.05;
    check int "no clock asks again" 1 !(state.resolutions);
    state.mode := Answer (`Assoc [ "question", `String "Q?" ]);
    (* Event 4: a publication that changes this installation's add-on lane. *)
    publish_lane_change ();
    await clock (fun () -> List.length !(worker.delivered) = 1);
    check int "the lane change asked again" 2 !(state.resolutions))

(* No lane table answers and the Patchbay is there. The host looks at a ring's
   result as soon as it comes, at the patches when one is saved, and at a walk
   when it ends. The maintenance beat looks at a walk that still runs. *)
let test_a_walk_answers_where_no_lane_table_does () =
  let module Rings = Lane_addon_exact_rings in
  let sent = ref [] and hears = ref Rings.No_walk_listens and stands = ref Rings.Still_running in
  Rings.install_port
    { ring = (fun asked ~on_done ->
        match Eio_context.root_post () with
        | None -> Error Rings.No_server_fiber
        | Some post ->
          sent := (asked.installation_id, asked.request_id, asked.ring) :: !sent;
          post (fun () -> on_done !hears);
          Ok ())
    ; read = (fun _ _ -> !stands) };
  let make_runner _ ~before_dispatch:_ ~after_failed_call:_ ~lane_key:_ ~schema:_ ~size_refused:_ _ =
    Error Exact.Lane_unconfigured in
  let save config id =
    let toml = {|[patch]
name = "A cable for later"
description = ""
enabled = false
operator_authority = false
[[cables]]
id = "tell"
from = "domain:tasks.out.task_created"
to = "keeper:reader.in.inbox"
wake = "carry"
when = "any"
exclude_actor = false
|} in
    match Patchbay_patch_store.save ~config
        ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator"))
        ~replaces:Patchbay_patch_store.Nothing ~id ~toml with
    | Patchbay_patch_store.Saved _ -> ()
    | _ -> fail "the patch was not saved" in
  with_installation ~make_runner ~listing:[ exact "r1" ] (fun clock config worker _state _root ->
    let waits_for expected =
      await clock (fun () -> match member "waiting" (host_requests config) with
        | `List [ waiting ] -> String.equal expected (text "reason" (member "reason" waiting))
        | _ -> false) in
    let rung = list (triple string string int) and first = "quiz", "r1", 1 in
    waits_for "lane_unconfigured";
    check rung "nothing listens yet" [ first ] !sent;
    hears := Rings.Reached ({ patch_id = "quiz-room"; walk_id = "author" }, []);
    save config "quiz-room";
    waits_for "patch_walk_awaited";
    check rung "the saved patch rings the same number" [ first; first ] !sent;
    let manager = Lane_addon_instance.manager config in
    let beat () =
      Lane_addon_configuration_pass.wake_expired_exact_waits manager ~now:(Eio.Time.now clock) in
    let after_a_cycle wake =
      let before = cycles config in
      wake ();
      await clock (fun () -> cycles config > before) in
    let walk_ends how =
      stands := Rings.Ended how;
      match
        ( Patchbay_routing.walk_exits ~config ~patch_id:"quiz-room"
        , Patch_walk_key.of_strings ~patch_id:"quiz-room" ~walk_id:"author" ~event_id:"ring" )
      with
      | Ok reading, Ok key -> reading.Patchbay_walk_host.settled key
      | Error detail, _ | _, Error detail -> fail detail in
    after_a_cycle beat;
    waits_for "patch_walk_awaited";
    walk_ends (Rings.Again Rings.Walk_error);
    waits_for "patch_walk_unanswered";
    after_a_cycle (fun () -> List.iter Lane_addon_instance.wake_host (Lane_addon_instance.entries manager));
    waits_for "patch_walk_unanswered";
    check rung "a failed walk is not asked again before the beat" [ first; first ] !sent;
    stands := Rings.Still_running;
    beat ();
    waits_for "patch_walk_awaited";
    let second = "quiz", "r1", 2 in
    check rung "the beat rings the next number" [ second; first; first ] !sent;
    walk_ends (Rings.Answer {|{"question":"Q?"}|});
    await clock (fun () -> List.length !(worker.delivered) = 1);
    check (list string) "the walk's answer reaches the worker" [ "answered" ]
      (List.map delivered_status !(worker.delivered));
    check rung "and no other ring is sent" [ second; first; first ] !sent;
    hears := Rings.No_walk_listens)

let test_a_request_listed_again_after_delivery_ends_the_cycle () =
  with_installation ~listing:[ exact "r3" ] ~consume:false (fun clock config worker _  _root->
    await clock (fun () -> cycles config >= 1);
    check int "delivered once" 1 (List.length !(worker.delivered));
    match member "issue" (host_requests config) with
    | `Assoc _ as issue ->
      check string "the instance shows it" "relisted_delivered_request" (text "kind" issue);
      check string "for that request" "r3" (text "request_id" issue)
    | _ -> fail "a relisted delivered request must end the cycle with an issue")

(* A refused listing sends no request to a model and is refused again on every
   cycle. One warning says so, and one line says when it is over. *)
let test_a_refused_listing_is_logged_once_and_when_it_is_over () =
  let unknown_key = match exact "r4" with
    | `Assoc fields -> `Assoc (("not_a_key", `String "private worker input") :: fields)
    | _ -> fail "an exact request is an object" in
  with_installation ~listing:[ unknown_key ] (fun clock config worker state _root ->
    await clock (fun () -> cycles config >= 1);
    let instance = match snapshot config |> member "instances" |> Yojson.Safe.Util.to_list with
      | [ live ] -> text "instance_id" live
      | [] | _ :: _ :: _ -> fail "one live instance was expected" in
    let lines () =
      Log.Ring.recent ~limit:Log.Ring.capacity ~module_filter:"LaneAddon" ~order:`Oldest_first ()
      |> List.filter (fun (entry : Log.Ring.entry) ->
        member "event" entry.details = `String "host_requests"
        && member "instance_id" entry.details = `String instance)
      |> List.map (fun (entry : Log.Ring.entry) -> entry.level = Log.Warn, entry.message) in
    let named text = Printf.sprintf "quiz-package instance %s: %s" instance text in
    let refused = true, named "its requests to MASC are not all handled: listing_refused" in
    check string "the instance shows it" "listing_refused" (text "kind" (member "issue" (host_requests config)));
    check (list (pair bool string)) "one warning, without the worker's input" [ refused ] (lines ());
    publish_lane_change ();
    await clock (fun () -> cycles config >= 2);
    check (list (pair bool string)) "the next refused cycle adds no line" [ refused ] (lines ());
    check int "no request reached a model" 0 !(state.resolutions);
    worker.listing := [];
    publish_lane_change ();
    await clock (fun () -> member "issue" (host_requests config) = `Null);
    check (list (pair bool string)) "a line says when it is over"
      [ refused; false, named "its requests to MASC are handled again after listing_refused" ] (lines ()))

(* One pass walks every page of the listing. *)
let paged_manifest = manifest_with_world "host_request_pages=true\n"

let answered ~validate =
  match validate (`Assoc [ "question", `String "Q?" ]) with
  | Ok output -> executed (Exact.Call_ended (Exact.Answered { output; answered_by = Exact.Slot "fixture"; usage = None }))
  | Error detail -> executed (Exact.Call_ended (Exact.Invalid_output { detail }))

(* Every request stays not final, so a cycle is one pass. *)
let not_final state ~before_dispatch:_ ~after_failed_call:_ ~lane_key:_ ~schema:_ ~size_refused:_ _ =
  incr state.resolutions;
  Error Exact.Lane_off

let test_a_paged_listing_is_read_to_an_empty_page () =
  let asked = ref [] in
  let page ~after requests = asked := after :: !asked; pages_of 1 ~after requests in
  with_installation ~make_runner:not_final ~manifest:paged_manifest ~page
    ~listing:[ exact "b"; exact "c"; exact "a" ]
    (fun clock config _worker state _root ->
      await clock (fun () -> cycles config >= 1);
      check (list (option string)) "each page after the last id of the page before, to an empty one"
        [ None; Some "a"; Some "b"; Some "c" ] (List.filteri (fun index _ -> index < 4) (List.rev !asked));
      check int "each request was asked once" 3 !(state.resolutions))

let test_a_one_answer_worker_is_asked_without_a_cursor () =
  let asked = ref [] in
  let page ~after requests = asked := after :: !asked; one_answer ~after requests in
  with_installation ~make_runner:not_final ~page ~listing:[ exact "b"; exact "a" ]
    (fun clock config _worker state _root ->
      await clock (fun () -> cycles config >= 1);
      check bool "no cursor is sent" true (List.for_all Option.is_none !asked);
      check int "each request was asked once" 2 !(state.resolutions))

let test_a_waiting_request_does_not_take_the_turn_of_the_next_page () =
  (* The request of the first page is asked first and stays not final. *)
  let make_runner state ~before_dispatch:_ ~after_failed_call:_ ~lane_key:_ ~schema:_ ~size_refused:_ _ =
    incr state.resolutions;
    if !(state.resolutions) = 1 then Error Exact.Lane_off else Ok answered in
  with_installation ~make_runner ~manifest:paged_manifest ~page:(pages_of 1)
    ~listing:[ exact "page-1"; exact "page-2" ]
    (fun clock config worker state _root ->
      await clock (fun () -> cycles config >= 1);
      check (list string) "the request of the second page is delivered in the same cycle" [ "page-2" ]
        (List.map (text "request_id") !(worker.delivered));
      (match member "waiting" (host_requests config) with
       | `List [ waiting ] ->
         check string "the request of the first page waits" "page-1" (text "request_id" waiting)
       | _ -> fail "the not-final request must show as waiting");
      check int "each request was asked once" 2 !(state.resolutions))

let test_rechecking_a_wait_does_not_hide_its_neighbours () =
  let pending, release = Eio.Promise.create () and inside, signal = Eio.Promise.create () in
  let checking, check_started = Eio.Promise.create () and checked, finish_check = Eio.Promise.create () in
  let first = 2_000_000_000. and later = 2_000_000_150. in
  let make_runner state : Exact.runner =
    fun ~before_dispatch:_ ~after_failed_call:_ ~lane_key:_ ~schema:_ ~size_refused:_ request ->
      incr state.resolutions;
      match !(state.mode) with
      | Off -> Error (Exact.Every_slot_held { until = first })
      | Answer _ ->
        match request.request_id with
        | "a" | "d" -> Ok answered
        | "b" ->
          Eio.Promise.resolve check_started ();
          Eio.Promise.await checked;
          Error (Exact.Every_slot_held { until = later })
        | "c" -> Ok (fun ~validate ->
            Eio.Promise.resolve signal ();
            Eio.Promise.await pending;
            answered ~validate)
        | _ -> fail "unexpected request" in
  let waits config =
    member "waiting" (host_requests config) |> Yojson.Safe.Util.to_list
    |> List.map (fun row ->
      text "request_id" row, Yojson.Safe.Util.to_number (member "until" (member "reason" row))) in
  let ids = [ "a"; "broken"; "b"; "c"; "d" ] in
  with_installation ~make_runner ~mode:Off ~listing:(List.map exact ids)
    (fun clock config worker state _root ->
      await clock (fun () -> cycles config >= 1);
      let check_waits = check (list (pair string (float 0.))) in
      check_waits "all requests held" (List.map (fun id -> id, first) ids) (waits config);
      (* A malformed retained link fails before resolving a runner. *)
      let instance = List.hd (Lane_addon_inventory.live_instances ~config) in
      Lane_addon_store.save_host_result (Lane_addon_instance.manager config).store
        ~instance_id:instance.instance_id ~request_id:"broken" (`Assoc []) |> unwrap;
      state.mode := Answer `Null;
      publish_lane_change ();
      Eio.Promise.await checking;
      let resolving = waits config in
      Eio.Promise.resolve finish_check ();
      Eio.Promise.await inside;
      let during = waits config in
      Eio.Promise.resolve release ();
      check_waits "the failed restore no longer waits, the availability check still does"
        [ "b", first; "c", first; "d", first ] resolving;
      check_waits "delivered a and running c no longer wait, b has a new time and d is untouched"
        [ "b", later; "d", first ] during;
      await clock (fun () -> cycles config >= 2);
      check_waits "only the new hold remains" [ "b", later ] (waits config);
      let issue = member "issue" (host_requests config) in
      check (pair string string) "the same cycle reports just the failed restore"
        ("result_delivery_failed", "broken") (text "kind" issue, text "request_id" issue);
      check (list string) "only the three available requests were delivered once"
        [ "a"; "c"; "d" ] (List.map (text "request_id") !(worker.delivered) |> List.sort String.compare))

let test_requests_of_two_pages_run_side_by_side () =
  let entered = ref 0 in
  let together, reached = Eio.Promise.create () and released, release = Eio.Promise.create () in
  let make_runner state ~before_dispatch:_ ~after_failed_call:_ ~lane_key:_ ~schema:_ ~size_refused:_ _ =
    incr state.resolutions;
    Ok (fun ~validate ->
      incr entered;
      if !entered = 2 then Eio.Promise.resolve reached ();
      Eio.Promise.await released;
      answered ~validate) in
  with_installation ~make_runner ~manifest:paged_manifest ~page:(pages_of 1)
    ~declaration:side_by_side_declaration ~listing:[ exact "page-1"; exact "page-2"; exact "page-3" ]
    (fun clock _config worker state _root ->
      (* Two calls are under way at once only when the walk read the second
         page while the request of the first was still running. *)
      Eio.Promise.await together;
      check int "the request of the third page waits for a free place" 2 !(state.resolutions);
      Eio.Promise.resolve release ();
      await clock (fun () -> List.length !(worker.delivered) = 3))

let held_pair ?third () =
  let ready, both_started = Eio.Promise.create () in
  let first, release_first = Eio.Promise.create () in
  let second, release_second = Eio.Promise.create () in
  let entered = ref 0 in
  let make_runner state ~before_dispatch:_ ~after_failed_call:_ ~lane_key:_ ~schema:_ ~size_refused:_ _ =
    incr state.resolutions;
    Ok (fun ~validate ->
      incr entered;
      if !entered = 2 then Eio.Promise.resolve both_started ();
      Eio.Promise.await (match !entered, third with
        | 1, _ -> first | 2, _ -> second | 3, Some last -> last
        | _, _ -> fail "an unexpected request started");
      answered ~validate) in
  make_runner, ready, release_first, release_second

let result_row lane_id id fields =
  { Lane_addon_types.id; lane_id; kind = Value;
    title = "Ready"; observed_at = 1.; subject_id = id;
    clock = None; actor = None; fields; evidence = []; related_ids = [] }

let delivered_rows worker =
  List.map (fun result ->
    let id = text "request_id" result in
    result_row "ready" id ["request", `String id]) !(worker.delivered)

let published_requests config =
  member "rows" (snapshot config) |> Yojson.Safe.Util.to_list
  |> List.filter_map (fun row ->
    Yojson.Safe.Util.to_string_option (member "request" (member "fields" row)))
  |> List.sort String.compare

(* Read the committed rows a downstream subscriber can see. The second
   request cannot finish until the first row is visible. A callback that
   only announces receipt without publishing the row cannot pass. *)
let test_committed_result_precedes_a_blocked_peer () =
  let make_runner, ready, release_first, release_second = held_pair () in
  let announcements = ref [] in
  let owner_setup _clock _config =
    Lane_addon_instance_record.install_observation_committed_observer
      (fun ~base_path:_ ~run_id:_ ~installation_id ~instance_id:_ ~seq ~output_ids ->
        if installation_id = "quiz" then announcements := (seq, output_ids) :: !announcements);
    fun () -> Lane_addon_instance_record.install_observation_committed_observer
      (fun ~base_path:_ ~run_id:_ ~installation_id:_ ~instance_id:_ ~seq:_ ~output_ids:_ -> ()) in
  let manifest = paged_manifest ^ {|
[world.outputs]
ready={lanes=["ready"]}
settled={lanes=["settled"]}
|} in
  with_installation ~make_runner ~manifest ~page:(pages_of 1) ~owner_setup
    ~declaration:side_by_side_declaration ~listing:[exact "a"; exact "b"]
    (fun clock config worker state _root ->
      Eio.Promise.await ready;
      (* A separate port changes only on the final read. Its callback
         proves that the row comparison for that read actually finished. *)
      worker.observe_rows := (fun () ->
        let rows = delivered_rows worker in
        if cycles config < 2 then rows
        else result_row "settled" "done" [] :: rows);
      let published () = published_requests config in
      Eio.Promise.resolve release_first ();
      await clock (fun () -> List.length (published ()) = 1 && !announcements <> []);
      check (list (list string)) "the Patchbay callback received the changed port"
        [["ready"]] (List.map snd !announcements);
      check int "the first walk is still open" 0 (cycles config);
      check (list string) "the visible row is the delivered request"
        (List.map (text "request_id") !(worker.delivered)) (published ());
      publish_lane_change ();
      publish_lane_change ();
      Eio.Promise.resolve release_second ();
      await clock (fun () -> List.exists (fun (_, ids) -> List.mem "settled" ids) !announcements);
      check (list (list string)) "the final read rings only its own port"
        [["ready"]; ["ready"]; ["settled"]] (List.rev_map snd !announcements);
      check (list string) "both results are visible" ["a"; "b"] (published ());
      check int "the two later signals coalesced" 2 (cycles config);
      check int "publication has not run either request again" 2 !(state.resolutions);
      check int "each accepted result was delivered once" 2 (List.length !(worker.delivered)))

(* A second result arrives after a reader captured the first row but
   before it returned. The third request holds the walk open, so only
   a fresh read of the worker can make both rows visible. *)
let test_acceptance_during_a_read_remains_due () =
  let third, release_third = Eio.Promise.create () in
  let make_runner, ready, release_first, release_second = held_pair ~third () in
  with_installation ~make_runner ~manifest:paged_manifest ~page:(pages_of 1)
    ~declaration:side_by_side_declaration ~listing:[exact "a"; exact "b"; exact "c"]
    (fun clock config worker state _root ->
      Eio.Promise.await ready;
      let captured, capture = Eio.Promise.create () in
      let resume, return = Eio.Promise.create () in
      worker.observe_rows := (fun () ->
        let rows = delivered_rows worker in
        if List.length rows = 1 then (
          worker.observe_rows := (fun () -> delivered_rows worker);
          Eio.Promise.resolve capture ();
          Eio.Promise.await resume);
        rows);
      Eio.Promise.resolve release_first ();
      Eio.Promise.await captured;
      Eio.Promise.resolve release_second ();
      await clock (fun () -> List.length !(worker.delivered) = 2);
      Eio.Promise.resolve return ();
      await clock (fun () -> List.length (published_requests config) = 2);
      check int "no final read has run" 0 (cycles config);
      Eio.Promise.resolve release_third ();
      await clock (fun () -> published_requests config = ["a"; "b"; "c"]);
      check int "no duplicate invocation" 3 !(state.resolutions))

let board_granted = "operator_authority=true\n" ^ declaration ^ {|[[binding.records]]
source_id="board"
kind="board"
visibilities=["public"]
|}

let sampling_interface = "[interface]\nmodel_access=\"host_sampling\"\n"
let sampling_owner _clock _config =
  Lane_addon_worker_backend.register_sampling_factory (fun ~store ~instance_id ~package ~binding:_ ->
    Lane_addon_sampling.create ~store ~package ~instance_id ~route:"fixture"
      ~invoke:(fun ~route:_ ~request:_ _ -> Error "unexpected model call") ());
  fun () -> ()

let step_schema = Yojson.Safe.from_string {|
    {"type":"object","required":["context","request_id","action"],"additionalProperties":false,
     "properties":{
       "context":{"type":"object","required":["instance_id","incarnation"],"additionalProperties":false,
         "properties":{"instance_id":{"type":"string"},"incarnation":{"type":"string"}}},
       "request_id":{"type":"string"},
       "action":{"type":"object","properties":{"step":{"type":"integer"}},
         "required":["step"],"additionalProperties":false}}}|}

(* Exercise the queue boundary in LaneHostProgress.Composition with an
   installed package. Queue an action while two requests are open and
   ask for another walk. The first result can be published only in the
   ordinary case. Neither walk may dispatch the action twice. *)
let test_action_before_repeat_walk ~sampling () =
  let manifest =
    manifest_with_world ~acting:true "[world.actions]\ntool=\"lane_act\"\n"
    ^ (if sampling then sampling_interface else "") in
  let make_runner, ready, release_first, release_second = held_pair () in
  let events = ref [] in
  let before_listing requests =
    (* After delivering results the first walk reads again until no
       request was delivered on that pass. A new walk starts separately. *)
    events := `Listing (List.map (text "request_id") requests) :: !events
  in
  let perform arguments =
    events := `Action (text "request_id" arguments) :: !events;
    Ok { Lane_addon_action.status = Package_confirmed; result = `Assoc []
       ; output = Some {rows = []; coverage = []} }
  in
  with_installation ~manifest ~before_listing ~action:(step_schema, perform)
    ~make_runner ~declaration:side_by_side_declaration ~listing:[exact "a"; exact "b"]
    ?owner_setup:(if sampling then Some sampling_owner else None)
    (fun clock config worker state _root ->
      Eio.Promise.await ready;
      worker.observe_rows := (fun () -> delivered_rows worker);
      let instance = List.hd (Lane_addon_inventory.live_instances ~config) in
      let request_id = "queued-during-walk" in
      let fields = ["instance_id", `String instance.instance_id; "request_id", `String request_id] in
      let call operation extra =
        Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
          ~caller:"operator" ~access:Lane_addon_sources.Operator_configuration
          ~config ~operation (`Assoc (fields @ extra))
        |> Result.map_error Lane_addon_operation.error_to_string |> unwrap
      in
      let act () =
        call Lane_addon_operation.Act ["expected_incarnation", `String instance.incarnation;
                          "action", `Assoc ["step", `Int 1]]
      in
      check string "an admitted action is still queued" "queued" (text "state" (act ()));
      (* Finishing an action requests a walk too. Establish the older
         request before releasing either peer, while no action can run. *)
      let coalesced () =
        snapshot config |> member "instances" |> Yojson.Safe.Util.to_list
        |> List.find (fun row -> text "instance_id" row = instance.instance_id)
        |> member "coalesced_wakes" |> Yojson.Safe.Util.to_int
      in
      let before = coalesced () in
      publish_lane_change ();
      publish_lane_change ();
      check bool "a repeat walk is already pending" true (coalesced () > before);
      Eio.Promise.resolve release_first ();
      if sampling then (
        await clock (fun () -> List.length !(worker.delivered) = 1);
        check int "no per-result sampling" 0 !(worker.observations))
      else await clock (fun () -> List.length (published_requests config) = 1);
      check string "the repeated request names the queued receipt" "queued"
        (text "state" (act ()));
      check bool "no action while a peer is open" true (!events = [`Listing ["a";"b"]]);
      Eio.Promise.resolve release_second ();
      await clock (fun () -> cycles config >= 2);
      check string "receipt settled in the same worker" "confirmed"
        (text "state" (call Lane_addon_operation.Action_status []));
      check int "the repeat did not re-execute either request" 2 !(state.resolutions);
      check bool "one call between the two walks" true
        (List.rev !events =
           [`Listing ["a";"b"]; `Listing []; `Action request_id; `Listing []]))

let test_sampling_preserves_one_read_across_walks () =
  let make_runner, ready, release_first, release_second = held_pair () in
  with_installation ~make_runner ~manifest:(paged_manifest ^ sampling_interface)
    ~owner_setup:sampling_owner ~page:(pages_of 1) ~declaration:("max_exact_in_flight=2\n" ^ board_granted)
    ~listing:[exact "a"; exact "b"] (fun clock config worker state _root ->
      Eio.Promise.await ready;
      publish_lane_change ();
      publish_lane_change ();
      Eio.Promise.resolve release_first ();
      await clock (fun () -> List.length !(worker.delivered) = 1);
      check int "no extra sampling observation during the walk" 0 !(worker.observations);
      Eio.Promise.resolve release_second ();
      await clock (fun () -> cycles config >= 2 && !(worker.observations) > 0);
      check int "the two walks share one observation" 1 !(worker.observations);
      check int "repeated signals coalesced" 2 (cycles config);
      check int "each request ran once" 2 !(state.resolutions))

let test_host_cycle_bounds_passes_and_services_queued_action () =
  let manifest =
    manifest_with_world ~acting:true "[world.actions]\ntool=\"lane_act\"\n"
    ^ sampling_interface in
  let delivered_count = ref 0 in
  let delivered_at_action = ref None in
  let perform _arguments =
    delivered_at_action := Some !delivered_count;
    Ok { Lane_addon_action.status = Package_confirmed; result = `Assoc []
       ; output = Some {rows = []; coverage = []} } in
  with_installation ~manifest ~action:(step_schema, perform) ~owner_setup:sampling_owner
    (fun clock config worker _state _root ->
      await clock (fun () -> cycles config >= 1);
      let base_cycles = cycles config in
      let instance = List.hd (Lane_addon_inventory.live_instances ~config) in
      let request_id = "action-during-long-chain" in
      let fields = ["instance_id", `String instance.instance_id; "request_id", `String request_id] in
      let call operation extra =
        Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
          ~caller:"operator" ~access:Lane_addon_sources.Operator_configuration
          ~config ~operation (`Assoc (fields @ extra))
        |> Result.map_error Lane_addon_operation.error_to_string |> unwrap in
      let first_delivered, resolve_first = Eio.Promise.create () in
      let proceed, resolve_proceed = Eio.Promise.create () in
      worker.on_deliver := (fun _ ->
        incr delivered_count;
        let n = !delivered_count in
        if n = 1 then (
          Eio.Promise.resolve resolve_first ();
          Eio.Promise.await proceed);
        if n < 70 then
          worker.listing := [exact (Printf.sprintf "step-%03d" (n + 1))]);
      worker.listing := [exact "step-001"];
      publish_lane_change ();
      Eio.Promise.await first_delivered;
      let queued =
        call Lane_addon_operation.Act ["expected_incarnation", `String instance.incarnation;
                          "action", `Assoc ["step", `Int 1]] in
      check string "action is queued while pass loop is running" "queued" (text "state" queued);
      Eio.Promise.resolve resolve_proceed ();
      await clock (fun () -> !delivered_count = 70 && cycles config >= base_cycles + 2);
      check (option int) "queued action ran at pass bound before remaining steps"
        (Some 64) !delivered_at_action;
      check string "queued action settled confirmed" "confirmed"
        (text "state" (call Lane_addon_operation.Action_status []));
      check int "all 70 chained requests completed across bounded cycles" 70
        (List.length !(worker.delivered)))

let test_maintenance_delivers_after_preparation () =
  let reading = ref true in
  let page ~after requests =
    match after with
    | None when !reading -> `Assoc ["requests", `List []; "preparing", `Bool true]
    | None | Some _ -> pages_of 1 ~after requests in
  with_installation ~manifest:paged_manifest ~page
    (fun clock config worker state root ->
      let entry = List.hd (Lane_addon_instance.entries (Lane_addon_instance.manager config)) in
      let quiet () = entry.host_progress = Lane_host_progress_laws.Quiet in
      let directory = Filename.concat root ".masc/config/lane-addons" in
      let maintain () = Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> unwrap in
      await clock (fun () -> cycles config >= 1 && !(worker.observations) >= 1 && quiet ());
      let waiting = host_requests config in
      check bool "there is more work despite the empty page" true
        (member "preparing" waiting = `Bool true && member "waiting_complete" waiting = `Bool false);
      check int "the empty page did not dispatch a model" 0 !(state.resolutions);
      let before = cycles config in
      maintain ();
      await clock (fun () -> cycles config > before && quiet ());
      check int "another empty page waits for another maintenance pass" (before + 1) (cycles config);
      (* Finishing the remote read changes only the worker's listing.
         No publication, tool call or wake is injected into the host. *)
      worker.listing := [exact "prepared"];
      reading := false;
      maintain ();
      await clock (fun () -> !(worker.delivered) <> [] && quiet ());
      check (list string) "the prepared request was answered once" ["prepared"]
        (List.map (text "request_id") !(worker.delivered));
      check int "only one resolution" 1 !(state.resolutions);
      let complete = host_requests config in
      check bool "the next head ended preparation" true
        (member "preparing" complete = `Bool false && member "waiting_complete" complete = `Bool true);
      maintain ();
      check bool "maintenance no longer requests a listing" true (quiet ()))

let test_maintenance_reaches_a_ready_tail () =
  let id n = Printf.sprintf "page-%03d" n in
  let listing = List.init 65 (fun index -> exact (id (index + 1))) in
  let make_runner _ ~before_dispatch:_ ~after_failed_call:_ ~lane_key:_ ~schema:_ ~size_refused:_ (request : Exact.request) =
    if request.request_id = id 65 then Ok answered else Error Exact.Lane_off in
  with_installation ~make_runner ~manifest:paged_manifest ~page:(pages_of 1) ~listing
    (fun clock config worker _state root ->
      await clock (fun () -> cycles config >= 1 && !(worker.observations) >= 1);
      let directory = Filename.concat root ".masc/config/lane-addons" in
      let maintain () =
        ignore (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> unwrap) in
      maintain ();
      await clock (fun () -> cycles config >= 2);
      check (list string) "the first 64 waits did not hide the ready tail" [id 65]
        (List.map (text "request_id") !(worker.delivered));
      await clock (fun () -> cycles config >= 3);
      maintain ();
      await clock (fun () -> cycles config >= 4);
      check (list string) "one delivery across the resumed walk and rescan" [id 65]
        (List.map (text "request_id") !(worker.delivered));
      check bool "all 64 remaining waits fit the listing" true
        (member "waiting_complete" (host_requests config) = `Bool true))

let test_new_hint_before_an_interrupted_tail () =
  let id n = Printf.sprintf "page-%03d" n in
  let listing = List.init 129 (fun index -> exact (id (index + 1))) in
  let ready = ref false and broken = ref true and starts = ref 0 in
  let make_runner _ ~before_dispatch:_ ~after_failed_call:_ ~lane_key:_ ~schema:_ ~size_refused:_ (request : Exact.request) =
    if !ready && List.mem request.request_id [id 1; id 129] then Ok answered else Error Exact.Lane_off in
  let page ~after requests =
    if after = None then incr starts;
    if !broken && after = Some (id 128) then one_answer ~after [exact (id 128)]
    else pages_of 1 ~after requests in
  with_installation ~make_runner ~manifest:paged_manifest ~page ~listing
    (fun clock config worker _state root ->
      let directory = Filename.concat root ".masc/config/lane-addons" in
      let sent () = List.map (text "request_id") !(worker.delivered) in
      await clock (fun () -> cycles config >= 1);
      ignore (reconcile config directory);
      await clock (fun () -> cycles config >= 2);
      check bool "an incomplete view is identified" true
        (member "waiting_complete" (host_requests config) = `Bool false);
      ready := true;
      publish_lane_change ();
      await clock (fun () -> member "issue" (host_requests config) <> `Null);
      check string "the saved cursor was resumed and a regressing page refused" "listing_refused"
        (text "kind" (member "issue" (host_requests config)));
      check (list string) "the new hint reached the head before the interrupted tail" [id 1] (sent ());
      let prior = !starts in
      broken := false;
      worker.listing := [exact (id 129)];
      publish_lane_change ();
      await clock (fun () -> List.length (sent ()) = 2 && member "issue" (host_requests config) = `Null);
      check bool "a failed walk restarts without a cursor" true (!starts > prior);
      check (list string) "recovery did not redeliver the first result" [id 129; id 1] (sent ()))

(* Hold the final observation so maintenance can queue a continuation
   without letting the actor start it. A new hint should reach page 1
   first. Two more hints for page 2 must still give the tail one turn. *)
let test_hint_with_a_queued_continuation ~during_recheck () =
  let id n = Printf.sprintf "page-%03d" n in
  let first_ready = ref false and second_ready = ref false in
  let tail_checked = ref false and second_after_tail = ref false in
  let hint_again () =
    second_ready := true;
    publish_lane_change ();
    publish_lane_change () in
  let page ~after requests =
    if during_recheck && !first_ready && not !second_ready && after = Some (id 3) then
      hint_again ();
    pages_of 1 ~after requests in
  let make_runner _ ~before_dispatch:_ ~after_failed_call:_ ~lane_key:_ ~schema:_ ~size_refused:_ (request : Exact.request) =
    if request.request_id = id 100 then tail_checked := true;
    if !second_ready && request.request_id = id 2 then second_after_tail := !tail_checked;
    (* In the queued case the entire tail window waits. The second
       hint alone must be enough to schedule another head check. *)
    if (!first_ready && request.request_id = id 1)
       || (!second_ready && request.request_id = id 2)
       || (during_recheck && request.request_id = id 100)
       || request.request_id = id 180
    then Ok answered else Error Exact.Lane_off in
  with_installation ~make_runner ~manifest:paged_manifest ~page
    (fun clock config worker _state root ->
      await clock (fun () -> cycles config >= 1 && !(worker.observations) >= 1);
      let initial = cycles config in
      let observed, signal = Eio.Promise.create () in
      let resume, release = Eio.Promise.create () in
      worker.observe_rows := (fun () ->
        let completed = cycles config - initial in
        if completed = 1 && not !first_ready then (
          Eio.Promise.resolve signal ();
          Eio.Promise.await resume);
        if completed = 2 && not during_recheck && not !second_ready then hint_again ();
        []);
      worker.listing := List.init 180 (fun index -> exact (id (index + 1)));
      publish_lane_change ();
      Eio.Promise.await observed;
      let directory = Filename.concat root ".masc/config/lane-addons" in
      ignore (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> unwrap);
      first_ready := true;
      publish_lane_change ();
      Eio.Promise.resolve release ();
      let sent () = List.rev_map (text "request_id") !(worker.delivered) in
      await clock (fun () -> cycles config >= initial + 2);
      check bool "a hint preempts maintenance" true (List.mem (id 1) (sent ()));
      await clock (fun () -> List.mem (id 180) (sent ()));
      check bool "the second hint did not preempt the saved tail" true !second_after_tail;
      check (list string) "a single tail window separates head checks"
        (if during_recheck then [id 1; id 100; id 2; id 180] else [id 1; id 2; id 180])
        (sent ()))

(* A sampling worker publishes only after all requested walks. Its next
   observation therefore tells us whether a hint survived a failed page
   without sending another event or relying on a maintenance pulse. *)
let test_pending_hint_survives_a_failed_tail () =
  let id n = Printf.sprintf "page-%03d" n in
  let listing = List.init 65 (fun i -> exact (id (i + 1))) in
  let rechecking = ref false and hinted = ref false and refused = ref false in
  let make_runner _ ~before_dispatch:_ ~after_failed_call:_ ~lane_key:_ ~schema:_ ~size_refused:_ (request : Exact.request) =
    if !hinted && request.request_id = id 1 then Ok answered else Error Exact.Lane_off in
  let page ~after requests =
    if !rechecking && not !hinted && after = Some (id 2) then (
      hinted := true;
      publish_lane_change ());
    if !hinted && not !refused && after = Some (id 64) then (
      refused := true;
      one_answer ~after [exact (id 64)])
    else pages_of 1 ~after requests in
  with_installation ~make_runner ~manifest:(paged_manifest ^ sampling_interface)
    ~owner_setup:sampling_owner ~page ~listing
    (fun clock config worker _state _root ->
      await clock (fun () -> cycles config >= 1 && !(worker.observations) >= 1);
      let before = !(worker.observations) in
      let delivered_after_failure = ref false in
      worker.on_deliver := (fun _ -> delivered_after_failure := !refused);
      rechecking := true;
      publish_lane_change ();
      await clock (fun () -> !refused && !(worker.observations) > before);
      check bool "the interrupted tail preceded the delivery" true !delivered_after_failure;
      check (list string) "the earlier request completed without another hint"
        [id 1] (List.map (text "request_id") !(worker.delivered));
      check bool "the retry cleared the failed page"
        true (member "issue" (host_requests config) = `Null))

let test_host_cycle_bounds_endless_pages () =
  let page_calls = ref 0 in
  let endless_page ~after _requests =
    incr page_calls;
    let next = match after with
      | None -> 1
      | Some cursor ->
          int_of_string (String.sub cursor 2 (String.length cursor - 2)) + 1 in
    `Assoc [ "requests", `List [ exact (Printf.sprintf "p-%06d" next) ] ] in
  with_installation ~make_runner:not_final ~manifest:(paged_manifest ^ sampling_interface)
    ~owner_setup:sampling_owner ~page:endless_page
    (fun clock config worker _state _root ->
      await clock (fun () -> cycles config >= 1 && !(worker.observations) >= 1);
      check int "page bound stops an endless waiting listing in one cycle" 64 !page_calls;
      check bool "host_sampling observation ran after bounded page cycle" true
        (!(worker.observations) >= 1))

let test_sampling_reader ~join () =
  let make_runner, ready, release_first, release_second = held_pair () in
  let readers = ref [] in
  let reader_observed id _sources = readers := id :: !readers in
  with_installation ~make_runner ~manifest:paged_manifest ~page:(pages_of 1)
    ~owner_setup:sampling_owner ~reader_observed ~declaration:side_by_side_declaration
    (fun clock config worker state root ->
      let installed id view =
        member "instances" view |> Yojson.Safe.Util.to_list
        |> List.find_opt (fun item ->
          member "id" (member "configuration" item) = `String id)
        |> Option.value ~default:`Null in
      let seq view id = member "observation_seq" (installed id view)
        |> Yojson.Safe.Util.to_int_option |> Option.value ~default:0 in
      let settled view id =
        let item = installed id view in
        seq view id > 0 && member "kind" (member "phase" item) = `String "attached"
        && member "observation_pending" item = `Bool false in
      await clock (fun () -> cycles config = 1 && settled (snapshot config) "quiz");
      let directory = Filename.concat root ".masc/config/lane-addons" in
      let declare name interface upstream =
        write (Filename.concat root (".masc/" ^ name ^ ".toml"))
          (Printf.sprintf {|id="%s-package"
revision="1"
title="Read output"
contributions=["observe"]
image="fixture/image"
command=["fixture"]
[resources]
cpus=0.5
memory_bytes=67108864
pids=16
max_reply_bytes=4096
%s|} name interface);
        let sources = match upstream with
          | None -> "[]"
          | Some id -> Printf.sprintf
              {|[{source_id="upstream",kind="lane_output",installation_id=%S,selection="latest_completed"}]|} id in
        let file = Filename.concat directory (name ^ ".toml") in
        write file (Printf.sprintf {|id=%S
run_id="quiz-world"
manifest_path="../../%s.toml"
[binding]
sources=%s
|} name name sources);
        file in
      let attach name interface source =
        let file = declare name interface source in
        ignore (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> unwrap);
        await clock (fun () -> settled (snapshot config) name);
        file in
      let bridge = attach "bridge" "" (Some "quiz") in
      let attach_viewer () =
        attach "viewer" sampling_interface
          (match join with `Unrelated -> None | `Early | `During_read -> Some "bridge") in
      let viewer = if join = `During_read then None else Some (attach_viewer ()) in
      let initial = seq (snapshot config) "quiz" in
      worker.listing := [exact "a"; exact "b"];
      publish_lane_change ();
      Eio.Promise.await ready;
      let entered, enter = Eio.Promise.create () and released, release = Eio.Promise.create () in
      worker.observe_rows := (fun () ->
        worker.observe_rows := (fun () -> []);
        Eio.Promise.resolve enter ();
        Eio.Promise.await released;
        []);
      Eio.Promise.resolve release_first ();
      Eio.Promise.await entered;
      let viewer = match viewer with Some path -> path | None -> attach_viewer () in
      let before = snapshot config in
      readers := [];
      Eio.Promise.resolve release ();
      await clock (fun () -> seq (snapshot config) "quiz" > initial);
      check (list string) "progress did not trigger source reads" [] !readers;
      Eio.Promise.resolve release_second ();
      let expected = if join = `Unrelated then ["bridge"] else ["viewer"; "bridge"] in
      await clock (fun () ->
        let view = snapshot config in
        List.for_all (settled view) ["quiz"; "bridge"; "viewer"] &&
        member "cycles" (member "host_requests" (installed "quiz" view)) = `Int 2 &&
        List.for_all (fun id -> seq view id > seq before id) expected);
      let after = snapshot config in
      List.iter (fun id ->
        check int ("committed reads for " ^ id)
          (if List.mem id expected then 1 else 0) (seq after id - seq before id))
        ["bridge"; "viewer"];
      check (list string) "only the final read wakes the connected readers" expected !readers;
      check int "each request ran once" 2 !(state.resolutions);
      Sys.remove viewer;
      Sys.remove bridge)

let test_a_page_that_does_not_rise_above_its_cursor_ends_the_cycle () =
  let listings = ref 0 in
  let released, release = Eio.Promise.create () in
  (* The call is still under way when the next page is read, so a walk that
     took the request from that page too would start it a second time. *)
  let make_runner state ~before_dispatch:_ ~after_failed_call:_ ~lane_key:_ ~schema:_ ~size_refused:_ _ =
    incr state.resolutions;
    Eio.Promise.await released;
    Error Exact.Lane_off in
  (* Every page carries the one request, whatever the cursor. *)
  let page ~after requests = incr listings; one_answer ~after requests in
  with_installation ~make_runner ~manifest:paged_manifest ~page ~declaration:side_by_side_declaration
    ~listing:[ exact "twice" ]
    (fun clock config _worker state _root ->
      await clock (fun () -> !listings = 2);
      Eio.Promise.resolve release ();
      await clock (fun () -> cycles config >= 1);
      check int "the request started once" 1 !(state.resolutions);
      match member "issue" (host_requests config) with
      | `Assoc _ as issue -> check string "the instance shows it" "listing_refused" (text "kind" issue)
      | _ -> fail "a page that repeats a request must end the cycle with an issue")

let test_a_result_larger_than_the_frame_is_delivered_as_its_size () =
  let long = `Assoc [ "question", `String (String.make 5000 'q') ] in
  with_installation ~listing:[ exact "r4" ] ~mode:(Answer long) (fun clock config worker _  _root->
    await clock (fun () -> cycles config >= 1);
    match !(worker.delivered) with
    | [ arguments ] ->
      check string "the result does not fit" "result_exceeds_frame" (delivered_status arguments);
      check bool "and names its size" true
        (match member "bytes" (member "result" arguments) with `Int bytes -> bytes > 4096 | _ -> false)
    | delivered -> failf "expected one delivery, got %d" (List.length delivered))

let test_a_listing_with_an_unknown_kind_is_refused_whole () =
  let ask = `Assoc [ "kind", `String "ask"; "request_id", `String "q1" ] in
  with_installation ~listing:[ exact "r5"; ask ] (fun clock config worker state  _root->
    await clock (fun () -> cycles config >= 1);
    check int "nothing was run" 0 !(state.resolutions);
    check int "nothing was delivered" 0 (List.length !(worker.delivered));
    match member "issue" (host_requests config) with
    | `Assoc _ as issue -> check string "the instance shows it" "listing_refused" (text "kind" issue)
    | _ -> fail "an unknown request kind must refuse the listing")

let test_failed_binding_holds_the_first_walk () =
  let manifest = manifest_with_world ~acting:true "[world.actions]\ntool=\"lane_act\"\n" in
  let actions = ref 0 in
  let perform _ =
    incr actions;
    Ok { Lane_addon_action.status = Package_confirmed; result = `Assoc []
       ; output = Some { rows = []; coverage = [] } } in
  with_installation ~manifest ~declaration:board_granted ~listing:[exact "pending"]
    ~observe_error:"binding refused" ~action:(step_schema, perform)
    (fun clock config worker state _root ->
      let entry = List.hd (Lane_addon_instance.entries (Lane_addon_instance.manager config)) in
      let id = `String entry.instance_id in
      let call operation fields =
        Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
          ~caller:"operator" ~access:Lane_addon_sources.Operator_configuration
          ~config ~operation (`Assoc (("instance_id", id) :: fields)) in
      let request = ["request_id", `String "after-binding"] in
      let act () = call Lane_addon_operation.Act
        (("expected_incarnation", id) :: ("action", `Assoc ["step", `Int 1]) :: request) in
      let accepted result = result |> Result.map_error Lane_addon_operation.error_to_string |> unwrap in
      await clock (fun () -> entry.observation_failed);
      check int "no request before binding" 0 !(state.resolutions);
      check int "no premature walk" 0 (cycles config);
      check bool "the failed binding can be retried" true
        (member "can_retry_binding" (host_requests config) = `Bool true);
      check bool "empty is not a complete listing" true
        (member "waiting_complete" (host_requests config) = `Bool false);
      (match act () with
       | Error (Lane_addon_operation.Request_rejected _) -> ()
       | Error error -> fail (Lane_addon_operation.error_to_string error)
       | Ok _ -> fail "an unbound worker admitted an action");
      check int "no automatic observation retry" 1 !(worker.observations);
      worker.observe_error := None;
      ignore (accepted (call Lane_addon_operation.Observe []));
      await clock (fun () -> cycles config > 0);
      check bool "the pending result was delivered" true (delivered "pending" worker);
      check bool "the worker no longer needs binding recovery" true
        (member "can_retry_binding" (host_requests config) = `Bool false);
      check bool "the walk completed" true
        (member "waiting_complete" (host_requests config) = `Bool true);
      ignore (accepted (act ()));
      await clock (fun () -> cycles config > 1);
      check string "same action now completes" "confirmed"
        (text "state" (accepted (call Lane_addon_operation.Action_status request)));
      check int "one admitted action" 1 !actions;
      check int "the original request ran once" 1 !(state.resolutions))

let test_first_binding_failure_wakes_a_reader () =
  let released, release = Eio.Promise.create () in
  let reads = ref [] in
  let reader_observed _ = function
    | `List [source] -> reads := source :: !reads
    | _ -> fail "expected the reader's single lane_output" in
  with_installation ~observe_error:"binding refused" ~before_observe:(fun () -> Eio.Promise.await released)
    ~reader_observed ~declaration:board_granted
    (fun clock config worker _state root ->
      let producer = List.hd (Lane_addon_instance.entries (Lane_addon_instance.manager config)) in
      await clock (fun () -> !(worker.observations) = 1);
      write (Filename.concat root ".masc/reader.toml") {|id="reader-package"
revision="1"
title="Read the quiz output"
contributions=["observe"]
image="fixture/image"
command=["fixture"]
[resources]
cpus=0.5
memory_bytes=67108864
pids=16
max_reply_bytes=4096
|};
      let directory = Filename.concat root ".masc/config/lane-addons" in
      let reader = Filename.concat directory "reader.toml" in
      write reader {|id="reader"
operator_authority=true
run_id="quiz-world"
manifest_path="../../reader.toml"
[binding]
sources=[{source_id="upstream",kind="lane_output",installation_id="quiz",selection="latest_completed"}]
|};
      let reconcile () =
        ignore (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> unwrap) in
      reconcile ();
      let check_unavailable reason =
        let source = List.hd !reads in
        check bool "the source is incomplete" true (member "complete" source = `Bool false);
        check bool "no producer data yet" true (member "observations" source = `List []);
        check string "the reader received the producer's current status"
          (Lane_addon_instance.unready_message producer reason) (text "detail" source) in
      await clock (fun () -> !reads <> []);
      check_unavailable Lane_addon_unready.Starting;
      Eio.Promise.resolve release ();
      await clock (fun () -> producer.observation_failed && List.length !reads > 1);
      (match producer.state with
       | Failed failure -> check_unavailable (Lane_addon_unready.Failed failure)
       | Attached | Observing | Detaching _ | Detached _ -> fail "expected the binding failure");
      check bool "still waiting for grants" false producer.started;
      check int "no premature walk on the producer" 0 producer.host_status.cycles;
      worker.observe_error := None;
      Lane_addon_instance.wake producer;
      await clock (fun () -> member "complete" (List.hd !reads) = `Bool true);
      check int "only the final post-walk publication wakes the reader on recovery" 3 (List.length !reads);
      let source = List.hd !reads in
      check bool "reader has the producer's committed observation" true
        (member "cursor" source = `String (string_of_int producer.seq)
         && member "observations" source <> `List []);
      Sys.remove reader;
      reconcile ())

let test_a_manual_attach_with_grants_is_refused () =
  with_installation (fun clock config _ _ root ->
    await clock (fun () -> cycles config >= 1);
    let binding = `Assoc [ "sources", `List []
                         ; "records", `List [ `Assoc [ "source_id", `String "board"; "kind", `String "board"
                                                     ; "visibilities", `List [ `String "public" ] ] ] ] in
    match
      Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
        ~access:Lane_addon_sources.Operator_configuration ~config ~operation:Lane_addon_operation.Attach
        (`Assoc [ "manifest_path", `String (Filename.concat root ".masc/package.toml")
                ; "run_id", `String "manual"; "binding", binding ])
    with
    | Error _ -> ()
    | Ok _ -> fail "a manual Attach must not hold record grants")

let read ?after ?since id source_id =
  `Assoc ([ "kind", `String "read_records"; "request_id", `String id; "source_id", `String source_id ]
          @ (match after with None -> [] | Some cursor -> [ "after", `String cursor ])
          @ match since with None -> [] | Some at -> [ "since", `Float at ])

let post ?(visibility = Board.Public) ?(body = "body") title =
  match Board_dispatch.create_post ~author:"operator" ~content:body ~title ~body ~post_kind:Board.Human_post ~visibility () with
  | Ok post -> Board.Post_id.to_string post.id
  | Error error -> fail (Board.Post_publication_failure.to_string error)

let result_of id worker =
  match List.find_opt (fun arguments -> text "request_id" arguments = id) !(worker.delivered) with
  | Some arguments -> member "result" arguments
  | None -> failf "no result for %s" id

let record_titles result =
  member "records" result |> Yojson.Safe.Util.to_list
  |> List.map (fun record -> match member "kind" record with
    | `String "post" -> text "title" record
    | _ -> "comment:" ^ text "body" record)

let test_a_granted_board_is_read_oldest_first_and_retained () =
  with_installation ~declaration:board_granted (fun clock _config worker _ root ->
    let first = post "first" in
    ignore (post ~visibility:Board.Internal "hidden");
    (match Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id:first ~author:"operator" ~content:"reply" () with
     | Ok _ -> () | Error error -> fail (Board.show_board_error error));
    ignore (post "second");
    worker.listing := [ read "p1" "board" ];
    publish_lane_change ();
    await clock (fun () -> List.exists (fun a -> text "request_id" a = "p1") !(worker.delivered));
    let result = result_of "p1" worker in
    check string "a page" "records" (text "status" result);
    check (list string) "granted records, oldest first" [ "first"; "comment:reply"; "second" ] (record_titles result);
    check bool "the whole board was read" true (member "complete" result = `Bool true);
    let bytes = Yojson.Safe.to_string (member "records" result) in
    check string "the result names the retained page" (Agent_core_sha256.hex bytes) (text "sha256" result);
    let store = Lane_addon_store.create ~root:(Filename.concat root ".masc/lane-addons") in
    check bool "and the page is retained" true
      (Lane_addon_store.read_blob store (Lane_addon_store.blob_reference bytes) = Ok bytes))

let test_a_cursor_reads_only_what_came_after () =
  with_installation ~declaration:board_granted (fun clock config worker _ _root ->
    ignore (post "before");
    worker.listing := [ read "c1" "board" ];
    let wake = publish_lane_change in
    wake ();
    await clock (fun () -> List.exists (fun a -> text "request_id" a = "c1") !(worker.delivered));
    let cursor = text "next_cursor" (result_of "c1" worker) in
    ignore (post "after");
    worker.listing := [ read ~after:cursor "c2" "board" ];
    let cycles_before = cycles config in
    wake ();
    await clock (fun () -> cycles config > cycles_before
                           && List.exists (fun a -> text "request_id" a = "c2") !(worker.delivered));
    check (list string) "only the newer post" [ "after" ] (record_titles (result_of "c2" worker)))

let test_a_page_holds_what_fits_the_frame () =
  with_installation ~declaration:board_granted (fun clock config worker _ _root ->
    List.iter (fun title -> ignore (post ~body:(String.make 1500 'x') title)) [ "one"; "two"; "three" ];
    worker.listing := [ read "f1" "board" ];
    worker.on_deliver := (fun arguments ->
      let result = member "result" arguments in
      if text "request_id" arguments = "f1" && member "complete" result = `Bool false then
        worker.listing := [ read ~after:(text "next_cursor" result) "f2" "board" ]);
    publish_lane_change ();
    await clock (fun () -> List.exists (fun a -> text "request_id" a = "f2") !(worker.delivered));
    let first = record_titles (result_of "f1" worker) and second = record_titles (result_of "f2" worker) in
    check bool "the first page is not the whole board" true (member "complete" (result_of "f1" worker) = `Bool false);
    check (list string) "the pages together hold every record once" [ "one"; "two"; "three" ] (first @ second);
    List.iter (fun arguments ->
        check bool "every delivery fits the frame" true (String.length (Yojson.Safe.to_string arguments) <= 4096))
      !(worker.delivered);
    ignore config)

(* A package with no cursor yet reads what was made since it began, not the
   Board's whole history. *)
let test_a_since_read_keeps_what_was_made_from_that_time () =
  with_installation ~declaration:board_granted (fun clock _config worker _ _root ->
    ignore (post "before");
    let since = Unix.gettimeofday () in
    ignore (post "after");
    worker.listing := [ read ~since "s1" "board" ];
    publish_lane_change ();
    await clock (fun () -> List.exists (fun a -> text "request_id" a = "s1") !(worker.delivered));
    let result = result_of "s1" worker in
    check (list string) "only what was made from that time" [ "after" ] (record_titles result);
    worker.listing := [ read ~since:(Unix.gettimeofday () +. 3600.) "s2" "board" ];
    publish_lane_change ();
    await clock (fun () -> List.exists (fun a -> text "request_id" a = "s2") !(worker.delivered));
    let empty = result_of "s2" worker in
    check (list string) "nothing yet" [] (record_titles empty);
    check bool "and no cursor to give" true (member "next_cursor" empty = `Null))

let test_an_ungranted_source_or_a_foreign_cursor_is_not_allowed () =
  with_installation ~declaration:board_granted (fun clock _config worker _ _root ->
    worker.listing := [ read "n1" "wiki"; read ~after:"not-a-cursor" "n2" "board" ];
    publish_lane_change ();
    await clock (fun () -> List.length !(worker.delivered) >= 2);
    check string "an ungranted source" "not_allowed" (text "status" (result_of "n1" worker));
    check string "a cursor this host did not give" "not_allowed" (text "status" (result_of "n2" worker)))

let repository_granted = "operator_authority=true\n" ^ declaration ^ {|[[binding.records]]
source_id="masc-repo"
kind="repository"
repository_id="masc"
paths=["changelog.d/"]
|}

let git cwd args =
  let command = Filename.quote_command "git" ("-C" :: cwd :: "-c" :: "user.name=Fixture" :: "-c" :: "user.email=f@example.invalid"
                                  (* The fixture runs no hook of the machine it runs on. *)
                                  :: "-c" :: "core.hooksPath=/dev/null" :: args) in
  let channel = Unix.open_process_in command in
  let output = In_channel.input_all channel in
  match Unix.close_process_in channel with
  | Unix.WEXITED 0 -> String.trim output
  | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> failf "git %s failed" (String.concat " " args)

let side = ref ""

(* A registered repository with three commits on main: two changelog
   fragments and one file outside the grant. Returns the three SHAs. *)
let repository root =
  let dir = Filename.concat root "repos/masc" in
  Fs_compat.mkdir_p dir;
  ignore (git dir [ "init"; "-q"; "-b"; "main" ]);
  let commit path bytes subject =
    write (Filename.concat dir path) bytes;
    ignore (git dir [ "add"; path ]);
    ignore (git dir [ "commit"; "-q"; "-m"; subject ]);
    git dir [ "rev-parse"; "HEAD" ]
  in
  let first = commit "changelog.d/1.md" "first fragment\n" "add the first fragment" in
  let second = commit "lib/x.ml" "let x = 1\n" "add code" in
  let third = commit "changelog.d/2.md" "second fragment\n" "add the second fragment" in
  (* A commit only another branch reaches. *)
  ignore (git dir [ "checkout"; "-q"; "-b"; "side" ]);
  side := commit "changelog.d/1.md" "rewritten on a side branch\n" "rewrite on side";
  ignore (git dir [ "checkout"; "-q"; "main" ]);
  ignore (git dir [ "update-ref"; "refs/remotes/origin/main"; "HEAD" ]);
  ignore (git dir [ "symbolic-ref"; "refs/remotes/origin/HEAD"; "refs/remotes/origin/main" ]);
  let repository : Repo_manager_types.repository =
    { id = "masc"; name = "masc"
    ; url = Result.get_ok (Repo_manager_types.Git_url.of_string ("file://" ^ dir))
    ; local_path = dir; aliases = []; default_branch = None
    ; keepers = []; status = Repo_manager_types.Active; auto_sync = false
    ; sync_interval = Repo_manager_types.Sync_interval.zero
    ; created_at = 0L; updated_at = 0L } in
  ignore (Repo_store.add ~base_path:root repository |> unwrap);
  first, second, third

let read_file id ~commit ~path =
  `Assoc [ "kind", `String "read_file"; "request_id", `String id; "source_id", `String "masc-repo"
         ; "commit", `String commit; "path", `String path ]


(* The package asks for each bounded continuation through the same host listing
   that supplied the original request, then reassembles the original JSON. *)
let capture_retained_result worker ~id ~source_id =
  let completed = ref None and marker = ref None in
  let bytes = Buffer.create 4096 in
  let queue_chunk original sha256 offset =
    worker.listing := [Lane_addon_host_request.to_json
      (Read_result {request_id=Printf.sprintf "%s-part-%d" id offset;
        original_request_id=original; source_id; sha256; offset})] in
  worker.on_deliver := (fun arguments ->
    check bool "every delivered frame is bounded" true
      (String.length (Yojson.Safe.to_string arguments) <= 4096);
    let result = member "result" arguments in
    match member "status" result with
    | `String "result_exceeds_frame" when text "request_id" arguments=id ->
        marker := Some result;
        queue_chunk id (text "retained_sha256" result) 0
    | `String "result_chunk" when text "original_request_id" result=id ->
        Buffer.add_string bytes (Base64.decode_exn (text "content" result));
        if member "eof" result = `Bool true then (
          check string "reconstructed result matches its advertised digest"
            (text "sha256" result) (Agent_core_sha256.hex (Buffer.contents bytes));
          completed := Some (Yojson.Safe.from_string (Buffer.contents bytes)))
        else queue_chunk id (text "sha256" result) Yojson.Safe.Util.(result |> member "next_offset" |> to_int)
    | _ -> ());
  completed, marker

let test_a_giant_first_record_is_delivered_without_losing_the_next_record () =
  with_installation ~declaration:board_granted (fun clock config worker _ _root ->
    ignore (post ~body:(String.make 12000 'g') "giant");
    ignore (post "after giant");
    let complete, marker = capture_retained_result worker ~id:"giant-page" ~source_id:(Some "board") in
    worker.listing := [read "giant-page" "board"];
    publish_lane_change ();
    await clock (fun () -> Option.is_some !complete);
    let result = Option.get !complete in
    check (list string) "the oversized first record is preserved" ["giant"] (record_titles result);
    check bool "the original page admits more records" true (member "complete" result = `Bool false);
    check bool "the marker preserves the same cursor" true
      (member "next_cursor" (Option.get !marker) = member "next_cursor" result);
    worker.listing := [read ~after:(text "next_cursor" result) "after-giant" "board"];
    publish_lane_change ();
    await clock (fun () -> delivered "after-giant" worker);
    check (list string) "the next record remains reachable" ["after giant"]
      (record_titles (result_of "after-giant" worker));
    ignore config)

let test_large_text_and_binary_files_reconstruct_the_original_bytes () =
  with_installation ~declaration:repository_granted (fun clock _config worker _ root ->
    ignore (repository root);
    let directory = Filename.concat root "repos/masc" in
    List.iter (fun (id, content) ->
      let path = "changelog.d/" ^ id in
      write (Filename.concat directory path) content;
      ignore (git directory ["add"; path]);
      ignore (git directory ["commit"; "-q"; "-m"; id]);
      let commit = git directory ["rev-parse"; "HEAD"] in
      let complete, _marker = capture_retained_result worker ~id ~source_id:(Some "masc-repo") in
      worker.listing := [read_file id ~commit ~path];
      publish_lane_change ();
      await clock (fun () -> Option.is_some !complete);
      let result = Option.get !complete in
      let original = match text "encoding" result with
        | "utf-8" -> text "content" result
        | "base64" -> Base64.decode_exn (text "content" result)
        | encoding -> failf "unexpected file encoding %s" encoding in
      check string "every original file byte survived delivery" content original;
      check string "the file digest is still the raw source digest"
        (Agent_core_sha256.hex content) (text "sha256" result))
      ["large-text", String.make 15000 't';
       "large-binary", String.init 15000 (fun i -> Char.chr (i mod 256))])

let test_retention_failure_never_advertises_an_oversized_result () =
  List.iter (fun blocked ->
    with_installation ~mode:(Answer (`Assoc ["question", `String (String.make 12000 'q')]))
      (fun clock config worker _ root ->
        let path = Filename.concat root (".masc/lane-addons/" ^ blocked) in
        write path "not a directory";
        worker.listing := [exact "must-retain"];
        publish_lane_change ();
        await clock (fun () -> member "issue" (host_requests config) <> `Null);
        check int "no unretained reference crossed the worker port" 0 (List.length !(worker.delivered));
        check string "persistence failure is visible" "result_delivery_failed"
          (text "kind" (member "issue" (host_requests config))))) ["evidence"; "host-results"]

let test_retained_result_recovery_does_not_reopen_its_source () =
  with_installation ~declaration:repository_granted (fun clock config worker _ root ->
    ignore (repository root);
    let directory = Filename.concat root "repos/masc" in
    let path = "changelog.d/retained-file" in
    write (Filename.concat directory path) (String.make 12000 'r');
    ignore (git directory ["add"; path]);
    ignore (git directory ["commit"; "-q"; "-m"; "retained file"]);
    let commit = git directory ["rev-parse"; "HEAD"] in
    let request = read_file "recover-without-source" ~commit ~path in
    worker.listing := [request];
    publish_lane_change ();
    await clock (fun () -> delivered "recover-without-source" worker && cycles config >= 2);
    let first = result_of "recover-without-source" worker in
    check string "the original result was retained" "result_exceeds_frame" (text "status" first);
    Unix.rename directory (directory ^ ".offline");
    let before = cycles config in
    worker.listing := [request];
    publish_lane_change ();
    await clock (fun () -> cycles config > before);
    check int "the retained reference is delivered despite the unavailable repository" 2
      (List.length (List.filter (fun arguments -> text "request_id" arguments="recover-without-source") !(worker.delivered)));
    check bool "recovery uses exactly the first retained result" true
      (result_of "recover-without-source" worker = first))

(* A worker is replaced between the marker of a large result and the request for
   its bytes, as a server restart does. [answer] is what the replacement gets. *)
let rest_of_a_retained_result_after_replacement ~manifest answer =
  with_installation ~manifest ~declaration:board_granted (fun clock config worker _ root ->
    let directory = Filename.concat root ".masc/config/lane-addons" in
    let live () = snapshot config |> member "instances" |> Yojson.Safe.Util.to_list
      |> List.filter (fun item -> text "runtime_presence" item = "live")
      |> List.map (text "instance_id") in
    ignore (post ~body:(String.make 12000 'g') "giant");
    worker.listing := [read "giant-page" "board"];
    publish_lane_change ();
    await clock (fun () -> delivered "giant-page" worker);
    let marker = result_of "giant-page" worker in
    check string "the page is larger than the frame" "result_exceeds_frame" (text "status" marker);
    let first = match live () with [id] -> id | [] | _ :: _ :: _ -> fail "one worker" in
    let original = Filename.concat directory "quiz.toml"
    and renamed = Filename.concat directory "renamed.toml" in
    let continue request_id =
      worker.listing := [Lane_addon_host_request.to_json
        (Read_result {request_id; original_request_id="giant-page"; source_id=Some "board";
          sha256=text "retained_sha256" marker; offset=0})];
      publish_lane_change ();
      await clock (fun () -> delivered request_id worker);
      text "status" (result_of request_id worker) in
    Sys.rename original renamed;
    ignore (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> unwrap);
    check (list string) "a rename keeps the worker" [first] (live ());
    check string "the original worker can resume after the rename" "result_chunk" (continue "after-rename");
    ignore (Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
      ~access:Lane_addon_sources.Operator_configuration ~config
      ~operation:Lane_addon_operation.Restart (`Assoc ["instance_id", `String first])
      |> Result.map_error Lane_addon_operation.error_to_string |> unwrap);
    await clock (fun () ->
      ignore (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> unwrap);
      match live () with [id] -> id <> first && cycles config >= 1 | [] | _ :: _ :: _ -> false);
    check string "the replacement's answer" answer (continue "rest");
    Sys.rename renamed original)

let test_a_replacement_worker_reads_the_rest_of_a_retained_result () =
  rest_of_a_retained_result_after_replacement "result_chunk"
    ~manifest:(manifest ^ "\n[world.state]\nmode=\"persistent\"\n")

let test_a_worker_that_starts_empty_does_not_inherit_a_retained_result () =
  rest_of_a_retained_result_after_replacement "not_allowed" ~manifest

let test_a_repository_is_read_by_first_parent_commits () =
  with_installation ~declaration:repository_granted (fun clock _config worker _ root ->
    let first, _second, third = repository root in
    worker.listing := [ read "g1" "masc-repo" ];
    publish_lane_change ();
    await clock (fun () -> delivered "g1" worker);
    let result = result_of "g1" worker in
    let subjects = member "records" result |> Yojson.Safe.Util.to_list |> List.map (text "subject") in
    check (list string) "oldest first" [ "add the first fragment"; "add code"; "add the second fragment" ] subjects;
    check string "the page names the head it read" third (text "head" result);
    (match member "records" result |> Yojson.Safe.Util.to_list with
     | record :: _ ->
       check string "the first commit" first (text "sha" record);
       check bool "with its changed paths" true (member "paths" record = `List [ `String "changelog.d/1.md" ])
     | [] -> fail "no commits");
    check string "the page is retained" (Agent_core_sha256.hex (Yojson.Safe.to_string (member "records" result)))
      (text "sha256" result);
    worker.listing := [ read ~after:first "g2" "masc-repo" ];
    publish_lane_change ();
    await clock (fun () -> delivered "g2" worker);
    let after = member "records" (result_of "g2" worker) |> Yojson.Safe.Util.to_list |> List.map (text "subject") in
    check (list string) "a cursor reads only later commits" [ "add code"; "add the second fragment" ] after)

(* One git process answers many commits, so each shape of commit has to end
   where the next one begins. *)
let test_commits_of_every_shape_keep_their_fields () =
  with_installation ~declaration:repository_granted (fun clock _config worker _ root ->
    let _first, _second, third = repository root in
    let dir = Filename.concat root "repos/masc" in
    let odd = "\nodd name.md" in
    ignore (git dir [ "commit"; "-q"; "--allow-empty"; "-m"; "change nothing" ]);
    ignore (git dir [ "merge"; "-q"; "--no-ff"; "-m"; "merge side\n\nwith a body"; "side" ]);
    write (Filename.concat dir odd) "odd\n";
    write (Filename.concat dir "plain.md") "plain\n";
    ignore (git dir [ "add"; "--"; odd; "plain.md" ]);
    ignore (git dir [ "commit"; "-q"; "-m"; "add two files" ]);
    worker.listing := [ read ~after:third "s1" "masc-repo" ];
    publish_lane_change ();
    await clock (fun () -> delivered "s1" worker);
    let shape record =
      ( text "subject" record, text "body" record
      , member "paths" record |> Yojson.Safe.Util.to_list |> List.map Yojson.Safe.Util.to_string ) in
    check (list (triple string string (list string))) "subject, body and first-parent paths"
      [ "change nothing", "", []
      ; "merge side", "with a body\n", [ "changelog.d/1.md" ]
      ; "add two files", "", [ odd; "plain.md" ] ]
      (member "records" (result_of "s1" worker) |> Yojson.Safe.Util.to_list |> List.map shape))

(* A commit without a time, which [git log] prints and nothing can date. It is
   read by the same git process as the one before it. *)
let test_an_unreadable_commit_ends_the_page_before_it () =
  with_installation ~declaration:repository_granted (fun clock config worker _ root ->
    let _first, _second, third = repository root in
    let dir = Filename.concat root "repos/masc" in
    ignore (git dir [ "commit"; "-q"; "--allow-empty"; "-m"; "readable" ]);
    let readable = git dir [ "rev-parse"; "HEAD" ] in
    let content = Filename.concat root "commit-without-a-time" in
    write content
      (Printf.sprintf
         "tree %s\nparent %s\nauthor A <a@example.com> 1 +0000\ncommitter A <a@example.com>\n\nno time\n"
         (git dir [ "rev-parse"; "HEAD^{tree}" ]) readable);
    ignore (git dir [ "update-ref"; "refs/heads/main"; git dir [ "hash-object"; "-t"; "commit"; "-w"; "--literally"; content ] ]);
    worker.listing := [ read ~after:third "before" "masc-repo"; read ~after:readable "at" "masc-repo" ];
    publish_lane_change ();
    await clock (fun () -> delivered "before" worker && member "waiting" (host_requests config) <> `List []);
    let page = result_of "before" worker in
    check (list string) "the commit before it" [ "readable" ]
      (member "records" page |> Yojson.Safe.Util.to_list |> List.map (text "subject"));
    check string "the cursor stops there" readable (text "next_cursor" page);
    check bool "and more is left" true (member "complete" page = `Bool false);
    check bool "a read that starts at it waits" false (delivered "at" worker);
    match member "waiting" (host_requests config) with
    | `List [ waiting ] ->
      check string "which one" "at" (text "request_id" waiting);
      check string "and why" "source_unavailable" (text "reason" (member "reason" waiting))
    | _ -> fail "a read whose first commit cannot be read must wait")

(* A commit whose changed paths alone are more than one process capture keeps:
   a tree of 2,200 names of 4,000 bytes, written as git stores a tree. *)
let test_a_commit_of_too_many_paths_comes_without_them () =
  with_installation ~declaration:repository_granted (fun clock _config worker _ root ->
    let _first, _second, third = repository root in
    let dir = Filename.concat root "repos/masc" in
    let blob = git dir [ "rev-parse"; "HEAD:changelog.d/1.md" ] in
    let raw_id = String.init 20 (fun i -> Char.chr (int_of_string ("0x" ^ String.sub blob (2 * i) 2))) in
    let tree = Filename.concat root "tree-of-many-names" in
    write tree
      (String.concat ""
         (List.init 2200 (fun i -> Printf.sprintf "100644 %04d%s\000%s" i (String.make 3996 'n') raw_id)));
    let tree = git dir [ "hash-object"; "-t"; "tree"; "-w"; "--literally"; tree ] in
    let many = git dir [ "commit-tree"; tree; "-p"; third; "-m"; "touch many files" ] in
    let later = git dir [ "commit-tree"; tree; "-p"; many; "-m"; "touch none" ] in
    ignore (git dir [ "update-ref"; "refs/heads/main"; later ]);
    worker.listing := [ read ~after:third "p1" "masc-repo" ];
    publish_lane_change ();
    await clock (fun () -> delivered "p1" worker);
    check (list (triple string bool bool)) "the record says that its paths are left out"
      [ "touch many files", true, true; "touch none", true, false ]
      (member "records" (result_of "p1" worker) |> Yojson.Safe.Util.to_list
       |> List.map (fun record ->
         text "subject" record, member "paths" record = `List [], member "paths_omitted" record = `Bool true)))

(* An object git needs and cannot find stands for any trouble of git's own. It
   is no answer about the commit or the file, so both reads wait for it. *)
let test_a_read_waits_while_git_fails () =
  with_installation ~declaration:repository_granted (fun clock config worker _ root ->
    let first, second, third = repository root in
    let dir = Filename.concat root "repos/masc" in
    let object_file id =
      Filename.concat dir (Printf.sprintf ".git/objects/%s/%s" (String.sub id 0 2) (String.sub id 2 (String.length id - 2))) in
    let away = List.map object_file [ second; git dir [ "rev-parse"; third ^ ":changelog.d/2.md" ] ] in
    List.iter (fun path -> Unix.rename path (path ^ ".away")) away;
    worker.listing := [ read ~after:first "w1" "masc-repo"; read_file "w2" ~commit:third ~path:"changelog.d/2.md" ];
    let before = cycles config in
    publish_lane_change ();
    await clock (fun () -> cycles config > before);
    check (list string) "neither is refused" []
      (List.filter (fun id -> delivered id worker) [ "w1"; "w2" ]);
    List.iter (fun path -> Unix.rename (path ^ ".away") path) away;
    publish_lane_change ();
    await clock (fun () -> delivered "w1" worker && delivered "w2" worker);
    check (list string) "the cursor was a commit of the branch" [ "add code"; "add the second fragment" ]
      (member "records" (result_of "w1" worker) |> Yojson.Safe.Util.to_list |> List.map (text "subject"));
    check string "the file was there" "second fragment\n" (text "content" (result_of "w2" worker)))

let test_a_since_read_compares_commit_times () =
  with_installation ~declaration:repository_granted (fun clock _config worker _ root ->
    let first, _second, third = repository root in
    let commit_time sha = float_of_string (git (Filename.concat root "repos/masc") [ "log"; "-1"; "--format=%ct"; sha ]) in
    let subjects id since =
      worker.listing := [ read ~since id "masc-repo" ];
      publish_lane_change ();
      await clock (fun () -> delivered id worker);
      member "records" (result_of id worker) |> Yojson.Safe.Util.to_list |> List.map (text "subject") in
    check (list string) "a time before the history reads all of it"
      [ "add the first fragment"; "add code"; "add the second fragment" ] (subjects "t1" 0.);
    check (list string) "a commit made at that time is kept"
      [ "add the first fragment"; "add code"; "add the second fragment" ] (subjects "t2" (commit_time first));
    check (list string) "nothing after the last commit" [] (subjects "t3" (commit_time third +. 1.));
    check bool "and the page still names the head" true (text "head" (result_of "t3" worker) = third))

let test_a_file_under_the_grant_is_read_at_a_commit () =
  with_installation ~declaration:repository_granted (fun clock _config worker _ root ->
    let first, second, _third = repository root in
    worker.listing := [ read_file "h1" ~commit:first ~path:"changelog.d/1.md"
                      ; read_file "h2" ~commit:second ~path:"lib/x.ml"
                      ; read_file "h3" ~commit:!side ~path:"changelog.d/1.md"
                      ; read_file "h4" ~commit:first ~path:"changelog.d/2.md"
                      ; read_file "h5" ~commit:first ~path:"changelog.d/"
                      ; read_file "h6" ~commit:first ~path:"changelog.d//1.md" ];
    publish_lane_change ();
    await clock (fun () -> List.length !(worker.delivered) >= 6);
    let file = result_of "h1" worker in
    check string "the file" "file" (text "status" file);
    check string "its bytes" "first fragment\n" (text "content" file);
    check string "as text" "utf-8" (text "encoding" file);
    check string "retained" (Agent_core_sha256.hex "first fragment\n") (text "sha256" file);
    check string "a path outside the grant" "not_allowed" (text "status" (result_of "h2" worker));
    check string "a commit the branch does not reach" "not_allowed" (text "status" (result_of "h3" worker));
    check string "a file that did not exist then" "not_allowed" (text "status" (result_of "h4" worker));
    check string "a directory" "not_allowed" (text "status" (result_of "h5" worker));
    check string "a name git would tidy" "not_allowed" (text "status" (result_of "h6" worker)))

(* A package cites what it read by the digest in the answer. Until the question
   that cites it is asked, only the package's own log holds that digest, and the
   sweep of a server start does not read that log. *)
let test_what_a_package_read_outlives_a_server_start () =
  with_installation ~declaration:repository_granted (fun _clock config _worker _ root ->
    let first, _second, _third = repository root in
    (* A store that no worker writes to while it is swept. *)
    let store = Lane_addon_store.create ~root:(Filename.concat root "read") in
    let grants = [ Lane_addon_records.Repository
                     { source_id = "masc-repo"; repository_id = "masc"; paths = [ "changelog.d/" ] } ] in
    let body = function
      | Lane_addon_records.Page body -> body
      | Lane_addon_records.Not_allowed reason | Lane_addon_records.Unavailable reason -> fail reason in
    let page = body (Lane_addon_records.read_records ~config ~store ~grants
        ~github:(fun ~repository_id:_ -> Error "no GitHub reader")
        ~measure:(fun json -> String.length (Yojson.Safe.to_string json)) ~max_bytes:fixture_frame
        ~source_id:"masc-repo" ~start:Lane_addon_records.From_beginning) in
    let file = body (Lane_addon_records.read_file ~base_path:root ~store ~grants ~source_id:"masc-repo"
        ~commit:first ~path:"changelog.d/1.md") in
    (match
       Result.bind
         (Lane_addon_retained_gc.choose ~now:(Unix.gettimeofday () +. 3600.)
            ~lane_addons_root:(Lane_addon_store.root store) ())
         (fun chosen -> Lane_addon_retained_gc.delete chosen)
     with
     | Ok (_ : Lane_addon_retained_gc.report) -> ()
     | Error detail -> fail detail);
    List.iter (fun (what, bytes) ->
        check (result string string) what (Ok bytes)
          (Lane_addon_store.read_blob store (Lane_addon_store.blob_reference bytes)))
      [ "the page is still there", Yojson.Safe.to_string (member "records" page)
      ; "and so is the file", text "content" file ])

let test_an_unregistered_repository_waits () =
  with_installation ~declaration:repository_granted (fun clock config worker _ _root ->
    worker.listing := [ read "u1" "masc-repo" ];
    let before = cycles config in
    publish_lane_change ();
    await clock (fun () -> cycles config > before);
    check int "nothing was delivered" 0 (List.length !(worker.delivered));
    match member "waiting" (host_requests config) with
    | `List [ waiting ] -> check string "it waits" "source_unavailable" (text "reason" (member "reason" waiting))
    | _ -> fail "a read of an unregistered repository must wait")

let wiki_granted = "operator_authority=true\n" ^ declaration ^ {|[[binding.records]]
source_id="wiki"
kind="wiki"
|}

(* Pages are written through the wiki's own tools, so the fixture has the
   same files and [log.md] lines a Keeper's writes leave. *)
let wiki root name args =
  match Tool_wiki.dispatch { Tool_wiki.base_path = root; agent_name = "operator" } ~name ~args:(`Assoc args) with
  | Some result when Tool_result.is_success result -> ()
  | Some result -> fail (Tool_result.message result)
  | None -> failf "no wiki tool %s" name

let page_sources = "\n## Sources\n- url:https://example.org/page\n"

let create_page ?(body = "body\n") root page =
  wiki root "masc_wiki_create"
    [ "page", `String page; "title", `String ("Title of " ^ page); "summary", `String "One line"
    ; "source", `String "research"; "body", `String (body ^ page_sources) ]

let update_page root page ~base_revision body =
  wiki root "masc_wiki_update"
    [ "page", `String page; "base_revision", `Int base_revision; "body", `String body; "note", `String "edit" ]

let page_versions result =
  member "records" result |> Yojson.Safe.Util.to_list
  |> List.map (fun record ->
    let body = text "body" record in
    let shown =
      if String.ends_with ~suffix:page_sources body
      then String.sub body 0 (String.length body - String.length page_sources)
      else body
    in
    Printf.sprintf "%s r%d %S" (text "name" record) (Yojson.Safe.Util.to_int (member "revision" record)) shown)

let read_wiki clock worker ?after ?since id =
  worker.listing := [ read ?after ?since id "wiki" ];
  publish_lane_change ();
  await clock (fun () -> delivered id worker);
  result_of id worker

let test_a_wiki_grant_has_no_other_key () =
  let binding records = `Assoc [ "records", `List records ] in
  let wiki_grant extra = `Assoc ([ "source_id", `String "wiki"; "kind", `String "wiki" ] @ extra) in
  (match Lane_addon_records.grants ~operator_owned:true (binding [ wiki_grant [] ]) with
   | Ok [ Lane_addon_records.Wiki { source_id = "wiki" } ] -> ()
   | Ok _ | Error _ -> fail "a wiki grant names only its source_id");
  check bool "a wiki grant with paths is refused" true
    (Result.is_error (Lane_addon_records.grants ~operator_owned:true
                        (binding [ wiki_grant [ "paths", `List [ `String "a/" ] ] ])))

let test_a_granted_wiki_is_read_by_each_pages_latest_log_line () =
  with_installation ~declaration:wiki_granted (fun clock _config worker _ root ->
    create_page ~body:"first body\n" root "alpha";
    create_page ~body:"beta body\n" root "beta";
    update_page root "alpha" ~base_revision:1 "second body\n";
    let result = read_wiki clock worker "w1" in
    check string "a page" "records" (text "status" result);
    check (list string) "each page once, at its latest line, as it is now"
      [ {|beta r1 "beta body\n"|}; {|alpha r2 "second body\n"|} ] (page_versions result);
    check bool "the whole wiki was read" true (member "complete" result = `Bool true);
    let bytes = Yojson.Safe.to_string (member "records" result) in
    check string "the result names the retained page" (Agent_core_sha256.hex bytes) (text "sha256" result);
    let store = Lane_addon_store.create ~root:(Filename.concat root ".masc/lane-addons") in
    check bool "and the page is retained" true
      (Lane_addon_store.read_blob store (Lane_addon_store.blob_reference bytes) = Ok bytes))

let test_a_wiki_cursor_pages_revisions_forward () =
  with_installation ~declaration:wiki_granted (fun clock _config worker _ root ->
    create_page ~body:"alpha one\n" root "alpha";
    create_page ~body:"beta one\n" root "beta";
    let first = read_wiki clock worker "v1" in
    update_page root "alpha" ~base_revision:1 "alpha two\n";
    let second = read_wiki clock worker ~after:(text "next_cursor" first) "v2" in
    check (list string) "only the newer revision" [ {|alpha r2 "alpha two\n"|} ] (page_versions second);
    let third = read_wiki clock worker ~after:(text "next_cursor" second) "v3" in
    check (list string) "nothing after the last line" [] (page_versions third);
    check bool "and that is the whole wiki" true (member "complete" third = `Bool true);
    check string "the cursor stays where it was" (text "next_cursor" second) (text "next_cursor" third))

(* The log stamps only the minute, so a since read keeps a page written in
   that minute and drops one whose minute ended before that time. *)
let test_a_since_read_of_the_wiki_compares_log_minutes () =
  with_installation ~declaration:wiki_granted (fun clock _config worker _ root ->
    create_page ~body:"old\n" root "alpha";
    create_page ~body:"new\n" root "beta";
    let log = Filename.concat (Config_dir_resolver.wiki_dir ~base_path:root) Wiki_journal.log_file in
    let restamped =
      In_channel.with_open_text log In_channel.input_all
      |> String.split_on_char '\n'
      |> List.map (fun line ->
        let page = List.nth_opt (String.split_on_char '|' line) 1 |> Option.map String.trim in
        if String.starts_with ~prefix:"## [" line && page = Some "alpha"
        then "## [2020-01-01 00:00" ^ String.sub line 20 (String.length line - 20)
        else line)
      |> String.concat "\n"
    in
    Out_channel.with_open_text log (fun channel -> Out_channel.output_string channel restamped);
    let beta =
      match List.find_opt (fun (line : Wiki_log.line) -> line.page = "beta") (Wiki_log.parse ~minute_time:Wiki_log_clock.local_minute restamped).lines with
      | Some line -> line.written_at
      | None -> fail "beta has a log line"
    in
    check (list string) "a page from that minute is read, an older one is not"
      [ {|beta r1 "new\n"|} ] (page_versions (read_wiki clock worker ~since:(beta +. 59.) "t1"));
    let later = read_wiki clock worker ~since:(beta +. 60.) "t2" in
    check (list string) "nothing after that minute" [] (page_versions later);
    check bool "and no cursor to give" true (member "next_cursor" later = `Null);
    check (list string) "time zero reads every page"
      [ {|alpha r1 "old\n"|}; {|beta r1 "new\n"|} ] (page_versions (read_wiki clock worker ~since:0. "t3")))

let test_wiki_pages_hold_what_fits_the_frame () =
  with_installation ~declaration:wiki_granted (fun clock _config worker _ root ->
    List.iter (fun page -> create_page ~body:(String.make 1450 'x') root page) [ "one"; "two"; "three" ];
    worker.on_deliver := (fun arguments ->
      let result = member "result" arguments in
      if text "request_id" arguments = "x1" && member "complete" result = `Bool false then
        worker.listing := [ read ~after:(text "next_cursor" result) "x2" "wiki" ]);
    worker.listing := [ read "x1" "wiki" ];
    publish_lane_change ();
    await clock (fun () -> delivered "x2" worker);
    let names id = member "records" (result_of id worker) |> Yojson.Safe.Util.to_list |> List.map (text "name") in
    check bool "the first page is not the whole wiki" true (member "complete" (result_of "x1" worker) = `Bool false);
    check (list string) "the pages together hold every page once" [ "one"; "two"; "three" ] (names "x1" @ names "x2");
    List.iter (fun arguments ->
        check bool "every delivery fits the frame" true (String.length (Yojson.Safe.to_string arguments) <= 4096))
      !(worker.delivered))

let test_a_page_that_is_gone_or_does_not_read_gives_no_record () =
  with_installation ~declaration:wiki_granted (fun clock _config worker _ root ->
    let empty = read_wiki clock worker "z0" in
    check (list string) "a wiki with no log has no records" [] (page_versions empty);
    check bool "and is complete" true (member "complete" empty = `Bool true);
    create_page ~body:"kept\n" root "kept";
    create_page root "gone";
    create_page root "broken";
    Sys.remove (Tool_wiki.page_path ~base_path:root "gone");
    Out_channel.with_open_text (Tool_wiki.page_path ~base_path:root "broken")
      (fun channel -> Out_channel.output_string channel "no header");
    check (list string) "only the page that reads" [ {|kept r1 "kept\n"|} ] (page_versions (read_wiki clock worker "z1")))

let test_a_wiki_refuses_a_cursor_it_did_not_give_and_read_file () =
  with_installation ~declaration:wiki_granted (fun clock _config worker _ root ->
    create_page root "alpha";
    let file id = `Assoc [ "kind", `String "read_file"; "request_id", `String id; "source_id", `String "wiki"
                         ; "commit", `String (String.make 40 'a'); "path", `String "alpha.md" ] in
    worker.listing := [ read ~after:"1|beta|1" "y1" "wiki"; read ~after:"2|alpha|1" "y2" "wiki"
                      ; read ~after:"01|alpha|1" "y3" "wiki"; file "y4" ];
    publish_lane_change ();
    await clock (fun () -> List.length !(worker.delivered) >= 4);
    check string "a line the log does not hold there" "not_allowed" (text "status" (result_of "y1" worker));
    check string "a position past the log" "not_allowed" (text "status" (result_of "y2" worker));
    check string "another spelling of a cursor" "not_allowed" (text "status" (result_of "y3" worker));
    check string "read_file on a wiki" "not_allowed" (text "status" (result_of "y4" worker)))

let github_granted = "operator_authority=true\n" ^ declaration ^ {|[[binding.records]]
source_id="masc-prs"
kind="github_pulls"
repository_id="masc"
|}

let contains ~needle haystack =
  let n = String.length needle in
  let rec at i = i + n <= String.length haystack && (String.sub haystack i n = needle || at (i + 1)) in
  at 0

let connection ?next nodes =
  `Assoc [ "pageInfo", `Assoc [ "hasNextPage", `Bool (Option.is_some next)
                              ; "endCursor", (match next with Some cursor -> `String cursor | None -> `Null) ]
         ; "nodes", `List nodes ]

let in_data json = `Assoc [ "data", json ]

let pull_node ?(author = `Assoc [ "login", `String "codex" ]) ~id ~number ~merged ~merge_commit () =
  `Assoc [ "id", `String id; "number", `Int number; "title", `String (Printf.sprintf "PR %d" number)
         ; "body", `String "why it changed"; "merged", `Bool merged
         ; "mergedAt", (if merged then `String "2026-10-20T10:00:00Z" else `Null)
         ; "mergeCommit", (match merge_commit with Some oid -> `Assoc [ "oid", `String oid ] | None -> `Null)
         ; "author", author ]

let review_comment id =
  `Assoc [ "databaseId", `Int id; "author", `Assoc [ "login", `String "pangyo-preachers" ]
         ; "createdAt", `String "2026-10-20T09:00:00Z"; "path", `String "lib/x.ml"; "line", `Int 3
         ; "body", `String (Printf.sprintf "comment %d" id) ]

let review ~id ~database_id ~comments =
  `Assoc [ "id", `String id; "databaseId", `Int database_id; "author", `Assoc [ "login", `String "be-sleepers" ]
         ; "submittedAt", `String "2026-10-20T09:30:00Z"; "state", `String "APPROVED"; "body", `String "looks right"
         ; "comments", comments ]

(* GitHub as the fixture answers it: the first commit is PR 11's merge commit
   and PR 11 has two pages of reviews, the first review two pages of comments;
   the second commit belongs to PR 12, which was not merged, and to PR 14,
   which was merged as another commit; the third is PR 13's merge commit,
   written by a deleted account. [merged] lists the commits a pull request
   merged; a first commit outside it is one GitHub does not hold. Every
   request is kept in [posts]. *)
let github_fixture ?(posts = ref []) ~merged (first, second, third) : Lane_addon_records.github =
  fun ~repository_id ->
  if repository_id <> "masc" then Error ("no repository " ^ repository_id)
  else
    Ok { Lane_addon_records.owner = "jeong-sik"; name = "masc"; post = fun body ->
        posts := body :: !posts;
        let query = text "query" body and variables = member "variables" body in
        let var key = match member key variables with `String value -> Some value | _ -> None in
        if contains ~needle:"associatedPullRequests" query then
          let answer nodes =
            Ok (in_data (`Assoc [ "repository", `Assoc [ "object", `Assoc [ "associatedPullRequests", connection nodes ] ] ])) in
          match var "oid" with
          | Some oid when oid = first && List.mem first merged ->
            answer [ pull_node ~id:"PR11" ~number:11 ~merged:true ~merge_commit:(Some first) () ]
          | Some oid when oid = first -> Ok (in_data (`Assoc [ "repository", `Assoc [ "object", `Null ] ]))
          | Some oid when oid = second ->
            answer [ pull_node ~id:"PR12" ~number:12 ~merged:false ~merge_commit:None ()
                   ; pull_node ~id:"PR14" ~number:14 ~merged:true ~merge_commit:(Some third) () ]
          | Some oid when oid = third && List.mem third merged ->
            answer [ pull_node ~author:`Null ~id:"PR13" ~number:13 ~merged:true ~merge_commit:(Some third) () ]
          | Some _ | None -> answer []
        else if contains ~needle:"on PullRequestReview" query then
          (match var "id", var "after" with
           | Some "R1", Some "comments-2" -> Ok (in_data (`Assoc [ "node", `Assoc [ "comments", connection [ review_comment 2 ] ] ]))
           | _ -> Error "an unexpected page of review comments")
        else if contains ~needle:"on PullRequest" query then
          (match var "id", var "after" with
           | Some "PR11", None ->
             Ok (in_data (`Assoc [ "node", `Assoc [ "reviews", connection ~next:"reviews-2"
               [ review ~id:"R1" ~database_id:101 ~comments:(connection ~next:"comments-2" [ review_comment 1 ]) ] ] ]))
           | Some "PR11", Some "reviews-2" ->
             Ok (in_data (`Assoc [ "node", `Assoc [ "reviews", connection
               [ review ~id:"R2" ~database_id:102 ~comments:(connection []) ] ] ]))
           | Some "PR13", None -> Ok (in_data (`Assoc [ "node", `Assoc [ "reviews", connection [] ] ]))
           | _ -> Error "an unexpected page of reviews")
        else Error "an unexpected query" }

let read_prs clock worker ?after id =
  worker.listing := [ read ?after id "masc-prs" ];
  publish_lane_change ();
  await clock (fun () -> delivered id worker);
  result_of id worker

let numbers result =
  member "records" result |> Yojson.Safe.Util.to_list |> List.map (fun record -> Yojson.Safe.Util.to_int (member "number" record))

let test_a_github_pulls_grant_names_its_repository () =
  let binding grant = `Assoc [ "records", `List [ `Assoc grant ] ] in
  let grant = [ "source_id", `String "prs"; "kind", `String "github_pulls"; "repository_id", `String "masc" ] in
  (match Lane_addon_records.grants ~operator_owned:true (binding grant) with
   | Ok [ Lane_addon_records.Github_pulls { source_id = "prs"; repository_id = "masc" } ] -> ()
   | Ok _ | Error _ -> fail "a github_pulls grant names its source and repository");
  check bool "one without a repository is refused" true
    (Result.is_error (Lane_addon_records.grants ~operator_owned:true (binding (List.remove_assoc "repository_id" grant))));
  check bool "one with paths is refused" true
    (Result.is_error (Lane_addon_records.grants ~operator_owned:true
                        (binding (grant @ [ "paths", `List [ `String "lib/" ] ]))))

let test_merged_pulls_come_in_commit_order_with_every_review_page () =
  with_installation ~declaration:github_granted (fun clock _config worker _ root ->
    let ((first, _, third) as commits) = repository root in
    Lane_addon_host_cycle.register_github_reader (github_fixture ~merged:[ first; third ] commits);
    let result = read_prs clock worker "gp1" in
    check (list int) "the merged pull requests, in the order of their commits" [ 11; 13 ] (numbers result);
    (match member "records" result |> Yojson.Safe.Util.to_list with
     | [ eleven; thirteen ] ->
       check string "a record names its merge commit" first (text "merge_commit" eleven);
       let reviews = member "reviews" eleven |> Yojson.Safe.Util.to_list in
       check (list int) "every page of reviews" [ 101; 102 ]
         (List.map (fun review -> Yojson.Safe.Util.to_int (member "id" review)) reviews);
       check (list string) "and every page of a review's comments" [ "comment 1"; "comment 2" ]
         (List.map (text "body") (member "comments" (List.hd reviews) |> Yojson.Safe.Util.to_list));
       check bool "a deleted account is a null author" true (member "author" thirteen = `Null)
     | _ -> fail "two records");
    check string "the cursor is the last commit read" third (text "next_cursor" result);
    check bool "and the history was read to its head" true (member "complete" result = `Bool true);
    check string "the page is retained" (Agent_core_sha256.hex (Yojson.Safe.to_string (member "records" result)))
      (text "sha256" result))

let test_a_commit_no_pull_request_merged_moves_the_cursor_without_a_record () =
  with_installation ~declaration:github_granted (fun clock _config worker _ root ->
    let ((first, _, third) as commits) = repository root in
    Lane_addon_host_cycle.register_github_reader (github_fixture ~merged:[ first; third ] commits);
    let after_first = read_prs clock worker ~after:first "gp2" in
    check (list int) "only what came after the cursor" [ 13 ] (numbers after_first);
    Lane_addon_host_cycle.register_github_reader (github_fixture ~merged:[] commits);
    let all = read_prs clock worker "gp5" in
    check (list int) "a commit GitHub does not hold gives no record" [] (numbers all);
    let none = read_prs clock worker ~after:first "gp3" in
    check (list int) "commits no pull request merged give no record" [] (numbers none);
    check string "and the cursor still passes them" third (text "next_cursor" none);
    let at_head = read_prs clock worker ~after:third "gp4" in
    check (list int) "nothing after the head" [] (numbers at_head);
    check string "the cursor stays at the head" third (text "next_cursor" at_head))

(* A since read keeps the pull requests whose merge commit was made at or
   after that time. *)
let test_a_since_read_of_pull_requests_compares_merge_commit_times () =
  with_installation ~declaration:github_granted (fun clock _config worker _ root ->
    let ((first, _, third) as commits) = repository root in
    Lane_addon_host_cycle.register_github_reader (github_fixture ~merged:[ first; third ] commits);
    let commit_time sha = float_of_string (git (Filename.concat root "repos/masc") [ "log"; "-1"; "--format=%ct"; sha ]) in
    let read_since id since =
      worker.listing := [ read ~since id "masc-prs" ];
      publish_lane_change ();
      await clock (fun () -> delivered id worker);
      result_of id worker in
    check (list int) "a time before the history reads every merged pull request" [ 11; 13 ]
      (numbers (read_since "gs1" 0.));
    let later = read_since "gs2" (commit_time third +. 1.) in
    check (list int) "nothing merged after the last commit" [] (numbers later);
    check bool "and no cursor to give" true (member "next_cursor" later = `Null))

let test_github_that_cannot_be_read_waits () =
  with_installation ~declaration:github_granted (fun clock config worker _ root ->
    let commits = repository root in
    Lane_addon_host_cycle.register_github_reader (fun ~repository_id:_ -> Error "the PR reader is not ready");
    worker.listing := [ read "gw1" "masc-prs" ];
    let before = cycles config in
    publish_lane_change ();
    await clock (fun () -> cycles config > before);
    check int "nothing was delivered without a reader" 0 (List.length !(worker.delivered));
    (match member "waiting" (host_requests config) with
     | `List [ waiting ] -> check string "it waits" "source_unavailable" (text "reason" (member "reason" waiting))
     | _ -> fail "a read without a reader must wait");
    Lane_addon_host_cycle.register_github_reader (fun ~repository_id ->
      match github_fixture ~merged:[] commits ~repository_id with
      | Ok session -> Ok { session with Lane_addon_records.post = (fun _ -> Error "rate limited") }
      | Error detail -> Error detail);
    let before = cycles config in
    publish_lane_change ();
    await clock (fun () -> cycles config > before);
    check int "nor while GitHub refuses" 0 (List.length !(worker.delivered)))

let test_read_file_refuses_github_pulls () =
  with_installation ~declaration:github_granted (fun clock _config worker _ root ->
    let first, _, _ = repository root in
    worker.listing := [ `Assoc [ "kind", `String "read_file"; "request_id", `String "gf1"; "source_id", `String "masc-prs"
                               ; "commit", `String first; "path", `String "changelog.d/1.md" ] ];
    publish_lane_change ();
    await clock (fun () -> delivered "gf1" worker);
    check string "read_file reads a repository grant only" "not_allowed" (text "status" (result_of "gf1" worker)))

let asking_manifest = manifest ^ {|[world.asks]
operator=true
|}

let question_json =
  `Assoc [ "question_id", `String "pick"; "header", `String "Ledger"; "prompt", `String "What does the ledger record?"
         ; "choices", `List [ `Assoc [ "choice_id", `String "facts"; "label", `String "Facts"; "description", `Null ]
                            ; `Assoc [ "choice_id", `String "plans"; "label", `String "Plans"; "description", `Null ] ]
         ; "mode", `String "single"; "free_text", `Assoc [ "kind", `String "choices_only" ] ]

let ask id = `Assoc [ "kind", `String "ask"; "request_id", `String id; "questions", `List [ question_json ] ]
let withdraw id ask_id = `Assoc [ "kind", `String "withdraw_ask"; "request_id", `String id; "ask_id", `String ask_id
                                ; "reason", `String "superseded" ]

let operator = { Keeper_ask.surface = Surface_ref.Dashboard { session_id = None }; actor_id = None; display_name = None }

let answer config ask_id =
  Lane_addon_host_cycle.answer_installation_question ~config ~declaration_id:"quiz" ~ask_id
    ~submissions:[ "pick", Keeper_ask.Chose { choice_ids = [ "facts" ] } ] ~responder:operator

let test_a_question_waits_for_the_operator_and_the_answer_starts_a_cycle () =
  with_installation ~manifest:asking_manifest ~listing:[ ask "q1" ] (fun clock config worker _ root ->
    await clock (fun () -> cycles config >= 1);
    check int "nothing is delivered before the answer" 0 (List.length !(worker.delivered));
    (match member "waiting" (host_requests config) with
     | `List [ waiting ] -> check string "it waits for the operator" "awaiting_operator" (text "reason" (member "reason" waiting))
     | _ -> fail "an open question must wait");
    (match Lane_addon_host_cycle.installation_questions ~config ~reader:(question_reader Lane_addon_sources.Operator_configuration) with
     | Ok [ {declaration_id = "quiz"; rows = [ ("q1", (asked, Keeper_ask.Open)) ];
             target = Some (Lane_addon_host_cycle.Package {addon_id = "quiz-package"; _})} ] ->
       check string "asked by the installation" "Host request fixture" asked.Lane_addon_asks.title
     | Ok _ | Error _ -> fail "the question must be listed open under its declaration");
    check bool "the answer is recorded" true (Result.is_ok (answer config "q1"));
    await clock (fun () -> delivered "q1" worker);
    let result = result_of "q1" worker in
    check string "answered" "answered" (text "status" result);
    check bool "with the operator's choice" true
      (member "answers" result = `List [ `Assoc [ "question_id", `String "pick"
                                               ; "response", `Assoc [ "kind", `String "chose"; "choice_ids", `List [ `String "facts" ] ] ] ]);
    check bool "the Keeper question log is untouched" false (Sys.file_exists (Filename.concat root ".masc/keeper_ask")))

let watch_question_targets refreshes _clock _config =
  let id = Printf.sprintf "question-target-%d" (Unix.getpid ()) in
  let waiting = Workspace_dataset_event.Dashboard_observation
      {topic = `Installation_asks; scope = `Workspace} in
  Sse.subscribe_external ~id ~may_read:(fun _ -> true)
    ~callback:(fun (event : Sse.external_event) ->
      match event.ext_payload with
      | `Assoc fields ->
          if Workspace_dataset_event.of_fields fields = Ok waiting then incr refreshes
      | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> ()) ();
  fun () -> Sse.unsubscribe_external id

let test_package_question_survives_a_worker_replacement () =
  let refreshes = ref 0 in
  with_installation ~owner_setup:(watch_question_targets refreshes)
    ~manifest:asking_manifest ~listing:[ask "still-open"] (fun clock config worker _ _ ->
      let active () =
        match Lane_addon_instance.entries (Lane_addon_instance.manager config) with
        | [entry] when entry.seq > 0 -> Some entry.instance_id
        | [_] | [] | _ :: _ :: _ -> None in
      let target reader =
        match Lane_addon_host_cycle.installation_questions ~config ~reader |> unwrap with
        | [{declaration_id = "quiz"; rows = ["still-open", (_, Keeper_ask.Open)]; target}] -> target
        | _ -> fail "expected the same open decision" in
      let package reader =
        match target reader with
        | Some (Lane_addon_host_cycle.Package {addon_id = "quiz-package"; answer_instance_id}) ->
            answer_instance_id
        | _ -> fail "missing package link" in
      let shared = question_reader (Lane_addon_sources.Keeper "helper") in
      await clock (fun () -> cycles config >= 1 && Option.is_some (active ()));
      let first = active () in
      check (option string) "the serving instance" first (package operator_reader);
      check (option string) "a shared reader sees only the link" None (package shared);
      let directory = Lane_addon_declaration_files.configuration_directory config in
      let configure text =
        write (Filename.concat directory "quiz.toml") text;
        ignore (reconcile config directory) in
      configure ("enabled=false
" ^ declaration);
      await clock (fun () -> Lane_addon_inventory.live_instances ~config = []);
      check bool "retiring the worker does not retire the question" true
        (Option.is_none (target operator_reader));
      let release, resume = Eio.Promise.create () in
      let reading = ref false in
      worker.observe_rows := (fun () -> reading := true; Eio.Promise.await release; []);
      configure declaration;
      await clock (fun () -> !reading);
      check (option string) "a connection alone cannot release the old request" None (package operator_reader);
      let before = !refreshes in
      Eio.Promise.resolve resume ();
      await clock (fun () -> Option.is_some (active ()));
      check bool "the first publication refreshes open questions" true (!refreshes > before);
      let next = active () in
      check bool "another worker is serving" true (first <> next);
      check (option string) "the question followed that worker" next (package operator_reader);
      check (option string) "the replacement remains private" None (package shared))

let test_study_is_scoped_to_the_granted_installation () =
  let manifest = asking_manifest ^ {|[interface]
presentation='''{"study":{"questions_lane":"answers","measures_lane":"all","review_lane":"again",
  "scorecard_lane":"score","topics_lane":"subjects","sessions_lane":"games"}}'''
|} in
  let refreshes = ref 0 in
  let owner_setup = watch_question_targets refreshes in
  with_installation ~owner_setup ~manifest ~declaration:wiki_granted ~listing:[ask "first"]
    (fun clock config worker _ _ ->
      await clock (fun () -> cycles config >= 1);
      let groups access = Lane_addon_host_cycle.installation_questions ~config ~reader:(question_reader access) |> unwrap in
      let lookup ?(access = Lane_addon_sources.Operator_configuration) ask_id =
        Lane_addon_host_cycle.installation_study ~config ~access ~declaration_id:"quiz" ~ask_id |> unwrap in
      let check_private () =
        check bool "a Keeper cannot read the question or response" true
          (groups (Lane_addon_sources.Keeper "helper") = []);
        check bool "the log is not shared" true (groups Lane_addon_sources.Unauthenticated = []);
        List.iter (fun access ->
          check bool "the address and answer state are private" true
            (lookup ~access None = Lane_addon_host_cycle.Missing_question
             && lookup ~access (Some "first") = Lane_addon_host_cycle.Missing_question))
          [Lane_addon_sources.Keeper "helper"; Lane_addon_sources.Unauthenticated] in
      check_private ();
      let live = List.hd (Lane_addon_inventory.live_instances ~config) in
      (match groups Lane_addon_sources.Operator_configuration with
       | [{declaration_id = "quiz"; rows = ["first", (question, Keeper_ask.Open)];
           target = Some (Lane_addon_host_cycle.Study (instance_id, study))}] ->
           check bool "the question was recorded for the operator alone" true
             (question.Lane_addon_asks.visibility = Lane_addon_visibility.Operator_only);
           check string "answers target the live worker" live.instance_id instance_id;
           check string "the package chooses the answer lane" "answers" study.questions_lane
       | _ -> fail "missing study address on the open question");
      let check_address instance_id =
        match lookup None with
        | Lane_addon_host_cycle.Installation (Some (actual, study)) ->
          check string "the active configured worker" instance_id actual;
          check string "the configured score lane" "all" study.measures_lane
        | _ -> fail "expected a study worker" in
      check_address live.instance_id;
      let entry = match Lane_addon_instance.entries (Lane_addon_instance.manager config) with
        | [entry] -> entry
        | [] | _ :: _ :: _ -> fail "expected one quiz worker" in
      let read_again error =
        let before = !(worker.observations) and notices = !refreshes in
        worker.observe_error := error;
        Lane_addon_instance.wake entry;
        await clock (fun () ->
          !(worker.observations) > before && entry.observation_failed = Option.is_some error
          && match entry.state with
             | Lane_addon_lifecycle.Attached | Failed _ -> true
             | Observing | Detaching _ | Detached _ -> false);
        !refreshes - notices in
      check int "a failed observation withdraws the old address" 1 (read_again (Some "offline"));
      (match groups Lane_addon_sources.Operator_configuration with
       | [{rows = ["first", (_, Keeper_ask.Open)]; target = Some Lane_addon_host_cycle.Study_waiting; _}] -> ()
       | _ -> fail "the question must still open as a quiz without a grade address");
      check int "another failed read leaves the same question waiting" 0 (read_again (Some "offline"));
      check int "one refresh when results become available again" 1 (read_again None);
      check_address live.instance_id;
      check bool "an open question cannot resolve to answers" true
        (lookup (Some "first") = Lane_addon_host_cycle.Open_question);
      check bool "an unknown question cannot resolve to answers" true
        (lookup (Some "missing") = Lane_addon_host_cycle.Missing_question);
      check bool "the operator can still submit" true (Result.is_ok (answer config "first"));
      let answered_address () =
        match lookup (Some "first") with
        | Lane_addon_host_cycle.Answered_question (Some (id, _)) -> id
        | _ -> fail "expected the answer's current worker" in
      check string "the original worker has the answer" live.instance_id (answered_address ());
      check_private ();
      let before_stop = !refreshes in
      let directory = Lane_addon_declaration_files.configuration_directory config in
      write (Filename.concat directory "quiz.toml") ("enabled=false\n" ^ declaration);
      ignore (reconcile config directory);
      let helper = Lane_addon_sources.Keeper "helper" in
      check bool "the replacement declaration itself is shared" true
        (Lane_addon_binding_visibility.reads_declaration (Lane_addon_instance.manager config)
           ~access:helper "quiz");
      check_private ();
      (match groups Lane_addon_sources.Operator_configuration with
       | [{rows = ["first", (_, Keeper_ask.Answered_by _)];
           target = Some Lane_addon_host_cycle.Study_disabled; _}] -> ()
       | _ -> fail "a dormant quiz keeps its answer and study screen without a worker address");
      check bool "retirement withholds the worker without losing the answer" true
        (lookup None = Lane_addon_host_cycle.Installation None
         && lookup (Some "first") = Lane_addon_host_cycle.Answered_question None);
      await clock (fun () -> Lane_addon_inventory.live_instances ~config = []);
      check bool "the queue learns that the old address is gone" true (!refreshes > before_stop);
      let before_start = !refreshes in
      write (Filename.concat directory "quiz.toml") wiki_granted;
      ignore (reconcile config directory);
      await clock (fun () -> cycles config >= 1);
      check bool "the replacement refreshes the queue without another question" true
        (!refreshes > before_start);
      let replacement = answered_address () in
      check bool "the answer follows the replacement" true (not (String.equal live.instance_id replacement));
      check_address replacement;
      check_private ())

let test_an_answer_clears_an_open_ask_during_another_request () =
  let grading, start_grading = Eio.Promise.create () in
  let grade_ready, finish_grading = Eio.Promise.create () in
  let delivering, start_delivering = Eio.Promise.create () in
  let delivery_ready, finish_delivering = Eio.Promise.create () in
  let grade_delivered = ref false in
  let make_runner state ~before_dispatch:_ ~after_failed_call:_ ~lane_key:_ ~schema:_ ~size_refused:_ _ =
    incr state.resolutions;
    Ok (fun ~validate ->
      Eio.Promise.resolve start_grading ();
      Eio.Promise.await grade_ready;
      answered ~validate) in
  let during_delivery entering =
    if entering && !grade_delivered then (
      Eio.Promise.resolve start_delivering ();
      Eio.Promise.await delivery_ready) in
  let waiting_asks config =
    member "waiting" (host_requests config)
    |> Yojson.Safe.Util.to_list |> List.map (text "request_id") in
  with_installation ~manifest:asking_manifest ~make_runner ~during_delivery
    ~listing:[ask "q1"; ask "q2"] (fun clock config worker _ _root ->
      Fun.protect ~finally:(fun () ->
        ignore (Eio.Promise.try_resolve finish_grading ());
        ignore (Eio.Promise.try_resolve finish_delivering ())) (fun () ->
        await clock (fun () -> cycles config >= 1);
        check (list string) "both questions await an operator" ["q1"; "q2"] (waiting_asks config);
        worker.on_deliver := (fun arguments ->
          if text "request_id" arguments = "grade" then grade_delivered := true);
        worker.listing := [ask "q1"; ask "q2"; exact "grade"];
        publish_lane_change ();
        Eio.Promise.await grading;
        check bool "the operator answer is recorded" true (Result.is_ok (answer config "q1"));
        check (list string) "the answered question is absent while grading continues"
          ["q2"] (waiting_asks config);
        Eio.Promise.resolve finish_grading ();
        Eio.Promise.await delivering;
        check (list string) "the older cycle cannot restore the answered question"
          ["q2"] (waiting_asks config);
        Eio.Promise.resolve finish_delivering ();
        await clock (fun () -> delivered "q1" worker);
        check string "the package still receives the answer" "answered"
          (text "status" (result_of "q1" worker))))

let test_an_answer_given_while_the_worker_is_down_reaches_the_next_worker () =
  with_installation ~manifest:asking_manifest ~listing:[ ask "q2" ] (fun clock config worker _ root ->
    await clock (fun () -> cycles config >= 1);
    let directory = Filename.concat root ".masc/config/lane-addons" in
    let path = Filename.concat directory "quiz.toml" in
    Sys.rename path (path ^ ".off");
    ignore (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> unwrap);
    await clock (fun () -> host_requests config = `Null);
    check bool "answered while no worker runs" true (Result.is_ok (answer config "q2"));
    Sys.rename (path ^ ".off") path;
    ignore (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> unwrap);
    await clock (fun () -> delivered "q2" worker);
    check string "the next worker receives it" "answered" (text "status" (result_of "q2" worker)))

let test_only_the_package_withdraws_its_question () =
  with_installation ~manifest:asking_manifest ~listing:[ ask "q3" ] (fun clock config worker _ _root ->
    await clock (fun () -> cycles config >= 1);
    worker.listing := [ withdraw "w1" "q3"; ask "q3" ];
    publish_lane_change ();
    await clock (fun () -> delivered "w1" worker && delivered "q3" worker);
    check string "the withdrawal is answered" "withdrawn" (text "status" (result_of "w1" worker));
    check string "and the question ends withdrawn" "withdrawn" (text "status" (result_of "q3" worker));
    match answer config "q3" with
    | Error (Lane_addon_asks.Already_withdrawn _) -> ()
    | Ok _ | Error _ -> fail "an answer after the package withdrew must be refused")

let test_an_oversized_operator_answer_uses_source_free_continuations () =
  let question = `Assoc ["question_id", `String "detail"; "header", `String "Details";
    "prompt", `String "Describe the evidence"; "choices", `List []; "mode", `String "single";
    "free_text", `Assoc ["kind", `String "allowed"; "hint", `String "Full explanation"]] in
  let request = `Assoc ["kind", `String "ask"; "request_id", `String "large-answer";
    "questions", `List [question]; "context", `String "Keep the complete operator answer"] in
  with_installation ~manifest:asking_manifest ~listing:[request] (fun clock config worker _ _root ->
    await clock (fun () -> cycles config >= 1);
    let complete, marker = capture_retained_result worker ~id:"large-answer" ~source_id:None in
    let answer = String.make 12000 'a' ^ "\nFull answer" in
    check bool "the large free-text answer was recorded" true
      (Result.is_ok (Lane_addon_host_cycle.answer_installation_question ~config ~declaration_id:"quiz"
        ~ask_id:"large-answer" ~submissions:["detail", Keeper_ask.Wrote answer] ~responder:operator));
    await clock (fun () -> Option.is_some !complete);
    check bool "Ask results have no record-source authority" true
      (member "source_id" (Option.get !marker) = `Null);
    let result = Option.get !complete in
    check string "the original result remains answered" "answered" (text "status" result);
    check bool "the operator's entire answer survives bounded delivery" true
      (member "answers" result = `List [`Assoc ["question_id", `String "detail";
        "response", `Assoc ["kind", `String "wrote"; "text", `String answer]]]);
    let first = Option.get !marker in
    worker.on_deliver := ignore;
    worker.listing := [request];
    publish_lane_change ();
    await clock (fun () -> List.length (List.filter (fun arguments ->
      text "request_id" arguments="large-answer") !(worker.delivered))=2);
    check bool "relisting reuses exactly the retained first answer" true
      (result_of "large-answer" worker = first))

let test_a_package_without_world_asks_is_not_allowed_to_ask () =
  with_installation ~listing:[ ask "q4" ] (fun clock config worker _ _root ->
    await clock (fun () -> delivered "q4" worker);
    check string "not allowed" "not_allowed" (text "status" (result_of "q4" worker));
    check bool "and nothing is recorded" true
      (Lane_addon_host_cycle.installation_questions ~config ~reader:operator_reader = Ok []))

let ask_for id keeper = match ask id with
  | `Assoc members -> `Assoc (members @ [ "keeper", `String keeper ])
  | _ -> fail "an ask is an object"

(* The worker writes the name, so only a Keeper the host saw calling is told.
   The worker lists the question when the call that made it returns. *)
let test_a_question_is_for_a_keeper_that_called () =
  let tool = Mcp_protocol.Mcp_types.tool_of_yojson (`Assoc [ "name", `String "show_cards"
                                                           ; "inputSchema", `Assoc [ "type", `String "object" ] ]) |> unwrap in
  let asks_a_person = ref ignore in
  with_installation ~manifest:(asking_manifest ^ "[world.tools]\nexport=[\"show_cards\"]\n")
    ~exported_tool:(tool, (fun _ -> !asks_a_person (); Ok (Mcp_protocol.Mcp_types.tool_result_of_text "asked")))
    (fun clock config worker _ _root ->
      let export () = (Lane_addon_exports.tool_export_snapshot ~config ~access:Lane_addon_sources.Operator_configuration ~reserved:[]).exports
        |> List.find_opt (fun (export : Lane_addon_exports.tool_export) -> export.tool.name = "show_cards") in
      await clock (fun () -> Option.is_some (export ()));
      let export = match export () with Some export -> export | None -> fail "the tool must be exported" in
      asks_a_person := (fun () -> worker.listing := [ ask_for "q5" "alpha"; ask_for "q6" "beta" ]);
      (match Lane_addon_tool_call.call_exported_tool_with_principal ~principal:(Some (Lane_addon_call_context.Keeper "alpha"))
               ~config ~access:Lane_addon_sources.Operator_configuration ~reserved:[] ~export ~arguments:(`Assoc []) with
       | Ok _ -> ()
       | Error _ -> fail "the call must reach the worker");
      let asked () = match Lane_addon_host_cycle.installation_questions ~config ~reader:(question_reader Lane_addon_sources.Operator_configuration) with
        | Ok [ {declaration_id = "quiz"; rows; target = Some (Lane_addon_host_cycle.Package {addon_id = "quiz-package"; _})} ] ->
          List.map (fun (id, ((ask : Lane_addon_asks.ask), _)) ->
              id, Option.map (fun ({ keeper; called } : Lane_addon_asks.asked_for) -> Keeper_id.Keeper_name.to_string keeper, called)
                    ask.asked_for) rows
          |> List.sort compare
        | Ok _ -> []
        | Error detail -> fail detail in
      await clock (fun () -> List.length (asked ()) = 2);
      check (list (pair string (option (pair string bool)))) "alpha called, beta did not"
        [ "q5", Some ("alpha", true); "q6", Some ("beta", false) ] (asked ());
      worker.listing := [ ask_for "q5" "beta" ];
      publish_lane_change ();
      await clock (fun () -> delivered "q5" worker);
      check string "the same id for another Keeper is another question" "request_id_reused"
        (text "status" (result_of "q5" worker)))

let web_search id =
  Lane_addon_host_request.to_json (Web_search {
    request_id=id; query="original evidence"; limit=Some 3})

let storage_manifest = manifest_with_world "shared_storage=true\n"

let storage_request id kind fields =
  `Assoc (("kind", `String kind) :: ("request_id", `String id) :: fields)

let test_storage_document () =
  with_installation ~manifest:storage_manifest ~declaration:("operator_authority=true\n" ^ declaration)
    (fun _ config _ _ root ->
      let directory = Filename.concat root ".masc/config/lane-addons" in
      let read access leaf =
        Lane_addon_declaration_files.read_declaration ~access ~config (`Assoc ["source_path", `String (Filename.concat directory leaf)])
      in
      check bool "operator can read private declaration" true
        (Result.is_ok (read Lane_addon_sources.Operator_configuration "quiz.toml"));
      List.iter (fun access ->
        let refused = read access "quiz.toml" in
        check bool "private declaration is indistinguishable from missing" true
          (Result.is_error refused && refused = read access "missing.toml");
        let proposed = "id=\"other\"\nrun_id=\"other\"\nmanifest_path=\"../../package.toml\"\n[binding]\nsources=[]\n" in
        check bool "an unmarked storage installation cannot be created" true
          (Result.is_error (Lane_addon_declaration_files.save_declaration ~access ~config
             (`Assoc ["mode", `String "create"; "file_name", `String "other.toml";
                      "source_text", `String proposed]))))
        [Lane_addon_sources.Unauthenticated; Keeper "editor"])

let test_private_state_cannot_become_shared () =
  let persistent body = body ^ "\n[world.state]\nmode=\"persistent\"\n" in
  with_installation ~manifest:(persistent storage_manifest)
    ~declaration:("operator_authority=true\n" ^ declaration) (fun clock config _ _ root ->
      await clock (fun () -> cycles config >= 1);
      let directory = Filename.concat root ".masc/config/lane-addons" in
      let reconcile () = reconcile config directory in
      let original = List.hd (Lane_addon_inventory.live_instances ~config) in
      write (Filename.concat root ".masc/package.toml") (persistent manifest);
      let check_refused () =
        check bool "private state cannot be mounted by a shared successor" true
          (member "issues" (reconcile ()) |> Yojson.Safe.Util.to_list <> []);
        check bool "old storage authority stops" true (Lane_addon_inventory.storage_installations ~config = []);
        let public = Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Unresolved_turn ~access:Lane_addon_sources.Unauthenticated
          ~operation:Lane_addon_operation.Inspect ~config (`Assoc [])
          |> Result.map_error Lane_addon_operation.error_to_string |> unwrap in
        let rows = member "declarations" (member "configuration" public) |> Yojson.Safe.Util.to_list in
        check bool "no private instance in a public declaration" true
          (List.for_all (fun row -> member "instance_id" row = `Null && member "applied_revision" row = `Null) rows)
      in
      check_refused ();
      await clock (fun () -> host_requests config = `Null);
      check_refused ();
      check bool "a detached worker protects the same state" true
        (List.for_all (fun (e : Lane_addon_inventory.inventory_instance) -> e.instance_id = original.instance_id)
          (Lane_addon_inventory.live_instances ~config)))

let test_storage_with_keeper_sources () =
  with_installation (fun _ config _ _ root ->
    let directory = Filename.concat root ".masc/config/lane-addons" in
    let access = Lane_addon_sources.Keeper "editor" in
    let bytes = {|id="private-transfer"
run_id="editor-world"
manifest_path="../../package.toml"
[binding]
sources=[]
|} in
    let save mode extra = Lane_addon_declaration_files.save_declaration ~access ~config
      (`Assoc (["mode",`String mode; "file_name",`String "private.toml"; "source_text",`String bytes] @ extra))
    in
    let read () = Lane_addon_declaration_files.read_declaration ~access ~config
      (`Assoc ["source_path", `String (Filename.concat directory "private.toml")]) in
    let edit result = result |> Result.map_error (fun e -> e.Lane_addon_declaration.message) |> unwrap in
    ignore (edit (save "create" []));
    let before = edit (read ()) in
    write (Filename.concat root ".masc/package.toml") storage_manifest;
    let denied = function
      | Error {Lane_addon_declaration.current=None;_} -> true
      | Ok _ | Error {current=Some _;_} -> false in
    check bool "a matching old source revision cannot authorize a different manifest" true (denied (read ()));
    check bool "a save at that revision supplies no declaration text" true
      (denied (save "save" ["expected_source_revision",member "source_revision" before]));
    (* Each of these is private to the Keeper whose identity its webhook
       carries. Both are off, so neither needs a signing key. *)
    write (Filename.concat root ".masc/inbox.toml") {|id="inbox"
revision="1"
title="Inbox"
image="fixture/image"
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
    List.iter (fun keeper ->
      write (Filename.concat directory (keeper ^ ".toml")) (Printf.sprintf {|id=%S
enabled=false
run_id="editor-world"
manifest_path="../../inbox.toml"
[binding]
sources=[]
[[webhooks]]
id="receive"
direction="inbound"
protocol="masc_v1"
identity={kind="keeper",keeper=%S}
output_id="received"
secret_name="signing"
|} keeper keeper)) ["editor"; "listener"];
    write (Filename.concat directory "private.toml") {|id="private-transfer"
operator_authority=true
run_id="editor-world"
manifest_path="../../package.toml"
[binding]
sources=[{kind="lane_output",source_id="a",installation_id="editor",selection="latest_completed"},{kind="lane_output",source_id="b",installation_id="listener",selection="latest_completed"}]
|};
    let report = reconcile config directory in
    check bool "combining Keeper inputs does not hide their owners" true
      (member "issues" report |> Yojson.Safe.Util.to_list |> List.exists (fun issue ->
        member "message" issue = `String "shared storage conflicts with a Keeper-owned binding"));
    check bool "no eligible storage worker" true (Lane_addon_inventory.storage_installations ~config = []))

let test_shared_storage_admission () =
  let listing = [storage_request "s" "storage_list" []] in
  with_installation ~listing (fun clock config worker _ _ ->
    await clock (fun () -> delivered "s" worker);
    check string "another host port does not grant storage" "not_allowed"
      (text "status" (result_of "s" worker));
    check bool "not assignable" true (Lane_addon_inventory.storage_installations ~config = []));
  with_installation ~manifest:storage_manifest (fun _ config _ _ root ->
    check bool "operator marker required before starting" true
      ((Lane_addon_inventory.live_instances ~config) = []);
    match Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
      ~access:Lane_addon_sources.Operator_configuration ~config
      ~operation:Lane_addon_operation.Attach
      (`Assoc ["manifest_path", `String (Filename.concat root ".masc/package.toml");
               "run_id", `String "manual"; "binding", `Assoc ["sources", `List []]]) with
    | Error _ -> ()
    | Ok _ -> fail "manual Attach is not an operator declaration")

let test_storage_operator_turn () =
  with_installation ~manifest:storage_manifest ~declaration:("operator_authority=true\n" ^ declaration)
    (fun clock config _ _ base_path ->
      await clock (fun () -> cycles config >= 1);
      let instance = List.hd (Lane_addon_inventory.live_instances ~config) in
      let target = ["instance_id", `String instance.instance_id] in
      let store = Lane_addon_store.create ~root:(Filename.concat base_path ".masc/lane-addons") in
      let bindings = unwrap (Lane_addon_store.bindings store) in
      let keeper = "studio-helper" in
      Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:[keeper] (fun _ ->
        let keeper_caller = Keeper_access.caller_of_keeper_turn keeper in
        check bool "operator-owned turn" true (keeper_caller = Keeper_access.Operator_keeper_turn);
        let access = Lane_addon_sources.Keeper keeper in
        let denied operation fields =
          match Lane_addon_runtime.dispatch ~config ~caller:keeper ~keeper_caller ~access ~operation
                  (`Assoc (target @ fields)) with
          | Error (Lane_addon_operation.Policy_rejected _) -> ()
          | Error e -> fail ("expected an authority refusal: " ^ Lane_addon_operation.error_to_string e)
          | Ok _ -> fail "a Keeper exercised the installation's authority" in
        denied Lane_addon_operation.Observe [];
        denied Lane_addon_operation.Act ["expected_incarnation", `String instance.incarnation;
          "request_id", `String "copy"; "action", `Assoc []];
        denied Lane_addon_operation.Action_status ["request_id", `String "copy"];
        let allows access keeper_caller = Result.is_ok
          (Lane_addon_retained_binding.authorize_retained_read ~keeper_caller ~bindings ~access (`Assoc target)) in
        check bool "no subscription read by the Keeper" false (allows access keeper_caller);
        let operator = Keeper_access.Caller (Masc_test_deps.operator_caller ()) in
        check bool "operator can still read the same binding" true
          (allows Lane_addon_sources.Operator_configuration operator)))

let test_shared_storage_host_cycle () =
  let module Storage = Keeper_storage in
  with_installation ~manifest:storage_manifest ~declaration:("operator_authority=true\n" ^ declaration)
    (fun clock config worker _ base_path ->
      await clock (fun () -> cycles config >= 1);
      let lane = match Lane_addon_inventory.storage_installations ~config with
        | [lane] -> lane
        | _ -> fail "expected one applied storage worker"
      in
      let instance_id = match (Lane_addon_inventory.live_instances ~config) with
        | [instance] -> instance.instance_id
        | _ -> fail "expected one running instance"
      in
      let private_read = Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Unresolved_turn
        ~access:Lane_addon_sources.Unauthenticated ~config
        ~operation:Lane_addon_operation.Inspect (`Assoc []) in
      check bool "storage observations are private from the first turn" true
        (match private_read with Error _ -> true | Ok json -> member "instances" json = `List []);
      let ok result = unwrap (Result.map_error Storage.error_message result) in
      let name = "team" and path = Filename.concat base_path "shared" in
      let file = Filename.concat path "drafts/a.bin" in
      let input = "\000\255\007" in
      write file input;
      ok (Storage.set ~base_path ~name ~path ~grants:[]);
      let change update =
        let current = List.hd (ok (Storage.inspect ~base_path ~reads_keeper:(Fun.const false))) in
        ok (Storage.change_lane ~base_path ~name ~expected_revision:current.revision update)
      in
      let ask id kind fields =
        worker.listing := [storage_request id kind fields];
        publish_lane_change ();
        await clock (fun () -> delivered id worker);
        result_of id worker
      in
      let location = ["storage", `String name; "directory", `List [`String "drafts"]] in
      let read id name = ask id "storage_read" (("name", `String name) :: location) in
      let add id bytes = ask id "storage_add"
        (("content_base64", `String (Base64.encode_string bytes)) :: ("name", `String "b.bin") :: location) in
      let status label expected body = check string label expected (text "status" body) in
      check bool "no implicit access" true (member "folders" (ask "ls0" "storage_list" []) = `List []);
      status "known name cannot bypass the grant" "not_allowed" (read "r0" "a.bin");
      change (Allow_lane {lane; permission=Read});
      status "staging names are not readable" "invalid_name" (read "hidden" ".atomic_sample.tmp");
      check bool "only alias and access cross the port" true
        (member "folders" (ask "ls1" "storage_list" []) =
           `List [`Assoc ["storage", `String name; "access", `String "read"]]);
      check bool "list regular files" true
        (member "files" (ask "files" "storage_files" location) =
           `List [`Assoc ["name", `String "a.bin"; "bytes", `Int (String.length input)]]);
      let received = read "r1" "a.bin" in
      check string "binary content" (Base64.encode_string input) (text "content_base64" received);
      check string "digest" (Agent_core_sha256.hex input) (text "sha256" received);
      status "read only" "not_allowed" (add "w0" input);
      let output = Filename.concat path "drafts/b.bin" in
      check bool "no file created" false (Sys.file_exists output);
      change (Allow_lane {lane; permission=Read_write});
      status "create" "ok" (add "w1" input);
      status "identical retry" "ok" (add "w2" input);
      status "no overwrite" "different_file" (add "w3" "changed");
      check string "new file preserves exact bytes" input (Fs_compat.load_file output);
      write file (String.make fixture_frame 'x');
      status "does not retain oversized contents" "too_large" (read "large" "a.bin");
      let store = Lane_addon_store.create ~root:(Filename.concat base_path ".masc/lane-addons") in
      List.iter (fun request_id ->
        check bool "no retained link for storage" true
          (Lane_addon_store.load_host_result store ~instance_id ~request_id = Ok None))
        ["large"; "r1"; "w1"];
      change (Revoke_lane lane.installation_id);
      status "revoke before the next request" "not_allowed" (read "after" "b.bin");
      check string "revocation leaves files" input (Fs_compat.load_file output))

let search_manifest = manifest_with_world "web_search=true\n"

let search_result search : Lane_addon_search_result.result = {
  serving_provider=Some "fixture-provider";
  provider_errors=["previous-provider", "unavailable"];
  search;
}

let install_search_runner calls result _clock _config =
  Lane_addon_host_cycle.register_web_search_runner (fun ~access:_ ~query ~limit ->
    calls := (query, limit) :: !calls;
    Ok result);
  fun () -> ()

let check_search_declaration root expected =
  let package = Lane_addon_manifest.load ~path:(Filename.concat root ".masc/package.toml")
    |> Result.map_error Lane_addon_manifest.error_to_string |> unwrap in
  check bool "the actual manifest loader admits the search declaration" expected package.web_search

let check_search_result expected actual =
  let decoded = Lane_addon_search_result.result_of_json actual |> unwrap in
  check (option string) "the serving provider survives delivery"
    expected.Lane_addon_search_result.serving_provider decoded.serving_provider;
  check (list (pair string string)) "previous provider failures survive delivery"
    expected.provider_errors decoded.provider_errors;
  check bool "the complete provider result survives delivery" true (expected.search = decoded.search)

let test_web_search_requires_the_package_declaration () =
  List.iter (fun manifest ->
    let calls = ref [] in
    let result = search_result (`Assoc ["rows", `List []]) in
    with_installation ~manifest ~listing:[web_search "undeclared-search"]
      ~owner_setup:(install_search_runner calls result)
      (fun clock _config worker _ root ->
        check_search_declaration root false;
        await clock (fun () -> delivered "undeclared-search" worker);
        check string "another host port does not grant web search" "not_allowed"
          (text "status" (result_of "undeclared-search" worker));
        check (list (pair string (option int))) "the host provider runner was never called" [] !calls))
    [manifest; manifest_with_world "web_search=false\n"]

let test_web_search_delivers_one_decodable_result () =
  let calls = ref [] in
  let result = search_result (`Assoc ["rows", `List [
    `Assoc ["url", `String "https://example.invalid/evidence"; "title", `String "Original source"]]]) in
  with_installation ~manifest:search_manifest ~listing:[web_search "inline-search"]
    ~owner_setup:(install_search_runner calls result)
    (fun clock _config worker _ root ->
      check_search_declaration root true;
      await clock (fun () -> delivered "inline-search" worker);
      check_search_result result (result_of "inline-search" worker);
      check (list (pair string (option int))) "the original query and limit reach the runner once"
        ["original evidence", Some 3] !calls)

let test_web_search_retains_the_original_result_without_rerunning () =
  let calls = ref [] in
  let result = search_result (`Assoc ["context_text", `String (String.make 12000 's');
    "sources", `List [`String "https://example.invalid/full-source"]]) in
  with_installation ~manifest:search_manifest
    ~owner_setup:(install_search_runner calls result)
    (fun clock _config worker _ root ->
      check_search_declaration root true;
      let complete, marker = capture_retained_result worker ~id:"retained-search" ~source_id:None in
      let request = web_search "retained-search" in
      worker.listing := [request];
      publish_lane_change ();
      await clock (fun () -> Option.is_some !complete);
      check_search_result result (Option.get !complete);
      check bool "search continuations carry no record source authority" true
        (member "source_id" (Option.get !marker) = `Null);
      worker.on_deliver := ignore;
      worker.listing := [request];
      publish_lane_change ();
      await clock (fun () -> List.length (List.filter (fun arguments ->
        text "request_id" arguments="retained-search") !(worker.delivered))=2);
      check bool "relisting restores the same retained result" true
        (result_of "retained-search" worker = Option.get !marker);
      check (list (pair string (option int))) "retained recovery does not call the provider again"
        ["original evidence", Some 3] !calls)

let () =
  Mirage_crypto_rng_unix.use_default ();
  run "lane add-on host request cycle"
    [ ( "cycle"
      , [ test_case "a submit in the replacement gap is not sent and reaches the next worker" `Quick
            test_submit_in_the_replacement_gap_is_not_sent_and_reaches_the_next_worker
        ; test_case "a taken moment answers on a domain that owns nothing" `Quick
            test_a_taken_moment_answers_on_a_domain_that_owns_nothing
        ; test_case "a started worker gets its final result once" `Quick test_a_started_worker_gets_its_final_result_once
        ; test_case "an undeclared output ends and the cycle goes on" `Quick
            test_an_undeclared_output_ends_and_the_cycle_goes_on
        ; test_case "an exported reply starts its pending host work" `Quick
            (test_an_exported_reply_starts_its_pending_host_work ~is_error:false)
        ; test_case "an exported worker error can retain pending host work" `Quick
            (test_an_exported_reply_starts_its_pending_host_work ~is_error:true)
        ; test_case "retirement cancels exact before worker cleanup finishes" `Quick test_retirement_cancels_exact_before_worker_cleanup_finishes
        ; test_case "retirement cancels every exact call running side by side" `Quick
            test_retirement_cancels_every_exact_call_running_side_by_side
        ; test_case "a declared count reaches the running worker" `Quick test_a_declared_count_reaches_the_running_worker
        ; test_case "original tool destination survives replacement and reattachment" `Quick
            test_original_tool_destination_survives_replacement_and_reattachment
        ; test_case "a Candle runner asks only the appraiser of its first question" `Quick
            test_a_candle_runner_asks_only_the_appraiser_of_its_first_question
        ; test_case "UI category edits preserve original workers and tool authority" `Quick
            test_category_edit_preserves_original_export_and_worker
        ; test_case "schema key order edits preserve original workers and tool authority" `Quick
            test_schema_key_order_edit_preserves_original_export_and_worker
        ; test_case "a request that is not final waits for the next event" `Quick
            test_a_request_that_is_not_final_waits_for_the_next_event
        ; test_case "a walk answers where no lane table does" `Quick
            test_a_walk_answers_where_no_lane_table_does
        ; test_case "live export preserves original provider wait without dispatch" `Quick
            test_export_reading_retains_typed_provider_wait_without_dispatch
        ; test_case "a transient wait retains mixed HTTP refusals for just one walk" `Quick
            test_http_refusals_belong_to_one_wait
        ; test_case "a request listed again after delivery ends the cycle" `Quick
            test_a_request_listed_again_after_delivery_ends_the_cycle
        ; test_case "a refused listing is logged once and when it is over" `Quick
            test_a_refused_listing_is_logged_once_and_when_it_is_over
        ; test_case "a paged listing is read to an empty page" `Quick
            test_a_paged_listing_is_read_to_an_empty_page
        ; test_case "a one-answer worker is asked without a cursor" `Quick
            test_a_one_answer_worker_is_asked_without_a_cursor
        ; test_case "a retry replaces just its previous wait before the cycle finishes" `Quick
            test_rechecking_a_wait_does_not_hide_its_neighbours
        ; test_case "a waiting request does not take the turn of the next page" `Quick
            test_a_waiting_request_does_not_take_the_turn_of_the_next_page
        ; test_case "requests of two pages run side by side" `Quick
            test_requests_of_two_pages_run_side_by_side
        ; test_case "a committed result is visible while a peer is blocked" `Quick
            test_committed_result_precedes_a_blocked_peer
        ; test_case "a queued action precedes the repeat walk" `Quick
            (test_action_before_repeat_walk ~sampling:false)
        ; test_case "a queued action precedes the repeat sampling walk" `Quick
            (test_action_before_repeat_walk ~sampling:true)
        ; test_case "sampling shares one read across consecutive walks" `Quick
            test_sampling_preserves_one_read_across_walks
        ; test_case "pass bound yields to queued action and reschedules remaining chain" `Quick
            test_host_cycle_bounds_passes_and_services_queued_action
        ; test_case "page bound stops an endless waiting listing without starving observe" `Quick
            test_host_cycle_bounds_endless_pages
        ; test_case "an empty preparing page is revisited without a new host event" `Quick
            test_maintenance_delivers_after_preparation
        ; test_case "a finite listing continues after a full window of waiting pages" `Quick
            test_maintenance_reaches_a_ready_tail
        ; test_case "a new hint revisits the head and resumes an interrupted tail" `Quick
            test_new_hint_before_an_interrupted_tail
        ; test_case "a hint during the head check survives the next tail window" `Quick
            (test_hint_with_a_queued_continuation ~during_recheck:true)
        ; test_case "a hint while the tail is queued waits for just one window" `Quick
            (test_hint_with_a_queued_continuation ~during_recheck:false)
        ; test_case "sampling retries the head after the promised tail fails" `Quick
            test_pending_hint_survives_a_failed_tail
        ; test_case "an indirect sampling reader receives only the final refresh" `Quick
            (test_sampling_reader ~join:`Early)
        ; test_case "a sampling reader can join during an early read" `Quick
            (test_sampling_reader ~join:`During_read)
        ; test_case "an unrelated sampling reader permits publication" `Quick
            (test_sampling_reader ~join:`Unrelated)
        ; test_case "acceptance during a read remains due" `Quick
            test_acceptance_during_a_read_remains_due
        ; test_case "a page that does not rise above its cursor ends the cycle" `Quick
            test_a_page_that_does_not_rise_above_its_cursor_ends_the_cycle
        ; test_case "a result larger than the frame is delivered as its size" `Quick
            test_a_result_larger_than_the_frame_is_delivered_as_its_size
        ; test_case "a listing with an unknown kind is refused whole" `Quick
            test_a_listing_with_an_unknown_kind_is_refused_whole ] )
    ; ( "owner wakes"
      , [ test_case "scope, metadata publication and the existing MCP bridge" `Quick
            test_scoped_owner_wakes_preserve_mcp_and_metadata_publication
        ; test_case "accepted original and restored results wake outside the RPC" `Quick
            test_exact_result_wakes_after_rpc_and_isolates_observer_failure
        ; test_case "an unaccepted result does not wake its owner" `Quick
            (test_only_accepted_exact_results_wake_owner Unaccepted)
        ; test_case "a malformed receipt does not wake its owner" `Quick
            (test_only_accepted_exact_results_wake_owner Malformed)
        ; test_case "a lost receipt does not wake its owner" `Quick
            (test_only_accepted_exact_results_wake_owner Transport_failed)
        ; test_case "an accepted non-Exact request does not wake an Exact owner" `Quick
            (test_only_accepted_exact_results_wake_owner Non_exact)
        ] )
    ; ( "grants"
      , [ test_case "a failed binding holds the walk and actions until observation recovers" `Quick
            test_failed_binding_holds_the_first_walk
        ; test_case "a failed first binding wakes an already attached reader" `Quick
            test_first_binding_failure_wakes_a_reader
        ; test_case "a manual attach with grants is refused" `Quick test_a_manual_attach_with_grants_is_refused ] )
    ; ( "board reads"
      , [ test_case "a granted board is read oldest first and retained" `Quick
            test_a_granted_board_is_read_oldest_first_and_retained
        ; test_case "a cursor reads only what came after" `Quick test_a_cursor_reads_only_what_came_after
        ; test_case "a page holds what fits the frame" `Quick test_a_page_holds_what_fits_the_frame
        ; test_case "a since read keeps what was made from that time" `Quick
            test_a_since_read_keeps_what_was_made_from_that_time
        ; test_case "an ungranted source or a foreign cursor is not allowed" `Quick
            test_an_ungranted_source_or_a_foreign_cursor_is_not_allowed
        ; test_case "a giant first record preserves the next record" `Quick
            test_a_giant_first_record_is_delivered_without_losing_the_next_record ] )
    ; ( "repository reads"
      , [ test_case "a repository is read by first-parent commits" `Quick
            test_a_repository_is_read_by_first_parent_commits
        ; test_case "commits of every shape keep their fields" `Quick
            test_commits_of_every_shape_keep_their_fields
        ; test_case "an unreadable commit ends the page before it" `Quick
            test_an_unreadable_commit_ends_the_page_before_it
        ; test_case "a commit of too many paths comes without them" `Quick
            test_a_commit_of_too_many_paths_comes_without_them
        ; test_case "a read waits while git fails" `Quick test_a_read_waits_while_git_fails
        ; test_case "a since read compares commit times" `Quick test_a_since_read_compares_commit_times
        ; test_case "a file under the grant is read at a commit" `Quick test_a_file_under_the_grant_is_read_at_a_commit
        ; test_case "what a package read outlives a server start" `Quick
            test_what_a_package_read_outlives_a_server_start
        ; test_case "an unregistered repository waits" `Quick test_an_unregistered_repository_waits
        ; test_case "large text and binary files reconstruct their original bytes" `Quick
            test_large_text_and_binary_files_reconstruct_the_original_bytes
        ; test_case "retention failure advertises no oversized result" `Quick
            test_retention_failure_never_advertises_an_oversized_result
        ; test_case "retained recovery does not reopen its unavailable source" `Quick
            test_retained_result_recovery_does_not_reopen_its_source
        ; test_case "a replacement worker reads the rest of a retained result" `Quick
            test_a_replacement_worker_reads_the_rest_of_a_retained_result
        ; test_case "a worker that starts empty inherits no retained result" `Quick
            test_a_worker_that_starts_empty_does_not_inherit_a_retained_result ] )
    ; ( "wiki reads"
      , [ test_case "a wiki grant has no other key" `Quick test_a_wiki_grant_has_no_other_key
        ; test_case "a granted wiki is read by each page's latest log line" `Quick
            test_a_granted_wiki_is_read_by_each_pages_latest_log_line
        ; test_case "a wiki cursor pages revisions forward" `Quick test_a_wiki_cursor_pages_revisions_forward
        ; test_case "a since read of the wiki compares log minutes" `Quick
            test_a_since_read_of_the_wiki_compares_log_minutes
        ; test_case "wiki pages hold what fits the frame" `Quick test_wiki_pages_hold_what_fits_the_frame
        ; test_case "a page that is gone or does not read gives no record" `Quick
            test_a_page_that_is_gone_or_does_not_read_gives_no_record
        ; test_case "a wiki refuses a cursor it did not give and read_file" `Quick
            test_a_wiki_refuses_a_cursor_it_did_not_give_and_read_file ] )
    ; ( "github pull request reads"
      , [ test_case "a github_pulls grant names its repository" `Quick test_a_github_pulls_grant_names_its_repository
        ; test_case "merged pulls come in commit order with every review page" `Quick
            test_merged_pulls_come_in_commit_order_with_every_review_page
        ; test_case "a commit no pull request merged moves the cursor without a record" `Quick
            test_a_commit_no_pull_request_merged_moves_the_cursor_without_a_record
        ; test_case "a since read of pull requests compares merge commit times" `Quick
            test_a_since_read_of_pull_requests_compares_merge_commit_times
        ; test_case "GitHub that cannot be read waits" `Quick test_github_that_cannot_be_read_waits
        ; test_case "read_file refuses github_pulls" `Quick test_read_file_refuses_github_pulls ] )
    ; ( "asks"
      , [ test_case "a question waits for the operator and the answer starts a cycle" `Quick
            test_a_question_waits_for_the_operator_and_the_answer_starts_a_cycle
        ; test_case "a package question follows the first publication of a replacement" `Quick
            test_package_question_survives_a_worker_replacement
        ; test_case "study belongs to the operator and targets the active worker" `Quick
            test_study_is_scoped_to_the_granted_installation
        ; test_case "an answer clears an open ask while a different host request runs" `Quick
            test_an_answer_clears_an_open_ask_during_another_request
        ; test_case "an answer given while the worker is down reaches the next worker" `Quick
            test_an_answer_given_while_the_worker_is_down_reaches_the_next_worker
        ; test_case "an oversized answer uses source-free continuations" `Quick
            test_an_oversized_operator_answer_uses_source_free_continuations
        ; test_case "only the package withdraws its question" `Quick test_only_the_package_withdraws_its_question
        ; test_case "a question is for a Keeper that called" `Quick test_a_question_is_for_a_keeper_that_called
        ; test_case "a package without world.asks is not allowed to ask" `Quick
            test_a_package_without_world_asks_is_not_allowed_to_ask ] )
    ; ( "storage"
      , [ test_case "only opted-in operator installations" `Quick test_shared_storage_admission
        ; test_case "operator Keeper turns cannot borrow installation grants" `Quick test_storage_operator_turn
        ; test_case "storage declaration access follows the manifest" `Quick test_storage_document
        ; test_case "persistent storage cannot become public" `Quick test_private_state_cannot_become_shared
        ; test_case "manifest replacement and mixed Keeper inputs stay private" `Quick test_storage_with_keeper_sources
        ; test_case "list, read, upgrade, add and revoke on the same worker" `Quick test_shared_storage_host_cycle ] )
    ; ( "web search"
      , [ test_case "the manifest declaration precedes provider execution" `Quick
            test_web_search_requires_the_package_declaration
        ; test_case "an inline result decodes at the worker delivery boundary" `Quick
            test_web_search_delivers_one_decodable_result
        ; test_case "retained results reconstruct and restore without another provider call" `Quick
            test_web_search_retains_the_original_result_without_rerunning ] ) ]
