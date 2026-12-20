(** Native grouping is evidence about existing content, not a second payload. *)
open Llm_provider.Types
module Replay = Response_replay

let ok = function Ok value -> value | Error detail -> Alcotest.fail detail
let rejected label = function
  | Error _ -> ()
  | Ok _ -> Alcotest.fail label
let group kind content_count : Replay.group = { kind; content_count }
let content = [Text "checking"; Text "one"; Text "two"]
let groups = [group (Message Commentary) 1; group (Message Final_answer) 2]

let partition_roundtrip () =
  let replay = ok (Replay.make ~content groups) in
  let restored = ok (Replay.of_metadata ~content [Replay.metadata replay]) in
  Alcotest.(check bool) "native item and multi-part boundaries" true (restored = Some groups);
  Alcotest.(check bool) "parts stay in their own native item" true
    (ok (Replay.partition ~content replay) =
      [Message Commentary, [Text "checking"]; Message Final_answer, [Text "one"; Text "two"]])

let authority_failures () =
  rejected "phase witness must not cover tool content"
    (Replay.make ~content:[ToolUse {id="call";name="test";input=`Assoc []}]
       [group (Message Commentary) 1]);
  rejected "content is not silently dropped" (Replay.make ~content [group (Message Commentary) 1]);
  rejected "negative extent" (Replay.make ~content [group (Message Commentary) (-1)]);
  let entry = Replay.metadata groups in
  rejected "duplicate witness" (Replay.of_metadata ~content [entry;entry]);
  rejected "unknown phase" (Replay.of_metadata ~content
    [Replay.metadata_key, `List [`Assoc ["kind", `List [`String "Message"; `List [`String "future_phase"]]; "content_count", `Int 3]]])

let nullable_phase () =
  List.iter (fun phase ->
    let replay = ok (Replay.make ~content:[Text "answer"] [group (Message phase) 1]) in
    Alcotest.(check bool) "absent and null remain distinct" true
      (ok (Replay.of_metadata ~content:[Text "answer"] [Replay.metadata replay]) = Some replay))
    [Absent;Null;Commentary;Final_answer]

let assistant_history () =
  let response : api_response =
    {id="response";model="native";unreadable_tool_uses = []; stop_reason=EndTurn;content;usage=None;
     telemetry=Some {default_inference_telemetry with response_replay=Some groups}} in
  let message = match assistant_message_of_response response with
    | Ok message -> message
    | Error error -> Alcotest.fail (show_assistant_message_error error) in
  Alcotest.(check bool) "canonical assistant content unchanged" true (message.content = content);
  Alcotest.(check bool) "no aggregate phase invented" false
    (List.mem_assoc "openai.responses.phase" message.metadata);
  Alcotest.(check bool) "group carrier reaches actual history projection" true
    (ok (Replay.of_metadata ~content:message.content message.metadata) = Some groups);
  let telemetry = ok (inference_telemetry_of_yojson
    (inference_telemetry_to_yojson (Option.get response.telemetry))) in
  Alcotest.(check bool) "cache telemetry roundtrip" true (telemetry.response_replay = Some groups);
  let invalid = {response with content=[Text "different extent"]} in
  (match assistant_message_of_response invalid with
   | Error (Invalid_response_replay _) -> ()
   | Error (Reasoning_source_telemetry_missing | Reasoning_source_missing) | Ok _ ->
     Alcotest.fail "stale grouping admitted")

let admission_remap () =
  let original = [group (Message Commentary) 1;group Function_call 1;group Function_call 1;group (Message Final_answer) 1] in
  let original_content = [Text "checking";
    ToolUse {id="denied";name="not_registered";input=`Assoc []};
    ToolUse {id="accepted";name="original";input=`Assoc []};Text "answer"] in
  let retained = [Text "checking";ToolUse {id="accepted";name="normalized";input=`Assoc []};Text "answer"] in
  let replay = ok (Replay.retain ~original_content ~content:retained ~retained_indices:[0;2;3] original) in
  Alcotest.(check bool) "rejected tool group removed and later phase retained" true
    (replay = [group (Message Commentary) 1;group Function_call 1;group (Message Final_answer) 1]);
  rejected "repeated source position" (Replay.retain ~original_content ~content:retained ~retained_indices:[0;0;3] original);
  rejected "an invalid original partition cannot become valid by filtering"
    (Replay.retain ~original_content:[Text "short"] ~content:[]
       ~retained_indices:[] original)

let validation_and_partition_agree () =
  let check_case label blocks groups expected =
    let check = Alcotest.(check (result unit string)) in
    check (label ^ " validation") expected
      (Result.map ignore (Replay.make ~content:blocks groups));
    check (label ^ " partition") expected
      (Result.map ignore (Replay.partition ~content:blocks groups))
  in
  let tool = ToolUse {id="call";name="test";input=`Assoc []} in
  let empty_first = [group (Message Null) 0; group Function_call 1] in
  check_case "empty phase before a call" [tool] empty_first (Ok ());
  Alcotest.(check bool) "the empty phase retains its own item" true
    (ok (Replay.partition ~content:[tool] empty_first) =
     [Message Null, []; Function_call, [tool]]);
  check_case "short native message" [Text "a"] [group (Message Absent) 2]
    (Error "responses_replay:content_partition_short");
  check_case "negative count before cardinality" [tool] [group Reasoning (-1)]
    (Error "responses_replay:negative_content_count");
  check_case "malformed cardinality before a wrong block" [tool] [group Reasoning 2]
    (Error "responses_replay:non_message_cardinality");
  check_case "wrong block inside a message" [Text "a";tool] [group (Message Null) 2]
    (Error "responses_replay:content_kind_mismatch");
  check_case "the last extra block is detected" [tool; Text "extra"] [group Function_call 1]
    (Error "responses_replay:content_partition_long");
  let original = [group (Message Null) 1; group Function_call 1;group (Message Absent) 1] in
  let kept = ok (Replay.retain ~original_content:[Text "a";tool;Text "a"]
      ~content:[Text "a"] ~retained_indices:[2] original) in
  Alcotest.(check bool) "empty message keeps its phase, removed call leaves no group" true
    (kept = [group (Message Null) 0;group (Message Absent) 1])

let inline_block_identity () =
  let module I = Inline_content_replay in
  let reply = [Text "a"; Text "a"; Thinking {content="b";signature=None}; Text "a"] in
  let raw_content = "aa<think>b</think>a" in
  let make block_indices = I.make ~content:reply ~raw_content ~block_indices in
  let witness = ok (make [0;1;2;3]) in
  let check_error label expected = function
    | Error detail -> Alcotest.(check string) label expected detail
    | Ok _ -> Alcotest.fail label in
  check_error "uncovered text takes precedence over a bad identity"
    "inline_content_replay:uncovered_content" (make [max_int;1;2;3]);
  check_error "a huge position cannot size the index"
    "inline_content_replay:invalid_block_identity" (make [0;1;2;3;max_int]);
  check_error "equal text does not make two positions interchangeable"
    "inline_content_replay:invalid_block_identity" (make [1;0;2;3]);
  let shortened = List.tl reply in
  Alcotest.(check bool) "the other copy cannot stand in for the removed occurrence" true
    (ok (I.retain ~original_content:reply ~content:shortened ~retained_indices:[1;2;3] witness) = None)

let unchanged_metadata () =
  let module I = Inline_content_replay in
  let content = [Text "a"; Thinking {content="b";signature=None}; Text "a"] in
  let inline = I.metadata (ok (I.make ~content ~raw_content:"a<think>b</think>a"
      ~block_indices:[0;1;2])) in
  let native = Replay.metadata
      [group (Message Commentary) 1; group Reasoning 1; group (Message Null) 1] in
  let left = "other", `Int 1 and right = "other", `Int 2 in
  let reverse_fields = function `Assoc fields -> `Assoc (List.rev fields) | value -> value in
  let responses = match snd native with
    | `List groups -> fst native, `List (List.map reverse_fields groups)
    | _ -> Alcotest.fail "native metadata must contain a list" in
  let metadata = [left; responses; right; (fst inline, reverse_fields (snd inline))] in
  let message = make_message ~role:Assistant ~metadata content in
  let checked = ok (Message_replay.check message) in
  let restore keep_inline = Message_replay.unchanged ~keep_inline checked in
  Alcotest.(check bool) "canonical carriers and unrelated duplicate fields" true
    (restore true = {message with metadata=[inline;left;native;right]});
  Alcotest.(check bool) "policy clears just the inline carrier" true
    (restore false = {message with metadata=[left;native;right]});
  let next = ref 0 in
  let keep _ = incr next; !next = 3 in
  let last = ok (Message_replay.filter_without_inline ~keep checked) in
  let phases = Replay.metadata [group (Message Commentary) 0; group (Message Null) 1] in
  Alcotest.(check bool) "the last equal text belongs to the later phase" true
    (last = {message with content=[Text "a"]; metadata=[left;phases;right]});
  let empty = ok (Message_replay.filter_without_inline ~keep:(fun _ -> false) checked) in
  let empty_phases = Replay.metadata [group (Message Commentary) 0; group (Message Null) 0] in
  Alcotest.(check bool) "empty phases survive removing every block" true
    (empty.content = [] && empty.metadata = [left;empty_phases;right]);
  rejected "original evidence cannot be checked against edited blocks"
    (Message_replay.check {message with content=[Text "edited"]})

let chat_control () =
  let response : api_response =
    {id="chat";model="fixture";unreadable_tool_uses = []; stop_reason=EndTurn;content;usage=None;telemetry=None} in
  match assistant_message_of_response response with
  | Ok {metadata=[];content=actual;_} -> Alcotest.(check bool) "chat remains unchanged" true (actual=content)
  | Ok _ | Error _ -> Alcotest.fail "ordinary Chat gained native grouping"

let () = Alcotest.run "Responses replay carrier" ["carrier",[
  Alcotest.test_case "partition and roundtrip" `Quick partition_roundtrip;
  Alcotest.test_case "authority failures" `Quick authority_failures;
  Alcotest.test_case "nullable phase" `Quick nullable_phase;
  Alcotest.test_case "actual assistant projection" `Quick assistant_history;
  Alcotest.test_case "admission remap" `Quick admission_remap;
  Alcotest.test_case "validation and native grouping agree" `Quick validation_and_partition_agree;
  Alcotest.test_case "inline block positions and channel runs" `Quick inline_block_identity;
  Alcotest.test_case "unchanged metadata stays canonical" `Quick unchanged_metadata;
  Alcotest.test_case "Chat control" `Quick chat_control]]
