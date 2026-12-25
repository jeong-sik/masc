open Agent_core_test_deps
open Llm_provider
open Yojson.Safe.Util

(* A call and its result carry one id on the wire, whatever the id was. *)

let conversation ~id documents =
  [ Types.make_message ~role:User (Types.Text "read these" :: documents)
  ; Types.make_message
      ~role:Assistant
      [ Types.ToolUse { id; name = "bash"; input = `Assoc [] } ]
  ; Types.tool_result_msg ~tool_use_id:id ~content:"ok" ()
  ]
;;

let documents =
  [ Types.Document { media_type = "application/pdf"; source = Types.File_id "file-1" }
  ; Types.Document
      { media_type = "application/pdf"; source = Types.Url "https://example.test/doc.pdf" }
  ]
;;

let typed kind block = member "type" block = `String kind

let anthropic_blocks messages =
  let config =
    Provider_config.make
      ~kind:Provider_config.Anthropic
      ~model_id:"wire-fixture"
      ~base_url:"https://example.test"
      ~max_tokens:16
      ()
  in
  Backend_anthropic.build_request ~config ~messages ()
  |> Yojson.Safe.from_string
  |> member "messages"
  |> to_list
  |> List.concat_map (fun message ->
    match member "content" message with
    | `List blocks -> blocks
    | `String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ -> [])
;;

let responses_items messages =
  let config =
    Provider_config.make
      ~kind:Provider_config.OpenAI_compat
      ~model_id:"wire-fixture"
      ~base_url:"https://example.test"
      ~request_path:"/v1/responses"
      ~model_capabilities_override:
        { Capabilities.openai_compat_chat_capabilities with
          supports_document_input = true
        ; supports_audio_input = true
        }
      ()
  in
  Backend_openai_responses.build_request ~config ~messages ()
  |> Yojson.Safe.from_string
  |> member "input"
  |> to_list
;;

let rules =
  [ holds "Anthropic: a refused character is mapped the same way on both sides" (fun () ->
      let id = "functions.bash:0" in
      let blocks = anthropic_blocks (conversation ~id documents) in
      let call = List.find (typed "tool_use") blocks in
      let result = List.find (typed "tool_result") blocks in
      let wire_id = Tool_call_id_wire.wire_id_for_anthropic id in
      member "id" call = `String wire_id
      && member "tool_use_id" result = `String wire_id
      && (not (String.equal wire_id id))
      && List.filter (typed "document") blocks
         |> List.map (fun block ->
           let source = member "source" block in
           member "file_id" source, member "url" source)
         = [ `String "file-1", `Null; `Null, `String "https://example.test/doc.pdf" ])
  ; holds "Responses: a long id is shortened the same way on both sides" (fun () ->
      let id = "call_agent_core_0123456789abcdef0123456789abcdef_999_13" in
      let items = responses_items (conversation ~id documents) in
      let call = List.find (typed "function_call") items in
      let output = List.find (typed "function_call_output") items in
      let wire_id = member "call_id" call |> to_string in
      String.length wire_id <= Tool_call_id_wire.openai_max_length
      && member "call_id" output = `String wire_id)
  ; holds "Responses: audio and documents keep where they come from" (fun () ->
      let audio =
        Types.Audio { media_type = "audio/wav"; source = Types.Base64 "YWJj" }
      in
      match
        responses_items [ Types.make_message ~role:User (audio :: documents) ]
        |> List.concat_map (fun item -> member "content" item |> to_list)
      with
      | [ audio; by_id; by_url ] ->
        member "format" (member "input_audio" audio) = `String "wav"
        && member "file_id" by_id = `String "file-1"
        && member "file_url" by_url = `String "https://example.test/doc.pdf"
      | [] | [ _ ] | [ _; _ ] | _ :: _ :: _ :: _ :: _ -> false)
  ]
;;

let suites = [ "ids and sources on the wire", rules ]
