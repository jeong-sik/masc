module Message_indices = Set.Make (Int)

(* The carried range as one request composes it (RFC
   keeper-context-window-in-tokens §10.4, §13.4, §13.6). With a read end in
   this history the front is that read end, with the writer's working state
   ahead of the range when it committed one. Without one the front comes
   from the ledger or its
   cold-start seed, and without either the range starts at the end of the
   last completed turn on this history ([completed_end_atom]), so only this
   turn's own atoms go out. Nothing here declares a cap.

   A message the range already sent goes out again exactly as it went
   (RFC-0363 §3.4.1), with one exception: a tool result of
   [aged_result_min_bytes] or more that belongs to a turn that ended leaves
   as its marker ([finished_turn_results], RFC-tool-results-age-out-of-context).
   Each such result changes once, on the first request after its turn ended,
   and goes as the same marker on every later request, whether the window
   stayed or moved. Verified arguments of closed calls in ended turns also go
   as stored references below the same boundary, unless signed reasoning
   requires their original prefix. A window that stays therefore changes
   its prefix once a turn, from the first result of the turn that just ended.
   Other bodies stay as the range first sent them. The range shrinks
   only where its front moves, or as the answer to a size refusal.

   No cut refuses and nothing here measures a size against anything: the
   marks and the provider judge the request once it is counted, and the
   request body is the provider's to accept or refuse. #28845's demotion
   runs on the refusal path, never at composition time: after a size refusal
   that the lane's own answer did not turn into an accepted request,
   [current_turn_results] is [Current_turn_demoted] and every tool result in
   the refused request's atoms, with the completed arguments the attempt
   bound, leaves as its externalized marker
   ([current_turn_demotion_sequence]). Demotion neither adds nor removes
   atoms, so the front is the same position on both lists, and
   [history_atom_count] is the count of the whole history, which the
   reported share keeps as denominator. *)
type current_turn_results =
  | Current_turn_verbatim
  | Current_turn_demoted of { refused_atom_count : int }

let current_turn_results_to_string = function
  | Current_turn_verbatim -> "verbatim"
  | Current_turn_demoted { refused_atom_count } ->
    Printf.sprintf "demoted_through_%d" refused_atom_count
;;

(* What a composition does with the tool bodies of turns that already
   ended. Argument references additionally require the frozen, verified
   closed-call binding. A Keeper that can read markers back asks for
   [Finished_turns_as_markers]; the others, and every caller that does not
   say, keep every result as sent. *)
type finished_turn_results =
  | Finished_turns_verbatim
  | Finished_turns_as_markers

let finished_turn_results_to_string = function
  | Finished_turns_verbatim -> "verbatim"
  | Finished_turns_as_markers -> "markers"
;;

(* Markers for a Keeper that can read them back ([reader_available]); a
   Keeper without the reader keeps every result as the range first sent it. *)
let finished_turn_results_for ~reader_available =
  if reader_available then Finished_turns_as_markers else Finished_turns_verbatim
;;

(* What a turn's first request does with the turn before it, as the ledger
   reads it ({!Keeper_model_input_ledger.finished_turn}). The results leave as
   markers when the caller asks for markers, the dispatch names the turn
   boundary, and there is a store to write them to ([base_path]). *)
let finished_turn_for_ledger ~finished_turn_results ~base_path ~turn_boundary =
  match finished_turn_results, turn_boundary with
  | Finished_turns_as_markers, Keeper_carried_front.Turn_boundary _
    when not (String.equal base_path "") -> Keeper_model_input_ledger.Left_as_markers
  | ( Finished_turns_as_markers
    , (Keeper_carried_front.Turn_boundary _ | Keeper_carried_front.Turn_boundary_unknown _) )
  | ( Finished_turns_verbatim
    , (Keeper_carried_front.Turn_boundary _ | Keeper_carried_front.Turn_boundary_unknown _) ) ->
    Keeper_model_input_ledger.Carried_whole
;;

(* The turn boundary as the ledger records it with a request: the atom the
   dispatch names, [None] when it names none. *)
let turn_boundary_for_ledger = function
  | Keeper_carried_front.Turn_boundary { end_atom } -> Some end_atom
  | Keeper_carried_front.Turn_boundary_unknown _ -> None
;;

let opens_turn_for_request
      ~(continues : Keeper_turn_log_store.continuation)
      ~first_composition_in_attempt
      ~turn_context
      ~turn_boundary
      (ledger : Keeper_model_input_ledger.t option)
  =
  Keeper_model_input_ledger.opens_turn ledger ~turn_context ~turn_boundary
  || (turn_context
      && first_composition_in_attempt
      &&
      match continues with
      | Keeper_turn_log_store.Continues_a_rolled_over_turn -> true
      | Keeper_turn_log_store.No_rolled_over_turn -> false)
;;

(* The least body, in bytes, of a result of an ended turn that goes as its
   marker. Smaller results stay readable in the prompt. The number is the
   threshold the replay of stored requests priced in
   RFC-tool-results-age-out-of-context; the replay counted the whole message
   (the body plus its framing), the plan counts the body alone. *)
let aged_result_min_bytes = 2_048

(* The atoms of turns that ended: the ones before the turn boundary, never
   the newest atom, which the request always carries as it is
   ([Keeper_carried_front.clamp]). An unknown boundary names no turn that
   ended; what a window that stays already sent as markers still goes as
   markers ([finished_boundary]). *)
let finished_turn_atoms ~atom_count = function
  | Keeper_carried_front.Turn_boundary { end_atom } ->
    Keeper_carried_front.clamp ~atom_count end_atom
  | Keeper_carried_front.Turn_boundary_unknown _ -> 0
;;

type plan_cost =
  { plan_ms : float
  ; planned_messages : int
  ; skipped_messages : int
  ; compositions : int
  }

let no_plan_cost = { plan_ms = 0.; planned_messages = 0; skipped_messages = 0; compositions = 0 }

let add_plan_cost (a : plan_cost) (b : plan_cost) =
  { plan_ms = a.plan_ms +. b.plan_ms
  ; planned_messages = a.planned_messages + b.planned_messages
  ; skipped_messages = a.skipped_messages + b.skipped_messages
  ; compositions = a.compositions + b.compositions
  }
;;

type composed =
  { planned : Keeper_model_input_demotion.plan_result
  ; plan_cost : plan_cost
  ; projection : Runtime_model_input_tail_window.projection
  ; transmitted_bytes : int
  ; history_atom_count : int
  ; origin : Keeper_carried_front.origin
  ; outlived_seed : (Keeper_carried_front.seed * Keeper_carried_front.dropped_front) option
  ; demote_before : int
        (* The boundary the demotion actually applied: 0 when nothing is
           demoted, the end of the last turn that ended (never the newest
           atom) when its results go as markers, the refused request's atom
           count after a size refusal. *)
  ; working_state : Keeper_model_input_ledger.working_state option
        (* The working state the range carried ahead of its atoms. *)
  ; anchor_ahead : bool
        (* Whether a compaction anchor rode ahead of the range's atoms
           ({!anchor_rides}). An anchor message the history itself holds is
           an atom of the range and is not this. *)
  ; moved_at_max_context : Keeper_carried_front.seed option
        (* The front the size signal moved this range to, which the rest of
           the turn holds. *)
  }

(* A request as the ledger reads it, with the history it was composed from:
   the ledger checks its last positions against that history, and a halving
   names its new front by it. *)
type sent_request =
  { request : Keeper_model_input_ledger.request
  ; openings : Runtime_model_input_tail_window.openings
  ; origin : Keeper_carried_front.origin
        (* Where the range the request carried started: a refusal of a
           range a seed or a Librarian point opened ahead of the turn
           boundary is answered from that boundary
           ([turn_boundary_resend_sequence]). *)
  ; opens_turn : bool
        (* Composition's turn-opening decision for this request, including
           equal-boundary continuations after a rollover and narrowed retries
           of an unanswered opening request. *)
  }

type in_turn_overflow_demotion =
  | No_in_turn_demotion
  | Demote_closed_current_turn_tools of { refused_atom_count : int }
  | Demote_and_preview_closed_current_turn_tools of { refused_atom_count : int }

(* Select the oldest completed tool-round cycle(s) inside the current turn
   (atoms >= [first_atom] and not yet in [already_dropped]). Ordinary [User]
   goals and open tool cycles in [protected_suffix] are never dropped, each
   [Closed_tool_cycle] is dropped atomically so no [ToolUse]/[ToolResult] pair
   can be split, and at least one surviving atom is always retained. *)
let droppable_current_turn_tool_atoms ~first_atom ~already_dropped messages =
  let already_dropped = Message_indices.of_list already_dropped in
  let labelled, _ = Runtime_model_input_tail_window.annotate messages in
  let labels = Large_array.of_list (List.map snd labelled) in
  let remaining_atoms =
    Array.fold_left
      (fun acc label ->
         match label with
         | Runtime_model_input_tail_window.Atom idx
           when idx >= first_atom && not (Message_indices.mem idx already_dropped) ->
           Message_indices.add idx acc
         | Runtime_model_input_tail_window.Atom _
         | Runtime_model_input_tail_window.Pinned -> acc)
      Message_indices.empty
      labels
  in
  let remaining_count = Message_indices.cardinal remaining_atoms in
  if remaining_count <= 1
  then []
  else (
    match Keeper_transcript_unit.partition ~quarantine:true messages with
    | Error (_ : Keeper_transcript_unit.structural_error) -> []
    | Ok { Keeper_transcript_unit.closed_prefix; protected_suffix = _ } ->
      let rec collect_cycles msg_idx acc = function
        | [] -> List.rev acc
        | Keeper_transcript_unit.Ordinary_message _ :: rest ->
          collect_cycles (msg_idx + 1) acc rest
        | Keeper_transcript_unit.Closed_tool_cycle cycle_msgs :: rest ->
          let len = List.length cycle_msgs in
          let cycle_atoms = ref Message_indices.empty in
          let all_eligible = ref true in
          for k = 0 to len - 1 do
            let i = msg_idx + k in
            if i < Array.length labels
            then (
              match labels.(i) with
              | Runtime_model_input_tail_window.Pinned -> ()
              | Runtime_model_input_tail_window.Atom idx ->
                if idx >= first_atom && not (Message_indices.mem idx already_dropped)
                then cycle_atoms := Message_indices.add idx !cycle_atoms
                else all_eligible := false)
          done;
          let next_acc =
            if !all_eligible && not (Message_indices.is_empty !cycle_atoms)
            then !cycle_atoms :: acc
            else acc
          in
          collect_cycles (msg_idx + len) next_acc rest
      in
      let eligible_cycles = collect_cycles 0 [] closed_prefix in
      let cycle_count = List.length eligible_cycles in
      if cycle_count = 0
      then []
      else (
        let target_cycles = max 1 (cycle_count / 2) in
        let rec pick picked_cycles picked_atoms = function
          | [] -> picked_atoms
          | _ when picked_cycles >= target_cycles -> picked_atoms
          | cycle :: rest ->
            let next_atoms = Message_indices.union picked_atoms cycle in
            if remaining_count - Message_indices.cardinal next_atoms >= 1
            then pick (picked_cycles + 1) next_atoms rest
            else picked_atoms
        in
        pick 0 Message_indices.empty eligible_cycles |> Message_indices.elements))
;;

(* An empty base path turns demotion off, so no atom is below the boundary. *)
let applied_demote_before ~base_path ~demote_before =
  if String.equal base_path "" then 0 else demote_before
;;

let demotion_plan ?completed_arguments ?min_result_bytes ~measure_message_bytes
      ~measure_wire_bytes ~base_path ~sent_from ~demote_before messages =
  if String.equal base_path ""
  then { Keeper_model_input_demotion.messages; pending = [] }
  else Keeper_model_input_demotion.plan ?completed_arguments ?min_result_bytes
      ~measure_message_bytes ~measure_wire_bytes ~sent_from ~demote_before messages
;;

(* Where a request's carried range opens (RFC keeper-context-window-in-tokens
   §13.4, §13.6; RFC librarian-lifecycle §4.10), from values the caller read:
   where the Memory writer has read to in this history, else a seed this
   history still opens with the same message, else where the last completed
   turn on this history ended. A Librarian point yields to a later start the
   provider accepted on this history: the newest response-observed turn
   record, or the turn boundary a size refusal moved this turn to. That start
   never passes this turn's boundary. Nothing else chooses the start: the
   turn's composition and the next-request forecast both ask here, so the
   forecast shows the start the request will have. A seed this history does
   not hold is dropped and returned with the reason. *)
type range_start =
  | From_covered of Keeper_turn_continuity.covered
  | Past_librarian_point of
      { point : Keeper_turn_continuity.covered
      ; accepted : Keeper_carried_front.seed
      }
  | From_seed of Keeper_carried_front.seed
  | From_turn_boundary of Keeper_carried_front.turn_start

type start_choice =
  { start : range_start
  ; outlived_seed : (Keeper_carried_front.seed * Keeper_carried_front.dropped_front) option
  ; moved_at_max_context : Keeper_carried_front.seed option
  }

(* The Librarian point a request's continuity stands on, if any. *)
let librarian_point_of (continuity : Keeper_turn_continuity.continuity option) =
  match continuity with
  | Some (Keeper_turn_continuity.Covered covered) -> Some covered
  | Some Keeper_turn_continuity.No_read_end | None -> None
;;

(* Rule 7 of RFC librarian-lifecycle §4.10: an accepted start is at most
   this turn's boundary, so the atoms since the last completed turn always
   ride. A start past it is moved back to it, named by the message that
   opens the boundary atom; a boundary this history does not name keeps no
   accepted start. A front rule 8 moved this turn to where it began is
   bounded by where it began instead, or by the boundary when that is not
   known: rule 8 runs only after a range opened at the boundary was refused
   as too large, so pulling its front back would send that range again. An
   unknown boundary bounds nothing, and the projection still carries the
   newest atom ({!Keeper_carried_front.clamp}). *)
let within_turn_boundary ~history_digest_at ~turn_boundary ~this_turn_start
      (seed : Keeper_carried_front.seed) =
  match seed.front, turn_boundary with
  | Model_input_front.At_atom _, Keeper_carried_front.Turn_boundary { end_atom } ->
    let bound =
      match seed.source with
      | Keeper_carried_front.This_turn_start_after_refusal ->
        Option.fold ~none:end_atom ~some:(Int.max end_atom) this_turn_start
      | Keeper_carried_front.Ledger | Keeper_carried_front.Turn_record _
      | Keeper_carried_front.Turn_start_after_refusal
      | Keeper_carried_front.Turn_start_at_max_context
      | Keeper_carried_front.Librarian_point_at_max_context -> end_atom
    in
    if seed.first_atom > bound
    then
      Option.map
        (fun front_digest -> { seed with first_atom = bound; front = Model_input_front.At_atom front_digest })
        (history_digest_at bound)
    else Some seed
  | (Model_input_front.After_history _ | Model_input_front.Empty_history),
    Keeper_carried_front.Turn_boundary _
  | (Model_input_front.At_atom _ | Model_input_front.After_history _ | Model_input_front.Empty_history),
    Keeper_carried_front.Turn_boundary_unknown _ ->
    Some seed
;;

(* RFC librarian-lifecycle §4.10, rules 1 and 2: a Librarian point yields to
   a start the provider accepted past it. A window that stays holds its
   accepted start behind the point too: the point
   moves the window only when the window moves, so the prefix the provider
   cached stays. [window_held_at] is where the held window opened. *)
let from_librarian_point ~window_held_at ~accepted ~history_digest_at ~turn_boundary
      ~this_turn_start (point : Keeper_turn_continuity.covered) =
  let past_point =
    Option.bind accepted (fun seed ->
      match Keeper_carried_front.for_history ~digest_at:history_digest_at seed with
      | Error (_ : Keeper_carried_front.dropped_front) -> None
      | Ok seed -> within_turn_boundary ~history_digest_at ~turn_boundary ~this_turn_start seed)
  in
  match past_point with
  | Some seed
    when seed.Keeper_carried_front.first_atom > point.Keeper_turn_continuity.end_atom
         || Option.equal Int.equal window_held_at (Some seed.Keeper_carried_front.first_atom) ->
    Past_librarian_point { point; accepted = seed }
  | Some (_ : Keeper_carried_front.seed) | None -> From_covered point
;;

(* The size signal. The window the pair's ledger last carried passes the
   request's input limit, the window less the output the request reserves,
   so it moves before the request goes out: to the end of what the
   Librarian read when that lies past the window, else to the turn boundary.
   It is read at a turn's first request, where the window is taken to reach
   what the next turn grows to ([past_max_context]). A turn that grows past
   the limit later closes at a tool boundary ([closing_at_input_limit]), and
   the next turn's first request reads the signal. A refusal that is not
   typed fails the turn instead of moving the window. Every value is one the
   provider counted or the operator declared, and an unknown one gives no
   signal. *)
type past_max_context =
  { window_first_atom : int
  ; moved_to : Keeper_carried_front.seed
  ; peak_tokens : int
  ; input_limit : Llm_provider.Input_budget.t
  }

(* Where a window the request is taken to carry [peak_tokens] of moves, when
   that passes [input_limit]. A window that opens at or past the turn
   boundary has nowhere to go: the move never cuts into the turn in hand
   (rule 7 of RFC librarian-lifecycle §4.10). *)
let window_past_input_limit ~input_limit ~peak_tokens ~continuity ~history_digest_at
      ~turn_boundary (ledger : Keeper_model_input_ledger.t) =
  let open Option.Syntax in
  let* end_atom =
    match turn_boundary with
    | Keeper_carried_front.Turn_boundary { end_atom } -> Some end_atom
    | Keeper_carried_front.Turn_boundary_unknown _ -> None
  in
  let window_first_atom = ledger.last.first_atom in
  (* The end of what the Librarian read, when it lies past the window: the
     atoms the move drops are then in memory. Else the turn boundary. *)
  let moved_to_atom, source =
    match Option.map (fun (point : Keeper_turn_continuity.covered) -> point.Keeper_turn_continuity.end_atom) (librarian_point_of continuity) with
    | Some point_end when point_end > window_first_atom ->
      point_end, Keeper_carried_front.Librarian_point_at_max_context
    | Some (_ : int) | None -> end_atom, Keeper_carried_front.Turn_start_at_max_context
  in
  if peak_tokens > Llm_provider.Input_budget.to_int input_limit
     && end_atom > window_first_atom
     && Keeper_model_input_ledger.holds ~digest_at:history_digest_at ledger
  then
    Option.map
      (fun front_digest ->
         { window_first_atom
         ; moved_to =
             { Keeper_carried_front.first_atom = moved_to_atom
             ; front = Model_input_front.At_atom front_digest
             ; source
             }
         ; peak_tokens
         ; input_limit
         })
      (history_digest_at moved_to_atom)
  else None
;;

let past_max_context
      ~(input_limit : Llm_provider.Input_budget.t option)
      ~finished_turn ~continuity ~history_digest_at ~turn_boundary
      (ledger : Keeper_model_input_ledger.t option) =
  let open Option.Syntax in
  let* ledger = ledger in
  let* input_limit = input_limit in
  (* While the ledger cannot say the next turn's peak (no turn's growth
     measured yet, or no first count for a turn left as markers), the last
     request's own provider count stands in for it: a window whose last
     request already passed [input_limit] moves. Carried whole, that count is
     the least the next request can be. Left as markers, the next request can
     come out smaller, by an amount the ledger has not measured; the window
     moves all the same. {!Keeper_model_input_ledger.next_turn_peak} is left
     as it is, so [held_window] still requires a peak the ledger can say. *)
  let* peak_tokens =
    match Keeper_model_input_ledger.next_turn_peak ~finished_turn ledger with
    | Some _ as peak -> peak
    | None -> Keeper_model_input_ledger.last_input_tokens ledger
  in
  window_past_input_limit ~input_limit ~peak_tokens ~continuity ~history_digest_at
    ~turn_boundary ledger
;;

(* What a window that stays keeps where it last sent it. *)
type held_window =
  { window_opened_at : int
  ; markers_before : int
  ; working_state : Keeper_model_input_ledger.working_state option
  }

(* At a turn's first request a window holds only while the size signal
   watches it. Without the signal, a window whose start never moves grows
   until the provider refuses it. Later in the turn it holds where the
   turn's last request opened it, which the ledger records. *)
let held_window ~opens_turn ~(input_limit : Llm_provider.Input_budget.t option) ~finished_turn
      ~history_digest_at (ledger : Keeper_model_input_ledger.t option) =
  match ledger with
  | None -> None
  | Some ledger ->
    let watched =
      (not opens_turn)
      || (Option.is_some input_limit
          && Option.is_some (Keeper_model_input_ledger.next_turn_peak ~finished_turn ledger))
    in
    if watched && Keeper_model_input_ledger.holds ~digest_at:history_digest_at ledger
    then
      Some
        { window_opened_at = ledger.last.first_atom
        ; markers_before = ledger.last.demote_before
        ; working_state = ledger.last.working_state
        }
    else None
;;

(* The atom a start opens the carried range at, before the projection clamps
   it to the newest atom; [None] for an unknown boundary, which names none. *)
let range_opening_atom = function
  | From_covered { end_atom; Keeper_turn_continuity.working_state = _ } -> Some end_atom
  | Past_librarian_point { accepted; _ } -> Some accepted.Keeper_carried_front.first_atom
  | From_seed seed -> Some seed.Keeper_carried_front.first_atom
  | From_turn_boundary (Keeper_carried_front.Turn_boundary { end_atom }) -> Some end_atom
  | From_turn_boundary (Keeper_carried_front.Turn_boundary_unknown _) -> None
;;

(* Whether [start] opens the range where the ledger's last request opened
   it: the window stays. *)
let stays_at ~opened_at start =
  Option.equal Int.equal (range_opening_atom start) (Some opened_at)
;;

let choose_range_start ~past_max_context ~held_window ~continuity ~front ~accepted
      ~history_digest_at ~turn_boundary ~this_turn_start =
  let window_held_at =
    Option.map (fun (held : held_window) -> held.window_opened_at) held_window
  in
  let choose ~front ~accepted =
    let chosen ?outlived_seed start = { start; outlived_seed; moved_at_max_context = None } in
    match librarian_point_of continuity with
    | Some point ->
      let point = Keeper_turn_continuity.holding_turn ~turn_start:this_turn_start point in
      chosen
        (from_librarian_point ~window_held_at ~accepted ~history_digest_at ~turn_boundary
           ~this_turn_start point)
    | None ->
      (match front with
       | None -> chosen (From_turn_boundary turn_boundary)
       | Some seed ->
         (match Keeper_carried_front.for_history ~digest_at:history_digest_at seed with
          | Ok seed -> chosen (From_seed seed)
          | Error dropped ->
            chosen ~outlived_seed:(seed, dropped) (From_turn_boundary turn_boundary)))
  in
  let choice = choose ~front ~accepted in
  (* The signal moves only a window that stays: a start that opens anywhere
     but where the ledger's window opened has moved it already, to a
     Librarian point past it or to a front a refusal held. The moved front
     replaces the seed on both paths, so the read end's working state still
     rides ahead of it, and the caller holds it for the rest of the turn. *)
  match past_max_context with
  | Some { window_first_atom; moved_to; _ }
    when stays_at ~opened_at:window_first_atom choice.start ->
    { (choose ~front:(Some moved_to) ~accepted:(Some moved_to)) with
      moved_at_max_context = Some moved_to
    }
  | Some _ | None -> choice
;;

let range_start_origin = function
  | From_covered { end_atom; Keeper_turn_continuity.working_state = _ } -> Keeper_carried_front.Covered { end_atom }
  | Past_librarian_point { accepted = seed; point = _ } | From_seed seed ->
    Keeper_carried_front.Carried seed.Keeper_carried_front.source
  | From_turn_boundary (Keeper_carried_front.Turn_boundary { end_atom }) ->
    Keeper_carried_front.Turn_start { end_atom }
  | From_turn_boundary (Keeper_carried_front.Turn_boundary_unknown { reason }) ->
    Keeper_carried_front.Turn_start_unknown { reason }
;;

(* The working state that rides ahead of a start's range: the one the writer
   committed with the read end the start stands on, which stands in for the
   atoms before that read end, and none for any other start. The one place a
   request reads the Librarian's working state. *)
let current_working_state ({ Keeper_turn_continuity.working_state; end_atom } : Keeper_turn_continuity.covered) =
  Option.map
    (fun committed ->
       { Keeper_model_input_ledger.text = Keeper_turn_continuity.working_state_text committed; read_end = end_atom })
    working_state
;;

(* Reuse the window's original text only while a Librarian point
   backs the request. A seed can have the same atom after a stop. *)
let carried_working_state ~held_window start =
  let point =
    match start with
    | From_covered point | Past_librarian_point { point; _ } -> Some point
    | From_seed _ | From_turn_boundary _ -> None
  in
  let staying =
    match held_window with
    | Some { window_opened_at; working_state; _ } when stays_at ~opened_at:window_opened_at start ->
      Some working_state
    | Some _ | None -> None
  in
  Librarian_observation_laws.Turn.working_state current_working_state point staying
;;

let working_state_message text : Agent_core.Types.message =
  { origin = Llm_provider.Types.Agent_instruction;  role = Agent_core.Types.User
  ; content = [ Agent_core.Types.Text text ]
  ; name = None; tool_call_id = None
  ; metadata = Runtime_model_input_tail_window.working_state_metadata
  }
;;

(* The range [start] opens over [messages] of [atom_count] atoms, with
   [working_state] ahead of it when there is one, standing in for the atoms
   before it. Without one, the omission preamble says older turns are left
   out. A Librarian point may leave no history atom at all: a Librarian that
   has read everything, which is the only state a purge leaves it in. A seed
   or a turn boundary always carries the newest atom
   ({!Keeper_carried_front.clamp}); an unknown boundary carries that atom
   alone. *)
let projection_start ~atom_count = function
  | From_covered { end_atom; Keeper_turn_continuity.working_state = _ } -> end_atom, true
  | Past_librarian_point { accepted = seed; _ } | From_seed seed ->
    ( Keeper_carried_front.clamp_seed ~atom_count seed
    , Model_input_front.permits_empty seed.Keeper_carried_front.front )
  | From_turn_boundary (Keeper_carried_front.Turn_boundary { end_atom }) ->
    Keeper_carried_front.clamp ~atom_count end_atom, false
  | From_turn_boundary (Keeper_carried_front.Turn_boundary_unknown _) ->
    Keeper_carried_front.newest_atom ~atom_count, false
;;

let range_first_atom ~atom_count start =
  let first_atom, allow_empty_history = projection_start ~atom_count start in
  Runtime_model_input_tail_window.first_kept_atom ~allow_empty_history ~atom_count ~first_atom
;;

(* Whether [anchor] covers an atom of [messages] at or past [read_end], one
   a working state that ends at [read_end] does not stand in for. The
   boundary is placed as it was written
   ({!Keeper_compaction_atom.covered_end}): one this list does not hold
   covers nothing here. *)
let anchor_covers_past ~read_end (anchor : Keeper_compaction.compaction_anchor) messages =
  match
    Keeper_compaction_atom.covered_end
      anchor.coverage.Keeper_compaction_atom.through
      (Keeper_compaction_atom.atoms_of_messages messages)
  with
  | Keeper_compaction_atom.Covers_through last -> last >= read_end
  | Keeper_compaction_atom.Covers_none | Keeper_compaction_atom.Not_in_list -> false
;;

(* Whether [anchor] stands in for an atom the request leaves out and
   [working_state] does not stand in for. A working state stands in for the
   atoms before its read end, so a range that opens past that read end
   leaves the atoms between them to the anchor, when it covers one. Without
   a working state the anchor stands in for every atom left out, a completed
   tool round the turn dropped from its own atoms included, and a tail's
   messages before its base ([first_message] past 0). Under a working
   state a dropped round alone does not bring the anchor: whether the anchor
   covers that round is not read here. *)
let anchor_rides
      ~working_state ~first_message ~first_atom ~has_dropped_current_turn_atoms anchor messages =
  match (working_state : Keeper_model_input_ledger.working_state option) with
  | None -> first_atom > 0 || first_message > 0 || has_dropped_current_turn_atoms
  | Some { Keeper_model_input_ledger.read_end; text = _ } ->
    first_atom > read_end && anchor_covers_past ~read_end anchor messages
;;

(* The range [start] opens over [messages] of [atom_count] atoms. Ahead of
   it ride what stands in for the atoms it leaves out: [working_state] when
   there is one, then the compaction anchor when it stands in for an atom
   the working state does not ({!anchor_rides}). With neither, the omission
   preamble says older turns are left out. A Librarian point may leave no
   history atom at all: a Librarian that has read everything, which is the
   only state a purge leaves it in. A seed or a turn boundary always carries
   the newest atom ({!Keeper_carried_front.clamp}); an unknown boundary
   carries that atom alone. The second result says whether the anchor rode. *)
let project_range_start_with_anchor
      ?compaction_anchor
      ~first_message
      ~has_dropped_current_turn_atoms
      ~working_state
      ~measure_message_bytes
      ~atom_count
      start
      messages
  =
  (* The same first atom the composition planned from: the plan leaves the
     atoms before it unmeasured because this projection never sends them. *)
  let first_atom, allow_empty_history = projection_start ~atom_count start in
  let anchor_ahead =
    match compaction_anchor with
    | Some anchor
      when anchor_rides
             ~working_state ~first_message ~first_atom ~has_dropped_current_turn_atoms anchor
             messages ->
      [ Keeper_compaction.anchor_to_message anchor ]
    | Some _ | None -> []
  in
  let working_state_ahead =
    match (working_state : Keeper_model_input_ledger.working_state option) with
    | Some { Keeper_model_input_ledger.text; read_end = _ } -> [ working_state_message text ]
    | None -> []
  in
  let projected =
    match working_state_ahead @ anchor_ahead with
    | [] ->
      Runtime_model_input_tail_window.project_from_atom
        ~allow_empty_history ~first_message ~measure_message_bytes ~first_atom messages
    | _ :: _ as ahead ->
      Runtime_model_input_tail_window.project_from_atom
        ~allow_empty_history ~history_already_announced:true ~first_message ~measure_message_bytes
        ~first_atom
        (ahead @ messages)
  in
  projected, (match anchor_ahead with [] -> false | _ :: _ -> true)
;;

let project_range_start
      ?compaction_anchor
      ~first_message
      ~working_state
      ~measure_message_bytes
      ~atom_count
      start
      messages
  =
  fst
    (project_range_start_with_anchor
       ?compaction_anchor
       ~first_message
       ~has_dropped_current_turn_atoms:false
       ~working_state
       ~measure_message_bytes
       ~atom_count
       start
       messages)
;;

(* Whether a range that left [first_atom] atoms out left one out that
   [working_state] does not stand in for: an anchor committed after the
   range was composed belongs in it. A tail leaves out its messages before
   the base ([first_message] past 0) too. *)
let leaves_out_past_working_state
      ~(working_state : Keeper_model_input_ledger.working_state option) ~first_message ~first_atom =
  match working_state with
  | None -> first_atom > 0 || first_message > 0
  | Some { Keeper_model_input_ledger.read_end; text = _ } -> first_atom > read_end
;;

let drop_atoms_from_projection
      ~measure_message_bytes
      ~dropped_atoms
      ~source_labelled
      (projection : Runtime_model_input_tail_window.projection)
  =
  if Message_indices.is_empty dropped_atoms
  then projection, None
  else (
    let retained_source_labels =
      List.filter_map
        (fun ((_ : Agent_core.Types.message), label) ->
           match label with
           | Runtime_model_input_tail_window.Pinned -> Some label
           | Runtime_model_input_tail_window.Atom idx ->
             if idx >= projection.Runtime_model_input_tail_window.dropped_atoms
             then Some label
             else None)
        source_labelled
    in
    let retained_count = List.length retained_source_labels in
    let projected_count = List.length projection.messages in
    let prefix_count = projected_count - retained_count in
    if prefix_count < 0
    then projection, None
    else (
      let rec split_prefix n acc xs =
        if n <= 0
        then List.rev acc, xs
        else (
          match xs with
          | [] -> List.rev acc, []
          | x :: rest -> split_prefix (n - 1) (x :: acc) rest)
      in
      let prefix, tail = split_prefix prefix_count [] projection.messages in
      let filtered_tail =
        List.fold_left2
          (fun acc msg label ->
             match label with
             | Runtime_model_input_tail_window.Pinned -> msg :: acc
             | Runtime_model_input_tail_window.Atom idx ->
               if Message_indices.mem idx dropped_atoms then acc else msg :: acc)
          []
          tail
          retained_source_labels
        |> List.rev
      in
      let messages = prefix @ filtered_tail in
      let bytes =
        List.fold_left (fun sum msg -> sum + measure_message_bytes msg) 0 messages
      in
      { projection with messages }, Some bytes))
;;

(* Where the results and arguments of turns that ended go as markers: below
   the turn boundary, and below the boundary of the ledger's last request
   when the range opens where that request opened it and that boundary lies
   further. It lies further in two cases: the dispatch cannot name the turn
   boundary, or a size refusal earlier in the open turn moved it into the
   turn. Only the boundary is kept. Below it the plan still leaves results
   under [aged_result_min_bytes] whole, which a refusal's resend had sent as
   markers, and an unknown turn boundary binds no arguments. A range that
   opens elsewhere, or a dispatch with no ledger to read, has the turn
   boundary alone. *)
let finished_boundary ~held_window ~start ~atom_count ~turn_boundary =
  let finished = finished_turn_atoms ~atom_count turn_boundary in
  match held_window with
  | Some { window_opened_at; markers_before; _ } when stays_at ~opened_at:window_opened_at start ->
    Int.max finished (Keeper_carried_front.clamp ~atom_count markers_before)
  | Some _ | None -> finished
;;

let compose_carried_model_input_internal
      ?continuity
      ?compaction_anchor
      ?completed_arguments
      ?past_max_context
      ?held_window
      ?(finished_turn_results = Finished_turns_verbatim)
      ?(images = Keeper_model_input_image_handle.Every_image_as_pixels)
      ?this_turn_start
      ?(same_turn_result_as_pointer = fun (_ : string) -> false)
      ?(in_turn_demotion = No_in_turn_demotion)
      ?(dropped_current_turn_atoms = [])
      ?(auto_bind_closed_arguments = true)
      ~measure_message_bytes
      ~measure_wire_bytes
      ~(front : Keeper_carried_front.seed option)
      ~(accepted : Keeper_carried_front.seed option)
      ~(history_digest_at : int -> string option)
      ~first_message
      ~current_turn_results
      ~base_path
      ~turn_boundary
      messages
  =
  let source_labelled, history_atom_count = Runtime_model_input_tail_window.annotate messages in
  let dropped_atoms = Message_indices.of_list dropped_current_turn_atoms in
  (* A front whose index this history does not open with the same message
     names no atom of it: the history is shorter than the front, or a purge
     rewrote the message that opens it. The request starts over as with no front
     rather than carrying the newest atom alone from a position that would
     never widen again. A history that only lost an unsaved attempt's tail
     keeps the position. *)
  let { start; outlived_seed; moved_at_max_context } =
    choose_range_start ~past_max_context ~held_window ~continuity ~front ~accepted
      ~history_digest_at ~turn_boundary ~this_turn_start
  in
  (* A result whose text repeats an earlier result of its own turn leaves as
     a pointer to that turn's first transmitted one, for the tools that declare it
     (RFC-0510). It runs after the range start is chosen, because the carried
     position is a digest of the checkpoint history as stored, and before the
     demotion plan: the plan then sees the pointer, which is below
     [aged_result_min_bytes], and leaves it, so a pointer is the same text
     while its turn runs and after the turn ended. Planned first, the repeat
     would go as the whole text during its turn and as a blob marker after.
     The atoms, the messages and every block but the replaced results are
     the ones [messages] holds. *)
  let first_atom, _allow_empty_history = projection_start ~atom_count:history_atom_count start in
  let source_labels = Large_array.of_list (List.map snd source_labelled) in
  let is_transmitted index =
    match source_labels.(index) with
    | Runtime_model_input_tail_window.Pinned -> true
    | Runtime_model_input_tail_window.Atom atom ->
      atom >= first_atom && not (Message_indices.mem atom dropped_atoms)
  in
  let messages =
    Keeper_same_turn_result_stub.apply
      ~is_transmitted
      ~enabled:same_turn_result_as_pointer
      ~min_bytes:aged_result_min_bytes
      messages
  in
  (* The images of turns that ended go as handles below the same boundary as
     the results of those turns ([finished_boundary]), whatever their size and
     on every request of the turn, a size refusal's resend included. Then an
     image the request already carries as pixels goes as a handle where it
     comes again, among the messages it transmits ([is_transmitted]); after
     the first step only the running turn has pixels to repeat. This runs
     before the plan, so the window measures the handles. The plan leaves a
     handle as it is: a marker would carry a 64-character address and the
     first 200 bytes of the handle, which is longer than the handle. *)
  let messages =
    match images with
    | Keeper_model_input_image_handle.Every_image_as_pixels -> messages
    | Keeper_model_input_image_handle.Images_as_handles ->
      Keeper_model_input_image_handle.ended_turns
        ~before:(finished_boundary ~held_window ~start ~atom_count:history_atom_count ~turn_boundary)
        messages
      |> Keeper_model_input_image_handle.repeats ~is_transmitted
  in
  (* The resend that answers a size refusal demotes every atom of the refused
     request with the completed arguments the attempt bound: the resend is the
     smallest this range can carry, and the attempt's later requests keep the
     same markers. Any other request carries what the range already sent,
     unchanged (RFC-0363 §3.4.1), but for the results and arguments of turns
     that ended when the caller asks for them as markers: they change on the
     first request after their turn ended ([finished_boundary]). *)
  let plan_started = Mtime_clock.now () in
  let planned, demote_before =
    match in_turn_demotion with
    | Demote_closed_current_turn_tools { refused_atom_count }
    | Demote_and_preview_closed_current_turn_tools { refused_atom_count } ->
      let bounded_demote_before = Int.min refused_atom_count history_atom_count in
      let effective_completed_arguments =
        match completed_arguments with
        | Some _ -> completed_arguments
        | None when auto_bind_closed_arguments && not (String.equal base_path "") ->
          (match
             Keeper_model_input_demotion.bind_closed_arguments_in_messages
               ~demote_before:bounded_demote_before
               messages
           with
           | Ok closed_args -> Some closed_args
           | Error (_ : Keeper_transcript_unit.structural_error) -> None)
        | None -> None
      in
      let blob_planned =
        demotion_plan ?completed_arguments:effective_completed_arguments
          ~measure_message_bytes ~measure_wire_bytes ~base_path ~sent_from:first_atom
          ~demote_before:bounded_demote_before messages
      in
      let planned =
        match in_turn_demotion with
        | Demote_closed_current_turn_tools _ -> blob_planned
        | Demote_and_preview_closed_current_turn_tools _ ->
          let previewed, _changed =
            Keeper_model_input_demotion.preview_fallback_closed_tool_bodies
              ~demote_before:bounded_demote_before
              ~measure_message_bytes
              blob_planned.Keeper_model_input_demotion.messages
          in
          { blob_planned with messages = previewed }
        | No_in_turn_demotion -> blob_planned
      in
      planned, applied_demote_before ~base_path ~demote_before:bounded_demote_before
    | No_in_turn_demotion ->
      (match current_turn_results with
       | Current_turn_verbatim ->
         (match finished_turn_results with
          | Finished_turns_verbatim -> { Keeper_model_input_demotion.messages; pending = [] }, 0
          | Finished_turns_as_markers ->
            let finished =
              finished_boundary ~held_window ~start ~atom_count:history_atom_count ~turn_boundary
            in
            ( demotion_plan ?completed_arguments ~min_result_bytes:aged_result_min_bytes ~measure_message_bytes
                ~measure_wire_bytes
                ~base_path ~sent_from:first_atom ~demote_before:finished messages
            , applied_demote_before ~base_path ~demote_before:finished ))
       | Current_turn_demoted { refused_atom_count } ->
         ( demotion_plan ?completed_arguments ~measure_message_bytes ~measure_wire_bytes ~base_path
             ~sent_from:first_atom ~demote_before:refused_atom_count messages
         , applied_demote_before ~base_path ~demote_before:refused_atom_count ))
  in
  (* What the plan cost (RFC keeper-checkpoint-cost-follows-what-a-turn-touches,
     S3c2d). The plan demotes results from [first_atom] up to [demote_before]:
     the projection below opens at that same atom, so a message before it is
     never sent and the plan leaves it unmeasured. The preview fallback of a
     size-refusal resend still walks every closed message below
     [demote_before]; that resend is rare and its time is in [plan_ms]. *)
  let plan_cost =
    let plan_ms = Mtime.Span.to_float_ns (Mtime.span plan_started (Mtime_clock.now ())) /. 1_000_000. in
    let below bound =
      Array.fold_left
        (fun count -> function
           | Runtime_model_input_tail_window.Atom atom when atom < bound -> count + 1
           | Runtime_model_input_tail_window.Atom _ | Runtime_model_input_tail_window.Pinned -> count)
        0 source_labels
    in
    let skipped = below (Int.min demote_before first_atom) in
    { plan_ms
    ; planned_messages = below demote_before - skipped
    ; skipped_messages = skipped
    ; compositions = 1
    }
  in
  (* A response-observed persisted seed is evidence for the range it names.
     Composition consumes that evidence; it does not reinterpret the prior
     outcome as a size refusal. A size refusal of this range is answered
     after the attempt: with no continuity by the in-turn ladder, which owns
     any further move toward the newest atom; otherwise by one resend from
     the turn boundary ([turn_boundary_resend_sequence]). *)
  let working_state = carried_working_state ~held_window start in
  let (projection, transmitted_bytes), anchor_ahead =
    project_range_start_with_anchor
      ?compaction_anchor
      ~first_message
      ~has_dropped_current_turn_atoms:(not (Message_indices.is_empty dropped_atoms))
      ~working_state
      ~measure_message_bytes
      ~atom_count:history_atom_count
      start
      planned.Keeper_model_input_demotion.messages
  in
  let projection, transmitted_bytes =
    match
      drop_atoms_from_projection ~measure_message_bytes ~dropped_atoms ~source_labelled projection
    with
    | projection, Some bytes -> projection, bytes
    | projection, None -> projection, transmitted_bytes
  in
  { planned
  ; plan_cost
  ; projection
  ; transmitted_bytes
  ; history_atom_count
  ; origin = range_start_origin start
  ; outlived_seed
  ; demote_before
  ; working_state
  ; anchor_ahead
  ; moved_at_max_context
  }
;;

let compose_carried_model_input
      ?continuity
      ?compaction_anchor
      ?completed_arguments
      ?past_max_context
      ?held_window
      ?finished_turn_results
      ?images
      ?this_turn_start
      ?same_turn_result_as_pointer
      ?in_turn_demotion
      ?dropped_current_turn_atoms
      ~measure_message_bytes
      ~measure_wire_bytes
      ~front
      ~accepted
      ~history_digest_at
      ~first_message
      ~current_turn_results
      ~base_path
      ~turn_boundary
      messages
  =
  compose_carried_model_input_internal
    ?continuity
    ?compaction_anchor
    ?completed_arguments
    ?past_max_context
    ?held_window
    ?finished_turn_results
    ?images
    ?this_turn_start
    ?same_turn_result_as_pointer
    ?in_turn_demotion
    ?dropped_current_turn_atoms
    ~auto_bind_closed_arguments:true
    ~measure_message_bytes
    ~measure_wire_bytes
    ~front
    ~accepted
    ~history_digest_at
    ~first_message
    ~current_turn_results
    ~base_path
    ~turn_boundary
    messages
;;

(* Whether demoting the refused request's tool results changes it: the same
   range composed under [Current_turn_demoted], against the range it composed,
   both measured with the plan's placeholders, which no stored marker exceeds.
   Fewer bytes means the resend differs from the refused request on this
   lane's wire too: a result body leaves as a marker only when this lane's
   encoder sends fewer bytes with it ([Keeper_model_input_demotion.plan]), so
   a body the lane does not send never counts. Equal means there is nothing
   to demote in it. The answer is the refused request's atom count, the
   boundary the demotion moves past. *)
let current_turn_demotion ~(refused : composed) ~(demoted : composed) =
  if demoted.transmitted_bytes < refused.transmitted_bytes
  then Some refused.history_atom_count
  else None
;;
