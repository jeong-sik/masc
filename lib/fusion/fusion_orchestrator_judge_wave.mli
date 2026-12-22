(** Judge wave helpers for {!Fusion_orchestrator}. *)

(** Output-token budget for one first-pass judge: its own [jmax_output_tokens]
    when set, otherwise the preset's [judge_max_output_tokens]. Pure. *)
val first_judge_max_tokens
  :  preset:Fusion_policy.preset
  -> Fusion_policy.judge_spec
  -> int option

(** Whether one first-pass judge gets web tools: the union of the
    request/panel-derived [judge_web_tools] and the judge's own [jweb_tools].
    Pure. *)
val first_judge_web_tools
  :  judge_web_tools:bool
  -> Fusion_policy.judge_spec
  -> bool

(** Response deadline for one first-pass judge: its own [jtimeout_s] when set,
    otherwise the preset's [judge_timeout_s]. Pure. *)
val first_judge_timeout_s
  :  preset:Fusion_policy.preset
  -> Fusion_policy.judge_spec
  -> float option
