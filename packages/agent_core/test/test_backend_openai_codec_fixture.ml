open Llm_provider
open Types

module Parse = Backend_openai_parse

module Serialize = Backend_openai_serialize

let check_string = Alcotest.(check string)

let check_int = Alcotest.(check int)

let check_bool = Alcotest.(check bool)

let msg role content : message =
  { origin = Llm_provider.Types.Conversation;  role; content; name = None; tool_call_id = None; metadata = [] }
;;

let content_has_reasoning =
  List.exists (function
    | Thinking _ | ReasoningDetails _ | RedactedThinking _ -> true
    | Text _ | ToolUse _ | ToolReference _ | ToolResult _ | Image _ | Document _ | Audio _ -> false)
;;

let reasoning_source_for_dialect dialect =
  let provider_instance =
    Reasoning_source.provider_instance
      ~base_url:"https://codec.test"
      ~request_path:"/v1/chat/completions"
  in
  match
    Reasoning_source.create
      ~provider_kind:Provider_kind.OpenAI_compat
      ~provider_instance
      ~canonical_model_id:"codec-test"
      ~replay_contract:(Reasoning_dialect.replay_contract dialect)
  with
  | Ok source -> source
  | Error detail -> Alcotest.failf "invalid codec-test reasoning source: %s" detail
;;

let replay_capability_for_dialect dialect : Reasoning_dialect.replay_capability =
  { target = reasoning_source_for_dialect dialect
  ; contract = Reasoning_dialect.replay_contract dialect
  ; rotation = Reasoning_dialect.rotation_policy dialect
  }
;;

let stamp_reasoning_history reasoning_source (messages : message list) =
  List.map
    (fun (message : message) ->
       match message.role, content_has_reasoning message.content with
       | Assistant, true ->
         { message with metadata = Reasoning_source.metadata reasoning_source }
       | (System | User | Tool), _ | Assistant, false -> message)
    messages
;;

let dialect_messages_of_history
      ?assistant_tool_content_format
      dialect
      (messages : message list)
  =
  let replay_capability = replay_capability_for_dialect dialect in
  let messages = stamp_reasoning_history replay_capability.target messages in
  match
    Serialize.dialect_messages_of_history
      ?assistant_tool_content_format
      ~replay_capability
      ~stream:false
      dialect
      messages
  with
  | Ok { standing; turn_local } -> List.map Chat_message.to_json (standing @ turn_local)
  | Error error ->
    Alcotest.failf
      "typed reasoning replay projection failed: %s"
      (Reasoning_history_projection.error_to_string error)
;;

let render_single_dialect_message ?assistant_tool_content_format dialect message =
  dialect_messages_of_history ?assistant_tool_content_format dialect [ message ]
;;

let only label = function
  | [ x ] -> x
  | xs ->
    Alcotest.fail (Printf.sprintf "expected one %s item, got %d" label (List.length xs))
;;

let as_list label = function
  | `List xs -> xs
  | json ->
    Alcotest.fail
      (Printf.sprintf "expected %s list, got %s" label (Yojson.Safe.to_string json))
;;

let expect_invalid_arg label f =
  match f () with
  | exception Invalid_argument _ -> ()
  | _ -> Alcotest.fail (label ^ " should fail closed with Invalid_argument")
;;

let member key json = Yojson.Safe.Util.member key json

let to_string json = Yojson.Safe.Util.to_string json

let to_int json = Yojson.Safe.Util.to_int json

let to_list json = Yojson.Safe.Util.to_list json

let require_model_capabilities model_id =
  match Capabilities.for_model_id model_id with
  | Some capabilities -> capabilities
  | None -> Alcotest.failf "missing declared capabilities for %S" model_id
;;

let response_json ?(content = `String "ok") ?(finish_reason = "stop") ?message_fields () =
  let message_fields =
    match message_fields with
    | Some fields -> ("content", content) :: fields
    | None -> [ "content", content ]
  in
  `Assoc
    [ "id", `String "chatcmpl-test"
    ; "model", `String "provider-d-test"
    ; ( "choices"
      , `List
          [ `Assoc
              [ "finish_reason", `String finish_reason; "message", `Assoc message_fields ]
          ] )
    ]
;;

let parse_ok json =
  match Parse.parse_openai_response_result (Yojson.Safe.to_string json) with
  | Ok response -> response
  | Error msg ->
    Alcotest.fail ("unexpected parse error: " ^ Parse.parse_error_to_string msg)
;;
