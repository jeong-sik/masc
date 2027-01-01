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

module Miss = Memory_reader_failure
module Laws = Librarian_observation_laws

type stage = Expand | Judge

let stage_settings = function
  | Expand -> Prompt_names.keeper_memory_expand, Usage.Expand_question
  | Judge -> Prompt_names.keeper_memory_evidence, Usage.Weigh_evidence
;;

type unavailable =
  | Missing_order of Runtime_order_slots.unavailable
  | No_slots
  | No_network
  | Order_changed

type exhaustion = Resting | Too_large | No_answer

type problem =
  | Access_denied
  | Snapshot_failed of Observation.read_error
  | Writer_unconfirmed of Librarian_store.stop Laws.notice
  | Snapshot_changed
  | Order_unavailable of unavailable
  | Order_busy
  | Instructions_unavailable of stage * string
  | Ranking_failed of Index.error
  | Stopped of stage * string
  | Exhausted of stage * exhaustion * Miss.t

type refusal = { problem : problem; may_have_sent : bool }

let description = function
  | Access_denied ->
    "memory_question_access_denied", "The Keeper cannot use a host account for this question."
  | Snapshot_failed (Observation.Unreadable _) ->
    "snapshot_read_failed", "Cannot read the Memory file. Check the store and file access."
  | Snapshot_failed (Observation.Undecodable _) ->
    "memory_question_snapshot_invalid", "The stored snapshot cannot be decoded. Recover the store."
  | Writer_unconfirmed _ ->
    "memory_question_writer_unconfirmed",
    "Check memory_writer. Retry once the writer has confirmed the snapshot, or omit question for local lookup."
  | Snapshot_changed ->
    "memory_question_snapshot_unconfirmed", "The memory changed while the question was open."
  | Order_unavailable _ ->
    "memory_question_order_unavailable", "The Keeper's model order is unavailable or changed."
  | Order_busy ->
    "memory_question_order_busy", "No model seat was free for a question inside this turn."
  | Instructions_unavailable _ ->
    "memory_question_instructions_unavailable", "Memory question instructions are unavailable."
  | Ranking_failed _ ->
    "memory_question_ranking_failed", "The memory index could not rank the searches."
  | Exhausted (_, Resting, _) ->
    "memory_question_models_resting", "All available accounts are resting."
  | Exhausted (_, Too_large, _) ->
    "memory_question_too_large", "No model accepted the input size. Narrow the question."
  | Stopped _ ->
    "memory_question_dispatch_stopped", "The model request stopped before it could answer."
  | Exhausted (Expand, No_answer, _) ->
    "memory_question_expansion_failed", "No model returned a usable search plan."
  | Exhausted (Judge, No_answer, _) ->
    "memory_question_judgment_failed", "No model returned a valid evidence judgment."
;;

let refusal_kind r = fst (description r.problem)
let refusal_text r = snd (description r.problem)

let failure_class r = match r.problem with
  | Access_denied -> Tool_result.Policy_rejection
  | Snapshot_failed _ | Snapshot_changed | Writer_unconfirmed _ | Ranking_failed _
  | Order_unavailable _ | Order_busy | Instructions_unavailable _ | Stopped _ | Exhausted _ ->
    Tool_result.Dependency_unavailable
;;

let effect_disposition r =
  if r.may_have_sent then Tool_result.Effect_outcome_unknown else Tool_result.Proven_pre_effect
;;

let writer_fields notice = Observation.fields (Laws.warn notice)

let refusal_fields r = match r.problem with
  | Writer_unconfirmed notice -> writer_fields notice
  | Instructions_unavailable (stage, _) | Stopped (stage, _) | Exhausted (stage, _, _) ->
    [ "stage", `String (fst (stage_settings stage)) ]
  | Access_denied | Snapshot_failed _ | Snapshot_changed | Ranking_failed _
  | Order_unavailable _ | Order_busy -> []
;;

(* The decoder and provider can quote the input. Only bounded classifications
   and the names of our own slots and stages are safe to log for those failures. *)
let report ~keeper_name ~may_have_sent problem =
  let detail = match problem with
    | Order_unavailable (Missing_order why) -> Runtime_order_slots.unavailable_to_string why
    | Order_unavailable No_slots -> "no admitted slots"
    | Order_unavailable No_network -> "no Eio network or clock"
    | Order_unavailable Order_changed -> "model publication changed or stale"
    | Instructions_unavailable (stage, error) -> fst (stage_settings stage) ^ " " ^ error
    | Ranking_failed error -> Index.error_to_string error
    | Stopped (stage, slot) -> fst (stage_settings stage) ^ " stopped at " ^ slot
    | Exhausted (stage, _, visits) ->
      fst (stage_settings stage) ^ " " ^ Miss.describe ~invalid:"invalid answer" visits
    | Writer_unconfirmed notice -> Yojson.Safe.to_string (`Assoc (writer_fields notice))
    | Snapshot_failed (Observation.Unreadable detail) -> detail
    | Access_denied | Snapshot_failed (Observation.Undecodable _) | Snapshot_changed | Order_busy ->
      snd (description problem)
  in
  let refusal = { problem; may_have_sent } in
  Log.Keeper.warn ~keeper_name "memory question %s %s" (refusal_kind refusal)
    (Observability_redact.redact_text detail);
  refusal
;;

type origin = Original of int | Wording of int | Expansion
type candidate = { fact : Fact.fact; origin : origin }
type citations = candidate * candidate list

type judgment =
  | Supported of citations
  | Refuted of citations
  | Conflicting of citations * citations
  | Insufficient
  | No_candidates

type answer =
  { judgment : judgment
  ; searches : int
  ; considered : int
  ; more_hits : bool
  ; dispatched : bool
  }

let writer_failure ~keeper_name ~answer notice =
  report ~keeper_name ~may_have_sent:answer.dispatched (Writer_unconfirmed notice)
;;

let rec alternate left right =
  match left with
  | [] -> right
  | head :: rest -> head :: alternate right rest
;;

let page ~limit answer =
  let group side (x, xs) = List.map (fun row -> row, side) (x :: xs) in
  let verdict, evidence = match answer.judgment with
    | Supported rows -> "supported", group None rows
    | Refuted rows -> "refuted", group None rows
    | Conflicting (first, second) ->
      "conflicting", alternate (group (Some "a") first) (group (Some "b") second)
    | Insufficient -> "insufficient", []
    | No_candidates -> "no_candidates", []
  in
  let shown = List.take limit evidence in
  let citation (hit, side) =
    let fields = match hit.origin with
      | Original n -> [ "via", `String "query"; "rank", `Int n ]
      | Wording n -> [ "via", `String "question"; "rank", `Int n ]
      | Expansion -> [ "via", `String "expansion" ]
    in
    `Assoc (match side with None -> fields | Some s -> ("side", `String s) :: fields)
  in
  List.map (fun (hit, _) -> hit.fact) shown,
  [ "truncated", `Bool (List.compare_lengths shown evidence < 0)
  ; "judgment", `Assoc
      [ "store", `String Keeper_memory_os_fact_version.store_wire_name
      ; "verdict", `String verdict
      ; "search_count", `Int answer.searches
      ; "considered_count", `Int answer.considered
      ; "more_hits", `Bool answer.more_hits
      ; "selected_count", `Int (List.length evidence)
      ; "citations", `List (List.map citation shown)
      ]
  ]
  @ (match answer.judgment with
     | Insufficient | No_candidates ->
       [ "guidance", `String
           "These ordinary current candidates did not answer the question. This does not establish \
            absence. Omit question to search by words, including files or a historical scope." ]
     | Supported _ | Refuted _ | Conflicting _ -> [])
;;

(* Close the transient table before calling a model. Only the first page
   of row positions and the presence of more hits survive each search. *)
type hits = { positions : (int * origin) list; overflow : bool }

let search ~queries facts =
  let+ rankings =
    Index.rank_many ~queries:(List.map fst queries) (List.map (fun (f : Fact.fact) -> f.claim) facts)
    |> Result.map_error (fun error -> Ranking_failed error)
  in
  let depth = Keeper_memory_search_request.max_results in
  List.map2 (fun (_, origin) hits ->
    { positions = List.mapi (fun i (row, _) -> row, origin (i + 1)) (List.take depth hits)
    ; overflow = List.compare_length_with hits depth > 0 }) queries rankings
;;

(* BM25 scores for different expressions are not comparable. Give the
   judge each identity once, in store order, without ranks or probes. *)
let candidates pages facts =
  let positions = Hashtbl.create Keeper_memory_search_request.max_results in
  List.iter (fun page ->
    List.iter (fun (row, origin) ->
      if not (Hashtbl.mem positions row) then Hashtbl.add positions row origin)
      page.positions) pages;
  let seen = Hashtbl.create (Hashtbl.length positions) in
  let take row fact =
    Option.bind (Hashtbl.find_opt positions row) (fun origin ->
      let id = Fact.memory_id fact in
      if Hashtbl.mem seen id then None
      else (Hashtbl.add seen id (); Some { fact; origin }))
  in
  List.filter_map Fun.id (List.mapi take facts) |> Array.of_list
;;

let original_queries ~query ~question =
  let module Key = Index.Query_key in
  let original = Workspace_memory_terms.for_index query in
  let phrasing = Workspace_memory_terms.for_index question in
  let anchor = original, (fun n -> Original n) in
  if Key.compare (Key.of_text original) (Key.of_text phrasing) = 0 then [anchor]
  else [anchor; phrasing, (fun n -> Wording n)]
;;

let evidence_shape rows =
  let open Shape in
  let last = Array.length rows in
  let sources =
    many ~least:1 ~most:last (whole ~least:1 ~most:last)
    |> marked ("uniqueItems", `Bool true)
  in
  let answer =
    closed
      (let+ stance = need "answer" (one_of [ "yes", `Yes; "no", `No; "value", `Value ])
       and+ citations = need "sources" sources in
       stance, citations)
  in
  closed (need "answers" (many ~most:2 answer))
  |> checked (fun answers ->
    let numbers = List.concat_map snd answers in
    let cite (stance, ids) = stance, List.map (fun n -> rows.(n - 1)) ids in
    if List.compare_lengths (List.sort_uniq Int.compare numbers) numbers <> 0
    then Error "repeats a source"
    else
      match List.map cite answers with
      | [] -> Ok Insufficient
      | [(`Yes | `Value), x :: xs] -> Ok (Supported (x, xs))
      | [`No, x :: xs] -> Ok (Refuted (x, xs))
      | [`Yes, x :: xs; `No, y :: ys]
      | [`No, x :: xs; `Yes, y :: ys]
      | [`Value, x :: xs; `Value, y :: ys] -> Ok (Conflicting ((x, xs), (y, ys)))
      | _ -> Error "requires a citation per answer and compatible answer types")
;;

let numbered rows =
  let number i { fact; _ } = string_of_int (i + 1), `String fact.claim in
  `Assoc (List.mapi number (Array.to_list rows))
;;

(* A CLI running the parent turn may be holding the last seat of its
   account. Try the steps with free seats and decline instead of queuing
   behind the very turn waiting for this tool. *)
let call ~net ~clock ~base_path ~slots ~check ~stage ~shape input =
  let prompt, operation = stage_settings stage in
  let* system =
    Prompt_registry.render_prompt_template prompt []
    |> Result.map_error (fun detail -> Instructions_unavailable (stage, detail))
  in
  let message = Yojson.Safe.to_string (`Assoc input) in
  let decode json =
    Shape.read shape "answer" json |> Result.map_error (fun _ -> Miss.Invalid)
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
  | Walk.Exhausted { passed; standing } ->
    let visits = Miss.collect passed in
    let reason = match standing with
      | Walk.Every_slot_resting -> Resting
      | Walk.Not_every_slot_resting -> if Miss.input_too_large visits then Too_large else No_answer
    in
    Error (Exhausted (stage, reason, visits))
  | Walk.Stopped { slot; stop; _ } ->
    let failure = Stopped (stage, Slots.id slot) in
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

let verified (writer : Observation.assessment) =
  match writer.warning with
  | None -> Ok ()
  | Some notice -> Error (Writer_unconfirmed notice)
;;

let run ~(config : Workspace.config) ~keeper_name ~(binding : Keeper_memory_writers.binding)
      ~query ~question ~sent =
  let base_path = config.base_path in
  let* () = authorized ~base_path ~keeper_name in
  let read_current () =
    Option.iter (fun table -> Librarian_writers.await_publication table keeper_name) binding.table;
    let* read =
      Observation.read ~config ~keepers_dir:binding.keepers_dir ~keeper_id:keeper_name
      |> Result.map_error (fun e -> Snapshot_failed e)
    in
    let+ () = verified (Observation.finish read) in
    read
  in
  let* read = read_current () in
  let image = Observation.identity read in
  (* A pulse opens a new writer interval even when it changed no data.
     Check the exact image against a fresh interval at each boundary. *)
  let confirm () =
    Eio.Fiber.check ();
    let* () = authorized ~base_path ~keeper_name in
    let watch = Observation.watch ~base_path ~keeper_id:keeper_name in
    if Keeper_memory_writers.current ~base_path binding
    then verified (Observation.assess_snapshot watch image)
    else Error Snapshot_changed
  in
  let* () = confirm () in
  match Observation.snapshot read with
  | None | Some ({ facts = []; _ }, _) ->
    Ok (read, { judgment = No_candidates; searches = 0; considered = 0; more_hits = false
              ; dispatched = !sent })
  | Some ({ facts; _ }, _) ->
    let revision = Runtime.catalogue_revision () in
    let order = Keeper_meta_contract.runtime_route_of_keeper_name keeper_name in
    let missing why = Order_unavailable (Missing_order why) in
    let registry_error why = missing (Runtime_order_slots.Registry_unavailable why) in
    let* registry = Registry.await_current () |> Result.map_error registry_error in
    let* resolved =
      match order with
      | None -> Error (missing Runtime_order_slots.No_default_order)
      | Some _ -> Runtime_order_slots.resolve ~order |> Result.map_error missing
    in
    let* slots, net, clock =
      match Slots.of_resolved_lane resolved, Eio_context.get_net_opt (), Eio_context.get_clock_opt () with
      | (_ :: _ as slots), Some net, Some clock -> Ok (slots, net, clock)
      | [], _, _ -> Error (Order_unavailable No_slots)
      | _ :: _, None, _ | _ :: _, Some _, None -> Error (Order_unavailable No_network)
    in
    let check () =
      let* () = confirm () in
      match Registry.current () with
      | Ok active when active == registry && Runtime.catalogue_revision () = revision
                       && Option.is_none (Runtime.exact_output_registry_stale ()) -> Ok ()
      | Ok _ -> Error (Order_unavailable Order_changed)
      | Error why -> Error (registry_error why)
    in
    let dispatch () =
      let+ () = check () in
      sent := true
    in
    let ask ~stage ~shape input =
      call ~net ~clock ~base_path ~slots ~check:dispatch ~stage ~shape input
    in
    let judge rows =
      if Array.length rows = 0 then Ok No_candidates
      else
        ask ~stage:Judge ~shape:(evidence_shape rows)
          [ "question", `String question; "memories", numbered rows ]
    in
    let queries = original_queries ~query ~question in
    let* pages = search ~queries facts in
    let rows = candidates pages facts in
    let* initial = judge rows in
    (* An expansion cannot add evidence when the whole projection was
       judged. A refusal is never an instruction to try a different task. *)
    let* pages, rows, judgment =
      match initial with
      | Supported _ | Refuted _ | Conflicting _ -> Ok (pages, rows, initial)
      | (Insufficient | No_candidates) when List.compare_length_with facts (Array.length rows) = 0 ->
        Ok (pages, rows, initial)
      | Insufficient | No_candidates ->
        let searched = List.map fst queries in
        let* extra =
          ask ~stage:Expand ~shape:(Workspace_memory_search_plan.alternate_queries ~searched)
            [ "query", `String query; "question", `String question
            ; "max_words", `Int Workspace_memory_terms.max_words
            ; "max_bytes", `Int Workspace_memory_terms.max_query_bytes ]
        in
        (match extra with
         | [] -> Ok (pages, rows, initial)
         | _ :: _ ->
           let* additions = search ~queries:(List.map (fun text -> text, Fun.const Expansion) extra) facts in
           let pages = pages @ additions in
           let all = candidates pages facts in
           (* The union is a superset. Equal cardinality means the judge
              would see exactly the same records in the same order. *)
           if Array.length all = Array.length rows then Ok (pages, rows, initial)
           else
             let+ final = judge all in
             pages, all, final)
    in
    let* fresh = read_current () in
    if Observation.identity fresh <> image then Error Snapshot_changed
    else
      let+ () = check () in
      fresh, { judgment; searches = List.length pages; considered = Array.length rows
             ; more_hits = List.exists (fun page -> page.overflow) pages; dispatched = !sent }
;;

let ask ~config ~keeper_name ~binding ~query ~question =
  (* A measurement can itself send data. Only a failure before every
     successful dispatch preflight proves that no request could leave. *)
  let may_have_sent = ref false in
  run ~config ~keeper_name ~binding ~query ~question ~sent:may_have_sent
  |> Result.map_error (fun problem -> report ~keeper_name ~may_have_sent:!may_have_sent problem)
;;
