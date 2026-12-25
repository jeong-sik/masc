open Agent_core_test_deps
open Llm_provider
open Reasoning_dialect

let rules =
  [ holds "reasoning_replay_override Force_preserve_always lifts base no_replay" (fun () ->
      let caps =
        { Capabilities.default_capabilities with
          supports_reasoning = true
        ; thinking_control_format = Capabilities.Reasoning_effort
        ; reasoning_replay_override = Capabilities.Force_preserve_always
        }
      in
      let dialect = of_capabilities caps in
      (* base Reasoning_effort yields No_replay; the override lifts it to All_assistant_messages
         so reasoning is replayed on both plain and tool turns. *)
      dialect.replay_policy = All_assistant_messages)
  ; holds "reasoning_replay_override drop_without_tool replays only on tool turns" (fun () ->
      let caps =
        { Capabilities.default_capabilities with
          supports_reasoning = true
        ; thinking_control_format = Capabilities.Reasoning_effort
        ; reasoning_replay_override = Capabilities.Force_drop_without_tool_preserve_with_tool
        }
      in
      let dialect = of_capabilities caps in
      dialect.replay_policy = Tool_call_assistant_messages_all_history)
  ; holds "reasoning_replay_override latest_user_turn stays structurally distinct" (fun () ->
      let caps =
        { Capabilities.default_capabilities with
          supports_reasoning = true
        ; thinking_control_format = Capabilities.Chat_template_kwargs
        ; reasoning_replay_override = Capabilities.Force_latest_user_turn_tool_calls
        }
      in
      let dialect = of_capabilities caps in
      dialect.replay_policy = Tool_call_assistant_messages_latest_user_turn)
  ; holds "reasoning_replay_override default keeps base policy (Reasoning_effort = no_replay)" (fun () ->
      let caps =
        { Capabilities.default_capabilities with
          supports_reasoning = true
        ; thinking_control_format = Capabilities.Reasoning_effort
        }
      in
      (of_capabilities caps).replay_policy = No_replay)
  ; holds "kimi base profile replays reasoning on every turn" (fun () ->
      (* Catalog rows with base="kimi" (kimi-for-coding) inherit this profile.
         Kimi requires reasoning replay (hard-required on tool turns, recommended
         always). The Kimi base profile carries both Always_preserved_thinking and
         Force_preserve_always so catalog inheritance keeps replay explicit. Revert
         that override and the policy is no longer All_assistant_messages. *)
      (of_capabilities Capabilities.kimi_capabilities).replay_policy = All_assistant_messages)
  ; holds "request_control_fields emits qwen chat_template kwargs" (fun () ->
      let dialect =
        of_capabilities
          { Capabilities.default_capabilities with
            supports_reasoning = true
          ; thinking_control_format = Capabilities.Chat_template_kwargs
          ; preserve_thinking_control_format =
              Capabilities.Chat_template_kwargs_preserve_thinking
          }
      in
      request_control_fields
        Chat_completions
        dialect
        ~enable_thinking:(Some false)
        ~preserve_thinking:(Some true)
        ~reasoning_effort:None
        ()
      = Ok
          { fields =
              [ ( "chat_template_kwargs"
                , `Assoc [ "enable_thinking", `Bool false; "preserve_thinking", `Bool true ] )
              ]
          ; explicit_enable_receipt = Explicit_enable_not_requested
          })
  ; holds "request_control_fields renders an explicit disable as reasoning_effort none" (fun () ->
      let dialect = of_capabilities Capabilities.openai_compat_chat_extended_capabilities in
      request_control_fields
        Chat_completions
        dialect
        ~enable_thinking:(Some false)
        ~preserve_thinking:None
        ~reasoning_effort:(Some Reasoning_effort.High)
        ()
      = Ok
          { fields = [ "reasoning_effort", `String "none" ]
          ; explicit_enable_receipt = Explicit_enable_not_requested
          })
  ; holds "request_control_fields renders an explicit disable on the responses wire" (fun () ->
      let dialect = of_capabilities Capabilities.openai_compat_chat_extended_capabilities in
      request_control_fields
        Responses
        dialect
        ~enable_thinking:(Some false)
        ~preserve_thinking:None
        ~reasoning_effort:(Some Reasoning_effort.Medium)
        ()
      = Ok
          { fields = [ "reasoning", `Assoc [ "effort", `String "none" ] ]
          ; explicit_enable_receipt = Explicit_enable_not_requested
          })
  ; holds "request_control_fields keeps the caller's effort unless the toggle is off" (fun () ->
      let dialect = of_capabilities Capabilities.openai_compat_chat_extended_capabilities in
      let render enable_thinking =
        request_control_fields
          Chat_completions
          dialect
          ~enable_thinking
          ~preserve_thinking:None
          ~reasoning_effort:(Some Reasoning_effort.High)
          ()
      in
      render (Some true)
      = Ok
          { fields = [ "reasoning_effort", `String "high" ]
          ; explicit_enable_receipt = Explicit_enable_encoded Request_control_field
          }
      && render None
         = Ok
             { fields = [ "reasoning_effort", `String "high" ]
             ; explicit_enable_receipt = Explicit_enable_not_requested
             })
  ; holds "request_control_fields emits thinking object with explicitly supported effort" (fun () ->
      let dialect =
        of_capabilities
          { Capabilities.default_capabilities with
            supports_reasoning = true
          ; thinking_control_format = Capabilities.Thinking_object
          }
      in
      request_control_fields
        Chat_completions
        dialect
        ~enable_thinking:(Some true)
        ~preserve_thinking:None
        ~reasoning_effort:(Some Reasoning_effort.High)
        ()
      = Ok
          { fields =
              [ "thinking", `Assoc [ "type", `String "enabled" ]
              ; "reasoning_effort", `String "high"
              ]
          ; explicit_enable_receipt = Explicit_enable_encoded Request_control_field
          })
  ; holds "request_control_fields preserves inherent reasoning without granting a disable" (fun () ->
      request_control_fields
        Chat_completions
        { default with preserve_wire = Thinking_object_clear_thinking }
        ~enable_thinking:(Some true)
        ~preserve_thinking:(Some true)
        ~reasoning_effort:None
        ()
      = Ok
          { fields =
              [ ( "thinking"
                , `Assoc [ "type", `String "enabled"; "clear_thinking", `Bool false ] )
              ]
          ; explicit_enable_receipt = Explicit_enable_not_encoded
          })
  (* The clear-thinking wire sends [clear_thinking] only for a
     declared [preserve_thinking], as its inverse, and still writes an explicit
     enable without one. The receipt claims no encoding, because a row without a
     toggle wire is admitted by [supports_reasoning]. Every other preserve wire
     sends no member. *)
  ; holds "clear-thinking wire sends the member only for a declared preserve_thinking" (fun () ->
      let clear_wire = { default with preserve_wire = Thinking_object_clear_thinking } in
      let control dialect ~enable_thinking ~preserve_thinking =
        request_control_fields
          Chat_completions
          dialect
          ~enable_thinking
          ~preserve_thinking
          ~reasoning_effort:None
          ()
      in
      let fields dialect ~enable_thinking ~preserve_thinking =
        match control dialect ~enable_thinking ~preserve_thinking with
        | Ok artifact -> Some artifact.fields
        | Error _ -> None
      in
      control clear_wire ~enable_thinking:(Some true) ~preserve_thinking:None
      = Ok
          { fields = [ "thinking", `Assoc [ "type", `String "enabled" ] ]
          ; explicit_enable_receipt = Explicit_enable_not_encoded
          }
      && fields clear_wire ~enable_thinking:None ~preserve_thinking:None = Some []
      && fields clear_wire ~enable_thinking:None ~preserve_thinking:(Some true)
         = Some [ "thinking", `Assoc [ "clear_thinking", `Bool false ] ]
      && fields clear_wire ~enable_thinking:(Some true) ~preserve_thinking:(Some false)
         = Some
             [ ( "thinking"
               , `Assoc [ "type", `String "enabled"; "clear_thinking", `Bool true ] )
             ]
      && fields clear_wire ~enable_thinking:(Some false) ~preserve_thinking:(Some true)
         = Some []
      && List.for_all
           (fun preserve_wire ->
              fields
                { default with preserve_wire }
                ~enable_thinking:(Some true)
                ~preserve_thinking:(Some true)
              = Some [])
           [ No_preserve_thinking_control
           ; Chat_template_kwargs_preserve_thinking
           ; Always_preserved_thinking
           ])
  ; holds "explicit enable receipt follows the selected OpenAI request wire" (fun () ->
      let dialect format =
        of_capabilities
          { Capabilities.default_capabilities with
            supports_reasoning = true
          ; thinking_control_format = format
          }
      in
      let request request_wire dialect ?reasoning_effort () =
        request_control_fields
          request_wire
          dialect
          ~enable_thinking:(Some true)
          ~preserve_thinking:None
          ~reasoning_effort
          ()
      in
      let reasoning_effort_dialect = dialect Capabilities.Reasoning_effort in
      let thinking_object_dialect = dialect Capabilities.Thinking_object in
      request Chat_completions reasoning_effort_dialect ()
      = Ok { fields = []; explicit_enable_receipt = Explicit_enable_not_encoded }
      && request
           Responses
           reasoning_effort_dialect
           ~reasoning_effort:Reasoning_effort.Medium
           ()
         = Ok
             { fields = [ "reasoning", `Assoc [ "effort", `String "medium" ] ]
             ; explicit_enable_receipt = Explicit_enable_encoded Request_control_field
             }
      && request
           Responses
           reasoning_effort_dialect
           ~reasoning_effort:Reasoning_effort.None_
           ()
         = Ok
             { fields = [ "reasoning", `Assoc [ "effort", `String "none" ] ]
             ; explicit_enable_receipt = Explicit_enable_not_encoded
             }
      && request Responses thinking_object_dialect ()
         = Ok { fields = []; explicit_enable_receipt = Explicit_enable_not_encoded })
  ; holds "chat-template token receipt names its out-of-band wire encoding" (fun () ->
      let dialect =
        of_capabilities
          { Capabilities.default_capabilities with
            supports_reasoning = true
          ; thinking_control_format = Capabilities.Chat_template_token "<THINK>"
          }
      in
      request_control_fields
        Chat_completions
        dialect
        ~enable_thinking:(Some true)
        ~preserve_thinking:None
        ~reasoning_effort:None
        ()
      = Ok
          { fields = []
          ; explicit_enable_receipt = Explicit_enable_encoded Chat_template_system_token
          })
  ; holds "unrelated output field cannot satisfy explicit enable receipt" (fun () ->
      let dialect =
        of_capabilities
          { Capabilities.default_capabilities with
            supports_reasoning = true
          ; thinking_control_format = Capabilities.Ollama_think
          ; content_inline_reasoning = Capabilities.No_content_inline_reasoning
          ; reasoning_output_format = Capabilities.Split_reasoning_fields
          }
      in
      request_control_fields
        Chat_completions
        dialect
        ~enable_thinking:(Some true)
        ~preserve_thinking:None
        ~reasoning_effort:None
        ()
      = Ok
          { fields = [ "reasoning_split", `Bool true ]
          ; explicit_enable_receipt = Explicit_enable_not_encoded
          })
  ]
;;

let suites = [ "reasoning_dialect", rules ]
