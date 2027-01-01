module Access = Runtime_account_access
module Exact = Agent_core.Exact_output
module Fact = Keeper_memory_os_types
module Index = Keeper_memory_search_index
module Observation = Keeper_memory_observation
module Registry = Runtime_exact_output_registry
module Shape = Argument_shape
module Slots = Exact_lane_slots
module Usage = Memory_lane_usage
module Walk = Exact_lane_walk
open Result.Syntax

type refusal =
  | Access_denied
  | Snapshot_changed
  | Order_unavailable
  | Order_busy
  | Instructions_unavailable
  | Expansion_failed
  | Ranking_failed
  | Judgment_failed

let refusal_kind = function
  | Access_denied -> "memory_question_access_denied"
  | Snapshot_changed -> "memory_question_snapshot_unconfirmed"
  | Order_unavailable -> "memory_question_order_unavailable"
  | Order_busy -> "memory_question_order_busy"
  | Instructions_unavailable -> "memory_question_instructions_unavailable"
  | Expansion_failed -> "memory_question_expansion_failed"
  | Ranking_failed -> "memory_question_ranking_failed"
  | Judgment_failed -> "memory_question_judgment_failed"
;;

let refusal_text = function
  | Access_denied -> "The Keeper cannot use a host account for this question."
  | Snapshot_changed -> "The writer cannot confirm the same Memory snapshot."
  | Order_unavailable -> "The Keeper's model order is unavailable or changed."
  | Order_busy -> "No model seat was free for a question inside this turn."
  | Instructions_unavailable -> "Memory question instructions are unavailable."
  | Expansion_failed -> "No model returned a usable search plan."
  | Ranking_failed -> "The memory index could not rank the searches."
  | Judgment_failed -> "No model returned a valid evidence judgment."
;;

type candidate = { fact : Fact.fact; query_rank : int option }

type judgment =
  | Supported of candidate * candidate list
  | Refuted of candidate * candidate list
  | Conflicting of candidate * candidate * candidate list
  | Insufficient
  | No_candidates

type answer =
  { judgment : judgment
  ; searches : int
  ; considered : int
  ; more_hits : bool
  }

let page ~limit answer =
  let verdict, evidence = match answer.judgment with
    | Supported (x, xs) -> "supported", x :: xs
    | Refuted (x, xs) -> "refuted", x :: xs
    | Conflicting (x, y, xs) -> "conflicting", x :: y :: xs
    | Insufficient -> "insufficient", []
    | No_candidates -> "no_candidates", []
  in
  let shown = List.take limit evidence in
  let rank hit = match hit.query_rank with Some i -> `Int i | None -> `Null in
  List.map (fun hit -> hit.fact) shown,
  [ "truncated", `Bool (List.compare_lengths shown evidence < 0)
  ; "judgment", `Assoc
      [ "store", `String Keeper_memory_os_fact_version.store_wire_name
      ; "verdict", `String verdict
      ; "search_count", `Int answer.searches
      ; "considered_count", `Int answer.considered
      ; "more_hits", `Bool answer.more_hits
      ; "selected_count", `Int (List.length evidence)
      ; "query_ranks", `List (List.map rank shown)
      ]
  ]
  @ (match answer.judgment with
     | Insufficient | No_candidates ->
       [ "guidance", `String
           "These ordinary current candidates did not answer the question. This does not establish \
            absence. Omit question to search by words, including files or a historical scope." ]
     | Supported _ | Refuted _ | Conflicting _ -> [])
;;

(* Every probe contributes its own full page before the caller's result
   limit. BM25 scores for different expressions are not comparable. Give
   the reader each identity once, in store order, without ranks or probes. *)
let candidates ~queries facts =
  let* rankings =
    Index.rank_many ~queries (List.map (fun (f : Fact.fact) -> f.claim) facts)
    |> Result.map_error (fun _ -> Ranking_failed)
  in
  let depth = Keeper_memory_search_request.max_results in
  let more = List.exists (fun hits -> List.compare_length_with hits depth > 0) rankings in
  let positions = Hashtbl.create depth in
  List.iteri (fun probe hits ->
    List.iteri (fun i (row, _) ->
      if not (Hashtbl.mem positions row) then
        Hashtbl.add positions row (if probe = 0 then Some (i + 1) else None))
      (List.take depth hits)) rankings;
  let seen = Hashtbl.create (Hashtbl.length positions) in
  let take row fact =
    Option.bind (Hashtbl.find_opt positions row) (fun query_rank ->
      let id = Fact.memory_id fact in
      if Hashtbl.mem seen id then None
      else (Hashtbl.add seen id (); Some { fact; query_rank }))
  in
  Ok (List.filter_map Fun.id (List.mapi take facts) |> Array.of_list, more)
;;

let evidence_shape rows =
  let open Shape in
  let verdict =
    one_of
      [ "supported", `Supported; "refuted", `Refuted
      ; "conflicting", `Conflicting; "insufficient", `Insufficient ]
  in
  let last = Array.length rows in
  let sources =
    many ~most:last (whole ~least:1 ~most:last) |> marked ("uniqueItems", `Bool true)
  in
  closed
    (let+ verdict = need "verdict" verdict
     and+ numbers = need "sources" sources in
     verdict, numbers)
  |> checked (fun (verdict, numbers) ->
    if List.compare_lengths (List.sort_uniq Int.compare numbers) numbers <> 0
    then Error "repeats a source"
    else
      match verdict, List.map (fun n -> rows.(n - 1)) numbers with
      | `Supported, x :: xs -> Ok (Supported (x, xs))
      | `Refuted, x :: xs -> Ok (Refuted (x, xs))
      | `Conflicting, x :: y :: xs -> Ok (Conflicting (x, y, xs))
      | `Insufficient, [] -> Ok Insufficient
      | (`Supported | `Refuted), [] | `Conflicting, ([] | [_]) | `Insufficient, _ :: _ ->
        Error "gives inconsistent evidence for the verdict")
;;

let numbered rows =
  let number i { fact; _ } =
    string_of_int (i + 1),
    `Assoc
      [ "text", `String fact.claim
      ; "category", `String (Fact.category_to_string fact.category)
      ; "basis", Fact.basis_to_json fact.basis
      ]
  in
  `Assoc (List.mapi number (Array.to_list rows))
;;

(* A CLI running the parent turn may be holding the last seat of its
   account. Try the steps with free seats and decline instead of queuing
   behind the very turn waiting for this tool. *)
let call ~net ~clock ~base_path ~slots ~check ~operation ~failure ~prompt ~shape input =
  let* system =
    Prompt_registry.render_prompt_template prompt []
    |> Result.map_error (fun _ -> Instructions_unavailable)
  in
  let message = Yojson.Safe.to_string (`Assoc input) in
  let decode json =
    Shape.read shape "answer" json |> Result.map_error (fun _ -> failure)
  in
  let validate_http success =
    match decode (Exact.flow_success_output success).output with
    | Ok value -> Exact.Accept value
    | Error reason -> Exact.Reject_and_advance reason
  in
  let walk () =
    Slots.walk ~net ~clock ~base_dir:base_path ~caller:Standalone_lane.Keeper_work
      ~codex_tools:`None ~await_stop:(fun () -> Order_busy)
      ~messages:[ Llm_provider.Types.system_msg system; Llm_provider.Types.user_msg message ]
      ~requirement:(Exact.make_output_requirement
        ~schema:(Shape.schema shape) ~minimum_guarantee:Exact.Json_syntax)
      ~cli_request:(Some { Slots.system_prompt = system; prompt = message })
      ~before_measurement_dispatch:(fun _ -> check ())
      ~on_measurement_terminal:(fun _ -> Ok ())
      ~before_dispatch:(fun _ -> check ())
      ~before_cli_visit:(fun ~runtime_id:_ -> check ())
      ~validate_http ~validate_cli:decode
      ~on_failed:(fun ~failed:_ -> Ok ())
      ~on_advance:(fun ~failed:_ ~next:_ -> Ok ())
      slots
  in
  match Usage.observe operation walk with
  | Walk.Answered { value = Slots.Http_answered { success; _ }; _ } -> Ok success.accepted
  | Walk.Answered { value = Slots.Cli_answered { accepted; _ }; _ } -> Ok accepted
  | Walk.Exhausted _ -> Error failure
  | Walk.Stopped { stop; _ } ->
    (match stop with
     | Slots.Wait_ended reason | Slots.Record_failed reason -> Error reason
     | Slots.Http_unstartable _
     | Slots.Http_stopped { error = Exact.Flow_semantic_candidates_exhausted _; _ } -> Error failure
     | Slots.Http_stopped { error = Exact.Flow_execution_terminal { cause; _ }; _ } ->
       match cause with
       | Flow_before_measurement_dispatch_callback_failed { cause; _ }
       | Flow_measurement_terminal_callback_failed { cause; _ }
       | Flow_before_dispatch_callback_failed { cause; _ }
       | Flow_before_advance_callback_failed { cause; _ } -> Error cause
       | Flow_attempt_already_started _ | Flow_attempt_start_failed _ | Flow_measurement_start_failed _
       | Flow_candidates_exhausted _ | Flow_exact_execution_failed _ -> Error failure)
;;

let authorized ~base_path ~keeper_name =
  let canonical = Config_dir_resolver.canonical_base_path in
  match Access.host_access_for (Access.keeper_tool_request ~keeper_name), canonical base_path with
  | Ok host, Ok workspace when canonical (Access.host_base_path host) = Ok workspace -> Ok ()
  | (Ok _ | Error _), _ -> Error Access_denied
;;

let ask ~(config : Workspace.config) ~keeper_name ~(binding : Keeper_memory_writers.binding)
      ~query ~question =
  let base_path = config.base_path in
  let* () = authorized ~base_path ~keeper_name in
  let read_current () =
    let* read =
      Observation.read ~config ~keepers_dir:binding.keepers_dir ~keeper_id:keeper_name
      |> Result.map_error (fun _ -> Snapshot_changed)
    in
    if Option.is_none (Observation.finish read).warning then Ok read else Error Snapshot_changed
  in
  let* read = read_current () in
  let image = Observation.identity read in
  (* A pulse opens a new writer interval even when it changed no data.
     Check the exact image against a fresh interval at each boundary. *)
  let confirm () =
    Eio.Fiber.check ();
    let* () = authorized ~base_path ~keeper_name in
    let watch = Observation.watch ~base_path ~keeper_id:keeper_name in
    if Option.is_some (Observation.assess_snapshot watch image).warning
       || not (Keeper_memory_writers.current ~base_path binding)
    then Error Snapshot_changed
    else Ok ()
  in
  let* () = confirm () in
  match Observation.snapshot read with
  | None | Some ({ facts = []; _ }, _) ->
    Ok (read, { judgment = No_candidates; searches = 0; considered = 0; more_hits = false })
  | Some ({ facts; _ }, _) ->
    let revision = Runtime.catalogue_revision () in
    let order = Keeper_meta_contract.runtime_route_of_keeper_name keeper_name in
    let* registry = Registry.await_current () |> Result.map_error (fun _ -> Order_unavailable) in
    let* resolved =
      match order with
      | None -> Error Order_unavailable
      | Some _ ->
        Runtime_order_slots.resolve ~order |> Result.map_error (fun _ -> Order_unavailable)
    in
    let* slots, net, clock =
      match Slots.of_resolved_lane resolved, Eio_context.get_net_opt (), Eio_context.get_clock_opt () with
      | (_ :: _ as slots), Some net, Some clock -> Ok (slots, net, clock)
      | [], _, _ | _ :: _, None, _ | _ :: _, Some _, None -> Error Order_unavailable
    in
    let check () =
      let* () = confirm () in
      match Registry.current () with
      | Ok active when active == registry && Runtime.catalogue_revision () = revision
                       && Option.is_none (Runtime.exact_output_registry_stale ()) -> Ok ()
      | Ok _ | Error _ -> Error Order_unavailable
    in
    let ask ~operation ~failure ~prompt ~shape input =
      call ~net ~clock ~base_path ~slots ~check ~operation ~failure ~prompt ~shape input
    in
    let original = Workspace_memory_terms.for_index query in
    let* alternatives =
      ask ~operation:Usage.Expand_question ~failure:Expansion_failed
        ~prompt:Prompt_names.keeper_memory_expand
        ~shape:(Shape.closed (Shape.need "alternative_lines"
          (Workspace_memory_search_plan.alternate_queries ~original)))
        [ "query", `String query; "question", `String question
        ; "max_words", `Int Workspace_memory_terms.max_words
        ; "max_bytes", `Int Workspace_memory_terms.max_query_bytes ]
    in
    let queries = original :: alternatives in
    let* rows, more_hits = candidates ~queries facts in
    let considered = Array.length rows in
    let* judgment =
      if considered = 0 then Ok No_candidates
      else
        ask ~operation:Usage.Weigh_evidence ~failure:Judgment_failed
          ~prompt:Prompt_names.keeper_memory_evidence ~shape:(evidence_shape rows)
          [ "question", `String question; "memories", numbered rows ]
    in
    let* fresh = read_current () in
    if Observation.identity fresh <> image then Error Snapshot_changed
    else
      let+ () = check () in
      fresh, { judgment; searches = List.length queries; considered; more_hits }
;;
