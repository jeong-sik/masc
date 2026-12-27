open Agent_core_test_deps
open Llm_provider
open Types
open Backend_openai_serialize

let rules =
  [ holds "explicit thinking flag wins the backend default" (fun () ->
      let disabled =
        Provider_config.make
          ~kind:Provider_config.Ollama
          ~model_id:"m"
          ~base_url:"u"
          ~enable_thinking:false
          ()
      in
      let enabled = { disabled with enable_thinking = Some true } in
      (not (thinking_requested ~default:true disabled))
      && thinking_requested ~default:false enabled)
  ; holds "absent thinking flag uses only the caller default" (fun () ->
      let config =
        Provider_config.make ~kind:Provider_config.Ollama ~model_id:"m" ~base_url:"u" ()
      in
      thinking_requested ~default:true config
      && not (thinking_requested ~default:false config))
  ; holds "agent-core boundary: Chat_template_token + enable_thinking injects the token on the \
     OpenAI-compat side" (fun () ->
      let caps =
        { Capabilities.ollama_capabilities with
          thinking_control_format = Capabilities.Chat_template_token "<THINK>"
        }
      in
      let config =
        Provider_config.make
          ~kind:Provider_config.OpenAI_compat
          ~model_id:"m"
          ~base_url:"u"
          ~system_prompt:"Base prompt."
          ~enable_thinking:true
          ~model_capabilities_override:caps
          ()
      in
      match system_prompt_with_thinking_token ~thinking_requested:true ~config ~caps with
      | Some s -> String.starts_with ~prefix:"<THINK>" s
      | None -> false)
  ; holds "agent-core boundary: a non-token model leaves the system prompt byte-identical" (fun () ->
      let config =
        Provider_config.make
          ~kind:Provider_config.OpenAI_compat
          ~model_id:"m"
          ~base_url:"u"
          ~system_prompt:"Base prompt."
          ~enable_thinking:true
          ()
      in
      (* Ollama_think is not a token format, so no injection. *)
      system_prompt_with_thinking_token
        ~thinking_requested:true
        ~config
        ~caps:Capabilities.ollama_capabilities
      = Some "Base prompt.")
  ; holds "agent-core boundary: enable_thinking=false does not inject the token" (fun () ->
      let caps =
        { Capabilities.ollama_capabilities with
          thinking_control_format = Capabilities.Chat_template_token "<THINK>"
        }
      in
      let config =
        Provider_config.make
          ~kind:Provider_config.OpenAI_compat
          ~model_id:"m"
          ~base_url:"u"
          ~system_prompt:"Base prompt."
          ~enable_thinking:false
          ~model_capabilities_override:caps
          ()
      in
      system_prompt_with_thinking_token ~thinking_requested:false ~config ~caps
      = Some "Base prompt.")
  ; holds "agent-core boundary follow-up: OpenAI-compatible default stays provider-local" (fun () ->
      let caps =
        { Capabilities.ollama_capabilities with
          thinking_control_format = Capabilities.Chat_template_token "<THINK>"
        }
      in
      let config =
        Provider_config.make
          ~kind:Provider_config.OpenAI_compat
          ~model_id:"m"
          ~base_url:"u"
          ~system_prompt:"Base prompt."
          ~model_capabilities_override:caps
          ()
      in
      let requested = thinking_requested ~default:false config in
      system_prompt_with_thinking_token ~thinking_requested:requested ~config ~caps
      = Some "Base prompt.")
  ; holds "openai_audio_format_of_media_type normalizes standard audio MIMEs and rejects unknown" (fun () ->
      let cases =
        [ "audio/wav", Ok Audio_wav
        ; "AUDIO/MPEG; charset=utf-8", Ok Audio_mp3
        ; "audio/mp3", Ok Audio_mp3
        ; "audio/ogg; codecs=opus", Ok Audio_ogg
        ; "audio/flac", Ok Audio_flac
        ; "audio/webm", Ok Audio_webm
        ; "audio/invalid", Error "audio/invalid"
        ]
      in
      List.for_all
        (fun (mime, expected) -> openai_audio_format_of_media_type mime = expected)
        cases)
  ; holds "openai_content_parts_of_blocks emits normalized audio format and handles document sources" (fun () ->
      let open Yojson.Safe.Util in
      let parts =
        openai_content_parts_of_blocks
          [ Audio { media_type = "audio/mpeg"; source = Types.Base64 "YWJj" }
          ; Document { media_type = "application/pdf"; source = Types.File_id "file-123" }
          ]
        |> List.map Chat_message.part_to_json
      in
      let url_rejected =
        match
          openai_content_parts_of_blocks
            [ Document { media_type = "application/pdf"; source = Types.Url "https://example.test/doc.pdf" } ]
        with
        | exception Invalid_argument _ -> true
        | _ -> false
      in
      match parts with
      | [ audio_part; doc_part ] ->
        audio_part |> member "input_audio" |> member "format" |> to_string = "mp3"
        && doc_part |> member "file" |> member "file_id" |> to_string = "file-123"
        && url_rejected
      | [] | [ _ ] | _ :: _ :: _ :: _ -> false)
  ; holds "openai_messages_of_message correlates remapped long tool call ids" (fun () ->
      let open Yojson.Safe.Util in
      let long_id = "call_agent_core_0123456789abcdef0123456789abcdef_999_12" in
      let assistant_json =
        openai_messages_of_message
          (Types.make_message ~role:Assistant
             [ Types.ToolUse { id = long_id; name = "bash"; input = `Assoc [] } ])
        |> List.hd
      in
      let tool_json =
        openai_messages_of_message
          (Types.tool_result_msg ~tool_use_id:long_id ~content:"ok" ())
        |> List.hd
      in
      let wire_call_id =
        assistant_json |> member "tool_calls" |> to_list |> List.hd |> member "id" |> to_string
      in
      let wire_result_id = tool_json |> member "tool_call_id" |> to_string in
      String.length wire_call_id <= Tool_call_id_wire.openai_max_length
      && String.equal wire_call_id wire_result_id)
  ]
;;

let suites = [ "backend_openai_serialize", rules ]
