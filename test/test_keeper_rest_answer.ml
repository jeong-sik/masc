(** How the answer to one REST read is read
    (docs/rfc/RFC-a-keeper-reads-a-services-rest-api-with-a-key-of-its-own.md,
    section 2.5): which statuses answer and which of the others may answer
    later, whether a body is text or bytes, and how much of a failure
    reaches the model. Pure functions on made-up responses: nothing here
    reaches a network. *)

module Answer = Keeper_rest_answer
module Http = Masc_http_client
module Pool = Http.Pool

let check = Alcotest.check
let str = Alcotest.string
let bool = Alcotest.bool

let contains ~needle haystack =
  let n = String.length needle and h = String.length haystack in
  let rec scan i = i + n <= h && (String.sub haystack i n = needle || scan (i + 1)) in
  n = 0 || scan 0
;;

(* The failure of a status the service answered with. *)
let failed_status ?(headers = []) status : Answer.failure =
  match Answer.outcome_of ~fields:None (Ok { Http.status; headers; body = "" }) with
  | Answer.Failed (Answer.Status _ as failure) -> failure
  | Answer.Answered _ -> Alcotest.failf "%d is an answer" status
  | Answer.Failed (Answer.Way _) -> Alcotest.fail "a status was read as a way failure"
;;

let refusal_of failure =
  match failure with
  | Answer.Status { refusal; _ } -> refusal
  | Answer.Way _ -> Alcotest.fail "a status was read as a way failure"
;;

let retry_after_of failure =
  match failure with
  | Answer.Status { retry_after; _ } -> retry_after
  | Answer.Way _ -> Alcotest.fail "a status was read as a way failure"
;;

(* The model's words for a status, and whether the read may answer later. *)
let words ?(headers = []) ?(shown = None) status = Answer.failure_text (failed_status ~headers status) ~shown

let later status = snd (words status)

(* The model's words for a request that produced no response, and whether
   the read may answer later. *)
let way_words answer =
  let way =
    match Answer.outcome_of ~fields:None answer with
    | Answer.Failed (Answer.Way way) -> Answer.Way way
    | Answer.Answered _ -> Alcotest.fail "a client failure was read as an answer"
    | Answer.Failed (Answer.Status _) -> Alcotest.fail "a client failure was read as a status"
  in
  Answer.failure_text way ~shown:None
;;

let client failure = way_words (Error (Http.Request_failed failure))

let test_every_2xx_is_an_answer_and_no_other_status_is () =
  let is_answer status =
    match Answer.outcome_of ~fields:None (Ok { Http.status; headers = []; body = "" }) with
    | Answer.Answered _ -> true
    | Answer.Failed _ -> false
  in
  List.iter
    (fun status -> check bool (Printf.sprintf "%d is an answer" status) true (is_answer status))
    [ 200; 201; 204; 299 ];
  List.iter
    (fun status -> check bool (Printf.sprintf "%d is not an answer" status) false (is_answer status))
    [ 100; 301; 307; 400; 401; 403; 404; 429; 500; 599; 600 ]
;;

(* The design's table. A rate limit and a server error may answer later;
   every other refusal cannot. *)
let test_each_status_is_the_refusal_of_its_row () =
  let open Answer in
  let row status refusal may_answer_later =
    check bool (Printf.sprintf "%d is its row's refusal" status) true
      (refusal_of (failed_status status) = refusal);
    check bool (Printf.sprintf "%d may answer later: %b" status may_answer_later) may_answer_later
      (later status)
  in
  row 301 Redirect false;
  row 307 Redirect false;
  row 401 Unauthorized false;
  row 403 Forbidden false;
  row 400 Client_error false;
  row 404 Client_error false;
  row 422 Client_error false;
  row 429 Rate_limited true;
  row 500 Server_error true;
  row 503 Server_error true;
  row 599 Server_error true;
  row 600 Other_status false;
  row 100 Other_status false
;;

let test_the_words_name_the_case_the_status_and_the_body () =
  let text ?shown status = fst (words ?shown status) in
  check str "a redirect names no place to go to"
    "The service answered 301, a redirect. The declared address is wrong. A redirect is not \
     followed, so the key stays with the declared host."
    (text 301);
  check str "401 says the Keeper's key was refused and who replaces it"
    "The service answered 401: this Keeper's key was refused. The operator puts the key in \
     this Keeper's secrets."
    (text 401);
  check str "403 names both a short scope and a refused key"
    "The service answered 403: the key's scope may be short for this read, or the key was \
     refused."
    (text 403);
  check str "another 4xx is its status" "The service answered 404." (text 404);
  check str "a 5xx is its status" "The service answered 503." (text 503);
  check str "a status outside the classes is its status" "The service answered 600." (text 600);
  check str "the start of the body follows"
    "The service answered 404. The service said: nothing there"
    (text ~shown:(Some "nothing there") 404);
  check str "a rate limit carries its Retry-After"
    "The service answered 429 and asks to wait. It asks to wait: Retry-After 30. The service \
     said: slow down"
    (fst (words ~headers:[ ("Retry-After", "30") ] ~shown:(Some "slow down") 429));
  check str "a rate limit without one" "The service answered 429 and asks to wait." (text 429)
;;

let test_a_body_is_text_or_bytes_by_its_content_type () =
  let kind ?content_type body =
    let headers = match content_type with None -> [] | Some type_ -> [ ("content-type", type_) ] in
    match Answer.outcome_of ~fields:None (Ok { Http.status = 200; headers; body }) with
    | Answer.Answered (Answer.Text _) -> "text"
    | Answer.Answered (Answer.Bytes { content_type; _ }) -> "bytes " ^ content_type
    | Answer.Failed _ -> "failed"
  in
  let is_text ?content_type () =
    check str
      (match content_type with None -> "no content type" | Some type_ -> type_)
      "text" (kind ?content_type "x")
  in
  is_text ();
  is_text ~content_type:"text/plain; charset=utf-8" ();
  is_text ~content_type:"TEXT/HTML" ();
  is_text ~content_type:"application/xhtml+xml" ();
  is_text ~content_type:"application/json; charset=utf-8" ();
  is_text ~content_type:"application/vnd.api+json" ();
  is_text ~content_type:"application/xml" ();
  is_text ~content_type:"text/xml" ();
  is_text ~content_type:"image/svg+xml" ();
  is_text ~content_type:"; charset=utf-8" ();
  check str "an image" "bytes image/png" (kind ~content_type:"image/png" "x");
  check str "a stream of bytes" "bytes application/octet-stream"
    (kind ~content_type:"application/octet-stream" "x");
  check str "a document" "bytes application/pdf" (kind ~content_type:"application/pdf" "x");
  check str "the parameters are not part of what a body is named by" "bytes image/png"
    (kind ~content_type:{|image/png; name="a b"|} "x");
  check bool "an empty body is empty text, whatever its type" true
    (Answer.outcome_of ~fields:None (Ok { Http.status = 200; headers = [ ("content-type", "image/png") ]; body = "" })
     = Answer.Answered (Answer.Text ""))
;;

(* What names a body that is not text: the type and the subtype alone, and
   only when both are tokens. The parameters are dropped unread, since a
   service may write anything in them. *)
let test_a_content_type_is_named_by_its_type_and_subtype_alone () =
  let named = Answer.media_type in
  check str "the parameters are dropped" "application/octet-stream"
    (named {|application/octet-stream; name="a key"|});
  check str "the case stays, so a key in it is still the key" "application/sk-AbC" (named "application/sk-AbC; x=1");
  check str "the punctuation of a token stays" "application/sk-abc_1.2~3+4!#" (named "application/sk-abc_1.2~3+4!#");
  check str "the space before a parameter is not part of the type" "text/plain" (named "text/plain ; x=1");
  check str "a parameter with no value is dropped like any other" "application/json" (named "application/json;x");
  List.iter
    (fun declared ->
       check str (Printf.sprintf "%S is not a type and a subtype" declared) "application/octet-stream"
         (named declared))
    [ ""; "application"; "/json"; "application/"; "application//x"; "application/a/b"
    ; {|application/a"b|}; "application/a\\b"; "appli cation/json"; "application/json x"
    ]
;;

(* A Retry-After is read for a rate limit alone, and only as delay-seconds:
   ASCII digits and nothing else, as RFC 9110 defines it. A number cannot
   hold the key. Anything else, an HTTP-date included, is not shown and not
   cut, since a cut could leave part of the key. *)
let test_retry_after_is_read_for_a_rate_limit_alone_and_only_as_delay_seconds () =
  let retry_after status headers = retry_after_of (failed_status ~headers status) in
  let option = Alcotest.option Alcotest.string in
  check option "a 429 carries it" (Some "120") (retry_after 429 [ ("Retry-After", "120") ]);
  check option "whatever the case of its name" (Some "120")
    (retry_after 429 [ ("retry-after", "120") ]);
  check option "absent" None (retry_after 429 []);
  check option "empty" None (retry_after 429 [ ("Retry-After", "") ]);
  check option "a server error reads no header" None
    (retry_after 503 [ ("Retry-After", "120") ]);
  check option "a forbidden answer reads no header" None
    (retry_after 403 [ ("Retry-After", "120") ]);
  check option "an HTTP-date is not shown" None
    (retry_after 429 [ ("Retry-After", "Wed, 21 Oct 2015 07:28:00 GMT") ]);
  check option "other bytes before digits are not shown" None
    (retry_after 429 [ ("Retry-After", String.make 37 'x' ^ "123456") ]);
  check option "digits followed by other bytes are not shown" None
    (retry_after 429 [ ("Retry-After", "120" ^ String.make 37 'x') ]);
  check option "a space after the digits is not delay-seconds" None
    (retry_after 429 [ ("Retry-After", "120 ") ]);
  check option "a decimal is not delay-seconds" None (retry_after 429 [ ("Retry-After", "1.5") ]);
  check option "a plus is not delay-seconds" None (retry_after 429 [ ("Retry-After", "+120") ]);
  check option "64 digits are shown whole" (Some (String.make 64 '9'))
    (retry_after 429 [ ("Retry-After", String.make 64 '9') ]);
  check option "more than 64 digits are not shown" None
    (retry_after 429 [ ("Retry-After", String.make 65 '9') ])
;;

let test_a_failure_s_body_reaches_the_model_only_as_its_first_512_bytes () =
  check (Alcotest.int) "a short body is whole" 13 (String.length (Answer.failure_body "nothing there"));
  check (Alcotest.int) "a long body is 512 bytes" 512
    (String.length (Answer.failure_body (String.make 600 'a')));
  check str "and it is the beginning" (String.make 512 'a') (Answer.failure_body (String.make 600 'a'));
  check (Alcotest.int) "cut at a character boundary" 510
    (String.length (Answer.failure_body (String.concat "" (List.init 200 (fun _ -> "한")))));
  check (Alcotest.int) "bytes that are not UTF-8 are still cut to 512" 512
    (String.length (Answer.failure_body (String.make 600 '\255')));
  check str "an empty body" "" (Answer.failure_body "")
;;

let test_a_client_failure_says_what_happened_and_whether_the_read_may_answer_later () =
  let origin : Pool.origin = { Pool.scheme = "https"; host = "api.example.test"; port = 443 } in
  let text failure = fst (client failure) in
  let later failure = snd (client failure) in
  check str "a body over the limit names the limit"
    "The service answered with more than 4096 bytes, the limit of one answer. Nothing of the \
     body was kept."
    (text (Pool.Body_limit_exceeded { status = 200; limit = 4096 }));
  check bool "and does not answer later" false (later (Pool.Body_limit_exceeded { status = 200; limit = 4096 }));
  check str "a timeout says after how long" "The service did not answer within 30 seconds."
    (text (Pool.Timed_out { after_seconds = 30.0 }));
  check bool "a timeout may answer later" true (later (Pool.Timed_out { after_seconds = 30.0 }));
  check bool "an idle timeout too" true (later (Pool.Idle_timed_out { after_seconds = 5.0 }));
  let connect_failed = Pool.Connect_failed { origin; failure = Pool.No_addresses; retry = Pool.Retry_unblocked } in
  check bool "a connection failure is the client's words, which name the host" true
    (contains ~needle:"The service could not be reached: DNS resolution failed: no stream addresses: https://api.example.test:443"
       (text connect_failed));
  check bool "a connection failure may answer later" true (later connect_failed);
  check bool "a held-back connection too" true
    (later (Pool.Connect_held_back { origin; failure = Pool.Establishment_timeout; retry_in_seconds = 3.0 }));
  check str "a failed exchange" "The service could not be reached: connection closed"
    (text (Pool.Exchange_failed "connection closed"));
  check bool "a failed exchange may answer later" true (later (Pool.Exchange_failed "closed"));
  check str "a request the client refused" "The request was not sent: max_body_bytes must be non-negative"
    (text (Pool.Invalid_request (Pool.Negative_body_limit (-1))));
  check bool "a request the client refused does not answer later" false
    (later (Pool.Invalid_request Pool.No_resolved_addresses));
  check str "no pool" "This process has no HTTP client pool, so the request was not sent."
    (fst (way_words (Error Http.Pool_unavailable)));
  check bool "no pool does not answer later" false (snd (way_words (Error Http.Pool_unavailable)))
;;

(* A body the service compressed is refused. The client decodes a body only
   when the request asked for compression, and this read does not ask: the
   bytes arrive as they were sent, and the redaction cannot see inside
   them. *)
let test_a_body_the_service_compressed_is_refused () =
  let outcome headers status body = Answer.outcome_of ~fields:None (Ok { Http.status = status; headers; body }) in
  let gzip = [ ("Content-Type", "text/plain"); ("Content-Encoding", "gzip") ] in
  (match outcome gzip 200 "anything" with
   | Answer.Failed (Answer.Way (Answer.Compressed as failure)) ->
       let words () = Answer.failure_text (Answer.Way failure) ~shown:None in
       check str "its words"
         "The service sent its body compressed, with a coding this client does not decode. Nothing \
          of the body was kept."
         (fst (words ()));
       check bool "and it cannot answer later" false (snd (words ()))
   | Answer.Failed _ -> Alcotest.fail "a compressed answer was read as another failure"
   | Answer.Answered _ -> Alcotest.fail "a compressed answer was read as an answer");
  check bool "identity is no compression" true
    (outcome [ ("Content-Encoding", "identity") ] 200 "text" = Answer.Answered (Answer.Text "text"));
  check bool "whatever the case and the spaces around the coding" true
    (Answer.compressed [ ("content-encoding", " GZip ") ]);
  check bool "another coding" true (Answer.compressed [ ("Content-Encoding", "br") ]);
  check bool "identity beside another coding, in another header" true
    (Answer.compressed [ ("Content-Encoding", "identity"); ("Content-Encoding", "gzip") ]);
  check bool "identity and identity" false (Answer.compressed [ ("Content-Encoding", "identity, identity") ]);
  check bool "no Content-Encoding at all" false (Answer.compressed [ ("Content-Type", "text/plain") ]);
  (* A status is told without its compressed body, and reads no header for
     it. *)
  (match
     Answer.outcome_of ~fields:None
       (Ok { Http.status = 500; headers = [ ("Content-Encoding", "gzip"); ("Retry-After", "120") ]; body = "the key" })
   with
   | Answer.Failed (Answer.Status { status = 500; body = ""; retry_after = None; _ }) -> ()
   | Answer.Failed (Answer.Status _) -> Alcotest.fail "a compressed failure kept its body or read a header"
   | Answer.Failed (Answer.Way _) | Answer.Answered _ -> Alcotest.fail "a 500 was read as something else")
;;

(* A read that names the fields of its answer keeps those members of every
   object and nothing else. What the service puts in a member no one named,
   one it adds later included, is not shown. *)
let test_a_read_keeps_the_declared_fields_of_a_json_answer_alone () =
  let answer ?(status = 200) ?(headers = []) body =
    Answer.outcome_of ~fields:(Some [ "name"; "files"; "key" ]) (Ok { Http.status; headers; body })
  in
  let shown ?status ?headers body =
    match answer ?status ?headers body with
    | Answer.Answered (Answer.Text text) -> text
    | Answer.Answered (Answer.Bytes _) -> "bytes"
    | Answer.Failed (Answer.Way Answer.Not_json) -> "not JSON"
    | Answer.Failed (Answer.Status { body; _ }) -> "refused: " ^ body
    | Answer.Failed (Answer.Way _) -> "another failure"
  in
  check str "at every depth"
    {|{"name":"Design","files":[{"key":"k1","name":"Home"},{"key":"k2","name":null}]}|}
    (shown
       {|{"name":"Design","owner":{"name":"A person"},"files":[{"key":"k1","name":"Home","image":"https://images.test/1"},{"key":"k2","name":null,"seen":[{"name":"x"}]}]}|});
  check str "an array at the top" {|[{"name":"a"},{}]|} (shown {|[{"name":"a","image":"b"},{"image":"c"}]|});
  check str "an empty answer stays empty" "" (shown "");
  check str "text that is not JSON is not shown" "not JSON" (shown "name: Design, image: https://images.test/1");
  check str "nor is a body that is not text" "not JSON"
    (shown ~headers:[ ("content-type", "image/png") ] "name");
  check str "a refusal's words are the service's own" "refused: no such file" (shown ~status:404 "no such file");
  check Alcotest.bool "the same read cannot answer later" false
    (match answer "plain" with
     | Answer.Failed failure -> snd (Answer.failure_text failure ~shown:None)
     | Answer.Answered _ -> true)
;;

let () =
  Alcotest.run "keeper_rest_answer"
    [ ( "status",
        [ Alcotest.test_case "every 2xx is an answer and no other status is" `Quick
            test_every_2xx_is_an_answer_and_no_other_status_is
        ; Alcotest.test_case "each status is the refusal of its row" `Quick
            test_each_status_is_the_refusal_of_its_row
        ; Alcotest.test_case "the words name the case, the status and the body" `Quick
            test_the_words_name_the_case_the_status_and_the_body
        ] )
    ; ( "body",
        [ Alcotest.test_case "a body is text or bytes by its content type" `Quick
            test_a_body_is_text_or_bytes_by_its_content_type
        ; Alcotest.test_case "a content type is named by its type and subtype alone" `Quick
            test_a_content_type_is_named_by_its_type_and_subtype_alone
        ; Alcotest.test_case "Retry-After is read for a rate limit alone and only as delay-seconds" `Quick
            test_retry_after_is_read_for_a_rate_limit_alone_and_only_as_delay_seconds
        ; Alcotest.test_case "a failure's body reaches the model only as its first 512 bytes" `Quick
            test_a_failure_s_body_reaches_the_model_only_as_its_first_512_bytes
        ] )
    ; ( "way",
        [ Alcotest.test_case
            "a client failure says what happened and whether the read may answer later" `Quick
            test_a_client_failure_says_what_happened_and_whether_the_read_may_answer_later
        ; Alcotest.test_case "a read keeps the declared fields of a JSON answer alone" `Quick
            test_a_read_keeps_the_declared_fields_of_a_json_answer_alone
        ; Alcotest.test_case "a body the service compressed is refused" `Quick
            test_a_body_the_service_compressed_is_refused
        ] )
    ]
;;
