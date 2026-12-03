(* Stream_request against hand-made requests and the request bodies the
   server's parser was frozen with (apps/fixtures/keeper_chat/api_wire.json). *)

open Masc_desktop_chat

let api_wire =
  In_channel.with_open_bin "../../../fixtures/keeper_chat/api_wire.json" In_channel.input_all |> Yojson.Safe.from_string

let member name = function
  | `Assoc fields -> (
    match List.assoc_opt name fields with Some value -> value | None -> Alcotest.failf "no %s" name)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> Alcotest.failf "%s of a non-object" name

let string_value = function
  | `String text -> text
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ -> Alcotest.fail "not a string"

let read body =
  match Stream_request.of_body body with
  | Ok request -> request
  | Error message -> Alcotest.failf "%s: %s" body message

let a_new_message () =
  let request = Stream_request.make ~keeper:"imp" ~request_id:"op-1" ~message:"hi" in
  Alcotest.(check string) "first POST" {|{"request_id":"op-1","name":"imp","message":"hi"}|}
    (Stream_request.body request ~since_seq:None);
  Alcotest.(check string) "a resume changes only since_seq"
    {|{"request_id":"op-1","name":"imp","message":"hi","since_seq":3}|}
    (Stream_request.body request ~since_seq:(Some 3))

let read_back () =
  let request = Stream_request.make ~keeper:"imp" ~request_id:"op-1" ~message:"hi" in
  Alcotest.(check bool) "the same request" true (read (Stream_request.body request ~since_seq:None) = request);
  let refused body =
    match Stream_request.of_body body with Ok _ -> false | Error _ -> true
  in
  Alcotest.(check bool) "junk after the value" true (refused {|{"request_id":"op-1","name":"imp"} {}|});
  Alcotest.(check bool) "no name" true (refused {|{"request_id":"op-1"}|});
  Alcotest.(check bool) "not JSON" true (refused "hi")

(* Each body the server accepted reads here and comes back the same after a
   write: the app can resume any request the server takes. *)
let accepted_bodies () =
  let cases =
    match member "chat_stream_requests" api_wire with
    | `List cases -> cases
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ -> Alcotest.fail "not a list"
  in
  let accepted =
    List.filter
      (fun case ->
        match member "outcome" case with
        | `Assoc fields -> List.mem_assoc "accepted" fields
        | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> false)
      cases
  in
  Alcotest.(check bool) "has accepted cases" true (accepted <> []);
  List.iter
    (fun case ->
      let request = read (string_value (member "body" case)) in
      Alcotest.(check bool)
        (string_value (member "case" case))
        true
        (read (Stream_request.body request ~since_seq:request.since_seq) = request))
    accepted

let () =
  Alcotest.run "stream_request"
    [
      ( "request",
        [
          Alcotest.test_case "a new message" `Quick a_new_message;
          Alcotest.test_case "read back" `Quick read_back;
          Alcotest.test_case "accepted bodies" `Quick accepted_bodies;
        ] );
    ]
