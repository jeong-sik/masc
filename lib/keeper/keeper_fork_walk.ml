module Walk = Keeper_isolated_walk
module Fork = Keeper_fork
let ( let* ) = Result.bind

let prompt (input : Fork.input) =
  let template = match input.source with
    | Thought _ -> Prompt_names.keeper_fork
    | Panel _ -> Prompt_names.keeper_fork_panel in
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

let execute ~base_path ~keeper_name ~system_prompt (input : Fork.input) =
  let goal = Yojson.Safe.to_string (`Assoc
    ["subject", `String input.subject; "context", `String input.context]) in
  let* named =
    Eio.Switch.run ~name:"keeper-fork" (fun sw ->
      Keeper_turn_driver.run_named
        ~runtime_id:input.route ~keeper_name
        ~walk_owner:(Keeper_turn_driver.Fork_walk {keeper_name=input.keeper})
        ~base_path ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
        ~goal ~input_source:Keeper_request_source.(Sessionless Fork_snapshot)
        ~system_prompt ~masc_enabled:false ~agent_core_tools:[]
        ~required_native_posture:Runtime_native_tools.Native_none
        ~initial_messages:[] ~raw_trace:None ~sw ())
    |> Result.map_error (fun error ->
      (* Error details can quote the private prompt or a raw provider body. *)
      if Keeper_context_overflow.is_size_refusal error then "fork snapshot exceeds the lane's context"
      else "fork model request failed (" ^ Agent_core.Error.(category_label (category error)) ^ ")")
  in
  answer named
;;

let run ~base_path ~config_dir input =
  let* system_prompt = prompt input in
  let* workspace = Walk.base (Forks {base_path}) ~walk_id:(Fork.id input) in
  let* () = Walk.make_walk_base workspace |> Result.map_error snd in
  let* resolved = Walk.resolve_walk_base workspace |> Result.map_error Walk.removal_error_to_string in
  let keeper_name = Walk.throwaway_keeper_name Fork workspace in
  let cleanup () = Walk.clean_up ~config_dir ~keeper_name resolved in
  match execute ~base_path:(Walk.canonical_walk_base resolved) ~keeper_name ~system_prompt input with
  | outcome ->
    let* () = cleanup () |> Result.map_error Walk.cleanup_failure_to_string in
    outcome
  | exception exn ->
    let bt = Printexc.get_raw_backtrace () in
    (match cleanup () with
     | Ok () -> ()
     | Error failure ->
       Log.Keeper.error ~keeper_name:input.keeper "fork cleanup: %s"
         (Walk.cleanup_failure_to_string failure)
     | exception error -> Log.Keeper.error "fork cleanup raised: %s" (Printexc.to_string error));
    Printexc.raise_with_backtrace exn bt
;;

let sweep ~base_path ~config_dir =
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
