(** Public action workflow with real manifests, runtime queues and durable
    receipts. Only the external worker is replaced by explicit barriers. *)
open Alcotest
open Masc
module Runtime = struct
  include Lane_addon_runtime
  let dispatch ?caller ?access ~config ~operation args =
    let access = Option.value ~default:(match caller with
      | None -> Lane_addon_sources.Operator_configuration
      | Some keeper -> Lane_addon_sources.Keeper keeper) access in
    Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn ?caller ~access ~config ~operation args
    |> Result.map_error Lane_addon_operation.error_to_string
end
module Action = Lane_addon_action
module Types = Lane_addon_types
module Store = Lane_addon_store

let unwrap = function Ok value -> value | Error message -> fail message
let member = Yojson.Safe.Util.member
let text key json = member key json |> Yojson.Safe.Util.to_string
let number key json = member key json |> Yojson.Safe.Util.to_int
let values key json = member key json |> Yojson.Safe.Util.to_list
let obj fields = `Assoc fields
let str value = `String value
let strings values = `List (List.map str values)
let test_canonical_request_identity () =
  let original = obj ["z", `List [`Float 1.; `Float (-0.); `Intlit "123456789012345678901234567890"];
    "a", obj ["y", `Int 2; "b", `Int 1]] in
  let retained = "{\"a\":{\"b\":1,\"y\":2},\"z\":[1,0,123456789012345678901234567890]}" in
  let canonical = Action.canonical original |> unwrap in
  check string "existing canonical bytes and array order" retained (Yojson.Safe.to_string canonical);
  let reread = Yojson.Safe.from_string retained |> Action.canonical |> unwrap in
  check string "retained request digest" (Agent_core_sha256.hex retained) (Action.input_digest reread);
  check string "unordered input has the same identity" (Action.input_digest reread) (Action.input_digest canonical);
  let refuse expected input = match Action.canonical input with
    | Error detail -> check string "original refusal" expected detail
    | Ok _ -> fail "invalid request was canonicalized" in
  refuse "duplicate object member" (obj ["a", `Float nan; "b", `Null; "a", `Null]);
  refuse "non-finite JSON number" (obj ["z", `Float nan; "a", `Intlit "1.0"]);
  refuse "invalid JSON integer" (obj ["a", `Intlit "1.0"; "z", `Float nan]);
  refuse "duplicate object member" (obj ["a", obj ["x", `Null; "x", `Null]; "z", `Float nan]);
  refuse "non-finite JSON number" (obj ["z", `Float nan; "a", obj ["x", `Null; "x", `Null]])
let object_schema properties = obj ["type",str "object"; "properties",obj properties;
  "required",strings (List.map fst properties); "additionalProperties",`Bool false]
let string_schema = obj ["type",str "string"]
let action_tool_schema action = object_schema [
  "context",object_schema ["instance_id",string_schema;"incarnation",string_schema];
  "request_id",string_schema;
  "action",object_schema action]
let schema = action_tool_schema ["steps",obj ["type",str "integer";"minimum",`Int 1;"maximum",`Int 2]]
let output : Types.output = {rows=[{id="state";lane_id="state";kind=Types.Event;
  title="Observed state";observed_at=1.;subject_id="owned-fixture";clock=None;
  actor=None;fields=[];evidence=[];related_ids=[]}];coverage=[]}
type outcome = Confirm | Refuse | Unknown | Lost_reply | Reply of Yojson.Safe.t
(* A long request id would inflate the committed observation past a small
   declared bound, so the fixture echoes only its digest. *)
let echoed request_id = if String.length request_id > 256 then Agent_core_sha256.hex request_id else request_id
type fixture = {config:Workspace.config; root:string; calls:int ref; observes:int ref;
  outcome:outcome ref; barrier:unit Eio.Promise.t option ref;
  exited:string Eio.Promise.t option ref; action_schema:Yojson.Safe.t ref}
let backend fixture : Runtime.For_testing.backend = {
  start=(fun ~sw:_ ~state_owner:_ ~instance_id ~installation_id:_ ~(package:Types.package) ~binding:_ ~on_authority ~is_live_instance:_ ~on_created ->
    let connection : Runtime.For_testing.connection = {browser=None;
        await_exit = (fun () -> match !(fixture.exited) with
          | Some exited -> Eio.Promise.await exited
          | None -> Eio.Fiber.await_cancel ());
        resolved_image = (match Lane_addon_engine.image_of_inspect Lane_addon_types.Docker ("sha256:" ^ String.make 64 'a') with
          | Ok image -> Some image | Error detail -> Alcotest.fail detail);
            host = None; resource=Masc.Lane_addon_lifecycle.Container_resource (Agent_core_sha256.hex instance_id);
      exported_tools = (fun () -> []);
      call_exported_tool = (fun ~on_result:_ ~on_dispatch:_ ~authorize:_ ~principal:_ ~model:_ ~name:_ ~arguments:_ -> Error (Lane_addon_call_context.Transport_error "no exported tools"));
      explain=(fun ~principal:_ ~name:_ ~arguments:_ -> Ok None);
      operator_schema=(fun () -> None);
      observation_effect=(fun _ -> Lane_addon_call_context.May_change);
      call_operator=(fun ~admit:_ ~arguments:_ -> Error Lane_addon_worker_protocol.Operator_unavailable);
      action_schema=(fun () -> Option.map (fun _ -> !(fixture.action_schema)) package.action_tool);
      observe=(fun ~binding:_ ~sources:_ -> incr fixture.observes; Ok output);
      act=(fun ~arguments ->
        incr fixture.calls;
        Option.iter Eio.Promise.await !(fixture.barrier);
        match !(fixture.outcome) with
        | Lost_reply -> Error "transport closed after dispatch"
        | Reply document -> Action.decode_result ~store:(Store.of_config fixture.config) document
        | Confirm | Refuse | Unknown as outcome ->
            let status = match outcome with Confirm -> Action.Package_confirmed
              | Refuse -> Action.Package_failed_before_effect
              | Unknown -> Action.Package_outcome_unknown | Lost_reply | Reply _ -> assert false in
            let output = {output with rows=List.map (fun (row:Types.row) ->
              {row with fields=["action_request",str (echoed (text "request_id" arguments))]}) output.rows} in
            Ok {Action.status;result=obj ["calls",`Int !(fixture.calls)];output=Some output});
      stop=(fun () -> Ok (Masc.Lane_addon_lifecycle.Released {engine=Masc.Lane_addon_lifecycle.Docker_engine "fixture-engine";container_id=Some (Agent_core_sha256.hex instance_id)}))} in
    ignore (on_authority (Masc.Lane_addon_lifecycle.Container_authority {runtime=Masc.Lane_addon_types.Docker;engine=Masc.Lane_addon_lifecycle.Docker_engine "fixture-engine"}));
    on_created connection; Ok connection);
  package_ready=(fun ~package:_ -> Ok ());
  acquire=(fun ~access:_ ~store:_ ~package:_ ~resolve_machine_output:_ ~resolve_lane_output:_ ~read_browser_document:_ ~binding:_ -> Ok (`List []));
  recover_stop=(fun ~state_owner:_ ~instance_id:_ ~authority ~resource ->
      match authority,resource with
      | Masc.Lane_addon_lifecycle.Container_authority {engine;_},None ->
          Ok (Masc.Lane_addon_lifecycle.Released {engine;container_id=None})
      | Masc.Lane_addon_lifecycle.Container_authority {engine;_},Some (Masc.Lane_addon_lifecycle.Container_resource id) ->
          Ok (Masc.Lane_addon_lifecycle.Released {engine;container_id=Some id})
      | Masc.Lane_addon_lifecycle.Container_authority _,Some (Masc.Lane_addon_lifecycle.Native_resource _)
      | Masc.Lane_addon_lifecycle.Native_admission _,(None | Some _) ->
          Error (Masc.Lane_addon_lifecycle.Cleanup_unconfirmed "container fixture cannot release native resources"));
  condition_met = (fun ~runtime:_ _ -> true);
  sweep = (fun ~runtime:_ ~is_live_instance:_ -> Ok [])}
let dispatch fixture operation fields =
  Runtime.dispatch ~caller:"authenticated-tester" ~config:fixture.config ~operation (obj fields)
let inspect fixture id = dispatch fixture Lane_addon_operation.Inspect ["instance_id",str id] |> unwrap
  |> values "instances" |> List.hd
let await clock predicate =
  let rec loop () = if predicate () then () else (Eio.Time.sleep clock 0.001;loop ()) in loop ()
let attach ?(reply_bytes=65536) ?(action_tool="lane_act") clock fixture ~acting =
  let name = if acting then "actor" else "observer" in
  let path = Filename.concat fixture.root (name ^ ".toml") in
  let manifest = Printf.sprintf {|id = %S
revision = "fixture-1"
title = "Owned fixture"
image = "fixture/worker"
command = ["worker"]
contributions = %s
%s
[resources]
cpus = 0.5
memory_bytes = 67108864
pids = 16
max_reply_bytes = %d
|} name (if acting then "[\"observe\",\"act\"]" else "[\"observe\"]")
    (if acting then Printf.sprintf "[world.actions]\ntool = %S" action_tool else "") reply_bytes in
  Out_channel.with_open_bin path (fun channel -> output_string channel manifest);
  let instance = dispatch fixture Lane_addon_operation.Attach ["manifest_path",str path;
    "run_id",str "action-world";"binding",obj ["sources",`List []]] |> unwrap in
  let id = text "instance_id" instance in
  await clock (fun () -> number "observation_seq" (inspect fixture id) > 0);
  id
let request ?incarnation id request_id steps = ["instance_id",str id;
  "expected_incarnation",str (Option.value ~default:id incarnation);
  "request_id",str request_id;"action",obj ["steps",steps]]
let act fixture id request_id steps = dispatch fixture Lane_addon_operation.Act (request id request_id steps)
let status fixture id request_id = dispatch fixture Lane_addon_operation.Action_status
  ["instance_id",str id;"request_id",str request_id] |> unwrap
let await_state clock fixture id request_id expected =
  await clock (fun () -> text "state" (status fixture id request_id) = expected);
  status fixture id request_id
let detach clock fixture id =
  ignore (dispatch fixture Lane_addon_operation.Detach ["instance_id",str id] |> unwrap);
  await clock (fun () -> inspect fixture id |> member "phase" |> text "kind" = "detached")
let with_fixture f =
  let root = Filename.temp_dir "lane-action-workflow-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    Eio_main.run (fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      let clock = Eio.Stdenv.clock env in
      Eio.Time.with_timeout_exn clock 15. (fun () ->
        Eio.Switch.run (fun sw ->
          Eio_context.with_test_env ~sw ~net:(Eio.Stdenv.net env) ~clock
            ~mono_clock:(Eio.Stdenv.mono_clock env) (fun () ->
              Runtime.For_testing.reset ();
              let fixture = {config=Workspace.default_config root;root;calls=ref 0;observes=ref 0;
                outcome=ref Confirm;barrier=ref None;exited=ref None;action_schema=ref schema} in
              Runtime.For_testing.with_backend (backend fixture) (fun () -> f clock fixture))))))
let rejects label = function Error _ -> () | Ok value -> failf "%s accepted: %s" label (Yojson.Safe.to_string value)
(* The receipt the instance holds for the request. *)
let held fixture id request_id =
  match Lane_addon_action_dispatch.retained_action ~config:fixture.config ~instance_id:id ~request_id |> unwrap with
  | Lane_addon_action_dispatch.Action_held receipt -> receipt
  | Lane_addon_action_dispatch.No_action_held | Lane_addon_action_dispatch.No_instance_record -> fail "the instance holds no receipt for the request"

(* A binding that cannot be read is not a binding that is there. The reading
   fails; it does not say the instance never took the request. *)
let test_an_unreadable_binding_fails_the_reading () = with_fixture (fun clock fixture ->
  let id = attach clock fixture ~acting:true in
  let ghost = "never-attached" in
  let read () = Lane_addon_action_dispatch.retained_action ~config:fixture.config ~instance_id:ghost ~request_id:"never-sent" in
  check bool "an instance with no binding has no record" true (read () = Ok Lane_addon_action_dispatch.No_instance_record);
  let path = Filename.concat (Store.root (Store.of_config fixture.config)) (Store.binding_path ghost) in
  Out_channel.with_open_bin path (fun channel -> output_string channel "{damaged");
  let damaged = read () in
  Sys.remove path;
  check bool "a binding that cannot be read fails the reading" true (Result.is_error damaged);
  detach clock fixture id)

let test_action_absence_is_scoped_to_a_readable_instance () = with_fixture (fun clock fixture ->
  let id = attach clock fixture ~acting:true and request_id = "retry-under-the-original-id" in
  let query = ["instance_id",id; "request_id",request_id] in
  let read fields =
    Server_routes_http_routes_lane_addons.action_status_response ~config:fixture.config
      ~access:Lane_addon_sources.Operator_configuration ~keeper_caller:Keeper_access.Operator_keeper_turn fields in
  let store = Store.of_config fixture.config in
  let file = Filename.concat (Store.root store) (Store.binding_path id) in
  let original = In_channel.with_open_bin file In_channel.input_all in
  let restore () = Out_channel.with_open_bin file (fun channel -> output_string channel original) in
  check bool "duplicate address is not a missing action" true (Result.is_error (read (("request_id", "other") :: query)));
  check bool "a missing instance is not a missing action" true
    (Result.is_error (read ["instance_id","absent"; "request_id",request_id]));
  Fun.protect ~finally:restore (fun () ->
    Sys.remove file;
    check bool "a live worker without its binding cannot confirm absence" true (Result.is_error (read query));
    Out_channel.with_open_bin file (fun channel -> output_string channel "{unreadable");
    check bool "a broken binding cannot confirm absence" true (Result.is_error (read query)));
  (match read (List.rev query) with
   | Ok (`Not_found, body) ->
       check string "missing receipt" "lane_action_not_recorded" (text "code" body);
       check string "instance" id (text "instance_id" body);
       check string "incarnation" id (text "incarnation" body);
       check string "request" request_id (text "request_id" body)
   | Ok _ | Error _ -> fail "a readable binding without this receipt should yield an addressed refusal");
  check int "status never executes an action" 0 !(fixture.calls);
  ignore (act fixture id request_id (`Int 1) |> unwrap);
  let expected = await_state clock fixture id request_id "confirmed" in
  (match read query with
   | Ok (`OK, found) -> check bool "same receipt as the tool" true (Yojson.Safe.equal expected found)
   | Ok _ | Error _ -> fail "the recorded action was not returned");
  check int "status did not dispatch again" 1 !(fixture.calls);
  detach clock fixture id;
  Runtime.For_testing.reset ();
  let retained = In_channel.with_open_bin file In_channel.input_all |> Yojson.Safe.from_string |> Yojson.Safe.Util.to_assoc in
  let private_record = obj (("visibility", Lane_addon_visibility.(visibility_to_json Operator_only))
      :: List.remove_assoc "visibility" retained) in
  unwrap (Store.save_binding store ~instance_id:id private_record);
  let another = ["instance_id",id; "request_id","not-taken"] in
  check bool "operator can still check retained history" true (Result.is_ok (read another));
  List.iter (fun fields ->
    check bool "a private owner hides both the action and its absence" true
      (Result.is_error (Server_routes_http_routes_lane_addons.action_status_response ~config:fixture.config
        ~access:Lane_addon_sources.Unauthenticated ~keeper_caller:Keeper_access.Unresolved_turn fields)))
    [query; another])

let test_private_read_does_not_publish_an_observation () = with_fixture (fun clock fixture ->
  let marker = "io.github.jeong-sik/masc.observation-effect" in
  let reply = ref (obj []) in
  let on_admit = ref (fun () -> ()) in
  let operator (c : Runtime.For_testing.connection) = {c with
    operator_schema = (fun () -> Some (obj ["type",str "object"]));
    call_operator = (fun ~admit ~arguments:_ -> Result.map (fun () -> !on_admit (); !reply) (admit ()))}
  in
  let base = backend fixture in
  let start ~sw ~state_owner ~instance_id ~installation_id ~package ~binding ~on_authority
      ~is_live_instance ~on_created =
    base.start ~sw ~state_owner ~instance_id ~installation_id ~package ~binding ~on_authority
      ~is_live_instance ~on_created:(fun c -> on_created (operator c))
    |> Result.map operator in
  Runtime.For_testing.with_backend {base with start} (fun () ->
    let id = attach clock fixture ~acting:false in
    let call fields =
      reply := obj fields;
      (* A client cannot suppress a wake by putting the marker in its request. *)
      match Lane_addon_tool_call.call_operator ~config:fixture.config
          ~access:Lane_addon_sources.Operator_configuration ~instance_id:id
          ~expected_incarnation:id ~arguments:(obj [marker,str "reads_only"]) with
      | Ok value ->
          let expected = match List.filter (fun (key,_) -> key = marker) fields with
            | [] | [_] -> !reply
            | _ :: _ :: _ -> obj (List.filter (fun (key,_) -> key <> marker) fields) in
          check bool "no ambiguous markers reach a client" true (Yojson.Safe.equal value expected)
      | Error _ -> fail "private call failed" in
    let sequence () = number "observation_seq" (inspect fixture id) in
    let before = sequence () in
    call [marker,str "reads_only"];
    let after = inspect fixture id in
    check bool "no refresh queued" false (Yojson.Safe.Util.to_bool (member "observation_pending" after));
    check int "private read kept the snapshot" before (number "observation_seq" after);
    let started, entered = Eio.Promise.create () and hold, release = Eio.Promise.create () in
    on_admit := (fun () -> Eio.Promise.resolve entered (); Eio.Promise.await hold);
    Eio.Fiber.both (fun () -> call [marker,str "reads_only"]) (fun () ->
      Eio.Promise.await started;
      ignore (dispatch fixture Lane_addon_operation.Observe ["instance_id",str id] |> unwrap);
      Eio.Promise.resolve release ());
    on_admit := (fun () -> ());
    await clock (fun () -> sequence () > before);
    check int "an overlapping Observe survives the read" (before + 1) (sequence ());
    List.iter (fun fields ->
      let previous = sequence () in
      call fields;
      await clock (fun () -> sequence () > previous))
      [[]; [marker,str "may_change"]; [marker,str "unknown"];
       [marker,str "may_change";"result",str "kept";marker,str "reads_only"]];
    detach clock fixture id))

(* Closing a screen ends its request, and over HTTP/2 that cancels the fiber
   that waits for the worker's answer. The worker has the call by then and
   answers it. For everybody else it is as if the person had stayed: the worker
   keeps serving, what the call changed is observed, and the next person is
   answered. Only an outcome nobody knows ends the installation, whoever still
   waits for it. *)
let test_a_call_outlives_the_person_who_left () = with_fixture (fun clock fixture ->
  let stops = ref 0 in
  let answer = ref (fun () -> Ok (obj [])) in
  let operator (c : Runtime.For_testing.connection) = {c with
    operator_schema = (fun () -> Some (obj ["type",str "object"]));
    call_operator = (fun ~admit ~arguments:_ -> Result.bind (admit ()) (fun () -> !answer ()));
    stop = (fun () -> incr stops; c.stop ())} in
  let base = backend fixture in
  let start ~sw ~state_owner ~instance_id ~installation_id ~package ~binding ~on_authority
      ~is_live_instance ~on_created =
    base.start ~sw ~state_owner ~instance_id ~installation_id ~package ~binding ~on_authority
      ~is_live_instance ~on_created:(fun c -> on_created (operator c))
    |> Result.map operator in
  Runtime.For_testing.with_backend {base with start} (fun () ->
    let id = attach clock fixture ~acting:false in
    let call () = Lane_addon_tool_call.call_operator ~config:fixture.config
      ~access:Lane_addon_sources.Operator_configuration ~instance_id:id
      ~expected_incarnation:id ~arguments:(obj []) in
    let leave_before outcome =
      let received, receive = Eio.Promise.create () and answered, reply = Eio.Promise.create () in
      answer := (fun () -> Eio.Promise.resolve receive (); Eio.Promise.await answered);
      let request, open_request = Eio.Promise.create () in
      Eio.Switch.run (fun sw ->
        let person = Eio.Fiber.fork_promise ~sw (fun () ->
          Eio.Cancel.sub (fun context -> Eio.Promise.resolve open_request context; call ())) in
        Eio.Promise.await received;
        Eio.Cancel.cancel (Eio.Promise.await request) Exit;
        Eio.Promise.resolve reply outcome;
        match Eio.Promise.await person with
        | Error (Eio.Cancel.Cancelled _) -> ()
        | Error exn -> raise exn
        | Ok _ -> fail "a person who left was given an answer") in
    let observed () = number "observation_seq" (inspect fixture id) in
    let before = observed () in
    leave_before (Ok (obj ["saved",`Bool true]));
    check int "the worker is not stopped" 0 !stops;
    await clock (fun () -> observed () > before);
    let saved = obj ["saved",`Bool false] in
    answer := (fun () -> Ok saved);
    check bool "the next person is answered" true (call () = Ok saved);
    leave_before (Error Lane_addon_instance.Operator_outcome_unknown);
    await clock (fun () -> text "kind" (member "phase" (inspect fixture id)) = "detached")))

let test_one_request_one_effect () = with_fixture (fun clock fixture ->
  let id = attach clock fixture ~acting:true in
  let barrier, release = Eio.Promise.create () in fixture.barrier := Some barrier;
  let accepted = act fixture id "same-request" (`Int 1) |> unwrap in
  check string "acceptance does not wait for effect" "queued" (text "state" accepted);
  await clock (fun () -> !(fixture.calls) = 1);
  let repeated = act fixture id "same-request" (`Float 1.) |> unwrap in
  check string "equivalent numeric encoding keeps original digest"
    (text "input_sha256" accepted) (text "input_sha256" repeated);
  rejects "different input for same request" (act fixture id "same-request" (`Int 2));
  Eio.Promise.resolve release ();
  let confirmed = await_state clock fixture id "same-request" "confirmed" in
  check string "authenticated requester retained" "authenticated-tester" (text "requester" confirmed);
  check string "executor is actual worker container" (Agent_core_sha256.hex id) (member "executor" confirmed |> text "id");
  ignore (act fixture id "same-request" (`Int 1) |> unwrap);
  check int "one worker invocation after duplicate requests" 1 !(fixture.calls);
  let rows = dispatch fixture Lane_addon_operation.Slice ["run_id",str "action-world"] |> unwrap |> values "rows" in
  check bool "this action's output is available through existing Slice" true
    (List.exists (fun row -> member "fields" row |> member "action_request" = str "same-request") rows);
  detach clock fixture id;
  check string "detachment keeps completed receipt" "confirmed" (text "state" (status fixture id "same-request")))

let test_validation_precedes_effect () = with_fixture (fun clock fixture ->
  let id = attach clock fixture ~acting:true in
  let observer = attach clock fixture ~acting:false in
  rejects "old incarnation" (dispatch fixture Lane_addon_operation.Act (request ~incarnation:"old-worker" id "old" (`Int 1)));
  rejects "out of advertised range" (act fixture id "out-of-range" (`Int 3));
  rejects "read-only package" (act fixture observer "observe-only" (`Int 1));
  rejects "missing authenticated requester" (Runtime.dispatch ~config:fixture.config ~operation:Lane_addon_operation.Act
    (obj (request id "anonymous" (`Int 1))));
  check int "rejected requests never invoke worker" 0 !(fixture.calls);
  ignore (act fixture id "valid" (`Int 1) |> unwrap);
  ignore (await_state clock fixture id "valid" "confirmed");
  detach clock fixture id; detach clock fixture observer)

(* A package's action schema owns every member it declares. Host tools strip
   underscore-prefixed transport markers and refuse masc_transition's retired
   aliases; an action that shares a key or a tool name with them is not a
   host tool call. *)
let act_with fixture id request_id action = dispatch fixture Lane_addon_operation.Act ["instance_id",str id;
  "expected_incarnation",str id;"request_id",str request_id;"action",obj action]
let test_declared_underscore_member_reaches_the_worker () = with_fixture (fun clock fixture ->
  fixture.action_schema := action_tool_schema ["_ask",string_schema];
  let id = attach clock fixture ~acting:true in
  rejects "undeclared underscore member" (act_with fixture id "undeclared" ["_ask",str "a";"_other",str "b"]);
  ignore (act_with fixture id "declared" ["_ask",str "a"] |> unwrap);
  ignore (await_state clock fixture id "declared" "confirmed");
  check int "only the declared action reached the worker" 1 !(fixture.calls);
  detach clock fixture id)
let test_action_named_masc_transition_keeps_its_members () = with_fixture (fun clock fixture ->
  fixture.action_schema := action_tool_schema ["to",string_schema;"note",string_schema];
  let id = attach ~action_tool:"masc_transition" clock fixture ~acting:true in
  ignore (act_with fixture id "noted" ["to",str "done";"note",str "n"] |> unwrap);
  ignore (await_state clock fixture id "noted" "confirmed");
  check int "the declared to and note reached the worker" 1 !(fixture.calls);
  detach clock fixture id)

(* The HTTP entry already bounds a request body (Http_server_eio.max_body_bytes),
   so a package's reply bound must not also decide whether a valid action is
   accepted. *)
let test_action_input_is_not_bounded_by_the_reply_bound () = with_fixture (fun clock fixture ->
  let id = attach ~reply_bytes:4096 clock fixture ~acting:true in
  let long_request_id = String.make 8192 'r' in
  ignore (act fixture id long_request_id (`Int 1) |> unwrap);
  ignore (await_state clock fixture id long_request_id "confirmed");
  check int "the accepted input reached the worker" 1 !(fixture.calls);
  detach clock fixture id)

let test_held_action_preserves_other_activity () = with_fixture (fun clock fixture ->
  let id = attach clock fixture ~acting:true in
  let observer = attach clock fixture ~acting:false in
  let barrier, _release = Eio.Promise.create () in fixture.barrier := Some barrier;
  ignore (act fixture id "held" (`Int 1) |> unwrap);
  await clock (fun () -> !(fixture.calls) = 1);
  ignore (act fixture id "queued-behind" (`Int 1) |> unwrap);
  let before = number "observation_seq" (inspect fixture observer) in
  ignore (dispatch fixture Lane_addon_operation.Observe ["instance_id",str observer] |> unwrap);
  await clock (fun () -> number "observation_seq" (inspect fixture observer) > before);
  ignore (dispatch fixture Lane_addon_operation.Slice ["run_id",str "action-world"] |> unwrap);
  detach clock fixture id;
  ignore (await_state clock fixture id "held" "outcome_unknown");
  ignore (await_state clock fixture id "queued-behind" "failed_before_effect");
  check int "undispatched queued request has no effect" 1 !(fixture.calls);
  detach clock fixture observer)

let test_receipt_without_observation () = with_fixture (fun clock fixture ->
  let id = attach clock fixture ~acting:true in
  let store = Store.of_config fixture.config in
  let seq () = number "observation_seq" (inspect fixture id) in
  let rows () =
    let observation = Store.read_observation ~instance_id:id ~seq:(seq ()) ~max_bytes:65536 store |> unwrap in
    observation.rows in
  let before = seq () and original = rows () in
  check bool "attached with evidence" true (original <> []);
  let commits = ref 0 in
  let payload = obj ["reason", str "read failed"] in
  let answer status output = obj ["status", str status; "result", payload; "output", output] in
  let send request_id state observation =
    fixture.outcome := Reply (answer state observation);
    ignore (act fixture id request_id (`Int 1) |> unwrap);
    let receipt = await_state clock fixture id request_id state in
    check bool "retain the worker result" true (Yojson.Safe.equal payload (member "result" receipt));
    ignore (act fixture id request_id (`Int 1) |> unwrap) in
  Runtime.For_testing.with_change_observer (fun ~base_path:_ -> incr commits) (fun () ->
    List.iter (fun state ->
      send state state `Null;
      check int "no new observation" before (seq ());
      check int "no commit notification" 0 !commits;
      check bool "retained rows are unchanged" true (rows () = original))
      ["outcome_unknown"; "failed_before_effect"];
    send "empty" "outcome_unknown" (obj ["rows", `List []; "coverage", `List []]);
    check int "an observed empty table is a commit" (before + 1) (seq ());
    check int "the empty observation notifies once" 1 !commits;
    check bool "empty table is visible" true (rows () = []);
    check int "repeated requests did not dispatch" 3 !(fixture.calls));
  List.iter (fun doc ->
    check bool "a confirmation needs output and failures must name the field" true
      (Result.is_error (Action.decode_result ~store doc)))
    [answer "confirmed" `Null; obj ["status", str "outcome_unknown"; "result", payload]];
  detach clock fixture id)

let test_outcomes_are_not_inferred () = with_fixture (fun clock fixture ->
  let id = attach clock fixture ~acting:true in
  List.iter (fun (request_id,outcome,expected) ->
    fixture.outcome := outcome;
    ignore (act fixture id request_id (`Int 1) |> unwrap);
    let retained = await_state clock fixture id request_id expected in
    (match outcome with
     | Lost_reply -> check bool "unknown outcome permits no received result" true
         (member "result" retained = `Null)
     | Confirm | Refuse | Unknown | Reply _ -> ());
    ignore (act fixture id request_id (`Int 1) |> unwrap))
    ["refused",Refuse,"failed_before_effect";
     "unknown",Unknown,"outcome_unknown";"lost-reply",Lost_reply,"outcome_unknown"];
  check int "ambiguous replies are never automatically retried" 3 !(fixture.calls);
  detach clock fixture id)

(* An action's package result carries its own output. Before this test the
   worker loop re-woke itself with an observation request after every action,
   so a confirmed DOS increment committed the same capture twice and a layer
   comparing consecutive values reported "0 · unchanged" right after the +1. *)
let test_action_commits_its_output_once () = with_fixture (fun clock fixture ->
  let id = attach clock fixture ~acting:true in
  check int "attach observed once" 1 (number "observation_seq" (inspect fixture id));
  let observed = !(fixture.observes) in
  ignore (act fixture id "once" (`Int 1) |> unwrap);
  ignore (await_state clock fixture id "once" "confirmed");
  await clock (fun () -> number "observation_seq" (inspect fixture id) = 2);
  (* A forced follow-up observation would run on the same worker loop
     right after the receipt; give it the chance and then require its absence. *)
  Eio.Time.sleep clock 0.05;
  let after = inspect fixture id in
  check int "the action output is the only new commit" 2 (number "observation_seq" after);
  check int "no observation ran for the action" observed !(fixture.observes);
  check bool "nothing is pending after the action" false
    (member "observation_pending" after |> Yojson.Safe.Util.to_bool);
  detach clock fixture id)

(* An observation requested while actions are queued is carried past every
   queued action and served once after the last one; it is neither dropped
   nor repeated per action. *)
let test_observation_requested_beside_queued_actions_runs_once_after_them () = with_fixture (fun clock fixture ->
  let id = attach clock fixture ~acting:true in
  let barrier, release = Eio.Promise.create () in fixture.barrier := Some barrier;
  ignore (act fixture id "held" (`Int 1) |> unwrap);
  await clock (fun () -> !(fixture.calls) = 1);
  ignore (act fixture id "queued-behind" (`Int 1) |> unwrap);
  let observed = !(fixture.observes) in
  ignore (dispatch fixture Lane_addon_operation.Observe ["instance_id",str id] |> unwrap);
  check int "the held action still owns the loop" 1 (number "observation_seq" (inspect fixture id));
  Eio.Promise.resolve release ();
  ignore (await_state clock fixture id "held" "confirmed");
  ignore (await_state clock fixture id "queued-behind" "confirmed");
  await clock (fun () -> number "observation_seq" (inspect fixture id) = 4);
  Eio.Time.sleep clock 0.05;
  check int "two action outputs then one observation" 4 (number "observation_seq" (inspect fixture id));
  check int "exactly one observation served the request" (observed + 1) !(fixture.observes);
  check int "each action ran once" 2 !(fixture.calls);
  detach clock fixture id)

(* A caller that queued a request learns it ended without asking again. The
   observer hears each request once, when its terminal receipt can already be
   read, whether the worker finished it or the worker's lifetime ended first. *)
let test_a_settled_request_is_announced_once_its_receipt_is_terminal () = with_fixture (fun clock fixture ->
  let announced = ref [] in
  let observer ~base_path ~instance_id ~request_id ~requester =
    let state = match Lane_addon_action_dispatch.retained_action ~config:fixture.config ~instance_id ~request_id with
      | Ok (Lane_addon_action_dispatch.Action_held receipt) -> text "state" (Action.to_json receipt)
      | Ok (Lane_addon_action_dispatch.No_action_held | Lane_addon_action_dispatch.No_instance_record) -> "absent"
      | Error detail -> "unreadable: " ^ detail in
    announced := (base_path, String.concat " " [request_id; requester; state]) :: !announced in
  Runtime.For_testing.with_action_settled_observer observer (fun () ->
    let id = attach clock fixture ~acting:true in
    let cursor = (Log.Ring.bounds ()).total - 1 in
    let actions () =
      Log.Ring.recent ~since_seq:cursor ~limit:Log.Ring.capacity ~module_filter:"LaneAddon" ~order:`Oldest_first ()
      |> List.filter (fun (entry : Log.Ring.entry) ->
          member "installation_id" entry.details = str id && member "event" entry.details = str "action")
    in
    check bool "an instance holds no receipt for a request it was never sent" true
      (Lane_addon_action_dispatch.retained_action ~config:fixture.config ~instance_id:id ~request_id:"never-sent"
       = Ok Lane_addon_action_dispatch.No_action_held);
    ignore (act fixture id "finished" (`Int 1) |> unwrap);
    await clock (fun () -> !announced <> []);
    let barrier, _release = Eio.Promise.create () in fixture.barrier := Some barrier;
    ignore (act fixture id "held" (`Int 1) |> unwrap);
    await clock (fun () -> !(fixture.calls) = 2);
    ignore (act fixture id "queued-behind" (`Int 1) |> unwrap);
    check int "a request that is running or queued is not announced" 1 (List.length !announced);
    check int "pending requests do not log a result" 1 (List.length (actions ()));
    detach clock fixture id;
    (* The worker settles what it still held after the instance already reads
       as detached, storing one receipt at a time, so the last announcement
       can follow [detach]. Wait for it, then give a repeat the chance to
       arrive and require its absence. *)
    await clock (fun () -> List.length !announced >= 3);
    Eio.Time.sleep clock 0.05;
    check (list string) "each request once, with the state its receipt already shows"
      ["finished authenticated-tester confirmed";
       "held authenticated-tester outcome_unknown";
       "queued-behind authenticated-tester failed_before_effect"]
      (List.rev_map snd !announced);
    let logged = actions () in
    check (list string) "the installation sees one outcome for each committed action"
      ["confirmed"; "outcome_unknown"; "failed_before_effect"]
      (List.map (fun (entry : Log.Ring.entry) -> text "outcome" entry.details) logged);
    List.iter (fun entry ->
      let line = Yojson.Safe.to_string (Log.Ring.entry_to_json entry) in
      List.iter (fun private_value ->
          check bool "the host does not copy the request or result into its log" false
            (String_util.contains_substring line private_value))
        ["authenticated-tester"; "finished"; "queued-behind"; "steps"; "calls"]) logged;
    check bool "under the workspace the instance belongs to" true
      (List.for_all (fun (base_path, _) -> String.equal base_path fixture.config.Workspace.base_path) !announced)))

let test_orphan_receipts_are_not_replayed () = with_fixture (fun clock fixture ->
  let id = attach clock fixture ~acting:true in
  detach clock fixture id;
  let store = Store.create ~root:(Filename.concat (Workspace.masc_dir fixture.config) "lane-addons") in
  List.iter (fun (request_id,state,expected) ->
    let action = obj ["steps",`Int 1] in
    let arguments = Action.arguments ~instance_id:id ~request_id ~action |> Action.canonical |> unwrap in
    let receipt : Action.receipt = {instance_id=id;incarnation=id;request_id;requester="previous-requester";
      executor=Some (Masc.Lane_addon_lifecycle.Container_resource (Agent_core_sha256.hex id));input_sha256=Action.input_digest arguments;
      action;state;result=None;detail=None} in
    Store.save_action store ~instance_id:id ~request_id (Action.to_json receipt) |> unwrap;
    let recovered = status fixture id request_id in
    check string "retained state recovers without another worker" expected (text "state" recovered);
    check bool "pre-effect failure and abandoned dispatch may have no result" true
      (member "result" recovered = `Null);
    check string "recovery itself is persisted" expected
      (Store.load_action store ~instance_id:id ~request_id |> unwrap |> Option.get |> text "state"))
    ["was-running",Action.Running,"outcome_unknown";
     "was-queued",Action.Queued,"failed_before_effect"];
  check int "recovery sends no input" 0 !(fixture.calls))

let test_result_survives_failed_parent_sync () = with_fixture (fun clock fixture ->
  let inject = Atomic.make true in
  let repairs = Atomic.make 0 in
  let renamed_result = Atomic.make None in
  let after_rename = Atomic.make false in
  let failed_path = Atomic.make None in
  let publication_error = Atomic.make None in
  let release_mutex = Stdlib.Mutex.create () in
  let release_condition = Condition.create () in
  let released = ref false in
  let release_writer () = Stdlib.Mutex.protect release_mutex (fun () ->
    released := true;
    Condition.broadcast release_condition) in
  let writer ~store ~instance_id ~request_id json =
    let receipt = Action.of_json json |> unwrap in
    if receipt.state = Action.Confirmed && Atomic.compare_and_set inject true false then (
      (* The queued/running receipts already created this directory. Pin the
         real durable path solely to inject the strict writer's parent fsync. *)
      let path = Filename.concat (Store.root store)
        (Filename.concat "actions" (Filename.concat (Agent_core_sha256.hex instance_id) (Agent_core_sha256.hex request_id ^ ".json"))) in
      Atomic.set failed_path (Some path);
      let result = Fs_compat.Atomic_replace_for_testing.save_file_atomic_strict_staged
        ~sync_parent:(fun parent -> raise (Unix.Unix_error (Unix.EIO, "fsync", parent)))
        path (Yojson.Safe.to_string json) in
      (match result with
       | Ok () -> Error "fault fixture unexpectedly confirmed parent sync"
       | Error failure ->
           Atomic.set after_rename (failure.stage = Fs_compat.After_rename);
           Atomic.set renamed_result (Some (Yojson.Safe.from_file path));
           let message = Fs_compat.atomic_replace_failure_to_string failure in
           Atomic.set publication_error (Some message);
           (* Hold the real failed write until a status reader is waiting on
              its serializer. This forces the original false-confirmed race. *)
           Stdlib.Mutex.lock release_mutex;
           while not !released do Condition.wait release_condition release_mutex done;
           Stdlib.Mutex.unlock release_mutex;
           Error message))
    else (
      if receipt.state = Action.Outcome_unknown then ignore (Atomic.fetch_and_add repairs 1 : int);
      Store.save_action store ~instance_id ~request_id json) in
  let settled = ref false in
  Runtime.For_testing.with_action_settled_observer
    (fun ~base_path:_ ~instance_id:_ ~request_id:_ ~requester:_ -> settled := true) @@ fun () ->
  Runtime.For_testing.with_action_writer writer (fun () ->
    (* This finalizer only signals a synchronous OS condition. It must also run
       when the test fails before its reader releases the non-cancellable writer. *)
    Fun.protect ~finally:release_writer (fun () ->
    let id = attach clock fixture ~acting:true in
    let request_id = "result-sync-failure" in
    ignore (act fixture id request_id (`Int 1) |> unwrap);
    await clock (fun () -> Atomic.get after_rename);
    let uncertain = Eio.Switch.run (fun sw ->
      let started, signal = Eio.Promise.create () in
      let reader = Eio.Fiber.fork_promise ~sw (fun () ->
        Eio.Promise.resolve signal ();
        status fixture id request_id) in
      Eio.Promise.await started;
      release_writer ();
      Eio.Promise.await_exn reader) in
    check string "first reader after failed publication never sees confirmed" "outcome_unknown"
      (text "state" uncertain);
    await clock (fun () -> !settled);
    check int "reader and worker cleanup share a single repair" 1 (Atomic.get repairs);
    check bool "fault happened after the terminal JSON became visible" true (Atomic.get after_rename);
    let visible = match Atomic.get renamed_result with Some json -> json | None -> fail "missing renamed receipt" in
    check string "package confirmation was visible before fsync failed" "confirmed" (text "state" visible);
    check int "finalization retains the package result" 1 (member "result" uncertain |> number "calls");
    let path = match Atomic.get failed_path with Some path -> path | None -> fail "missing failed receipt path" in
    let retained = Yojson.Safe.from_file path in
    check string "durable fallback reports uncertainty" "outcome_unknown" (text "state" retained);
    check string "received result bytes survive fallback publication"
      (member "result" visible |> Yojson.Safe.to_string) (member "result" retained |> Yojson.Safe.to_string);
    let error = match Atomic.get publication_error with Some message -> message | None -> fail "missing fsync error" in
    let failed_detail = text "detail" visible ^ "; action result persistence failed: " ^ error in
    check bool "package interpretation and exact fsync error both remain explicit" true
      (List.mem (text "detail" retained)
        [failed_detail; failed_detail ^ "; worker lifetime ended before a durable action result; no automatic retry"]);
    let rows = dispatch fixture Lane_addon_operation.Slice ["run_id",str "action-world"] |> unwrap |> values "rows" in
    check bool "committed package evidence survives receipt sync failure" true
      (List.exists (fun row -> member "fields" row |> member "action_request" = str request_id) rows);
    ignore (act fixture id request_id (`Int 1) |> unwrap);
    check int "uncertain durable publication never repeats the action" 1 !(fixture.calls);
    detach clock fixture id)))

let test_poll_during_action_output_publication () = with_fixture (fun clock fixture ->
  let armed = Atomic.make false and publishing = Atomic.make false in
  let mutex = Stdlib.Mutex.create () and condition = Condition.create () in
  let released = ref false in
  let release () = Stdlib.Mutex.protect mutex (fun () ->
    released := true;
    Condition.broadcast condition) in
  let writer ~store ~instance_id ~seq ~sources output =
    if Atomic.compare_and_set armed true false then
      Stdlib.Mutex.protect mutex (fun () ->
        Atomic.set publishing true;
        while not !released do Condition.wait condition mutex done);
    Store.append_observation store ~instance_id ~seq ~sources output in
  Runtime.For_testing.with_observation_writer writer (fun () ->
    let id = attach clock fixture ~acting:true in
    let request_id = "poll-during-evidence" in
    Fun.protect ~finally:release (fun () ->
      Atomic.set armed true;
      ignore (act fixture id request_id (`Int 1) |> unwrap);
      await clock (fun () -> Atomic.get publishing);
      let receipt = held fixture id request_id in
      check bool "the worker still owns the unpublished result" true (receipt.state = Action.Running);
      check string "a status read cannot commit provisional uncertainty" "running"
        (text "state" (status fixture id request_id)));
    let final = await_state clock fixture id request_id "confirmed" in
    check int "the actual answer survived a concurrent poll" 1 (number "calls" (member "result" final));
    check int "the action ran once" 1 !(fixture.calls);
    detach clock fixture id))

let test_observation_publication_keeps_sequence_and_action_uncertainty () =
  List.iter (fun (before,unreadable) -> with_fixture (fun clock fixture ->
    let armed=ref false in
    let injected=ref false in
    let hidden=ref None in
    let replaced_bytes=ref None in
    let writer ~store ~instance_id ~seq ~sources output =
      let replace_file path bytes =
        if !armed && not !injected then (
          injected:=true;
          let result=Fs_compat.Atomic_replace_for_testing.save_file_atomic_strict_staged
            ~sync_file:(fun path ->
              if before then raise (Unix.Unix_error (Unix.EIO,"fsync",path))
              else let fd=Unix.openfile path [Unix.O_RDONLY] 0 in
                Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> Unix.fsync fd))
            ~sync_parent:(fun path -> raise (Unix.Unix_error (Unix.EIO,"fsync",path))) path bytes in
          (match result with
           | Error {Fs_compat.stage=Fs_compat.After_rename;_} ->
             replaced_bytes:=Some (path,Fs_compat.load_file path);
             if unreadable then (let held=path ^ ".held" in Unix.rename path held;hidden:=Some (path,held))
           | Ok () | Error {Fs_compat.stage=Fs_compat.Before_rename;_} -> ());
          result)
        else Fs_compat.save_file_atomic_strict_staged path bytes in
      Store.For_testing.append_observation ~replace_file store ~instance_id ~seq ~sources output in
    Runtime.For_testing.with_observation_writer writer (fun () ->
      let id=attach clock fixture ~acting:true in
      let initial=number "observation_seq" (inspect fixture id) in
      armed:=true;
      ignore (act fixture id "uncertain-observation" (`Int 1) |> unwrap);
      let unknown=await_state clock fixture id "uncertain-observation" "outcome_unknown" in
      check int "the actual action ran once" 1 !(fixture.calls);
      check int "the received result is retained despite evidence uncertainty" 1
        (member "result" unknown |> number "calls");
      let expected=if before then initial else initial+1 in
      check int "published sequence converges only after actual rename" expected
        (number "observation_seq" (inspect fixture id));
      if not before then (
        let phase=member "phase" (inspect fixture id) in
        check string "published observation remains failed until recovery" "failed" (text "kind" phase);
        let live=dispatch fixture Lane_addon_operation.Inspect ["instance_id",str id] |> unwrap in
        check bool "visible output never claims complete producer durability" true
          (values "coverage" live |> List.exists (fun coverage -> member "complete" coverage=`Bool false)));
      (match !hidden with None -> () | Some (path,held) -> Unix.rename held path);
      (match !replaced_bytes with
       | None -> check bool "before-rename produced no target" true before
       | Some (path,bytes) ->
         check string "the failed published record is retained exactly" bytes (Fs_compat.load_file path);
         let store=Store.create ~root:(Filename.concat (Workspace.masc_dir fixture.config) "lane-addons") in
         check bool "visible observation cannot be accepted while directory sync fails" true
           (Result.is_error (Store.For_testing.read_observation ~sync_file:Unix.fsync
             ~sync_parent:(fun _ -> raise (Unix.Unix_error (Unix.EIO,"fsync",Filename.dirname path)))
             ~instance_id:id ~seq:expected ~max_bytes:65536 store));
         check string "failed read leaves the exact retained bytes" bytes (Fs_compat.load_file path);
         let recovered=Store.read_observation ~instance_id:id ~seq:expected ~max_bytes:65536 store |> unwrap in
         check bool "strict resync recovers the actual action evidence" true
           (List.exists (fun (row:Types.row) -> List.assoc_opt "action_request" row.fields=Some (str "uncertain-observation")) recovered.rows));
      ignore (act fixture id "uncertain-observation" (`Int 1) |> unwrap);
      check int "unknown outcome never replays the action" 1 !(fixture.calls);
      ignore (dispatch fixture Lane_addon_operation.Observe ["instance_id",str id] |> unwrap);
      await clock (fun () -> number "observation_seq" (inspect fixture id)>expected);
      check int "explicit retry commits the next available sequence" (expected+1)
        (number "observation_seq" (inspect fixture id));
      check int "observation recovery is not action replay" 1 !(fixture.calls);
      ignore (act fixture id "next-action" (`Int 1) |> unwrap);
      ignore (await_state clock fixture id "next-action" "confirmed");
      check int "a later distinct request still works" 2 !(fixture.calls);
      check string "recovery never upgrades the original unknown outcome" "outcome_unknown"
        (text "state" (status fixture id "uncertain-observation"));
      (match !replaced_bytes with None -> () | Some (path,bytes) ->
        check string "later retries never overwrite the failed published record" bytes (Fs_compat.load_file path));
      detach clock fixture id))) [true,false;false,false;false,true]

(* The binding replace is the observation's commit. A binding write that fails
   before its rename leaves the renamed observation held: unpublished, named by
   every binding write, and committed by the next one before another sequence
   is written. A binding write that fails after its rename is the commit. The
   held file is never rewritten. *)
let test_binding_publication_commits_the_held_observation () =
  List.iter (fun before -> with_fixture (fun clock fixture ->
    let armed=ref false in
    let named=ref [] in
    let writer ~store ~instance_id json =
      if not !armed then Store.save_binding_staged store ~instance_id json else (
        named:=number "observation_seq" json :: !named;
        Store.For_testing.save_binding_staged store ~instance_id json
          ~replace_file:(Fs_compat.Atomic_replace_for_testing.save_file_atomic_strict_staged
            ~sync_file:(fun path ->
              if before then raise (Unix.Unix_error (Unix.EIO,"fsync",path))
              else let fd=Unix.openfile path [Unix.O_RDONLY] 0 in
                Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> Unix.fsync fd))
            ~sync_parent:(fun path -> raise (Unix.Unix_error (Unix.EIO,"fsync",path))))) in
    Runtime.For_testing.with_binding_writer writer (fun () ->
      let id=attach clock fixture ~acting:false in
      let root=Filename.concat (Workspace.masc_dir fixture.config) "lane-addons" in
      let initial=number "observation_seq" (inspect fixture id) in
      let held=initial+1 in
      let record=List.fold_left Filename.concat root
        ["observations";Agent_core_sha256.hex id;Printf.sprintf "%020d.json" held] in
      let bound () = List.fold_left Filename.concat root ["bindings";Agent_core_sha256.hex id ^ ".json"]
        |> Fs_compat.load_file |> Yojson.Safe.from_string |> number "observation_seq" in
      let phase () = text "kind" (member "phase" (inspect fixture id)) in
      let cursor = (Log.Ring.bounds ()).total - 1 in
      armed:=true;
      ignore (dispatch fixture Lane_addon_operation.Observe ["instance_id",str id] |> unwrap);
      await clock (fun () -> phase ()="failed");
      let failures =
        Log.Ring.recent ~since_seq:cursor ~limit:Log.Ring.capacity ~module_filter:"LaneAddon" ~order:`Oldest_first ()
        |> List.filter (fun (entry : Log.Ring.entry) ->
            member "instance_id" entry.details = str id && member "event" entry.details = str "binding")
      in
      let stage = if before then "before_rename" else "after_rename" in
      check bool "the selected installation carries the failing publication stage, without the path" true
        (List.exists (fun (entry : Log.Ring.entry) ->
             member "installation_id" entry.details = str id && member "outcome" entry.details = str stage
             && not (String_util.contains_substring entry.message root)) failures);
      check bool "the renamed observation exists" true (Sys.file_exists record);
      let bytes=Fs_compat.load_file record in
      check bool "every binding write names the held observation" true
        (!named<>[] && List.for_all (Int.equal held) !named);
      if before then (
        check int "an unbound observation is not published" initial
          (number "observation_seq" (inspect fixture id));
        check int "the binding still names the last commit" initial (bound ()))
      else (
        check int "a visible binding commits the observation" held
          (number "observation_seq" (inspect fixture id));
        check int "the binding names the committed observation" held (bound ());
        let live=dispatch fixture Lane_addon_operation.Inspect ["instance_id",str id] |> unwrap in
        check bool "unconfirmed binding durability never claims complete coverage" true
          (values "coverage" live |> List.exists (fun coverage -> member "complete" coverage=`Bool false)));
      armed:=false;
      ignore (dispatch fixture Lane_addon_operation.Observe ["instance_id",str id] |> unwrap);
      await clock (fun () -> number "observation_seq" (inspect fixture id)>held);
      check int "the held observation commits before the next sequence" (held+1)
        (number "observation_seq" (inspect fixture id));
      check int "the binding names the next commit" (held+1) (bound ());
      check string "the next commit settles the lane" "attached" (phase ());
      check string "the held observation is never rewritten" bytes (Fs_compat.load_file record);
      detach clock fixture id))) [true;false]

(* A worker that ends while the commit's binding write is in flight retires
   the entry (stopping) and fails it. The commit still publishes the held
   observation, and the failure stays: a commit never settles the state of
   a stopping entry. *)
let test_worker_ending_during_the_commit_stays_failed () = with_fixture (fun clock fixture ->
  let exited, exit = Eio.Promise.create () in
  fixture.exited := Some exited;
  let gate = Mutex.create () and opened = Condition.create () in
  let armed = Atomic.make false and entered = Atomic.make false and released = ref false in
  let target = Atomic.make 0 in
  (* Runs on the offload system thread, so it blocks with a system mutex. Only
     the write that names the held observation, the commit, is held back. *)
  let writer ~store ~instance_id json =
    if number "observation_seq" json = Atomic.get target
       && Atomic.compare_and_set armed true false then (
      Atomic.set entered true;
      Mutex.lock gate;
      while not !released do Condition.wait opened gate done;
      Mutex.unlock gate);
    Store.save_binding_staged store ~instance_id json in
  Runtime.For_testing.with_binding_writer writer (fun () ->
    let id=attach clock fixture ~acting:false in
    let held=number "observation_seq" (inspect fixture id)+1 in
    let phase () = text "kind" (member "phase" (inspect fixture id)) in
    Atomic.set target held;
    Atomic.set armed true;
    ignore (dispatch fixture Lane_addon_operation.Observe ["instance_id",str id] |> unwrap);
    await clock (fun () -> Atomic.get entered);
    Eio.Promise.resolve exit "fixture worker ended";
    await clock (fun () -> phase ()="failed");
    Mutex.lock gate; released:=true; Condition.broadcast opened; Mutex.unlock gate;
    await clock (fun () -> number "observation_seq" (inspect fixture id)=held);
    check string "a worker that ended during the binding write stays failed" "failed" (phase ());
    detach clock fixture id))

(* An operator call whose outcome is unknown retires the instance and starts
   its cleanup, which the worker refuses once. A Detach that lands while that
   refusal is being written finds the cleanup still running and starts none.
   The cleanup that ends starts the one the Detach asked for, so the Detach
   returns with the instance detached instead of waiting for good. The held
   write either lands or raises; a cleanup that raises after its verdict
   answers the Detach too. *)
let test_detach_during_a_refused_cleanup_write_runs_its_own_cleanup () =
  List.iter (fun raises -> with_fixture (fun clock fixture ->
  let stops = ref 0 and refused = Atomic.make false and entered = Atomic.make false in
  let gate = Mutex.create () and opened = Condition.create () and released = ref false in
  let refusing_once (c : Runtime.For_testing.connection) = {c with
    operator_schema = (fun () -> Some (obj ["type",str "object"]));
    call_operator = (fun ~admit:_ ~arguments:_ -> Error Lane_addon_instance.Operator_outcome_unknown);
    stop = (fun () ->
      incr stops;
      if !stops = 1 then (
        Atomic.set refused true;
        Error (Masc.Lane_addon_lifecycle.Cleanup_unconfirmed "cleanup refused"))
      else c.stop ())} in
  let base = backend fixture in
  let start ~sw ~state_owner ~instance_id ~installation_id ~package ~binding ~on_authority
      ~is_live_instance ~on_created =
    base.start ~sw ~state_owner ~instance_id ~installation_id ~package ~binding ~on_authority
      ~is_live_instance ~on_created:(fun c -> on_created (refusing_once c))
    |> Result.map refusing_once in
  (* Runs on the offload system thread, so it blocks with a system mutex. Only
     the write of the refused cleanup's verdict is held back. *)
  let writer ~store ~instance_id json =
    if text "kind" (member "phase" json) = "failed"
       && Atomic.compare_and_set refused true false then (
      Atomic.set entered true;
      Mutex.lock gate;
      while not !released do Condition.wait opened gate done;
      Mutex.unlock gate;
      if raises then failwith "fixture binding write raised");
    Store.save_binding_staged store ~instance_id json in
  (* The gate opens on every way out, so a failing run ends instead of
     leaving the system thread parked. *)
  let open_gate () =
    Mutex.lock gate; released := true; Condition.broadcast opened; Mutex.unlock gate in
  Runtime.For_testing.with_backend {base with start} (fun () ->
  Runtime.For_testing.with_binding_writer writer (fun () ->
    let id = attach clock fixture ~acting:false in
    let phase () = text "kind" (member "phase" (inspect fixture id)) in
    (match Lane_addon_tool_call.call_operator ~config:fixture.config
       ~access:Lane_addon_sources.Operator_configuration ~instance_id:id
       ~expected_incarnation:id ~arguments:(obj []) with
     | Error Lane_addon_instance.Operator_outcome_unknown -> ()
     | Error (Lane_addon_instance.Operator_unavailable | Lane_addon_instance.Operator_rejected) | Ok _ ->
         fail "the operator call must end with an unknown outcome");
    await clock (fun () -> Atomic.get entered);
    let detached = ref None in
    Fun.protect ~finally:open_gate (fun () ->
      Eio.Fiber.both
        (fun () -> detached := Some (dispatch fixture Lane_addon_operation.Detach ["instance_id",str id]))
        (fun () -> await clock (fun () -> phase () = "detaching"); open_gate ()));
    (match !detached with
     | Some (Ok _) -> ()
     | Some (Error detail) -> fail ("the Detach must report its own cleanup: " ^ detail)
     | None -> fail "the Detach did not return");
    await clock (fun () -> phase () = "detached");
    check int "the refused cleanup, then the one the Detach asked for" 2 !stops)))) [false;true]

(* A binding is written only for an instance the manager holds. Once the
   manager lets an instance go, a configuration pass may delete its record
   and its receipts after it, and a binding written then would read as an
   instance that never took a request it ran. A Detach whose cleanup ends at
   once writes twice: the cleanup its verdict, then the Detach the state it
   answers with. The writer holds each of those writes back until the test
   has read whether Inspect still lists the instance as live. *)
let test_a_binding_is_written_only_while_the_instance_is_held () = with_fixture (fun clock fixture ->
  let armed = Atomic.make false and waiting = Atomic.make 0 in
  let gate = Mutex.create () and opened = Condition.create () and passed = ref 0 in
  (* Runs on the offload system thread, so it blocks with a system mutex. The
     persistence mutex admits one write at a time, so the turns are in order. *)
  let writer ~store ~instance_id json =
    if Atomic.get armed then (
      let turn = Atomic.fetch_and_add waiting 1 + 1 in
      Mutex.lock gate;
      while !passed < turn do Condition.wait opened gate done;
      Mutex.unlock gate);
    Store.save_binding_staged store ~instance_id json in
  let pass turn = Mutex.lock gate; passed := turn; Condition.broadcast opened; Mutex.unlock gate in
  Runtime.For_testing.with_binding_writer writer (fun () ->
    let id = attach clock fixture ~acting:false in
    let seen = ref [] in
    Atomic.set armed true;
    Eio.Fiber.first
      (fun () ->
        (* The gate opens on every way out of the watcher, a failed read or a
           cancellation included. A Detach whose write is parked on the system
           thread cannot be cancelled, so nothing else would end it. *)
        Fun.protect ~finally:(fun () -> pass max_int) (fun () ->
          let rec watch turn =
            await clock (fun () -> Atomic.get waiting >= turn);
            seen := text "runtime_presence" (inspect fixture id) :: !seen;
            pass turn;
            watch (turn + 1) in
          watch 1))
      (fun () -> ignore (dispatch fixture Lane_addon_operation.Detach ["instance_id",str id] |> unwrap));
    check bool "the Detach wrote the instance's record" true (!seen <> []);
    check (list string) "every write found the instance held"
      (List.map (fun _ -> "live") !seen) !seen))

let test_confirmed_receipt_requires_result () = with_fixture (fun clock fixture ->
  let id = attach clock fixture ~acting:true in
  let request_id = "retained-confirmation" in
  let _accepted = act fixture id request_id (`Int 1) |> unwrap in
  let confirmed = await_state clock fixture id request_id "confirmed" in
  let store = Store.create ~root:(Filename.concat (Workspace.masc_dir fixture.config) "lane-addons") in
  let path = Filename.concat (Store.root store)
    (Filename.concat "actions" (Filename.concat (Agent_core_sha256.hex id) (Agent_core_sha256.hex request_id ^ ".json"))) in
  let saved_receipt = Fs_compat.load_file path in
  let corrupt = match confirmed with
    | `Assoc fields -> obj (("result",`Null)::List.remove_assoc "result" fields)
    | _ -> fail "expected confirmed receipt object" in
  Store.save_action store ~instance_id:id ~request_id corrupt |> unwrap;
  let corrupt_bytes = Fs_compat.load_file path in
  rejects "confirmed receipt without its result" (dispatch fixture Lane_addon_operation.Action_status
    ["instance_id",str id;"request_id",str request_id]);
  rejects "duplicate request with an unreadable confirmation" (act fixture id request_id (`Int 1));
  check int "receipt corruption does not replay the effect" 1 !(fixture.calls);
  check string "receipt corruption is preserved for repair" corrupt_bytes (Fs_compat.load_file path);
  Fs_compat.save_file_atomic_strict path saved_receipt |> unwrap;
  let repaired = status fixture id request_id in
  check string "restored confirmation retains its received result"
    (member "result" confirmed |> Yojson.Safe.to_string)
    (member "result" repaired |> Yojson.Safe.to_string);
  let _duplicate = act fixture id request_id (`Int 1) |> unwrap in
  check int "restoring exact receipt bytes does not replay the effect" 1 !(fixture.calls);
  detach clock fixture id)

let test_failed_terminal_and_fallback_keep_hot_uncertainty ~detach_first () = with_fixture (fun clock fixture ->
  let armed = Atomic.make true in
  let terminal_failures = Atomic.make 0 in
  let fallback_failures = Atomic.make 0 in
  let repairs = Atomic.make 0 in
  let path_seen = Atomic.make None in
  let writer ~store ~instance_id ~request_id json =
    let receipt = Action.of_json json |> unwrap in
    if Atomic.get armed &&
       (receipt.state = Action.Confirmed || receipt.state = Action.Outcome_unknown) then (
      let path = Filename.concat (Store.root store)
        (Filename.concat "actions" (Filename.concat (Agent_core_sha256.hex instance_id)
          (Agent_core_sha256.hex request_id ^ ".json"))) in
      Atomic.set path_seen (Some path);
      let result =
        if receipt.state = Action.Confirmed then (
          ignore (Atomic.fetch_and_add terminal_failures 1 : int);
          Fs_compat.Atomic_replace_for_testing.save_file_atomic_strict_staged
            ~sync_parent:(fun parent -> raise (Unix.Unix_error (Unix.EIO,"fsync",parent)))
            path (Yojson.Safe.to_string json))
        else (
          ignore (Atomic.fetch_and_add fallback_failures 1 : int);
          Fs_compat.Atomic_replace_for_testing.save_file_atomic_strict_staged
            ~sync_file:(fun file -> raise (Unix.Unix_error (Unix.EIO,"fsync",file)))
            ~sync_parent:(fun _ -> fail "pre-rename file sync failure must not reach parent sync")
            path (Yojson.Safe.to_string json)) in
      match result with
      | Ok () -> Error "fault fixture unexpectedly completed receipt persistence"
      | Error failure ->
        let expected = if receipt.state = Action.Confirmed then Fs_compat.After_rename
          else Fs_compat.Before_rename in
        if failure.stage <> expected then fail "receipt fault crossed the wrong publication boundary";
        Error (Fs_compat.atomic_replace_failure_to_string failure))
    else (
      if receipt.state = Action.Outcome_unknown then ignore (Atomic.fetch_and_add repairs 1 : int);
      Store.save_action store ~instance_id ~request_id json) in
  Runtime.For_testing.with_action_writer writer (fun () ->
    let id = attach clock fixture ~acting:true in
    let request_id = "terminal-and-fallback-sync-failure" in
    ignore (act fixture id request_id (`Int 1) |> unwrap);
    await clock (fun () -> Atomic.get fallback_failures > 0 &&
      text "kind" (member "phase" (inspect fixture id)) = "failed");
    check int "package action ran exactly once" 1 !(fixture.calls);
    check int "terminal write reached its failed parent fsync" 1 (Atomic.get terminal_failures);
    let path = match Atomic.get path_seen with Some path -> path | None -> fail "receipt path was not captured" in
    let visible = Fs_compat.load_file path in
    check string "failed finalizer left the visible terminal file" "confirmed"
      (text "state" (Yojson.Safe.from_string visible));
    if detach_first then (
      detach clock fixture id;
      await clock (fun () -> Lane_addon_inventory.live_instances ~config:fixture.config = []);
      let replacement = attach clock fixture ~acting:true in
      let untouched instance_id request_id =
        check bool "repair belongs to one instance and request" true
          (match Lane_addon_action_dispatch.retained_action ~config:fixture.config ~instance_id ~request_id with
           | Ok (Lane_addon_action_dispatch.No_action_held | Lane_addon_action_dispatch.No_instance_record) -> true
           | Ok (Lane_addon_action_dispatch.Action_held _) | Error _ -> false) in
      untouched replacement request_id;
      untouched id "unrelated";
      detach clock fixture replacement);
    List.iter (fun () ->
      let before = Atomic.get fallback_failures in
      rejects "hot status cannot expose an unconfirmed terminal receipt"
        (dispatch fixture Lane_addon_operation.Action_status ["instance_id",str id;"request_id",str request_id]);
      check bool "status retries uncertainty publication, not package execution" true
        (Atomic.get fallback_failures > before);
      check string "failed fallback preserves the visible bytes for repair" visible (Fs_compat.load_file path);
      check int "status never retries the external action" 1 !(fixture.calls)) [(); ()];
    rejects "duplicate request cannot reuse unconfirmed terminal publication"
      (act fixture id request_id (`Int 1));
    check int "a duplicate during failed persistence has no effect" 1 !(fixture.calls);
    Atomic.set armed false;
    let recovered, retained = Eio.Fiber.pair
      (fun () -> status fixture id request_id)
      (fun () -> held fixture id request_id) in
    check bool "recovery observes the same uncertainty" true (retained.state = Action.Outcome_unknown);
    check int "concurrent readers share one repair" 1 (Atomic.get repairs);
    check string "repair retains uncertainty instead of upgrading confirmation" "outcome_unknown"
      (text "state" recovered);
    check int "repair keeps the received package result" 1 (number "calls" (member "result" recovered));
    check string "repaired uncertainty is durable" "outcome_unknown"
      (text "state" (Yojson.Safe.from_string (Fs_compat.load_file path)));
    Atomic.set armed true;
    let writes_before = Atomic.get fallback_failures in
    let retained = status fixture id request_id in
    check string "repaired stopped-worker receipt remains readable with writes failing"
      "outcome_unknown" (text "state" retained);
    ignore (act fixture id request_id (`Int 1) |> unwrap);
    check int "repaired reads and duplicates never rewrite the receipt"
      writes_before (Atomic.get fallback_failures);
    check int "a repaired receipt never replays the external action" 1 !(fixture.calls);
    if not detach_first then detach clock fixture id))

let test_first_action_requires_durable_directory () = with_fixture (fun clock fixture ->
  let id = attach clock fixture ~acting:true in
  let store = Store.create ~root:(Filename.concat (Workspace.masc_dir fixture.config) "lane-addons") in
  let actions = Filename.concat (Store.root store) "actions" in
  let allowed_parents = [Filename.dirname (Store.root store); Store.root store; actions] in
  let writer ~store ~instance_id ~request_id json =
    Store.For_testing.save_action store ~instance_id ~request_id json
      ~sync_parent:(fun parent ->
        if not (List.mem parent allowed_parents) then
          fail "action receipt tried to open an external workspace ancestor";
        if parent = actions then raise (Unix.Unix_error (Unix.EIO,"fsync",parent))
        else
          let fd = Unix.openfile parent [Unix.O_RDONLY; Unix.O_CLOEXEC] 0 in
          Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> Unix.fsync fd)) in
  Runtime.For_testing.with_action_writer writer (fun () ->
    List.iter (fun () ->
      rejects "unsynced first action directory refuses dispatch"
        (act fixture id "first-directory" (`Int 1));
      check int "directory failure performs no external action" 0 !(fixture.calls);
      check bool "failed directory publication creates no queued receipt" true
        (Store.load_action store ~instance_id:id ~request_id:"first-directory" = Ok None)) [(); ()]);
  ignore (act fixture id "first-directory" (`Int 1) |> unwrap);
  ignore (await_state clock fixture id "first-directory" "confirmed");
  ignore (act fixture id "first-directory" (`Int 1) |> unwrap);
  check int "directory repair permits exactly one action" 1 !(fixture.calls);
  detach clock fixture id)

let test_action_creates_only_owned_hierarchy () =
  let anchor = Filename.temp_dir "lane-action-anchor" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree anchor) (fun () ->
    let root = Filename.concat anchor "lane-addons" in
    let store = Store.create ~root in
    let synced = ref [] in
    let sync_parent parent =
      if not (List.mem parent [anchor;root;Filename.concat root "actions"]) then
        fail "store creation reached an external ancestor";
      synced := parent :: !synced;
      let fd = Unix.openfile parent [Unix.O_RDONLY; Unix.O_CLOEXEC] 0 in
      Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> Unix.fsync fd) in
    let fail_root_parent parent =
      if parent = anchor then raise (Unix.Unix_error (Unix.EIO,"fsync",parent))
      else fail "root publication failure must stop before child creation" in
    List.iter (fun () ->
      let reopened = Store.create ~root in
      check bool "root parent failure rejects receipt across store handles" true
        (Result.is_error (Store.For_testing.save_action ~sync_parent:fail_root_parent
          reopened ~instance_id:"instance" ~request_id:"request" (`Assoc [])));
      check bool "failed root publication leaves no accepted receipt" true
        (Store.load_action reopened ~instance_id:"instance" ~request_id:"request" = Ok None)) [(); ()];
    Store.For_testing.save_action ~sync_parent store ~instance_id:"instance"
      ~request_id:"request" (`Assoc []) |> unwrap;
    check (list string) "only workspace anchor and owned directories are synced"
      [anchor;root;Filename.concat root "actions"] (List.rev !synced);
    check bool "receipt is retained" true
      (Store.load_action store ~instance_id:"instance" ~request_id:"request" = Ok (Some (`Assoc []))))

let test_durable_directory_caches_steady_state_and_detects_replacement () =
  let anchor = Filename.temp_dir "lane-dir-cache" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree anchor) (fun () ->
    let root = Filename.concat anchor "lane-addons" in
    let actions = Filename.concat root "actions" in
    let store = Store.create ~root in
    let synced = ref [] in
    let sync_real parent =
      synced := parent :: !synced;
      let fd = Unix.openfile parent [Unix.O_RDONLY; Unix.O_CLOEXEC] 0 in
      Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> Unix.fsync fd) in
    (* 1. First write syncs anchor, root, and actions in order. *)
    Store.For_testing.save_action ~sync_parent:sync_real store
      ~instance_id:"inst-a" ~request_id:"req-1" (`Assoc ["n", `Int 1]) |> unwrap;
    check (list string) "first write syncs every newly established ancestor"
      [anchor; root; actions] (List.rev !synced);
    (* 2. Steady-state subsequent writes to the same directory skip redundant sync_parent. *)
    synced := [];
    Store.For_testing.save_action ~sync_parent:sync_real store
      ~instance_id:"inst-a" ~request_id:"req-2" (`Assoc ["n", `Int 2]) |> unwrap;
    Store.For_testing.save_action ~sync_parent:sync_real store
      ~instance_id:"inst-a" ~request_id:"req-3" (`Assoc ["n", `Int 3]) |> unwrap;
    check (list string) "steady-state writes skip redundant ancestor sync_parent"
      [] (List.rev !synced);
    (* 3. A sibling instance directory syncs only its direct parent (actions). *)
    synced := [];
    Store.For_testing.save_action ~sync_parent:sync_real store
      ~instance_id:"inst-b" ~request_id:"req-1" (`Assoc ["n", `Int 1]) |> unwrap;
    check (list string) "new sibling directory syncs only its direct parent"
      [actions] (List.rev !synced);
    (* 4. Failed sync_parent does not cache; retry must sync and succeed. *)
    synced := [];
    let fail_on_actions parent =
      synced := parent :: !synced;
      if parent = actions then raise (Unix.Unix_error (Unix.EIO, "fsync", parent))
      else sync_real parent in
    check bool "failed sync_parent rejects write" true
      (Result.is_error (Store.For_testing.save_action ~sync_parent:fail_on_actions store
        ~instance_id:"inst-c" ~request_id:"req-1" (`Assoc [])));
    synced := [];
    Store.For_testing.save_action ~sync_parent:sync_real store
      ~instance_id:"inst-c" ~request_id:"req-1" (`Assoc ["n", `Int 1]) |> unwrap;
    check (list string) "retry after failed sync_parent re-syncs parent"
      [actions] (List.rev !synced);
    (* 5. External replacement of a cached directory (new inode) triggers re-sync. *)
    let inst_a_dir = Filename.concat actions (Agent_core_sha256.hex "inst-a") in
    let replacement = Filename.concat anchor "replacement-dir" in
    Unix.mkdir replacement 0o700;
    Fs_compat.remove_tree inst_a_dir;
    Unix.rename replacement inst_a_dir;
    synced := [];
    Store.For_testing.save_action ~sync_parent:sync_real store
      ~instance_id:"inst-a" ~request_id:"req-4" (`Assoc ["n", `Int 4]) |> unwrap;
    check (list string) "externally replaced directory inode triggers re-sync"
      [actions] (List.rev !synced);
    (* 6. Fresh Store.create has an empty cache and establishes durability again. *)
    let fresh = Store.create ~root in
    synced := [];
    Store.For_testing.save_action ~sync_parent:sync_real fresh
      ~instance_id:"inst-a" ~request_id:"req-5" (`Assoc ["n", `Int 5]) |> unwrap;
    check (list string) "fresh store handle syncs every ancestor again"
      [anchor; root; actions] (List.rev !synced))

let test_cold_receipt_requires_sync_and_same_file_identity () = with_fixture (fun clock fixture ->
  let id = attach clock fixture ~acting:true in
  let request_id = "cold-terminal-reconfirmation" in
  ignore (act fixture id request_id (`Int 1) |> unwrap);
  ignore (await_state clock fixture id request_id "confirmed");
  let store = Store.create ~root:(Filename.concat (Workspace.masc_dir fixture.config) "lane-addons") in
  let path = Filename.concat (Store.root store)
    (Filename.concat "actions" (Filename.concat (Agent_core_sha256.hex id) (Agent_core_sha256.hex request_id ^ ".json"))) in
  let bytes = Fs_compat.load_file path in
  let load ~sync_file ~sync_parent =
    Store.For_testing.load_action ~sync_file ~sync_parent store ~instance_id:id ~request_id in
  let refused label result = match result with
    | Error _ -> ()
    | Ok _ -> fail (label ^ " exposed an unconfirmed terminal receipt") in
  List.iter (fun () ->
    let parent_calls = ref 0 in
    refused "failed opened-file fsync" (load
      ~sync_file:(fun _ -> raise (Unix.Unix_error (Unix.EIO,"fsync",path)))
      ~sync_parent:(fun fd -> incr parent_calls;Unix.fsync fd));
    check int "file failure cannot reconfirm the parent" 0 !parent_calls;
    refused "failed parent fsync" (load ~sync_file:Unix.fsync
      ~sync_parent:(fun _ -> raise (Unix.Unix_error (Unix.EIO,"fsync",Filename.dirname path))));
    check string "repeated failed reads never rewrite receipt bytes" bytes (Fs_compat.load_file path);
    check int "cold receipt reads do not dispatch the action" 1 !(fixture.calls)) [(); ()];
  let healthy = load ~sync_file:Unix.fsync ~sync_parent:Unix.fsync |> unwrap |> Option.get in
  check string "healthy reconfirmation recovers the stored package result" "confirmed" (text "state" healthy);
  check int "healthy receipt carries its original result" 1 (number "calls" (member "result" healthy));
  check string "healthy reconfirmation leaves original bytes exact" bytes (Fs_compat.load_file path);
  let held = path ^ ".original" in
  let replaced = ref false in
  Fun.protect
    ~finally:(fun () -> if !replaced then (Unix.unlink path;Unix.rename held path))
    (fun () ->
      refused "identical-byte file replacement during fsync" (load
        ~sync_file:(fun fd ->
          Unix.fsync fd;
          Unix.rename path held;
          replaced := true;
          Out_channel.with_open_bin path (fun channel -> output_string channel bytes))
        ~sync_parent:Unix.fsync);
      check bool "replacement seam actually ran" true !replaced;
      check string "the replacement even has identical payload bytes" bytes (Fs_compat.load_file path));
  let restored = load ~sync_file:Unix.fsync ~sync_parent:Unix.fsync |> unwrap |> Option.get in
  check string "restored original identity reconfirms without effects" "confirmed" (text "state" restored);
  check string "original bytes survive identity repair" bytes (Fs_compat.load_file path);
  check int "all strict reads and repair retain one external action" 1 !(fixture.calls);
  detach clock fixture id)

let test_machine_viewers_hear_only_what_they_can_tell_apart () =
  let screen frame = Ok (Some (`Assoc ["sha256", `String frame])) in
  let told previous current =
    match Runtime.For_testing.machine_view_change ~previous ~current with
    | `Unchanged -> "nothing"
    | `Screen -> "screen"
    | `Screen_and_seats -> "screen and seats" in
  let seats = "screen and seats" in
  check string "the same frame says nothing" "nothing"
    (told ["msx", screen "a"] ["msx", screen "a"]);
  check string "a new frame is the screen" "screen"
    (told ["msx", screen "a"] ["msx", screen "b"]);
  check string "the first screen opens the seats too" seats (told [] ["msx", screen "a"]);
  check string "a worker that starts serving opens the seats" seats
    (told ["msx", Error Lane_addon_unready.Starting] ["msx", screen "a"]);
  check string "a worker that stops serving closes them" seats
    (told ["msx", screen "a"] ["msx", Error Lane_addon_unready.Detaching]);
  check string "an installation that is gone closes them" seats (told ["msx", screen "a"] []);
  check string "a machine nobody offers says nothing" "nothing" (told [] [])

(* The runtime announces a commit and then calls the observer, with no yield
   between the two and none after the commit that made the sequence visible, so
   every commit the observer counted has announced. *)
let test_every_commit_announces_its_own_instance () = with_fixture (fun clock fixture ->
  let commits = ref 0 in
  Runtime.For_testing.with_change_observer (fun ~base_path:_ -> incr commits) (fun () ->
  let heard = ref [] in
  let subscription = "lane-addon-commit-announce" in
  Sse.subscribe_external ~may_read:(fun _ -> true)
    ~id:subscription
    ~callback:(fun (event : Sse.external_event) ->
      match event.ext_payload with
      | `Assoc fields
        when Option.equal String.equal
               (Json_util.assoc_string_opt "type" event.ext_payload)
               (Some Workspace_dataset_event.event_type) ->
          (match Workspace_dataset_event.of_fields fields with
           | Ok dataset when String.equal (Workspace_dataset_event.dataset_name dataset) "lane_addons" ->
               heard := Json_util.assoc_string_opt "instance_id" event.ext_payload :: !heard
           | Ok _ | Error _ -> ())
      | _ -> ())
    ();
  Fun.protect ~finally:(fun () -> Sse.unsubscribe_external subscription) (fun () ->
    let instance = attach clock fixture ~acting:true in
    let all_name_it () =
      !heard <> [] && List.for_all (Option.equal String.equal (Some instance)) !heard in
    check bool "the attach announces the instance it committed" true (all_name_it ());
    heard := [];
    commits := 0;
    let before = number "observation_seq" (inspect fixture instance) in
    ignore (dispatch fixture Lane_addon_operation.Observe ["instance_id", str instance] |> unwrap);
    await clock (fun () -> number "observation_seq" (inspect fixture instance) > before);
    ignore (dispatch fixture Lane_addon_operation.Observe ["instance_id", str instance] |> unwrap);
    await clock (fun () -> number "observation_seq" (inspect fixture instance) > before + 1);
    check int "every commit of the window has announced" !commits (List.length !heard);
    check bool "each names the instance" true (all_name_it ());
    detach clock fixture instance)))

let test_private_addon_events_are_scoped_to_their_readers () =
  let workspace = Masc_test_deps.setup_test_workspace () in
  let owner_auth = Masc_test_deps.gate_principal "owner" in
  let other_auth = Masc_test_deps.gate_principal "other" in
  let admin_auth = Masc_test_deps.gate_principal ~role:Masc_domain.Admin "operator" in
  let owner_session = "private-owner-" ^ string_of_int (Random.bits ()) in
  let other_session = "private-other-" ^ string_of_int (Random.bits ()) in
  let admin_session = "private-admin-" ^ string_of_int (Random.bits ()) in
  let subscription = "private-addon-external-" ^ string_of_int (Random.bits ()) in
  let register session_id auth =
    Mcp_session_store.touch ~id:session_id ();
    match Sse.register ~may_read:(fun _ -> true) ~kind:Sse.Observer ~on_disconnect:ignore ~principal:auth session_id ~last_event_id:0 with
    | Ok (client_id, stream) -> client_id, stream
    | Error error -> fail (Sse.registration_error_to_string error)
  in
  let owner_client_id, owner_stream = register owner_session owner_auth in
  let other_client_id, other_stream = register other_session other_auth in
  let admin_client_id, admin_stream = register admin_session admin_auth in
  Fun.protect
    ~finally:(fun () ->
      Sse.unsubscribe_external subscription;
      Sse.unregister owner_session;
      Sse.unregister other_session;
      Sse.unregister admin_session;
      Masc_test_deps.cleanup_test_workspace workspace)
    (fun () ->
      let visibility kind = `Assoc [ "kind", `String kind ] in
      let payload visibility =
        `Assoc
          [ "type", `String Workspace_dataset_event.event_type
          ; "dataset", `String "lane_addons"
          ; "instance_id", `String "private-instance"
          ; "visibility", visibility ]
      in
      let shared_external = ref 0 in
      let private_external = ref 0 in
      Sse.subscribe_external ~may_read:(fun _ -> true)
        ~id:subscription
        ~callback:(fun (event : Sse.external_event) ->
          match event.ext_payload with
          | `Assoc fields ->
              (match List.assoc_opt "visibility" fields with
               | Some (`Assoc [ "kind", `String "shared" ]) ->
                   incr shared_external
               | Some _ | None -> incr private_external)
          | _ -> incr private_external)
        ();
      let owner_only = payload (`Assoc [ "kind", `String "keeper"; "keeper", `String "owner" ]) in
      let operator_only = payload (visibility "operator") in
      let shared = payload (visibility "shared") in
      List.iter (Sse.broadcast_to ~about:Sse.About.Workspace Sse.Observers) [ owner_only; operator_only; shared ];
      let received stream =
        let rec drain acc =
          match Sse.take_delivery_nonblocking stream with
          | Some delivery -> drain (delivery :: acc)
          | None -> List.rev acc
        in
        drain []
      in
      let ids deliveries = List.map (fun (delivery : Sse.delivery) -> delivery.payload) deliveries in
      let owner_events = ids (received owner_stream) in
      let other_events = ids (received other_stream) in
      let admin_events = ids (received admin_stream) in
      check (list bool) "owner reads only owner and shared" [ true; false; true ]
        (List.map (fun payload -> List.mem payload owner_events)
          [ owner_only; operator_only; shared ]);
      check (list bool) "another Keeper reads neither private event" [ false; false ]
        (List.map (fun payload -> List.mem payload other_events) [ owner_only; operator_only ]);
      check (list bool) "operator reads all events" [ true; true; true ]
        (List.map (fun payload -> List.mem payload admin_events)
          [ owner_only; operator_only; shared ]);
      check int "an external subscriber without identity sees shared" 1 !shared_external;
      check int "an external subscriber without identity sees no private event" 0 !private_external;
      let replay (session_id, client_id) =
        (Sse.replay_after_for_session ~may_read:(fun _ -> true)
          ~client_id ~session_id ~kind:Sse.Observer 0).deliveries
        |> List.map (fun (delivery : Sse.delivery) -> delivery.payload)
      in
      check (list bool) "replay keeps owner-only identity" [ true; false ]
        (List.map (fun payload -> List.mem payload (replay (owner_session, owner_client_id)))
          [ owner_only; operator_only ]);
      check (list bool) "replay hides private events from another Keeper" [ false; false ]
        (List.map (fun payload -> List.mem payload (replay (other_session, other_client_id)))
          [ owner_only; operator_only ]);
      check (list bool) "replay retains operator access" [ true; true; true ]
        (List.map (fun payload -> List.mem payload (replay (admin_session, admin_client_id)))
          [ owner_only; operator_only; shared ]);
      check (list bool) "replay without a registered identity sees only shared" [ false; true ]
        (List.map (fun payload -> List.mem payload (replay ("private-unregistered", 0)))
          [ owner_only; shared ]))

let test_replay_rejects_replaced_session_identity () =
  let workspace = Masc_test_deps.setup_test_workspace () in
  let owner_auth = Masc_test_deps.gate_principal "owner" in
  let admin_auth =
    Masc_test_deps.gate_principal ~role:Masc_domain.Admin "replacement-admin"
  in
  let session_id = "private-replacement-" ^ string_of_int (Random.bits ()) in
  Mcp_session_store.touch ~id:session_id ();
  let register auth =
    match Sse.register ~may_read:(fun _ -> true) ~kind:Sse.Observer ~on_disconnect:ignore ~principal:auth session_id ~last_event_id:0 with
    | Ok (client_id, _) -> client_id
    | Error error -> fail (Sse.registration_error_to_string error)
  in
  let owner_client_id = register owner_auth in
  let _replacement_client_id = register admin_auth in
  Fun.protect
    ~finally:(fun () ->
      Sse.unregister session_id;
      Masc_test_deps.cleanup_test_workspace workspace)
    (fun () ->
      let owner_only =
        `Assoc
          [ "type", `String Workspace_dataset_event.event_type
          ; "dataset", `String "lane_addons"
          ; "instance_id", `String "owner-instance"
          ; "visibility", `Assoc [ "kind", `String "keeper"; "keeper", `String "owner" ] ]
      in
      let operator_only =
        `Assoc
          [ "type", `String Workspace_dataset_event.event_type
          ; "dataset", `String "lane_addons"
          ; "instance_id", `String "operator-instance"
          ; "visibility", `Assoc [ "kind", `String "operator" ] ]
      in
      let shared =
        `Assoc
          [ "type", `String Workspace_dataset_event.event_type
          ; "dataset", `String "lane_addons"
          ; "instance_id", `String "shared-instance"
          ; "visibility", `Assoc [ "kind", `String "shared" ] ]
      in
      List.iter (Sse.broadcast_to ~about:Sse.About.Workspace Sse.Observers) [ owner_only; operator_only; shared ];
      let replay =
        (Sse.replay_after_for_session ~may_read:(fun _ -> true)
          ~client_id:owner_client_id ~session_id ~kind:Sse.Observer 0).deliveries
        |> List.map (fun (delivery : Sse.delivery) -> delivery.payload)
      in
      check (list bool) "a replaced session cannot inherit the next credential" [ false; false; true ]
        (List.map (fun payload -> List.mem payload replay) [ owner_only; operator_only; shared ]))

let () = run "Lane action workflow" ["canonical request identity",[
  test_case "retained bytes, digest and original refusal order" `Quick test_canonical_request_identity];
  "optional world actions",[
  test_case "an unavailable observation keeps the previous rows" `Quick test_receipt_without_observation;
  test_case "a private read keeps the last observation" `Quick test_private_read_does_not_publish_an_observation;
  test_case "a call outlives the person who left" `Quick test_a_call_outlives_the_person_who_left;
  test_case "a machine's viewers hear only what they can tell apart" `Quick test_machine_viewers_hear_only_what_they_can_tell_apart;
  test_case "every commit announces its own instance" `Quick test_every_commit_announces_its_own_instance;
  test_case "private Add-on events stay with their readers" `Quick test_private_addon_events_are_scoped_to_their_readers;
  test_case "replay rejects a replaced session identity" `Quick test_replay_rejects_replaced_session_identity;
  test_case "action creation stays below workspace anchor" `Quick test_action_creates_only_owned_hierarchy;
  test_case "durable directory caches steady-state writes and re-syncs on failure, fresh store, or replacement" `Quick test_durable_directory_caches_steady_state_and_detects_replacement;
  test_case "first action directory must be durable before dispatch and on retry" `Quick test_first_action_requires_durable_directory;
  test_case "terminal and fallback publication failures keep hot uncertainty without replay" `Quick
    (test_failed_terminal_and_fallback_keep_hot_uncertainty ~detach_first:false);
  test_case "detaching before repair preserves the original action uncertainty" `Quick
    (test_failed_terminal_and_fallback_keep_hot_uncertainty ~detach_first:true);
  test_case "cold terminal receipt requires file and parent sync and exact identity" `Quick test_cold_receipt_requires_sync_and_same_file_identity;
  test_case "polling during evidence publication keeps the running action" `Quick test_poll_during_action_output_publication;
  test_case "observation rename failure preserves sequence and unknown action without replay" `Quick test_observation_publication_keeps_sequence_and_action_uncertainty;
  test_case "binding publication commits the held observation without rewriting it" `Quick test_binding_publication_commits_the_held_observation;
  test_case "a worker ending during the commit's binding write stays failed" `Quick test_worker_ending_during_the_commit_stays_failed;
  test_case "a Detach during a refused cleanup's write runs its own cleanup" `Quick test_detach_during_a_refused_cleanup_write_runs_its_own_cleanup;
  test_case "a binding is written only while the instance is held" `Quick
    test_a_binding_is_written_only_while_the_instance_is_held;
  test_case "persisted confirmation requires its received result without replay" `Quick test_confirmed_receipt_requires_result;
  test_case "queued receipt, normalized dedup and retained output" `Quick test_one_request_one_effect;
  test_case "identity, schema and actor before effect" `Quick test_validation_precedes_effect;
  test_case "a declared underscore member reaches the worker" `Quick test_declared_underscore_member_reaches_the_worker;
  test_case "an action named masc_transition keeps its declared to and note" `Quick test_action_named_masc_transition_keeps_its_members;
  test_case "action input is not bounded by the reply bound" `Quick test_action_input_is_not_bounded_by_the_reply_bound;
  test_case "held action preserves another observer and Slice" `Quick test_held_action_preserves_other_activity;
  test_case "package outcomes and lost replies stay distinct" `Quick test_outcomes_are_not_inferred;
  test_case "an action commits its output once" `Quick test_action_commits_its_output_once;
  test_case "an observation beside queued actions runs once after them" `Quick test_observation_requested_beside_queued_actions_runs_once_after_them;
  test_case "orphan receipts recover without replay" `Quick test_orphan_receipts_are_not_replayed;
  test_case "an unreadable binding fails the reading" `Quick test_an_unreadable_binding_fails_the_reading;
  test_case "only a readable binding can establish action absence over HTTP" `Quick
    test_action_absence_is_scoped_to_a_readable_instance;
  test_case "a settled request is announced once its receipt is terminal" `Quick
    test_a_settled_request_is_announced_once_its_receipt_is_terminal;
  test_case "post-rename sync failure preserves observed result" `Quick test_result_survives_failed_parent_sync]]
