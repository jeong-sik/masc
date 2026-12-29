(* masc.lane_worker_server: calls that take long, as a host has them over the
   wire, one message at a time. *)

module Context = Lane_addon_call_context
module J = Mcp_protocol.Jsonrpc
module Memory = Mcp_protocol_eio.Memory_transport
module Rpc = Mcp_protocol.Mcp_types
module Server = Lane_worker_server.Make (Memory)

let unwrap = function Ok value -> value | Error why -> Alcotest.fail why
let said text : Rpc.tool_result =
  { content = [ Rpc.make_text_content text ]; structured_content = None; is_error = Some false; _meta = None }

let ask client name arguments =
  let id = J.Int 1 in
  unwrap (Memory.write client (J.make_request ~id ~method_:"tools/call"
                                 ~params:(`Assoc [ "name", `String name; "arguments", arguments ]) ()));
  match Memory.read client with
  | Some (Ok (J.Response response)) when response.id = id -> unwrap (Rpc.tool_result_of_yojson response.result)
  | Some (Ok _ | Error _) | None -> Alcotest.failf "%s was not answered" name

let ticket reply = unwrap (Context.ticket_of_reply reply)
let given reply = match ticket reply with Some ticket -> ticket | None -> Alcotest.fail "the call ended at once"
let wait client ticket = ask client Context.wait_tool (Context.wait_arguments ticket)
let rec end_of client one =
  let reply = wait client one in
  if Option.is_some (ticket reply) then end_of client one else reply
let until gate = `Assoc [ "until", `String gate ]
let slowly client gate = given (ask client "slow" (until gate))
let is label expected (reply : Rpc.tool_result) =
  Alcotest.(check bool) label true (Rpc.tool_result_to_yojson reply = Rpc.tool_result_to_yojson (said expected))

(* [slow] ends when its gate is opened, and [quick] at once. *)
let serving use = Eio_main.run @@ fun _ ->
  let client, server = Memory.create_pair () in
  let gates = List.map (fun name -> name, Eio.Promise.create ()) [ "one"; "two"; "broken" ] in
  let gate name = List.assoc name gates in
  let answer ?id:_ name arguments = match name, arguments with
    | "slow", Some (`Assoc [ "until", `String which ]) ->
      Eio.Promise.await (fst (gate which));
      if String.equal which "broken" then failwith "it broke" else said which
    | "quick", _ -> said "quick"
    | other, _ -> Alcotest.failf "nobody serves %s" other in
  let closed = ref false in
  Eio.Fiber.both
    (fun () ->
       Server.run ~name:"slow and quick" ~version:"1" ~max_reply_bytes:4096
         ~unfinished:{ Lane_worker_server.tools = [ "slow" ]; sleep = (fun _ -> Eio.Fiber.yield ()) }
         ~tools:(List.map (fun name -> Rpc.make_tool ~name ()) [ "slow"; "quick" ]) answer ~transport:server;
       closed := true)
    (fun () ->
       Fun.protect ~finally:(fun () -> Memory.close client) (fun () ->
           use client (fun name -> Eio.Promise.resolve (snd (gate name)) ()) (fun () -> !closed)))

let each_call_has_its_own_end () = serving @@ fun client open_ _ ->
  let one = slowly client "one" in
  let two = slowly client "two" in
  is "another call is answered meanwhile" "quick" (ask client "quick" (`Assoc []));
  Alcotest.(check (option int)) "a call that goes on keeps its ticket" (Some one) (ticket (wait client one));
  open_ "two";
  is "the later call ends first" "two" (end_of client two);
  Alcotest.(check (option int)) "and leaves the other one alone" (Some one) (ticket (wait client one));
  open_ "one";
  is "which has its own answer" "one" (end_of client one);
  Alcotest.(check (option bool)) "an answer is given once" (Some true) (wait client one).is_error

let a_call_that_is_soon_over_has_no_ticket () = serving @@ fun client open_ _ ->
  open_ "one";
  is "the answer itself" "one" (ask client "slow" (until "one"))

let a_call_that_breaks_ends () = serving @@ fun client open_ _ ->
  let ticket = slowly client "broken" in
  open_ "broken";
  let broken = end_of client ticket in
  Alcotest.(check (option bool)) "an error of its own" (Some true) broken.is_error;
  is "and the server goes on" "quick" (ask client "quick" (`Assoc []))

let what_goes_on_ends_before_the_server () = serving @@ fun client open_ is_closed ->
  ignore (slowly client "one" : int);
  Memory.close client;
  for _ = 1 to 20 do Eio.Fiber.yield () done;
  Alcotest.(check bool) "it waits for its call" false (is_closed ());
  open_ "one";
  for _ = 1 to 20 do Eio.Fiber.yield () done;
  Alcotest.(check bool) "and then ends" true (is_closed ())

let () =
  let test name run = Alcotest.test_case name `Quick run in
  Alcotest.run "lane_worker_server" [ "calls that take long", [
      test "each call has its own end" each_call_has_its_own_end;
      test "a call that is soon over has no ticket" a_call_that_is_soon_over_has_no_ticket;
      test "a call that breaks ends" a_call_that_breaks_ends;
      test "what goes on ends before the server" what_goes_on_ends_before_the_server ] ]
