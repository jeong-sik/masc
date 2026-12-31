module Delegation = Keeper_delegation_history

type outcome =
  | Ok_call
  | Command_call of
      { result : Keeper_command_result.t
      ; execution_id : string option
      ; reply_failed : bool
      }
  | Delegate_call of Delegation.t
  | Posted_call of
      { post : Keeper_surface_post_record.posted
      ; recorded_at : string option
      }
  | Failed_call of string option
  | Deferred_call
  | Unrecorded_call

type provenance = { task_id : string option; trace_id : string option }
type task_relation = Selected_task | Other_task | Unknown_task

let task_relation ~current_task_id provenance =
  match provenance.task_id with
  | None -> Unknown_task
  | Some task_id ->
    if current_task_id = Some task_id then Selected_task else Other_task

let provenance_to_json ~current_task_id provenance =
  let optional = function None -> `Null | Some value -> `String value in
  let relation = match task_relation ~current_task_id provenance with
    | Selected_task -> "selected_task" | Other_task -> "other_task"
    | Unknown_task -> "unknown_task" in
  `Assoc ["task_relation", `String relation;
          "task_id", optional provenance.task_id;
          "trace_id", optional provenance.trace_id]

type input =
  | Arguments of string
  | Artifact_reference
  | Unstated_input

let compare_input left right =
  match left, right with
  | Arguments l, Arguments r -> String.compare l r
  | Arguments _, (Artifact_reference | Unstated_input) -> -1
  | Artifact_reference, Arguments _ -> 1
  | Artifact_reference, Artifact_reference -> 0
  | Artifact_reference, Unstated_input -> -1
  | Unstated_input, (Arguments _ | Artifact_reference) -> 1
  | Unstated_input, Unstated_input -> 0
;;

type call =
  { tool : string
  ; input : input
  ; provenance : provenance
  ; source_position : int
  ; outcome : outcome
  }

type turn =
  { turn_id : int
  ; calls : call list
  }

type command_counts =
  { zero : int
  ; nonzero : int
  ; interrupted : int
  ; deadlines : int
  ; failed_replies : int
  ; started : int
  ; unknown : int
  }

let no_commands =
  { zero = 0; nonzero = 0; interrupted = 0; deadlines = 0; started = 0; unknown = 0
  ; failed_replies = 0 }
;;

let count_command counts = function
  | Command_call { result; reply_failed; _ } ->
    let counts =
      if reply_failed then { counts with failed_replies = counts.failed_replies + 1 } else counts
    in
    (match result with
     | Process (Unix.WEXITED 0) -> { counts with zero = counts.zero + 1 }
     | Process (Unix.WEXITED _) -> { counts with nonzero = counts.nonzero + 1 }
     | Process (Unix.WSIGNALED _ | Unix.WSTOPPED _) ->
       { counts with interrupted = counts.interrupted + 1 }
     | Timed_out _ -> { counts with deadlines = counts.deadlines + 1 }
     | Started _ -> { counts with started = counts.started + 1 }
     | Effect_unknown | Unknown -> { counts with unknown = counts.unknown + 1 })
  | Ok_call | Delegate_call _ | Posted_call _ | Failed_call _ | Deferred_call | Unrecorded_call ->
    counts
;;

let command_counts_json counts =
  if counts = no_commands then None
  else
    Some (`Assoc
      [ "exit_zero", `Int counts.zero; "exit_nonzero", `Int counts.nonzero
      ; "interrupted", `Int counts.interrupted; "timed_out", `Int counts.deadlines
      ; "started", `Int counts.started; "unknown", `Int counts.unknown
      ; "failed_replies", `Int counts.failed_replies ])
;;

type display =
  | Detail of call
  | Omitted of { first : int; last : int; count : int; commands : command_counts }

let display_calls ~limit turn =
  if limit < File_setting.minimum_own_calls_per_turn then
    invalid_arg "recent actions must have room for the first, last and latest refused call";
  let count, refusal =
    List.fold_left (fun (n, refusal) (call : call) ->
      match call.outcome with
      | Failed_call _ -> n + 1, Some (n + 1)
      | Ok_call | Command_call _ | Delegate_call _ | Posted_call _ | Deferred_call
      | Unrecorded_call -> n + 1, refusal)
      (0, None) turn.calls
  in
  (* The first call owns one slot. If the newest refusal is outside the
     tail, shorten the tail by one, reserving that slot for the refusal. *)
  let tail =
    if count <= limit then 1
    else
      let from = count - limit + 2 in
      match refusal with
      | Some pos when pos > 1 && pos < from -> from + 1
      | None | Some _ -> from
  in
  let add (pos, rev) call =
    let displayed =
      if pos = 1 || pos >= tail || Some pos = refusal then Detail call :: rev
      else
        match rev with
        | Omitted gap :: rest ->
          Omitted { first=gap.first; last=pos; count=gap.count + 1
                  ; commands=count_command gap.commands call.outcome } :: rest
        | Detail _ :: _ | [] ->
          Omitted { first=pos; last=pos; count=1
                  ; commands=count_command no_commands call.outcome } :: rev
    in
    pos + 1, displayed
  in
  List.fold_left add (1, []) turn.calls |> snd |> List.rev
;;

let string_field name json =
  match Json_util.assoc_member_opt name json with
  | Some (`String s) -> Some s
  | _ -> None
;;

let provenance_of_row json =
  let identity name = match string_field name json with
    | Some value when String.trim value <> "" -> Some value
    | Some _ | None -> None in
  {task_id=identity "task_id"; trace_id=identity "trace_id"}

(* Only a refusal carries its output. For a post, preserve enough to locate
   the connector result separately from an earlier approval request.
   Measured 2026-08-16, a success returns a median 1310 bytes
   against a refusal's 417 (max 2116). Carrying both would put a 10-turn window
   over 80 KB for no added recall, and would force a truncation rule over the
   exact text the keeper has to read to recognise its mistake.

   A refusal the tool did not describe stays [None]. Substituting an empty
   string would render as a refusal with no reason, indistinguishable from one
   the tool declined to explain.

   A row that does not say how the call ended is [Unrecorded_call], not a
   refusal: only a refusal carries its input back to the keeper. *)
let outcome_of_row ~tool json =
  let command ~reply_failed result =
    Command_call { result; execution_id = string_field "execution_id" json; reply_failed }
  in
  match Tool_result.recorded_call_outcome json with
  | Tool_result.Recorded_succeeded
    when String.equal tool (Keeper_tool_name.to_string Keeper_delegate) ->
    Delegate_call (Delegation.of_row json)
  | Tool_result.Recorded_succeeded ->
    (match Keeper_command_result.of_evidence ~tool (Some json) with
     | Some result ->
       let reply_failed =
         match Option.map Tool_result.tool_call_outcome_of_string (string_field "wire_outcome" json) with
         | Some (Ok Tool_result.Error) -> true
         | Some (Ok (Tool_result.Ok | Tool_result.Unknown) | Error _) | None -> false
       in
       command ~reply_failed result
     | None ->
       match Keeper_surface_post_record.posted_of_row json with
       | None -> Ok_call
       | Some post ->
         let recorded_at =
           Option.bind (Safe_ops.json_float_opt "ts" json) Time_codec.rfc3339_of_unix_exact
         in
         Posted_call { post; recorded_at })
  | Tool_result.Recorded_failed ->
    (match Keeper_command_result.of_evidence ~tool (Some json) with
     | Some ((Effect_unknown | Process _ | Timed_out _ | Started _) as result) ->
       command ~reply_failed:true result
     | Some Unknown | None ->
       Failed_call (string_field "output" json))
  | Tool_result.Recorded_deferred -> Deferred_call
  | Tool_result.Recorded_unsettled | Tool_result.Recorded_malformed -> Unrecorded_call
;;

(* The request history stores an earlier call's arguments as the reserved
   [_blob] reference, and a model that copies that object into a new call is
   refused before the handler runs (2026-11-02: 377 calls). Replaying the object
   on the refusal row teaches the same shape again, so the form the writer
   recorded decides, and a reference is carried as a variant, never as
   argument text. *)
(* A row that does not state its form (an earlier build's, or a damaged one)
   cannot be told from a reference: its persisted input may be a preview
   string. It is neither read as arguments nor dropped, which would leave its
   turn rendered with a call missing; it stays as [Unstated_input]. *)
let input_of_row json =
  match Keeper_tool_call_row.recorded_input_form json with
  | Some Keeper_tool_call_row.Artifact_reference_input -> Artifact_reference
  | None -> Unstated_input
  | Some Keeper_tool_call_row.Arguments_input ->
    Arguments
      (match Json_util.assoc_member_opt "input" json with
       | None | Some `Null -> "{}"
       | Some (`String s) -> s
       | Some value -> Yojson.Safe.to_string value)
;;

let call_of_row ~source_position json =
  match string_field "tool" json with
  | None -> None
  | Some tool ->
    Some { tool; input = input_of_row json; provenance = provenance_of_row json;
           source_position; outcome = outcome_of_row ~tool json }
;;

type execution_identity = Recorded_trace of string | Unattributed_occurrence of int

let compare_execution_identity left right =
  match left, right with
  | Recorded_trace l, Recorded_trace r -> String.compare l r
  | Recorded_trace _, Unattributed_occurrence _ -> -1
  | Unattributed_occurrence _, Recorded_trace _ -> 1
  | Unattributed_occurrence l, Unattributed_occurrence r -> Int.compare l r
;;

module Turn_key_map = Map.Make (struct
    type t = execution_identity * int

    let compare (exec_l, turn_l) (exec_r, turn_r) =
      let c = compare_execution_identity exec_l exec_r in
      if c <> 0 then c else Int.compare turn_l turn_r
  end)

let compare_provenance (left : provenance) (right : provenance) =
  let c = Option.compare String.compare left.task_id right.task_id in
  if c <> 0
  then c
  else Option.compare String.compare left.trace_id right.trace_id
;;

module Failure_key_map = Map.Make (struct
    type t = string * input * provenance * int option

    let compare (tool_l, input_l, prov_l, turn_l) (tool_r, input_r, prov_r, turn_r) =
      let c = String.compare tool_l tool_r in
      if c <> 0
      then c
      else (
        let c = compare_input input_l input_r in
        if c <> 0
        then c
        else (
          let c = compare_provenance prov_l prov_r in
          if c <> 0
          then c
          else Option.compare Int.compare turn_l turn_r))
  end)

(* A missing trace does not authorize joining an earlier equal turn number.
   Preserve only its contiguous occurrence, even across filtered rows. *)
let rows_with_turn_keys rows =
  let _, rev_rows =
    List.fold_left
      (fun (previous, acc) (position, row) ->
         let keeper = string_field "keeper" row in
         let key =
           match Keeper_tool_call_index.turn_identity row with
           | None -> None
           | Some (trace, turn_id) ->
             let execution =
               match trace with
               | Some trace -> Recorded_trace trace
               | None ->
                 (match previous with
                  | Some
                      ( prior_keeper
                      , (Unattributed_occurrence _ as identity)
                      , prior_turn, prior_position )
                    when prior_position + 1 = position && Option.equal String.equal prior_keeper keeper
                         && Int.equal prior_turn turn_id -> identity
                  | None
                  | Some (_, (Recorded_trace _ | Unattributed_occurrence _), _, _) ->
                    Unattributed_occurrence position)
             in
             Some (execution, turn_id)
         in
         let next_previous =
           Option.map (fun (execution, turn) -> keeper, execution, turn, position) key
         in
         next_previous, (position, key, row) :: acc)
      (None, [])
      rows
  in
  List.rev rev_rows
;;

let group_rows ~keeper_name ~max_turns rows =
  if max_turns <= 0
  then []
  else (
    let rows = rows_with_turn_keys rows in
    (* One pass in persisted order builds each turn's call list; the turn order
       is then the order the turns first appeared, so both stay source order
       without a sort. *)
    let rev_order, calls_by_turn =
      List.fold_left
        (fun (rev_order, calls_by_turn) (source_position, key, row) ->
           match string_field "keeper" row, key, call_of_row ~source_position row with
           | Some k, Some turn_id, Some call when String.equal k keeper_name ->
             (match Turn_key_map.find_opt turn_id calls_by_turn with
              | None ->
                ( turn_id :: rev_order
                , Turn_key_map.add turn_id [ call ] calls_by_turn )
              | Some existing ->
                ( rev_order
                , Turn_key_map.add turn_id (call :: existing) calls_by_turn ))
           | _ -> rev_order, calls_by_turn)
        ([], Turn_key_map.empty)
        rows
    in
    let ordered = List.rev rev_order in
    let keep = max 0 (List.length ordered - max_turns) in
    ordered
    |> List.filteri (fun i _ -> i >= keep)
    |> List.map (fun turn_id ->
      let rev_calls =
        Option.value ~default:[] (Turn_key_map.find_opt turn_id calls_by_turn)
      in
      { turn_id = snd turn_id; calls = List.rev rev_calls }))
;;

let turns_of_rows ~keeper_name ~max_turns rows =
  group_rows ~keeper_name ~max_turns (List.mapi (fun index row -> index, row) rows)
;;

(* The salience problem this answers: a 12-turn window renders as a hundred
   or more one-line calls in which a handful of refusals sit buried, and the
   keeper repeats the rejected call anyway (2026-08-28: a keeper re-read the
   same nonexistent paths every autonomous turn, 61 distinct paths over a
   day, while every one of those refusals was already inside this window).
   The digest lifts the failures out deduped: one row per distinct rejected
   (tool, input, provenance), counted, with the newest refusal's detail. *)
type failure_digest =
  { failure_tool : string
  ; failure_input : input
  ; failure_count : int
  ; failure_detail : string option
  ; failure_provenance : provenance
  ; failure_last_turn : int
  }

type failure_accumulator =
  { acc_tool : string
  ; acc_input : input
  ; acc_provenance : provenance
  ; acc_count : int
  ; acc_detail : string option
  ; acc_last_turn : int
  ; acc_last_position : int
  }

let digest_failures ?(limit = 8) (turns : turn list) : failure_digest list =
  (* Grouped turns can interleave in the original log. The source ordinal,
     not traversal order or trace-local turn number, owns recency. *)
  let _, by_key =
    List.fold_left
      (fun (position, by_key) (turn : turn) ->
         let by_key =
           List.fold_left
             (fun by_key (call : call) ->
                match call.outcome with
                | Ok_call | Command_call _ | Delegate_call _ | Posted_call _ | Deferred_call
                | Unrecorded_call -> by_key
                | Failed_call detail ->
                  let unknown_turn =
                    match call.provenance.task_id, call.provenance.trace_id with
                    | Some _, Some _ -> None
                    | None, _ | _, None -> Some position
                  in
                  let key = call.tool, call.input, call.provenance, unknown_turn in
                  let updated =
                    match Failure_key_map.find_opt key by_key with
                    | None ->
                      { acc_tool = call.tool
                      ; acc_input = call.input
                      ; acc_provenance = call.provenance
                      ; acc_count = 1
                      ; acc_detail = detail
                      ; acc_last_turn = turn.turn_id
                      ; acc_last_position = call.source_position
                      }
                    | Some prior ->
                      if call.source_position > prior.acc_last_position
                      then
                        { prior with
                          acc_count = prior.acc_count + 1
                        ; acc_detail = detail
                        ; acc_last_turn = turn.turn_id
                        ; acc_last_position = call.source_position
                        }
                      else { prior with acc_count = prior.acc_count + 1 }
                  in
                  Failure_key_map.add key updated by_key)
             by_key
             turn.calls
         in
         position + 1, by_key)
      (0, Failure_key_map.empty)
      turns
  in
  Failure_key_map.fold
    (fun _key entry acc ->
       ( entry.acc_last_position
       , { failure_tool = entry.acc_tool
         ; failure_input = entry.acc_input
         ; failure_count = entry.acc_count
         ; failure_detail = entry.acc_detail
         ; failure_provenance = entry.acc_provenance
         ; failure_last_turn = entry.acc_last_turn
         } )
       :: acc)
    by_key
    []
  |> List.sort (fun left right -> Int.compare (fst right) (fst left))
  |> List.filteri (fun index _ -> index < limit)
  |> List.map snd
;;

let with_notices ~config ~conversation ~keeper_name turns =
  let source (turn : turn) (call : call) =
    match call.outcome with
    | Delegate_call (Receipt { admission = `New; _ } as receipt) ->
      Option.map (fun trace_id ->
        Ids.Turn_ref.make ~trace_id ~absolute_turn:turn.turn_id, receipt)
        call.provenance.trace_id
    | Delegate_call (Receipt { admission = `Existing; _ } | No_receipt)
    | Ok_call | Command_call _ | Posted_call _ | Failed_call _ | Deferred_call
    | Unrecorded_call -> None
  in
  let requests = List.concat_map (fun turn -> List.filter_map (source turn) turn.calls) turns in
  match requests with
  | [] -> turns
  | _ :: _ ->
    let notices = Delegation.read_notices ~config ~conversation ~keeper_name requests in
    let attach turn call =
      match source turn call with
      | None -> call
      | Some (origin, receipt) ->
        { call with outcome = Delegate_call (Delegation.with_notice notices ~turn:origin receipt) }
    in
    List.map (fun turn -> { turn with calls = List.map (attach turn) turn.calls }) turns
;;

let collect ~config ~conversation ~keeper_name ~max_turns =
  if max_turns <= 0 then Ok []
  else
    let holds ~trace ~turn =
      let turn = Option.map (fun trace_id -> Ids.Turn_ref.make ~trace_id ~absolute_turn:turn) trace in
      Keeper_session_record.holds_row conversation ~turn ~chat_at:None
    in
    let range = Keeper_session_record.tool_turn_range conversation in
    match Keeper_tool_call_log.read_recent_turn_rows ~keeper_name ~max_turns ~range ~holds with
    | Error (Keeper_tool_call_log.Index_unavailable detail) -> Error detail
    | Ok rows ->
      let turns = Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
        group_rows ~keeper_name ~max_turns rows) in
      Ok (with_notices ~config ~conversation ~keeper_name turns)
;;

let externalize_failures ~base_path ~keeper_name ~tools turns =
  match Keeper_recovery_transmission.require_reader tools with
  | Error _ -> turns
  | Ok _ ->
    let store = Tool_blob_store.create ~base_path in
    let externalize text =
      match Tool_output.decode_from_agent_core text with
      | Tool_output.Decoded _ | Tool_output.Invalid_marker _ -> text
      | Tool_output.Not_marker ->
        let stored = Tool_blob_store.put store ~bytes:text ~mime:"text/plain" in
        let marker = Tool_output.encode_for_agent_core stored in
        (* The briefing is transmitted inside a JSON string. A reference must
           reduce those exact encoded bytes, not just the unescaped body. *)
        let encoded_bytes text = String.length (Yojson.Safe.to_string (`String text)) in
        if encoded_bytes marker < encoded_bytes text then marker else text in
    let failed = ref 0 in
    let turns = List.map (fun (turn : turn) ->
      let calls = List.map (fun (call : call) ->
        match call.outcome, call.input with
        | (Ok_call | Command_call _ | Delegate_call _ | Posted_call _ | Deferred_call | Unrecorded_call),
          (Arguments _ | Artifact_reference | Unstated_input) -> call
        (* Neither such an input nor its refusal text is rendered, so nothing
           is stored for them. *)
        | Failed_call _, (Artifact_reference | Unstated_input) -> call
        | Failed_call detail, Arguments text ->
          (try
             let input = Arguments (externalize text) in
             let detail = Option.map externalize detail in
             {call with input; outcome=Failed_call detail}
           with Sys_error _ -> incr failed; call)) turn.calls in
      {turn with calls}) turns in
    if !failed > 0 then Log.Keeper.warn ~keeper_name
      "action briefing retained original failed-call payloads: storage failed for %d calls" !failed;
    turns
;;
