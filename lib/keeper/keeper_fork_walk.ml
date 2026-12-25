module Walk = Keeper_isolated_walk
module Fork = Keeper_fork
module Runner = Keeper_fork_runner
let ( let* ) = Result.bind

let prompt (input : Fork.input) =
  let* template = match input.source with
    | Dialogue _ -> Ok Prompt_names.keeper_fork_channel
    | Thought _ -> Ok Prompt_names.keeper_fork
    | Panel _ -> Ok Prompt_names.keeper_fork_panel
    | Panel_delivery _ -> Error "no question has been captured" in
  let* guidance = Prompt_registry.render_prompt_template template [] in
  match String.trim input.persona with
  | "" -> Ok guidance
  | persona -> Ok (String.concat "\n\n" ["<persona>\n" ^ persona ^ "\n</persona>"; guidance])
;;

(* A channel message makes sense only after what was said before it. *)
let goal ~base_path (input : Fork.input) =
  let request = ["subject", `String input.subject; "context", `String input.context] in
  let* conversation = match input.source with
    | Dialogue d ->
      let* trace_id = Keeper_id.Trace_id.of_string input.trace in
      let* earlier =
        Keeper_fork_conversation.earlier ~base_path ~keeper:input.keeper ~trace_id d.address in
      Ok ["conversation", `List earlier]
    | Thought _ | Panel _ | Panel_delivery _ -> Ok [] in
  Ok (Yojson.Safe.to_string (`Assoc (request @ conversation)))
;;

let answer (named : Keeper_turn_driver.named_run_result) =
  let run = named.run_result in
  let response = run.response in
  match run.stop_reason with
  | Yielded_to_durable_stimulus _ | Rolled_over _ | InputRequired _ ->
    Error "fork did not finish its model request"
  | Completed _ ->
    match response.stop_reason with
    | EndTurn | StopSequence ->
      let text = String.trim (Agent_core.Types.visible_text_of_response response) in
      if text = "" || response.unreadable_tool_uses <> [] then Error "no complete visible fork answer"
      else
        let input_tokens, output_tokens = match response.usage with
          | None -> None, None
          | Some usage -> Some usage.input_tokens, Some usage.output_tokens in
        Ok Fork.{text; runtime=named.selected_runtime_id; input_tokens; output_tokens}
    | StopToolUse | MaxTokens | Refusal | ContentFilter | RepetitionTruncation
    | PauseTurn | Compaction | ContextWindowExceeded | UnmatchedToolCalls | Unknown _ ->
      Error "provider stopped before a complete fork answer"
;;

let reject result = Result.map_error (fun detail -> Runner.Rejected detail) result

let execute ~workspace ~recheck ~system_prompt ~goal (input : Fork.input) =
  (* The provider driver has a general error type. Retain a structured
     admission decision only when our check actually stopped that attempt.
     Failures during workspace cleanup remain permanent. *)
  let blocked = ref None in
  let snapshot () = Runtime.keeper_dispatch_snapshot ~keeper_name:input.keeper in
  let original = snapshot () in
  let authorized () =
    (* The lane name can stay the same while an account, endpoint or
       candidate changes. Read the original owner's published assignment
       after the yielding checks. An unrelated edit keeps the same cells. *)
    let* () = recheck () in
    let revision = Runtime.catalogue_revision () in
    if Runtime.same_keeper_dispatch original (snapshot ())
       && revision = Runtime.catalogue_revision ()
    then Ok () else Error Runner.Revalidate_before_model in
  let check () =
    match authorized () with
    | Ok () -> Ok ()
    | Error why ->
      blocked := Some why;
      Error "fork model admission denied" in
  let result = Keeper_turn_driver.run_fork ~workspace ~recheck:check
      ~owner:input.keeper ~runtime_id:input.route ~system_prompt ~goal in
  match !blocked,result with
  | Some why,_ -> Error why
  | None,Ok named -> reject (answer named)
  | None,Error error ->
    (* Error details can quote the private prompt or a raw provider body. *)
    let detail =
      if Keeper_context_overflow.is_size_refusal error then "fork snapshot exceeds the lane's context"
      else "fork model request failed (" ^ Agent_core.Error.(category_label (category error)) ^ ")" in
    Error (Runner.Rejected detail)
;;

let run ~base_path ~config_dir ~recheck input =
  (* The room's earlier conversation is read, decoded and written into the goal:
     one job on a worker. *)
  let* system_prompt, goal = reject (Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
    let* system_prompt = prompt input in
    let* goal = goal ~base_path input in
    Ok (system_prompt, goal))) in
  let* base = reject (Walk.base (Forks {base_path}) ~walk_id:(Fork.id input)) in
  let use workspace =
    let* () = recheck () in
    execute ~workspace ~recheck ~system_prompt ~goal input
  in
  let* outcome, cleanup = Walk.with_workspace ~config_dir Fork base use
    |> Result.map_error (function
      | Walk.Not_created (_, detail) -> Runner.Rejected detail
      | Unresolved error -> Runner.Rejected (Walk.removal_error_to_string error)) in
  let* () = reject (cleanup |> Result.map_error Walk.cleanup_failure_to_string) in
  outcome
;;

module For_testing = struct
  let run = run
end

let run ~base_path ~recheck input =
  run ~base_path ~config_dir:(Env_config_core.masc_config_dir_opt ()) ~recheck input
;;

let sweep ~base_path =
  let config_dir = Env_config_core.masc_config_dir_opt () in
  let* leftovers = Walk.leftover_walk_bases (Forks {base_path}) in
  let remove base =
    let* resolved = Walk.resolve_walk_base base |> Result.map_error Walk.removal_error_to_string in
    Walk.remove_walk_files ~config_dir resolved |> Result.map_error Walk.cleanup_failure_to_string
  in
  let failure base = match remove base with Ok () -> None | Error why -> Some why in
  match List.filter_map failure leftovers with
  | [] -> Ok ()
  | errors -> Error (String.concat "\n" errors)
;;
