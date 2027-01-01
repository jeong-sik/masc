(** The three operator-decision routes record the authenticated caller.

    task-1662: [POST /api/v1/keepers/ask-answer] recorded the request
    body's own [actor_id] as the responder, so the answering client could
    write any name into the durable log; [POST /api/v1/keepers/tool-approval]
    and [POST /api/v1/keepers/turn/interrupt] resolved the caller identity
    with [with_tool_auth] and threw it away, so the decision carried no
    attribution at all. The routes now use [with_tool_actor_auth] (#37327
    shape) and the handler records the token's principal. These tests drive
    the real dashboard router over HTTP with a bearer token whose body lies
    about who it is, and assert the record carries the token owner. *)

open Alcotest
open Masc

module Mcp_server = Masc.Mcp_server
module Http_server_eio = Masc.Http_server_eio
module U = Yojson.Safe.Util

(* Shadow the ambient [Masc] namespace so the test reads like its reference
   test (test_keeper_ask_store.ml) while keeping the explicit re-exports for
   the server modules that [open Masc] does not cover. [Keeper_ask] and
   friends come from [masc.keeper_runtime]; the continuation channel lives
   in the same library and is reached unqualified through it. *)
module Keeper_ask = Masc.Keeper_ask
module Keeper_ask_store = Masc.Keeper_ask_store
module Workspace = Masc.Workspace
module Keeper_tool_approval_registry = Masc.Keeper_tool_approval_registry
module Keeper_late_approval = Masc.Keeper_late_approval

let temp_dir_counter = ref 0

let with_temp_dir f =
  incr temp_dir_counter;
  let base =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "decision-actor-%d-%06d" (Unix.getpid ()) !temp_dir_counter)
  in
  Unix.mkdir base 0o755;
  Fun.protect
    ~finally:(fun () ->
      Fs_compat.remove_tree base)
    (fun () -> f base)

let loopback_request_authority () =
  match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8936 with
  | Ok authority -> authority
  | Error `Malformed -> Alcotest.fail "failed to construct loopback request authority"

let make_keeper_meta name =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
        [ ("name", `String name)
        ; ("trace_id", `String ("trace-" ^ name))
        ])
  with
  | Ok meta -> meta
  | Error err -> Alcotest.fail ("meta_of_json failed: " ^ err)

(* Drive the dashboard router and preserve the raw response. *)
let dispatch_http ~meth ~sw ~clock ~state ~headers ~path ~body =
  Server_request_authority.with_current (loopback_request_authority ()) (fun () ->
    let router =
      Server_routes_http_routes_dashboard.add_routes
        ~sw
        ~clock
        (Http_server_eio.Router.create ())
    in
    Server_auth.publish_server_state state;
    let response_buf = Buffer.create 1024 in
    let conn =
      Httpun.Server_connection.create (fun reqd ->
        Http_server_eio.Router.dispatch router (Httpun.Reqd.request reqd) (Http_reqd.of_httpun reqd))
    in
    let extra_headers =
      List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers
      |> String.concat ""
    in
    let request_str =
      Printf.sprintf
        "%s %s HTTP/1.1\r\n\
         Host: 127.0.0.1:8936\r\n\
         %s\
         Content-Type: application/json\r\n\
         Content-Length: %d\r\n\
         \r\n\
         %s"
        meth path extra_headers (String.length body) body
    in
    let bytes =
      Bigstringaf.of_string ~off:0 ~len:(String.length request_str) request_str
    in
    ignore
      (Httpun.Server_connection.read_eof
         conn
         bytes
         ~off:0
         ~len:(Bigstringaf.length bytes));
    let rec flush () =
      match Httpun.Server_connection.next_write_operation conn with
      | `Write iovecs ->
        let written =
          List.fold_left
            (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
               Buffer.add_string
                 response_buf
                 (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
               total + iov.len)
            0
            iovecs
        in
        Httpun.Server_connection.report_write_result conn (`Ok written);
        flush ()
      | `Yield | `Close _ -> ()
    in
    flush ();
    Server_auth.clear_server_state ();
    Buffer.contents response_buf)

let dispatch_post ~sw ~clock ~state ~headers ~path ~body =
  dispatch_http ~meth:"POST" ~sw ~clock ~state ~headers ~path ~body

let status_of_response response =
  match String.split_on_char ' ' response with
  | _ :: status :: _ -> int_of_string status
  | _ -> Alcotest.failf "could not parse response status: %S" response

let body_of_response response =
  match String.index response '\r' with
  | exception Not_found -> Alcotest.failf "response has no header break: %S" response
  | first_break ->
    (* Split off the header block on the blank line, then take the rest. *)
    let header_and_body = String.sub response first_break (String.length response - first_break) in
    match Astring.String.cut ~sep:"\r\n\r\n" header_and_body with
    | Some (_, body) -> body
    | None -> Alcotest.failf "response has no body separator: %S" response

(* [since_seq] is exclusive and the ring's first entry carries seq 0, so an
   empty ring has to sit below it rather than at it. *)
let latest_seq () =
  match Log.Ring.recent ~limit:1 () with
  | entry :: _ -> entry.Log.Ring.seq
  | [] -> -1

let keeper_entries_since seq =
  Log.Ring.recent
    ~limit:1000
    ~since_seq:seq
    ~module_filter:"Keeper"
    ~order:`Oldest_first
    ()

let with_decision_fixture f =
  with_temp_dir (fun base_path ->
    let state = Mcp_server.For_testing.create_state ~base_path in
    let keeper = "decision-canary" in
    ignore
      (Masc.Keeper_registry.For_testing.register ~base_path keeper
         (make_keeper_meta keeper));
    Fun.protect
      ~finally:(fun () ->
        Masc.Keeper_registry.For_testing.unregister ~base_path keeper)
      (fun () ->
         Eio_main.run (fun env ->
           let clock = Eio.Stdenv.clock env in
           Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:[ keeper ] (fun fx ->
             let headers =
               Masc_test_rbac_fixture.admin_headers
                 ~origin:"http://127.0.0.1:8936"
                 ~unsafe:true
                 fx
             in
             let actor = Masc_test_rbac_fixture.admin_actor fx in
             Eio.Switch.run (fun sw ->
               f ~sw ~clock ~base_path ~state ~headers ~actor ~keeper ~fx)))))

let with_actor_test_setup f =
  with_decision_fixture (fun ~sw ~clock ~base_path ~state ~headers ~actor ~keeper ~fx:_ ->
    f ~sw ~clock ~base_path ~state ~headers ~actor ~keeper)

let test_connector_input ~sw ~clock ~base_path ~state ~headers ~actor ~keeper ~fx =
  let module Pending = Keeper_mcp_pending in
  let module Input = Mcp_client_input in
  let module Commit = Dashboard_observation_commit in
  let path = "/api/v1/connector-inputs" in
  let provider = match Keeper_oauth_declarations.find "atlassian" with
    | Some (Declared provider) -> provider
    | _ -> fail "Atlassian declaration missing" in
  let worker = Masc_test_rbac_fixture.worker_headers ~origin:"http://127.0.0.1:8936" ~unsafe:true fx in
  let list headers =
    let reply = dispatch_http ~meth:"GET" ~sw ~clock ~state ~headers ~path ~body:"" in
    check int "can inspect own requests" 200 (status_of_response reply);
    Yojson.Safe.from_string (body_of_response reply) |> U.member "pending" |> U.to_list in
  let host = Pending.host ~clock ~base_path ~keeper ~provider ~account:Keeper_oauth_account.default
      ~tool:"approve" ~arguments:(`Assoc ["project",`String "demo"]) ~declared:(fun () -> true) |> Option.get in
  let handler = Pending.bind host ~current:(fun () -> true) in
  let prompt = Input.Forms [ {message="Which project?";
      requested_schema=Yojson.Safe.from_string {|{"type":"object","required":["name"],"properties":{"name":{"type":"string"}}}|} } ] in
  let changes = ref [] in
  let unsubscribe = Commit.subscribe (function
    | Commit.Workspace {base_path=owner;payload} when payload.Sse_event.Types.topic = `Connector_inputs ->
      changes := (owner,payload.scope) :: !changes
    | _ -> ()) in
  Fun.protect ~finally:unsubscribe (fun () ->
    let published result =
      let rec opened () = match !changes with
        | [] when not (Eio.Promise.is_resolved result) -> Eio.Fiber.yield (); opened ()
        | _ -> () in
      opened ();
      let id = match list headers with
        | [row] -> U.member "id" row |> U.to_string
        | _ -> fail "input was not published" in
      let answer headers fields =
        let body = Yojson.Safe.to_string (`Assoc (("id",`String id)::fields)) in
        dispatch_post ~sw ~clock ~state ~headers ~path ~body in
      id, answer
    in
    let ask question = handler.ask ~deadline:(Monotonic_deadline.after ~seconds:30.) question in
    let publish question =
      changes := [];
      let result, finish = Eio.Promise.create () in
      Eio.Fiber.fork ~sw (fun () -> Eio.Promise.resolve finish (ask question));
      let id, answer = published result in
      id, result, answer
    in
    let check_receipt id decision received =
      check int "input received" 200 (status_of_response received);
      let receipt = Yojson.Safe.from_string (body_of_response received) in
      check bool "only the id, recording and decisions reach the browser" true
        (Yojson.Safe.equal receipt (`Assoc [
           "id", `String id; "state", `String "recorded"; "decision", decision ]))
    in
    let id, result, answer = publish prompt in
    let good = "response", `List [`Assoc ["action",`String "accept";"content",`Assoc ["name",`String "operator-input-value"]]] in
    check int "another member sees no prompt" 0 (List.length (list worker));
    check int "another member cannot answer" 409 (status_of_response (answer worker [good]));
    let mismatch = `Assoc ["base_path",`String "/other";"masc_root",`String "/other/.masc"] in
    check int "bound workspace" 409 (status_of_response (answer headers [good;"expected_workspace",mismatch]));
    check int "no duplicate response" 400 (status_of_response (answer headers [good;good]));
    check int "input must match form" 400 (status_of_response (answer headers ["response",`String "resume"]));
    let before = latest_seq () in
    let received = answer headers [good] in
    check_receipt id (`List [`String "accept"]) received;
    check bool "the owner is attributed without the submitted value" true
      (List.exists (fun (entry : Log.Ring.entry) ->
         Astring.String.is_infix ~affix:id entry.message &&
         Astring.String.is_infix ~affix:actor entry.message &&
         not (Astring.String.is_infix ~affix:"operator-input-value" entry.message)) (keeper_entries_since before));
    check int "single use" 409 (status_of_response (answer headers [good]));
    check int "resolved form disappears" 0 (List.length (list headers));
    check bool "only scoped invalidations" true
      (!changes = [base_path, `Keeper keeper; base_path, `Keeper keeper]);
    check bool "reply for the original caller" true
      (match Eio.Promise.await result with
       | Ok (Input.Replies [{action=Accept;content=Some ["name",`String "operator-input-value"]}]) -> true
       | _ -> false);
    let id, result, answer = publish Input.State_only in
    check_receipt id (`String "resume") (answer headers ["response", `String "resume"]);
    check bool "resume delivered" true (Eio.Promise.await result = Ok Input.Resume);
    let id, result, answer = publish prompt in
    check_receipt id (`String "stop") (answer headers ["response", `String "stop"]);
    check bool "stop answers the local waiter" true (Eio.Promise.await result = Error Input.Unanswered);
    let mixed = match prompt with
      | Input.Forms [one] -> Input.Forms [one; one]
      | Input.Forms _ | Input.State_only -> fail "expected a single form" in
    let id, result, answer = publish mixed in
    let actions = [`String "decline"; `String "cancel"] in
    check_receipt id (`List actions)
      (answer headers ["response", `List (List.map (fun action -> `Assoc ["action", action]) actions)]);
    check bool "each action reaches its original position" true
      (match Eio.Promise.await result with
       | Ok (Input.Replies [{action=Decline;content=None};{action=Cancel;content=None}]) -> true
       | _ -> false);
    (* The submitter owns the id but has not yet handed off the answer.
       Let the original caller leave in the synchronous removal notification. *)
    changes := [];
    let context, started = Eio.Promise.create () in
    let left, finish = Eio.Promise.create () in
    Eio.Fiber.fork ~sw (fun () ->
        let cancelled =
          match Eio.Cancel.sub (fun scope ->
            Eio.Promise.resolve started scope;
            ask prompt) with
          | exception Eio.Cancel.Cancelled _ -> true
          | Ok _ | Error _ -> false in
        Eio.Promise.resolve finish cancelled);
    let id, answer = published left in
    let scope = Eio.Promise.await context in
    let interrupted = ref false in
    let interrupt = Commit.subscribe (function
      | Commit.Workspace {base_path=owner;payload}
          when owner = base_path && payload.Sse_event.Types.topic = `Connector_inputs
               && payload.scope = `Keeper keeper && not (Eio.Promise.is_resolved left) ->
        Eio.Cancel.cancel scope Exit;
        interrupted := Eio.Promise.await left
      | _ -> ()) in
    let before = latest_seq () in
    let received = Fun.protect ~finally:interrupt (fun () -> answer headers [good]) in
    check bool "waiter left during handoff" true !interrupted;
    check int "no receipt for an abandoned promise" 409 (status_of_response received);
    check bool "no success attributed to the actor" false
      (List.exists (fun (entry : Log.Ring.entry) ->
          Astring.String.is_infix ~affix:id entry.message
          && Astring.String.is_infix ~affix:actor entry.message) (keeper_entries_since before));
    check int "abandoned form is gone" 0 (List.length (list headers));
    check int "no replay after cancellation" 409 (status_of_response (answer headers [good])))

(* An ask exists to answer, so the success path — not merely a refusal — is
   what gets its responder checked. *)
let record_one_question ~base_path ~keeper ~ask_id =
  let continuation =
    match Keeper_continuation_channel.dashboard ~thread_id:"thread-actor-1" with
    | Ok c -> c
    | Error e -> Alcotest.fail ("continuation: " ^ e)
  in
  let choice =
    match Keeper_ask.choice ~choice_id:"a" ~label:"Go" () with
    | Ok c -> c
    | Error e -> Alcotest.fail (Keeper_ask.invalid_choice_to_string e)
  in
  let question =
    match
      Keeper_ask.question ~question_id:"q1" ~header:"Route"
        ~prompt:"Which way?" ~choices:[ choice ] ~mode:Keeper_ask.Single
        ~free_text:Keeper_ask.Choices_only
    with
    | Ok q -> q
    | Error e -> Alcotest.fail (Keeper_ask.invalid_question_to_string e)
  in
  let ask =
    match
      Keeper_ask.ask ~ask_id ~keeper_name:keeper
        ~questions:[ question ] ~context:"actor attribution probe" ~continuation
        ~asked_at:1000.0 ()
    with
    | Ok a -> a
    | Error e -> Alcotest.fail (Keeper_ask.invalid_ask_to_string e)
  in
  (match Keeper_ask_store.record_ask ~base_path ask with
   | Ok () -> ()
   | Error e -> Alcotest.fail ("record_ask: " ^ e))

let test_ask_answer_records_the_token_owner ~sw ~clock ~base_path ~state ~headers ~actor ~keeper =
  record_one_question ~base_path ~keeper ~ask_id:"ask-actor-1";
  let padded = " ask-actor-1 " in
  record_one_question ~base_path ~keeper ~ask_id:padded;
  (* The body claims a different actor. The record must carry the authenticated
     principal instead — a self-reported identity is exactly what task-1662
     removes from the trust path. *)
  let body =
    {|{"name":"decision-canary","ask_id":"ask-actor-1","actor_id":"spoofed-name","answers":[{"question_id":"q1","response":{"kind":"chose","choice_ids":["a"]}}]}|}
  in
  let post body =
    dispatch_post ~sw ~clock ~state ~headers ~path:"/api/v1/keepers/ask-answer" ~body
  in
  let config = Mcp_server.workspace_config state in
  let root = Unix.realpath (Workspace.masc_dir config) in
  let workspace base =
    `Assoc ["base_path", `String base; "masc_root", `String root]
  in
  let base = Unix.realpath config.base_path in
  let scoped base =
    Yojson.Safe.to_string (`Assoc (("expected_workspace", workspace base)
      :: U.to_assoc (Yojson.Safe.from_string body)))
  in
  List.iter (fun ambiguous ->
    check int "ambiguous decision refused" 400 (status_of_response (post ambiguous));
    check bool "no answer was recorded" true
      (match Keeper_ask_store.settled ~base_path ~keeper_name:keeper ~ask_id:"ask-actor-1" with
       | Some Keeper_ask.Open -> true
       | Some (Keeper_ask.Answered_by _ | Keeper_ask.Withdrawn_because _) | None -> false))
    [ scoped (base ^ "-other")
    ; {|{"name":" decision-canary","ask_id":"ask-actor-1","answers":[{"question_id":"q1","response":{"kind":"skipped"}}]}|}
    ; {|{"name":"decision-canary","ask_id":"  ","answers":[{"question_id":"q1","response":{"kind":"skipped"}}]}|}
    ; {|{"name":"decision-canary","ask_id":"ask-actor-1","ask_id":"another","answers":[{"question_id":"q1","response":{"kind":"chose","choice_ids":["a"]}}]}|}
    ; {|{"name":"decision-canary","ask_id":"ask-actor-1","answers":[{"question_id":"q1","response":{"kind":"chose","kind":"skipped","choice_ids":["a"]}}]}|} ];
  let other = post
    {|{"name":"decision-canary","ask_id":" ask-actor-1 ","answers":[{"question_id":"q1","response":{"kind":"skipped"}}]}|} in
  check int "a distinct, padded ask is addressed exactly" 200 (status_of_response other);
  check string "the original ID is echoed" padded
    (Yojson.Safe.from_string (body_of_response other) |> U.member "ask_id" |> U.to_string);
  let settled ask_id = Keeper_ask_store.settled ~base_path ~keeper_name:keeper ~ask_id in
  check bool "only the intended question was answered" true
    (match settled padded, settled "ask-actor-1" with
     | Some (Keeper_ask.Answered_by _), Some Keeper_ask.Open -> true
     | _ -> false);
  let before_seq = latest_seq () in
  let response = post (scoped base) in
  check int "ask-answer POST succeeds" 200 (status_of_response response);
  let json =
    Yojson.Safe.from_string (body_of_response response)
  in
  check string "the response echoes the authenticated actor" actor
    (U.member "actor" json |> U.to_string);
  check string "the actual Keeper" keeper (U.member "keeper" json |> U.to_string);
  check string "the Ask" "ask-actor-1" (U.member "ask_id" json |> U.to_string);
  check int "one answer committed" 1 (U.member "answer_count" json |> U.to_int);
  check (list string) "the stored questions" ["q1"]
    (U.member "answered_question_ids" json |> U.to_list |> List.map U.to_string);
  check bool "matched workspace" true (Yojson.Safe.equal (workspace base) (U.member "workspace" json));
  (* The durable row, folded fresh off disk, names the authenticated actor. *)
  (match Keeper_ask_store.settled ~base_path ~keeper_name:keeper ~ask_id:"ask-actor-1" with
   | Some (Keeper_ask.Answered_by { responder; _ }) ->
     check (option string) "the recorded responder is the authenticated actor"
       (Some actor) responder.Keeper_ask.actor_id
   | other ->
     Alcotest.failf "expected an answered resolution, got %s"
       (match other with
        | Some _ -> "a non-answered resolution"
        | None -> "none"));
  let entries = keeper_entries_since before_seq in
  check bool "the ask-answer log line carries the authenticated actor" true
    (List.exists
       (fun (entry : Log.Ring.entry) ->
          Astring.String.is_infix ~affix:"keeper_ask_answer" entry.message
          && Astring.String.is_infix ~affix:("actor=" ^ actor) entry.message)
       entries);
  check bool "no log line repeats the spoofed name" true
    (not
       (List.exists
          (fun (entry : Log.Ring.entry) ->
             Astring.String.is_infix ~affix:"spoofed-name" entry.message)
          entries))

let test_tool_approval_stamps_the_token_owner ~sw ~clock ~base_path:_ ~state ~headers ~actor ~keeper:_ =
  let before_seq = latest_seq () in
  let body =
    Yojson.Safe.to_string (`Assoc
      ["name", `String "decision-canary"; "tool_call_id", `String "call-actor-1";
       "approval_id", `String (Random_id.uuid_v7 ()); "decision", `String "approve"])
  in
  let response =
    dispatch_post ~sw ~clock ~state ~headers ~path:"/api/v1/keepers/tool-approval" ~body
  in
  check int "tool-approval POST succeeds" 200 (status_of_response response);
  let json =
    Yojson.Safe.from_string (body_of_response response)
  in
  check string "the response echoes the authenticated actor" actor
    (U.member "actor" json |> U.to_string);
  let entries = keeper_entries_since before_seq in
  check bool "the tool-approval log line carries the authenticated actor" true
    (List.exists
       (fun (entry : Log.Ring.entry) ->
          Astring.String.is_infix ~affix:"keeper_tool_approval" entry.message
          && Astring.String.is_infix ~affix:("actor=" ^ actor) entry.message)
       entries)

let test_interrupt_stamps_the_token_owner ~sw ~clock ~base_path:_ ~state ~headers ~actor ~keeper =
  let body = Printf.sprintf {|{"name":%S}|} keeper in
  let response =
    dispatch_post ~sw ~clock ~state ~headers ~path:"/api/v1/keepers/turn/interrupt" ~body
  in
  check int "turn-interrupt POST succeeds" 200 (status_of_response response);
  let json =
    Yojson.Safe.from_string (body_of_response response)
  in
  check bool "no turn was in flight" false
    (U.member "signalled" json |> U.to_bool);
  check string "the response echoes the authenticated actor" actor
    (U.member "actor" json |> U.to_string)

let test_targeted_interrupt ~sw ~clock ~base_path:_ ~state ~headers ~actor ~keeper =
  let check_target key value =
    let body = Yojson.Safe.to_string (`Assoc [ "name", `String keeper; key, `String value ]) in
    let response = dispatch_post ~sw ~clock ~state ~headers ~path:"/api/v1/keepers/turn/interrupt" ~body in
    check int "exact interrupt was evaluated" 200 (status_of_response response);
    let json = Yojson.Safe.from_string (body_of_response response) in
    check string "the authenticated actor is named" actor (U.member "actor" json |> U.to_string);
    check string "the exact keeper is named" keeper (U.member "keeper_name" json |> U.to_string);
    check string "the submitted target is named" value (U.member key json |> U.to_string);
    check bool "the idle turn was not signalled" false (U.member "signalled" json |> U.to_bool)
  in
  check_target "request_id" (Random_id.uuid_v7 ());
  check_target "interrupt_token" (Random_id.uuid_v7 ())

(* A turn is in flight, so the route takes its success arm: the cancelled
   turn's response carries the actor like the two refusal arms do. The turn
   runs in its own sub-switch so failing it does not cancel the test fiber
   (the shape test_keeper_turn_interrupt.ml uses). *)
let test_cancelled_turn_response_carries_the_actor ~sw ~clock ~base_path ~state ~headers ~actor ~keeper =
  Masc.Keeper_registry.mark_turn_started ~turn_id:1 ~observation_token:(Masc.Keeper_turn_observation_token.fresh ()) ~base_path
    ~wake:Masc.Keeper_registry.Proactive_tick keeper;
  let registered, set_registered = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    try
      Eio.Switch.run (fun turn_sw ->
        Masc.Keeper_registry.set_turn_switch ~base_path keeper (Some turn_sw);
        Eio.Promise.resolve set_registered ();
        Eio.Time.sleep clock 10.0)
    with
    | Masc.Keeper_registry.Operator_interrupt -> ()
    | Eio.Cancel.Cancelled _ -> ());
  Eio.Promise.await registered;
  List.iter (fun extra ->
      let body = Printf.sprintf {|{"name":%S,%s}|} keeper extra in
      let refused =
        dispatch_post ~sw ~clock ~state ~headers ~path:"/api/v1/keepers/turn/interrupt" ~body in
      check int "invalid target cannot fall through to the current-turn command"
        400 (status_of_response refused))
    [ {|"requestId":"other"|}; {|"interrupt_toke":"typo"|};
      {|"request_id":"one","request_id":"two"|}; {|"name":"other"|} ];
  let body = Printf.sprintf {|{"name":%S}|} keeper in
  let response =
    dispatch_post ~sw ~clock ~state ~headers ~path:"/api/v1/keepers/turn/interrupt" ~body
  in
  check int "turn-interrupt POST succeeds" 200 (status_of_response response);
  let json = Yojson.Safe.from_string (body_of_response response) in
  check bool "the in-flight turn was signalled" true
    (U.member "signalled" json |> U.to_bool);
  check string "the response echoes the authenticated actor" actor
    (U.member "actor" json |> U.to_string)

let test_tool_approval_expected_workspace_admission ~sw ~clock ~base_path ~state ~headers ~actor:_ ~keeper:_ =
  let config = Mcp_server.workspace_config state in
  let base = Unix.realpath config.base_path in
  let root = Unix.realpath (Workspace.masc_dir config) in
  let expected base_path masc_root =
    `Assoc [ ("base_path", `String base_path); ("masc_root", `String masc_root) ]
  in
  let dispatch_with_id ~tool_call_id ~approval_id fields =
    let body =
      Yojson.Safe.to_string
        (`Assoc
           ([ ("name", `String "decision-canary")
            ; ("tool_call_id", `String tool_call_id)
            ; ("approval_id", `String approval_id)
            ; ("decision", `String "approve")
            ] @ fields))
    in
    dispatch_post ~sw ~clock ~state ~headers ~path:"/api/v1/keepers/tool-approval" ~body
  in
  let receipt ~call ~approval json =
    check string "Keeper in decision" "decision-canary" (U.member "keeper" json |> U.to_string);
    check string "tool call in decision" call (U.member "tool_call_id" json |> U.to_string);
    check string "approval in decision" approval (U.member "approval_id" json |> U.to_string);
    check string "submitted decision" "approve" (U.member "decision" json |> U.to_string);
    check bool "matched workspace" true
      (Yojson.Safe.equal (expected base root) (U.member "workspace" json))
  in
  let no_wait_id = Random_id.uuid_v7 () in
  let dispatch fields = dispatch_with_id ~tool_call_id:"call-actor-1"
    ~approval_id:no_wait_id fields in
  (* 1. Matching expected_workspace -> 200 OK *)
  let res_matching = dispatch [ ("expected_workspace", expected base root) ] in
  check int "matching workspace succeeds" 200 (status_of_response res_matching);
  receipt ~call:"call-actor-1" ~approval:no_wait_id (Yojson.Safe.from_string (body_of_response res_matching));

  (* 2. Foreign base_path -> 400 Bad Request ("workspace precondition failed") *)
  let res_foreign_base = dispatch [ ("expected_workspace", expected (base ^ "-foreign") root) ] in
  check int "foreign base fails" 400 (status_of_response res_foreign_base);
  check bool "foreign base error message" true
    (Astring.String.is_infix ~affix:"workspace precondition failed" (body_of_response res_foreign_base));

  (* 3. Foreign masc_root -> 400 Bad Request ("workspace precondition failed") *)
  let res_foreign_root = dispatch [ ("expected_workspace", expected base (root ^ "-foreign")) ] in
  check int "foreign root fails" 400 (status_of_response res_foreign_root);
  check bool "foreign root body" true
    (Astring.String.is_infix ~affix:"workspace precondition failed" (body_of_response res_foreign_root));

  (* 4. Duplicate expected_workspace -> 400 Bad Request ("invalid expected_workspace precondition") *)
  let res_duplicate =
    dispatch
      [ ("expected_workspace", expected base root)
      ; ("expected_workspace", expected base root) ]
  in
  check int "duplicate expected_workspace fails" 400 (status_of_response res_duplicate);
  check bool "duplicate body" true
    (Astring.String.is_infix ~affix:"invalid expected_workspace precondition" (body_of_response res_duplicate));

  (* 5. Foreign workspace check runs before keeper registry lookup *)
  let body_unregistered =
    Yojson.Safe.to_string
      (`Assoc
         [ ("name", `String "not-a-registered-keeper")
         ; ("tool_call_id", `String "call-actor-1")
         ; ("approval_id", `String no_wait_id)
         ; ("decision", `String "approve")
         ; ("expected_workspace", expected (base ^ "-foreign") root)
         ])
  in
  let res_unregistered =
    dispatch_post ~sw ~clock ~state ~headers ~path:"/api/v1/keepers/tool-approval" ~body:body_unregistered
  in
  check int "foreign workspace fails before keeper lookup" 400 (status_of_response res_unregistered);
  check bool "foreign workspace error precedes not found" true
    (Astring.String.is_infix ~affix:"workspace precondition failed" (body_of_response res_unregistered));

  (* 6. Seed a pending held wait: foreign rejection leaves it pending; matching settles it *)
  let registry = Keeper_tool_approval_registry.shared () in
  let held_call_id = "call-held-workspace-1" in
  let held_settled = ref false in
  Eio.Fiber.both
    (fun () ->
       match
         Keeper_tool_approval_registry.await registry ~clock ~on_registered:Fun.id
           ~approval_id:(Random_id.uuid_v7 ())
           ~tool_name:"Execute" ~args:"{}"
           ~question:"Run Execute?" ~because:"test held wait"
           ~keeper_name:"decision-canary" ~tool_call_id:held_call_id
           ~timeout_sec:5.0
       with
       | Keeper_tool_approval_registry.Answered Keeper_tool_approval_registry.Approve ->
           held_settled := true
       | _ -> ())
    (fun () ->
       let rec wait_pending attempts =
         if List.exists (fun (w : Keeper_tool_approval_registry.pending) ->
             String.equal w.tool_call_id held_call_id) (Keeper_tool_approval_registry.pending registry)
         then ()
         else if attempts > 0 then begin
           Eio.Time.sleep clock 0.005;
           wait_pending (attempts - 1)
         end else Alcotest.fail "held call was not registered in pending list"
       in
       wait_pending 200;
       let pending = Keeper_tool_approval_registry.pending registry
         |> List.find (fun (p : Keeper_tool_approval_registry.pending) ->
              p.keeper_name = "decision-canary" && p.tool_call_id = held_call_id) in
       List.iter (fun field ->
         let ambiguous = dispatch_with_id ~tool_call_id:held_call_id
           ~approval_id:pending.approval_id [field] in
         check int "ambiguous answer refused" 400 (status_of_response ambiguous);
         check bool "the original wait remains" true
           (List.exists (fun (w : Keeper_tool_approval_registry.pending) ->
             String.equal w.approval_id pending.approval_id) (Keeper_tool_approval_registry.pending registry)))
         ["decision", `String "deny"; "tool_call_id", `String "replacement";
          "name", `String "different"; "approval_id", `String "replacement"];
       let other_call = " " ^ held_call_id in
       let other = dispatch_with_id ~tool_call_id:other_call ~approval_id:pending.approval_id [] in
       check int "lookup completed for a different call" 200 (status_of_response other);
       let detail = Yojson.Safe.from_string (body_of_response other) in
       check string "call ID was not rewritten" other_call (U.member "tool_call_id" detail |> U.to_string);
       check bool "the other call did not settle this one" false (U.member "settled" detail |> U.to_bool);
       check bool "no late decision was stored" false (U.member "remembered" detail |> U.to_bool);
       (* Foreign workspace dispatch rejects and preserves the pending wait *)
       let res_held_foreign =
         dispatch_with_id ~tool_call_id:held_call_id
           ~approval_id:pending.approval_id
           [ ("expected_workspace", expected (base ^ "-foreign") root) ]
       in
       check int "foreign workspace on held wait fails with 400" 400 (status_of_response res_held_foreign);
       check bool "held wait still pending after foreign refusal" true
         (List.exists (fun (w : Keeper_tool_approval_registry.pending) ->
             String.equal w.tool_call_id held_call_id) (Keeper_tool_approval_registry.pending registry));
       check bool "held wait not yet settled" false !held_settled;
       (* Matching workspace dispatch succeeds and settles the pending wait *)
       let res_held_matching =
         dispatch_with_id ~tool_call_id:held_call_id
           ~approval_id:pending.approval_id
           [ ("expected_workspace", expected base root) ]
       in
       check int "matching workspace on held wait succeeds" 200 (status_of_response res_held_matching);
       let held_json = Yojson.Safe.from_string (body_of_response res_held_matching) in
       receipt ~call:held_call_id ~approval:pending.approval_id held_json;
       check bool "response settled is true" true (U.member "settled" held_json |> U.to_bool);
       check bool "response remembered is false" false (U.member "remembered" held_json |> U.to_bool));
  check bool "fiber observed approval" true !held_settled;

  (* 7. Seed a timed-out ask: foreign rejection leaves it unconsumed; matching consumes and remembers it *)
  let late_store = Keeper_late_approval.shared () in
  let late_call_id = "call-late-workspace-1" in
  let late_approval_id = Random_id.uuid_v7 () in
  Keeper_late_approval.note_timed_out late_store ~base_path
    ~keeper_name:"decision-canary" ~tool_call_id:late_call_id
    ~approval_id:late_approval_id
    ~tool_name:"Execute" ~args:(`Assoc []) ();
  (* Foreign workspace dispatch rejects and leaves the late ask unconsumed *)
  let res_late_foreign =
    dispatch_with_id ~tool_call_id:late_call_id
      ~approval_id:late_approval_id
      [ ("expected_workspace", expected (base ^ "-foreign") root) ]
  in
  check int "foreign workspace on late ask fails with 400" 400 (status_of_response res_late_foreign);
  (* Matching workspace dispatch succeeds and remembers the late answer *)
  let res_late_matching =
    dispatch_with_id ~tool_call_id:late_call_id
      ~approval_id:late_approval_id
      [ ("expected_workspace", expected base root) ]
  in
  check int "matching workspace on late ask succeeds" 200 (status_of_response res_late_matching);
  let late_json = Yojson.Safe.from_string (body_of_response res_late_matching) in
  receipt ~call:late_call_id ~approval:late_approval_id late_json;
  check bool "late answer settled is false" false (U.member "settled" late_json |> U.to_bool);
  check bool "late answer remembered is true" true (U.member "remembered" late_json |> U.to_bool);
  (* A subsequent dispatch cannot reuse the consumed late answer *)
  let res_late_reused =
    dispatch_with_id ~tool_call_id:late_call_id
      ~approval_id:late_approval_id
      [ ("expected_workspace", expected base root) ]
  in
  check int "subsequent dispatch succeeds with 200" 200 (status_of_response res_late_reused);
  let reused_json = Yojson.Safe.from_string (body_of_response res_late_reused) in
  check bool "reused answer is not remembered" false (U.member "remembered" reused_json |> U.to_bool)

let test_review_refusals_preserve_the_exact_wait
    ~sw ~clock ~base_path ~state ~headers ~actor:_ ~keeper =
  let module Registry = Keeper_tool_approval_registry in
  let registry = Registry.shared () in
  let approval_id = Random_id.uuid_v7 () in
  let tool_call_id = "review-held" in
  let registered, ready = Eio.Promise.create () in
  let authority = ref Registry.Unauthorized in
  let reply decision =
    let body = Yojson.Safe.to_string
        (`Assoc [ "name", `String keeper; "tool_call_id", `String tool_call_id;
                  "approval_id", `String approval_id; "decision", `String decision ]) in
    let response = dispatch_post ~sw ~clock ~state ~headers
        ~path:"/api/v1/keepers/tool-approval" ~body in
    status_of_response response, Yojson.Safe.from_string (body_of_response response)
  in
  let refused decision status code =
    let observed, json = reply decision in
    check int "review refusal" status observed;
    check string "machine-readable refusal" code (U.member "code" json |> U.to_string);
    check bool "no settlement receipt" true (U.member "settled" json = `Null);
    check bool "no late receipt" true (U.member "remembered" json = `Null);
    check bool "the original question remains open" true
      (Registry.pending ~base_path registry
       |> List.exists (fun (p : Registry.pending) -> String.equal p.approval_id approval_id))
  in
  Eio.Fiber.both
    (fun () ->
       let outcome, reviewer = Registry.await_reviewed ~base_path registry ~clock
           ~check_reviewer:(fun _ -> !authority) ~on_registered:(fun () -> Eio.Promise.resolve ready ())
           ~keeper_name:keeper ~tool_call_id ~approval_id ~tool_name:"write" ~args:"{}"
           ~question:"Write?" ~because:"human approval" ~timeout_sec:5.0 in
       check bool "only the authorized decision arrived" true
         (outcome = Registry.Answered Registry.Approve && Option.is_some reviewer))
    (fun () ->
       Eio.Promise.await registered;
       refused "deny" 403 "tool_approval_reviewer_unauthorized";
       authority := Registry.Verification_pending Registry.Authority_snapshot;
       refused "approve" 503 "tool_approval_review_pending";
       authority := Registry.Authorized;
       let accepted, receipt = reply "approve" in
       check int "retry succeeded" 200 accepted;
       check bool "retry settled the original wait" true (U.member "settled" receipt |> U.to_bool);
       let duplicate, receipt = reply "deny" in
       check int "closed question still returns a receipt" 200 duplicate;
       check bool "already decided" false (U.member "settled" receipt |> U.to_bool);
       check bool "not a timed out call" false (U.member "remembered" receipt |> U.to_bool))

let test_published_tool_approval_is_already_registered
    ~sw ~clock ~base_path ~state ~headers ~actor:_ ~keeper =
  let module Registry = Keeper_tool_approval_registry in
  let registry = Registry.shared () in
  let requests = ref [] in
  let events = ref [] in
  let pending_at_publication = ref [] in
  let responses = ref [] in
  let config = Mcp_server.workspace_config state in
  let gate =
    Keeper_tool_approval_gate.create ~occurrence_for:(Fun.const None) ~origin:Keeper_tool_approval_gate.Non_slack ~registry
      ~late_approvals:(Keeper_late_approval.create ())
      ~publish:(fun event ->
        events := event :: !events;
        match event with
        | Keeper_chat_events.Tool_approval_requested _ ->
            let request = Keeper_chat_event_log.keeper_chat_event_to_json event in
            requests := request :: !requests;
            pending_at_publication := Registry.pending registry;
            let body = Yojson.Safe.to_string (`Assoc
              [ "name", `String keeper;
                "tool_call_id", U.member "tool_call_id" request;
                "approval_id", U.member "approval_id" request;
                "decision", `String "approve";
                "expected_workspace", `Assoc
                  [ "base_path", `String (Unix.realpath base_path);
                    "masc_root", `String (Unix.realpath (Workspace.masc_dir config)) ] ]) in
            responses := dispatch_post ~sw ~clock ~state ~headers
              ~path:"/api/v1/keepers/tool-approval" ~body :: !responses
        | _ -> ())
      ~redact_text:Fun.id ~clock ~base_path ~keeper_name:keeper ~timeout_sec:(fun () -> Some 0.05)
  in
  let invocation = Agent_core.Tool_contract.Invocation.create
    ~tool_use_id:"publication-call" ~turn:1
    ~schedule:{ planned_index = 0; batch_index = 0; batch_size = 1;
                execution_mode = Agent_core.Tool_contract.Serial }
    ~completion:Agent_core.Tool_contract.Continue_after_success in
  let answer = gate.tool_approval
    { Agent_core.Hooks.invocation; tool_name = "Edit";
      input = `Assoc [ "file_path", `String "publication.ml" ];
      prompt = { question = "Edit this file?"; because = "registration fixture" } } in
  check int "one question was actually published" 1 (List.length !requests);
  check int "the published question received one authenticated response" 1 (List.length !responses);
  let request = List.hd !requests in
  let approval_id = U.member "approval_id" request |> U.to_string in
  let tool_call_id = U.member "tool_call_id" request |> U.to_string in
  let response = List.hd !responses in
  let json = Yojson.Safe.from_string (body_of_response response) in
  Printf.eprintf "publication witness: pending=%d response=%s approved=%b\n%!"
    (List.length !pending_at_publication) (Yojson.Safe.to_string json)
    (answer = Agent_core.Hooks.Approved);
  check int "the real authenticated route responds" 200 (status_of_response response);
  check bool "the published exact approval accepts an immediate authenticated POST" true
    (U.member "settled" json |> U.to_bool);
  check bool "the immediate answer is live, not remembered" false
    (U.member "remembered" json |> U.to_bool);
  check bool "the exact waiter exists when its question becomes visible" true
    (List.exists (fun (row : Registry.pending) ->
       row.keeper_name = keeper && row.tool_call_id = tool_call_id
       && row.approval_id = approval_id) !pending_at_publication);
  check bool "the gate receives that approval" true (answer = Agent_core.Hooks.Approved);
  let encoded = List.rev !events |> List.map Keeper_chat_event_log.keeper_chat_event_to_json in
  check (list string) "the request is followed by its settlement"
    ["tool_approval_requested"; "tool_approval_settled"]
    (List.map (fun event -> U.member "type" event |> U.to_string) encoded);
  check (list string) "both events retain the actual question identity"
    [approval_id; approval_id]
    (List.map (fun event -> U.member "approval_id" event |> U.to_string) encoded)

let test_tool_approval_cannot_answer_a_replacement
    ~sw ~clock ~base_path ~state ~headers ~actor:_ ~keeper =
  let module Registry = Keeper_tool_approval_registry in
  let registry = Registry.shared () in
  let requests = ref [] in
  let gate =
    Keeper_tool_approval_gate.create ~occurrence_for:(Fun.const None) ~origin:Keeper_tool_approval_gate.Non_slack ~registry
      ~late_approvals:(Keeper_late_approval.create ())
      ~publish:(fun event ->
        match event with
        | Keeper_chat_events.Tool_approval_requested _ ->
            requests := Keeper_chat_event_log.keeper_chat_event_to_json event :: !requests
        | _ -> ())
      ~redact_text:Fun.id ~clock ~base_path ~keeper_name:keeper ~timeout_sec:(fun () -> Some 5.0)
  in
  let call_id = "recycled-call" in
  let ask file =
    let invocation =
      Agent_core.Tool_contract.Invocation.create ~tool_use_id:call_id ~turn:1
        ~schedule:{ planned_index = 0; batch_index = 0; batch_size = 1;
                    execution_mode = Agent_core.Tool_contract.Serial }
        ~completion:Agent_core.Tool_contract.Continue_after_success
    in
    gate.tool_approval
      { Agent_core.Hooks.invocation; tool_name = "Edit";
        input = `Assoc [ "file_path", `String file ];
        prompt = { question = "Edit this file?"; because = "identity fixture" } }
  in
  let wait_for file =
    let args = Yojson.Safe.to_string (`Assoc [ "file_path", `String file ]) in
    let rec wait () =
      if List.exists
          (fun (row : Registry.pending) ->
            row.keeper_name = keeper && row.tool_call_id = call_id && row.args = args)
          (Registry.pending registry)
      then ()
      else (Eio.Fiber.yield (); wait ())
    in
    wait ();
    match !requests with
    | request :: _ -> request
    | [] -> fail "a registered wait must have published its question"
  in
  let config = Mcp_server.workspace_config state in
  let post request decision =
    let body = Yojson.Safe.to_string
      (`Assoc
        [ "name", `String keeper;
          "tool_call_id", U.member "tool_call_id" request;
          "approval_id", U.member "approval_id" request;
          "decision", `String decision;
          "expected_workspace", `Assoc
            [ "base_path", `String (Unix.realpath base_path);
              "masc_root", `String (Unix.realpath (Workspace.masc_dir config)) ] ])
    in
    let response = dispatch_post ~sw ~clock ~state ~headers
      ~path:"/api/v1/keepers/tool-approval" ~body in
    check int "decision response" 200 (status_of_response response);
    Yojson.Safe.from_string (body_of_response response)
  in
  let first, second = Eio.Fiber.pair
    (fun () -> ask "first.ml")
    (fun () ->
      let presented = wait_for "first.ml" in
      Eio.Fiber.pair
        (fun () -> ask "replacement.ml")
        (fun () ->
          let replacement = wait_for "replacement.ml" in
          List.iter (fun decision ->
            let stale = post presented decision in
            check bool "stale decision cannot settle the replacement" false
              (U.member "settled" stale |> U.to_bool);
            check bool "displacement cannot remember an approval" false
              (U.member "remembered" stale |> U.to_bool)) [ "approve"; "deny" ];
          let current = post replacement "approve" in
          check bool "the replacement's own decision settles it" true
            (U.member "settled" current |> U.to_bool))
      |> fst)
  in
  check bool "the displaced call is denied" true
    (first = Agent_core.Hooks.Denied);
  check bool "only its own answer approves the replacement" true
    (second = Agent_core.Hooks.Approved)

let () =
  run "keeper_decision_actor_log"
    [ ( "decision actor"
      , [ test_case "MCP input is private, scoped and single-use" `Quick
            (fun () -> with_decision_fixture test_connector_input)
        ; test_case "ask-answer records the token owner, not the body's claim" `Quick
            (fun () ->
               with_actor_test_setup test_ask_answer_records_the_token_owner)
        ; test_case "tool-approval stamps the token owner" `Quick
            (fun () -> with_actor_test_setup test_tool_approval_stamps_the_token_owner)
        ; test_case "tool-approval validates expected workspace admission" `Quick
            (fun () ->
               with_actor_test_setup test_tool_approval_expected_workspace_admission)
        ; test_case "review refusals preserve the exact wait for its reviewer" `Quick
            (fun () -> with_actor_test_setup test_review_refusals_preserve_the_exact_wait)
        ; test_case "a presented approval cannot answer its replacement" `Quick
            (fun () ->
               with_actor_test_setup test_tool_approval_cannot_answer_a_replacement)
        ; test_case "a targeted interrupt binds keeper, actor and exact turn" `Quick
            (fun () -> with_actor_test_setup test_targeted_interrupt)
        ; test_case "turn-interrupt stamps the token owner" `Quick
            (fun () -> with_actor_test_setup test_interrupt_stamps_the_token_owner)
        ; test_case "a cancelled turn's response carries the actor" `Quick
            (fun () ->
               with_actor_test_setup test_cancelled_turn_response_carries_the_actor)
        ; test_case "a published tool approval is already registered" `Quick
            (fun () ->
               with_actor_test_setup test_published_tool_approval_is_already_registered)
        ] )
    ]
