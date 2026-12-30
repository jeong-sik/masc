(** Interpret a connected collection with the patch's instructions and
    the schema from {!Panel_judge_parse.output_schema}. The same collection
    supplies both the model input and the permitted source identifiers. *)

val compose_prompt : Panel_collection.t -> string * Panel_attribution.scope
(** Untrusted values are escaped inside the collection frame. *)

(** Resolve the configured model order. Retain usage from failed attempts
    as well as the selected answer, and record the attempted route once.
    HTTP runtimes can be given tools and an output token limit. An official
    client invocation uses the same response contract and reports a trace
    gap for uninstrumented tools. *)
val run
  :  base_dir:string
  -> sw:Eio.Switch.t
  -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> ?max_tokens:int
  -> ?timeout_s:float
  -> judge_system_prompt:string
  -> judge_model:string
  -> input:Panel_collection.t
  -> web_tools:bool
  -> ?tool_trace:
       (Panel_types.tool_trace_actor * (Panel_types.tool_trace -> unit))
  -> ?seat_route:(Panel_types.judge_role * (Panel_types.seat_route -> unit))
  -> unit
  -> ( Panel_attribution.checked * Panel_types.usage
     , Panel_types.judge_failure * Panel_types.usage )
     result

(** [attach_usage parsed usage]는 심판 응답 파싱 결과에 그 호출이 소비한 [usage]를 성공·
    실패 양 분기 모두에 묶는다. 파싱 실패 시 usage를 버리면 실행 합계가 그 비용을
    빠뜨리므로(적대 리뷰 #22087 §1), 이 부착을 단일 지점으로 강제한다. 순수. *)
val attach_usage
  :  ('a, string) result
  -> Panel_types.usage
  -> ( 'a * Panel_types.usage
     , Panel_types.judge_failure * Panel_types.usage )
     result

module For_testing : sig
  val parse_response :
    scope:Panel_attribution.scope ->
    record_invalid:(Agent_core.Error.t -> string) ->
    string -> Panel_types.usage ->
    ( Panel_attribution.checked * Panel_types.usage
    , Panel_types.judge_failure * Panel_types.usage ) result

  val apply_output_contract
    :  Llm_provider.Provider_config.t
    -> (Llm_provider.Provider_config.t, string) result

  val failure_of_core_error
    :  runtime_id:string
    -> prefix:string
    -> Agent_core.Error.t
    -> Panel_types.judge_failure
end
