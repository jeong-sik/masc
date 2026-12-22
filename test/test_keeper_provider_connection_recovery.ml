open Alcotest

module Recovery = Masc.Keeper_turn_driver_try_provider
module Http = Llm_provider.Http_client

let network kind = Agent_core.Error.Api (Agent_core.Retry.NetworkError {kind; message="fixture"})

let test_lost_connection_reconnects () =
  List.iter (fun kind ->
    let observed = ref [] in
    let result = Recovery.connection_recovery_sequence
      ~same_run_retry_authorized:(fun () -> true)
      ~attempt:(fun () -> Error (network kind), None, "failed")
      ~on_reconnect:(fun value -> observed := value :: !observed)
      ~reconnect:(fun () -> Ok "done", Some "fresh checkpoint", "fresh usage") () in
    check bool "fresh response, checkpoint and usage survive" true
      (result = (Ok "done", Some "fresh checkpoint", "fresh usage"));
    check bool "the exact transport cause is observed" true (!observed = [kind]))
    [Http.Connection_reset; End_of_file; Timeout; Unreachable]
;;

let test_progress_fences_reconnect () =
  let failed = Error (network Http.End_of_file), Some "saved progress", "usage" in
  let result = Recovery.connection_recovery_sequence
    ~same_run_retry_authorized:(fun () -> false)
    ~attempt:(fun () -> failed)
    ~on_reconnect:(fun _ -> fail "progress cannot reconnect")
    ~reconnect:(fun () -> fail "saved tools cannot be replayed") () in
  check bool "failure and its saved progress remain unchanged" true (result == failed)
;;

let test_non_connection_failures_remain () =
  let errors = List.map network
    [Http.Connection_refused; Dns_failure; Tls_error; Local_resource_exhaustion; Unknown]
    @ [Agent_core.Error.Config (Agent_core.Error.InvalidConfig {field="fixture"; detail="fixture"})] in
  List.iter (fun error ->
    let failed = Error error, None, () in
    let result = Recovery.connection_recovery_sequence
      ~same_run_retry_authorized:(fun () -> fail "not a lost connection")
      ~attempt:(fun () -> failed)
      ~on_reconnect:(fun _ -> fail "not a lost connection")
      ~reconnect:(fun () -> fail "not a lost connection") () in
    check bool "unrelated failure is returned unchanged" true (result == failed)) errors
;;

(* RFC #52028 §2.3: a connection that never opened was not a reused one the
   peer closed, so a fresh connection is not its remedy even when the
   handshake ended on End_of_file or a reset; the walk moves on instead. *)
let connect_failed kind =
  Agent_core.Error.Api (Agent_core.Retry.Connect_failed {kind; message="fixture"})

let test_connect_failed_does_not_reconnect () =
  List.iter (fun kind ->
    let failed = Error (connect_failed kind), None, () in
    let result = Recovery.connection_recovery_sequence
      ~same_run_retry_authorized:(fun () -> fail "a connection that never opened")
      ~attempt:(fun () -> failed)
      ~on_reconnect:(fun _ -> fail "a connection that never opened")
      ~reconnect:(fun () -> fail "a connection that never opened") () in
    check bool "the connect failure is returned unchanged" true (result == failed))
    [Http.End_of_file; Connection_reset; Tls_error; Connection_refused]
;;

let test_fresh_failure_is_not_replayed () =
  let reconnects = ref 0 in
  let fresh_failure = Error (network Http.Connection_reset), Some "fresh state", "usage" in
  let result = Recovery.connection_recovery_sequence
    ~same_run_retry_authorized:(fun () -> true)
    ~attempt:(fun () -> Error (network Http.End_of_file), None, "old usage")
    ~on_reconnect:(fun _ -> incr reconnects)
    ~reconnect:(fun () -> fresh_failure) () in
  check int "one transport transition, without another loop" 1 !reconnects;
  check bool "the fresh failure and its state survive" true (result == fresh_failure)
;;

let test_progress_during_request_revokes_reconnect () =
  let authorized = ref true in
  let failed = Error (network Http.End_of_file), None, () in
  let result = Recovery.connection_recovery_sequence
    ~same_run_retry_authorized:(fun () -> !authorized)
    ~attempt:(fun () -> authorized := false; failed)
    ~on_reconnect:(fun _ -> fail "stream/checkpoint progress already revoked recovery")
    ~reconnect:(fun () -> fail "the initial permission is no longer current") () in
  check bool "authority is checked after the failed request" true (result == failed)
;;

(* [net], except that its first connection is lost once [lost] resolves: the
   read under way ends as when the kernel gives a connection up. *)
let losing_the_first_connection (net : Eio_unix.Net.t) ~lost : Eio_unix.Net.t =
  let module Lost = struct
    type tag = [ `Generic | `Unix ]
    type t = tag Eio.Net.stream_socket_ty Eio.Resource.t

    let read_methods = []

    let single_read t buffer =
      Eio.Fiber.first
        (fun () ->
          Eio.Promise.await lost;
          raise (Eio.Exn.create (Eio.Exn.X (Eio_unix.Unix_error (Unix.ETIMEDOUT, "readv", "")))))
        (fun () -> Eio.Flow.single_read t buffer)

    let single_write t = Eio.Flow.single_write t
    let copy t ~src = Eio.Flow.Pi.simple_copy ~single_write t ~src
    let shutdown t = Eio.Flow.shutdown t
    let close t = Eio.Resource.close t
  end in
  let connections = ref 0 in
  let module Network = struct
    type tag = [ `Generic | `Unix ]
    type t = Eio_unix.Net.t

    let connect t ~sw address =
      incr connections;
      let socket = Eio.Net.connect ~sw t address in
      if !connections = 1
      then Eio.Resource.T (socket, Eio.Net.Pi.stream_socket (module Lost))
      else socket

    let listen t ~reuse_addr ~reuse_port ~backlog ~sw address =
      Eio.Net.listen t ~reuse_addr ~reuse_port ~backlog ~sw address

    let datagram_socket t ~reuse_addr ~reuse_port ~sw address =
      Eio.Net.datagram_socket t ~reuse_addr ~reuse_port ~sw address

    let getaddrinfo t ~service host = Eio.Net.getaddrinfo t ~service host
    let getnameinfo t address = Eio.Net.getnameinfo t address
  end in
  Eio.Resource.T (net, Eio.Net.Pi.network (module Network))
;;

let delta text =
  Printf.sprintf
    "data: {\"id\":\"a\",\"model\":\"m\",\"choices\":[{\"index\":0,\"delta\":{\"content\":%S},\"finish_reason\":null}]}\n\n"
    text

(* What a provider that thinks before it answers sends first. *)
let role_only =
  "data: {\"id\":\"a\",\"model\":\"m\",\"choices\":[{\"index\":0,\"delta\":{\"role\":\"assistant\"},\"finish_reason\":null}]}\n\n"

let whole_answer =
  delta "recovered"
  ^ "data: {\"id\":\"a\",\"model\":\"m\",\"choices\":[{\"index\":0,\"delta\":{},\"finish_reason\":\"stop\"}]}\n\n"
  ^ "data: [DONE]\n\n"

let write path content =
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel content)

(* A Keeper's first model request, through the HTTP client. The provider sends
   its headers and [first], then says nothing more, and the connection is lost
   at the first event that [lost_at] accepts. A second request is answered in
   full. Returns the turn, the request bodies and the events. *)
let run_losing_the_first_request ~first ~lost_at =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  let runtimes = Runtime.For_testing.snapshot () in
  let catalog = Llm_provider.Catalog_snapshot.current () in
  let base_path = Filename.temp_dir "keeper-connection-recovery-" "" in
  Eio.Switch.on_release sw (fun () ->
    Runtime.For_testing.restore runtimes;
    Llm_provider.Catalog_snapshot.publish catalog;
    Eio.Path.rmtree Eio.Path.(env#fs / base_path));
  let requests = ref [] in
  let headers = Cohttp.Header.init_with "content-type" "text/event-stream" in
  let callback _connection _request body =
    requests := Eio.Buf_read.(of_flow ~max_size:1_000_000 body |> take_all) :: !requests;
    if List.length !requests = 1
    then
      Cohttp_eio.Server.respond ~status:`OK ~headers
        ~body:(Exact_output_fixture.stalling_source first) ()
    else Cohttp_eio.Server.respond_string ~status:`OK ~headers ~body:whole_answer ()
  in
  let socket =
    Eio.Net.listen env#net ~sw ~backlog:8 ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  in
  let port =
    match Eio.Net.listening_addr socket with
    | `Tcp (_, port) -> port
    | `Unix _ -> fail "expected a TCP listener"
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Cohttp_eio.Server.run socket (Cohttp_eio.Server.make ~callback ()) ~on_error:(fun _ -> ()));
  let catalog_path = Filename.concat base_path "models.toml" in
  write catalog_path
    {|[[models]]
model_id = "sample-model"
provider_name = "loopback"
base = "openai_chat"
max_context_tokens = 200000
max_output_tokens = 4096
supports_native_streaming = true
|};
  (match Llm_provider.Model_catalog.load_file catalog_path with
   | Ok models ->
     Llm_provider.Catalog_snapshot.publish
       (Masc_test_deps.admit_catalogs ~models:(Some models) ~providers:None)
   | Error detail -> fail detail);
  let config_path = Filename.concat base_path "runtime.toml" in
  write config_path
    (Printf.sprintf
       {|[runtime]
default = "loopback.sample"
[providers.loopback]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:%d"
[models.sample]
api-name = "sample-model"
max-context = 200000
streaming = true
[loopback.sample]
|}
       port);
  (match Runtime.init_default ~config_path with
   | Ok () -> ()
   | Error detail -> fail detail);
  let events = ref [] in
  let lost, lose = Eio.Promise.create () in
  let on_event event =
    events := event :: !events;
    if lost_at event then ignore (Eio.Promise.try_resolve lose () : bool)
  in
  let turn =
    Eio.Time.with_timeout_exn env#clock Exact_output_fixture.fixture_wait_seconds (fun () ->
      Masc.Keeper_turn_driver.run_named
        ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "connection-recovery" })
        ~raw_trace:None
        ~walk_owner:Masc.Keeper_turn_driver.One_shot_walk
        ~system_prompt:"Answer once."
        ~runtime_id:"loopback.sample"
        ~keeper_name:"connection-recovery"
        ~base_path
        ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
        ~agent_core_tools:[]
        ~goal:"answer once"
        ~on_event
        ~sw
        ~net:(losing_the_first_connection env#net ~lost)
        ())
  in
  turn, !requests, !events
;;

let is_message_start = function Agent_core.Types.MessageStart _ -> true | _ -> false
let is_output = function Agent_core.Types.ContentBlockDelta _ -> true | _ -> false

let test_a_request_lost_before_its_answer_goes_out_again () =
  let turn, requests, events =
    run_losing_the_first_request ~first:role_only ~lost_at:is_message_start
  in
  (match turn with
   | Ok answered ->
     check string "the second connection's answer" "recovered"
       (Agent_core.Types.text_of_response answered.Masc.Keeper_turn_driver.run_result.response)
   | Error error -> fail (Agent_core.Error.to_string error));
  (match requests with
   | [ again; lost ] -> check string "the same request" lost again
   | requests -> failf "%d requests" (List.length requests));
  check int "message starts" 2 (List.length (List.filter is_message_start events))
;;

let test_a_request_lost_inside_its_answer_does_not () =
  let turn, requests, _events =
    run_losing_the_first_request ~first:(delta "begun") ~lost_at:is_output
  in
  (match turn with
   | Error (Agent_core.Error.Api (Agent_core.Retry.NetworkError { kind = Http.Timeout; _ })) -> ()
   | Error error -> fail (Agent_core.Error.to_string error)
   | Ok _ -> fail "the lost answer was replaced");
  check int "requests" 1 (List.length requests)
;;

let () = run "keeper provider connection recovery"
  ["connection recovery", [
    test_case "a lost connection reconnects" `Quick test_lost_connection_reconnects;
    test_case "checkpoint/effect authority fences reconnect" `Quick test_progress_fences_reconnect;
    test_case "unrelated failures remain" `Quick test_non_connection_failures_remain;
    test_case "a connection that never opened does not reconnect" `Quick test_connect_failed_does_not_reconnect;
    test_case "fresh failure returns directly" `Quick test_fresh_failure_is_not_replayed;
    test_case "progress during the request revokes reconnect" `Quick test_progress_during_request_revokes_reconnect;
    test_case "a request lost before its answer goes out again" `Quick test_a_request_lost_before_its_answer_goes_out_again;
    test_case "a request lost inside its answer does not" `Quick test_a_request_lost_inside_its_answer_does_not;
  ]]
