module Skills = Skill_catalog_snapshot

type t =
  { prompt_metrics : Keeper_agent_prompt_metrics.prompt_metrics
  ; decision : Yojson.Safe.t
  }

let digest text = `String (Keeper_context_digest.text text)

let skill_fields skills diagnostics =
  let revision to_string value = `String (to_string value) in
  let diagnostic (diagnostic : Keeper_skill_catalog.projection_diagnostic) =
    `Assoc
      [ "identity", Skills.identity_to_yojson diagnostic.identity
      ; "code", `String (Keeper_skill_catalog.error_code diagnostic.error)
      ]
  in
  [ ( "skill_snapshot_revision"
    , revision Skills.snapshot_revision_to_string (Skills.snapshot_revision skills) )
  ; ( "skill_catalog_revision"
    , revision Skills.catalog_revision_to_string (Skills.catalog_revision skills) )
  ; ( "skill_config_revision"
    , Option.fold ~none:`Null
        ~some:(revision Skills.config_revision_to_string)
        (Skills.config_revision skills) )
  ; "skill_rejection_count", `Int (List.length (Skills.rejections skills))
  ; "skill_projection_diagnostic_count", `Int (List.length diagnostics)
  ; "skill_projection_diagnostics", `List (List.map diagnostic diagnostics)
  ]
;;

let measure
      ~base_system_prompt
      ~(prompt : Keeper_run_prompt.turn_prompt_context)
      ~(input : Keeper_turn_input.t)
      ~context_window
      ~skills
      ~skill_diagnostics
  =
  let { Keeper_run_prompt.turn_system; dynamic_context; temporal_context; _ } = prompt in
  let system_prompt = turn_system.Keeper_turn_system.text in
  let user_message = input.user_message in
  Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
    let history_digest = Keeper_context_digest.message_texts_as_joined input.messages in
    let whole =
      String.concat ""
        [ base_system_prompt; system_prompt; dynamic_context; temporal_context; user_message
        ; history_digest
        ]
    in
    { prompt_metrics =
        Keeper_agent_prompt_metrics.build_prompt_metrics ~system_prompt ~dynamic_context
          ~user_message
    ; decision =
        `Assoc
          ([ "base_system_prompt_digest", digest base_system_prompt
           ; "turn_system_prompt_digest", digest system_prompt
           ; "dynamic_context_digest", digest dynamic_context
           ; "temporal_context_digest", digest temporal_context
           ; ( "dynamic_context_projection_pending"
             , `Bool (Option.is_some prompt.dynamic_context_for_tools) )
           ; ( "history_message_count"
             , `Int
                 (Keeper_turn_history.first_message input.history
                  + List.length input.messages) )
           ; "history_messages_digest", `String history_digest
           ; "context_window", `Int context_window
           ; "context_digest", digest whole
           ]
           @ skill_fields skills skill_diagnostics)
    })
;;
