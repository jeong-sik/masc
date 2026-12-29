(* Share one real fork history across request preparation and the provider
   refusal callback, as Keeper_run_tools_hooks does for each turn. *)
module Access = Masc.Keeper_request_tool_access

let previous = "FORK-PRIOR " ^ String.make 2000 'x'
let original = "FORK-CURRENT " ^ previous
let reduced = "FORK-CURRENT FORK-REFERENCE"

let create () =
  let history = Access.fork_history () in
  let access =
    Access.create ~offered:[] ~deferred_names:[] ~loader_alive:false
    |> Access.with_fork_history history in
  let hooks : Agent_core.Hooks.hooks =
    { Agent_core.Hooks.empty with before_turn_params = Some (function
        | BeforeTurnParams {current_params;_} ->
          Access.begin_request history;
          let text = if Access.attach_previous access then original else reduced in
          AdjustParams {current_params with extra_system_context = Some text}
        | _ -> Continue) }
  in
  hooks, Masc.Keeper_run_tools_hooks.on_fork_capacity_refusal history
;;
