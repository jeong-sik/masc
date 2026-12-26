(** Chat and Responses replay conformance through the production public codecs.
    Local deterministic wire fixtures do not establish provider account behavior. *)
open Llm_provider
open Types
module Codec = Backend_openai_responses
module Stream = Streaming
module Acc = Complete_stream_acc

let config request_path = Provider_config.make
  ~kind:Provider_config.OpenAI_compat ~provider_id:"openai" ~model_id:"gpt-5.5"
  ~base_url:"https://api.openai.com" ~request_path ~max_tokens:128 ()

let replay_input_items message =
  Codec.build_request ~config:(config "/v1/responses") ~messages:[message] ()
  |> Yojson.Safe.from_string |> Yojson.Safe.Util.member "input" |> Yojson.Safe.Util.to_list

module Sync = struct
let ok = function Ok value -> value | Error detail -> Alcotest.fail detail
let rec canonical = function
 | `Assoc fields -> `Assoc(List.map(fun(k,v)->k,canonical v)fields |> List.sort(fun(a,_)(b,_)->String.compare a b))
 | `List items -> `List(List.map canonical items)
 | (`Null|`Bool _|`Int _|`Intlit _|`Float _|`String _) as value -> value
let equal_items a b = canonical(`List a)=canonical(`List b)
let item ?phase texts = `Assoc (["type",`String "message";"role",`String "assistant";"content",`List(List.map(fun text->`Assoc["type",`String"output_text";"text",`String text])texts)] @ match phase with None->[]|Some phase->["phase",phase])
let response items = Yojson.Safe.to_string (`Assoc["id",`String "response";"model",`String "fixture";"status",`String "completed";"output",`List items])
let parse wire = match Codec.parse_response_result wire with
  | Ok {response;_} -> response | Error {detail;_} -> Alcotest.fail detail
let projected wire = let response=parse wire in match assistant_message_of_response response with Ok message->message|Error error->Alcotest.fail(show_assistant_message_error error)
let parts () =
 let input=[item ~phase:(`String"commentary") ["checking"];item ~phase:(`String"final_answer") ["one";"two"]] in
 let message=projected(response input) in
 Alcotest.(check bool) "original per-item phases and multiText" true (equal_items (replay_input_items message) input)
let nullable () = List.iter(fun phase->let input=[item ?phase ["answer"]] in Alcotest.(check bool) "nullable exact replay" true (equal_items (replay_input_items(projected(response input))) input)) [None;Some `Null;Some (`String "commentary");Some (`String "final_answer")]
let bad_phase () = match Codec.parse_response_result (response[item ~phase:(`String "not_a_known_phase") ["answer"]]) with Error _->()|Ok _->Alcotest.fail"unknown phase accepted"
let tool_order () =
 let call=`Assoc["type",`String"function_call";"call_id",`String"call";"name",`String"test";"arguments",`String"{}"] in
 let input=[item ~phase:(`String"commentary") ["checking"];call;item ~phase:(`String"final_answer") ["answer"]] in
 Alcotest.(check bool) "tool remains between native messages" true (equal_items (replay_input_items(projected(response input))) input)
let telemetry_roundtrip () =
 let input=[item ~phase:(`String"commentary") ["checking"];item ~phase:(`String"final_answer") ["answer"]] in
 let response=parse(response input) in
 let telemetry=Option.map(fun t->ok(inference_telemetry_of_yojson(inference_telemetry_to_yojson t)))response.telemetry in
 let restored={response with telemetry} in
 let message=match assistant_message_of_response restored with Ok m->m|Error e->Alcotest.fail(show_assistant_message_error e) in
 Alcotest.(check bool) "replay after actual telemetry codec" true (equal_items (replay_input_items message) input)

end

module Streams = struct
let rec canonical = function
 | `Assoc fields -> `Assoc(List.map(fun(k,v)->k,canonical v)fields |> List.sort(fun(a,_)(b,_)->String.compare a b))
 | `List items -> `List(List.map canonical items)
 | (`Null|`Bool _|`Int _|`Intlit _|`Float _|`String _) as value -> value
let equal_items a b=canonical(`List a)=canonical(`List b)
let item ?phase texts=`Assoc(["type",`String"message";"role",`String"assistant";"content",`List(List.map(fun text->`Assoc["type",`String"output_text";"text",`String text])texts)] @ match phase with None->[]|Some phase->["phase",phase])
let call=`Assoc["type",`String"function_call";"call_id",`String"call";"name",`String"test";"arguments",`String"{}"]
let response_event fields = `Assoc ["response", `Assoc (("id", `String "response") :: fields)]
let created = response_event ["model", `String "fixture"]
let feed state acc kind json=let events,_=Stream.responses_sse_to_events state (Some kind) (Yojson.Safe.to_string json) in List.iter(Acc.accumulate_event acc)events
let start ()=let state=Stream.create_openai_stream_state() and acc=Acc.create_stream_acc() in feed state acc "response.created" created;state,acc
let terminal ?(status="completed") ?reason state acc output=feed state acc (if status="incomplete" then "response.incomplete" else "response.completed") (response_event (["status",`String status;"output",`List output] @ match reason with None->[]|Some reason->["incomplete_details",`Assoc["reason",`String reason]]))
let done_item state acc output_index item=feed state acc "response.output_item.done" (`Assoc["output_index",`Int output_index;"item",item])
let delta state acc output_index content_index text=feed state acc "response.output_text.delta" (`Assoc["output_index",`Int output_index;"content_index",`Int content_index;"delta",`String text])
let result acc=match Acc.finalize_stream_acc acc with Ok response->response|Error _->Alcotest.fail "canonical stream refused response"
let replay acc=match assistant_message_of_response(result acc)with Ok message->replay_input_items message|Error error->Alcotest.fail(show_assistant_message_error error)
let native_order ()=
 let state,acc=start() in
 delta state acc 2 1 "two";delta state acc 0 0 "checking";
 feed state acc "response.output_item.added" (`Assoc["output_index",`Int 1;"item",call]);
 let output=[item ~phase:(`String"commentary") ["checking"];call;item ~phase:(`String"final_answer") ["one";"two"]] in
 List.iteri(done_item state acc)output;terminal state acc output;
 Alcotest.(check bool) "native order, equal indices in distinct items and multipart" true(equal_items(replay acc)output)
let nullable ()=List.iter(fun phase->let state,acc=start()in let output=[item ?phase["answer"]]in done_item state acc 0(List.hd output);terminal state acc output;Alcotest.(check bool) "per-item nullable phase" true(equal_items(replay acc)output)) [None;Some `Null;Some(`String"commentary");Some(`String"final_answer")]
let item_done_without_terminal_output ()=let state,acc=start()in let output=[item ~phase:(`String"commentary")["checking"];item ~phase:(`String"final_answer")["answer"]]in List.iteri(done_item state acc)output;feed state acc "response.completed" (response_event ["status", `String "completed"]);Alcotest.(check bool) "actual done boundaries retained" true(equal_items(replay acc)output)
let invalid_phase ()=let state,acc=start()in done_item state acc 0(item ~phase:(`String"invalid")["answer"]);terminal state acc [];match Acc.finalize_stream_acc acc with Error _->()|Ok _->Alcotest.fail"unknown native phase accepted"
let unterminated ()=let state,acc=start()in done_item state acc 0(item ~phase:(`String"commentary")["checking"]);match Acc.finalize_stream_acc acc with Error error->Alcotest.(check bool) "typed missing terminal" true (error=Stream_incomplete{reason="stream_terminated_without_stop_reason"})|Ok _->Alcotest.fail"missing terminal promoted"
let partial_tool ()=let state,acc=start()in let message=item ~phase:(`String"commentary")["checking"]in terminal ~status:"incomplete" ~reason:"max_output_tokens" state acc [message;call];let response=result acc in Alcotest.(check bool) "truncation retained" true(response.stop_reason=MaxTokens);Alcotest.(check bool) "partial tool excluded without losing message phase" true(equal_items(replay acc)[message])
let snapshot_conflict ()=let state,acc=start()in delta state acc 0 0 "different";terminal state acc[item ~phase:(`String"final_answer")["answer"]];match Acc.finalize_stream_acc acc with Error _->()|Ok _->Alcotest.fail"conflicting authoritative text silently replaced"
let no_duplicate_block () =
  let state, acc = start () in
  delta state acc 0 0 "answer";
  Acc.accumulate_event acc
    (ResponsesOutputItems [ Replay_item (Response_replay.Message Final_answer, [ 0; 0 ]) ]);
  feed state acc "response.completed" (response_event [ "status", `String "completed" ]);
  match Acc.finalize_stream_acc acc with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "duplicate block witness accepted"
;;

(* Open the partial call first. Its block number (0) differs from its
   output_index (1), and the same name can also belong to a finished call. *)
let unfinished_call state acc pieces =
  let entry status arguments =
    `Assoc
      [ "type", `String "function_call"
      ; "id", `String "fc_cut"
      ; "name", `String "test"
      ; "call_id", `String "cut"
      ; "status", `String status
      ; "arguments", `String arguments
      ]
  in
  feed state acc "response.output_item.added"
    (`Assoc [ "output_index", `Int 1; "item", entry "in_progress" "" ]);
  List.iter
    (fun part ->
       feed state acc "response.function_call_arguments.delta"
         (`Assoc [ "output_index", `Int 1; "item_id", `String "fc_cut"; "delta", `String part ]))
    pieces;
  entry "incomplete" (String.concat "" pieces)
;;

let unfinished_sibling () =
  let message = item ~phase:(`String "commentary") [ "checking" ] in
  let check pieces ~sibling =
    let state, acc = start () in
    let cut = unfinished_call state acc pieces in
    let remaining = if sibling then [ call ] else [] in
    if sibling then done_item state acc 2 call;
    terminal state acc (message :: cut :: remaining);
    let response = result acc in
    Alcotest.(check bool) "only a completed sibling requests a tool" true
      (response.stop_reason = if sibling then StopToolUse else EndTurn);
    Alcotest.(check bool) "nothing to repair" true (response.unreadable_tool_uses = []);
    Alcotest.(check bool) "keep message phase, call identity and replay order" true
      (equal_items (replay acc) (message :: remaining))
  in
  List.iter
    (fun pieces -> check pieces ~sibling:false; check pieces ~sibling:true)
    [ []; [ {|{"q":|} ]; [ {|{"q":|}; "1}" ]; [ "{}" ] ]
;;

let unfinished_item_done_survives_echo () =
  let check ~done_seen output_fields =
    let state, acc = start () in
    let cut = unfinished_call state acc [ "{}" ] in
    if done_seen then done_item state acc 1 cut;
    feed state acc "response.completed"
      (response_event (("status", `String "completed") :: output_fields));
    let response = result acc in
    Alcotest.(check bool) "no tool or repair after an unfinished item" true
      (response.content = [] && response.unreadable_tool_uses = []);
    Alcotest.(check bool) "no call is replayed" true
      (Option.bind response.telemetry (fun t -> t.response_replay) = Some []);
    Alcotest.(check bool) "completed response ends the turn" true
      (response.stop_reason = EndTurn)
  in
  List.iter
    (fun done_seen ->
       check ~done_seen [];
       check ~done_seen [ "output", `List [] ])
    [ false; true ];
  let echo =
    `Assoc
      [ "type", `String "function_call"
      ; "id", `String "fc_cut"
      ; "call_id", `String "cut"
      ; "name", `String "test"
      ; "arguments", `String "{}"
      ]
  in
  check ~done_seen:true [ "output", `List [ echo ] ];
  let state, acc = start () in
  let _ = unfinished_call state acc [ "{}" ] in
  terminal state acc [ echo ];
  let response = result acc in
  Alcotest.(check bool) "a terminal item can still finish an open call" true
    (response.stop_reason = StopToolUse
     && response.content = [ ToolUse { id = "cut"; name = "test"; input = `Assoc [] } ])
;;

let check_sibling_output ~done_seen pieces (label, echo) =
  let state, acc = start () in
  let cut = unfinished_call state acc pieces in
  if done_seen then done_item state acc 1 cut;
  done_item state acc 2 call;
  let response = response_event (("status", `String "completed") :: echo cut) in
  let events, _ =
    Stream.responses_sse_to_events state (Some "response.completed") (Yojson.Safe.to_string response)
  in
  List.iter (Acc.accumulate_event acc) events;
  Alcotest.(check bool) (label ^ " retains the wire tool stop") true
    (List.exists
       (function MessageDelta { stop_reason = Some StopToolUse; _ } -> true | _ -> false)
       events);
  let answer = result acc in
  Alcotest.(check bool) (label ^ " keeps the completed call exactly once") true
    (answer.stop_reason = StopToolUse && answer.unreadable_tool_uses = []
     && answer.content = [ ToolUse { id = "call"; name = "test"; input = `Assoc [] } ]);
  Alcotest.(check bool) (label ^ " replays only the sibling") true (equal_items (replay acc) [ call ])
;;

let sibling_output () =
  let output items = [ "output", `List items ] in
  List.iter
    (fun delivery ->
       List.iter
         (fun pieces ->
            check_sibling_output ~done_seen:false pieces delivery;
            check_sibling_output ~done_seen:true pieces delivery)
         [ []; [ {|{"q":|} ]; [ "{}" ] ])
    [ "absent output", (fun _ -> [])
    ; "empty output", (fun _ -> output [])
    ; "only the unfinished call", (fun cut -> output [ cut ])
    ; "only the completed call by call_id", (fun _ -> output [ call ])
    ; "both calls in reverse order", (fun cut -> output [ call; cut ])
    ]
;;

let conflicting_phase ()=let state,acc=start()in done_item state acc 0(item ~phase:(`String"commentary")["same"]);terminal state acc[item ~phase:(`String"final_answer")["same"]];match Acc.finalize_stream_acc acc with Error _->()|Ok _->Alcotest.fail"a completed item changed its phase"
let named id = function `Assoc fields->`Assoc(("id",`String id)::fields)|`Null|`Bool _|`Int _|`Intlit _|`Float _|`String _|`List _->Alcotest.fail"item fixture is not object"
let conflicting_identity ()=let state,acc=start()in let first=named "native-a"(item ~phase:(`String"commentary")["same"])in done_item state acc 0 first;terminal state acc[named "native-b"(item ~phase:(`String"commentary")["same"])];match Acc.finalize_stream_acc acc with Error _->()|Ok _->Alcotest.fail"output index rebound to another native item"
let omitted_terminal_phase ()=let state,acc=start()in let original=item ~phase:(`String"commentary")["checking"]in done_item state acc 0 original;terminal state acc[item["checking"]];Alcotest.(check bool)"known item phase survives a later omitted field"true(equal_items(replay acc)[original])
let malformed_terminal_calls ()=
 let fields=["type",`String"function_call";"call_id",`String"call";"name",`String"test";"arguments",`String"{}"]in
 let malformed=[`Assoc(List.remove_assoc "call_id" fields);`Assoc(List.remove_assoc "name" fields)]in
 List.iter(fun call->let state,acc=start()in terminal state acc[call];match Acc.finalize_stream_acc acc with
 | Error error->Alcotest.(check bool)"shared strict function-call refusal is public-safe"true(error=Stream_parse_failed{raw="";reason="responses_replay:malformed_function_call"})
 | Ok _->Alcotest.fail"malformed terminal function became executable")malformed;
 (* Identity intact, argument text not one object: the call the model made is
    kept unreadable instead of failing the stream, and it never runs. *)
 let state,acc=start()in
 terminal state acc[`Assoc(("arguments",`String"private-provider-fragment")::List.remove_assoc "arguments" fields)];
 match Acc.finalize_stream_acc acc with
 | Error _->Alcotest.fail"an unreadable terminal call failed the stream"
 | Ok response->
   Alcotest.(check bool)"unreadable terminal call is not executable"false(List.exists(function ToolUse _->true| Llm_provider.Types.Text _| Llm_provider.Types.Thinking _| Llm_provider.Types.ReasoningDetails _| Llm_provider.Types.RedactedThinking _| Llm_provider.Types.ToolReference _ | Llm_provider.Types.ToolResult _| Llm_provider.Types.Image _| Llm_provider.Types.Document _| Llm_provider.Types.Audio _->false)response.content);
   Alcotest.(check (list string))"kept as unreadable"["call"](List.map(fun(c:Llm_provider.Types.unreadable_tool_use)->c.tool_use_id)response.unreadable_tool_uses)
let unsupported_custom ()=
 let state,acc=start()in terminal state acc[`Assoc["type",`String"custom_tool_call";"call_id",`String"custom";"name",`String"test";"input",`String"plain input"]];
 match Acc.finalize_stream_acc acc with Error _->()|Ok response->Alcotest.(check bool)"unsupported custom terminal is never promoted"false(List.exists(function ToolUse _->true| Llm_provider.Types.Text _| Llm_provider.Types.Thinking _| Llm_provider.Types.ReasoningDetails _| Llm_provider.Types.RedactedThinking _| Llm_provider.Types.ToolReference _ | Llm_provider.Types.ToolResult _| Llm_provider.Types.Image _| Llm_provider.Types.Document _| Llm_provider.Types.Audio _->false)response.content)
let incomplete_malformed_tool ()=
 let state,acc=start()in let message=item ~phase:(`String"commentary")["checking"]in
 let partial=`Assoc["type",`String"function_call";"name",`String"test";"arguments",`String"{"]in
 terminal ~status:"incomplete" ~reason:"max_output_tokens" state acc[message;partial];
 Alcotest.(check bool)"cut-off tool is dropped under existing incomplete policy"true(equal_items(replay acc)[message])

let encrypted_reasoning_fields =
  [ "type", `String "reasoning"
  ; "id", `String "reasoning-item"
  ; "encrypted_content", `String "unchanged-opaque-ciphertext"
  ; "summary", `List []
  ]

let sparse_done_groups () =
  let message = named "msg" (item ~phase:(`String "commentary") [ "checking" ]) in
  let reasoning = `Assoc encrypted_reasoning_fields in
  let check echo =
    let state, acc = start () in
    done_item state acc 0 message;
    let cut = unfinished_call state acc [ "{}" ] in
    done_item state acc 1 cut;
    done_item state acc 2 reasoning;
    done_item state acc 3 call;
    terminal state acc echo;
    let answer = result acc in
    Alcotest.(check bool) "a sparse echo retains all finished items in their original order" true
      (answer.content =
         [ Text "checking"
         ; RedactedThinking (Yojson.Safe.to_string reasoning)
         ; ToolUse { id = "call"; name = "test"; input = `Assoc [] }
         ]);
    Alcotest.(check bool) "saved groups keep the native message phase and reasoning" true
      (Option.bind answer.telemetry (fun t -> t.response_replay)
       = Some
           [ { Response_replay.kind = Response_replay.Message Response_replay.Commentary
             ; content_count = 1 }
           ; { Response_replay.kind = Response_replay.Reasoning; content_count = 1 }
           ; { Response_replay.kind = Response_replay.Function_call; content_count = 1 }
           ])
  in
  List.iter check [ []; [ message ]; [ reasoning ]; [ call; message ] ]
;;

let withdrawal_without_a_start () =
  let fields =
    [ "type", `String "function_call"
    ; "call_id", `String "cut"
    ; "name", `String "test"
    ; "arguments", `String "{}"
    ]
  in
  let echo = `Assoc fields in
  let check status =
    let withdrawn = `Assoc (("status", status) :: fields) in
    let state, acc = start () in
    done_item state acc 1 (named "fc_cut" withdrawn);
    terminal state acc [ echo ];
    let response = result acc in
    Alcotest.(check bool) "a sparse echo without the item id cannot revive a call" true
      (response.stop_reason = EndTurn && response.content = []
       && response.unreadable_tool_uses = []);
    let state, acc = start () in
    done_item state acc 0 withdrawn;
    terminal state acc [ call; echo ];
    let response = result acc in
    Alcotest.(check bool) "only the new sibling runs when the terminal order changes" true
      (response.stop_reason = StopToolUse && response.unreadable_tool_uses = []
       && response.content = [ ToolUse { id = "call"; name = "test"; input = `Assoc [] } ]
       && equal_items (replay acc) [ call ])
  in
  List.iter check [ `String "incomplete"; `Null ]
;;

let repeated_terminal_identity () =
  let cut =
    `Assoc
      [ "type", `String "function_call"
      ; "call_id", `String "call"
      ; "status", `String "incomplete"
      ]
  in
  let other =
    `Assoc
      [ "type", `String "function_call"
      ; "call_id", `String "other"
      ; "name", `String "test"
      ; "arguments", `String "{}"
      ]
  in
  let reject output =
    let expected = "responses_replay:invalid_block_identity" in
    (match Codec.parse_response_result (Sync.response output) with
     | Error { detail; _ } -> Alcotest.(check string) "whole response" expected detail
     | Ok _ -> Alcotest.fail "a repeated identity became executable");
    let state, acc = start () in
    terminal state acc output;
    match Acc.finalize_stream_acc acc with
    | Error (Stream_parse_failed { reason; _ }) ->
      Alcotest.(check string) "streamed response" expected reason
    | Error _ | Ok _ -> Alcotest.fail "a repeated identity survived the terminal event"
  in
  List.iter reject [ [ cut; call ]; [ call; cut ]; [ named "fc" cut; named "fc" other ] ];
  let distinct = [ named "other" cut; named "call" other ] in
  let state, acc = start () in
  terminal state acc distinct;
  List.iter
    (fun (response : api_response) ->
       Alcotest.(check bool) "item ids and call ids have separate namespaces" true
         (response.content = [ ToolUse { id = "other"; name = "test"; input = `Assoc [] } ]))
    [ result acc; Sync.parse (Sync.response distinct) ]
;;

let terminal_call_correction () =
  let first status =
    `Assoc
      [ "type", `String "function_call"
      ; "call_id", `String "withdrawn"
      ; "status", `String status
      ; "name", `String "test"
      ; "arguments", `String "{}"
      ]
  in
  let check correction =
    let state, acc = start () in
    done_item state acc 0 call;
    done_item state acc 1 (named "fc" (first "completed"));
    terminal state acc [ correction ];
    let answer = result acc in
    Alcotest.(check bool) "a correction withdraws only the identified call" true
      (answer.stop_reason = StopToolUse && answer.unreadable_tool_uses = []
       && equal_items (replay acc) [ call ])
  in
  let correction = first "incomplete" in
  check correction;
  check (named "fc" correction);
  let state, acc = start () in
  done_item state acc 0 (first "completed");
  terminal state acc [ correction ];
  let answer = result acc in
  Alcotest.(check bool) "withdrawing the last completed call ends the turn" true
    (answer.stop_reason = EndTurn && answer.content = [] && answer.unreadable_tool_uses = [])
;;

let rejected_terminal_echo () =
  let check (expected, output) =
    let state, acc = start () in
    done_item state acc 1 (named "fc" call);
    terminal state acc output;
    match Acc.finalize_stream_acc acc with
    | Error (Stream_parse_failed { reason; _ }) ->
      Alcotest.(check string) "invalid echo is still rejected" expected reason
    | Error _ | Ok _ -> Alcotest.fail "an invalid echo reused the previous call"
  in
  List.iter check
    [ "responses_replay:conflicting_output_item_identity", [ named "other" call ]
    ; "responses_replay:conflicting_item_kind_or_phase", [ named "fc" (item [ "other" ]) ]
    ; "responses_replay:malformed_function_call",
      [ named "fc" (`Assoc [ "type", `String "function_call"; "call_id", `String "call" ]) ]
    ; "responses_replay:invalid_block_identity", [ call; call ]
    ; "responses_replay:invalid_block_identity",
      [ named "fc"
          (`Assoc
             [ "type", `String "function_call"
             ; "status", `String "incomplete"
             ; "call_id", `String "different"
             ])
      ]
    ]
;;

let empty_output_rules () =
  let state, acc = start () in
  terminal state acc [];
  let empty = result acc in
  Alcotest.(check bool) "no output leaves no replay" true
    (empty.content = [] && empty.stop_reason = EndTurn
     && Option.bind empty.telemetry (fun t -> t.response_replay) = None);
  let state, acc = start () in
  delta state acc 0 0 "visible";
  terminal state acc [];
  Alcotest.(check bool) "plain text survives without native item metadata" true
    ((result acc).content = [ Text "visible" ]);
  let fragment () =
    let state, acc = start () in
    feed state acc "response.reasoning_text.delta"
      (`Assoc [ "output_index", `Int 0; "content_index", `Int 0; "delta", `String "fragment" ]);
    state, acc
  in
  let state, acc = fragment () in
  feed state acc "response.completed" (response_event [ "status", `String "completed" ]);
  (match (result acc).content with
   | [ Thinking { content = "fragment"; _ } ] -> ()
   | _ -> Alcotest.fail "omitting output lost the streamed reasoning");
  let state, acc = fragment () in
  terminal state acc [];
  match Acc.finalize_stream_acc acc with
  | Error (Stream_parse_failed { reason = "responses_replay:uncovered_content"; _ }) -> ()
  | Error _ | Ok _ -> Alcotest.fail "a reasoning fragment cannot stand in for a finished item"
;;

let encrypted_reasoning_reordered () =
  let state, acc = start () in
  let original = `Assoc encrypted_reasoning_fields in
  done_item state acc 0 original;
  terminal state acc [`Assoc (List.rev encrypted_reasoning_fields)];
  match Acc.finalize_stream_acc acc with
  | Ok response ->
    Alcotest.(check bool) "first opaque replay artifact stays exact" true
      (response.content = [RedactedThinking (Yojson.Safe.to_string original)])
  | Error _ -> Alcotest.fail "identical reasoning object was refused after key reordering"

let encrypted_reasoning_changed () =
  let state, acc = start () in
  done_item state acc 0 (`Assoc encrypted_reasoning_fields);
  let changed =
    ("encrypted_content", `String "changed-ciphertext")
    :: List.remove_assoc "encrypted_content" encrypted_reasoning_fields
  in
  terminal state acc [`Assoc changed];
  match Acc.finalize_stream_acc acc with
  | Error (Stream_parse_failed { reason; raw }) ->
    Alcotest.(check string) "changed opaque ciphertext is still refused"
      "responses_replay:conflicting_reasoning_item" reason;
    Alcotest.(check bool) "the record names both deliveries" true
      (let contains needle = match
         let rec search i =
           if i + String.length needle > String.length raw then false
           else if String.sub raw i (String.length needle) = needle then true
           else search (i + 1)
         in search 0
       with found -> found in
       contains "stored{opaque id=" && contains "incoming{opaque id="
       && contains "enc=");
    Alcotest.(check bool) "the record never carries the ciphertext" true
      (not (let contains needle = match
         let rec search i =
           if i + String.length needle > String.length raw then false
           else if String.sub raw i (String.length needle) = needle then true
           else search (i + 1)
         in search 0
       with found -> found in
       contains "changed-ciphertext" || contains "unchanged-opaque-ciphertext"))
  | Error _ -> Alcotest.fail "conflict refused with an untyped failure"
  | Ok _ -> Alcotest.fail "changed opaque ciphertext was accepted"

(* An echo without an id cannot be identified as the stored item. The done item
   is the one OpenAI names as authoritative, so the echo keeps it instead of
   failing the turn: a positional match across the two capture paths is not
   evidence that the two deliveries are one item. *)
let encrypted_reasoning_blank_echo_id () =
  let state, acc = start () in
  let original = `Assoc encrypted_reasoning_fields in
  done_item state acc 0 original;
  let blank_id =
    ("encrypted_content", `String "drifted-ciphertext")
    :: List.remove_assoc "id"
         (List.remove_assoc "encrypted_content" encrypted_reasoning_fields)
  in
  terminal state acc [`Assoc blank_id];
  match Acc.finalize_stream_acc acc with
  | Ok response ->
    Alcotest.(check bool) "an id-less echo keeps the stored done item" true
      (response.content = [RedactedThinking (Yojson.Safe.to_string original)])
  | Error _ -> Alcotest.fail "an id-less echo killed the turn"

(* The terminal array only orders items. When an item is missing from the array
   or the echo reorders it, the array position no longer matches the done
   frame's output_index; the non-blank id both paths carry is the identity to
   compare on. *)
let encrypted_reasoning_terminal_index_shift () =
  let state, acc = start () in
  let reasoning = `Assoc encrypted_reasoning_fields in
  let message = named "msg_0" (item ~phase:(`String "commentary") ["checking"]) in
  done_item state acc 0 reasoning;
  done_item state acc 1 message;
  terminal state acc [message; reasoning];
  match Acc.finalize_stream_acc acc with
  | Ok response ->
    Alcotest.(check bool) "a shifted terminal position reuses the id's own index" true
      (response.content
       = [ RedactedThinking (Yojson.Safe.to_string reasoning); Text "checking" ])
  | Error _ -> Alcotest.fail "a reordered echo failed a response it only re-ordered"

(* Two different non-blank ids are two different items, not one item delivered
   twice. That stays a refusal, and it keeps its own reason so the record never
   reports a ciphertext conflict that did not happen. *)
let encrypted_reasoning_distinct_identities () =
  let state, acc = start () in
  done_item state acc 0 (`Assoc encrypted_reasoning_fields);
  let other =
    ("id", `String "other-reasoning-item")
    :: ("encrypted_content", `String "other-ciphertext")
    :: List.remove_assoc "id"
         (List.remove_assoc "encrypted_content" encrypted_reasoning_fields)
  in
  terminal state acc [`Assoc other];
  match Acc.finalize_stream_acc acc with
  | Error (Stream_parse_failed { reason; _ }) ->
    Alcotest.(check string) "another item's id never reads as a ciphertext conflict"
      "responses_replay:conflicting_output_item_identity" reason
  | Error _ -> Alcotest.fail "the identity conflict lost its reason"
  | Ok _ -> Alcotest.fail "an output index rebound to another identified item"

(* A text item that only ever arrived as deltas has no recorded id, so it falls
   back to an index. It must take a free one, never the index an identified
   reasoning item already owns. *)
let encrypted_reasoning_idless_terminal_neighbour () =
  let state, acc = start () in
  delta state acc 0 0 "checking";
  let reasoning =
    named "rs_1" (`Assoc (List.remove_assoc "id" encrypted_reasoning_fields))
  in
  done_item state acc 1 reasoning;
  let message = named "msg_0" (item ~phase:(`String "commentary") ["checking"]) in
  terminal state acc [reasoning; message];
  match Acc.finalize_stream_acc acc with
  | Ok response ->
    Alcotest.(check bool) "an id-less neighbour takes the free index" true
      (response.content
       = [ Text "checking"; RedactedThinking (Yojson.Safe.to_string reasoning) ])
  | Error _ -> Alcotest.fail "an id-less terminal neighbour collided with the reasoning index"

(* The operator-facing error string is clipped to 256 bytes downstream, so a
   real [rs_...] id must not push the second digest out of it. *)
let encrypted_reasoning_long_id_stays_within_the_error_budget () =
  let state, acc = start () in
  let long_id = "rs_" ^ String.make 64 'a' in
  let fields = List.remove_assoc "id" encrypted_reasoning_fields in
  let original = named long_id (`Assoc fields) in
  done_item state acc 0 original;
  let changed =
    named long_id
      (`Assoc
        (("encrypted_content", `String "changed-ciphertext")
         :: List.remove_assoc "encrypted_content" fields))
  in
  terminal state acc [changed];
  match Acc.finalize_stream_acc acc with
  | Error (Stream_parse_failed { reason; raw }) ->
    Alcotest.(check string) "a long id still names the conflict"
      "responses_replay:conflicting_reasoning_item" reason;
    Alcotest.(check bool) "the record fits the redacted excerpt budget" true
      (String.length raw <= 240);
    let needle = "enc=" in
    let count text =
      let occurrences = ref 0 in
      for index = 0 to String.length text - String.length needle do
        if String.sub text index (String.length needle) = needle then incr occurrences
      done;
      !occurrences
    in
    Alcotest.(check int) "both deliveries keep their digest" 2 (count raw);
    (* The operator-facing string is built downstream and clipped there, so the
       record must survive that pass with both digests intact. *)
    (match
       (Complete_stream_error.project_stream_error
          (Stream_parse_failed { reason; raw })).error
     with
     | Llm_provider.Http_error.ProviderFailure { message; _ } ->
       Alcotest.(check int) "the projected message keeps both digests" 2 (count message);
       Alcotest.(check bool) "the projected message is not truncated" true
         (not
            (let marker = "truncated" in
             let found = ref false in
             for index = 0 to String.length message - String.length marker do
               if String.sub message index (String.length marker) = marker then found := true
             done;
             !found))
     | Llm_provider.Http_error.HttpError _
     | Llm_provider.Http_error.NetworkError _
     | Llm_provider.Http_error.Connect_failed _
     | Llm_provider.Http_error.TimeoutError _
     | Llm_provider.Http_error.AcceptRejected _
     | Llm_provider.Http_error.ProviderTerminal _ ->
       Alcotest.fail "a parse failure is no longer a provider failure")
  | Error _ -> Alcotest.fail "a long id changed the failure reason"
  | Ok _ -> Alcotest.fail "changed ciphertext under a long id was accepted"
end

let chat_control () =
  let wire={|{"id":"chat","model":"gpt-5.5","choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"answer"}}]}|} in
  let response=match Backend_openai_parse.parse_openai_response_result wire with
    | Ok response->response
    | Error error->Alcotest.fail(Backend_openai_parse.parse_error_to_string error) in
  let message=match assistant_message_of_response response with Ok message->message
    | Error error->Alcotest.fail(show_assistant_message_error error) in
  Alcotest.(check bool) "Chat does not invent Responses output boundaries" true
    (Response_replay.of_metadata ~content:message.content message.metadata=Ok None);
  let body=Backend_openai_request.build_request
    ~config:(config "/v1/chat/completions") ~messages:[message] ()
    |> Yojson.Safe.from_string in
  let messages=Yojson.Safe.Util.(body |> member "messages" |> to_list) in
  Alcotest.(check int) "one Chat assistant message" 1 (List.length messages);
  Alcotest.(check bool) "Chat has no phase field" true
    (List.for_all (function `Assoc fields->not(List.mem_assoc "phase" fields)
      | `Null|`Bool _|`Int _|`Intlit _|`Float _|`String _|`List _->false) messages)

(* The API takes a reasoning item back only together with the item that
   followed it, and refuses one with nothing after it. Admission leaves it
   alone two ways: a call whose arguments were not one JSON object, and a call
   it refused by name. *)
let reasoning_without_its_following_item () =
  let reasoning=`Assoc Streams.encrypted_reasoning_fields in
  let call arguments=`Assoc["type",`String"function_call";"call_id",`String"call";"name",`String"test";"arguments",`String arguments] in
  let item_types response =
    (* A real completion binds its provider identity after parsing. The raw
       codec alone cannot know which endpoint produced these reasoning bytes. *)
    let response = Complete_common.patch_telemetry response ~config:(config "/v1/responses") None in
    match assistant_message_of_response response with
    | Ok message->List.map(fun item->Yojson.Safe.Util.(item|>member "type"|>to_string))(replay_input_items message)
    | Error error->Alcotest.fail(show_assistant_message_error error) in
  let unreadable=Sync.parse(Sync.response[reasoning;call "[]"]) in
  Alcotest.(check int) "the call is kept unreadable" 1 (List.length unreadable.unreadable_tool_uses);
  Alcotest.(check (list string)) "no reasoning item goes back without its call" []
    (item_types {unreadable with unreadable_tool_uses=[]});
  let readable=Sync.parse(Sync.response[reasoning;call "{}"]) in
  Alcotest.(check (list string)) "an admitted call keeps its reasoning" ["reasoning";"function_call"]
    (item_types readable);
  let refused=match retain_response_content ~retained_indices:[0]
      ~content:(List.filteri(fun index _->index=0)readable.content) readable with
    | Ok response->response
    | Error detail->Alcotest.fail detail in
  Alcotest.(check (list string)) "a refused call takes its reasoning out of the request" []
    (item_types refused)

let () = Alcotest.run "provider replay conformance" [
 "sync",[
  Alcotest.test_case "native groups" `Quick Sync.parts;
  Alcotest.test_case "absent and null" `Quick Sync.nullable;
  Alcotest.test_case "unknown phase refusal" `Quick Sync.bad_phase;
  Alcotest.test_case "tool ordering" `Quick Sync.tool_order;
  Alcotest.test_case "telemetry roundtrip" `Quick Sync.telemetry_roundtrip;
  Alcotest.test_case "Chat control" `Quick chat_control;
  Alcotest.test_case "reasoning without its following item" `Quick reasoning_without_its_following_item];
 "stream",[
  Alcotest.test_case "native multipart and order" `Quick Streams.native_order;
  Alcotest.test_case "nullable phases" `Quick Streams.nullable;
  Alcotest.test_case "done item authority" `Quick Streams.item_done_without_terminal_output;
  Alcotest.test_case "unknown phase refusal" `Quick Streams.invalid_phase;
  Alcotest.test_case "missing terminal" `Quick Streams.unterminated;
  Alcotest.test_case "partial tool truncation" `Quick Streams.partial_tool;
  Alcotest.test_case "conflicting snapshot" `Quick Streams.snapshot_conflict;
  Alcotest.test_case "duplicate identity" `Quick Streams.no_duplicate_block;
  Alcotest.test_case "conflicting item phase" `Quick Streams.conflicting_phase;
  Alcotest.test_case "conflicting native identity" `Quick Streams.conflicting_identity;
  Alcotest.test_case "omitted terminal phase" `Quick Streams.omitted_terminal_phase;
  Alcotest.test_case "malformed completed calls" `Quick Streams.malformed_terminal_calls;
  Alcotest.test_case "unsupported custom terminal" `Quick Streams.unsupported_custom;
  Alcotest.test_case "incomplete malformed call" `Quick Streams.incomplete_malformed_tool;
  Alcotest.test_case "unfinished sibling at every argument boundary" `Quick Streams.unfinished_sibling;
  Alcotest.test_case "unfinished item survives a partial terminal echo" `Quick Streams.unfinished_item_done_survives_echo;
  Alcotest.test_case "completed sibling across sparse output" `Quick Streams.sibling_output;
  Alcotest.test_case "sparse echoes retain done groups" `Quick Streams.sparse_done_groups;
  Alcotest.test_case "withdrawn before any block opens" `Quick Streams.withdrawal_without_a_start;
  Alcotest.test_case "first delivery has duplicate ids" `Quick Streams.repeated_terminal_identity;
  Alcotest.test_case "terminal call correction" `Quick Streams.terminal_call_correction;
  Alcotest.test_case "invalid terminal echo" `Quick Streams.rejected_terminal_echo;
  Alcotest.test_case "empty output boundaries" `Quick Streams.empty_output_rules;
  Alcotest.test_case "encrypted reasoning key order" `Quick Streams.encrypted_reasoning_reordered;
  Alcotest.test_case "changed encrypted reasoning" `Quick Streams.encrypted_reasoning_changed;
  Alcotest.test_case "id-less encrypted reasoning echo" `Quick Streams.encrypted_reasoning_blank_echo_id;
  Alcotest.test_case "shifted terminal encrypted reasoning" `Quick Streams.encrypted_reasoning_terminal_index_shift;
  Alcotest.test_case "distinct encrypted reasoning identities" `Quick Streams.encrypted_reasoning_distinct_identities;
  Alcotest.test_case "id-less terminal neighbour" `Quick Streams.encrypted_reasoning_idless_terminal_neighbour;
  Alcotest.test_case "long id stays inside the error budget"
    `Quick Streams.encrypted_reasoning_long_id_stays_within_the_error_budget]]
