(** Bounded transmission view over provider-bound history — see the
    interface for the contract (#26535, #26551). *)

let messages_per_window = 120
let preamble_marker_key = "masc.model_input_tail_window.v1"

let preamble_text =
  "[context window] Older turns of this conversation are omitted from this \
   request. The full history is preserved in the durable checkpoint and \
   surfaces through the memory system when relevant."

let preamble_message : Agent_core.Types.message =
  { origin = Llm_provider.Types.Agent_instruction; role = Agent_core.Types.User
  ; content = [ Agent_core.Types.Text preamble_text ]
  ; name = None
  ; tool_call_id = None
  ; metadata = [ (preamble_marker_key, `Bool true) ]
  }
;;

let is_synthetic_preamble (message : Agent_core.Types.message) =
  message.origin = Agent_core.Types.Agent_instruction &&
  match List.assoc_opt preamble_marker_key message.metadata with
  | Some (`Bool true) -> true
  | Some _ | None -> false
;;

(* The Librarian working state opens a summarized range
   ([Keeper_turn_driver_try_provider]) and must survive every cut, like the
   per-turn context. It is not that context: AGENT_CORE appends the per-turn
   carrier once per provider round and [Keeper_agent_prompt_metrics] expects
   exactly one, so a working state under the carrier's tag read as a second
   carrier, or as a carrier the params hook never announced, on every
   request that carried one (10,864 warnings on 2026-09-22, every turn
   record of those keepers without an input composition). *)
let working_state_marker_key = "masc.librarian_working_state.v1"
let working_state_metadata = [ (working_state_marker_key, `Bool true) ]

let is_working_state (message : Agent_core.Types.message) =
  message.origin = Agent_core.Types.Agent_instruction
  && List.mem_assoc working_state_marker_key message.metadata
;;

let compaction_anchor_marker_key = Llm_provider.Prompt_cache_boundary.compaction_anchor_marker_key
let compaction_anchor_metadata = [ (compaction_anchor_marker_key, `Bool true) ]

let is_untyped_compaction_anchor (msg : Agent_core.Types.message) =
  (msg.origin = Agent_core.Types.Agent_instruction || msg.origin = Historical_system_context)
  && List.assoc_opt "masc.compaction_anchor.v1" msg.metadata = Some (`Bool true)
;;

let is_compaction_anchor (msg : Agent_core.Types.message) =
  Llm_provider.Prompt_cache_boundary.is_compaction_anchor msg
  || is_untyped_compaction_anchor msg
;;

let for_compaction_replay messages =
  if List.exists is_untyped_compaction_anchor messages then
    List.map
      (fun (msg : Agent_core.Types.message) ->
         if is_untyped_compaction_anchor msg then
           ({ origin = Outside_context; role = User; name = None; tool_call_id = None
            ; metadata = compaction_anchor_metadata
            ; content = [ Text "Earlier turns are available in the Keeper compaction archive." ]
            } : Agent_core.Types.message)
         else msg)
      messages
  else messages
;;

type budget_error =
  | Reservation_exceeds_capacity of
      { capacity_bytes : int
      ; reserved_bytes : int
      ; undroppable_bytes : int
      }
  | Newest_atom_exceeds_available of
      { available_bytes : int
      ; newest_atom_bytes : int
      }

type projection =
  { messages : Agent_core.Types.message list
  ; dropped_atoms : int
  ; atom_count : int
  }

type window_observation =
  { transmitted_atoms : int
  ; model_input_front : Model_input_front.Stored.t
  }

(* Empty carriage records the end of the offered history. It must replace
   the preceding projection even when an overflow retry carries no atom. *)
let observe ~witness_at ~history_atom_count (projection : projection) =
  let transmitted_atoms = projection.atom_count - projection.dropped_atoms in
  let front =
    if transmitted_atoms > 0
    then (
      let first_atom = history_atom_count - transmitted_atoms in
      Option.map
        (fun witness ->
           if first_atom = 0
           then Model_input_front.Stored.From_first_atom witness
           else Model_input_front.Stored.At_atom witness)
        (witness_at first_atom))
    else if history_atom_count = 0
    then Some Model_input_front.Stored.Empty_history
    else
      Option.map
        (fun witness -> Model_input_front.Stored.After_history witness)
        (witness_at (history_atom_count - 1))
  in
  Option.map (fun model_input_front -> { transmitted_atoms; model_input_front }) front
;;

let budget_error_to_string = function
  | Reservation_exceeds_capacity
      { capacity_bytes; reserved_bytes; undroppable_bytes } ->
    Printf.sprintf
      "model input budget leaves no room for history: capacity_bytes=%d \
       reserved_bytes=%d undroppable_bytes=%d"
      capacity_bytes
      reserved_bytes
      undroppable_bytes
  | Newest_atom_exceeds_available { available_bytes; newest_atom_bytes } ->
    Printf.sprintf
      "newest conversation atom does not fit the model input budget: \
       available_bytes=%d newest_atom_bytes=%d"
      available_bytes
      newest_atom_bytes
;;

(* Both constructors say one thing: this candidate's declared ceiling cannot
   carry material this turn has to transmit. That is a per-candidate capacity
   bound, not a defect in the request -- keeper_turn_driver.ml states the same
   rationale for the provider-raised case, "a later lane candidate with a
   larger context window can still serve the same turn" -- so it is named with
   the constructor the lane loop already rotates on rather than a new one.

   [limit] is [None] because it is tokens (keeper_turn_runtime_budget reads it
   as [Provider_overflow { limit_tokens }]) and this window measures bytes.
   Reporting a byte figure there would be read as a token count. *)
let budget_error_to_core_error error =
  Agent_core.Error.Api
    (Llm_provider.Retry.ContextOverflow
       { message = budget_error_to_string error; limit = None })
;;

(* Current runtime host context ([System_context]), ephemeral per-request
   outside context ([Outside_context]), the Librarian working state, and the
   compaction anchor all survive cuts and are never counted as durable
   conversation atoms. Only [System_context] satisfies [is_extra_context] so
   post-tool rounds carrying only [Outside_context] (such as
   [Completion_authority]) still act as ledger token samples and do not
   reopen a turn mid-flight.
   Historical system context is ordinary replay history and may be trimmed. *)
let is_extra_context (msg : Agent_core.Types.message) =
  match msg.origin with
  | System_context -> true
  | Conversation | Historical_system_context | Recovery_instruction
  | Tool_result_followup | Agent_instruction | Outside_context -> false
;;

let is_outside_context (msg : Agent_core.Types.message) =
  match msg.origin with
  | Outside_context -> true
  | Conversation | System_context | Historical_system_context
  | Recovery_instruction | Tool_result_followup | Agent_instruction -> false
;;

let is_pinned msg =
  is_extra_context msg
  || is_outside_context msg
  || is_working_state msg
  || is_compaction_anchor msg
;;

type label =
  | Pinned
  | Atom of int

(* Label every message with its atom index, in order. [User] and [Assistant]
   open a new atom; [Tool] joins the atom of the assistant that issued the
   call, so both sides of a tool exchange always share one label. A
   historical context row, whatever role it was stored with, joins the atom
   it follows: it was sent right after that user or tool span, so a cut keeps
   both or neither and never leaves the row heading the window. A leading
   orphan run (possible only on a history that was already cut upstream of
   AGENT_CORE) becomes atom 0 so it is dropped with the first cut rather than
   transmitted headless. *)
let annotate_by message_of values =
  let labelled_rev, atom_count =
    List.fold_left
      (fun (acc, count) value ->
         let msg = message_of value in
         if is_pinned msg
         then ((value, Pinned) :: acc, count)
         else (
           match msg.role, msg.origin with
           | Agent_core.Types.Tool, _
           | (User | Assistant | System), Llm_provider.Types.Historical_system_context ->
             if count = 0
             then ((value, Atom 0) :: acc, 1)
             else ((value, Atom (count - 1)) :: acc, count)
           | System, (System_context | Conversation | Recovery_instruction
                     | Tool_result_followup | Agent_instruction | Outside_context) ->
             ((value, Pinned) :: acc, count)
           | (User | Assistant), (System_context | Conversation | Recovery_instruction
                                 | Tool_result_followup | Agent_instruction
                                 | Outside_context) ->
             ((value, Atom count) :: acc, count + 1)))
      ([], 0)
      values
  in
  (List.rev labelled_rev, atom_count)
;;

let annotate messages = annotate_by Fun.id (for_compaction_replay messages)

(* The atom's position is its index plus the message that opens it: the
   first message [annotate] labels with that index, a [User] or [Assistant]
   message (or the orphan row that heads a history cut upstream). A [Tool]
   message or historical context row that joins the atom later carries an
   index the atom already has, so it never becomes the opener. The digest is
   over the checkpoint encoding of that one message, the bytes a save writes
   for it. [annotate] keeps one entry per message in list order, so an
   opener's place in [labelled] is its message number in [messages].

   Building the value does the labelling once; each digest lookup encodes
   and hashes one message.

   [first_message] is the message number of the list's first message: 0 for
   a whole history, the base for a tail. Positions in [openers] count from
   the list's first message; every message number this module hands out or
   takes adds or removes [first_message]. *)
type openings =
  { first_message : int
  ; message_count : int
  ; atom_count : int
  ; openers : (int * Agent_core.Types.message) array
  ; labels : label array
        (* One per message, as [annotate] labels it: the questions about a
           message count (where a turn ended, where Memory read to, where a
           request starts) depend on whether the message there is pinned,
           opens an atom or joins one. *)
  }

let openings_from ~first_message messages =
  let labelled, atom_count = annotate messages in
  let openers_rev, (_ : int), (_ : int) =
    List.fold_left
      (fun (openers, next, position) (message, label) ->
         match label with
         | Atom index when index = next -> (position, message) :: openers, next + 1, position + 1
         | Atom _ | Pinned -> openers, next, position + 1)
      ([], 0, 0)
      labelled
  in
  { first_message
  ; message_count = List.length labelled
  ; atom_count
  ; openers = Array.of_list (List.rev openers_rev)
  ; labels = Array.of_list (List.map snd labelled)
  }
;;

let openings_first_message openings = openings.first_message
let openings_message_end openings = openings.first_message + openings.message_count

let openings messages = openings_from ~first_message:0 messages

let openings_atom_count openings = openings.atom_count

let opening_message openings atom =
  if atom < 0 || atom >= Array.length openings.openers
  then None
  else Some (snd openings.openers.(atom))
;;

let opening_digest openings atom =
  Option.map
    (fun message ->
       let encoded = Yojson.Safe.to_string (Agent_core.Checkpoint.message_to_json message) in
       Agent_core_sha256.(digest_string encoded |> to_hex))
    (opening_message openings atom)
;;

let opening_witness openings atom =
  Option.map
    (fun digest ->
       let position, (_ : Agent_core.Types.message) = openings.openers.(atom) in
       { Model_input_front.Stored.message = openings.first_message + position; digest })
    (opening_digest openings atom)
;;

(* The openers stand in ascending message order, one per atom. *)
let atom_opened_by openings ~message =
  let position = message - openings.first_message in
  let rec search low high =
    if low >= high
    then None
    else (
      let middle = low + ((high - low) / 2) in
      let opener, (_ : Agent_core.Types.message) = openings.openers.(middle) in
      if opener = position
      then Some middle
      else if opener < position
      then search (middle + 1) high
      else search low middle)
  in
  search 0 (Array.length openings.openers)
;;

(* A position names an atom by its index, or the end of the atoms by the
   atom count. The end's message number is the one just past the newest
   atom's opener, not the list's end: a request's list ends with the turn's
   pinned carriers, which the next list does not hold, and counting them
   would put the end past the atoms the next list opens there. Whatever
   follows the newest opener (joiners, carriers, or the next turn's atoms)
   opens no atom before that number, so it counts the same atoms on any list
   that keeps the messages up to the newest opener. *)
let message_of_position openings atom =
  let opener_number index =
    let position, (_ : Agent_core.Types.message) = openings.openers.(index) in
    openings.first_message + position
  in
  if atom >= 0 && atom < Array.length openings.openers
  then Some (opener_number atom)
  else if atom = openings.atom_count
  then
    Some
      (if openings.atom_count = 0
       then openings.first_message
       else opener_number (openings.atom_count - 1) + 1)
  else None
;;

type message_position =
  | Before_list
  | Position of int
  | Past_list

(* The atoms opened before message number [message]: the first opener at or
   after it, by a lower-bound search over the ascending openers. *)
let position_of_message openings message =
  let position = message - openings.first_message in
  if position < 0
  then Before_list
  else if position > openings.message_count
  then Past_list
  else (
    let rec lower_bound low high =
      if low >= high
      then low
      else (
        let middle = low + ((high - low) / 2) in
        let opener, (_ : Agent_core.Types.message) = openings.openers.(middle) in
        if opener < position then lower_bound (middle + 1) high else lower_bound low middle)
    in
    Position (lower_bound 0 (Array.length openings.openers)))
;;

(* The atom of the first message at or after [message] that is not pinned: a
   count that ends on a joiner gives the atom it joins. The same reading as
   [first_atom_at_or_after], on a list that may start past message 0. *)
let atom_at_or_after openings ~message =
  let position = message - openings.first_message in
  if position < 0
  then Before_list
  else if position > openings.message_count
  then Past_list
  else (
    let rec scan index =
      if index >= openings.message_count
      then openings.atom_count
      else (
        match openings.labels.(index) with
        | Atom atom -> atom
        | Pinned -> scan (index + 1))
    in
    Position (scan position))
;;

(* Atom labels never go down along the list, so the last message labelled
   below [first_atom] is the last one a request that starts at [first_atom]
   leaves out; it stands before the opener of [first_atom], or anywhere when
   the request carries no atom. *)
let sends_from openings ~first_atom =
  let from =
    if first_atom <= 0
    then 0
    else if first_atom < Array.length openings.openers
    then fst openings.openers.(first_atom)
    else openings.message_count
  in
  let rec last_left_out index =
    if index < 0
    then 0
    else (
      match openings.labels.(index) with
      | Atom atom when atom < first_atom -> index + 1
      | Atom _ | Pinned -> last_left_out (index - 1))
  in
  openings.first_message + last_left_out (from - 1)
;;

let atom_opening_index messages =
  let openings = openings messages in
  openings.atom_count, opening_digest openings
;;

let atom_opening_digest messages = opening_digest (openings messages)

let first_atom_at_or_after messages ~message_index =
  let openings = openings messages in
  match atom_at_or_after openings ~message:(Int.max 0 message_index) with
  | Position atom -> atom
  | Before_list | Past_list -> openings.atom_count
;;

(* [suffix.(i)] is the measured size of atoms [i .. atom_count - 1];
   [suffix.(atom_count)] is 0. Suffix sums make every candidate cut a single
   array read, so the quantized scan below stays linear in the atom count. *)
let atom_suffix_bytes ~measure_message_bytes ~atom_count labelled =
  let per_atom = Array.make (max atom_count 1) 0 in
  List.iter
    (fun (msg, label) ->
       match label with
       | Pinned -> ()
       | Atom index -> per_atom.(index) <- per_atom.(index) + measure_message_bytes msg)
    labelled;
  let suffix = Array.make (atom_count + 1) 0 in
  for index = atom_count - 1 downto 0 do
    suffix.(index) <- suffix.(index + 1) + per_atom.(index)
  done;
  (per_atom, suffix)
;;

type measured_history =
  | No_atoms of int
  | Atom_sizes of
      { rejected_bytes : int
      ; floor_bytes : int
      ; suffix_bytes : int array
      }

let measure_history ~measure_message_bytes messages =
  let messages = for_compaction_replay messages in
  let rejected_bytes, measured_rev =
    List.fold_left
      (fun (total, measured) message ->
         let bytes = measure_message_bytes message in
         ( total + bytes
         , if is_synthetic_preamble message then measured
           else (message, bytes) :: measured ))
      (0, [])
      messages
  in
  let labelled, atom_count = annotate_by fst (List.rev measured_rev) in
  if atom_count = 0
  then No_atoms rejected_bytes
  else (
    let pinned_bytes =
      List.fold_left
        (fun total ((_, bytes), label) ->
           match label with
           | Pinned -> total + bytes
           | Atom _ -> total)
        0
        labelled
    in
    let _, suffix =
      atom_suffix_bytes ~measure_message_bytes:snd ~atom_count labelled
    in
    let preamble_bytes = measure_message_bytes preamble_message in
    Atom_sizes
      { rejected_bytes; floor_bytes = pinned_bytes + preamble_bytes; suffix_bytes = suffix })
;;

let measured_bytes = function
  | No_atoms bytes -> bytes
  | Atom_sizes { rejected_bytes; _ } -> rejected_bytes
;;

let next_shrink_capacity_bytes ?(allow_empty_history = false)
    ~target_capacity_bytes = function
  | No_atoms _ -> None
  | Atom_sizes { rejected_bytes = rejected_window_bytes
               ; floor_bytes = undroppable_bytes; suffix_bytes = suffix } ->
    let atom_count = Array.length suffix - 1 in
    let full_atom_bytes = suffix.(0) in
    let target_atom_bytes = target_capacity_bytes - undroppable_bytes in
    let required_atom_capacity bytes = max 1 bytes in
    let rec boundaries_at_or_below_target drop =
      if drop >= atom_count
      then []
      else (
        let retained = required_atom_capacity suffix.(drop) in
        let rest = boundaries_at_or_below_target (drop + 1) in
        if retained < full_atom_bytes && retained <= target_atom_bytes
        then retained :: rest
        else rest)
    in
    let newest_atom_bytes =
      required_atom_capacity suffix.(atom_count - 1)
    in
    (* Candidate views, largest first: every atom boundary at or below the
       target, then the newest atom alone when the target sits below that
       indivisible atom (clamping upward rather than returning a capacity the
       projection must reject locally), then the empty history where the
       caller allows it. Removing an atom is not sufficient when the retained
       suffix starts with Assistant/Tool: [project] then adds the synthetic
       User preamble, so a candidate is only an answer when its framed size
       is strictly smaller than the exact window the provider already
       rejected. A boundary can fail that test while a deeper one passes:
       dropping only the oldest atom saves less than the preamble the cut
       adds whenever that atom is shorter than the preamble encoding, which
       is any one-line user message (#33217); answering [None] there ended
       the shrink walk on both official-client lanes before any deeper view
       was asked. The same order also reaches the empty history when the
       newest atom alone frames larger and the caller allows it, which the
       one-candidate answer never did. *)
    let candidates =
      boundaries_at_or_below_target 1
      @ (if newest_atom_bytes < full_atom_bytes then [ newest_atom_bytes ] else [])
      @ if allow_empty_history then [ 0 ] else []
    in
    List.find_map
      (fun retained ->
         let framed_capacity = undroppable_bytes + retained in
         if framed_capacity < rejected_window_bytes
         then Some framed_capacity
         else None)
      candidates
;;

let minimum_capacity_bytes = function
  | No_atoms _ -> None
  | Atom_sizes { rejected_bytes; floor_bytes; _ } ->
    if floor_bytes < rejected_bytes then Some floor_bytes else None
;;

(* The atoms a quantized cut may land on, in order: for every message number
   that is a multiple of [quantum], the first atom opened at or after it. Lines
   that fall inside one atom's span name that atom once. The grid is counted
   in message numbers, not atoms: a list that starts after message 0 knows
   the number of its first message but not how many atoms lie before it, so
   only a message grid gives a tail and the whole history it ends the same
   candidates past the tail's first line. Only unpinned messages are counted.
   Pinned rows are composed per request -- a task reference ahead of the
   history, the working state, the turn's carriers -- and stored history
   holds none, so a count that skipped them would move the grid between two
   compositions of the same history. *)
let grid_cuts ~first_message ~quantum labelled =
  let rec walk line next unpinned cuts = function
    | [] -> List.rev cuts
    | (_, Pinned) :: rest -> walk line next unpinned cuts rest
    | (_, Atom atom) :: rest when atom <> next -> walk line next (unpinned + 1) cuts rest
    | (_, Atom atom) :: rest ->
      let message = first_message + unpinned in
      if message >= line
      then walk (((message / quantum) + 1) * quantum) (next + 1) (unpinned + 1) (atom :: cuts) rest
      else walk line (next + 1) (unpinned + 1) cuts rest
  in
  walk ((first_message + quantum - 1) / quantum * quantum) 0 0 [] labelled
;;

(* The first grid cut whose remaining suffix fits [available_bytes].
   Quantizing keeps the transmitted prefix byte-identical while the
   conversation grows inside one window, which is what preserves provider
   prompt-cache reuse between jumps (#26535 measured the alternative: a
   per-turn sliding cut changes the prefix on every request). [None] means no
   quantized cut is small enough and the caller must fall back to an exact
   cut — correctness outranks cache reuse. *)
let quantized_drop ~cuts ~available_bytes suffix =
  List.find_opt (fun drop -> suffix.(drop) <= available_bytes) cuts
;;

(* Smallest cut of any size whose remaining suffix fits. Returns [atom_count]
   when even the newest atom alone exceeds [available_bytes]. *)
let exact_drop ~available_bytes ~atom_count suffix =
  let rec scan drop =
    if drop >= atom_count
    then atom_count
    else if suffix.(drop) <= available_bytes
    then drop
    else scan (drop + 1)
  in
  scan 0
;;

(* [assemble] and whether it prepended the synthetic preamble, which
   [project_from_atom] charges only when it is transmitted.

   A list whose [first_message] is past message 0 is a tail: the history's
   messages before it are left out as the atoms below [drop] are, so a
   range from the tail's first atom opens mid-conversation too and takes
   the preamble by the same rule as any cut. The whole history decides the
   same only while every message before the tail is an atom: a pinned
   message there, which the whole history keeps, may be a compaction anchor
   that turns the preamble off. A turn reads a tail only after stored pinned
   messages are refused (RFC keeper-checkpoint-cost-follows-what-a-turn-touches,
   S3e). *)
let assemble_with_preamble
      ?(history_already_announced = false) ~first_message ~allow_empty_history ~atom_count ~drop
      ~messages labelled =
  if drop = 0 && first_message = 0
  then messages, false
  else (
    let kept_labelled =
      List.filter
        (fun (_msg, label) ->
           match label with
           | Pinned -> true
           | Atom index -> index >= drop)
        labelled
    in
    let first_kept_atom_role =
      List.find_map
        (fun ((msg : Agent_core.Types.message), label) ->
           match label with
           | Atom _ -> Some msg.role
           | Pinned -> None)
        kept_labelled
    in
    let kept = List.map fst kept_labelled in
    let has_compaction_anchor = List.exists is_compaction_anchor kept in
    match first_kept_atom_role with
    | None when allow_empty_history && drop >= atom_count
                && not history_already_announced
                && not has_compaction_anchor -> preamble_message :: kept, true
    | Some Agent_core.Types.User | None -> kept, false
    | Some Agent_core.Types.Assistant
    | Some Agent_core.Types.Tool
    | Some Agent_core.Types.System ->
      if has_compaction_anchor then kept, false
      else preamble_message :: kept, true)
;;

let assemble ~first_message ~allow_empty_history ~atom_count ~drop ~messages labelled =
  fst (assemble_with_preamble ~first_message ~allow_empty_history ~atom_count ~drop ~messages labelled)
;;

let project_with_drop_from
    ~first_message
    ?(allow_empty_history = false)
    ?window_messages
    ~measure_message_bytes
    ~capacity_bytes
    ~reserved_bytes
    (messages : Agent_core.Types.message list)
  : (projection, budget_error) result
  =
  let messages = for_compaction_replay messages in
  let labelled, atom_count = annotate_by Fun.id messages in
  (* Everything the cut cannot remove is charged before any atom is
     considered. Pinned messages are re-assembled fresh each turn by the
     keeper hooks, and the preamble is prepended whenever a cut lands on a
     non-[User] head; charging both up front is what makes an over-capacity
     request a typed refusal instead of a cut that can never converge. *)
  let pinned_bytes =
    List.fold_left
      (fun acc (msg, label) ->
         match label with
         | Pinned -> acc + measure_message_bytes msg
         | Atom _ -> acc)
      0
      labelled
  in
  let preamble_bytes = measure_message_bytes preamble_message in
  let undroppable_bytes = pinned_bytes + preamble_bytes in
  let available_bytes = capacity_bytes - reserved_bytes - undroppable_bytes in
  if available_bytes < 0 || (available_bytes = 0 && not allow_empty_history)
  then
    Error
      (Reservation_exceeds_capacity
         { capacity_bytes; reserved_bytes; undroppable_bytes })
  else if atom_count = 0
  then (
    let messages = assemble ~first_message ~allow_empty_history ~atom_count ~drop:0 ~messages labelled in
    Ok { messages; dropped_atoms = 0; atom_count })
  else (
    let per_atom, suffix =
      atom_suffix_bytes ~measure_message_bytes ~atom_count labelled
    in
    let cuts =
      grid_cuts
        ~first_message
        ~quantum:(max 1 (Option.value window_messages ~default:messages_per_window))
        labelled
    in
    match quantized_drop ~cuts ~available_bytes suffix with
    | Some drop ->
      Ok
        { messages =
            assemble ~first_message ~allow_empty_history ~atom_count ~drop ~messages labelled
        ; dropped_atoms = drop
        ; atom_count
        }
    | None ->
      let drop = exact_drop ~available_bytes ~atom_count suffix in
      if drop >= atom_count && not allow_empty_history
      then
        Error
          (Newest_atom_exceeds_available
             { available_bytes; newest_atom_bytes = per_atom.(atom_count - 1) })
      else
        Ok
          { messages =
              assemble ~first_message ~allow_empty_history ~atom_count ~drop ~messages labelled
          ; dropped_atoms = drop
          ; atom_count
          })
;;

let project_with_drop
    ?allow_empty_history
    ?window_messages
    ~measure_message_bytes
    ~capacity_bytes
    ~reserved_bytes
    messages
  =
  project_with_drop_from
    ~first_message:0
    ?allow_empty_history
    ?window_messages
    ~measure_message_bytes
    ~capacity_bytes
    ~reserved_bytes
    messages
;;

let project ?(allow_empty_history = false) ?window_messages ~measure_message_bytes ~capacity_bytes
    ~reserved_bytes messages =
  Result.map
    (fun projection -> projection.messages)
    (project_with_drop
       ~allow_empty_history
       ?window_messages
       ~measure_message_bytes
       ~capacity_bytes
       ~reserved_bytes
       messages)
;;

let pinned_bytes_of ~measure_message_bytes labelled =
  List.fold_left
    (fun acc (msg, label) ->
       match label with
       | Pinned -> acc + measure_message_bytes msg
       | Atom _ -> acc)
    0
    labelled
;;

(* The measured size of atoms [drop .. atom_count - 1], the value
   [suffix.(drop)] of [atom_suffix_bytes] holds, without measuring the atoms
   before [drop]. Every lane's measure encodes the message it is given, and a
   carried range usually opens near the newest atom of a long history, so
   measuring the whole history would encode it all for a sum that leaves
   that part out. *)
let kept_atom_bytes ~measure_message_bytes ~drop labelled =
  List.fold_left
    (fun acc (msg, label) ->
       match label with
       | Atom index when index >= drop -> acc + measure_message_bytes msg
       | Atom _ | Pinned -> acc)
    0
    labelled
;;

let project_from_atom ?(allow_empty_history = false)
    ?(history_already_announced = false) ~first_message ~measure_message_bytes ~first_atom messages =
  let messages = for_compaction_replay messages in
  let labelled, atom_count = annotate_by Fun.id messages in
  let pinned_bytes = pinned_bytes_of ~measure_message_bytes labelled in
  if atom_count = 0 && first_message = 0
  then { messages; dropped_atoms = 0; atom_count }, pinned_bytes
  else (
    let last = if allow_empty_history then atom_count else atom_count - 1 in
    let drop = max 0 (min first_atom last) in
    let assembled, preamble_prepended =
      assemble_with_preamble ~history_already_announced ~first_message ~allow_empty_history ~atom_count
        ~drop ~messages labelled
    in
    let transmitted_bytes =
      pinned_bytes
      + kept_atom_bytes ~measure_message_bytes ~drop labelled
      + if preamble_prepended then measure_message_bytes preamble_message else 0
    in
    { messages = assembled; dropped_atoms = drop; atom_count }, transmitted_bytes)
;;

