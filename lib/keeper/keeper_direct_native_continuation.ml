module Agent = Agent_core.Agent
module Native = Keeper_native_call
module Owner = Keeper_owner_registry
module Checkpoint = Keeper_checkpoint_store
open Result.Syntax

type binding =
  { base_path : string
  ; keeper_name : string
  ; operation_id : Keeper_chat_operation.Operation_id.t
  ; execution_digest : string
  ; session_dir : string
  ; session_id : string
  }

type input =
  | New_input of
      { blocks : Agent_core.Types.content_block list
      ; metadata : Agent_core.Types.metadata
      }
  | Continue_from_checkpoint

type resumed =
  { call : Native.t
  ; history : Keeper_turn_history.t
  ; initial_messages : Agent_core.Types.message list
  ; system_prompt : string
  ; input : input
  ; accepted_receipt_waits : string list
  }

type admission =
  | No_pending
  | Resume of resumed
  | Effect_unknown

type prepared =
  { config : Runtime_agent.config
  ; checkpoint : Agent_core.Checkpoint.t option
  ; input : input
  }

type retired_history_cut =
  { observed : Native.state
  ; proof : Keeper_input_history_cut.t
  }

let owner result = Result.map_error Owner.command_error_to_string result
let state binding =
  Owner.direct_native_call ~base_path:binding.base_path
    ~keeper_name:binding.keeper_name ~operation_id:binding.operation_id |> owner

let runtime_id resumed = resumed.call.runtime_id
let system_prompt (resumed : resumed) = resumed.system_prompt
let history (resumed : resumed) = resumed.history
let checkpoint (resumed : resumed) = Keeper_turn_history.checkpoint resumed.history
let restored_context (resumed : resumed) =
  Agent_core.Context.copy ~eio:true (checkpoint resumed).context
let initial_messages (resumed : resumed) = resumed.initial_messages
let input (resumed : resumed) = resumed.input
let accepted_receipt_waits (resumed : resumed) = resumed.accepted_receipt_waits
let config (prepared : prepared) = prepared.config
let prepared_checkpoint (prepared : prepared) = prepared.checkpoint
let prepared_input (prepared : prepared) = prepared.input

(* The record holds every tool call of the session's direct operations, and
   this decodes it for each checkpoint a call retains. *)
let validate_scope binding (checkpoint : Agent_core.Checkpoint.t) =
  let* frame = Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
      Keeper_repetition_context.load checkpoint.context)
    |> Result.map_error Keeper_repetition_snapshot.error_to_string in
  match Keeper_repetition_snapshot.active frame with
  | Some scope when Keeper_execution_scope_id.equal scope
      (Keeper_execution_scope_id.direct_operation binding.operation_id) -> Ok ()
  | Some _ | None -> Error "native checkpoint does not own the direct operation"

let validate_session binding reference =
  if Keeper_id.Trace_id.to_string reference.Keeper_checkpoint_ref.trace_id = binding.session_id
  then Ok () else Error "native checkpoint belongs to another session"

let load_checkpoint_snapshot binding reference =
  let* () = validate_session binding reference in
  let* snapshot = Checkpoint.load_retained_exact_snapshot
      ~session_dir:binding.session_dir ~reference
    |> Result.map_error (fun _ -> "exact native checkpoint is unavailable") in
  let checkpoint = Checkpoint.exact_snapshot_checkpoint snapshot in
  let* () = validate_scope binding checkpoint in
  Ok snapshot

(* A retained checkpoint read back to message [from] of its history. *)
let load_history binding ~from reference =
  let* () = validate_session binding reference in
  let* history = Keeper_turn_history.load_retained ~session_dir:binding.session_dir ~reference ~from
    |> Result.map_error (fun _ -> "exact native checkpoint is unavailable") in
  let* () = validate_scope binding (Keeper_turn_history.checkpoint history) in
  Ok history

(* Two histories that start at the same message with the same stored chain
   before it, so what they hold in memory tells whether one begins the
   other. *)
let start_alike left right =
  match left, right with
  | Keeper_turn_history.Full _, Keeper_turn_history.Full _ -> true
  | Tail left, Tail right ->
    left.base.base_messages = right.base.base_messages
    && String.equal (left.base.base_chain :> string) (right.base.base_chain :> string)
  | Full _, Tail _ | Tail _, Full _ -> false

let load_seed_and_checkpoint binding (call : Native.t) ~from =
  let load ~from =
    let* seed = load_history binding ~from call.seed_checkpoint in
    let* checkpoint = load_history binding ~from call.checkpoint in
    Ok (seed, checkpoint) in
  let* seed, checkpoint = load ~from in
  if start_alike seed checkpoint then Ok (seed, checkpoint) else load ~from:0

let restore_checkpoints binding (call : Native.t) ~from =
  let* () = if call.operation_digest = binding.execution_digest then Ok ()
    else Error "native call operation input changed" in
  let* seed_history, history = load_seed_and_checkpoint binding call ~from in
  let seed = Keeper_turn_history.checkpoint seed_history in
  let checkpoint = Keeper_turn_history.checkpoint history in
  let* () = if seed.agent_name = checkpoint.agent_name && seed.model = checkpoint.model
      && List_util.is_prefix ~equal:( = ) seed.messages checkpoint.messages then Ok ()
    else Error "native checkpoint no longer contains its exact admitted seed" in
  let* system_prompt = match seed.system_prompt with
    | Some prompt -> Ok prompt
    | None -> Error "native seed has no original system prompt" in
  let* initial_messages, input = match call.api with
    | Native.Continue_from_checkpoint -> Ok (seed.messages, Continue_from_checkpoint)
    | Native.New_input {seed_message_count} ->
      (* The count is the whole seed's: the messages before a tail are in it. *)
      let first_message = Keeper_turn_history.first_message seed_history in
      (match List.rev seed.messages with
       | {Agent_core.Types.role = User; content; metadata; _} :: before
         when first_message + List.length before = seed_message_count ->
         Ok (List.rev before, New_input {blocks=content; metadata})
       | {Agent_core.Types.role = (User | Assistant | System | Tool); _} :: _
       | [] -> Error "native seed does not contain its exact original input") in
  Ok (seed, history, initial_messages, system_prompt, input)

let execution_dir binding call_id =
  match Fs_compat.get_fs_opt () with
  | None -> Error "native execution requires the application filesystem capability"
  | Some fs ->
    Ok Eio.Path.(fs / binding.session_dir / Keeper_fs.native_executions_dirname / call_id)

let open_projection_using runtime binding (call : Native.t) =
  let* () = if call.operation_digest = binding.execution_digest then Ok ()
    else Error "native call operation input changed before journal inspection" in
  let* dir = execution_dir binding call.call_id in
  Agent.open_execution_projection ~runtime ~dir call.locator
  |> Result.map_error Agent.Execution_projection.error_to_string

let open_projection binding call =
  let* runtime = match Runtime_agent_execution_runtime.get () with
    | Some runtime -> Ok runtime
    | None -> Error "native execution runtime has not been initialized" in
  open_projection_using runtime binding call

let restore binding call ~from =
  let* seed, history, initial_messages, system_prompt, input =
    restore_checkpoints binding call ~from in
  let retained = Keeper_turn_history.checkpoint history in
  let* projection = open_projection binding call in
  let* settled = Agent.Execution_projection.settled_tool_invocations projection
    |> Result.map_error Agent.Execution_projection.error_to_string in
  let* accepted_receipt_waits = Keeper_tool_receipt_wait.accepted_waits settled in
  let* seed = Keeper_repetition_context.load seed.context
    |> Result.map_error Keeper_repetition_snapshot.error_to_string in
  let* checkpoint = Keeper_repetition_context.load retained.context
    |> Result.map_error Keeper_repetition_snapshot.error_to_string in
  let* recovered = Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    Keeper_native_repetition_recovery.reconcile ~base_path:binding.base_path
      ~scope:(Keeper_execution_scope_id.direct_operation binding.operation_id)
      ~seed ~checkpoint ~settled ()
    |> Result.map_error Keeper_native_repetition_recovery.error_to_string) in
  (* Reconcile only in memory. The retained seed/latest artifacts and Owner
     references remain exact; the next normal checkpoint CAS commits this
     recovered projection. Both setup's source and the shared context copy
     must carry it, otherwise strict repetition restore would conflict. *)
  let context = Agent_core.Context.copy ~eio:true retained.context in
  Keeper_repetition_context.save context recovered;
  Ok {call; history=Keeper_turn_history.with_checkpoint history {retained with context};
      initial_messages; system_prompt; input; accepted_receipt_waits}

let inspect_terminal binding call =
  let* projection = open_projection binding call in
  Agent.read_execution_terminal projection
  |> Result.map_error Agent.Execution_projection.error_to_string

let reconcile_terminal binding (call : Native.t) =
  let* terminal = inspect_terminal binding call in
  match terminal with
  | None -> Ok None
  | Some terminal ->
    let* () = Owner.terminal_direct_native_call ~base_path:binding.base_path
        ~keeper_name:binding.keeper_name ~operation_id:binding.operation_id
        ~execution_digest:binding.execution_digest ~call_id:call.call_id
        ~disposition:terminal.disposition |> owner in
    Ok (Some terminal)

(* Called by the upper composition after application runtime initialization,
   outside Store transactions and registry locks. It never asks this Owner's
   mailbox to answer its own startup recovery command. *)
let journal_terminal ~runtime ~base_path ~keeper_name ~session_root
    (observed : Keeper_chat_operation_settlement.restart_native_call) =
  let call = observed.call in
  let session_id = Keeper_id.Trace_id.to_string call.seed_checkpoint.trace_id in
  let binding : binding =
    { base_path; keeper_name; operation_id = observed.operation.operation_id
    ; execution_digest = observed.operation.execution_digest
    ; session_dir = Filename.concat session_root session_id
    ; session_id } in
  let* projection = open_projection_using runtime binding call in
  let* terminal = Agent.read_execution_terminal projection
    |> Result.map_error Agent.Execution_projection.error_to_string in
  match terminal with
  | Some terminal -> Ok (Some terminal.disposition)
  | None -> Ok None

let complete_restart_settlements ~runtime ~base_path =
  Owner.complete_restart_settlements ~base_path
    ~journal_terminal:(fun ~keeper_name ~session_root observed ->
      journal_terminal ~runtime ~base_path ~keeper_name ~session_root observed)

(* Core records the terminal disposition under cancellation protection, but a
   cancelled writer supervisor, or a failed Owner write, can leave the Owner
   call Active while the journal holds the terminal. When the dispatch ends,
   whether it returns or raises, copy whatever terminal the journal holds into
   the Owner receipt before the result reaches the Owner's settlement. A journal
   with no terminal leaves the call Active; the Owner then decides from how the
   child ended. *)
let reconcile_after_dispatch binding run =
  let reconcile () =
    Eio.Cancel.protect (fun () ->
      let reconciled =
        let* observed = state binding in
        match observed with
        | Native.Active call -> reconcile_terminal binding call |> Result.map ignore
        | Native.No_native_call | Native.Terminal_unacknowledged _ -> Ok () in
      match reconciled with
      | Ok () -> ()
      | Error detail ->
        Log.Keeper.warn ~keeper_name:binding.keeper_name
          "native terminal reconciliation after dispatch failed operation=%s: %s"
          (Keeper_chat_operation.Operation_id.to_string binding.operation_id) detail) in
  match run () with
  | value -> reconcile (); value
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    reconcile ();
    Printexc.raise_with_backtrace exn backtrace

let retired_evidence binding call disposition =
  let* terminal = inspect_terminal binding call in
  match terminal with
  | Some terminal when terminal.disposition = disposition -> Ok terminal
  | Some _ -> Error "native terminal receipt disagrees with its canonical journal"
  | None -> Error "native terminal receipt has no matching terminal journal"

(* The turn's list is from [front] on, and a call's checkpoints are retained
   whole ([retain]). A list read from one, from message [first_message] on,
   meets the turn's here. *)
let as_the_turn_holds_it front ~first_message messages =
  Keeper_turn_history.from_front front ~first_message messages
  |> Option.to_result ~none:"native call is not of the history this turn read"

(* A retained checkpoint's messages from [front] on, with none before the
   closed turn [front] is in read. *)
let retained_from_front binding ~front reference =
  let* history = load_history binding reference
      ~from:(Keeper_turn_history.front_first_message front) in
  as_the_turn_holds_it front ~first_message:(Keeper_turn_history.first_message history)
    (Keeper_turn_history.checkpoint history).messages

(* [messages] is a list from [front] on. A call that settled no tool has
   nothing to compare, so its history is not read. *)
let retains_settled_results binding ~front (call : Native.t) ~messages = function
  | [] -> Ok true
  | results ->
    let* seed = retained_from_front binding ~front call.seed_checkpoint in
    let* messages = messages () in
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
      Keeper_native_result_retention.retains ~seed ~messages ~results)
    |> Result.map_error (fun error ->
      "a settled native ToolResult holds media that does not decode: "
      ^ Agent_core.Error.to_string (Agent_core.Error.Media error))

let load ~binding ~from =
  let* observed = state binding in
  let ended = function
    | {Agent.recovery=Retire; _} -> No_pending
    | {Agent.recovery=Operator_repair_required Effect_outcome_unknown; _} -> Effect_unknown in
  match observed with
  | Native.No_native_call -> Ok No_pending
  | Native.Active call ->
    let* terminal = reconcile_terminal binding call in
    (match terminal with
     | Some terminal -> Ok (ended terminal.disposition)
     | None -> restore binding call ~from:(from ()) |> Result.map (fun resumed -> Resume resumed))
  | Native.Terminal_unacknowledged (call, disposition) ->
    let* () = if call.operation_digest = binding.execution_digest then Ok ()
      else Error "terminal native call operation input changed" in
    Ok (ended disposition)

(* A cut is proven on whole histories. This reads what comes before the
   turn's list. *)
let whole_checkpoint front (checkpoint : Agent_core.Checkpoint.t) =
  Keeper_turn_history.whole front checkpoint.messages
  |> Result.map (fun messages -> { checkpoint with messages })
  |> Result.map_error Checkpoint.before_base_error_to_string

let authorize_incomplete_response_cut ~binding ~front ~checkpoint () =
  let* observed=state binding in
  let* source=match observed with
    | Native.Terminal_unacknowledged (call,{Agent.recovery=Retire;_}) ->
      let* ()=if call.operation_digest=binding.execution_digest then Ok ()
        else Error "native call input changed before response cut" in
      load_checkpoint_snapshot binding call.checkpoint
    | No_native_call | Active _
    | Terminal_unacknowledged (_, {Agent.recovery=Operator_repair_required Effect_outcome_unknown;_}) ->
      Error "response cut requires an exact retired native call" in
  let* candidate=whole_checkpoint front checkpoint in
  let* proof=Keeper_input_history_cut.prepare ~source ~candidate in
  Ok {observed;proof}

let binding_effect_observation ~binding =
  let keeps_its_results (call : Native.t) disposition =
    match disposition with
    | {Agent.recovery=Operator_repair_required Effect_outcome_unknown; _} -> Ok false
    | {Agent.recovery=Retire; _} ->
      let* terminal = retired_evidence binding call disposition in
      let front = Keeper_turn_history.starts_whole in
      retains_settled_results binding ~front call
        ~messages:(fun () -> retained_from_front binding ~front call.checkpoint)
        terminal.settled_tool_results in
  let settled =
    let* observed = state binding in
    match observed with
    | Native.No_native_call -> Ok true
    | Native.Active call ->
      let* terminal = reconcile_terminal binding call in
      (match terminal with
       | None -> Ok false
       | Some terminal -> keeps_its_results call terminal.disposition)
    | Native.Terminal_unacknowledged (call, disposition) -> keeps_its_results call disposition in
  match settled with
  | Ok true ->
    Keeper_provider_attempt_effect.No_effect_observed
  | Error _ | Ok false ->
    Keeper_provider_attempt_effect.Observation_unavailable

(* A tail is retained as the whole history it continues, so what a restart
   loads for the call is whole. *)
let retain binding history =
  let* () = validate_scope binding (Keeper_turn_history.checkpoint history) in
  let* session_id = Keeper_id.Trace_id.of_string binding.session_id in
  let* snapshot = Keeper_turn_history.exact_snapshot ~expected_session_id:session_id history
    |> Result.map_error Keeper_turn_history.snapshot_error_to_string in
  Keeper_turn_history.retain ~session_dir:binding.session_dir snapshot
  |> Checkpoint.require_confirmed_installation
  |> Result.map_error (function
    | Checkpoint.Not_installed { cause; auxiliary = _ } ->
      "native checkpoint was not retained: " ^ Checkpoint.checkpoint_cas_error_to_string cause
    | Checkpoint.Installed _ -> "native checkpoint retention is not durably confirmed")

let call_checkpoint binding (config : Runtime_agent.config) agent_ref =
  match !agent_ref with
  | None -> Error "native Agent is unavailable before scope publication"
  | Some agent ->
    Ok (Agent.checkpoint ~session_id:binding.session_id
      ?working_context:config.checkpoint_sidecar agent)

type terminal_checkpoint_source = Agent_snapshot | Retained_input_owner

(* What one dispatch does with the Owner's native call. *)
type dispatch =
  | Open_call of Native.state
      (* A new call; its Bind replaces this observed state. *)
  | Reopen_call of resumed * Agent.execution_resume
      (* The Active call's own execution scope. *)

(* How a claim continues an Active call it restored. *)
type active_continuation =
  | Same_call of Agent.execution_resume
  | Replaced_after of Native.state
      (* This preparation closed the call; the state is its Retire receipt. *)

(* Retire's abort can commit before its writer close fails, so an error is
   followed by one read of the journal. [load] found no terminal for this
   Active call and its writer has exited, so a terminal read here is the one
   this retire wrote. *)
let retire_uncollected ~runtime binding (call : Native.t) ~agent_name =
  let* dir = execution_dir binding call.call_id in
  match Agent.retire_uncollected_turn ~runtime ~dir call.locator ~agent_name
      ~checkpoint_turn_count:call.checkpoint.Keeper_checkpoint_ref.turn_count with
  | Ok Agent.Not_uncollected -> Ok None
  | Ok (Agent.Retired evidence) -> Ok (Some evidence.disposition)
  | Error error ->
    let detail = Agent.uncollected_turn_error_to_string error in
    (match inspect_terminal binding call with
     | Ok (Some terminal) -> Ok (Some terminal.disposition)
     | Ok None -> Error ("uncollected native turn was not retired: " ^ detail)
     | Error read ->
       Error (Printf.sprintf
         "uncollected native turn was not retired (%s) and its journal is unreadable: %s"
         detail read))

(* A call whose writer exited can hold a turn cut before its provider response
   was collected. One run allows one provider attempt per turn, so that run
   cannot continue the turn: it is closed here and a new call starts from the
   checkpoint the call retained before the request (RFC
   uncollected-provider-turn-is-not-resumed 4.2, RFC
   restart-resumes-running-chat-operations 4.4). A call this process may still
   write is never closed: it resumes as before, and a cut turn still fails. *)
let continue_active ~runtime binding (resumed : resumed) =
  let call = resumed.call in
  (* Restart settlement knows which calls only exited processes wrote. A
     call a claim in this process has bound answers [Writer_unproven]. *)
  let* writer = Owner.native_call_writer ~base_path:binding.base_path
      ~keeper_name:binding.keeper_name ~call_id:call.call_id |> owner in
  match writer with
  | Keeper_owner.Writer_unproven ->
    Ok (Same_call (Agent.Resume_writer_exit_unproven call.locator))
  | Keeper_owner.Writer_exited ->
    let* retired = retire_uncollected ~runtime binding call
        ~agent_name:(checkpoint resumed).agent_name in
    (match retired with
     | None -> Ok (Same_call (Agent.Resume_after_writer_exit call.locator))
     | Some disposition ->
       let* () = Owner.terminal_direct_native_call ~base_path:binding.base_path
           ~keeper_name:binding.keeper_name ~operation_id:binding.operation_id
           ~execution_digest:binding.execution_digest ~call_id:call.call_id
           ~disposition |> owner in
       let* closed = Native.transition (Native.Active call)
           (Native.Terminal {call_id=call.call_id; disposition}) in
       (* Recovery comes from the whole tree: an unsettled Tool attempt
          elsewhere in the run keeps its effect unknown. *)
       (match disposition with
        | {Agent.recovery=Retire; _} -> Ok (Replaced_after closed)
        | {Agent.recovery=Operator_repair_required Effect_outcome_unknown; _} ->
          Error "retired native call has an unknown tool effect requiring reconciliation"))

let prepare ~binding ~front ~runtime_id ~config ~agent_core_checkpoint ~input ~agent_ref
    ?retired_history_cut () =
  let* runtime = match Runtime_agent_execution_runtime.get () with
    | Some runtime -> Ok runtime
    | None -> Error "native execution runtime has not been initialized" in
  let* () = match config.Runtime_agent.execution_store with
    | None -> Ok ()
    | Some _ -> Error "native dispatch already carries an explicit execution store" in
  let* observed = state binding in
  let* () = match retired_history_cut with
    | None -> Ok ()
    | Some cut when Native.equal_state cut.observed observed -> Ok ()
    | Some _ -> Error "retired native call changed after response-cut authorization" in
  let* resumed = match observed with
    | Native.Active call ->
      restore binding call ~from:(Keeper_turn_history.front_first_message front)
      |> Result.map Option.some
    | Native.No_native_call
    | Native.Terminal_unacknowledged (_, {Agent.recovery=Retire; _}) -> Ok None
    | Native.Terminal_unacknowledged
        (_, {Agent.recovery=Operator_repair_required Effect_outcome_unknown; _}) ->
      Error "native call has an unknown tool effect requiring reconciliation" in
  let* config, agent_core_checkpoint, input = match resumed with
    | None -> Ok (config, agent_core_checkpoint, input)
    | Some resumed ->
      let retained = checkpoint resumed in
      let* () = if runtime_id = resumed.call.runtime_id
          && config.name = retained.agent_name
          && config.model_id = retained.model
          && config.provider_cfg.model_id = retained.model then Ok ()
        else Error "saved native runtime or model identity changed" in
      (* Keeper restored this context before building tools and hooks. They
         close over that object, so replacing it here would lose their new
         receipts and repetition observations from Core's checkpoints. *)
      let context = match config.context with
        | Some context -> context
        | None -> restored_context resumed in
      let first_message = Keeper_turn_history.first_message resumed.history in
      let* initial_messages = as_the_turn_holds_it front ~first_message resumed.initial_messages in
      let* messages = as_the_turn_holds_it front ~first_message retained.messages in
      Ok ({config with system_prompt=resumed.system_prompt;
                       initial_messages;
                       context=Some context;
                       checkpoint_sidecar=retained.working_context},
          Some {retained with messages}, resumed.input) in
  let* input_trace = Keeper_id.Trace_id.of_string binding.session_id in
  let* input_source=match retired_history_cut with
    | None -> Ok (Option.map (Keeper_turn_history.on_front front) agent_core_checkpoint)
    | Some cut ->
      let* candidate=match agent_core_checkpoint with
        | None -> Ok None
        | Some checkpoint -> whole_checkpoint front checkpoint |> Result.map Option.some in
      let* ()=Keeper_input_history_cut.validate_candidate cut.proof candidate in
      Keeper_input_history_cut.source_checkpoint cut.proof
      |> Result.map (fun source -> Some (Keeper_turn_history.Full source)) in
  let* input_producer = Keeper_input_checkpoint_producer.prepare
      ~base_path:binding.base_path ~keeper_name:binding.keeper_name ~session_dir:binding.session_dir
      ~trace_id:input_trace ~source:input_source
    |> Result.map_error Keeper_input_checkpoint_producer.error_to_string in
  let input_producer = ref input_producer in
  let* dispatch, input = match resumed with
    | None -> Ok (Open_call observed, input)
    | Some resumed ->
      let* continuation = continue_active ~runtime binding resumed in
      Ok (match continuation with
        | Same_call resume -> Reopen_call (resumed, resume), input
        (* The new call opens from the retained checkpoint as it is. *)
        | Replaced_after closed -> Open_call closed, Continue_from_checkpoint) in
  let resume = match dispatch with
    | Reopen_call (_, resume) -> Some resume
    | Open_call _ -> None in
  let call_id, api, initial_call = match dispatch with
    | Reopen_call (resumed, _) -> resumed.call.call_id, resumed.call.api, Some resumed.call
    | Open_call _ ->
      let api = match input with
        | Continue_from_checkpoint -> Native.Continue_from_checkpoint
        | New_input _ ->
          let messages = match agent_core_checkpoint with
            | Some checkpoint -> checkpoint.Agent_core.Checkpoint.messages
            | None -> config.initial_messages in
          Native.New_input {seed_message_count=
            Keeper_turn_history.front_first_message front + List.length messages} in
      Random_id.uuid_v7 (), api, None in
  (* The state this dispatch's Bind replaces. *)
  let bound_over = match dispatch with
    | Open_call predecessor -> predecessor
    | Reopen_call _ -> observed in
  let* dir = execution_dir binding call_id in
  let* () = match dispatch with
    | Reopen_call _ -> Ok ()
    | Open_call _ ->
      (try Eio.Path.mkdirs ~exists_ok:false ~perm:0o700 dir; Ok () with
       | Eio.Io _ as exn -> Error (Format.asprintf "%a" Eio.Exn.pp exn)) in
  let current_call = ref initial_call in
  let advance checkpoint =
    match !current_call with
    | None -> Error "native checkpoint was emitted before locator publication"
    | Some call ->
      let* reference = retain binding (Keeper_turn_history.on_front front checkpoint) in
      let* () = Owner.checkpoint_direct_native_call ~base_path:binding.base_path
          ~keeper_name:binding.keeper_name ~operation_id:binding.operation_id
          ~execution_digest:binding.execution_digest ~call_id
          ~observed:call.checkpoint ~checkpoint:reference |> owner in
      let* next = Native.advance call ~observed:call.checkpoint ~checkpoint:reference in
      current_call := Some next;
      Ok () in
  let on_scope_ready locator =
    let* call = match dispatch with
      | Reopen_call (resumed, _) -> Ok resumed.call
      | Open_call predecessor ->
        let* seed = call_checkpoint binding config agent_ref in
        let* () = match predecessor with
          | Native.Terminal_unacknowledged (previous, ({Agent.recovery=Retire; _} as disposition)) ->
            let* terminal = retired_evidence binding previous disposition in
            let* retained = retains_settled_results binding ~front previous
                ~messages:(fun () -> Ok seed.messages) terminal.settled_tool_results in
            let* () = if retained then Ok ()
              else Error "next native call is missing a canonically settled ToolResult" in
            if not terminal.has_tool_attempts then Ok ()
            else
              let* expected = match retired_history_cut with
                | None -> retained_from_front binding ~front previous.checkpoint
                | Some cut ->
                  let* expected = Keeper_input_history_cut.cut_checkpoint cut.proof in
                  as_the_turn_holds_it front ~first_message:0
                    expected.Agent_core.Checkpoint.messages in
              if List_util.is_prefix ~equal:( = ) expected seed.messages
              then Ok ()
              else Error "next native call does not retain the settled call's exact history"
          | Native.No_native_call -> Ok ()
          | Native.Active _
          | Native.Terminal_unacknowledged
              (_, {Agent.recovery=Operator_repair_required Effect_outcome_unknown; _}) ->
            Error "native call cannot replace unsettled execution authority" in
        let* seed_checkpoint = retain binding (Keeper_turn_history.on_front front seed) in
        Native.create ~call_id ~runtime_id ~operation_digest:binding.execution_digest
          ~api ~seed_checkpoint ~locator in
    let* ()=match retired_history_cut with
      | None -> Owner.bind_direct_native_call ~base_path:binding.base_path
          ~keeper_name:binding.keeper_name ~operation_id:binding.operation_id
          ~execution_digest:binding.execution_digest ~observed:bound_over ~call |> owner
      | Some cut ->
        let* seed=Checkpoint.load_retained_exact_snapshot ~session_dir:binding.session_dir
            ~reference:call.seed_checkpoint
          |> Result.map_error (fun _ -> "exact next native seed is unavailable") in
        let* producer=Keeper_input_checkpoint_producer.bind_retired_input_cut !input_producer
            ~cut:cut.proof ~seed ~operation_id:binding.operation_id
            ~execution_digest:binding.execution_digest ~observed:bound_over ~call
          |> Result.map_error Keeper_input_checkpoint_producer.error_to_string in
        input_producer:=producer; Ok () in
    current_call := Some call;
    Ok () in
  let terminal_checkpoint_source = ref Agent_snapshot in
  let on_terminal_disposition disposition =
    let* () = match !terminal_checkpoint_source with
      | Agent_snapshot ->
        let* checkpoint = call_checkpoint binding config agent_ref in
        advance checkpoint
      | Retained_input_owner ->
        (* The input sink can have advanced the Owner before a later canonical
           write or journal acknowledgement failed. Terminal uses that Owner's
           actual retained reference; an older Agent snapshot cannot undo it.
           Do not retry a write with an uncertain outcome here. *)
        Ok () in
    Owner.terminal_direct_native_call ~base_path:binding.base_path
      ~keeper_name:binding.keeper_name ~operation_id:binding.operation_id
      ~execution_digest:binding.execution_digest ~call_id ~disposition |> owner in
  let checkpoint_sink (snapshot : Agent.checkpoint_snapshot) =
    (match snapshot.stage with
     | Agent.After_input_wait_changed ->
       terminal_checkpoint_source := Retained_input_owner
     | After_assistant_collected | After_tool_results_appended
     | After_context_injection | After_rejected_response_dropped -> ());
    let checkpoint = {snapshot.checkpoint with Agent_core.Checkpoint.session_id=binding.session_id;
      working_context=(match config.checkpoint_sidecar with
        | Some _ as sidecar -> sidecar | None -> snapshot.checkpoint.working_context)} in
    let* () = match snapshot.stage with
      | Agent.After_input_wait_changed ->
        (match !current_call with
         | None -> Error "native input checkpoint preceded locator publication"
         | Some call ->
           let* () = validate_scope binding checkpoint in
           let* producer, reference = Keeper_input_checkpoint_producer.publish_direct !input_producer
               ~operation_id:binding.operation_id ~execution_digest:binding.execution_digest
               ~call_id ~observed:call.checkpoint (Keeper_turn_history.on_front front checkpoint)
             |> Result.map_error Keeper_input_checkpoint_producer.error_to_string in
           (* Publication returned a confirmed atomic input/native advance. *)
           let* next = Native.advance call ~observed:call.checkpoint ~checkpoint:reference in
           input_producer := producer;
           current_call := Some next;
           Ok ())
      | After_assistant_collected | After_tool_results_appended
      | After_context_injection | After_rejected_response_dropped -> advance checkpoint in
    let* () = match config.checkpoint_sink with
      | None -> Ok ()
      | Some sink -> sink {snapshot with checkpoint} in
    (match snapshot.stage with
     | Agent.After_input_wait_changed -> ()
     | After_assistant_collected | After_tool_results_appended
     | After_context_injection | After_rejected_response_dropped ->
       terminal_checkpoint_source := Agent_snapshot);
    Ok () in
  (* A server stop ends this run, not the request: the journal and the call
     stay open, and the next start goes on from them (RFC
     restart-resumes-running-chat-operations 4.2). Only a person calls the
     request off. A call that anything else cut, such as the watchdog of a
     silent provider, has failed, and the turn goes on without it. *)
  let host_stop exn =
    match Keeper_owner_signals.deliberate_stop exn with
    | Some Keeper_owner_signals.Server_stop -> Some Agent.Continues_later
    | Some Keeper_owner_signals.Operator_stop -> Some Agent.Called_off
    | None -> None in
  let execution_store = Agent.execution_store ~runtime ~dir ?resume
      ~first_message:(Keeper_turn_history.front_first_message front)
      ~on_scope_ready ~on_terminal_disposition ~host_stop () in
  Ok {config={config with execution_store=Some execution_store;
                         checkpoint_sink=Some checkpoint_sink};
      checkpoint=agent_core_checkpoint; input}


type request_boundary = (string * Agent.Execution_projection.cursor) option

let capture_request_boundary binding =
  let* observed = state binding in
  match observed with
  | Native.No_native_call -> Ok None
  | Native.Active call | Native.Terminal_unacknowledged (call, _) ->
    let* projection = open_projection binding call in
    let* cursor = Agent.Execution_projection.current_cursor projection
      |> Result.map_error Agent.Execution_projection.error_to_string in
    Ok (Some (call.call_id, cursor))
;;

let request_evidence binding ~boundary ~runtime_id =
  let read () =
    let* observed = state binding in
    match observed with
    | Native.No_native_call -> Ok Request_observation.No_matching_call
    | Native.Active call | Native.Terminal_unacknowledged (call, _) ->
      if not (String.equal call.runtime_id runtime_id) then Ok Request_observation.No_matching_call
      else
        let* projection = open_projection binding call in
        let after = match boundary with
          | Some (call_id,cursor) when String.equal call_id call.call_id -> Some cursor
          | Some _ | None -> None in
        let* requests = Agent.Execution_projection.provider_requests projection ?after ()
          |> Result.map_error Agent.Execution_projection.error_to_string in
        if Option.is_some after && requests=[] then Ok Request_observation.No_matching_call
        else
          let requests = List.map (fun (request:Agent.Execution_projection.provider_request) ->
            { Request_observation.node_id=Agent.Execution_projection.Node_id.to_string request.node_id;
              turn=request.turn;ordinal=request.ordinal;provenance=request.provenance }) requests in
          Ok (Request_observation.Recorded {call_id=call.call_id;requests}) in
  match read () with Ok evidence -> evidence | Error detail -> Request_observation.Read_failed detail
;;

let unreported_request_evidence ~binding ~dispatch ~checkpoint_owner =
  match dispatch, checkpoint_owner, binding with
  | Keeper_attempt_dispatch.Rejected_before_dispatch, _, _ -> Request_observation.Not_dispatched
  | Keeper_attempt_dispatch.Dispatched, Some Runtime_execution.Official_client, (Some _ | None)
  | Keeper_attempt_dispatch.Dispatched, (Some Runtime_execution.Masc_agent_core | None), None ->
    Request_observation.No_durable_scope
  | Keeper_attempt_dispatch.Dispatched, (Some Runtime_execution.Masc_agent_core | None), Some _ ->
    Request_observation.Read_failed "native API invocation returned no current request observation"
;;
