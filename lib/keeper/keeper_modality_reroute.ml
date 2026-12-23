open Keeper_internal_error

let dedupe_runtimes_preserve_order runtimes =
  let rec loop seen acc = function
    | [] -> List.rev acc
    | runtime :: rest ->
      let runtime_id = runtime.Runtime_instance.id in
      if List.exists (String.equal runtime_id) seen then
        loop seen acc rest
      else
        loop (runtime_id :: seen) (runtime :: acc) rest
  in
  loop [] [] runtimes

(* A live lane reroutes an image turn over its own candidates only. The lane is
   the whole list of runtimes this keeper may call; standalone vision-reader
   candidates are the vision tool's fleet and never a turn's dispatch target. When no lane
   candidate takes the image, the decision is [No_capable_runtime] and the
   per-attempt projection turns the image into a reading for the runtime that
   runs the turn. The set is held in the same quota and backpressure order the
   lane itself uses ([Runtime_candidate_standing.order]), and a candidate whose
   path rests until a known time ([runtime_path_rest]: a rate limit, or a quota
   window its provider or usage read dated) is left out until that time: the
   reroute and the image walk lead with a serving candidate, and when no
   serving candidate takes the image the decision is [No_capable_runtime], so
   the turn degrades on the serving lane head instead of dispatching to a path
   that cannot answer yet. The resting candidate keeps its place in the lane,
   behind the serving ones, so a walk whose serving candidates all fail still
   reaches it, and at its release it leads image turns again. A quota
   observation rests until the fallback cap after it was noted, the same way.
   A deferred lane offers no candidates: it dispatches the resumed walk
   ordered before pre-dispatch ([lane_candidate_ids] in [run_agent_turn]), so a
   decision that moved the head would be recorded as a reroute the walk never
   performs. *)
let modality_reroute_candidates ~now ~walk ~deferred_runtime_lane ~first_candidate
    ~remaining_runtimes =
  match deferred_runtime_lane with
  | Some _ -> []
  | None ->
    dedupe_runtimes_preserve_order (first_candidate :: remaining_runtimes)
    |> Runtime_candidate_standing.order
         ~now
         ~policy:(Keeper_walk_order.keeper_walk walk)
         ~quota_scope_of:(fun (runtime : Runtime_instance.t) ->
           Some (Runtime_instance.quota_scope_of_runtime runtime))
         ~candidate_backpressure_of:(fun (runtime : Runtime_instance.t) ->
           Some runtime.Runtime_instance.candidate_backpressure)
    |> List.filter (fun runtime ->
      match Keeper_walk_rest.runtime_path_rest ~now runtime with
      | Keeper_walk_rest.Path_serving -> true
      | Keeper_walk_rest.Path_resting _ -> false)

(* The media walk (every serving lane candidate that takes the media, live ones
   first), then the rest of the lane in its given order as the degrade tail,
   where per-attempt projection turns the image into a reading. A text turn has
   an empty media walk and walks the lane as given.

   The walk leads, not the lane head. When the head takes the media itself,
   [decide_modality_reroute_for_runtime_candidates] answers [No_reroute_needed]
   on capability alone and never looks at the account, so a head exhausted by a
   402/429 would stay in front of a live capable candidate. A reroute target is
   the walk's head for the same reason. *)
let attempt_runtimes_for_turn ~media_walk ~lane =
  dedupe_runtimes_preserve_order (media_walk @ lane)

let lane_modality_reroute_decision ~checkpoint_messages ~initial_messages
    ~goal_blocks ~first_candidate ~candidates =
  Runtime_agent.decide_modality_reroute_for_runtime_candidates
    ~assigned:first_candidate
    ~candidates
    ~checkpoint_messages
    ~initial_messages
    goal_blocks

(* The WARN names the lane head the image turn does not start from and the lane
   candidate it starts from, then the assignment. *)
let log_modality_reroute ~keeper_name ~assignment_id ~first_candidate_id = function
  | Runtime_agent.No_reroute_needed | Runtime_agent.No_capable_runtime _ -> ()
  | Runtime_agent.Reroute { target; reason } ->
    Log.Keeper.warn
      "%s: RFC-0265 modality reroute %s -> %s (assignment %s: %s)"
      keeper_name
      first_candidate_id
      target.Runtime_instance.id
      assignment_id
      reason
