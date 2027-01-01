(** Runtime adapter for the tool-free working-context Librarian pass. *)

module Exact_output = Agent_core.Exact_output
module Failure_evidence = Keeper_exact_walk_failure

let exact_lane_id = Keeper_librarian_walk.lane_id

let input_trace_id (inp : Keeper_librarian.input) = Ids.Turn_ref.trace_id inp.turn_ref

let message role text =
  Llm_provider.Types.make_message ~role [ Llm_provider.Types.Text text ]
;;

type served_slot = Keeper_librarian_walk.served_slot =
  | Api_slot of string
  | Cli_slot of string

let served_slot_id = Keeper_librarian_walk.served_slot_id

type extraction_error =
  | Prompt_render_failed of string
  | Lane_failed of Keeper_librarian_walk.error

type failure_kind =
  | Prompt_render_failure
  | Execution_clock_unavailable
  | Exact_setup_failure
  | Exact_execution_failure
  | Domain_output_invalid
  | Runtime_context_unavailable
  | Lane_cancelled
  | Unhandled_exception

let failure_kind_to_string = function
  | Prompt_render_failure -> "prompt_render_failure"
  | Execution_clock_unavailable -> "execution_clock_unavailable"
  | Exact_setup_failure -> "exact_setup_failure"
  | Exact_execution_failure -> "exact_execution_failure"
  | Domain_output_invalid -> "domain_output_invalid"
  | Runtime_context_unavailable -> "runtime_context_unavailable"
  | Lane_cancelled -> "lane_cancelled"
  | Unhandled_exception -> "unhandled_exception"
;;

(* A walk that ended on masc's own failure reads as an execution failure. An
   exhausted walk reads as a domain failure when some slot's answer was
   rejected, whatever else failed beside it. *)
let extraction_error_kind : extraction_error -> failure_kind = function
  | Prompt_render_failed _ -> Prompt_render_failure
  | Lane_failed (Setup_failed _) -> Exact_setup_failure
  | Lane_failed (Unanswered unanswered) ->
    if Keeper_librarian_walk.answer_rejected unanswered
    then Domain_output_invalid
    else Exact_execution_failure
;;

let extraction_error_to_string = function
  | Prompt_render_failed detail -> detail
  | Lane_failed error -> Keeper_librarian_walk.error_to_string error
;;

let extraction_failure_evidence = function
  | Lane_failed error -> Keeper_librarian_walk.evidence error
  | Prompt_render_failed _ -> Failure_evidence.empty
;;

let lane_unresolved error =
  Lane_failed (Keeper_librarian_walk.Setup_failed (Lane_unresolved error))
;;

let extraction_error_slot = function
  | Lane_failed error -> Keeper_librarian_walk.selected_slot error
  | Prompt_render_failed _ -> None
;;

let render_prompt key variables =
  match Prompt_registry.render_prompt_template key variables with
  | Ok text ->
    let text = String.trim text in
    if String.equal text ""
    then Error (Printf.sprintf "%s rendered empty prompt" key)
    else Ok text
  | Error message -> Error (Printf.sprintf "%s: %s" key message)
;;

let working_contexts_rule_variable = "working_contexts_rule"

let with_working_contexts_rule variables =
  Result.map
    (fun rule -> (working_contexts_rule_variable, rule) :: variables)
    (render_prompt Prompt_names.librarian_working_contexts_rule [])
;;

type librarian_prompt_material =
  { resolution : Prompt_registry.prompt_resolution
  ; rendered : string
  }

let resolve_working_context_prompt (inp : Keeper_librarian.input) =
  let base_variables = Keeper_librarian.working_context_prompt_variables inp in
  match with_working_contexts_rule base_variables with
  | Error detail -> base_variables, Error detail
  | Ok variables ->
    let material =
      match
        Prompt_registry.resolve_and_render_prompt_template
          Prompt_names.librarian_working_context
          variables
      with
      | Error detail ->
        Error (Printf.sprintf "%s: %s" Prompt_names.librarian_working_context detail)
      | Ok (resolution, text) ->
        let rendered = String.trim text in
        if String.equal rendered ""
        then
          Error (Printf.sprintf "%s rendered empty prompt" Prompt_names.librarian_working_context)
        else Ok { resolution; rendered }
    in
    variables, material
;;

let working_context_messages (inp : Keeper_librarian.input) =
  Result.map
    (fun material -> [ message Agent_core.Types.User material.rendered ])
    (snd (resolve_working_context_prompt inp))
;;

let working_context_requirement =
  Exact_output.make_output_requirement
    ~schema:Keeper_structured_output_schema.librarian_working_context_output_schema
    ~minimum_guarantee:Exact_output.Json_syntax
;;

let execute_working_context_classified
      ?cli_runner
      ~clock
      ~net
      ~base_path
      ~keeper_id
      ~(selected_input : Keeper_librarian.input)
      ~messages
      ()
  =
  let open Result.Syntax in
  let* resolved =
    Keeper_librarian_walk.resolve () |> Result.map_error lane_unresolved
  in
  Keeper_librarian_walk.execute
    ~resolved
    ~requirement:working_context_requirement
    ~validate:(Keeper_librarian.working_contexts_of_json_result selected_input)
    ?cli_runner
    ~clock
    ~net
    ~base_path
    ~keeper_id
    ~messages
    ()
  |> Result.map_error (fun error -> Lane_failed error)
;;

let record_failure_io ~keepers_dir ~keeper_id ~trace_id ~kind ~detail =
  let snapshot_absent =
    match Keeper_memory_os_current.read_for_keepers_dir ~keepers_dir ~keeper_id with
    | Ok (Some _) -> false
    | Ok None | Error _ -> true
  in
  let message =
    Printf.sprintf
      "%s kind=%s trace_id=%s current_snapshot=%s"
      detail
      (failure_kind_to_string kind)
      trace_id
      (if snapshot_absent then "absent" else "present")
  in
  match kind with
  | Lane_cancelled ->
    (* A cancelled pass is a stop, not a failure: its sources stay pending and
       the next pass reads them. *)
    Log.Keeper.info ~keeper_name:keeper_id "%s" message
  | Prompt_render_failure
  | Execution_clock_unavailable
  | Exact_setup_failure
  | Exact_execution_failure
  | Domain_output_invalid
  | Runtime_context_unavailable
  | Unhandled_exception ->
    if snapshot_absent
    then Log.Keeper.error ~keeper_name:keeper_id "%s" message
    else Log.Keeper.warn ~keeper_name:keeper_id "%s" message
;;

let record_failure ~keepers_dir ~keeper_id ~trace_id ~kind ~detail =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    record_failure_io ~keepers_dir ~keeper_id ~trace_id ~kind ~detail)
;;

let prompt_material_payload ~key = function
  | Ok ({ resolution; rendered } : librarian_prompt_material) ->
    `Assoc
      [ "key", `String key
      ; "source", `String (Prompt_registry.prompt_source_to_string resolution.source)
      ; ( "file_path"
        , match resolution.file_path with
          | None -> `Null
          | Some path -> `String path )
      ; "effective_template", `String resolution.effective
      ; "rendered_bytes", `Int (String.length rendered)
      ; "rendered_sha256", `String (Agent_core_sha256.hex rendered)
      ]
  | Error _detail -> `Assoc [ "key", `String key ]
;;

let exact_input_payload
      (inp : Keeper_librarian.input)
      ~prompt_key
      ~(prompt_variables : (string * string) list)
      (prompt_material : (librarian_prompt_material, string) result)
  =
  `Assoc
    [ "turn_ref", Ids.Turn_ref.to_yojson inp.turn_ref
    ; "goal_context", Keeper_librarian.goal_context_to_json inp.goal_context
    ; "keeper_instructions", `String inp.keeper_instructions
    ; "prompt", prompt_material_payload ~key:prompt_key prompt_material
    ; ( "rendered_prompt_variables"
      , `Assoc (List.map (fun (name, value) -> name, `String value) prompt_variables) )
    ]
;;

type context_write =
  | Not_attempted
  | Withheld
  | Outcome_unconfirmed
  | Committed of Keeper_librarian_context.version
  | Write_failed of string

let context_write_json = function
  | Not_attempted -> `Assoc [ "status", `String "not_attempted" ]
  | Withheld -> `Assoc [ "status", `String "withheld" ]
  | Outcome_unconfirmed -> `Assoc [ "status", `String "outcome_unconfirmed" ]
  | Committed (generation, revision) ->
    `Assoc
      [ "status", `String "committed"
      ; "generation", `String generation
      ; "revision", `Int revision
      ]
  | Write_failed detail -> `Assoc [ "status", `String "failed"; "detail", `String detail ]
;;

let run_best_effort
      ?(on_cli_input_limit = fun _ -> ())
      ?(on_context_committed = fun _ -> ())
      ?cli_runner
      ~base_path
      ~keepers_dir
      ~keeper_id
      (inp : Keeper_librarian.input)
  =
  let trace_id = input_trace_id inp in
  try
    match Eio_context.get_net_opt (), Eio_context.get_clock_opt () with
    | Some net, Some clock ->
      let acquired = Keeper_librarian_walk.resolve () in
      (match acquired with
       | Error (Keeper_librarian_walk.Exact_lane_unavailable (Exact_lane_off _)) ->
         let detail = "Librarian is off; pending input remains unconsumed" in
         Log.Keeper.info ~keeper_name:keeper_id "%s" detail
       | Ok _
       | Error
           ( Keeper_librarian_walk.Exact_registry_unavailable _
           | Keeper_librarian_walk.Exact_lane_unavailable
               (Exact_lane_unconfigured _ | No_admitted_lane_slots _) ) ->
         let registry = Exact_lane_run_registry.global () in
         let run_id = Random_id.prefixed ~prefix:"librarian-exact-" ~bytes:16 in
         let started_at = Time_compat.now () in
         let started_at_monotonic = Eio.Time.now clock in
         (* The whole working context is printed into the prompt, and the prompt is
            hashed for the run's record: one job on a worker. *)
         let prompt_material, actual_input =
           Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
             let prompt_variables, prompt_material = resolve_working_context_prompt inp in
             ( prompt_material
             , exact_input_payload
                 inp
                 ~prompt_key:Prompt_names.librarian_working_context
                 ~prompt_variables
                 prompt_material ))
         in
         Exact_lane_run_registry.register_running
           registry
           ~run_id
           ~lane:Exact_lane_run_registry.Librarian
           ~actor:keeper_id
           ~started_at
           ~input:
             (Exact_lane_run_registry.Exact_input
                (`Assoc
                   [ "actual_input", actual_input
                   ; "message_count", `Int 0
                   ; "current_fact_count", `Int 0
                   ]));
         let observed_context_review = ref None in
         let context_write = ref Not_attempted in
         let observed_usage = ref None in
         let slot_capture =
           Exact_lane_slot_capture.create ~owner:(Runtime_schema.Builtin Standalone_lane.Librarian) ()
         in
         let complete ?selected_slot ?usage outcome output =
           let context =
             match !observed_context_review, !context_write with
             | ( Some review
               , ((Not_attempted | Withheld | Outcome_unconfirmed | Committed _ | Write_failed _) as
                  write) ) ->
               [ "context_write", context_write_json write
               ; "context_review", Keeper_librarian_context_review.observation_to_yojson review
               ]
             | ( None
               , (Not_attempted | Withheld | Outcome_unconfirmed | Committed _ | Write_failed _) ) ->
               []
           in
           let output =
             match context, output with
             | [], _ -> output
             | context, `Assoc fields -> `Assoc (context @ fields)
             | _ :: _, _ -> output
           in
           let elapsed_s = Eio.Time.now clock -. started_at_monotonic in
           match
             Exact_lane_run_registry.mark_completed
               registry
               ~run_id
               ~outcome
               ~elapsed_s
               ~selected_slot
               ?usage
               ?slot_observations:(Exact_lane_slot_capture.observations slot_capture)
               ~output
               ()
           with
           | Ok () -> ()
           | Error error ->
             Log.Keeper.error
               ~keeper_name:keeper_id
               "librarian exact-run observation completion failed run_id=%s: %s"
               run_id
               (Exact_lane_run_registry.completion_error_to_string error)
         in
         let retire selected_slot =
           (* Keep dispatched calls, usage, and any review receipt. Only
              the successor may settle the newly captured inputs. *)
           let publication =
             match !context_write with
             | Committed _ -> [ "context_publication", `String "withdrawn" ]
             | Not_attempted | Withheld | Outcome_unconfirmed | Write_failed _ -> []
           in
           complete
             ?selected_slot
             ?usage:!observed_usage
             Exact_lane_run_registry.Cancelled
             (`Assoc (("reason", `String "sources_departed") :: publication));
           Eio.Fiber.check ()
         in
         (try
            let result =
              let open Result.Syntax in
              let* resolved = Result.map_error lane_unresolved acquired in
              let* prompt =
                prompt_material
                |> Result.map (fun material -> material.rendered)
                |> Result.map_error (fun detail -> Prompt_render_failed detail)
              in
              let replacement =
                match inp.working_context.sources, inp.working_context.unavailable with
                | [], _ | _ :: _, _ :: _ -> None
                | _ :: _, [] ->
                  Some (Keeper_memory_lane.watch_latest ~base_path ~keeper_name:keeper_id
                    ~obsolete:(fun () ->
                      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                        Keeper_librarian_context_io.sources_departed
                          ~base_path ~keeper_name:keeper_id inp.working_context)))
              in
              let* (proposed, exact_output), served_slot =
                Exact_lane_slot_capture.with_capture slot_capture (fun () ->
                  Keeper_librarian_walk.execute
                    ?replacement
                    ~resolved
                    ~requirement:working_context_requirement
                    ~validate:(Keeper_librarian.working_contexts_of_json_result inp)
                    ?cli_runner
                    ~clock
                    ~net
                    ~base_path
                    ~keeper_id
                    ~messages:[ message Agent_core.Types.User prompt ]
                    ~usage_observer:(fun usage -> observed_usage := usage)
                    ()
                  |> Result.map_error (fun error -> Lane_failed error))
              in
              let selected_slot = served_slot_id served_slot in
              let finished = Ok (`Finished (exact_output, selected_slot)) in
              let retired = Ok (`Retired selected_slot) in
              let withdrawal =
                Option.map
                  (fun (watch : Keeper_memory_lane.replacement) ->
                    { System_one_order.requested = watch.superseded; await = watch.await })
                  replacement
              in
              let departed () =
                Option.exists (fun job -> job.System_one_order.requested ()) withdrawal
              in
              let module Review = Keeper_librarian_context_review in
              let disposition =
                if departed () then Review.Withdrawn
                else
                  Review.run
                    ?withdrawal
                    ~observe:(fun observation -> observed_context_review := Some observation)
                    ~clock
                    ~keeper_id
                    ~input:inp.working_context
                    ~proposed
                    ()
                  |> Review.withholding_kind
              in
              (match disposition with
               | Withdrawn -> retired
               | (Needs_revision | Review_failed _) when departed () -> retired
               | Needs_revision ->
                 context_write := Withheld;
                 Log.Keeper.info
                   ~keeper_name:keeper_id
                   "working context withheld by review: pockets=%d"
                   (List.length proposed);
                 finished
               | Review_failed reason ->
                 context_write := Withheld;
                 Log.Keeper.warn
                   ~keeper_name:keeper_id
                   "working context withheld fail-closed (%s): pockets=%d"
                   reason
                   (List.length proposed);
                 finished
               | Not_withheld ->
                 let confirm () = not (departed ()) in
                 context_write := Outcome_unconfirmed;
                 (try
                    match
                      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                        Keeper_librarian_context.commit_if
                          ~confirm
                          ~keepers_dir
                          ~keeper_id
                          ~expected_version:
                            (Option.map Keeper_librarian_context.version inp.working_context.previous)
                          ?execution_basis:inp.working_context.execution_basis
                          ?observed_sources:
                            (if inp.working_context.unavailable = []
                             then Some inp.working_context.sources
                             else None)
                          ~sources:
                            (let references =
                               List.concat_map
                                 (fun (p : Keeper_librarian_context.pocket) -> p.sources)
                                 proposed
                             in
                             List.filter
                               (fun (s : Keeper_librarian_context.source) ->
                                  List.mem s.reference references)
                               inp.working_context.sources)
                          proposed)
                    with
                    | Ok None ->
                      context_write := Not_attempted;
                      retired
                    | Ok (Some working) ->
                      context_write := Committed (Keeper_librarian_context.version working);
                      on_context_committed (Keeper_librarian_context.version working);
                      (match
                         Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                           Keeper_librarian_context_recall.publish_classified
                             ~confirm
                             ~base_path
                             ~keepers_dir
                             ~keeper_name:keeper_id
                             working)
                       with
                       | Keeper_librarian_context_recall.Published -> finished
                       | Keeper_librarian_context_recall.Publication_withdrawn -> retired
                       | Keeper_librarian_context_recall.Withheld_no_readable_pocket { warn = false } ->
                         Log.Keeper.debug
                           ~keeper_name:keeper_id
                           "working context reference publication skipped (withheld by readership)";
                         finished
                       | Keeper_librarian_context_recall.Withheld_no_readable_pocket { warn = true } ->
                         Log.Keeper.warn
                           ~keeper_name:keeper_id
                           "working context reference publication withheld (authority/integrity failure)";
                         finished
                       | Keeper_librarian_context_recall.Publish_failed detail ->
                         Log.Keeper.warn
                           ~keeper_name:keeper_id
                           "working context reference publication failed: %s"
                           detail;
                         finished)
                    | Error detail ->
                      context_write := Write_failed detail;
                      Log.Keeper.warn
                        ~keeper_name:keeper_id
                        "working context not committed; original intake continues: %s"
                        detail;
                      finished
                  with
                  | Eio.Cancel.Cancelled _ as exn -> raise exn
                  | exn ->
                    Log.Keeper.warn
                      ~keeper_name:keeper_id
                      "working context commit failed independently of memory: %s"
                      (Printexc.to_string exn);
                    finished))
            in
            match result with
            | Ok (`Retired selected_slot) -> retire (Some selected_slot)
            | Ok (`Finished (exact_output, selected_slot)) ->
              complete
                ~selected_slot
                ?usage:!observed_usage
                Exact_lane_run_registry.Succeeded
                (`Assoc
                   [ "memory_write", `String "skipped_context_only"
                   ; "exact_output", exact_output
                   ]);
              Eio.Fiber.check ()
            | Error (Lane_failed error) when Keeper_librarian_walk.withdrawn error ->
              retire (Keeper_librarian_walk.selected_slot error)
            | Error ((Lane_failed _ | Prompt_render_failed _) as error) ->
              let evidence = extraction_failure_evidence error in
              Option.iter on_cli_input_limit evidence.measured_cli_capacity;
              let detail = extraction_error_to_string error in
              complete
                ?selected_slot:(extraction_error_slot error)
                (Exact_lane_run_registry.Failed { code = "librarian_failed"; detail })
                (`Assoc []);
              Otel_metric_store.inc_counter
                Keeper_metrics.(to_string MemoryOsLibrarianFailures)
                ~labels:[ "keeper", keeper_id; "site", "memory_os_librarian" ]
                ();
              Keeper_memory_health_input.written Health_only ~keepers_dir ~keeper_id;
              record_failure
                ~keepers_dir
                ~keeper_id
                ~trace_id
                ~kind:(extraction_error_kind error)
                ~detail:(Printf.sprintf "memory os librarian lane=%s: %s" exact_lane_id detail);
              Eio.Fiber.check ()
          with
          | Eio.Cancel.Cancelled _ as exn ->
            Eio.Cancel.protect (fun () ->
              let run_completed =
                List.exists
                  (fun (run : Exact_lane_run_registry.run) ->
                     String.equal run.run_id run_id
                     &&
                     match run.status with
                     | Exact_lane_run_registry.Completed _ -> true
                     | Running | Completion_persistence_failed _ -> false)
                  (Exact_lane_run_registry.list_runs registry)
              in
              if not run_completed then complete Exact_lane_run_registry.Cancelled (`Assoc []);
              Systhread_host.run ~label:"librarian-cancellation-journal" (fun () ->
                record_failure_io
                  ~keepers_dir
                  ~keeper_id
                  ~trace_id
                  ~kind:Lane_cancelled
                  ~detail:(Printf.sprintf "memory os librarian cancelled lane=%s" exact_lane_id)));
            raise exn
          | exn ->
            complete
              (Exact_lane_run_registry.Failed
                 { code = "librarian_raised"; detail = "Librarian raised: " ^ Printexc.to_string exn })
              (`Assoc []);
            raise exn))
    | _ ->
      let detail =
        Printf.sprintf
          "memory os librarian skipped: Eio net/clock context unavailable lane=%s"
          exact_lane_id
      in
      record_failure
        ~keepers_dir
        ~keeper_id
        ~trace_id
        ~kind:Runtime_context_unavailable
        ~detail
  with
  | Eio.Cancel.Cancelled _ as error -> raise error
  | exn ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string MemoryOsLibrarianFailures)
      ~labels:[ "keeper", keeper_id; "site", "memory_os_librarian" ]
      ();
    Keeper_memory_health_input.written Health_only ~keepers_dir ~keeper_id;
    record_failure
      ~keepers_dir
      ~keeper_id
      ~trace_id
      ~kind:Unhandled_exception
      ~detail:
        (Printf.sprintf
           "memory os librarian lane=%s: %s"
           exact_lane_id
           (Printexc.to_string exn))
;;

module For_testing = struct
  let cause_input_refusals cause = (Failure_evidence.of_cause cause).provider_input_refusals

  type classified_error = extraction_error

  let classified_error_detail = extraction_error_to_string
  let classified_error_kind = extraction_error_kind
  let classified_error_evidence = extraction_failure_evidence

  let classified_error_passed = function
    | Prompt_render_failed (_ : string) -> []
    | Lane_failed error -> Keeper_librarian_walk.passed error
  ;;

  let classified_error_slot = extraction_error_slot

  let classified_error_dispatch = function
    | Prompt_render_failed (_ : string) -> Agent_core.Exact_output.No_generation_dispatch
    | Lane_failed error -> Keeper_librarian_walk.generation_dispatch error
  ;;
  let execute_working_context_classified = execute_working_context_classified
end
