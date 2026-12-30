(** A queued Keeper chat stream over the route the TUI posts to (#38949).

    A queued operation writes no journal event until its Keeper gets the
    slot. During that silence the stream's keepalive comment is the only
    thing that keeps the TUI's per-stream idle bound from ending a healthy
    queue. This suite posts [/api/v1/keepers/chat/stream] through the
    dashboard router over an httpun connection, with an Owner whose runner
    never claims so the operation stays [Queued], and moves a mock clock.
    It reads the bytes the client gets: a keepalive before the TUI would give
    up, without an [id] the client would resume from, and the run's end from
    the record once the operation settles with no turn to end it live. With
    the server's own runner, made unready so it never claims, the queue
    cancel's hook ends the stream at once instead. A ready runner takes
    a newly created Keeper through its first visible reply, and answers a
    message that the end of an earlier server cut off. *)

open Alcotest
open Masc

module Http = Http_server_eio
module First_chat = Keeper_first_chat_fixture

let () = Mirage_crypto_rng_unix.use_default ()

let keeper_name = "keepalive-http"
let request_id = "req-keepalive-http"

let require_ok to_string = function Ok value -> value | Error error -> fail (to_string error)

(* How long a wait for the stream may take in wall time. It only ends a test
   that has already failed (a frame or the close that never comes); a passing
   run never waits on it, because every step it guards is woken by the bytes
   or the sleep it waits for. *)
let failure_guard_s = 10.0

(* The stream's clock: the mock clock, counting the sleeps started on it.
   A response's frame starts its stall wait before its bytes can reach the
   socket, and the response's keepalive starts its next wait only after its
   own send returned. So a sleep started after a keepalive's bytes were
   written is the keepalive waiting again, and the test moves the time only
   then. *)
module Counted_clock = struct
  type t =
    { mock : Eio_mock.Clock.t
    ; mutable sleeps : int
    ; changed : Eio.Condition.t
    }

  type time = float

  let now t = Eio.Time.now t.mock

  let sleep_until t time =
    t.sleeps <- t.sleeps + 1;
    Eio.Condition.broadcast t.changed;
    Eio.Time.sleep_until t.mock time
end

(* What the client has read off the connection. [sleeps_at_last_write] is the
   clock's count when the last bytes were handed over: the frame being written
   started its stall wait already, and the pump cannot start its next wait
   before this write is reported. *)
type wire =
  { bytes : Buffer.t
  ; mutable ended : bool
  ; mutable sleeps_at_last_write : int
  }

let read_writes clock connection wire =
  let rec loop () =
    match Httpun.Server_connection.next_write_operation connection with
    | `Write iovecs ->
      let written =
        List.fold_left
          (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
             Buffer.add_string wire.bytes
               (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
             total + iov.len)
          0 iovecs
      in
      wire.sleeps_at_last_write <- clock.Counted_clock.sleeps;
      Httpun.Server_connection.report_write_result connection (`Ok written);
      Eio.Condition.broadcast clock.changed;
      loop ()
    | `Yield ->
      let more, wake = Eio.Promise.create () in
      Httpun.Server_connection.yield_writer connection (Eio.Promise.resolve wake);
      Eio.Promise.await more;
      loop ()
    | `Close _ ->
      wire.ended <- true;
      Eio.Condition.broadcast clock.changed
  in
  loop ()
;;

(* The complete SSE frames of the response body, in order, each as its
   lines. *)
let frames wire =
  let raw = Buffer.contents wire.bytes in
  let rec find_from pattern index =
    if index + String.length pattern > String.length raw then None
    else if String.sub raw index (String.length pattern) = pattern then Some index
    else find_from pattern (index + 1)
  in
  match find_from "\r\n\r\n" 0 with
  | None -> []
  | Some head_end ->
    let rec split start acc =
      match find_from "\n\n" start with
      | None -> List.rev acc
      | Some stop ->
        split (stop + 2) (String.split_on_char '\n' (String.sub raw start (stop - start)) :: acc)
    in
    split (head_end + 4) []
;;

(* The SSE field names a frame carries. A line that starts with ':' is a
   comment and names no field. *)
let field_names frame =
  List.filter_map
    (fun line ->
       if line = "" || line.[0] = ':' then None
       else
         match String.index_opt line ':' with
         | Some colon -> Some (String.sub line 0 colon)
         | None -> Some line)
    frame
;;

let data_json frame =
  List.find_map
    (fun line ->
       let prefix = "data: " in
       let length = String.length prefix in
       if String.length line > length && String.sub line 0 length = prefix
       then Some (Yojson.Safe.from_string (String.sub line length (String.length line - length)))
       else None)
    frame
;;

(* The acceptance's operation state when [frame] is the response head
   (RUN_STARTED), which carries the acceptance in [metadata.masc]. *)
let accepted_state frame =
  let open Yojson.Safe.Util in
  match data_json frame with
  | Some json when member "type" json = `String "RUN_STARTED" ->
    Some (json |> member "metadata" |> member "masc" |> member "state" |> to_string)
  | Some _ | None -> None
;;

let loopback_request_authority () =
  match Server_request_authority.of_host_port ~host:"127.0.0.1" ~port:8935 with
  | Ok authority -> authority
  | Error `Malformed -> fail "failed to construct loopback request authority"
;;

(* Only [Active_server_runner] can claim. The unready runner still carries
   the server's queue-cancel hook. *)
type queue_runner =
  | No_runner
  | Unready_server_runner
  | Active_server_runner

(* [left_on_disk] writes what an earlier server left, before an Owner starts. *)
let with_server ?(queue_runner = No_runner) ?(installed = true)
    ?(left_on_disk = fun _ _ -> ()) f =
  let base_path = Filename.temp_dir "keeper-chat-keepalive-http" "" in
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  Fun.protect
    ~finally:(fun () ->
      Board_dispatch.reset_for_test ();
      Board.reset_global_for_test ();
      Server_auth.For_testing.restore_server_state previous_state;
      Fs_compat.clear_fs ();
      Fs_compat.remove_tree base_path)
    (fun () -> Eio_main.run @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      let operator_keepers = if installed then [ keeper_name ] else [] in
      Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers @@ fun fx ->
      Eio.Switch.run @@ fun sw ->
      let state =
        match queue_runner with
        | Active_server_runner -> First_chat.create_state ~sw ~env ~base_path
        | No_runner | Unready_server_runner -> Mcp_server.For_testing.create_state ~base_path
      in
      let config = Mcp_server.workspace_config state in
      ignore (Workspace.init config ~agent_name:None);
      left_on_disk fx config;
      if installed then (
        let meta = require_ok Fun.id (Masc_test_deps.meta_of_json_fixture
          (`Assoc [ "name", `String keeper_name; "trace_id", `String "keepalive-http-trace" ])) in
        require_ok Fun.id (Keeper_meta_store.replace_snapshot config meta));
      let clock =
        { Counted_clock.mock = Eio_mock.Clock.make (); sleeps = 0
        ; changed = Eio.Condition.create () }
      in
      let stream_clock : float Eio.Time.clock_ty Eio.Resource.t =
        match queue_runner with
        | Active_server_runner -> Eio.Stdenv.clock env
        | No_runner | Unready_server_runner ->
          Eio.Resource.T (clock, Eio.Time.Pi.clock (module Counted_clock))
      in
      let server_runner () =
        Server_keeper_chat_operation_runner.operation_runner ~state ~clock:stream_clock
          ~turn_reactions:(Server_slack_turn_reactions.start ~sw ~clock:stream_clock)
      in
      let operation_runner =
        match queue_runner with
        | No_runner -> None
        | Active_server_runner -> Some (server_runner ())
        | Unready_server_runner ->
          Some { (server_runner ()) with ready = (fun ~keeper_name:_ -> false) }
      in
      ignore (require_ok Keeper_owner_registry.install_error_to_string
        (Keeper_owner_registry.install_from_store ~sw ~operation_runner config));
      Server_auth.For_testing.restore_server_state (Some state);
      let headers =
        Masc_test_rbac_fixture.admin_headers ~origin:"http://127.0.0.1:8935" ~unsafe:true fx
      in
      let router =
        Server_routes_http_routes_dashboard.add_routes ~sw ~clock:stream_clock
          (Http.Router.create ())
        |> Server_dashboard_http_candle_config.add_routes ~sw ~clock:stream_clock
      in
      let run () =
        f ~net:env#net ~real_clock:env#clock ~sw ~base_path ~clock ~router ~headers
      in
      if installed then run ()
      else Eio_context.with_test_env ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env)
             ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw run)
;;

(* Waits in wall time until [ready], woken by each write, close and sleep. *)
let await_on ~real_clock clock what ready =
  match
    Eio.Time.with_timeout real_clock failure_guard_s (fun () ->
      let rec loop () =
        if ready () then Ok () else (Eio.Condition.await_no_mutex clock.Counted_clock.changed; loop ())
      in
      loop ())
  with
  | Ok () -> ()
  | Error `Timeout -> failf "%s did not happen" what
;;

let post ~sw ~clock ~router ~headers ~path ~accept body =
  let wire = { bytes = Buffer.create 1024; ended = false; sleeps_at_last_write = 0 } in
  let connection =
    Httpun.Server_connection.create (fun reqd ->
      Http.Router.dispatch router (Httpun.Reqd.request reqd) (Http_reqd.of_httpun reqd))
  in
  Eio.Fiber.fork ~sw (fun () -> read_writes clock connection wire);
  let body = Yojson.Safe.to_string body in
  let extra_headers =
    List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers
    |> String.concat ""
  in
  let raw_request =
    Printf.sprintf
      "POST %s HTTP/1.1\r\n\
       Host: 127.0.0.1:8935\r\n\
       %s\
       Accept: %s\r\n\
       Content-Type: application/json\r\n\
       Content-Length: %d\r\n\
       \r\n\
       %s"
      path extra_headers accept (String.length body) body
  in
  let input = Bigstringaf.of_string ~off:0 ~len:(String.length raw_request) raw_request in
  Server_request_authority.with_current (loopback_request_authority ()) (fun () ->
    ignore (Httpun.Server_connection.read connection input ~off:0 ~len:(Bigstringaf.length input)
            : int));
  wire
;;

let chat_body message =
  `Assoc [ "request_id", `String request_id; "name", `String keeper_name
         ; "message", `String message ]
;;

let open_chat_stream ~sw ~clock ~router ~headers ~message =
  post ~sw ~clock ~router ~headers ~path:"/api/v1/keepers/chat/stream" ~accept:"text/event-stream"
    (chat_body message)
;;

(* With no ready runner the response head must accept the operation queued. *)
let open_queued_stream ~real_clock ~sw ~clock ~router ~headers =
  let wire = open_chat_stream ~sw ~clock ~router ~headers ~message:"hello" in
  let accepted () = List.find_map accepted_state (frames wire) in
  await_on ~real_clock clock "the acceptance" (fun () -> Option.is_some (accepted ()));
  check (option string) "the operation is accepted queued" (Some "Queued") (accepted ());
  wire
;;

(* The request's operation, cancelled while queued. *)
let cancel_queued ~base_path =
  let operation_id =
    require_ok Fun.id (Keeper_owner.Chat_operation.Operation_id.of_string request_id)
  in
  let cancelled =
    require_ok Keeper_owner_registry.command_error_to_string
      (Keeper_owner_registry.cancel_queued_operation ~base_path ~keeper_name operation_id)
  in
  check bool "the operation settled" true
    (Keeper_owner.Chat_operation.is_terminal cancelled.Keeper_chat_operation.state)
;;

(* The frame a cancelled operation's response ends with: the record's
   RUN_FINISHED with the cancelled outcome, and no id, since the record
   holds no seq. *)
let check_cancelled_run_end run_end =
  check (list string) "the run's end has no id: the record holds no seq" [ "data" ]
    (field_names run_end);
  let open Yojson.Safe.Util in
  match data_json run_end with
  | Some json ->
    check string "the run's end is RUN_FINISHED" "RUN_FINISHED" (json |> member "type" |> to_string);
    check string "with the cancelled outcome" "cancelled"
      (json |> member "outcome" |> member "type" |> to_string)
  | None -> fail "the run's end has no data"
;;

let test_a_queued_stream_keeps_alive_and_ends_when_the_operation_settles () =
  with_server (fun ~net:_ ~real_clock ~sw ~base_path ~clock ~router ~headers ->
    let await = await_on ~real_clock clock in
    let wire = open_queued_stream ~real_clock ~sw ~clock ~router ~headers in
    (* Waits until the keepalive, after the last frame went out, waits again. *)
    let await_stream_waiting () =
      let written = wire.sleeps_at_last_write in
      await "the stream's next wait" (fun () -> clock.sleeps > written)
    in
    let before_keepalive = List.length (frames wire) in
    (* A keeper chat stream that stays silent for [keeper_chat_idle_timeout_sec]
       (180 s, matching the client stream idle bound) must have written a
       keepalive frame before that silence elapses. Nothing but the response
       writes it. The time moves once, so only the wait the response started
       when it opened comes due, and it writes one keepalive however long the
       silence was. *)
    let keeper_chat_idle_timeout_sec = 180.0 in
    (* The acceptance's flush answers before the send's own [finally] runs,
       so the acceptance can reach the wire while that send still counts as
       waiting for the socket. A wake that lands inside that teardown reads
       as a live send and holds the keepalive one more interval, past the
       TUI's idle bound. Give the response a real beat to settle before
       moving the mock clock, so the wake observes the quiet stream this
       test means to exercise. *)
    Eio.Time.sleep real_clock 0.05;
    let sleeps_before_rearm = clock.Counted_clock.sleeps in
    Eio_mock.Clock.set_time clock.mock (Float.pred keeper_chat_idle_timeout_sec);
    (* The open wait fires here. Seeing the acceptance's marks, it re-arms a
       wait from the mark instant, whose keepalive is already due. This mock
       clock answers a wait whose deadline has already come with one
       [Fiber.yield] instead of parking it, so the re-armed keepalive can go
       out without any further advance; the await is the sign the re-arm
       started before the test gives the clock its one hair of time, which
       also covers a mock clock that parks such a wait until the next
       advance. *)
    await "the re-armed wait from the mark instant" (fun () ->
      clock.Counted_clock.sleeps > sleeps_before_rearm);
    Eio_mock.Clock.set_time clock.mock
      (Float.pred keeper_chat_idle_timeout_sec +. 0.001);
    let sleeps_after_rearm = clock.Counted_clock.sleeps in
    (match
       Eio.Time.with_timeout real_clock failure_guard_s (fun () ->
         let rec loop () =
           if List.length (frames wire) > before_keepalive then Ok ()
           else (Eio.Condition.await_no_mutex clock.changed; loop ())
         in
         loop ())
     with
     | Ok () -> ()
     | Error `Timeout ->
       failf "a frame within the TUI's idle bound did not happen (sleeps=%d rearm=%d frames=%d ended=%b)"
         clock.Counted_clock.sleeps sleeps_after_rearm
         (List.length (frames wire)) wire.ended);
    let keepalive =
      match List.filteri (fun index _ -> index >= before_keepalive) (frames wire) with
      | [ keepalive ] -> keepalive
      | written -> failf "one frame for the silence, got %d" (List.length written)
    in
    (* A frame with an id moves the cursor the TUI resumes from (since_seq),
       and a data frame is an event the projection reads. The keepalive is
       neither: a comment. *)
    check bool "the keepalive is a comment" true
      (List.exists (fun line -> line <> "" && line.[0] = ':') keepalive);
    check (list string) "the keepalive carries no field, so no id" [] (field_names keepalive);
    check bool "the stream is still open" false wire.ended;
    await_stream_waiting ();
    cancel_queued ~base_path;
    let before_close = List.length (frames wire) in
    (* This Owner has no runner, so no cancel hook sends the run's end live.
       The stream reads the settled record at its next quiet interval, writes
       the run's end the record builds and ends, so the TUI settles the
       request before its own idle bound would. *)
    Eio_mock.Clock.set_time clock.mock
      (Eio.Time.now clock.mock +. Float.pred keeper_chat_idle_timeout_sec);
    await "the end of the response" (fun () -> wire.ended);
    let run_end =
      match List.filteri (fun index _ -> index >= before_close) (frames wire) with
      | [ run_end ] -> run_end
      | written -> failf "one frame after the operation settled, got %d" (List.length written)
    in
    check_cancelled_run_end run_end)
;;

(* With the server's runner, the Owner's cancel hook sends the run's end to
   the open response as the cancel commits. The stream ends with it before
   any quiet interval comes due: the mock clock never moves. *)
let test_a_queue_cancel_ends_the_open_stream_at_once () =
  with_server ~queue_runner:Unready_server_runner
    (fun ~net:_ ~real_clock ~sw ~base_path ~clock ~router ~headers ->
       let wire = open_queued_stream ~real_clock ~sw ~clock ~router ~headers in
       let before_cancel = List.length (frames wire) in
       cancel_queued ~base_path;
       await_on ~real_clock clock "the end of the response" (fun () -> wire.ended);
       check (float 0.) "no quiet interval came due" 0. (Eio.Time.now clock.mock);
       match List.filteri (fun index _ -> index >= before_cancel) (frames wire) with
       | [ run_end ] -> check_cancelled_run_end run_end
       | written -> failf "one frame after the cancel, got %d" (List.length written))
;;

(* HTTP is ready but the periodic supervisor has not even started. Only the
   create can prepare a Keeper in this workspace. *)
let with_ready_runtime ?(endpoint = "http://127.0.0.1:1") ~base_path f =
  let startup = Server_startup_state.snapshot () in
  let availability = Runtime_startup_state.get () in
  let runtime = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () ->
      Keeper_runtime.stop_keepalive ~base_path keeper_name;
      Keeper_runtime.reset_test_state base_path;
      Server_startup_state.For_testing.restore startup;
      Runtime_config_commit.For_testing.restore runtime;
      Runtime_startup_state.set availability)
  @@ fun () ->
  let path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun oc -> Printf.fprintf oc {|
[runtime]
default = "main"
[providers.fixture]
protocol = "openai-compatible-http"
endpoint = %S
[runtime.orders.main]
steps = [{ service = "fixture", model = %S }]
[runtime.services.fixture.models.%S]
max-context = %d
tools-support = true
streaming = false
|} endpoint First_chat.model First_chat.model First_chat.max_context);
  require_ok Fun.id (Runtime.init_default ~config_path:path);
  Masc_test_deps.write_sandbox_image_catalog ~base_path
    [ "base", Masc_test_deps.live_sandbox_image_tag ];
  Server_startup_state.mark_state_ready ();
  Masc_test_deps.with_file_owned_values
    [ Env_config.KeeperBootstrap.enabled_env, "true" ]
    f
;;

let up_status name wire =
  let raw = Buffer.contents wire.bytes in
  let status = Scanf.sscanf raw "HTTP/1.1 %d" Fun.id in
  let delimiter = "\r\n\r\n" in
  let offset =
    match String_util.find_substring raw delimiter with
    | Some pos -> pos + String.length delimiter
    | None -> fail "no HTTP response body"
  in
  let open Yojson.Safe.Util in
  let body = Yojson.Safe.from_string (String.sub raw offset (String.length raw - offset)) in
  let detail = member "detail" body in
  (match status with
   | 200 ->
     check bool "created" true (member "ok" body |> to_bool);
     check string "created the requested Keeper" name (member "name" detail |> to_string)
   | 409 ->
     check bool "refused" false (member "ok" body |> to_bool);
     check string "refused this name" name (member "name" body |> to_string);
     check string "typed conflict" Keeper_turn_up.name_conflict_code (member "code" detail |> to_string)
   | _ -> ());
  status
;;

let with_up f =
  with_server ~installed:false ~queue_runner:Unready_server_runner
    (fun ~net:_ ~real_clock ~sw ~base_path ~clock ~router ~headers ->
       Masc_test_deps.with_workspace base_path @@ fun () ->
       with_ready_runtime ~base_path @@ fun () ->
       let up name controls =
         let fields =
           [ "instructions", `String "Review the submitted work."
           ; "sandbox_profile", `String "docker"; "sandbox_image", `String "base"
           ; "network_mode", `String "none"; "activation_mode", `String "on_demand" ]
         in
         let wire = post ~sw ~clock ~router ~headers:(("Connection", "close") :: headers)
             ~path:("/api/v1/keepers/" ^ name ^ "/up") ~accept:"application/json"
             (`Assoc (controls @ fields)) in
         await_on ~real_clock clock "the up response" (fun () -> wire.ended);
         up_status name wire
       in
       f (Workspace_utils.default_config base_path) up)
;;

let create_only = [ "create_only", `Bool true ]

let check_unregistered config name =
  check bool "no operator grant" true
    (Runtime_account_access.engine_keeper_admission name = Runtime_account_access.Unregistered_keeper);
  check bool "the next sweep cannot start it" false
    (List.mem name (Keeper_meta_store.keepalive_keeper_names config))
;;

let test_create_only_preserves_a_dormant_declaration () =
  with_up @@ fun config up ->
  let path = Config_dir_resolver.keeper_toml_path_for_base_path
      ~base_path:config.Workspace.base_path keeper_name in
  Fs_compat.mkdir_p (Filename.dirname path);
  let declaration = {|[keeper]
instructions = "Keep the first instructions."
sandbox_profile = "docker"
sandbox_image = "base"
activation_mode = "on_demand"
|} in
  Out_channel.with_open_bin path (fun oc -> output_string oc declaration);
  check bool "a discoverable declaration" true
    (List.mem keeper_name (Keeper_meta_store.configured_keeper_names config));
  check_unregistered config keeper_name;
  check int "create-only refuses the name" 409 (up keeper_name create_only);
  check_unregistered config keeper_name;
  check string "original declaration" declaration (Fs_compat.load_file path);
  check bool "no snapshot" true
    (require_ok Fun.id (Keeper_meta_store.read_meta_presence config keeper_name) =
     Keeper_meta_store.Meta_absent);
  check int "an ordinary up can adopt it" 200 (up keeper_name []);
  check bool "now the scan can start it" true
    (List.mem keeper_name (Keeper_meta_store.keepalive_keeper_names config))
;;

let test_create_only_requires_unambiguous_input () =
  with_up @@ fun config up ->
  List.iter (fun fields ->
    check int "reject a malformed control" 400 (up keeper_name fields);
    check_unregistered config keeper_name)
    [ [ "create_only", `String "true" ]
    ; ("create_only", `Bool false) :: create_only
    ; create_only @ create_only ];
  check int "a free name can be created" 200 (up keeper_name create_only);
  check bool "the grant is visible" true
    (Runtime_account_access.engine_keeper_admission keeper_name =
     Runtime_account_access.Registered_operator_keeper);
  let identity () =
    match require_ok Fun.id (Keeper_meta_store.read_meta config keeper_name) with
    | None -> fail "no snapshot after creation"
    | Some meta -> Keeper_id.Trace_id.to_string meta.runtime.trace_id
  in
  let before = identity () in
  check int "a retry conflicts" 409 (up keeper_name create_only);
  check string "a retry preserves the original trace" before (identity ())
;;

let test_create_only_preserves_orphan_snapshots () =
  with_up @@ fun config up ->
  let name = "snapshot-only" in
  let meta = require_ok Fun.id (Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String name; "trace_id", `String "snapshot-trace" ])) in
  require_ok Fun.id (Keeper_meta_store.replace_snapshot config meta);
  let refuse name status =
    let path = Keeper_types_profile.keeper_meta_path config name in
    let before = Fs_compat.load_file path in
    check int "creation refused" status (up name create_only);
    check_unregistered config name;
    check string "snapshot preserved" before (Fs_compat.load_file path)
  in
  refuse name 409;
  let invalid name bytes status =
    let path = Keeper_types_profile.keeper_meta_path config name in
    Out_channel.with_open_bin path (fun oc -> output_string oc bytes);
    refuse name status
  in
  invalid "wrong-schema" "{}" 409;
  invalid "broken-json" "{" 409;
  let blocked = "not-a-file" in
  Fs_compat.mkdir_p (Keeper_types_profile.keeper_meta_path config blocked);
  check int "an unverifiable path is not free" 503 (up blocked create_only);
  check_unregistered config blocked
;;

let create_declaration ~real_clock ~sw ~clock ~router ~headers ~name ~mode ~dry_run =
  let set key value =
    `Assoc [ "op", `String "set_string"; "table", `String "keeper"
           ; "key", `String key; "value", `String value ]
  in
  let changes =
    [ set "instructions" First_chat.instructions; set "activation_mode" mode
    ; set "sandbox_profile" "docker"; set "sandbox_image" "base" ]
  in
  let wire =
    post ~sw ~clock ~router ~headers:(("Connection", "close") :: headers)
      ~path:"/api/v1/config/patch" ~accept:"application/json"
      (`Assoc [ "target", `String "keeper_create"; "keeper_name", `String name
              ; "dry_run", `Bool dry_run; "changes", `List changes ])
  in
  await_on ~real_clock clock "the create response" (fun () -> wire.ended);
  let status = Scanf.sscanf (Buffer.contents wire.bytes) "HTTP/1.1 %d" Fun.id in
  check int "the config endpoint accepted the declaration" 200 status
;;

let test_first_chat_after_create () =
  with_server ~installed:false ~queue_runner:Unready_server_runner
    (fun ~net:_ ~real_clock ~sw ~base_path ~clock ~router ~headers ->
       Masc_test_deps.with_workspace base_path @@ fun () ->
       with_ready_runtime ~base_path @@ fun () ->
       let create = create_declaration ~real_clock ~sw ~clock ~router ~headers in
       let no_owner name =
         match Keeper_owner_registry.get ~base_path ~keeper_name:name with
         | Error (Owner_not_found _) -> ()
         | Error error -> fail (Keeper_owner_registry.lookup_error_to_string error)
         | Ok _ -> fail ("unexpected Owner for " ^ name)
       in
       create ~name:keeper_name ~mode:"on_demand" ~dry_run:true;
       no_owner keeper_name;
       let manual = "manual-only" in
       create ~name:manual ~mode:"manual" ~dry_run:false;
       no_owner manual;
       let disabled = "startup-disabled" in
       Masc_test_deps.with_saved_value Env_config.KeeperBootstrap.enabled_env "false" (fun () ->
         create ~name:disabled ~mode:"on_demand" ~dry_run:false);
       no_owner disabled;
       create ~name:keeper_name ~mode:"on_demand" ~dry_run:false;
       let open_chat () = open_queued_stream ~real_clock ~sw ~clock ~router ~headers in
       let first = open_chat () in
       let replay = open_chat () in
       let inventory = require_ok Keeper_owner_registry.lookup_error_to_string
           (Keeper_owner_registry.operation_projection ~base_path ~keeper_name) in
       check int "the same first message was accepted just once" 1 inventory.queued_count;
       (match Keeper_registry.get ~base_path keeper_name with
        | Some entry -> check string "first turn has the saved instructions" First_chat.instructions entry.meta.instructions
        | None -> fail "accepted a message without a running Keeper");
       cancel_queued ~base_path;
       await_on ~real_clock clock "both responses to the cancellation" (fun () -> first.ended && replay.ended);
       no_owner manual;
       no_owner disabled)
;;

let test_first_chat_answer () =
  with_server ~installed:false ~queue_runner:Active_server_runner
    (fun ~net ~real_clock ~sw ~base_path ~clock ~router ~headers ->
       Masc_test_deps.with_workspace base_path @@ fun () ->
       let provider = First_chat.start_provider ~sw ~net ~clock:real_clock in
       with_ready_runtime ~endpoint:provider.base_url ~base_path @@ fun () ->
       create_declaration ~real_clock ~sw ~clock ~router ~headers
         ~name:keeper_name ~mode:"on_demand" ~dry_run:false;
       let wire =
         open_chat_stream ~sw ~clock ~router ~headers ~message:First_chat.question
       in
       await_on ~real_clock clock "the end of the first response" (fun () -> wire.ended);
       First_chat.check_response_head (Buffer.contents wire.bytes);
       First_chat.check_request provider;
       First_chat.check_events ~keeper_name ~request_id (List.filter_map data_json (frames wire)))
;;

(* The call that was running when the server ended. *)
let cut_command = "git push origin main"

(* A guest wrote in the conversation before it was cleared. *)
let earlier_guest = Outside_text_laws.Slack_account (Some "T1", "earlier-guest")

(* What a server that ended in the middle of an answer leaves: the message as
   the chat route stored it, still running, and in the event journal the start
   of the run and a call without a result. When the message [waited], that run
   ended itself, and the end came before the cut run took its wait up. The
   conversation was cleared before the message is answered. *)
let leave_a_cut_run ~waited (fx : Masc_test_rbac_fixture.t) (config : Workspace.config) =
  let base_path = config.base_path in
  let session = Keeper_session_record.place ~base_path ~keeper_name in
  Masc_test_deps.start_session_record session;
  require_ok Fun.id (Keeper_session_record.enter session [ earlier_guest ]);
  Masc_test_deps.clear_session_record session
    ~next_turn:(Ids.Turn_ref.make ~trace_id:"cleared-trace" ~absolute_turn:1) ~chat_end:0;
  let store_ok result = require_ok Keeper_chat_operation_store.error_to_string result in
  let payload =
    chat_body First_chat.question
    |> Yojson.Safe.to_string
    |> Server_keeper_chat_request.parse_keeper_chat_stream_request
         ~media_store:(Agent_core.History.Memory_store.create ())
    |> require_ok Fun.id
  in
  let operation_id = payload.Server_keeper_chat_request.request_id in
  let thread_id = Ag_ui.keeper_thread_id keeper_name in
  let source =
    Server_keeper_chat_operation_input.operation_source_of_payload payload ~thread_id
      ~principal:(Authz_types.Principal.Human fx.admin_user_id)
      ~person:(Server_keeper_chat_operation_input.Writer fx.admin_user_id)
      ~user_row_origin:Keeper_chat_store.Needs_append
    |> require_ok Fun.id
  in
  let input = Server_keeper_chat_operation_input.operation_input_of_payload payload in
  let path =
    Keeper_chat_operation_store.path_for_keeper
      ~keepers_runtime_dir:(Workspace.keepers_runtime_dir config) ~keeper_name
  in
  Fs_compat.mkdir_p (Filename.dirname path);
  let store = store_ok (Keeper_chat_operation_store.open_or_create ~path) in
  let claim ~now =
    match store_ok (Keeper_chat_operation_queue.claim_next store ~now) with
    | Some (operation : Keeper_chat_operation.t) -> operation
    | None -> fail "the queue did not hand the message out"
  in
  ignore (store_ok (Keeper_chat_operation_queue.submit store ~now:10. ~operation_id ~source ~input));
  let first = claim ~now:11. in
  if waited then (
    let restart =
      require_ok Fun.id (Keeper_semantic_execution.input_restart ~attempt:1 ~earliest_start:12.)
    in
    ignore
      (store_ok
         (Keeper_chat_retry_wait.defer_direct_input_restart store ~now:12. ~operation_id
            ~execution_digest:first.Keeper_chat_operation.execution_digest ~restart));
    ignore (claim ~now:13.));
  store_ok (Keeper_chat_operation_store.close store);
  let run_id = Keeper_chat_operation_batch.run_id operation_id in
  let starts = Keeper_chat_events.Run_started { run_id; thread_id } in
  let occurrence : Keeper_chat_events.tool_stream_occurrence =
    { stream_scope = 0; provider_message_id = Some "msg-cut"; block_index = 0 }
  in
  let tool_call_id = Some "call-cut" in
  let first_run =
    [ starts
    ; Keeper_chat_events.Tool_call_start { occurrence; tool_call_id; tool_call_name = "Execute" }
    ; Keeper_chat_events.Tool_call_args_snapshot
        { occurrence; tool_call_id
        ; snapshot = Yojson.Safe.to_string (`Assoc [ "command", `String cut_command ]) }
    ]
  in
  Keeper_chat_event_log.append_batch
    (Keeper_chat_event_log.open_journal ~base_dir:base_path ~keeper_name ~operation_id:request_id ())
    (List.mapi
       (fun seq event -> { Keeper_chat_event_log.seq; ts = 13.; event })
       (first_run
        @ if waited then [ Keeper_chat_events.Run_finished { run_id }; starts ] else []))
;;

(* A line as it stands inside a JSON string of a request body. *)
let inside_json line =
  let quoted = Yojson.Safe.to_string (`String line) in
  String.sub quoted 1 (String.length quoted - 2)
;;

(* Nobody sends the message again: the next start answers it, and a client
   that comes back for the same request reads the answer. *)
let test_a_message_that_the_end_of_the_server_cut_is_answered ~waited () =
  with_server ~installed:false ~queue_runner:Active_server_runner
    ~left_on_disk:(leave_a_cut_run ~waited)
    (fun ~net ~real_clock ~sw ~base_path ~clock ~router ~headers ->
       Masc_test_deps.with_workspace base_path @@ fun () ->
       let provider = First_chat.start_provider ~sw ~net ~clock:real_clock in
       with_ready_runtime ~endpoint:provider.base_url ~base_path @@ fun () ->
       create_declaration ~real_clock ~sw ~clock ~router ~headers
         ~name:keeper_name ~mode:"on_demand" ~dry_run:false;
       let wire =
         open_chat_stream ~sw ~clock ~router ~headers ~message:First_chat.question
       in
       await_on ~real_clock clock "the end of the response" (fun () -> wire.ended);
       First_chat.check_request provider;
       let open Yojson.Safe.Util in
       let replies =
         List.filter_map data_json (frames wire)
         |> List.filter_map (fun json ->
           if member "name" json = `String "masc.KEEPER_REPLY_DETAILS"
           then Some (json |> member "value" |> member "reply" |> to_string)
           else None)
       in
       check (list string) "the client reads the answer" [ First_chat.answer ] replies;
       check (list (pair string string)) "the conversation has the question and its answer once"
         [ "user", First_chat.question; "assistant", First_chat.answer ]
         (Keeper_chat_store.load_all ~base_dir:base_path ~keeper_name
          |> List.filter_map (fun (row : Keeper_chat_store.chat_message) ->
            match row.role with
            | User | Assistant -> Some (Keeper_chat_store.Role.to_label row.role, row.content)
            | System | Request_failure | Tool -> None));
       (* A run that takes up a wait goes on from it: the run before it said
          what it had done, and the cut one did nothing. *)
       List.iter
         (fun line ->
            let line = Keeper_input_entry.quoted_text line in
            check bool ("the Keeper hears of its cut work: " ^ line) (not waited)
              (List.exists
                 (fun body -> Option.is_some (String_util.find_substring body (inside_json line)))
                 (Exact_output_fixture.request_bodies provider)))
         (Keeper_input_entry.earlier_run_cut_off
            [ { Keeper_chat_tool_trail.tool = "Execute"; subject = Some cut_command } ]);
       (* The model wrote the arguments of that call in a turn nobody noted. It
          can have been one of the conversation that the clear ended. *)
       check bool "who wrote in the cleared conversation comes back with the call" (not waited)
         (match
            Keeper_session_record.record
              (Keeper_session_record.place ~base_path ~keeper_name)
          with
          | Outside_text_laws.Recorded writers -> List.mem earlier_guest writers
          | Outside_text_laws.Unrecorded -> fail "the session record does not read");
       match
         Keeper_chat_event_log.read_journal
           (Keeper_chat_event_log.open_journal ~base_dir:base_path ~keeper_name
              ~operation_id:request_id ())
       with
       | Error _ -> fail "the event journal cannot be read"
       | Ok events ->
         check (list int) "every run continues the numbers of the one before"
           (List.init (List.length events) Fun.id)
           (List.map (fun (entry : Keeper_chat_event_log.journaled_event) -> entry.seq) events))
;;

let () =
  run "keeper chat stream keepalive HTTP"
    [ ( "actual router"
      , [ test_case "a queued stream keeps alive and ends when the operation settles" `Quick
            test_a_queued_stream_keeps_alive_and_ends_when_the_operation_settles
        ; test_case "a queue cancel ends the open stream at once" `Quick
            test_a_queue_cancel_ends_the_open_stream_at_once
        ; test_case "dashboard create accepts the first chat before the first supervisor sweep" `Quick
            test_first_chat_after_create
        ; test_case "a refused create cannot enable boot of a dormant declaration" `Quick
            test_create_only_preserves_a_dormant_declaration
        ; test_case "only an unambiguous request registers a new name" `Quick
            test_create_only_requires_unambiguous_input
        ; test_case "a snapshot without a declaration is not a free name" `Quick
            test_create_only_preserves_orphan_snapshots
        ; test_case "a new Keeper answers the first chat on the original connection" `Quick
            test_first_chat_answer
        ; test_case "a message whose run the end of the server cut is answered" `Quick
            (test_a_message_that_the_end_of_the_server_cut_is_answered ~waited:false)
        ; test_case "a waiting message that was cut before it went on is answered" `Quick
            (test_a_message_that_the_end_of_the_server_cut_is_answered ~waited:true)
        ] )
    ]
;;
