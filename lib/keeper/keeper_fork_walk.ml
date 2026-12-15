module Walk = Keeper_isolated_walk
module Fork = Keeper_fork
let ( let* ) = Result.bind

let prompt (input : Fork.input) =
  let* template = match input.source with
    | Thought _ -> Ok Prompt_names.keeper_fork
    | Panel _ -> Ok Prompt_names.keeper_fork_panel
    | Panel_delivery _ -> Error "no question has been captured" in
  let* guidance = Prompt_registry.render_prompt_template template [] in
  match String.trim input.persona with
  | "" -> Ok guidance
  | persona -> Ok (String.concat "\n\n" ["<persona>\n" ^ persona ^ "\n</persona>"; guidance])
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

let execute ~workspace ~recheck ~system_prompt (input : Fork.input) =
  let goal = Yojson.Safe.to_string (`Assoc
    ["subject", `String input.subject; "context", `String input.context]) in
  let* named =
    Keeper_turn_driver.run_fork ~workspace ~recheck ~owner:input.keeper ~runtime_id:input.route
      ~system_prompt ~goal
    |> Result.map_error (fun error ->
      (* Error details can quote the private prompt or a raw provider body. *)
      if Keeper_context_overflow.is_size_refusal error then "fork snapshot exceeds the lane's context"
      else "fork model request failed (" ^ Agent_core.Error.(category_label (category error)) ^ ")")
  in
  answer named
;;

let run ~base_path ~config_dir ~recheck input =
  let* system_prompt = prompt input in
  let* base = Walk.base (Forks {base_path}) ~walk_id:(Fork.id input) in
  let use workspace =
    let* () = recheck () in
    execute ~workspace ~recheck ~system_prompt input
  in
  let* outcome, cleanup = Walk.with_workspace ~config_dir Fork base use
    |> Result.map_error (function
      | Walk.Not_created (_, detail) -> detail
      | Unresolved error -> Walk.removal_error_to_string error) in
  let* () = cleanup |> Result.map_error Walk.cleanup_failure_to_string in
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
