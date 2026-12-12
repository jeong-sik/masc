(* Exercise artifact routes through the production H2 connection runner and
   compare their observable contract with the H1 router. *)
open Alcotest
module Http = Masc.Http_server_eio

type reply = { status : int; headers : (string * string) list; body : string }
type transport = H1 | H2
type gateway =
  { client : H2_eio.Client.t
  ; router : Http.Router.t
  ; state : Masc.Mcp_server.server_state
  ; authority : Server_request_authority.authority
  ; mutable next_stream : int
  }

let member = Yojson.Safe.Util.member
let json reply = Yojson.Safe.from_string reply.body
let field_string name value = member name value |> Yojson.Safe.Util.to_string
let field_int name value = member name value |> Yojson.Safe.Util.to_int
let header name reply =
  List.find_map (fun (key, value) ->
    if String.equal (String.lowercase_ascii key) (String.lowercase_ascii name)
    then Some value else None) reply.headers
(* A field may be sent on several lines (Vary carries Accept-Encoding from the
   body encoder and Origin from the CORS admission), so every line counts. *)
let header_has_token name token reply =
  List.exists (fun (key, value) ->
    String.equal (String.lowercase_ascii key) (String.lowercase_ascii name)
    && List.exists (fun part -> String.equal (String.lowercase_ascii (String.trim part)) token)
         (String.split_on_char ',' value)) reply.headers
let check_status label expected reply = check int label expected reply.status
let check_code label expected reply = check string label expected (field_string "code" (json reply))
let check_json label expected actual =
  check string label (Yojson.Safe.to_string expected) (Yojson.Safe.to_string actual)

let rec remove_tree path = match (Unix.lstat path).Unix.st_kind with
  | Unix.S_DIR ->
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Unix.rmdir path
  | Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> Unix.unlink path

let with_gateway ?resources run =
  let base_path = Filename.temp_dir "h2-artifacts-" "" |> Unix.realpath in
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  let previous_startup = Masc.Server_startup_state.snapshot () in
  let previous_fs = Fs_compat.get_fs_opt () in
  Fun.protect ~finally:(fun () ->
    Server_auth.For_testing.restore_server_state previous_state;
    Masc.Server_startup_state.For_testing.restore previous_startup;
    (match previous_fs with Some fs -> Fs_compat.set_fs fs | None -> Fs_compat.clear_fs ());
    remove_tree base_path) (fun () ->
    Eio_main.run (fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 40.0 (fun () ->
        Eio.Switch.run (fun sw ->
          Eio_context.with_test_env ~sw ~net:(Eio.Stdenv.net env)
            ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env) (fun () ->
              Masc_test_rbac_fixture.with_fixture ~base_path (fun fx ->
                let state = Masc.Mcp_server.For_testing.create_state ~base_path in
                ignore (Masc.Workspace.init (Masc.Mcp_server.workspace_config state) ~agent_name:None);
                let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
                let player = Masc_test_rbac_fixture.player_credential_headers fx.player_credential in
                let admin =
                  Masc_test_rbac_fixture.admin_headers
                    ~origin:"http://localhost:8935"
                    ~unsafe:true
                    fx
                in
                let admin_actor = Masc_test_rbac_fixture.admin_actor fx in
                Server_auth.publish_server_state state;
                (match Masc.Server_startup_state.mark_state_ready () with
                 | Ok () -> () | Error error -> fail (Masc.Server_startup_state.state_ready_error_to_string error));
                let trust_policy = match Server_request_authority.make_trust_policy
                  ~bind_host:"localhost" ~bind_port:8935 ~https_port:None ~explicit_base_url:None with
                  | Ok policy -> policy
                  | Error error -> fail (Server_request_authority.trust_policy_error_to_string error) in
                let authority = match Server_request_authority.of_host_port ~host:"localhost" ~port:8935 with
                  | Ok value -> value | Error `Malformed -> fail "invalid test authority" in
                let router = Http.Router.create ()
                  |> Server_routes_http_routes_frontend.add_routes
                  |> Server_routes_http_routes_artifacts.add_routes
                  |> Server_routes_http_routes_published_artifacts.add_routes
                  |> Server_routes_http_routes_verification.add_routes
                  |> Server_routes_http_routes_dashboard.add_routes ~sw ~clock:(Eio.Stdenv.clock env) in
                let handler = Server_h2_gateway.make_request_handler ~routes:router ~trust_policy in
                let server_flow, client_flow = Eio_unix.Net.socketpair_stream ~sw () in
                let server = Eio.Fiber.fork_promise ~sw (fun () ->
                  Eio.Switch.run (fun conn_sw ->
                    Server_bootstrap_http.serve_h2_connection ~clock:(Eio.Stdenv.clock env) ?resources ~sw:conn_sw
                      ~h2_request_handler:handler ~h2_error_handler:(Server_h2_gateway.make_error_handler ())
                      (`Tcp (Eio.Net.Ipaddr.V4.loopback, 54321)) server_flow)) in
                let closing = ref false in
                let client = H2_eio.Client.create_connection ~sw
                  ~error_handler:(fun _ -> if not !closing then fail "H2 connection failed") client_flow in
                let gateway = { client; router; state; authority; next_stream = 1 } in
                Fun.protect ~finally:(fun () -> closing := true; Eio.Flow.shutdown client_flow `All) (fun () ->
                  run ~base_path ~worker ~player ~admin ~admin_actor gateway);
                Eio.Promise.await_exn server))))))

let merge_auth_headers ~auth ~headers =
  let has_origin =
    List.exists
      (fun (k, _) -> String.equal (String.lowercase_ascii k) "origin")
      headers
  in
  let filtered_auth =
    if has_origin
    then List.filter (fun (k, _) -> not (String.equal (String.lowercase_ascii k) "origin")) auth
    else auth
  in
  filtered_auth @ headers

let invalid_auth = [ "authorization", "Bearer invalid" ]
let split_h1 wire =
  let rec boundary at =
    if at + 4 > String.length wire then failf "no H1 response boundary: %S" wire
    else if String.sub wire at 4 = "\r\n\r\n" then at else boundary (at + 1) in
  let at = boundary 0 in
  let lines = String.sub wire 0 at |> String.split_on_char '\n' |> List.map String.trim in
  let status = match lines with
    | first :: _ -> (match String.split_on_char ' ' first with _ :: code :: _ -> int_of_string code | _ -> fail "bad H1 status")
    | [] -> fail "missing H1 status" in
  let headers = List.filter_map (fun line -> match String.index_opt line ':' with
    | None -> None
    | Some n -> Some (String.sub line 0 n, String.trim (String.sub line (n + 1) (String.length line - n - 1)))) lines in
  { status; headers; body = String.sub wire (at + 4) (String.length wire - at - 4) }

let h1_request gateway ~meth ~path ~headers ~body =
  let output = Buffer.create 2048 in
  let connection = Httpun.Server_connection.create (fun reqd ->
    let request = Httpun.Reqd.request reqd in
    let reqd = Masc.Http_reqd.of_httpun reqd in
    Server_request_authority.with_current gateway.authority (fun () ->
      Server_workspace_precondition.guard ~path:(Http.Request.path request) request reqd
        ~admitted:(fun () -> match request.Httpun.Request.meth with
          | `OPTIONS -> Server_routes_http_runtime.options_handler request reqd
          | _ -> Http.Router.dispatch gateway.router request reqd))) in
  let fields = List.map (fun (key, value) -> key ^ ": " ^ value ^ "\r\n") headers |> String.concat "" in
  let head = Printf.sprintf "%s %s HTTP/1.1\r\nHost: localhost:8935\r\n%sContent-Length: %d\r\n\r\n"
    (Httpun.Method.to_string meth) path fields (String.length body) in
  let bytes = Bigstringaf.of_string ~off:0 ~len:(String.length head) head in
  ignore (Httpun.Server_connection.read connection bytes ~off:0 ~len:(Bigstringaf.length bytes));
  (* Deliver body bytes after dispatch has returned and its authority binding
     has ended, matching the actual asynchronous HTTP/1 callback boundary. *)
  let bytes = Bigstringaf.of_string ~off:0 ~len:(String.length body) body in
  ignore (Httpun.Server_connection.read_eof connection bytes ~off:0 ~len:(Bigstringaf.length bytes));
  let rec drain () = match Httpun.Server_connection.next_write_operation connection with
    | `Write iovecs ->
      let n = List.fold_left (fun n (iov : Bigstringaf.t Httpun.IOVec.t) ->
        Buffer.add_string output (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len); n + iov.len) 0 iovecs in
      Httpun.Server_connection.report_write_result connection (`Ok n); drain ()
    | `Yield when Buffer.length output = 0 ->
      let ready, resolve = Eio.Promise.create () in
      Httpun.Server_connection.yield_writer connection (fun () -> Eio.Promise.resolve resolve ());
      Eio.Promise.await ready; drain ()
    | `Yield | `Close _ -> () in
  drain (); split_h1 (Buffer.contents output)

let h2_request gateway ~meth ~path ~headers ~body =
  gateway.next_stream <- gateway.next_stream + 2;
  let result, resolve = Eio.Promise.create () in
  let request = H2.Request.create ~scheme:"http" meth path
    ~headers:(H2.Headers.of_list ((":authority", "localhost:8935") :: headers)) in
  let writer = H2_eio.Client.request gateway.client ~flush_headers_immediately:true request
    ~error_handler:(fun _ -> if not (Eio.Promise.is_resolved result) then Eio.Promise.resolve resolve (Error ()))
    ~response_handler:(fun response reader ->
      let bytes = Buffer.create 1024 in
      let rec read () = H2.Body.Reader.schedule_read reader
        ~on_eof:(fun () -> if not (Eio.Promise.is_resolved result) then
          Eio.Promise.resolve resolve (Ok { status = H2.Status.to_code response.status;
            headers = H2.Headers.to_list response.headers; body = Buffer.contents bytes }))
        ~on_read:(fun chunk ~off ~len ->
          Buffer.add_string bytes (Bigstringaf.substring chunk ~off ~len); read ()) in
      read ()) in
  H2.Body.Writer.write_string writer body;
  (* A close before the flush settles can discard queued DATA when a body
     crosses the initial HTTP/2 flow-control window. *)
  H2.Body.Writer.flush writer (fun _ -> H2.Body.Writer.close writer);
  match Eio.Promise.await result with Ok reply -> reply | Error () -> fail "H2 stream failed"

let request transport gateway ?(auth = []) ?(headers = []) ?(meth = `GET) ?(body = "") path =
  let headers = merge_auth_headers ~auth ~headers in
  match transport with
  | H1 -> h1_request gateway ~meth ~path ~headers ~body
  | H2 -> h2_request gateway ~meth ~path ~headers ~body

let both gateway ?auth ?headers ?meth ?body path =
  request H1 gateway ?auth ?headers ?meth ?body path,
  request H2 gateway ?auth ?headers ?meth ?body path
let pair_status label expected (h1, h2) =
  check_status (label ^ " H1") expected h1; check_status (label ^ " H2") expected h2
let pair_code label expected (h1, h2) =
  check_code (label ^ " H1") expected h1; check_code (label ^ " H2") expected h2
let body fields = Yojson.Safe.to_string (`Assoc fields)
let publication_body ?id ?revision content = body
  ((match id, revision with None, None -> [] | Some id, Some revision ->
    ["id", `String id; "expected_revision", `Int revision] | _ -> fail "bad revision fixture") @
   ["title", `String "H2 document"; "summary", `String "shared fixture";
    "format", `String "markdown"; "content", `String content])
let list = "/api/v1/published-artifacts"
let checks = "/api/v1/published-artifact-checks"
let shares = "/api/v1/published-artifact-shares"

let test_schedule_workspace_read_h1_h2 () =
  with_gateway (fun ~base_path ~worker:_ ~player:_ ~admin ~admin_actor:_ gateway ->
    let root = Filename.concat base_path ".masc" in
    let endpoint = "/api/v1/dashboard/scheduled-automation" in
    let query base root = "?expected_base_path=" ^ Uri.pct_encode base
      ^ "&expected_masc_root=" ^ Uri.pct_encode root in
    let failures = endpoint ^ "/failures" in
    pair_status "anonymous schedule failures" 401 (both gateway failures);
    pair_status "foreign schedule failures" 409
      (both gateway ~auth:admin (failures ^ query "/foreign-workspace" root));
    let inbox = both gateway ~auth:admin (failures ^ query base_path root) in
    pair_status "matching schedule failures" 200 inbox;
    List.iter (fun reply ->
      check (option string) "failure read attests its workspace"
        (Some "matched-v1") (header "x-masc-workspace-read" reply);
      check string "inbox schema" "masc.dashboard.schedule_failures.v1"
        (field_string "schema" (json reply));
      check_json "no failures in new workspace" (`List []) (member "requests" (json reply)))
      [fst inbox; snd inbox];
    let matched = both gateway ~auth:admin (endpoint ^ query base_path root) in
    pair_status "matching schedule workspace" 200 matched;
    List.iter (fun reply ->
      check (option string) "schedule read attests its workspace"
        (Some "matched-v1") (header "x-masc-workspace-read" reply))
      [fst matched; snd matched];
    pair_status "foreign schedule workspace" 409
      (both gateway ~auth:admin (endpoint ^ query "/foreign-workspace" root));
    pair_status "partial schedule workspace" 400
      (both gateway ~auth:admin
         (endpoint ^ "?expected_base_path=" ^ Uri.pct_encode base_path)))

let test_goal_planning_workspace_read_h1_h2 () =
  with_gateway (fun ~base_path ~worker:_ ~player:_ ~admin ~admin_actor:_ gateway ->
    let config = Masc.Workspace.default_config base_path in
    let goal, _, _ = match Goal_store.upsert_goal_with_events ~actor:(Goal_event_row.Person "test") config
      ~title:"Workspace-bound planning" ~measure:(Goal_measure_fixture.done_when "1") ~procedure:"proof" () with
      | Ok goal -> goal | Error error -> fail (Goal_store.write_error_to_string error) in
    let root = Filename.concat base_path ".masc" in
    let endpoint =
      "/graphql?query="
      ^ Uri.pct_encode "{planning{... on PlanningSnapshot{goals{goalId}}}}"
    in
    let query base root = "&expected_base_path=" ^ Uri.pct_encode base
      ^ "&expected_masc_root=" ^ Uri.pct_encode root in
    let bound_h1, bound_h2 = both gateway ~auth:admin (endpoint ^ query base_path root) in
    pair_status "matching planning workspace" 200 (bound_h1, bound_h2);
    List.iter (fun reply ->
      let receipts = List.filter_map (fun (key, value) ->
        if String.equal (String.lowercase_ascii key) "x-masc-workspace-read"
        then Some value else None) reply.headers in
      check (Alcotest.list string) "exactly one workspace admission receipt" ["matched-v1"] receipts;
      match json reply |> member "data" |> member "planning" |> member "goals" with
      | `List goals ->
        check bool "planning includes the workspace's Goal" true
          (List.exists (fun item -> member "goalId" item = `String goal.id) goals)
      | _ -> fail "planning response did not contain the Goal list") [bound_h1; bound_h2];
    let unbound_h1, unbound_h2 = both gateway ~auth:admin endpoint in
    pair_status "unbound planning" 200 (unbound_h1, unbound_h2);
    List.iter (fun reply ->
      check (option string) "unbound read has no admission receipt" None
        (header "x-masc-workspace-read" reply)) [unbound_h1; unbound_h2];
    let wrong = both gateway ~auth:admin (endpoint ^ query base_path (root ^ "-other")) in
    pair_status "foreign planning workspace" 409 wrong;
    pair_code "foreign planning workspace" "workspace_precondition_failed" wrong;
    let incomplete = both gateway ~auth:admin
      (endpoint ^ "&expected_base_path=" ^ Uri.pct_encode base_path) in
    pair_status "partial planning workspace" 400 incomplete;
    pair_code "partial planning workspace" "invalid_workspace_precondition" incomplete;
    let duplicate = both gateway ~auth:admin
      (endpoint ^ query base_path root ^ "&expected_base_path=" ^ Uri.pct_encode base_path) in
    pair_status "duplicate planning workspace" 400 duplicate;
    pair_code "duplicate planning workspace" "invalid_workspace_precondition" duplicate)

let test_goal_candle_access_and_fresh_read () =
  with_gateway (fun ~base_path ~worker ~player:_ ~admin ~admin_actor:_ gateway ->
    let root = Filename.concat base_path ".masc" in
    let path = "/api/v1/dashboard/goals/candle?goal_id=goal-1&expected_base_path="
      ^ Uri.pct_encode base_path ^ "&expected_masc_root=" ^ Uri.pct_encode root in
    pair_status "anonymous Candle" 401 (both gateway path);
    pair_status "worker Candle" 403 (both gateway ~auth:worker path);
    pair_status "unbound Candle" 400
      (both gateway ~auth:admin "/api/v1/dashboard/goals/candle?goal_id=goal-1");
    let wrong = "/api/v1/dashboard/goals/candle?goal_id=goal-1&expected_base_path="
      ^ Uri.pct_encode base_path ^ "&expected_masc_root=" ^ Uri.pct_encode (root ^ "-other") in
    pair_status "wrong workspace Candle" 409 (both gateway ~auth:admin wrong);
    let first_h1, first_h2 = both gateway ~auth:admin path in
    List.iter (fun reply ->
      check_status "admin Candle" 200 reply;
      check (option string) "workspace admission receipt" (Some "matched-v1") (header "x-masc-workspace-read" reply);
      check (option string) "Candle is never cached" (Some "private, no-store") (header "cache-control" reply);
      check bool "runtime instance is attached" true (Option.is_some (header "x-masc-runtime-instance-id" reply));
      check bool "execution epoch is attached" true (Option.is_some (header "x-masc-execution-publication-epoch" reply));
      check string "exact requested Goal" "goal-1" (field_string "goal_id" (json reply));
      check string "execution is not inferred" "not_observed" (member "execution" (json reply) |> field_string "state"))
      [first_h1; first_h2];
    check_json "same Goal observation over H1 and H2" (json first_h1) (json first_h2);
    check (option string) "same server instance over both transports"
      (header "x-masc-runtime-instance-id" first_h1) (header "x-masc-runtime-instance-id" first_h2);
    check (option string) "same execution epoch over both transports"
      (header "x-masc-execution-publication-epoch" first_h1) (header "x-masc-execution-publication-epoch" first_h2);
    let ledger = Filename.concat root "candle-ledger.jsonl" in
    Out_channel.with_open_bin ledger (fun channel -> Out_channel.output_string channel "{\"broken\":true}\n");
    let after_h1, after_h2 = both gateway ~auth:admin ~headers:["if-none-match", "*"] path in
    List.iter (fun reply ->
      check_status "fresh read after ledger corruption" 200 reply;
      check string "corrupt ledger is unavailable" "unavailable" (member "ledger" (json reply) |> field_string "state");
      check string "corrupt row reason" "invalid_row" (member "ledger" (json reply) |> field_string "reason"))
      [after_h1; after_h2])

let test_goal_confirmation_h1_h2 () =
  with_gateway (fun ~base_path ~worker ~player ~admin ~admin_actor gateway ->
    (* The process may have its own Candle config outside this test workspace.
       An empty existing config directory makes this fixture deterministically Off. *)
    Masc_test_deps.with_process_env "MASC_CONFIG_DIR" (Some base_path) @@ fun () ->
    let config = Masc.Workspace.default_config base_path in
    let goal, _, _ = match Goal_store.upsert_goal_with_events ~actor:(Goal_event_row.Person "test") config
      ~title:"Transport parity" ~measure:(Goal_measure_fixture.done_when "1") ~procedure:"proof" () with
      | Ok goal -> goal | Error error -> fail (Goal_store.write_error_to_string error) in
    let ctx : Masc.Tool_workspace.context = {config; agent_name = "planner"} in
    (match Masc_test_deps.dispatch_workspace_as_person ctx ~name:"masc_goal_transition"
      ~args:(`Assoc ["goal_id", `String goal.id; "action", `String "request_complete"]) with
     | Some result when Tool_result.is_success result -> ()
     | Some result -> fail (Tool_result.message result)
     | None -> fail "goal transition route missing");
    let request_id, criterion = match Goal_verification.get_record_authoritative config ~goal_id:goal.id with
      | Ok (Some {completion = Goal_verification.Proof_pending pending; _}) ->
        pending.request_id, pending.criterion
      | _ -> fail "missing pending proof" in
    let proof = Masc.Workspace_goals.commit_verifier_decision
      ~tool_name:"goal_verifier_commit" ~start_time:(Tool_timing.start ()) config
      ~goal_id:goal.id ~request_id ~criterion
      ~verification_run_id:"transport-test-run" ~decision:Masc.Workspace_goals.Proof_proven
      ~evidence:"proof for both HTTP transports" in
    if not (Tool_result.is_success proof) then fail (Tool_result.message proof);
    let root = Filename.concat base_path ".masc" in
    let path = "/api/v1/goals/confirmation?goal_id=" ^ Uri.pct_encode goal.id
      ^ "&expected_base_path=" ^ Uri.pct_encode base_path
      ^ "&expected_masc_root=" ^ Uri.pct_encode root in
    let endpoint = "/api/v1/goals/confirmation" in
    List.iter (fun (label, auth, expected) ->
      pair_status (label ^ " GET") expected (both gateway ~auth path);
      pair_status (label ^ " POST") expected (both gateway ~auth ~meth:`POST ~body:"{}" endpoint))
      ["anonymous", [], 401; "invalid token", invalid_auth, 401;
       "worker", worker, 403; "player", player, 403];
    let wrong_workspace = "/api/v1/goals/confirmation?goal_id=" ^ Uri.pct_encode goal.id
      ^ "&expected_base_path=" ^ Uri.pct_encode base_path
      ^ "&expected_masc_root=" ^ Uri.pct_encode (root ^ "-other") in
    pair_status "wrong workspace" 409 (both gateway ~auth:admin wrong_workspace);
    pair_status "partial workspace" 400
      (both gateway ~auth:admin (endpoint ^ "?expected_base_path=" ^ Uri.pct_encode base_path));
    pair_status "missing goal" 400 (both gateway ~auth:admin endpoint);
    pair_status "unsupported method" 405 (both gateway ~meth:`PUT endpoint);
    List.iter (fun payload ->
      let h1, h2 = both gateway ~auth:admin ~meth:`POST ~body:payload endpoint in
      pair_status "invalid confirmation body" 400 (h1, h2);
      check_json "same body refusal" (json h1) (json h2))
      ["{"; "{}"; "{\"goal_id\":\"x\",\"goal_id\":\"y\"}"];
    let h1, h2 = both gateway ~auth:admin ~headers:["origin", "http://localhost:8935"] path in
    pair_status "proof read" 200 (h1, h2);
    check_json "same proof on both transports" (json h1) (json h2);
    List.iter (fun reply ->
      check (option string) "workspace admission receipt" (Some "matched-v1")
        (header "x-masc-workspace-read" reply);
      check (option string) "response CORS" (Some "http://localhost:8935")
        (header "access-control-allow-origin" reply);
      check (option string) "credential-bound evidence is not stored" (Some "private, no-store")
        (header "cache-control" reply);
      check (option string) "proof has server instance" (Some Masc.Build_identity.runtime_instance_id)
        (header "x-masc-runtime-instance-id" reply);
      check bool "proof has execution epoch" true
        (Option.is_some (header "x-masc-execution-publication-epoch" reply));
      check string "proof is attributed to authenticated operator" admin_actor
        (field_string "inspection_operator_id" (json reply))) [h1; h2];
    let conditional_h1, conditional_h2 = both gateway ~auth:admin ~headers:["if-none-match", "*"] path in
    pair_status "confirmation always returns current proof" 200 (conditional_h1, conditional_h2);
    check_json "conditional H1 still returns the proof" (json h1) (json conditional_h1);
    check_json "conditional H2 still returns the proof" (json h2) (json conditional_h2);
    let foreign_headers = ["origin", "https://untrusted.example"] in
    let foreign_h1, foreign_h2 = both gateway ~auth:admin ~headers:foreign_headers path in
    pair_status "foreign-origin session proof refused" 403 (foreign_h1, foreign_h2);
    List.iter (fun reply ->
      check (option string) "foreign origin cannot read proof" None
        (header "access-control-allow-origin" reply);
      check (option string) "foreign origin is not granted credentials" None
        (header "access-control-allow-credentials" reply)) [foreign_h1; foreign_h2];
    let rejected_h1, rejected_h2 = both gateway ~auth:admin ~headers:foreign_headers
      ~meth:`POST ~body:"{}" endpoint in
    pair_status "foreign-origin confirmation refusal" 403 (rejected_h1, rejected_h2);
    List.iter (fun reply ->
      check (option string) "foreign origin cannot read refusal" None
        (header "access-control-allow-origin" reply)) [rejected_h1; rejected_h2];
    let payload ?(operator = admin_actor) ?(workspace_root = root) ?(run = "transport-test-run")
        ?(instance = Masc.Build_identity.runtime_instance_id) () =
      body ["goal_id", `String goal.id; "criterion_revision", `String goal.criterion_revision;
        "request_id", `String request_id; "verification_run_id", `String run;
        "expected_operator_id", `String operator;
        "expected_runtime_instance_id", `String instance;
        "expected_workspace", `Assoc ["base_path", `String base_path; "masc_root", `String workspace_root]] in
    List.iter (fun (label, invalid) ->
      let h1, h2 = both gateway ~auth:admin ~meth:`POST ~body:invalid endpoint in
      pair_status label 400 (h1, h2);
      check_json (label ^ " same refusal") (json h1) (json h2))
      ["different operator", payload ~operator:"someone-else" ();
       "different workspace", payload ~workspace_root:(root ^ "-other") ();
       "different server instance", payload ~instance:"another-instance" ();
       "stale verification run", payload ~run:"another-run" ()];
    let primary = Goal_verification.verifications_path config in
    let primary_before = Fs_compat.load_file primary in
    let goal_path = Goal_store.goals_path config in
    let goal_before = Fs_compat.load_file goal_path in
    let memory = {config with Workspace_utils.backend = Workspace_utils.Memory (Backend.Memory.create ())} in
    let select config = match Masc.Mcp_server.set_workspace_config gateway.state config with
      | Ok () -> () | Error _ -> fail "could not select fixture workspace" in
    select memory;
    Fun.protect ~finally:(fun () -> select config) (fun () ->
      let get_h1, get_h2 = both gateway ~auth:admin path in
      pair_status "Memory proof GET" 503 (get_h1, get_h2);
      check_json "Memory GET has the same response" (json get_h1) (json get_h2);
      let post_h1, post_h2 = both gateway ~auth:admin ~meth:`POST ~body:(payload ()) endpoint in
      pair_status "Memory proof POST" 503 (post_h1, post_h2);
      check_json "Memory POST has the same response" (json post_h1) (json post_h2);
      pair_status "Memory malformed POST remains 400" 400
        (both gateway ~auth:admin ~meth:`POST ~body:"{}" endpoint));
    check string "Memory confirmation leaves proof untouched" primary_before (Fs_compat.load_file primary);
    check string "Memory confirmation leaves Goal untouched" goal_before (Fs_compat.load_file goal_path);
    let still_pending = request H2 gateway ~auth:admin path in
    check string "refusals did not confirm" "awaiting_confirmation"
      (member "goal" (json still_pending) |> field_string "phase");
    let allowed_origin = ["origin", "http://localhost:8935"] in
    let first = request H2 gateway ~auth:admin ~headers:allowed_origin ~meth:`POST ~body:(payload ()) endpoint in
    check_status "H2 confirmation" 200 first;
    check string "H2 completed the proof" "completed" (member "goal" (json first) |> field_string "phase");
    let repeated = request H1 gateway ~auth:admin ~headers:allowed_origin ~meth:`POST ~body:(payload ()) endpoint in
    check_status "H1 same proof retry" 200 repeated;
    List.iter (fun reply ->
      check (option string) "allowed origin survives deferred POST body" (Some "http://localhost:8935")
        (header "access-control-allow-origin" reply)) [first; repeated];
    check_json "retry keeps original confirmation over either transport" (json first) (json repeated);
    let after_h1, after_h2 = both gateway ~auth:admin path in
    check_json "both transports read same persisted completion" (json after_h1) (json after_h2);
    check string "persisted completion" "completed" (member "goal" (json after_h2) |> field_string "phase");
    Fs_compat.save_file (Goal_store.goals_path config) "unreadable primary";
    List.iter (fun (label, replies) ->
      let h1, h2 = replies in
      pair_status label 503 (h1, h2);
      check_json (label ^ " same unavailable envelope") (json h1) (json h2);
      check string (label ^ " identifies Goal store") "goal_store_unavailable"
        (field_string "error_code" (json h2)))
      ["unavailable read", both gateway ~auth:admin path;
       "unavailable write", both gateway ~auth:admin ~meth:`POST ~body:(payload ()) endpoint])

let test_access_and_preconditions () = with_gateway (fun ~base_path ~worker ~player ~admin ~admin_actor gateway ->
  let created = request H2 gateway ~auth:admin ~meth:`POST ~body:(publication_body "version one") list in
  check_status "Admin publishes over H2" 201 created;
  let artifact = member "artifact" (json created) in
  let id = field_string "id" artifact in
  let digest = member "body" artifact |> member "_blob" |> field_string "sha256" in
  check string "publication records authenticated actor" admin_actor (field_string "author" artifact);
  let doc = list ^ "/" ^ id in
  (* A Human member (Admin or Worker) reads the catalog and a private document;
     a Player or service credential does not. The check inventory stays Admin's. *)
  List.iter (fun (label, auth, catalog_status, checks_status) ->
    pair_status label catalog_status (both gateway ~auth list);
    pair_status (label ^ " checks") checks_status (both gateway ~auth checks))
    ["Admin", admin, 200, 200; "Worker", worker, 200, 403; "Player", player, 403, 403;
     "anonymous", [], 401, 401; "invalid token", invalid_auth, 401, 401];
  List.iter (fun (label, auth, expected) -> pair_status label expected (both gateway ~auth doc))
    ["private Admin", admin, 200; "private Worker", worker, 200; "private Player", player, 403;
     "private anonymous", [], 401; "private invalid token", invalid_auth, 401];
  (* Only an Admin session is told which store file failed and why. *)
  let corrupt_id = "artifact-" ^ String.make 32 'c' in
  let corrupt_file = Filename.concat
    (Filename.concat (Filename.concat base_path ".masc") "published_artifacts") (corrupt_id ^ ".json") in
  Fs_compat.save_file corrupt_file "{corrupt";
  let catalog label auth =
    let h1, h2 = both gateway ~auth list in
    pair_status label 200 (h1, h2);
    check_json (label ^ " same over H1 and H2") (json h1) (json h2);
    json h2 in
  let ids name value = member name value |> Yojson.Safe.Util.to_list |> List.map (field_string "id") in
  let worker_catalog = catalog "Worker catalog with an unreadable file" worker in
  check (Alcotest.list string) "Worker lists the artifact" [id] (ids "artifacts" worker_catalog);
  check_json "Worker is not told which file failed or why"
    (`List [`Assoc ["id", `String "withheld"; "error", `String "artifact store unavailable"]])
    (member "diagnostics" worker_catalog);
  let admin_catalog = catalog "Admin catalog with an unreadable file" admin in
  check (Alcotest.list string) "Admin session is told which file failed" [corrupt_id ^ ".json"]
    (ids "diagnostics" admin_catalog);
  Sys.remove corrupt_file;
  let h1, h2 = both gateway ~auth:admin doc in
  check_json "same exact source and metadata over both transports" (json h1) (json h2);
  List.iter (fun reply -> check (option string) "private no-store" (Some "private, no-store") (header "cache-control" reply)) [h1; h2];
  let etag = match header "etag" h1 with Some value -> value | None -> fail "H1 omitted its JSON validator" in
  check (option string) "same JSON validator over H2" (Some etag) (header "etag" h2);
  let cached_h1, cached_h2 = both gateway ~auth:admin ~headers:["if-none-match", etag] doc in
  List.iter (fun reply ->
    check_status "matching validator returns 304" 304 reply;
    check string "304 contains no body" "" reply.body;
    check (option string) "304 retains validator" (Some etag) (header "etag" reply);
    check (option string) "304 remains private no-store" (Some "private, no-store") (header "cache-control" reply))
    [cached_h1; cached_h2];
  let write_paths = [list] in
  List.iter (fun path ->
    List.iter (fun (label, auth, expected) ->
      pair_status (path ^ " " ^ label) expected (both gateway ~auth ~meth:`POST ~body:"{}" path))
      ["Admin reaches parser", admin, 400; "Worker", worker, 403; "Player", player, 403;
       "anonymous", [], 401; "invalid", invalid_auth, 401]) write_paths;
  List.iter (fun path ->
    List.iter (fun (label, auth, expected) ->
      pair_status (path ^ " " ^ label) expected (both gateway ~auth ~meth:`POST ~body:"{}" path))
      ["Worker", worker, 403; "Player", player, 403;
       "anonymous", [], 401; "Admin reaches parser", admin, 400]) [checks; shares];
  let expected = match Server_workspace_precondition.served_workspace () with
    | Some value -> value | None -> fail "workspace unavailable" in
  let h2_headers = ["x-masc-expected-base-path", expected.base_path; "x-masc-expected-masc-root", expected.masc_root] in
  let foreign_headers = ["x-masc-expected-base-path", "/foreign-workspace"; "x-masc-expected-masc-root", expected.masc_root] in
  let update = publication_body ~id ~revision:1 "foreign write must not commit" in
  let blocked = both gateway ~auth:admin ~meth:`POST ~headers:foreign_headers ~body:update list in
  pair_status "header blocks write before dispatch" 409 blocked;
  pair_code "header workspace refusal" "workspace_precondition_failed" blocked;
  let incomplete = both gateway ~auth:admin ~meth:`POST
    ~headers:["x-masc-expected-base-path", expected.base_path] ~body:update list in
  pair_status "incomplete workspace headers" 400 incomplete;
  let encode = Uri.pct_encode ~component:`Query_value in
  let query base root = "?expected_base_path=" ^ encode base ^ "&expected_masc_root=" ^ encode root in
  let raw = "/api/v1/artifact-bytes/" ^ digest in
  let raw_unbound = both gateway ~auth:admin raw in
  pair_status "unbound original bytes" 200 raw_unbound;
  let raw_matched = both gateway ~auth:admin (raw ^ query expected.base_path expected.masc_root) in
  pair_status "workspace-bound original bytes" 200 raw_matched;
  List.iter (fun reply ->
    check string "workspace-bound original bytes are exact" "version one" reply.body;
    check (option string) "original bytes carry workspace receipt" (Some "matched-v1")
      (header "x-masc-workspace-read" reply)) [fst raw_matched; snd raw_matched];
  List.iter (fun reply ->
    check (option string) "unbound bytes carry no workspace receipt" None
      (header "x-masc-workspace-read" reply)) [fst raw_unbound; snd raw_unbound];
  let raw_foreign = both gateway ~auth:admin (raw ^ query "/foreign-workspace" expected.masc_root) in
  pair_status "foreign workspace cannot read original bytes" 409 raw_foreign;
  List.iter (fun reply ->
    check bool "refusal excludes original bytes" false (String.equal reply.body "version one");
    check (option string) "refusal carries no workspace receipt" None
      (header "x-masc-workspace-read" reply)) [fst raw_foreign; snd raw_foreign];
  pair_status "incomplete original-byte workspace" 400
    (both gateway ~auth:admin (raw ^ "?expected_base_path=" ^ encode expected.base_path));
  pair_status "original bytes still require Admin" 403
    (both gateway ~auth:worker (raw ^ query expected.base_path expected.masc_root));
  let matched_h1, matched_h2 = both gateway ~auth:admin (doc ^ query expected.base_path expected.masc_root) in
  List.iter (fun reply ->
    check_status "matching GET workspace" 200 reply;
    check (option string) "matching GET receipt" (Some "matched-v1") (header "x-masc-workspace-read" reply);
    check string "foreign write had no effect" "version one" (field_string "content" (json reply))) [matched_h1; matched_h2];
  let matched_304_h1, matched_304_h2 = both gateway ~auth:admin ~headers:["if-none-match", etag]
    (doc ^ query expected.base_path expected.masc_root) in
  List.iter (fun reply ->
    check_status "matching workspace conditional GET" 304 reply;
    check (option string) "304 retains workspace admission receipt" (Some "matched-v1")
      (header "x-masc-workspace-read" reply)) [matched_304_h1; matched_304_h2];
  let foreign_query = both gateway ~auth:admin (doc ^ query "/foreign-workspace" expected.masc_root) in
  pair_status "GET query blocks wrong workspace" 409 foreign_query;
  pair_code "GET workspace refusal" "workspace_precondition_failed" foreign_query;
  let dev_origin = "http://localhost:4173" in
  let same_origin = "http://localhost:8935" in
  let dev_config = match Server_auth_config.resolve
      { allow_anonymous_mutations = None; loopback_dev_mutation_origins = dev_origin } with
    | Ok config -> config | Error error -> fail (Server_auth_config.resolve_error_to_string error) in
  Server_auth.For_testing.restore_auth_config (Some dev_config);
  Fun.protect ~finally:(fun () -> Server_auth.For_testing.restore_auth_config None) (fun () ->
    let requested_headers = "authorization, x-masc-expected-base-path, x-masc-expected-masc-root" in
    let preflight origin = both gateway ~meth:`OPTIONS
      ~headers:["origin", origin; "access-control-request-method", "GET";
        "access-control-request-headers", requested_headers] doc in
    let h1_preflight, h2_preflight = preflight dev_origin in
    List.iter (fun reply ->
      check_status "allowed development Origin gets a preflight" 204 reply;
      check (option string) "preflight reflects allowed Origin" (Some dev_origin)
        (header "access-control-allow-origin" reply);
      List.iter (fun name -> check bool "workspace request header allowed by preflight" true
        (header_has_token "access-control-allow-headers" name reply))
        ["authorization"; "x-masc-expected-base-path"; "x-masc-expected-masc-root"])
      [h1_preflight; h2_preflight];
    let denied_h1, denied_h2 = preflight "https://untrusted.example" in
    List.iter (fun reply ->
      check (option string) "untrusted preflight does not gain CORS admission" None
        (header "access-control-allow-origin" reply)) [denied_h1; denied_h2];
    let bound_h1, bound_h2 = both gateway ~auth:admin ~headers:["origin", same_origin]
      (doc ^ query expected.base_path expected.masc_root) in
    List.iter (fun reply ->
      check_status "same-origin session reads a bound document" 200 reply;
      check bool "bound response exposes workspace admission" true
        (header_has_token "access-control-expose-headers" "x-masc-workspace-read" reply))
      [bound_h1; bound_h2];
    let check_ingress_refusal label ~status ~code ~retry_after headers =
      List.iter (fun (origin, allowed) ->
        let replies = both gateway ~auth:admin ~meth:`POST ~body:update
          ~headers:(("origin", origin) :: headers) list in
        pair_status label status replies;
        pair_code label code replies;
        let h1, h2 = replies in
        List.iter (fun reply ->
          check (option string) (label ^ " admitted Origin")
            (if allowed then Some origin else None) (header "access-control-allow-origin" reply);
          check (option string) (label ^ " admitted credentials")
            (if allowed then Some "true" else None) (header "access-control-allow-credentials" reply);
          check bool (label ^ " varies by Origin") true (header_has_token "vary" "origin" reply);
          check (option string) (label ^ " retry-after") retry_after (header "retry-after" reply))
          [h1; h2])
        [dev_origin, true; "https://untrusted.example", false] in
    check_ingress_refusal "mismatched workspace headers" ~status:409
      ~code:"workspace_precondition_failed" ~retry_after:None foreign_headers;
    check_ingress_refusal "incomplete workspace headers" ~status:400
      ~code:"invalid_workspace_precondition" ~retry_after:None
      ["x-masc-expected-base-path", expected.base_path];
    let startup = Masc.Server_startup_state.snapshot () in
    Fun.protect ~finally:(fun () -> Masc.Server_startup_state.For_testing.restore startup) (fun () ->
      Masc.Server_startup_state.For_testing.restore { startup with state_ready = false };
      check_ingress_refusal "workspace admission while booting" ~status:503
        ~code:"server_booting" ~retry_after:(Some "1") h2_headers);
    List.iter (fun path ->
      let h1, h2 = both gateway ~auth:admin ~headers:["origin", same_origin]
        (path ^ query "/foreign-workspace" expected.masc_root) in
      pair_status "same-origin session receives workspace refusal" 409 (h1, h2);
      pair_code "same workspace refusal code" "workspace_precondition_failed" (h1, h2);
      List.iter (fun reply ->
        check (option string) "409 preserves same Origin" (Some same_origin)
          (header "access-control-allow-origin" reply);
        check (option string) "409 preserves allowed credentials" (Some "true")
          (header "access-control-allow-credentials" reply);
        check bool "409 varies by Origin" true (header_has_token "vary" "origin" reply)) [h1; h2])
      [doc; list; checks];
    let h1, h2 = both gateway ~auth:admin ~headers:["origin", "https://untrusted.example"]
      (doc ^ query "/foreign-workspace" expected.masc_root) in
    pair_status "untrusted cross-origin session is refused 403 before workspace check" 403 (h1, h2);
    List.iter (fun reply ->
      check (option string) "403 does not reflect an untrusted Origin" None
        (header "access-control-allow-origin" reply)) [h1; h2]);
  List.iter (fun path ->
    pair_status "workspace query also guards catalog and check reads" 409
      (both gateway ~auth:admin (path ^ query "/foreign-workspace" expected.masc_root)))
    [list; checks];
  let incomplete_query = both gateway ~auth:admin (doc ^ "?expected_base_path=" ^ encode expected.base_path) in
  pair_status "incomplete GET workspace query" 400 incomplete_query;
  let foreign_workspace = `Assoc ["base_path", `String "/foreign-workspace"; "masc_root", `String expected.masc_root] in
  let with_foreign body_text = match Yojson.Safe.from_string body_text with
    | `Assoc fields -> body (("expected_workspace", foreign_workspace) :: fields)
    | _ -> fail "expected test object" in
  List.iter (fun (path, text) ->
    let rejected = both gateway ~auth:admin ~meth:`POST ~body:(with_foreign text) path in
    pair_status "body workspace rejects mutation on both transports" 409 rejected;
    pair_code "body workspace rejection code" "workspace_precondition_failed" rejected)
    [list, update];
  let check_body = body ["id", `String id; "revision", `Int 1; "body_sha256", `String digest;
    "checked", `Bool true; "expected_change_id", `Null] in
  let denied_check = request H2 gateway ~auth:worker ~meth:`POST ~body:check_body checks in
  check_status "Worker cannot change shared check" 403 denied_check;
  pair_status "foreign workspace cannot change shared check" 409
    (both gateway ~auth:admin ~meth:`POST ~headers:foreign_headers ~body:check_body checks);
  let checks_before = request H2 gateway ~auth:admin checks |> json |> member "checks" |> Yojson.Safe.Util.to_list in
  check int "rejected check did not mutate inventory" 0 (List.length checks_before);
  let set_check = request H2 gateway ~auth:admin ~meth:`POST ~headers:h2_headers ~body:check_body checks in
  check_status "Admin may confirm exact revision" 200 set_check;
  check string "authenticated check actor" admin_actor (member "check" (json set_check) |> field_string "changed_by");
  let h1, h2 = both gateway ~auth:admin checks in
  check_json "same checked version over H1 and H2" (json h1) (json h2);
  let workspace = `Assoc ["base_path", `String expected.base_path; "masc_root", `String expected.masc_root] in
  let share_body = body ["id", `String id; "shared", `Bool true;
    "operation_id", `String "019f0000-0000-7000-8000-000000000001"; "expected_version", `Int 0;
    "expected_artifact_revision", `Int 1; "expected_artifact_sha256", `String digest;
    "expected_workspace", workspace] in
  let foreign_share_body = match Yojson.Safe.from_string share_body with
    | `Assoc fields -> body (("expected_workspace", foreign_workspace) :: List.remove_assoc "expected_workspace" fields)
    | _ -> fail "expected share object" in
  let foreign_share = both gateway ~auth:admin ~meth:`POST ~body:foreign_share_body shares in
  pair_status "foreign body workspace cannot enable sharing" 409 foreign_share;
  pair_code "foreign share body refusal" "workspace_precondition_failed" foreign_share;
  let legacy_share_body = body ["id", `String id; "shared", `Bool true] in
  pair_status "legacy sharing mutation has no version or workspace witness" 400
    (both gateway ~auth:admin ~meth:`POST ~body:legacy_share_body shares);
  check_status "Worker cannot enable external sharing" 403 (request H2 gateway ~auth:worker ~meth:`POST ~body:share_body shares);
  pair_status "foreign workspace cannot enable sharing" 409
    (both gateway ~auth:admin ~meth:`POST ~headers:foreign_headers ~body:share_body shares);
  pair_status "rejected share leaves document private" 401 (both gateway doc);
  let shared = request H2 gateway ~auth:admin ~meth:`POST ~body:share_body shares in
  check_status "Admin enables external sharing" 200 shared;
  let replay_share = request H1 gateway ~auth:admin ~meth:`POST ~body:share_body shares in
  check_status "same sharing operation replays on H1" 200 replay_share;
  check_json "sharing receipt survives transport change" (json shared) (json replay_share);
  let conflict_body = match Yojson.Safe.from_string share_body with
    | `Assoc fields -> body (("operation_id", `String "019f0000-0000-7000-8000-000000000003") :: List.remove_assoc "operation_id" fields)
    | _ -> fail "expected share object" in
  let conflict_h2 = request H2 gateway ~auth:admin ~meth:`POST ~body:conflict_body shares in
  check_status "stale sharing version conflicts on H2" 409 conflict_h2;
  let conflict_h1 = request H1 gateway ~auth:admin ~meth:`POST ~body:conflict_body shares in
  check_status "same conflict operation replays on H1" 409 conflict_h1;
  check_json "conflict receipt survives transport change" (json conflict_h2) (json conflict_h1);
  pair_status "explicit shared link is public" 200 (both gateway doc);
  let origin_headers = ["origin", same_origin] in
  let origin_publication = request H1 gateway ~auth:admin ~headers:origin_headers ~meth:`POST
    ~body:(publication_body "origin split body") list in
  check_status "H1 split-body publication with Origin succeeds" 201 origin_publication;
  check (option string) "H1 delayed publication retains admitted Origin" (Some same_origin)
    (header "access-control-allow-origin" origin_publication);
  let origin_id = member "artifact" (json origin_publication) |> field_string "id" in
  let origin_readback = request H2 gateway ~auth:admin (list ^ "/" ^ origin_id) in
  check string "H2 reads H1 split-body publication" "origin split body" (field_string "content" (json origin_readback));
  let origin_share = request H1 gateway ~auth:admin ~headers:origin_headers ~meth:`POST ~body:share_body shares in
  check_status "H1 split-body share with Origin succeeds" 200 origin_share;
  check (option string) "H1 delayed share retains admitted Origin" (Some same_origin)
    (header "access-control-allow-origin" origin_share);
  let permitted_h1, permitted_h2 = both gateway ~headers:["origin", same_origin] doc in
  List.iter (fun reply ->
    check_status "same-origin shared read" 200 reply;
    check (option string) "admitted origin reflected" (Some same_origin) (header "access-control-allow-origin" reply))
    [permitted_h1; permitted_h2];
  let refused_h1, refused_h2 = both gateway ~headers:["origin", "https://untrusted.example"] doc in
  List.iter (fun reply ->
    check_status "public document can be fetched without a credential" 200 reply;
    check (option string) "untrusted browser origin cannot read via CORS" None (header "access-control-allow-origin" reply);
    check bool "origin-sensitive response varies by origin" true (header_has_token "vary" "origin" reply))
    [refused_h1; refused_h2];
  pair_status "Player credential is not anonymous" 403 (both gateway ~auth:player doc);
  pair_status "invalid credential is not anonymous" 401 (both gateway ~auth:invalid_auth doc);
  pair_status "external sharing never exposes catalog" 401 (both gateway list);
  let revised = request H2 gateway ~auth:admin ~meth:`POST ~headers:h2_headers
    ~body:(publication_body ~id ~revision:1 "version two") list in
  check_status "Admin publishes next revision" 201 revised;
  check int "version increment" 2 (member "artifact" (json revised) |> field_int "revision");
  let h1, h2 = both gateway ~auth:admin doc in
  check_json "same latest version over H1 and H2" (json h1) (json h2);
  check string "read back exact published source" "version two" (field_string "content" (json h2));
  let stale = both gateway ~auth:admin ~meth:`POST ~body:(publication_body ~id ~revision:1 "stale") list in
  pair_status "stale CAS rejected" 409 stale;
  pair_code "stale CAS code" "artifact_revision_conflict" stale;
  let large_source = String.make (2 * 65535 + 17) 'q' in
  let large = request H2 gateway ~auth:admin ~meth:`POST
    ~body:(publication_body ~id ~revision:2 large_source) list in
  check_status "body larger than initial H2 window publishes completely" 201 large;
  let h1, h2 = both gateway ~auth:admin doc in
  check string "H1 reads every posted byte" large_source (field_string "content" (json h1));
  check string "H2 reads every posted byte" large_source (field_string "content" (json h2));
  let oversize = String.make (Http.Request.max_body_bytes + 1) 'x' in
  let rejected = both gateway ~auth:admin ~meth:`POST ~body:oversize list in
  pair_status "oversize body rejected by both transports" 413 rejected;
  let h1, h2 = both gateway ~auth:admin doc in
  check string "oversize request did not mutate H1 readback" large_source (field_string "content" (json h1));
  check string "oversize request did not mutate H2 readback" large_source (field_string "content" (json h2)))

(* The listener's shared response capacity refuses an answer after its handler
   ran, so a write can commit before its 503. One byte of capacity refuses
   every H2 answer with a body; setup and recovery go through H1, which does
   not draw on that capacity. *)
let test_write_commits_before_response_capacity_refusal () =
  let resources = Masc.Http_h2_response_ledger.create ~max_pending_bytes:1 in
  with_gateway ~resources (fun ~base_path:_ ~worker:_ ~player:_ ~admin ~admin_actor:_ gateway ->
    let source = String.make (32 * 1024) 's' in
    let created = request H1 gateway ~auth:admin ~meth:`POST ~body:(publication_body source) list in
    check_status "setup publishes without using H2 response budget" 201 created;
    let id = member "artifact" (json created) |> field_string "id" in
    let limited = request H2 gateway ~auth:admin (list ^ "/" ^ id) in
    check_status "oversized ordinary response is an explicit refusal" 503 limited;
    check string "capacity refusal is not a short successful document" "" limited.body;
    let unchanged = request H1 gateway ~auth:admin (list ^ "/" ^ id) in
    check string "capacity refusal leaves the publication intact" source (field_string "content" (json unchanged));
    let uncertain = request H2 gateway ~auth:admin ~meth:`POST
      ~body:(publication_body ~id ~revision:1 "committed before response capacity failed") list in
    check_status "response capacity may fail after publication commits" 503 uncertain;
    check string "post-commit 503 does not invent a receipt" "" uncertain.body;
    let recovered = request H1 gateway ~auth:admin (list ^ "/" ^ id) in
    check_status "H1 can recover publication after H2 503" 200 recovered;
    check int "publication committed despite H2 503" 2 (member "artifact" (json recovered) |> field_int "revision");
    check string "readback recovers exact committed content" "committed before response capacity failed"
      (field_string "content" (json recovered));
    let expected = match Server_workspace_precondition.served_workspace () with
      | Some value -> value | None -> fail "workspace unavailable" in
    let artifact = member "artifact" (json recovered) in
    let digest = member "body" artifact |> member "_blob" |> field_string "sha256" in
    let share_body = body ["id", `String id; "shared", `Bool true;
      "operation_id", `String "019f0000-0000-7000-8000-000000000002"; "expected_version", `Int 0;
      "expected_artifact_revision", `Int 2; "expected_artifact_sha256", `String digest;
      "expected_workspace", `Assoc ["base_path", `String expected.base_path; "masc_root", `String expected.masc_root]] in
    let uncertain_share = request H2 gateway ~auth:admin ~meth:`POST ~body:share_body shares in
    check_status "sharing may commit before H2 capacity refusal" 503 uncertain_share;
    let recovered_share = request H1 gateway ~auth:admin ~meth:`POST ~body:share_body shares in
    check_status "identical H1 operation recovers sharing receipt" 200 recovered_share;
    check string "recovered sharing operation was applied" "applied" (member "receipt" (json recovered_share) |> field_string "outcome");
    let replay_share = request H1 gateway ~auth:admin ~meth:`POST ~body:share_body shares in
    check_json "share replay preserves receipt" (json recovered_share) (json replay_share))

let () =
  run "H2 artifact gateway"
    ["access and workspace", ["H1/H2 parity, publication, body admission", `Quick, test_access_and_preconditions;
       "Schedule reads bind workspaces on H1 and H2", `Quick, test_schedule_workspace_read_h1_h2;
       "Goal planning binds workspace reads on H1 and H2", `Quick, test_goal_planning_workspace_read_h1_h2;
       "Goal Candle is admin and workspace bound with fresh ledger reads", `Quick, test_goal_candle_access_and_fresh_read;
       "Goal confirmation shares H1 and H2 authority and completion", `Quick, test_goal_confirmation_h1_h2];
     "response capacity", ["a write commits before its H2 capacity refusal", `Quick,
       test_write_commits_before_response_capacity_refusal]]
