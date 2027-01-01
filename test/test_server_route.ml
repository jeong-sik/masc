(** Typed route registration: what each auth kind records on the route, and what
    it does to the handler.

    The first group reads the route table. The second dispatches requests
    through the router. While the server has no state an authenticated wrapper
    of [Server_auth_gate_wrappers] answers 503 and never calls the handler, so
    the kinds that wrap must not run their handler and the two that wrap
    nothing must. With a published multi-account RBAC fixture, each kind is
    dispatched with no credential, a Player credential, a Worker PAT and an
    Admin session and its whole response is compared with the same wrapper
    applied by hand. *)

open Alcotest
open Masc
module Router = Http_server_eio.Router

let plain_handler : Http_server_eio.request_handler = fun _request _reqd -> ()
let state_handler : Server_route.state_handler = fun _state _request _reqd -> ()
let token_handler : Server_route.token_handler = fun _state _token _request _reqd -> ()
let actor_handler : Server_route.actor_handler = fun _state _actor _request _reqd -> ()
let principal_handler : Server_route.principal_handler =
  fun _state _principal _pat_binding _request _reqd -> ()

let single_route routes =
  match Router.routes routes with
  | [ route ] -> route
  | other -> failf "expected one route, got %d" (List.length other)
;;

(* Every kind, the registration that uses it, and what the route must record. *)
let kinds : (string * (Router.t -> Router.t) * Route_access.t) list =
  [ ( "always_public"
    , Server_route.get Server_route.Always_public "/x" plain_handler
    , Route_access.Always_public )
  ; ( "ready_read_signed_in"
    , Server_route.get Server_route.Ready_read_signed_in "/x" state_handler
    , Route_access.Ready_read Route_access.Signed_in )
  ; ( "ready_read_anyone"
    , Server_route.get Server_route.Ready_read_anyone "/x" state_handler
    , Route_access.Ready_read Route_access.Anyone )
  ; ( "ready_read_on_canonical_host"
    , Server_route.get
        (Server_route.Ready_read_on_canonical_host
           { reader = Route_access.Signed_in })
        "/x"
        state_handler
    , Route_access.Ready_read Route_access.Signed_in )
  ; ( "ready_read_on_canonical_host_anyone"
    , Server_route.get
        (Server_route.Ready_read_on_canonical_host
           { reader = Route_access.Anyone })
        "/x"
        state_handler
    , Route_access.Ready_read Route_access.Anyone )
  ; ( "read_auth"
    , Server_route.get Server_route.Read_auth "/x" state_handler
    , Route_access.Read_auth )
  ; ( "permission"
    , Server_route.get (Server_route.Permission Masc_domain.CanAdmin) "/x" state_handler
    , Route_access.Permission Masc_domain.CanAdmin )
  ; ( "token_permission"
    , Server_route.get
        (Server_route.Token_permission Masc_domain.CanReadState)
        "/x"
        token_handler
    , Route_access.Token_permission Masc_domain.CanReadState )
  ; ( "private_token_permission"
    , Server_route.get
        (Server_route.Private_token_permission Masc_domain.CanBroadcast)
        "/x"
        token_handler
    , Route_access.Private_token_permission Masc_domain.CanBroadcast )
  ; ( "tool"
    , Server_route.get (Server_route.Tool { tool_name = "masc_status" }) "/x" state_handler
    , Route_access.Tool { tool_name = "masc_status" } )
  ; ( "tool_actor"
    , Server_route.get
        (Server_route.Tool_actor { tool_name = "masc_lane_evidence" })
        "/x"
        actor_handler
    , Route_access.Tool_actor { tool_name = "masc_lane_evidence" } )
  ; ( "tool_principal: the access of tool_actor"
    , Server_route.post
        (Server_route.Tool_principal { tool_name = "masc_keeper_turn" })
        "/x"
        principal_handler
    , Route_access.Tool_actor { tool_name = "masc_keeper_turn" } )
  ; ( "self_authenticated"
    , Server_route.get
        (Server_route.Self_authenticated Route_access.Mcp_transport)
        "/x"
        plain_handler
    , Route_access.Self_authenticated Route_access.Mcp_transport )
  ]
;;

let test_records_the_kind () =
  List.iter
    (fun (name, register, expected) ->
       let route = single_route (register (Router.create ())) in
       check bool name true (expected = route.Router.access))
    kinds
;;

let test_access_matches_the_registered_kind () =
  (* [Server_route.access] is what the registration functions record. *)
  check
    bool
    "permission"
    true
    (Route_access.Permission Masc_domain.CanAdmin
     = Server_route.access (Server_route.Permission Masc_domain.CanAdmin))
;;

let test_method_and_kind () =
  let route =
    single_route (Server_route.post Server_route.Always_public "/x" plain_handler (Router.create ()))
  in
  check bool "post is exact" true (route.Router.kind = Router.Exact);
  check bool "post method" true (route.Router.methods = [ `POST ]);
  let route =
    single_route
      (Server_route.prefix_put Server_route.Always_public "/x/" plain_handler (Router.create ()))
  in
  check bool "prefix_put is a prefix" true (route.Router.kind = Router.Prefix);
  check bool "prefix_put method" true (route.Router.methods = [ `PUT ]);
  let route =
    single_route
      (Server_route.add
         Server_route.Always_public
         ~path:"/x"
         ~methods:[ `GET; `POST ]
         plain_handler
         (Router.create ()))
  in
  check bool "add keeps its methods" true (route.Router.methods = [ `GET; `POST ])
;;

let test_ws_get_records_the_upgrade_reason () =
  let route =
    single_route
      (Server_route.ws_get "/upgrade" (fun ~upgrade:_ _request _reqd -> ()) (Router.create ()))
  in
  check
    bool
    "access"
    true
    (route.Router.access = Route_access.Self_authenticated Route_access.Websocket_upgrade);
  match route.Router.handler with
  | Router.Ws _ -> ()
  | Router.Owner _ | Router.Serving _ -> fail "ws_get registered an in-band handler"
;;

(* ---- dispatch ---- *)

let authority_of host =
  match Server_request_authority.of_host_port ~host ~port:8935 with
  | Ok authority -> authority
  | Error `Malformed -> failf "failed to construct the request authority of %s" host
;;

type response =
  { status : int
  ; headers : (string * string) list
  ; body : string
  }

let show_response response =
  Printf.sprintf
    "%d %s %S"
    response.status
    (String.concat "; " (List.map (fun (k, v) -> k ^ "=" ^ v) response.headers))
    response.body
;;

(* [date] differs between two answers given a second apart; nothing else does. *)
let parse_response raw =
  let separator = "\r\n\r\n" in
  let rec find index =
    if index + String.length separator > String.length raw
    then failf "no end of headers in %S" raw
    else if String.sub raw index (String.length separator) = separator
    then index
    else find (index + 1)
  in
  let split = find 0 in
  let head = String.sub raw 0 split in
  let body =
    String.sub
      raw
      (split + String.length separator)
      (String.length raw - split - String.length separator)
  in
  match List.map String.trim (String.split_on_char '\n' head) with
  | status_line :: header_lines ->
    let status =
      match String.split_on_char ' ' status_line with
      | _ :: code :: _ -> int_of_string code
      | _ -> failf "no status in %S" status_line
    in
    let headers =
      List.filter_map
        (fun line ->
           match String.index_opt line ':' with
           | None -> None
           | Some i ->
             let name = String.lowercase_ascii (String.sub line 0 i) in
             let value =
               String.trim (String.sub line (i + 1) (String.length line - i - 1))
             in
             if String.equal name "date" then None else Some (name, value))
        header_lines
    in
    { status; headers = List.sort compare headers; body }
  | [] -> failf "empty response %S" raw
;;

let dispatch ?(host = "127.0.0.1") ?(method_ = "GET")
    ?(headers = []) ?body router path =
  Server_request_authority.with_current (authority_of host) (fun () ->
    let output = Buffer.create 256 in
    let connection =
      Httpun.Server_connection.create (fun reqd ->
        Router.dispatch router (Httpun.Reqd.request reqd) (Http_reqd.of_httpun reqd))
    in
    let has_origin =
      List.exists (fun (k, _) -> String.equal (String.lowercase_ascii k) "origin") headers
    in
    let origin = if has_origin then "" else "Origin: http://" ^ host ^ ":8935\r\n" in
    let body, headers = match body with
      | None -> "", headers
      | Some body ->
          body, ("content-type", "application/json") :: ("content-length", string_of_int (String.length body)) :: headers in
    let extra_headers =
      List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers |> String.concat ""
    in
    let raw_request =
      Printf.sprintf
        "%s %s HTTP/1.1\r\nHost: %s:8935\r\n%s%s\r\n%s"
        method_
        path
        host
        origin
        extra_headers
        body
    in
    let input =
      Bigstringaf.of_string ~off:0 ~len:(String.length raw_request) raw_request
    in
    ignore
      (Httpun.Server_connection.read_eof connection input ~off:0 ~len:(Bigstringaf.length input));
    let rec drain () =
      match Httpun.Server_connection.next_write_operation connection with
      | `Write iovecs ->
        let bytes =
          List.fold_left
            (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
               Buffer.add_string
                 output
                 (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
               total + iov.len)
            0
            iovecs
        in
        Httpun.Server_connection.report_write_result connection (`Ok bytes);
        drain ()
      | `Yield | `Close _ -> ()
    in
    drain ();
    parse_response (Buffer.contents output))
;;

(* One handler per shape. Each answers with its own name, and the handlers that
   are given a string answer with it too, so the typed route and the one built by
   hand are compared on what the handler was given as well. *)
let answer text reqd = Http_server_eio.Response.text text reqd

let plain name : Http_server_eio.request_handler =
  fun _request reqd -> answer ("ran " ^ name) reqd
;;

let on_state name : Server_route.state_handler =
  fun _state _request reqd -> answer ("ran " ^ name) reqd
;;

let on_string name : Server_route.token_handler =
  fun _state given _request reqd -> answer ("ran " ^ name ^ " given " ^ given) reqd
;;

(* Where a kind is registered. *)
let path_of name = "/" ^ name
;;

(* Every kind with its path, the registration under test, and the same wrapper
   applied by hand. The by-hand side registers through [Always_public], which
   wraps nothing, so its handler runs as written. *)
let dispatch_kinds =
  let admin = Masc_domain.CanAdmin in
  [ ( "always_public"
    , (fun r -> Server_route.get Server_route.Always_public "/always_public" (plain "always_public") r)
    , fun r -> Server_route.get Server_route.Always_public "/always_public" (plain "always_public") r )
  ; ( "self_authenticated"
    , (fun r ->
        Server_route.get
          (Server_route.Self_authenticated Route_access.Browser_session)
          "/self_authenticated"
          (plain "self_authenticated")
          r)
    , fun r ->
        Server_route.get
          Server_route.Always_public
          "/self_authenticated"
          (plain "self_authenticated")
          r )
  ; ( "ready_read_signed_in"
    , (fun r -> Server_route.get Server_route.Ready_read_signed_in "/ready_read_signed_in" (on_state "ready_read_signed_in") r)
    , fun r ->
        Server_route.get
          Server_route.Always_public
          "/ready_read_signed_in"
          (Server_auth_gate_wrappers.with_ready_read_signed_in (on_state "ready_read_signed_in"))
          r )
  ; ( "ready_read_anyone"
    , (fun r ->
        Server_route.get
          Server_route.Ready_read_anyone
          "/ready_read_anyone"
          (on_state "ready_read_anyone")
          r)
    , fun r ->
        Server_route.get
          Server_route.Always_public
          "/ready_read_anyone"
          (Server_auth_gate_wrappers.with_ready_read_anyone
             (on_state "ready_read_anyone"))
          r )
  ; ( "ready_read_on_canonical_host"
    , (fun r ->
        Server_route.get
          (Server_route.Ready_read_on_canonical_host
             { reader = Route_access.Signed_in })
          "/ready_read_on_canonical_host"
          (on_state "ready_read_on_canonical_host")
          r)
    , fun r ->
        (* The shape the dashboard pages had before they carried a kind. *)
        Server_route.get
          Server_route.Always_public
          "/ready_read_on_canonical_host"
          (fun request reqd ->
             Server_canonical_host.with_canonical_loopback_host
               (fun req reqd ->
                  Server_auth_gate_wrappers.with_ready_read_signed_in
                    (on_state "ready_read_on_canonical_host")
                    req
                    reqd)
               request
               reqd)
          r )
  ; ( "ready_read_on_canonical_host_anyone"
    , (fun r ->
        Server_route.get
          (Server_route.Ready_read_on_canonical_host
             { reader = Route_access.Anyone })
          "/ready_read_on_canonical_host_anyone"
          (on_state "ready_read_on_canonical_host_anyone")
          r)
    , fun r ->
        Server_route.get
          Server_route.Always_public
          "/ready_read_on_canonical_host_anyone"
          (fun request reqd ->
             Server_canonical_host.with_canonical_loopback_host
               (Server_auth_gate_wrappers.with_ready_read_anyone
                  (on_state "ready_read_on_canonical_host_anyone"))
               request
               reqd)
          r )
  ; ( "read_auth"
    , (fun r -> Server_route.get Server_route.Read_auth "/read_auth" (on_state "read_auth") r)
    , fun r ->
        Server_route.get
          Server_route.Always_public
          "/read_auth"
          (Server_auth_gate_wrappers.with_read_auth (on_state "read_auth"))
          r )
  ; ( "permission"
    , (fun r ->
        Server_route.get (Server_route.Permission admin) "/permission" (on_state "permission") r)
    , fun r ->
        Server_route.get
          Server_route.Always_public
          "/permission"
          (Server_auth_gate_wrappers.with_permission_auth ~permission:admin (on_state "permission"))
          r )
  ; ( "token_permission"
    , (fun r ->
        Server_route.get
          (Server_route.Token_permission admin)
          "/token_permission"
          (on_string "token_permission")
          r)
    , fun r ->
        Server_route.get
          Server_route.Always_public
          "/token_permission"
          (Server_auth_gate_wrappers.with_token_permission_auth
             ~permission:admin
             (on_string "token_permission"))
          r )
  ; ( "private_token_permission"
    , (fun r ->
        Server_route.get
          (Server_route.Private_token_permission admin)
          "/private_token_permission"
          (on_string "private_token_permission")
          r)
    , fun r ->
        Server_route.get
          Server_route.Always_public
          "/private_token_permission"
          (Server_auth_gate_wrappers.with_private_token_permission_auth
             ~permission:admin
             (on_string "private_token_permission"))
          r )
  ; ( "tool"
    , (fun r ->
        Server_route.get
          (Server_route.Tool { tool_name = "masc_status" })
          "/tool"
          (on_state "tool")
          r)
    , fun r ->
        Server_route.get
          Server_route.Always_public
          "/tool"
          (Server_auth_gate_wrappers.with_tool_auth ~tool_name:"masc_status" (on_state "tool"))
          r )
  ; ( "tool_actor"
    , (fun r ->
        Server_route.get
          (Server_route.Tool_actor { tool_name = "masc_status" })
          "/tool_actor"
          (on_string "tool_actor")
          r)
    , fun r ->
        Server_route.get
          Server_route.Always_public
          "/tool_actor"
          (Server_auth_gate_wrappers.with_tool_actor_auth
             ~tool_name:"masc_status"
             (on_string "tool_actor"))
          r )
  ]
;;

let test_wrappers_gate_the_handler () =
  (* [Server_request_authority.with_current] binds a fiber-local value. *)
  Eio_main.run @@ fun _env ->
  Masc_test_rbac_fixture.with_fixture (fun fx ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Fun.protect
      ~finally:(fun () -> Server_auth.For_testing.restore_server_state previous_state)
      (fun () ->
        Server_auth.clear_server_state ();
        let router =
          List.fold_left (fun r (_, typed, _) -> typed r) (Router.create ()) dispatch_kinds
        in
        let headers = Masc_test_rbac_fixture.admin_headers fx in
        let unavailable = Httpun.Status.to_code `Service_unavailable in
        List.iter
          (fun (name, _, _) ->
             let response = dispatch ~headers router (path_of name) in
             let runs_handler = List.mem name [ "always_public"; "self_authenticated" ] in
             check int (name ^ " status") (if runs_handler then 200 else unavailable) response.status;
             check
               bool
               (name ^ " ran its handler")
               runs_handler
               (String.starts_with ~prefix:"ran " response.body))
          dispatch_kinds))
;;

let with_http_environment f =
  Masc_test_deps.with_http_base_url (Some "http://127.0.0.1:8935") @@ fun () ->
  let bindings = [ "MASC_HOST", "127.0.0.1" ] in
  let previous = List.map (fun (name, _) -> name, Sys.getenv_opt name) bindings in
  List.iter (fun (name, value) -> Unix.putenv name value) bindings;
  Fun.protect
    ~finally:(fun () ->
      List.iter
        (fun (name, old) ->
           match old with
           | Some value -> Unix.putenv name value
           | None -> Unix.unsetenv name)
        previous)
    f
;;

(* A server state backed by a multi-account RBAC fixture with Operator Keeper "alpha". *)
let with_authentication f =
  with_http_environment @@ fun () ->
  let base_path =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-server-route-%d-%d" (Unix.getpid ()) (Random.int 1_000_000))
  in
  Unix.mkdir base_path 0o700;
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  let previous_startup = Server_startup_state.snapshot () in
  Fun.protect
    ~finally:(fun () ->
      Server_startup_state.For_testing.restore previous_startup;
      Server_auth.For_testing.restore_server_state previous_state;
      Fs_compat.remove_tree base_path)
    (fun () ->
       Eio_main.run
       @@ fun env ->
       Fs_compat.set_fs (Eio.Stdenv.fs env);
       Fun.protect ~finally:Fs_compat.clear_fs
       @@ fun () ->
       Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:[ "alpha" ]
       @@ fun fx ->
       let state = Mcp_server.For_testing.create_state ~base_path in
       ignore (Workspace.init (Mcp_server.workspace_config state) ~agent_name:(Some "test"));
       Server_auth.For_testing.restore_server_state (Some state);
       (* [with_ready_read_signed_in] answers 503 until the server says it is ready. *)
       Server_startup_state.mark_state_ready ();
       f ~base_path ~fx ~clock:(Eio.Stdenv.clock env))
;;

let with_memprof_fixture f =
  Alloc_profile.For_testing.reset ();
  Fun.protect ~finally:Alloc_profile.For_testing.reset (fun () ->
    Alloc_profile.For_testing.set_sampling_rate 0.1;
    ignore (Alloc_profile.For_testing.observe_alloc ~key:"private-stack-fixture" ~n_samples:7);
    f ())
;;

let memprof_identity_query json =
  let open Yojson.Safe.Util in
  [ "runtime_instance_id",[json |> member "runtime_instance_id" |> to_string]
  ; "epoch",[json |> member "epoch" |> to_int |> string_of_int]
  ; "sampling_rate",[json |> member "sampling_rate" |> to_float |> Printf.sprintf "%.17g"] ]
;;

let test_memprof_counter_wire_and_selective_stacks () =
  with_memprof_fixture @@ fun () ->
  let module D=Server_diagnostics_memprof in
  let json=match D.counters_json ~query:[] with Ok json->json | Error _->fail "capture refused" in
  let open Yojson.Safe.Util in
  let rows=json |> member "counters" |> to_list in
  check int "complete registry rows" 1 (List.length rows);
  check int "raw samples, not rounded bytes" 7 (List.hd rows |> member "allocated_samples" |> to_int);
  check bool "counters do not contain stack strings" false
    (List.exists (fun row -> List.mem_assoc "callstack" (to_assoc row)) rows);
  let id=List.hd rows |> member "id" |> to_int |> string_of_int in
  let query=memprof_identity_query json @ ["id",[id;id]] in
  let stacks=match D.stacks_json ~query with Ok json->json |> member "stacks" |> to_list | Error _->fail "stack refused" in
  check int "duplicate requested IDs collapse" 1 (List.length stacks);
  check string "selected stack is the original captured key" "private-stack-fixture"
    (List.hd stacks |> member "callstack" |> to_string);
  check bool "guarded second capture" true (Result.is_ok (D.counters_json ~query:(memprof_identity_query json)))
;;

let test_memprof_query_identity_refusals () =
  with_memprof_fixture @@ fun () ->
  let module D=Server_diagnostics_memprof in
  let json=match D.counters_json ~query:[] with Ok json->json | Error _->fail "capture refused" in
  let identity=memprof_identity_query json in
  let replace name value=List.map (fun (key,old) -> key,(if key=name then [value] else old)) identity in
  List.iter (fun query -> check bool "malformed counter query" true
    (D.counters_json ~query=Error D.Invalid_query))
    [["epoch",[]];["epoch",["1"]];["epoch",["1";"1"]];identity@["epoch",["1"]];
     replace "sampling_rate" "nan"; replace "sampling_rate" "infinity";
     replace "sampling_rate" "-0.1";replace "epoch" "-1";["id",["1"]];["unknown",["x"]]];
  check bool "another process rejected" true
    (D.counters_json ~query:(replace "runtime_instance_id" "another-instance")=Error D.Instance_changed);
  check bool "wrong rate rejected" true (D.counters_json ~query:(replace "sampling_rate" "0.2")=Error D.Profile_changed);
  List.iter (fun query -> check bool "malformed stack selection" true (D.stacks_json ~query=Error D.Invalid_query))
    [[]; identity; identity@["id",["0"]];identity@["id",[string_of_int(Alloc_profile.max_sites+2)]]];
  check bool "unregistered valid ID is explicit" true (D.stacks_json ~query:(identity@["id",["2"]])=Error D.Unknown_site);
  Alloc_profile.For_testing.reset ();
  check bool "reset rejects reused registry" true (D.counters_json ~query:identity=Error D.Profile_changed)
;;

(* No report is read here, so only the loop can make room. Without an
   executor pool the fold runs where the loop submits it, so one yield lets
   it finish. *)
let test_memprof_drain_loop_reopens_an_unread_stack () =
  let module D = Server_diagnostics_memprof in
  let module T = Alloc_profile.For_testing in
  let tracks_a_new_block () = Option.is_some (T.admit_alloc ~key:"probe" ~n_samples:1) in
  T.reset ();
  Fun.protect ~finally:T.reset @@ fun () ->
  Executor_pool_ref.For_testing.with_pool_option None @@ fun () ->
  Eio_mock.Backend.run @@ fun () ->
  let clock = Eio_mock.Clock.make () in
  try
    Eio.Switch.run @@ fun sw ->
    D.run_drain_loop ~sw ~clock;
    for _ = 1 to Alloc_profile.max_pending_events do
      ignore (T.observe_alloc ~key:"waiting" ~n_samples:1)
    done;
    check bool "an unread stack is full" false (tracks_a_new_block ());
    Eio_mock.Clock.set_time clock (D.drain_interval_s -. 1.0);
    Eio.Fiber.yield ();
    check bool "still full before the interval ends" false (tracks_a_new_block ());
    Eio_mock.Clock.set_time clock D.drain_interval_s;
    Eio.Fiber.yield ();
    check bool "the loop made room" true (tracks_a_new_block ());
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

(* The operator's account usage and its history are admin reads, pinned at the
   registered routes rather than at the permission constant they share. *)
let test_provider_dispatch_service_authority () =
  with_authentication @@ fun ~base_path ~fx ~clock:_ ->
  let saved = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore saved) @@ fun () ->
  let config_path = Filename.concat base_path "dispatch-runtime.toml" in
  Out_channel.with_open_bin config_path (fun oc -> output_string oc {|
[runtime]
default = "main"
[providers.dispatch]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
admission-account = "studio"
max-concurrent = 1
[runtime.orders.main]
steps = [{ service = "dispatch", model = "test" }]
[runtime.services.dispatch.models.test]
max-context = 1024
tools-support = false
|});
  (match Runtime.init_default ~config_path with Ok () -> () | Error e -> fail e);
  Eio.Switch.run @@ fun sw ->
  let router = Server_routes_http_routes_provider_runs.add_routes ~sw (Router.create ()) in
  let prefix = "/api/v1/provider-dispatch/" in
  let admin = Masc_test_rbac_fixture.admin_headers ~origin:"http://127.0.0.1:8935" ~unsafe:true fx in
  let service = Masc_test_rbac_fixture.service_headers fx.service_credential in
  let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
  let post headers endpoint fields =
    dispatch ~method_:"POST" ~headers ~body:(Yojson.Safe.to_string (`Assoc fields)) router (prefix ^ endpoint) in
  let answer status response =
    check int response.body status response.status;
    check bool "responses cannot be reused from a cache" true (List.mem ("cache-control","no-store") response.headers);
    Yojson.Safe.from_string response.body in
  let field name json = Yojson.Safe.Util.(json |> member name |> to_string) in
  let authority = answer 200 (post admin "authority" []) |> field "authority_id" in
  let authority_field = "authority_id", `String authority in
  let first_id = "01943243-5555-7000-8000-000000000001" in
  let second_id = "01943243-5555-7000-8000-000000000002" in
  let claim id = [authority_field; "call_id", `String id; "account", `String "studio";
    "request_sha256", `String (String.make 64 'a');
    "key_sha256", `String "60e05bd1b195af2f94112fa7197a5c88289058840ce7c6df9693756bc6250f55"] in
  check int "service cannot provision" 403 (post service "authority" []).status;
  check int "an ordinary worker cannot claim" 403 (post worker "claims" (claim first_id)).status;
  check int "service starts without plan access" 403 (post service "claims" (claim first_id)).status;
  let delegate permitted = post admin "delegations" [authority_field; "account", `String "studio";
    "service_id", `String "fixture-service"; "permitted", `Bool permitted] in
  ignore (answer 200 (delegate true));
  check int "caller cannot set the capacity" 400
    (post service "claims" (("max_concurrent", `Int 100) :: claim first_id)).status;
  check string "first committed grant" "send_once"
    (answer 201 (post service "claims" (claim first_id)) |> field "disposition");
  check string "reconnect only receives its receipt" "existing"
    (answer 200 (post service "claims" (claim first_id)) |> field "disposition");
  check string "configured slot is still held" "at_capacity"
    (answer 429 (post service "claims" (claim second_id)) |> field "error");
  let held_path = prefix ^ "outstanding?authority_id=" ^ authority ^ "&account=studio" in
  check int "a service cannot enumerate other holders" 403 (dispatch ~headers:service router held_path).status;
  let inventory = answer 200 (dispatch ~headers:admin router held_path) in
  check (list string) "operator can identify the blocked sender" ["service:fixture-service"]
    (List.map (field "owner") Yojson.Safe.Util.(inventory |> member "outstanding" |> to_list));
  ignore (answer 200 (delegate false));
  check int "worker loses fresh admission on revoke" 403 (post service "claims" (claim second_id)).status;
  let confirmation = [authority_field; "call_id", `String first_id; "settlement_key", `String (String.make 64 '0');
                      "terminal_sha256", `String (String.make 64 'b')] in
  check string "sender can settle its own outstanding call" "confirmed"
    (answer 200 (post service "settlements" confirmation) |> field "state");
  let path = prefix ^ "receipt?call_id=" ^ first_id ^ "&authority_id=" ^ authority in
  let conditional = ("if-none-match","*") :: service in
  check string "authenticated receipt always reads the stored state" "confirmed"
    (answer 200 (dispatch ~headers:conditional router path) |> field "state")
;;

let test_admin_submission_quote () =
  with_authentication @@ fun ~base_path ~fx ~clock ->
  Eio.Switch.run @@ fun sw ->
  let module Cal = Eval_calibration in
  let router = Server_routes_http_routes_dashboard.add_routes ~sw ~clock (Router.create ()) in
  let admin = Masc_test_rbac_fixture.admin_headers ~unsafe:true fx in
  let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
  let key = Cal.notes_hash ~task_title:"Review the table" ~notes:"private evidence" in
  let quote = "unverified quotation" in
  let shared = [ "shared_note", `String quote ] in
  let post headers extra =
    let fields = [ "notes_hash", `String (key :> string); "verdict", `String "reject"
                 ; "reason", `String "private correction" ] in
    let body = Yojson.Safe.to_string (`Assoc (fields @ extra)) in
    let response = dispatch ~method_:"POST" ~headers ~body router "/api/v1/dashboard/harness-label" in
    List.iter (fun text ->
      check bool "the response omits private text and storage paths" false
        (String_util.contains_substring response.body text))
      [ quote; "private correction"; base_path ];
    if response.status = 200 then begin
      let json = Yojson.Safe.from_string response.body in
      let member key = Yojson.Safe.Util.member key json in
      check bool "confirmation identifies the saved decision and sharing choice" true
        (member "ok" = `Bool true && member "state" = `String "recorded"
         && member "notes_hash" = `String (key :> string) && member "verdict" = `String "reject"
         && member "shares_submitted_note" = `Bool false && member "follow_up" = `String "completed"
         && member "labeler" = `Null && member "reason" = `Null && member "shared_note" = `Null)
    end;
    response.status
  in
  check int "requires authentication" 401 (post [] shared);
  check int "members cannot mark quotations for sharing" 403 (post worker shared);
  check int "the same field twice" 400 (post admin (shared @ shared));
  check int "no retained submission" 409 (post admin shared);
  let root = Dated_jsonl.base_dir (Cal.store ~base_path) in
  let unreadable = Filename.concat root "2026-01/01.jsonl" in
  Fs_compat.mkdir_p unreadable;
  check int "cannot read the history" 503 (post admin shared);
  Unix.rename unreadable (Filename.concat base_path "blocked-read");
  check int "ordinary correction without a quote" 200 (post admin []);
  match Cal.read_evaluator_window ~base_path () with
  | Ok { labels = [ label ]; unreadable_rows = 0; _ } ->
      check bool "only the unquoted correction was written" true
        (label.notes_hash = key && label.human_verdict = Cal.Reject_label
         && Option.is_none label.shared_note)
  | Ok _ | Error _ -> fail "expected one recorded judgment"
;;

let test_operator_account_usage_routes_are_admin_only () =
  with_authentication @@ fun ~base_path:_ ~fx ~clock ->
  let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
  let admin = Masc_test_rbac_fixture.admin_headers fx in
  Eio.Switch.run @@ fun sw ->
  let router =
    Router.create ()
    |> Server_routes_http_routes_dashboard.add_routes ~sw ~clock
    |> Server_routes_http_routes_provider_runs.add_routes ~sw
  in
  List.iter (fun path ->
    check int "no token" 401 (dispatch router path).status;
    check int "a worker cannot read the operator accounts" 403
      (dispatch ~headers:worker router path).status;
    let admin_status = (dispatch ~headers:admin router path).status in
    check bool "an admin passes the permission" true
      (admin_status <> 401 && admin_status <> 403))
    [ "/api/v1/runtime/alerts" ]
;;

(* The Keeper's meta file, so the cost read has a Keeper whose rows it counts. *)
let persist_keeper_meta config name =
  let meta =
    match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String name ]) with
    | Ok meta -> meta
    | Error detail -> failf "keeper meta fixture: %s" detail
  in
  let path = Keeper_types_profile.keeper_meta_path config name in
  Fs_compat.mkdir_p (Filename.dirname path);
  match Keeper_fs.save_json_atomic path (Keeper_meta_json.meta_to_json meta) with
  | Ok () -> ()
  | Error detail -> failf "keeper meta write: %s" detail
;;

let cost_turn_row () =
  `Assoc
    (Keeper_metrics_record.fields Keeper_metrics_record.Turn
     @ [ "ts_unix", `Float (Unix.gettimeofday () -. 1.0)
       ; "channel", `String "turn"
       ; "cost_usd", `Float 0.5
       ; "latency_ms", `Int 100
       ; ( "usage"
         , `Assoc
             [ "input_tokens", `Int 3; "output_tokens", `Int 2; "total_tokens", `Int 5 ] )
       ])
;;

let cost_window_turns config =
  match Dashboard_http_keeper_feeds.keeper_costs ~config ~window_minutes:1440 with
  | Error detail -> failf "the cost read failed: %s" detail
  | Ok costs ->
    List.fold_left
      (fun turns (row : Keeper_cost_view.keeper_row) -> turns + row.sample_count)
      0 costs.Keeper_cost_view.keepers
;;

(* [f] with the number of times [dataset] was announced. *)
let with_announcements ~id dataset f =
  let announced = ref 0 in
  let name = Workspace_dataset_event.dataset_name dataset in
  Fun.protect ~finally:(fun () -> Sse.unsubscribe_external id)
  @@ fun () ->
  Sse.subscribe_external ~may_read:(fun _ -> true) ~id
    ~callback:(fun (event : Sse.external_event) ->
      match event.ext_payload with
      | `Assoc fields
        when Option.equal String.equal
               (Json_util.assoc_string_opt "type" event.ext_payload)
               (Some Workspace_dataset_event.event_type) ->
        (match Workspace_dataset_event.of_fields fields with
         | Ok other ->
           if String.equal name (Workspace_dataset_event.dataset_name other) then incr announced
         | Error _ -> ())
      | _ -> ())
    ();
  f announced
;;

let with_cost_announcements ~id f =
  Fun.protect
    ~finally:(fun () ->
      Keeper_types_support.install_cost_row_written_observer (fun ~base_path:_ -> ());
      Dashboard_http_keeper_feeds.install_keeper_costs_kept_observer (fun ~base_path:_ -> ()))
  @@ fun () -> with_announcements ~id Workspace_dataset_event.Keeper_costs f
;;

(* A turn row changes the cost window's answer, and the read the announcement
   starts counts it. *)
let test_keeper_costs_follow_the_row_write () =
  with_authentication @@ fun ~base_path ~fx:_ ~clock ->
  let config = Workspace.default_config base_path in
  let keeper = "alpha" in
  persist_keeper_meta config keeper;
  Eio.Switch.run @@ fun sw ->
  with_cost_announcements ~id:"keeper-costs-follow-the-row-write" @@ fun announced ->
  Server_keeper_cost_broadcast.install ~sw ~clock ~config;
  check int "no turn before the write" 0 (cost_window_turns config);
  check int "a read announces nothing" 0 !announced;
  Keeper_types_support.append_keeper_metrics config keeper (cost_turn_row ());
  check int "the write is announced once" 1 !announced;
  check int "the read after the write counts the turn" 1 (cost_window_turns config)
;;

let test_memprof_numeric_routes_preserve_operator_read_authority () =
  with_authentication @@ fun ~base_path ~fx ~clock:_ ->
  let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
  let admin = Masc_test_rbac_fixture.admin_headers fx in
  let bad = [ "authorization", "Bearer invalid-diagnostic-token" ] in
  let module P = Alloc_profile in
  P.For_testing.reset ();
  Fun.protect ~finally:P.For_testing.reset (fun () ->
    P.For_testing.set_sampling_rate 0.1;
    ignore (P.For_testing.observe_alloc ~key:"operator-diagnostic" ~n_samples:1);
    let snapshot=P.counter_snapshot () in
    let id=((List.hd snapshot.counters).id :> int) in
    let query = ["runtime_instance_id",[Build_identity.runtime_instance_id];
      "epoch",[string_of_int snapshot.identity.epoch];
      "sampling_rate",[Printf.sprintf "%.17g" snapshot.identity.sampling_rate];
      "id",[string_of_int id]] in
    let paths = [Server_diagnostics_memprof.counters_path;
      Uri.to_string (Uri.make ~path:Server_diagnostics_memprof.stacks_path ~query ())] in
    let router=Server_diagnostics_memprof.register_counter_routes (Router.create ()) in
    List.iter (fun path ->
      check int "no token" 401 (dispatch router path).status;
      check int "bad token" 401 (dispatch ~headers:bad router path).status;
      check int "worker lacks CanAdmin" 403 (dispatch ~headers:worker router path).status;
      let response=dispatch ~headers:admin router path in
      check int "admin observation" 200 response.status;
      check bool "uncached private response" true (List.mem ("cache-control","no-store") response.headers);
      let uri=Uri.of_string path in
      let guarded base root=Uri.to_string (Uri.with_query uri (Uri.query uri @
        ["expected_base_path",[base];"expected_masc_root",[root]])) in
      let matching=dispatch ~headers:admin router (guarded base_path (Filename.concat base_path Common.masc_dirname)) in
      check int "matching workspace precondition is accepted" 200 matching.status;
      check bool "workspace admission header survives no-store scope" true
        (List.mem Workspace.read_precondition_admission_header matching.headers);
      let invalid=dispatch ~headers:admin router
        (Uri.to_string (Uri.with_query uri (Uri.query uri @ ["unsupported",["value"]]))) in
      check int "diagnostic query error" 400 invalid.status;
      check bool "diagnostic errors are also uncached" true
        (List.mem ("cache-control","no-store") invalid.headers);
      let mismatch=dispatch ~headers:admin router (guarded "/other" "/other/.masc") in
      check int "workspace precondition is still enforced" 409 mismatch.status) paths)
;;

(* Vary just the routing policy on an otherwise accepted HTTP request.
   A missing installation would give the same 400 for every input. *)
let check_workflow_output_drafts ~config_root ~(post : string -> string -> response) ~uncached =
  let put name content =
    let path = Filename.concat config_root name in
    Fs_compat.mkdir_p (Filename.dirname path);
    match Fs_compat.save_file_atomic path content with
    | Ok () -> () | Error detail -> fail detail
  in
  put "runtime.toml" {|
[providers.fixture]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
[runtime]
default = "main"
[runtime.orders.main]
steps = [{service = "fixture", model = "test"}]
[runtime.services.fixture.models.test]
max-context = 8192
tools-support = false
[runtime.addon_exact_lanes.editor.check]
enabled = false
[runtime.addon_exact_lanes.editor.signoff]
enabled = false
|};
  put "verdict.json"
    {|{"type":"object","properties":{"ok":{"type":"boolean"}},"required":["ok"],"additionalProperties":false}|};
  put "editor-package.toml" (Printf.sprintf {|
id = "editor-package"
revision = "1"
title = "Editor"
contributions = ["observe"]
image = "fixture/editor"
command = ["fixture"]
[resources]
cpus = 0.5
memory_bytes = 67108864
pids = 16
max_reply_bytes = 4096
[world]
exact_protocol = %d
[world.exact_outputs.check]
schema = "verdict.json"
[world.exact_outputs.signoff]
schema = "verdict.json"
route = "patch"
|} Lane_addon_types.exact_protocol);
  put "lane-addons/editor.toml" {|
id = "editor"
run_id = "office"
manifest_path = "../editor-package.toml"
[binding]
sources = []
|};
  let open Yojson.Safe.Util in
  let options = post "output-options" "{}" in
  check int "an Admin can list the installed outputs" 200 options.status;
  uncached "the offered outputs are uncached" options;
  let listing = Yojson.Safe.from_string options.body in
  check bool "the host is offered" true
    (listing |> member "keepers" |> to_list |> List.mem (`String "alpha"));
  let offered name =
    let rows = listing |> member "outputs" |> to_list in
    match List.find_opt (fun row -> row |> member "output" |> to_string = name) rows with
    | Some row -> to_assoc row
    | None -> failf "editor output %s was not offered" name
  in
  let draft fields =
    post "output-draft" (Yojson.Safe.to_string (`Assoc
      (("patch", `String "review") :: ("keeper", `String "alpha")
       :: ("instructions", `String "Review.") :: fields)))
  in
  let check_output name patch_only =
    let row = offered name in
    check bool "the package declares the path" patch_only
      (List.assoc "patch_only" row |> to_bool);
    let accepted = draft row in
    check int "posting the offered choice produces a draft" 200 accepted.status;
    uncached "output drafts are uncached" accepted;
    let toml = Yojson.Safe.from_string accepted.body |> member "toml" in
    let comparison = post "preview" (Yojson.Safe.to_string (`Assoc [ "toml", toml ])) in
    check int "draft can be compared" 200 comparison.status;
    uncached "the output comparison is uncached" comparison;
    check (list (pair string string)) "new patch followed by the existing model assignment"
      [ "patches", "add"; "runtime", "change" ]
      (Yojson.Safe.from_string comparison.body |> member "rows" |> to_list
       |> List.map (fun line ->
         let item = line |> member "item" |> to_string in
         item, line |> member "standing" |> member "kind" |> to_string));
    let legacy = List.remove_assoc "patch_only" row in
    check int "old clients may choose only ordinary outputs"
      (if patch_only then 400 else 200) (draft legacy).status;
    let refused value =
      let reply = draft (("patch_only", value) :: legacy) in
      check int "the flag must match the type and value offered" 400 reply.status;
      uncached "a refused draft stays private" reply
    in
    List.iter refused [ `Bool (not patch_only); `String (string_of_bool patch_only); `Null ]
  in
  check_output "check" false;
  check_output "signoff" true
;;

let test_settings_transfer_routes () =
  with_authentication @@ fun ~base_path ~fx ~clock:_ ->
  let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
  let admin = Masc_test_rbac_fixture.admin_headers fx in
  let admin_post = Masc_test_rbac_fixture.admin_headers ~unsafe:true fx in
  let bad = [ "authorization", "Bearer invalid-settings-token" ] in
  let config_root = Config_dir_resolver.base_path_config_root ~cwd:base_path base_path in
  let keepers = Filename.concat config_root Common.config_keepers_dirname in
  Fs_compat.mkdir_p keepers;
  let declaration = "[keeper]\ninstructions = \"Private authored text\"\nalways_allow = false\n" in
  let write name content =
    match Fs_compat.save_file_atomic (Filename.concat keepers name) content with
    | Ok () -> () | Error detail -> fail detail in
  write "alpha.toml" declaration;
  let router = Server_routes_http_routes_settings_transfer.add_routes (Router.create ()) in
  let items = "/api/v1/settings/transfer/items" and export = "/api/v1/settings/transfer/export" in
  let preview = "/api/v1/settings/transfer/preview" and apply = "/api/v1/settings/transfer/apply" in
  let secrets path = "/api/v1/settings/transfer/secrets/" ^ path in
  let workflow path = "/api/v1/settings/workflow/" ^ path in
  let body = {|{"items":["keepers"]}|} in
  List.iter (fun (method_, path) ->
    check int "no credential" 401 (dispatch ~method_ ~body router path).status;
    check int "invalid credential" 401 (dispatch ~method_ ~headers:bad ~body router path).status;
    check int "a Worker reads no settings file" 403
      (dispatch ~method_ ~headers:worker ~body router path).status)
    [ "GET", items; "POST", export; "POST", preview; "POST", apply
    ; "POST", workflow "export"; "POST", workflow "draft"; "POST", workflow "preview"; "POST", workflow "apply"
    ; "POST", workflow "output-options"; "POST", workflow "output-draft"
    ; "POST", secrets "export"; "POST", secrets "preview"; "POST", secrets "apply" ];
  let uncached label response =
    check bool label true (List.mem ("cache-control", "no-store") response.headers) in
  let open Yojson.Safe.Util in
  let listed = dispatch ~headers:admin router items in
  check int "Admin lists the items" 200 listed.status;
  uncached "the list is uncached" listed;
  check (list string) "every item, in the write order" (List.map Settings_item.to_string Settings_item.all)
    (Yojson.Safe.from_string listed.body |> member "items" |> to_list
     |> List.map (fun row -> row |> member "item" |> to_string));
  let post_to path body = dispatch ~method_:"POST" ~headers:admin_post ~body router path in
  let unknown_target =
    post_to (workflow "draft")
      {|{"patch":"morning","wake":"now","schedules":[{"id":"missing","keeper":"alpha"}]}|}
  in
  check int "a draft needs an actual schedule" 400 unknown_target.status;
  uncached "draft replies are uncached" unknown_target;
  let options = post_to (workflow "output-options") {|{"extra":true}|} in
  check int "options take no input" 400 options.status;
  uncached "output options are uncached" options;
  let stale_output =
    post_to (workflow "output-draft")
      {|{"patch":"morning","installation_id":"missing","run_id":"office","output":"grade","enabled":true,"keeper":"alpha","instructions":"Judge."}|}
  in
  check int "draft only for a current assignment" 400 stale_output.status;
  uncached "output drafts are uncached" stale_output;
  let post = post_to export in
  let exported = post body in
  check int "Admin export" 200 exported.status;
  uncached "the settings file is uncached" exported;
  let bundle = match Settings_bundle.of_yojson (Yojson.Safe.from_string exported.body |> member "bundle") with
    | Ok bundle -> bundle
    | Error error -> fail (Settings_bundle.error_to_string error) in
  check (option (list (pair string string))) "the declaration crosses the route whole"
    (Some [ "alpha.toml", declaration ])
    (Settings_bundle.find_section bundle Settings_item.Keepers
     |> Option.map (fun (section : Settings_bundle.section) ->
       List.map (fun (document : Settings_bundle.document) ->
         Settings_bundle.Document_name.to_string document.name, document.content) section.documents));
  List.iter (fun body -> check int body 400 (post body).status)
    [ "{}"; {|{"items":[]}|}; {|{"items":["everything"]}|}; "not json" ];
  let file = Settings_bundle.to_yojson bundle in
  let send path fields = post_to path (Yojson.Safe.to_string (`Assoc (("bundle", file) :: fields))) in
  let row response =
    match Yojson.Safe.from_string response.body |> member "rows" |> to_list with
    | [ row ] -> row
    | rows -> fail (Printf.sprintf "%d rows" (List.length rows)) in
  let previewed = send preview [] in
  check int "Admin previews the file" 200 previewed.status;
  uncached "the preview is uncached" previewed;
  check string "the file of this server changes nothing here" "same"
    (row previewed |> member "standing" |> member "kind" |> to_string);
  let chosen seen = `Assoc [ "item", `String "keepers"; "name", `String "alpha.toml"; "seen", seen ] in
  let seen = row previewed |> member "seen" in
  let applied = send apply [ "selected", `List [ chosen seen ] ] in
  check int "Admin applies a document" 200 applied.status;
  uncached "the outcome is uncached" applied;
  check string "and reads what became of it" "unchanged"
    (row applied |> member "outcome" |> member "kind" |> to_string);
  List.iter (fun selected ->
    check int "a choice that does not read writes nothing" 400
      (send apply [ "selected", `List selected ]).status)
    [ []; [ chosen (`Int 1) ]; [ chosen (`String "cut") ]; [ chosen seen; chosen seen ] ];
  let workflow_file = post_to (workflow "export") body in
  check int "workflow export" 200 workflow_file.status;
  uncached "workflow export is uncached" workflow_file;
  let toml = Yojson.Safe.from_string workflow_file.body |> member "toml" |> to_string in
  let post_workflow name toml fields =
    post_to (workflow name) (Yojson.Safe.to_string (`Assoc (("toml", `String toml) :: fields)))
  in
  let unchanged = post_workflow "preview" toml [] in
  check int "workflow preview" 200 unchanged.status;
  uncached "workflow preview is uncached" unchanged;
  check string "Keeper round-trips without changes" "same"
    (row unchanged |> member "standing" |> member "kind" |> to_string);
  let changed = "version = 1\n[keepers]\nalpha = '''\n[keeper]\ninstructions = \"Second edition\"\nalways_allow = false\n'''\n" in
  let new_patch = {|version = 1
[patches]
daily = '''
[patch]
name = "Morning"
enabled = false
operator_authority = true
[[cables]]
id = "start"
from = "schedule:daily.out.tick"
to = "keeper:alpha.in.inbox"
wake = "now"
when = "any"
'''
|} in
  let reviewed = post_workflow "preview" new_patch [] in
  check int "new patch preview" 200 reviewed.status;
  check string "the name of the patch save group" "patches" (row reviewed |> member "save_group" |> to_string);
  (match Yojson.Safe.from_string reviewed.body |> member "patches" |> to_list with
   | [patch] ->
     check string "the patch that will be stored" "daily.toml" (patch |> member "name" |> to_string);
     check bool "still off" false (patch |> member "enabled" |> to_bool);
     check bool "the authority is explicit even before activation" true (patch |> member "operator_authority" |> to_bool);
     check int "one cable" 1 (patch |> member "cables" |> to_int)
   | _ -> fail "a new patch needs one preview");
  let seen_workflow = row (post_workflow "preview" changed []) |> member "seen" in
  let accept text =
    post_workflow "apply" text [ "selected", `List [ chosen seen_workflow ] ]
  in
  check int "unknown workflow fields cannot be applied" 400 (accept (changed ^ "\n[[typo]]\n")).status;
  let wrote = accept changed in
  check int "workflow apply" 200 wrote.status;
  uncached "the workflow outcome is uncached" wrote;
  check string "updated through the Keeper save" "written"
    (row wrote |> member "outcome" |> member "kind" |> to_string);
  check string "the old comparison cannot replace the update" "conflict"
    (row (accept toml) |> member "outcome" |> member "kind" |> to_string);
  check string "read back the new Keeper" "same"
    (row (post_workflow "preview" changed []) |> member "standing" |> member "kind" |> to_string);
  let secret_env = Keeper_secret_projection.set_env_entry ~base_path ~keeper_name:"alpha"
    ~scope:Keeper_secret_projection.Keeper_secret ~name:"FIXTURE" ~value:"fixture-value" in
  check (result unit string) "the Keeper has a secret" (Ok ()) secret_env;
  let sealed passphrase =
    post_to (secrets "export")
      (Printf.sprintf {|{"groups":["keeper_values"],"passphrase":%S}|} passphrase) in
  check int "a short passphrase seals nothing" 400 (sealed "short").status;
  let secrets_file = sealed "correct horse battery" in
  check int "Admin seals the secrets" 200 secrets_file.status;
  uncached "the secrets file is uncached" secrets_file;
  let secrets_json = Yojson.Safe.from_string secrets_file.body in
  check (list string) "the answer names what the file holds" [ "alpha: FIXTURE" ]
    (secrets_json |> member "names" |> to_list |> List.map to_string);
  let read_secrets passphrase =
    post_to (secrets "preview")
      (Yojson.Safe.to_string
         (`Assoc [ "file", secrets_json |> member "file"; "passphrase", `String passphrase ])) in
  check int "another passphrase reads nothing" 400 (read_secrets "correct horse batterz").status;
  let secrets_read = read_secrets "correct horse battery" in
  check int "Admin opens the secrets" 200 secrets_read.status;
  check string "they are here already" "same"
    (row secrets_read |> member "standing" |> member "kind" |> to_string);
  List.iter (fun response ->
    check bool "no answer holds the value, plain or in Base64" false
      (String_util.contains_substring response.body "fixture-value"
       || String_util.contains_substring response.body (Base64.encode_string "fixture-value")))
    [ secrets_file; secrets_read ];
  check_workflow_output_drafts ~config_root ~post:(fun endpoint -> post_to (workflow endpoint)) ~uncached;
  write "broken.toml" "[keeper]\ninstructions = [\n";
  let failed = post body in
  check int "a broken declaration is not left out" 422 failed.status;
  uncached "an error is uncached" failed
;;

(* Every sync and every save reads the stored list again, so a request stores
   only what that reading takes. *)
let test_repository_routes_store_what_they_judged () =
  with_authentication @@ fun ~base_path ~fx ~clock:_ ->
  let headers = Masc_test_rbac_fixture.admin_headers ~unsafe:true fx in
  let router = Server_routes_http_routes_repositories.add_routes (Router.create ()) in
  let all = "/api/v1/repositories" in
  let tool = all ^ "/tool" in
  let send method_ path body = dispatch ~method_ ~headers ~body router path in
  let check_stored label expected =
    match Repo_store.load_all ~base_path with
    | Error detail -> fail detail
    | Ok (catalog : Repo_store.catalog) ->
      check (list (triple string string int)) label expected
        (List.map
           (fun (row : Repo_manager_types.repository) ->
              row.id, (row.url :> string), (row.sync_interval :> int))
           catalog.repositories)
  in
  let created =
    send "POST" all
      {|{"id":"tool","url":" https://fixture.invalid/tool.git","sync_interval":60}|}
  in
  check int ("created: " ^ created.body) 200 created.status;
  let stored = [ "tool", "https://fixture.invalid/tool.git", 60 ] in
  check_stored "the address is the one that was judged" stored;
  List.iter
    (fun (method_, path, body) ->
       check int (method_ ^ " " ^ body) 400 (send method_ path body).status)
    [ "POST", all, {|{"id":"other","url":"https://fixture.invalid/other.git","sync_interval":-1}|}
    ; "POST", all, {|{"id":"other","url":"-x"}|}
    ; "PUT", tool, {|{"sync_interval":-1}|}
    ; "PUT", tool, {|{"url":" "}|}
    ];
  check_stored "a refused request stores nothing" stored;
  check int "a change that is taken" 200
    (send "PUT" tool {|{"url":" https://fixture.invalid/moved.git ","sync_interval":0}|}).status;
  check_stored "is stored as it was judged" [ "tool", "https://fixture.invalid/moved.git", 0 ]
;;

(* A delete that went through and a delete that was refused both ask for an
   audit row. When that fails, the answer says so, as after a create and a
   save. *)
let test_skill_delete_says_whether_its_audit_row_was_written () =
  with_authentication @@ fun ~base_path ~fx ~clock:_ ->
  let write path content =
    Fs_compat.mkdir_p (Filename.dirname path);
    match Fs_compat.save_file_atomic path content with
    | Ok () -> ()
    | Error detail -> fail detail
  in
  write
    (Filename.concat
       (Config_dir_resolver.base_path_config_root ~cwd:base_path base_path)
       Config_dir_resolver.runtime_toml_filename)
    "[skills]\n\
     resource-read-max-bytes = 16384\n\n\
     [[skills.sources]]\n\
     id = \"workspace\"\n\
     anchor = \"base-path\"\n\
     path = \"skills\"\n\
     access = \"read-write\"\n";
  write
    (Filename.concat base_path "skills/sample/SKILL.md")
    "---\nname: sample\ndescription: A fixture.\n---\nbody\n";
  Masc_test_deps.with_workspace base_path @@ fun () ->
  (match Server_skill_snapshot_runtime.refresh ~base_path with
   | Ok _ -> ()
   | Error detail -> fail detail);
  let reference =
    match Server_skill_snapshot_runtime.lookup ~base_path with
    | Ok (Server_skill_snapshot_runtime.Ready { snapshot; config_path = _ }) ->
      (match Skill_catalog_snapshot.effective_entries snapshot with
       | [ entry ] -> Skill_reference.to_yojson (Skill_catalog_snapshot.entry_reference entry)
       | entries -> failf "expected one Skill, got %d" (List.length entries))
    | Ok
        ( Server_skill_snapshot_runtime.Not_registered
        | Server_skill_snapshot_runtime.Uninitialized ) ->
      fail "the catalog was not published"
    | Error error -> fail (Server_skill_snapshot_runtime.error_to_string error)
  in
  let router = Server_routes_http_routes_skills.add_routes (Router.create ()) in
  let delete audit_append =
    Dated_jsonl.set_append_guard audit_append;
    let response =
      Fun.protect
        ~finally:(fun () -> Dated_jsonl.set_append_guard (fun append -> append ()))
        (fun () ->
           dispatch
             ~method_:"DELETE"
             ~headers:(Masc_test_rbac_fixture.admin_headers ~unsafe:true fx)
             ~body:
               (Yojson.Safe.to_string
                  (`Assoc [ "reference", reference; "confirmed", `Bool true ]))
             router
             "/api/v1/skills/editor")
    in
    ( response.status
    , Yojson.Safe.from_string response.body
      |> Yojson.Safe.Util.member "audit_status"
      |> Yojson.Safe.Util.to_string_option )
  in
  let fails _append = failwith "fixture audit store" in
  check (pair int (option string)) "deleted, and the row is unconfirmed"
    (200, Some "unconfirmed") (delete fails);
  check (pair int (option string)) "refused, and the row is unconfirmed"
    (404, Some "unconfirmed") (delete fails);
  check (pair int (option string)) "refused, and the row was written"
    (404, Some "audit_call_returned") (delete (fun append -> append ()))
;;

(* The page and the commands come with the server.
   Public ES module requests carry no bearer header; private documents and
   commands require Admin under unified Multi_account RBAC. *)
let test_music_studio_routes () =
  with_authentication @@ fun ~base_path ~fx ~clock:_ ->
  let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
  let admin = Masc_test_rbac_fixture.admin_headers fx in
  let bad = [ "authorization", "Bearer invalid-studio-token" ] in
  let bin = Filename.concat base_path "bin" in
  Unix.mkdir bin 0o700;
  let previous = Sys.getenv_opt "PATH" in
  Fun.protect ~finally:(fun () ->
    match previous with None -> Unix.unsetenv "PATH" | Some path -> Unix.putenv "PATH" path)
  @@ fun () ->
  Unix.putenv "PATH" bin;
  let router = Server_routes_http_routes_music.add_routes (Router.create ()) in
  let capabilities = "/api/v1/music/capabilities" and command = "/api/v1/music/command" in
  List.iter (fun (method_, path) ->
    check int "missing credential" 401 (dispatch ~method_ router path).status;
    check int "invalid credential" 401 (dispatch ~method_ ~headers:bad router path).status;
    check int "worker cannot access operator songs" 403 (dispatch ~method_ ~headers:worker router path).status)
    [ "GET", capabilities; "POST", command ];
  let caps () =
    let response = dispatch ~headers:admin router capabilities in
    check int "operator can inspect capability" 200 response.status;
    check bool "capabilities are uncached" true (List.mem ("cache-control", "no-store") response.headers);
    Yojson.Safe.from_string response.body in
  let open Yojson.Safe.Util in
  check bool "no Node program, no Studio" false (caps () |> member "installed" |> to_bool);
  (* A request that changes something with a session cookie carries the
     session's CSRF token; without it the request is refused before the route. *)
  let admin_post = Masc_test_rbac_fixture.admin_headers ~unsafe:true fx in
  check int "a command is refused" 503
    (dispatch ~method_:"POST" ~headers:admin_post router command).status;
  let node = Filename.concat bin "node" in
  Out_channel.with_open_bin node ignore;
  Unix.chmod node 0o700;
  (* A test build may carry no Studio: dune does not make it. *)
  let has_studio = List.exists (fun (file : Lane_addon_carried.file) ->
    String.equal file.path "studio/studio-command.mjs")
    (Lane_addon_carried.package_files Lane_addon_carried.Music_studio) in
  let available = caps () in
  check bool "what the build carries decides" has_studio (available |> member "installed" |> to_bool);
  check int "Studio alone grants no Lane" 0 (List.length (available |> member "lanes" |> to_list));
  check string "capability identifies its actual workspace" (Unix.realpath (Filename.concat base_path ".masc"))
    (available |> member "workspace" |> member "masc_root" |> to_string);
  let page = dispatch router
      ("/api/v1/music/assets/" ^ Server_routes_http_routes_music.For_testing.revision ^ "/studio.css") in
  check int "the page is public where there is one" (if has_studio then 200 else 404) page.status
;;

(* What the package has to hold, and what the browser gets of it. *)
let test_music_studio_package () =
  let module Music = Server_routes_http_routes_music.For_testing in
  let file path : Lane_addon_carried.file = { path; contents = "bytes of " ^ path } in
  let whole = List.map file
      ["lane.toml"; "studio/part-1.mjs"; "studio/studio-command.mjs"; "studio/studio.css"; "studio/studio.mjs";
       "studio/playback-worker.mjs"] in
  let without name = List.filter (fun (file : Lane_addon_carried.file) -> not (String.equal file.path name)) whole in
  let node = Some "/bin/node" in
  check bool "the page, the program and Node" true (Music.studio ~files:whole ~node = Ok "/bin/node");
  check bool "no Node" true (Music.studio ~files:whole ~node:None = Error Music.Node);
  List.iter (fun name ->
    check bool (name ^ " is missing") true (Music.studio ~files:(without name) ~node = Error Music.Studio))
    ["studio/studio-command.mjs"; "studio/studio.css"; "studio/studio.mjs"];
  let asked revision name = Music.asked_page_file ~files:whole (revision ^ "/" ^ name) |> Option.map snd in
  check (option string) "the page" (Some "bytes of studio/studio.css") (asked Music.revision "studio.css");
  let worker = Music.revision ^ "/playback-worker.mjs" in
  check (option (pair string string)) "the MIDI worker belongs to this build"
    (Some ("text/javascript", "bytes of studio/playback-worker.mjs"))
    (Music.asked_page_file ~files:whole worker);
  let prior = without "studio/playback-worker.mjs" in
  check bool "the page can prepare a song without the worker" true (Music.studio ~files:prior ~node = Ok "/bin/node");
  check (option (pair string string)) "no worker in the older package" None (Music.asked_page_file ~files:prior worker);
  check (option string) "worker of a different revision" None (asked (String.make 64 '0') "playback-worker.mjs");
  check (option string) "a page of another build" None (asked (String.make 64 '0') "studio.css");
  List.iter (fun name -> check (option string) (name ^ " is not for the browser") None (asked Music.revision name))
    ["studio-command.mjs"; "part-1.mjs"; "../lane.toml"; ""]
;;

(* The page's player gets an instrument of the SoundFont that the workspace
   plays with, and keeps it until that file is another one, or the server's
   program, whose rules cut it out. *)
let test_music_instrument_route () =
  with_authentication @@ fun ~base_path ~fx ~clock:_ ->
  let admin = Masc_test_rbac_fixture.admin_headers fx in
  let router = Server_routes_http_routes_music.add_routes (Router.create ()) in
  let at bank program = Printf.sprintf "/api/v1/music/instruments/%s/%s" bank program in
  let get ?(headers = []) bank program = dispatch ~headers:(headers @ admin) router (at bank program) in
  let code response =
    Yojson.Safe.Util.(Yojson.Safe.from_string response.body |> member "code" |> to_string) in
  check int "missing credential" 401 (dispatch router (at "0" "0")).status;
  let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
  check int "worker cannot read it" 403 (dispatch ~headers:worker router (at "0" "0")).status;
  let refused what status expected response =
    check int what status response.status;
    check string what expected (code response) in
  refused "no SoundFont is set" 404 "no_soundfont" (get "0" "0");
  let config = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  Fs_compat.mkdir_p (Filename.dirname config);
  let write path data = Out_channel.with_open_bin path (fun ch -> output_string ch data) in
  let font = Filename.concat base_path "band.sf2" in
  let settings = if Sys.file_exists config then In_channel.with_open_bin config In_channel.input_all else "" in
  write config (Printf.sprintf "%s\n[tui]\nmidi_soundfont = %S\n" settings font);
  refused "the file is not there" 503 "soundfont_unreadable" (get "0" "0");
  write font "not a font";
  refused "the file is no SoundFont" 503 "soundfont_unreadable" (get "0" "0");
  let rec good () =
    let file = Random_font.font () in
    match Soundfont_instrument.cut ~slice:(String.sub file) ~size:(String.length file) ~bank:0 ~program:0 with
    | Ok instrument -> file, instrument
    | Error _ -> good () in
  let file, instrument = good () in
  write font file;
  let first = get "0" "0" in
  check int "an instrument" 200 first.status;
  check string "it is the one that was cut out" instrument first.body;
  let tag response = List.assoc "etag" response.headers in
  let held = get ~headers:[ "if-none-match", tag first ] "0" "0" in
  check int "the page has it already" 304 held.status;
  check string "nothing is sent again" "" held.body;
  check bool "another instrument has another tag" false (String.equal (tag first) (tag (get "0" "1")));
  write font (file ^ "\000");
  check int "another file is sent" 200 (get ~headers:[ "if-none-match", tag first ] "0" "0").status;
  let read ?(holding = "") executable =
    match Server_routes_http_routes_music.For_testing.read_instrument ~executable
        ~holds_tag:(String.equal holding) ~path:font ~bank:0 ~program:0 with
    | Ok (etag, bytes) -> etag, Option.is_some bytes
    | Error _ -> fail "the instrument was read before" in
  let old_tag, sent = read (Some "old") in
  check bool "a page without it gets it" true sent;
  check bool "the same program sends nothing again" false (snd (read ~holding:old_tag (Some "old")));
  check bool "another program sends it again" true (snd (read ~holding:old_tag (Some "new")));
  check string "a program that cannot be read has the instrument's own tag"
    (Http_server_eio.Response.etag_of_body (get "0" "0").body) (fst (read None));
  List.iter (fun (bank, program) -> refused "no such instrument" 404 "missing" (get bank program))
    [ "129", "0"; "0", "128"; "-1", "0"; "00", "0"; "0x1", "0"; "", "0"; "0", "0/1" ]
;;

let test_music_lane_selection () =
  let name = "music-studio" in
  let carried = Lane_addon_config.Carried Lane_addon_carried.Music_studio in
  let worker = ["masc-addon-worker"; name] in
  let songs_of workspace = ["--project-root"; workspace ^ "/.masc/music/projects"] in
  let bound package_source command = Server_routes_http_routes_music.For_testing.holds_these_songs
      ~masc_root:"/B/.masc" ~package_source ~command in
  check bool "this build's worker with B's songs" true (bound carried (worker @ songs_of "/B"));
  check bool "A's declaration copied into B" false (bound carried (worker @ songs_of "/A"));
  check bool "no songs named" false (bound carried worker);
  check bool "a copy that the operator placed" false
    (bound Lane_addon_config.Manifest_path (worker @ songs_of "/B"));
  let owner = Lane_addon_retained_binding.{id=name;source_path="/workspace/music.toml";revision="applied"} in
  let live : Lane_addon_inventory.inventory_instance = {
    instance_id="worker";incarnation="worker";run_id=name;package_id=name;title="Music Studio";
    package_revision="0.2.0";ui_category=None;configuration=Some owner;presence=Live;phase=Attached } in
  let select ?(ready=true) instances =
    Server_routes_http_routes_music.For_testing.active_lane ~ready:(fun _ -> ready) instances
    |> Option.map (fun (i : Lane_addon_inventory.inventory_instance) -> i.instance_id) in
  check (option string) "matching current worker" (Some "worker") (select [live]);
  check (option string) "during observation" (Some "worker") (select [{live with phase=Observing}]);
  check (option string) "disabled, replaced or starting at live confirmation" None (select ~ready:false [live]);
  check (option string) "ambiguous active owner" None (select [live;{live with instance_id="duplicate"}]);
  List.iter (fun (label, row) -> check (option string) label None (select [row]))
    ["retained", {live with presence=Retained}; "stopping", {live with phase=Detaching};
     "stopped", {live with phase=Detached}; "failed", {live with phase=Failed "worker exited"};
     "manually attached", {live with configuration=None}; "other run", {live with run_id="other"};
     "other declaration", {live with configuration=Some {owner with id="other"}};
     "other package", {live with package_id="other"}]
;;

(* The status each kind answers with no credential, a Player credential, a
   Worker PAT, and an Admin session. Both routers must agree, and these are
   what they agree on under unified Multi_account RBAC. *)
let expected_status =
  [ "always_public", (200, 200, 200, 200)
  ; "self_authenticated", (200, 200, 200, 200)
  ; "ready_read_signed_in", (401, 403, 200, 200)
  ; "ready_read_on_canonical_host", (401, 403, 200, 200)
  ; "ready_read_anyone", (200, 200, 200, 200)
  ; "ready_read_on_canonical_host_anyone", (200, 200, 200, 200)
  ; "read_auth", (401, 403, 200, 200)
  ; "permission", (401, 403, 403, 200)
  ; "token_permission", (401, 403, 403, 200)
  ; "private_token_permission", (401, 403, 403, 200)
  ; "tool", (401, 403, 200, 200)
  ; "tool_actor", (401, 403, 200, 200)
  ]
;;

let test_typed_routes_answer_like_the_wrapper_by_hand () =
  with_authentication
  @@ fun ~base_path:_ ~fx ~clock:_ ->
  let player = Masc_test_rbac_fixture.player_credential_headers fx.player_credential in
  let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
  let admin = Masc_test_rbac_fixture.admin_headers fx in
  let typed =
    List.fold_left (fun r (_, typed, _) -> typed r) (Router.create ()) dispatch_kinds
  in
  let by_hand =
    List.fold_left (fun r (_, _, by_hand) -> by_hand r) (Router.create ()) dispatch_kinds
  in
  List.iter
    (fun (name, _, _) ->
       let none_status, player_status, worker_status, admin_status =
         List.assoc name expected_status
       in
       List.iter
         (fun (who, headers, status) ->
            let label = name ^ " with " ^ who in
            let answered = dispatch ~headers typed (path_of name) in
            let expected = dispatch ~headers by_hand (path_of name) in
            check string label (show_response expected) (show_response answered);
            check int (label ^ " status") status answered.status)
         [ "no credential", [], none_status
         ; "a player credential", player, player_status
         ; "a worker PAT", worker, worker_status
         ; "an admin session", admin, admin_status
         ])
    dispatch_kinds
;;

let test_a_read_leaves_the_operation_quota_alone () =
  with_authentication @@ fun ~base_path:_ ~fx ~clock:_ ->
  let read = Server_route.Permission Masc_domain.CanReadState in
  let routes =
    Router.create ()
    |> Server_route.get read "/read" (on_state "read")
    |> Server_route.post read "/read" (on_state "read")
    |> Server_route.get (Server_route.Tool { tool_name = "masc_status" })
         "/operation" (on_state "operation")
  in
  let worker_token = Authz_credential_token.Pat.to_string fx.worker_pat in
  let ask ?method_ path =
    (dispatch ?method_ ~headers:(Masc_test_rbac_fixture.pat_headers fx.worker_pat) routes path)
      .status
  in
  let key =
    match Rate_limit.agent_key_of_token_or_name ~token:worker_token () with
    | Some key -> key
    | None -> fail "worker has no quota key"
  in
  (* [remaining] adds the refill since the last write (20 tokens/s), so two
     readings can differ with no charge. The stored bucket changes only when
     [check] runs, so it is compared instead. *)
  let limiter = Rate_limit.For_testing.agent_global () in
  let stored () = Rate_limit.For_testing.stored_bucket limiter ~key in
  let charged_once what ask =
    let before = stored () in
    check int (what ^ " is answered") 200 (ask ());
    check bool (what ^ " takes one operation") true
      (Rate_limit.For_testing.checked_exactly_once limiter ~key ~before)
  in
  let before = stored () in
  check int "the first read is answered" 200 (ask "/read");
  check int "the second read is answered" 200 (ask "/read");
  check bool "reads leave the operation bucket alone" true (stored () = before);
  charged_once "a tool" (fun () -> ask "/operation");
  charged_once "a POST to the same path" (fun () -> ask ~method_:"POST" "/read")
;;

(* Exercise the production subpath dispatcher. Invalid cursors/identities stop
   at input validation (400), proving admission without dispatching a turn or
   modifying an operation. Checking only a permission value missed #26364. *)
let keeper_operation_reads keeper =
  [ Printf.sprintf "/api/v1/keepers/%s/chat/operations?state=queued&after_sequence=-1" keeper
  ; Printf.sprintf "/api/v1/keepers/%s/chat/operations?state=queued&after_sequence=0x10" keeper
  ; Printf.sprintf "/api/v1/keepers/%s/chat/operations?state=queued&after_sequence=01" keeper
  ; Printf.sprintf "/api/v1/keepers/%s/chat/operations/%%21" keeper
  ]
;;

let keeper_operation_writes keeper =
  List.map
    (fun action -> Printf.sprintf "/api/v1/keepers/%s/chat/operations/%%21/%s" keeper action)
    [ "edit"; "move-to-end"; "cancel"; "retry-preparation" ]
;;

let keeper_reasoning_reads keeper =
  [ Printf.sprintf "/api/v1/keepers/%s/chat/events?operation_id=%%21" keeper
  ; Printf.sprintf "/api/v1/keepers/%s/chat/operations/%%21/native-calls" keeper
  ; Printf.sprintf "/api/v1/keepers/%s/chat/operations/%%21/native-calls/call/events" keeper
  ]
;;

let test_keeper_queue_controls_preserve_token_and_reasoning_authority () =
  with_authentication
  @@ fun ~base_path:_ ~fx ~clock ->
  Masc_test_rbac_fixture.create_person_keeper
    fx
    ~owner:fx.worker_user_id
    ~keeper_id:"beta"
    ~engine_name:"beta";
  let worker = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
  let admin_get = Masc_test_rbac_fixture.admin_headers fx in
  let admin_post =
    Masc_test_rbac_fixture.admin_headers ~origin:"http://127.0.0.1:8935" ~unsafe:true fx
  in
  let bad = [ "authorization", "Bearer invalid-token" ] in
  Eio.Switch.run @@ fun sw ->
  let routes = Server_routes_http_routes_keepers.add_routes ~sw ~clock (Router.create ()) in
  (* Operator Keeper "alpha": Admin reaches input validation (400); Worker is denied (403). *)
  List.iter (fun (headers_get, headers_post, expected) ->
    List.iter (fun path ->
      check int "operator keeper operation read enforces RBAC" expected
        (dispatch ~headers:headers_get routes path).status) (keeper_operation_reads "alpha");
    List.iter (fun path ->
      check int "operator keeper queue control enforces RBAC" expected
        (dispatch ~method_:"POST" ~headers:headers_post routes path).status)
      (keeper_operation_writes "alpha"))
    [ [], [], 401; bad, bad, 401; worker, worker, 403; admin_get, admin_post, 400 ];
  List.iter (fun path ->
    check int "worker cannot read operator keeper reasoning" 403
      (dispatch ~headers:worker routes path).status;
    check int "admin reasoning read reaches input validation" 400
      (dispatch ~headers:admin_get routes path).status) (keeper_reasoning_reads "alpha");
  (* Person Keeper "beta" owned by Worker: Owner reaches input validation (400); Admin is denied (403, D4). *)
  List.iter (fun path ->
    check int "owner reads own person keeper operations" 400
      (dispatch ~headers:worker routes path).status;
    check int "admin denied person keeper operations (D4)" 403
      (dispatch ~headers:admin_get routes path).status) (keeper_operation_reads "beta");
  List.iter (fun path ->
    check int "owner mutates own person keeper queue" 400
      (dispatch ~method_:"POST" ~headers:worker routes path).status;
    check int "admin denied person keeper queue mutation (D4)" 403
      (dispatch ~method_:"POST" ~headers:admin_post routes path).status)
    (keeper_operation_writes "beta")
;;

(* ---- the canonical-host redirect runs before the public read ---- *)

let location_of response = List.assoc_opt "location" response.headers

let page_routes () =
  Router.create ()
  |> Server_route.get
       (Server_route.Ready_read_on_canonical_host
          { reader = Route_access.Signed_in })
       "/page"
       (on_state "page")
  |> Server_route.get
       (Server_route.Ready_read_on_canonical_host
          { reader = Route_access.Anyone })
       "/open_page"
       (on_state "open_page")
  |> Server_route.get Server_route.Ready_read_signed_in "/plain" (on_state "plain")
;;

let check_redirected label response ~target =
  check int (label ^ ": status") 302 response.status;
  check (option string) (label ^ ": location") (Some ("http://127.0.0.1:8935" ^ target)) (location_of response)
;;

(* A request that names [localhost] is redirected whatever state the server is in.
   [Ready_read_signed_in] alone is not that: it answers 503 until the server is ready. *)
let test_alias_host_is_redirected_while_the_server_is_not_ready () =
  Eio_main.run @@ fun _env ->
  Masc_test_rbac_fixture.with_fixture (fun fx ->
    let previous_state = Server_auth.For_testing.snapshot_server_state () in
    Fun.protect
      ~finally:(fun () -> Server_auth.For_testing.restore_server_state previous_state)
      (fun () ->
        Server_auth.clear_server_state ();
        let routes = page_routes () in
        let reader = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
        check_redirected "alias host" (dispatch ~host:"localhost" routes "/page") ~target:"/page";
        check int "canonical host" 503 (dispatch ~headers:reader routes "/page").status;
        check_redirected
          "ready read for anyone, alias host"
          (dispatch ~host:"localhost" routes "/open_page")
          ~target:"/open_page";
        check int "ready read for anyone, canonical host" 503 (dispatch routes "/open_page").status;
        check int "Ready_read_signed_in alone, alias host" 503
          (dispatch ~host:"localhost" ~headers:reader routes "/plain").status))
;;

(* The same for the workspace precondition of a read: with one of its two
   parameters, or with values that do not match, an alias host is redirected and
   the canonical host gets the answer of the public read. *)
let test_alias_host_is_redirected_before_the_workspace_precondition () =
  with_authentication
  @@ fun ~base_path:_ ~fx ~clock:_ ->
  let routes = page_routes () in
  let reader = Masc_test_rbac_fixture.pat_headers fx.worker_pat in
  let one_parameter = "?expected_base_path=/x" in
  let mismatch = "?expected_base_path=/nowhere&expected_masc_root=/nowhere/.masc" in
  List.iter
    (fun (label, query, canonical_status) ->
       check_redirected
         (label ^ ", alias host")
         (dispatch ~host:"localhost" routes ("/page" ^ query))
         ~target:("/page" ^ query);
       check int (label ^ ", canonical host") canonical_status
         (dispatch ~headers:reader routes ("/page" ^ query)).status;
       check
         int
         (label ^ ", Ready_read_signed_in alone, alias host")
         canonical_status
         (dispatch ~host:"localhost" ~headers:reader routes ("/plain" ^ query)).status)
    [ "one parameter", one_parameter, 400; "values that do not match", mismatch, 409 ]
;;

(* ---- one table: the log and the index ---- *)

(* What dispatch does with a method and a path. A matched route is told by its
   access: the route itself holds a handler and cannot be compared. *)
let resolved routes method_ path =
  match Router.resolve routes (Httpun.Request.create method_ path) with
  | `Matched route -> `Matched route.Router.access
  | `Method_not_allowed -> `Method_not_allowed
  | `Not_found -> `Not_found
;;

let ready_read_signed_in = `Matched (Route_access.Ready_read Route_access.Signed_in)
let read_auth = `Matched Route_access.Read_auth

(* A router that was passed to a registration function and is used afterwards
   describes the same table in the list, the count and the lookup. *)
let test_older_reference_sees_the_table () =
  let first =
    Server_route.get Server_route.Always_public "/a" plain_handler (Router.create ())
  in
  let second = Server_route.get Server_route.Read_auth "/b" state_handler first in
  check int "count" 2 (Router.route_count first);
  check int "list" 2 (List.length (Router.routes first));
  check bool "lookup" true (resolved first `GET "/b" = read_auth);
  check int "the newer reference agrees" (Router.route_count second) (Router.route_count first)
;;

let test_the_later_registration_wins () =
  let routes =
    Router.create ()
    |> Server_route.get (Server_route.Permission Masc_domain.CanAdmin) "/p" state_handler
    |> Server_route.get Server_route.Ready_read_signed_in "/p" state_handler
  in
  check int "both registrations are logged" 2 (List.length (Router.routes routes));
  check bool "dispatch uses the later one" true (resolved routes `GET "/p" = ready_read_signed_in)
;;

let test_replaced_for_some_methods_only () =
  let routes =
    Router.create ()
    |> Server_route.add Server_route.Read_auth ~path:"/m" ~methods:[ `GET; `POST ] state_handler
    |> Server_route.get Server_route.Ready_read_signed_in "/m" state_handler
  in
  check bool "GET goes to the later route" true (resolved routes `GET "/m" = ready_read_signed_in);
  check bool "POST goes to the earlier route" true (resolved routes `POST "/m" = read_auth)
;;

let test_exact_and_prefix_both_apply () =
  let routes =
    Router.create ()
    |> Server_route.prefix_get Server_route.Read_auth "/a/" state_handler
    |> Server_route.get Server_route.Ready_read_signed_in "/a/b" state_handler
  in
  check bool "the exact path beats the prefix" true (resolved routes `GET "/a/b" = ready_read_signed_in);
  check bool "another path under the prefix" true (resolved routes `GET "/a/c" = read_auth)
;;

let test_prefix_precedence () =
  let same_prefix =
    Router.create ()
    |> Server_route.prefix_get Server_route.Read_auth "/a/" state_handler
    |> Server_route.prefix_get Server_route.Ready_read_signed_in "/a/" state_handler
  in
  check bool "equal prefixes: the newest" true (resolved same_prefix `GET "/a/x" = ready_read_signed_in);
  let longest_first =
    Router.create ()
    |> Server_route.prefix_get Server_route.Ready_read_signed_in "/a/b/" state_handler
    |> Server_route.prefix_get Server_route.Read_auth "/a/" state_handler
  in
  let longest_last =
    Router.create ()
    |> Server_route.prefix_get Server_route.Read_auth "/a/" state_handler
    |> Server_route.prefix_get Server_route.Ready_read_signed_in "/a/b/" state_handler
  in
  List.iter
    (fun (name, routes) ->
       check bool (name ^ ": the longest prefix wins") true (resolved routes `GET "/a/b/x" = ready_read_signed_in);
       check bool (name ^ ": the shorter prefix elsewhere") true (resolved routes `GET "/a/z" = read_auth))
    [ "longest registered first", longest_first; "longest registered last", longest_last ]
;;

let test_unindexed_method_is_not_dispatched () =
  let routes =
    Router.create ()
    |> Server_route.add Server_route.Always_public ~path:"/h" ~methods:[ `HEAD ] plain_handler
  in
  check int "logged" 1 (List.length (Router.routes routes));
  check bool "dispatch does not reach it" true (resolved routes `HEAD "/h" = `Method_not_allowed)
;;

let () =
  run
    "server_route"
    [ ( "route table"
      , [ test_case "each kind is recorded on the route" `Quick test_records_the_kind
        ; test_case
            "access is what the registration records"
            `Quick
            test_access_matches_the_registered_kind
        ; test_case "method and kind follow the function" `Quick test_method_and_kind
        ; test_case
            "ws_get records the upgrade reason"
            `Quick
            test_ws_get_records_the_upgrade_reason
        ] )
    ; ( "one table"
      , [ test_case "an older reference sees the same table" `Quick test_older_reference_sees_the_table
        ; test_case "the later registration of a path wins" `Quick test_the_later_registration_wins
        ; test_case "a route replaced for some methods keeps the others" `Quick test_replaced_for_some_methods_only
        ; test_case "an exact path and a prefix both apply" `Quick test_exact_and_prefix_both_apply
        ; test_case "equal prefixes and the longest prefix" `Quick test_prefix_precedence
        ; test_case "a method the router does not index" `Quick test_unindexed_method_is_not_dispatched
        ] )
    ; ( "dispatch"
      , [ test_case
            "without server state a wrapper stops the handler, the others run it"
            `Quick
            test_wrappers_gate_the_handler
        ; test_case "a read leaves the operation quota alone" `Quick
            test_a_read_leaves_the_operation_quota_alone
        ; test_case "Keeper queue controls preserve RBAC and reasoning authority" `Quick
            test_keeper_queue_controls_preserve_token_and_reasoning_authority
        ; test_case
            "multi-account RBAC: each kind answers like its wrapper by hand"
            `Quick
            test_typed_routes_answer_like_the_wrapper_by_hand
        ; test_case "provider dispatch grants are scoped to a delegated service" `Quick
            test_provider_dispatch_service_authority
        ; test_case "operator account usage routes are admin only" `Quick
            test_operator_account_usage_routes_are_admin_only
        ; test_case "a shared note needs an admin and the exact submitted text" `Quick
            test_admin_submission_quote
        ; test_case "Keeper costs follow a row written to the ledger" `Quick
            test_keeper_costs_follow_the_row_write
        ; test_case "numeric memprof routes preserve operator read authority" `Quick
            test_memprof_numeric_routes_preserve_operator_read_authority
        ; test_case "numeric memprof wire and selective stacks" `Quick test_memprof_counter_wire_and_selective_stacks
        ; test_case "numeric memprof query and identity refusals" `Quick test_memprof_query_identity_refusals
        ; test_case "memprof drain loop reopens an unread stack" `Quick
            test_memprof_drain_loop_reopens_an_unread_stack
        ; test_case "music routes protect songs" `Quick test_music_studio_routes
        ; test_case "music opens the Studio of its package" `Quick test_music_studio_package
        ; test_case "music gives an instrument of the workspace's SoundFont" `Quick test_music_instrument_route
        ; test_case "music admits the canonical ready Lane" `Quick test_music_lane_selection
        ; test_case "the settings file needs Admin and keeps documents whole" `Quick
            test_settings_transfer_routes
        ; test_case "a repository is stored as its request was judged" `Quick
            test_repository_routes_store_what_they_judged
        ; test_case "a deleted Skill says whether its audit row was written" `Quick
            test_skill_delete_says_whether_its_audit_row_was_written
        ] )
    ; ( "canonical host"
      , [ test_case
            "an alias host is redirected while the server is not ready"
            `Quick
            test_alias_host_is_redirected_while_the_server_is_not_ready
        ; test_case
            "an alias host is redirected before the workspace precondition"
            `Quick
            test_alias_host_is_redirected_before_the_workspace_precondition
        ] )
    ]
;;
