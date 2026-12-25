open Llm_provider
module Stream = Http_request_stream

let check_body label expected ~fields json =
  Alcotest.(check (result string string)) label (Ok expected) (Stream.encode ~fields json)
;;

let test_final_fields_and_order () =
  let json = `Assoc [ "messages", `List [] ] in
  check_body "stream comes first" {|{"stream":true,"messages":[]}|}
    ~fields:Stream.Stream_only json;
  check_body "usage and stream come first"
    {|{"stream_options":{"include_usage":true},"stream":true,"messages":[]}|}
    ~fields:Stream.Stream_with_usage json
;;

let test_existing_fields_are_replaced () =
  let json =
    `Assoc
      [ "stream", `Bool false
      ; "stream", `Null
      ; "stream_options", `Assoc [ "include_usage", `Bool false ]
      ; "messages", `List []
      ]
  in
  check_body "no key appears twice"
    {|{"stream_options":{"include_usage":true},"stream":true,"messages":[]}|}
    ~fields:Stream.Stream_with_usage json;
  check_body "a stream without usage leaves the other field alone"
    {|{"stream":true,"stream_options":{"include_usage":false},"messages":[]}|}
    ~fields:Stream.Stream_only json
;;

let test_nonobject_refusal () =
  List.iter
    (fun json ->
       List.iter
         (fun fields ->
            Alcotest.(check bool) "a request that is not an object is refused" true
              (Result.is_error (Stream.encode ~fields json)))
         [ Stream.Stream_only; Stream.Stream_with_usage ])
    [ `Null; `Bool false; `Int 1; `Float 1.25; `String "{}"; `List [] ]
;;

let () =
  Alcotest.run
    "http_request_stream"
    [ ( "streaming fields"
      , [ Alcotest.test_case "order" `Quick test_final_fields_and_order
        ; Alcotest.test_case "existing fields" `Quick test_existing_fields_are_replaced
        ; Alcotest.test_case "not an object" `Quick test_nonobject_refusal
        ] )
    ]
;;
