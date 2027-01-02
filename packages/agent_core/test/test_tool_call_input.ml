open Agent_core_test_deps
open Llm_provider
open Tool_call_input

(* One response body that calls [broken] and then [fine], as each provider that
   sends arguments as a JSON value writes it. *)
let two_calls ~cut =
  let anthropic =
    Printf.sprintf
      {|{"id":"m","model":"mock","content":[{"type":"tool_use","id":"a","name":"broken","input":{"n":NaN}},{"type":"tool_use","id":"b","name":"fine","input":{"n":1}}],"stop_reason":"%s"}|}
      (if cut then "max_tokens" else "tool_use")
  in
  let gemini =
    Printf.sprintf
      {|{"candidates":[{"content":{"parts":[{"functionCall":{"id":"a","name":"broken","args":{"n":NaN}},"thoughtSignature":"s"},{"functionCall":{"id":"b","name":"fine","args":{"n":1}}}]},"finishReason":"%s"}]}|}
      (if cut then "MAX_TOKENS" else "STOP")
  in
  let ollama =
    Printf.sprintf
      {|{"model":"mock","done":true,"done_reason":"%s","message":{"role":"assistant","content":"","tool_calls":[{"id":"a","function":{"name":"broken","arguments":{"n":NaN}}},{"id":"b","function":{"name":"fine","arguments":{"n":1}}}]}}|}
      (if cut then "length" else "stop")
  in
  [ Backend_anthropic.parse_response (Yojson.Safe.from_string anthropic)
  ; Backend_gemini.parse_response (Yojson.Safe.from_string gemini)
  ; (match Backend_ollama.parse_ollama_response_with_json ollama with
     | Ok (_, response) -> response
     | Error _ -> failwith "the Ollama body was not read")
  ]
;;

let rules =
  [ holds "a refused call leaves the response's other call and keeps its own place" (fun () ->
      List.for_all
        (fun (response : Types.api_response) ->
           let calls =
             List.filter (function Types.ToolUse _ -> true | _ -> false) response.content
           in
           match calls, response.unreadable_tool_uses with
           | ( [ Types.ToolUse { name = "fine"; _ } ]
             , [ { tool_name = "broken"; tool_use_ordinal = 0; arguments = {|{"n":NaN}|}; _ } ] ) ->
             response.stop_reason = Types.StopToolUse
           | _ -> false)
        (two_calls ~cut:false))
  ; holds "a response cut at the length limit reports no refused call" (fun () ->
      List.for_all
        (fun (response : Types.api_response) ->
           response.stop_reason = Types.MaxTokens && response.unreadable_tool_uses = [])
        (two_calls ~cut:true))
  ; holds "an Anthropic call without an input has an empty one, as in a stream" (fun () ->
      List.for_all
        (fun input ->
           let body =
             Printf.sprintf
               {|{"id":"m","model":"mock","content":[{"type":"tool_use","id":"a","name":"fine"%s}],"stop_reason":"tool_use"}|}
               input
           in
           let response = Backend_anthropic.parse_response (Yojson.Safe.from_string body) in
           match response.content, response.unreadable_tool_uses with
           | [ Types.ToolUse { name = "fine"; input = `Assoc []; _ } ], [] -> true
           | _ -> false)
        [ ""; {|,"input":null|}; {|,"input":{}|} ])
  ; holds "a repeated key keeps its first binding and is reported" (fun () ->
      match parse_object {|{"owner":"first","owner":"second"}|} with
      | Ok (`Assoc [ ("owner", `String "first") ], [ "owner" ]) -> true
      | Ok _ | Error _ -> false)
  ; holds "the kept binding is the one Yojson member already reads" (fun () ->
      (* The execution result must not move: the tool ran on [member]'s answer
         before this boundary resolved anything. *)
      let raw = {|{"limit":10,"limit":99}|} in
      let read_by_member =
        Yojson.Safe.Util.member "limit" (Yojson.Safe.from_string raw)
      in
      match parse_object raw with
      | Ok (`Assoc [ ("limit", kept) ], [ "limit" ]) -> kept = read_by_member
      | Ok _ | Error _ -> false)
  ; holds "a repeat nested under a kept key is resolved too" (fun () ->
      match parse_object {|{"a":{"b":1,"b":2}}|} with
      | Ok (`Assoc [ ("a", `Assoc [ ("b", `Int 1) ]) ], [ "b" ]) -> true
      | Ok _ | Error _ -> false)
  ; holds "a repeat inside a list element is resolved too" (fun () ->
      match parse_object {|{"xs":[{"k":1,"k":2}]}|} with
      | Ok (`Assoc [ ("xs", `List [ `Assoc [ ("k", `Int 1) ] ]) ], [ "k" ]) -> true
      | Ok _ | Error _ -> false)
  ; holds "an object that binds every key once is returned unchanged" (fun () ->
      match parse_object {|{"a":1,"b":2}|} with
      | Ok (`Assoc [ ("a", `Int 1); ("b", `Int 2) ], []) -> true
      | Ok _ | Error _ -> false)
  ; holds "a non-object payload is still refused" (fun () ->
      match parse_object {|[1,2]|} with
      | Error Not_object -> true
      | Ok _ | Error (Invalid_json _) -> false)
  ; holds "a number JSON cannot write is refused, wherever it sits" (fun () ->
      List.for_all
        (fun (raw, problem) -> parse_object raw = Error (Invalid_json problem))
        [ {|{"a":NaN}|}, {|NaN is not a finite JSON number at $.a|}
        ; {|{"a":{"b":[1,-Infinity]}}|}, {|-Infinity is not a finite JSON number at $.a.b[1]|}
        ; {|{"a":1e999}|}, {|Infinity is not a finite JSON number at $.a|}
        ])
  ; holds "the word inside a string, or under a dropped repeat, is not such a number" (fun () ->
      parse_object {|{"a":"NaN","a":NaN}|} = Ok (`Assoc [ "a", `String "NaN" ], [ "a" ]))
  ; holds "arguments that came as a value are refused for the same reason as their text" (fun () ->
      List.for_all
        (fun raw ->
           let value = Yojson.Safe.from_string raw in
           validate_object value = parse_object raw
           && parse_object (to_text value) = parse_object raw)
        [ {|{"a":NaN}|}; {|{"a":{"b":[1,-Infinity]}}|}; {|{"a":1,"a":2}|}; "NaN"; "[1,2]" ])
  ; holds "the text of finite arguments is the text Yojson writes" (fun () ->
      let value =
        Yojson.Safe.from_string
          {|{"한글 \"키\"":"줄\n\u0001","f":[0.1,1.0,1e300,-0.0],"i":[7,123456789012345678901234567890],"b":[true,null,{}]}|}
      in
      String.equal (to_text value) (Yojson.Safe.to_string value))
  ]
;;

let suites = [ "tool_call_input", rules ]
