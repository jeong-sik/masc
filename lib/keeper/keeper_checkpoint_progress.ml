type saves =
  { tool_result_saves : int option
    (* None until a tool or context checkpoint is saved; context alone yields Some 0. *)
  ; assistant_saves : int
  }

type state = Before_stage | Reached of saves
type t = state Atomic.t

let create () = Atomic.make Before_stage
let no_saves = { tool_result_saves = None; assistant_saves = 0 }

let saves = function
  | Before_stage -> no_saves
  | Reached saves -> saves

let reach_stage t =
  (* Progress never returns to Before_stage. A failed CAS means another
     observer already reached a stage or recorded a save. *)
  ignore (Atomic.compare_and_set t Before_stage (Reached no_saves))

let observe_sink t sink snapshot =
  reach_stage t;
  match sink with
  | None -> Ok ()
  | Some write -> write snapshot

let record_saved t (stage : Agent_core.Agent.checkpoint_stage) =
  let update f = Atomic_util.update t (fun state -> Reached (f (saves state))) in
  match stage with
  | After_tool_results_appended ->
    update (fun s ->
      let count = Option.value s.tool_result_saves ~default:0 in
      { s with tool_result_saves = Some (count + 1) })
  | After_context_injection ->
    update (fun s ->
      { s with tool_result_saves = Some (Option.value s.tool_result_saves ~default:0) })
  | After_assistant_collected ->
    update (fun s -> { s with assistant_saves = s.assistant_saves + 1 })
  | After_input_wait_changed | After_rejected_response_dropped -> ()

let same_run_retry_allowed t =
  match Atomic.get t with Before_stage -> true | Reached _ -> false

let can_resume_after_tools t = Option.is_some (saves (Atomic.get t)).tool_result_saves

let tool_result_saves t =
  Option.value (saves (Atomic.get t)).tool_result_saves ~default:0

let assistant_saves t = (saves (Atomic.get t)).assistant_saves
