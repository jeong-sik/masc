module Native = Keeper_direct_native_continuation

type host =
  { agent_cell : Agent_core.Agent.t option ref
  ; capture : Runtime_agent.execution_capture
  ; on_yield : unit -> unit
  ; on_resume : unit -> unit
  ; cooperative_yield_probe : Runtime_agent.cooperative_yield_probe option
  }

type ended =
  { result : (Runtime_agent.run_result, Runtime_agent.run_failure) result
  ; at : float
  ; evidence : Request_observation.evidence option
  }

type call =
  { config : Runtime_agent.config
  ; checkpoint : Agent_core.Checkpoint.t option
  ; input : Native.input
  }

let opening_call ?continuation_checkpoint (ctx : Keeper_attempt_context.try_provider_ctx) config =
  match continuation_checkpoint with
  | Some checkpoint ->
    { config; checkpoint = Some checkpoint; input = Native.Continue_from_checkpoint }
  | None ->
    let blocks =
      match ctx.goal_blocks with
      | Some blocks -> blocks
      | None -> [ Agent_core.Types.Text ctx.turn.goal ]
    in
    { config
    ; checkpoint = ctx.agent_core_checkpoint
    ; input = Native.New_input { blocks; metadata = ctx.turn.goal_metadata }
    }
;;

(* Whether the model may be asked again after its tools ran. A direct
   operation's binding decides that itself, a continuation is already such a
   request, and a caller that hears no events cannot take back what a cut
   answer showed. *)
let model_retry (ctx : Keeper_attempt_context.try_provider_ctx) ~witness call =
  match ctx.turn.native_binding, call.input, ctx.on_event with
  | None, Native.New_input _, Some _ ->
    Option.map
      (fun is_current -> Keeper_attempt_witness.may_ask_again_after_tools witness ~is_current)
      ctx.turn.saved_tool_boundary_is_current
  | Some _, _, _ | None, Native.Continue_from_checkpoint, _ | None, Native.New_input _, None ->
    None
;;

(* {1 The journal of the call}

   Agent Core writes each provider request of a call into a durable journal. A
   direct operation owns one across its calls; any other call that somebody
   will read back opens a fresh one. *)

type journal =
  | Nobody_reads
  | Of_operation of Native.binding * (Native.request_boundary, string) result
  | Of_this_call of (Keeper_request_execution.t, string) result

let somebody_reads (ctx : Keeper_attempt_context.try_provider_ctx) =
  Option.is_some ctx.on_request_evidence || Option.is_some ctx.on_reply_request
;;

let read_back (ctx : Keeper_attempt_context.try_provider_ctx) = function
  | Nobody_reads -> None
  | Of_operation (binding, Ok boundary) ->
    Some (Native.request_evidence binding ~boundary ~runtime_id:ctx.runtime.id)
  | Of_this_call (Ok execution) -> Some (Keeper_request_execution.request_evidence execution)
  | Of_operation (_, Error detail) | Of_this_call (Error detail) ->
    Some (Request_observation.Read_failed detail)
;;

let open_own_journal (ctx : Keeper_attempt_context.try_provider_ctx) call =
  let turn = ctx.turn in
  let on_scope_ready =
    Option.map
      (fun ready ~call_id ->
         ready
           ~runtime_id:ctx.runtime.id
           ~execution:(Types_core.Native_execution { call_id }))
      turn.on_request_execution_ready
  in
  Keeper_request_execution.prepare
    ?history_trace_id:(Keeper_turn_continuity.input_trace_id ctx.request_input)
    ~first_message:(Keeper_turn_history.front_first_message turn.history_front)
    ?on_scope_ready
    ~base_path:turn.base_path
    ~keeper_name:turn.keeper_name
    ~config:call.config
    ()
;;

let bind_to_operation (ctx : Keeper_attempt_context.try_provider_ctx) ~agent_cell binding call =
  Native.prepare
    ~binding
    ~front:ctx.turn.history_front
    ~runtime_id:ctx.runtime.id
    ~config:call.config
    ~agent_core_checkpoint:call.checkpoint
    ~input:call.input
    ~agent_ref:agent_cell
    ?retired_history_cut:ctx.native_retired_history_cut
    ()
  |> Result.map (fun prepared ->
    { config = Native.config prepared
    ; checkpoint = Native.prepared_checkpoint prepared
    ; input = Native.prepared_input prepared
    })
;;

let with_journal (ctx : Keeper_attempt_context.try_provider_ctx) ~agent_cell ~allow_model_retry call =
  let read = somebody_reads ctx in
  match ctx.turn.native_binding with
  | Some binding ->
    (* The operation's journal holds its earlier calls too. The boundary marks
       where this call starts, so it is taken before the call is prepared. *)
    let journal =
      if read
      then Of_operation (binding, Native.capture_request_boundary binding)
      else Nobody_reads
    in
    bind_to_operation ctx ~agent_cell binding call, journal
  | None ->
    if
      read
      || Option.is_some ctx.turn.on_request_execution_ready
      || Option.is_some allow_model_retry
    then (
      let opened = open_own_journal ctx call in
      ( Result.map (fun (_, config) -> { call with config }) opened
      , if read then Of_this_call (Result.map fst opened) else Nobody_reads ))
    else Ok call, Nobody_reads
;;

(* {1 The call} *)

let ask_agent_core
      (ctx : Keeper_attempt_context.try_provider_ctx)
      ~sw
      ~host
      ~allow_model_retry
      { config; checkpoint; input }
  =
  let { agent_cell; capture; on_yield; on_resume; cooperative_yield_probe } = host in
  match input, checkpoint with
  | Native.Continue_from_checkpoint, None ->
    Error
      (Runtime_agent.run_failure_of_capture
         capture
         (Agent_core.Error.Internal "native continuation has no exact checkpoint"))
  | Native.Continue_from_checkpoint, Some checkpoint ->
    Runtime_agent.continue_from_checkpoint
      ~sw
      ~net:ctx.turn.net
      ~config
      ~checkpoint
      ?on_event:ctx.on_event
      ~on_yield
      ~on_resume
      ~agent_ref:agent_cell
      ?cooperative_yield_probe
      ~execution_capture:capture
      ()
  | Native.New_input { blocks; metadata }, agent_core_checkpoint ->
    Runtime_agent.run_blocks
      ~sw
      ~net:ctx.turn.net
      ~config
      ?agent_core_checkpoint
      ?on_event:ctx.on_event
      ~on_yield
      ~on_resume
      ~agent_ref:agent_cell
      ?cooperative_yield_probe
      ?allow_model_retry
      ?model_retry_failover:ctx.model_retry_failover
      ~on_model_retry_attempt:ctx.on_model_retry_attempt
      ~input_metadata:metadata
      ~execution_capture:capture
      blocks
;;

(* An answer settles two things that waited for one: the front an in-run step
   held stays, and the summary of what that front leaves out commits against
   its base (RFC a-refused-request-commits-no-summary-until-its-resend-is-accepted,
   R3 and R5). *)
let keep_what_a_refusal_moved
      (ctx : Keeper_attempt_context.try_provider_ctx)
      ~(state : Keeper_attempt_state.attempt_state)
      ()
  =
  state.in_run_answer := None;
  Keeper_refusal_compaction.settle_refusal_anchor
    ~history_front:ctx.turn.history_front
    ~keeper_name:ctx.turn.keeper_name
    ~committed:state.compaction_anchor
    ~pending:state.pending_anchor
    Keeper_refusal_compaction.Front_stays
;;

(* NDT-OK: the time is read as soon as Agent Core returns, before the inflight
   count drops and the journal is read. *)
let call_agent_core
      (ctx : Keeper_attempt_context.try_provider_ctx)
      ~(state : Keeper_attempt_state.attempt_state)
      ~sw
      ~witness
      ~host
      ~allow_model_retry
      call
  =
  Keeper_turn_input_limit.watch_invocation_started state.rollover;
  let on_answered = keep_what_a_refusal_moved ctx ~state in
  let config = Keeper_attempt_witness.watch_run witness ~on_answered call.config in
  Inference_inflight_observation.with_observation
    ~keeper_name:ctx.turn.keeper_name
    ~runtime_id:ctx.runtime.id
    (fun () ->
       let result = ask_agent_core ctx ~sw ~host ~allow_model_retry { call with config } in
       result, Unix.gettimeofday ())
;;

let run
      ?continuation_checkpoint
      (ctx : Keeper_attempt_context.try_provider_ctx)
      ~state
      ~witness
      ~host
      config
  =
  Eio.Switch.run
  @@ fun sw ->
  Eio_guard.check_if_ready ();
  let call = opening_call ?continuation_checkpoint ctx config in
  let allow_model_retry = model_retry ctx ~witness call in
  let prepared, journal =
    with_journal ctx ~agent_cell:host.agent_cell ~allow_model_retry call
  in
  let result, at =
    match prepared with
    | Ok call -> call_agent_core ctx ~state ~sw ~witness ~host ~allow_model_retry call
    | Error detail ->
      ( Error
          (Runtime_agent.run_failure_of_capture
             host.capture
             (Agent_core.Error.Internal detail))
      , Unix.gettimeofday () )
  in
  let evidence = read_back ctx journal in
  Option.iter (fun observe -> Option.iter observe evidence) ctx.on_request_evidence;
  { result; at; evidence }
;;
