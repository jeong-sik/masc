let append_entry ~keeper_name ~failure_label (acc : Trajectory.accumulator) entry =
  try
    Trajectory.append_withheld_thinking
      ~masc_root:acc.Trajectory.masc_root
      ~keeper_name:acc.Trajectory.keeper_name
      ~trace_id:acc.Trajectory.trace_id
      entry
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    Log.Keeper.error ~keeper_name:keeper_name
      "%s persist failed: %s"
      failure_label
      (Printexc.to_string exn);
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string ThinkingPersistFailures)
      ~labels:[ "keeper", keeper_name ]
      ()
;;

(* [turn] is the per-turn index from the AGENT_CORE [after_turn] hook
   ([Hooks.AfterTurn { turn; _ }]), NOT [acc.turn]: this is invoked once per
   turn so every turn's reasoning is stamped with its own turn number. *)
let persist_response_content ~keeper_name ~trajectory_acc ~turn content =
  match trajectory_acc with
  | None -> ()
  | Some acc ->
    let now = Time_compat.now () in
    let now_iso = Masc_domain.now_iso () in
    let persist block_index reasoning_kind failure_label text =
      let entry : Trajectory.withheld_thinking_entry =
        { ts = now
        ; ts_iso = now_iso
        ; turn
        ; block_index
        ; reasoning_kind
        ; byte_count = Option.fold ~none:0 ~some:String.length text
        ; codepoint_count = Option.bind text Llm_provider.Utf8_sanitize.codepoint_count
        }
      in
      append_entry ~keeper_name ~failure_label acc entry
    in
    List.iteri
      (fun block_index -> function
        | Llm_provider.Types.Thinking { content; _ } ->
          persist block_index Thinking_block "thinking" (Some content)
        | Llm_provider.Types.ReasoningDetails { reasoning_content; details } ->
          let content =
            Agent_core.Types.reasoning_details_text ~reasoning_content ~details
          in
          if not (String.equal (String.trim content) "") then
            persist block_index Reasoning_details "reasoning details" (Some content)
        | Llm_provider.Types.RedactedThinking _ ->
          persist block_index Redacted_thinking "redacted thinking" None
        | Llm_provider.Types.Text _
        | Llm_provider.Types.ToolUse _
        | Llm_provider.Types.ToolReference _
        | Llm_provider.Types.ToolResult _
        | Llm_provider.Types.Image _
        | Llm_provider.Types.Document _
        | Llm_provider.Types.Audio _ -> ())
      content
;;
