(** Tests for {!Runtime_model_input_tail_window} (RFC-0351 §3 L5, #26534 PR-C,
    #26544, #26551).

    The projection is a pure function of the message list and the byte budget,
    so every case builds a synthetic history and checks the transmitted view
    directly. The load-bearing property is stated once as {!fits_budget} and
    re-asserted per case: whatever the projection returns must fit the budget
    it was given. A count-shaped assertion cannot express that, which is the
    defect these tests cover — a window sized in atoms transmitted an
    over-capacity request whenever atom weight exceeded the sizing sample. *)

module Window = Runtime_model_input_tail_window
module Types = Agent_core.Types

let k = Window.messages_per_window

let message ?(origin=Types.Conversation) ?(metadata = []) ~role text : Types.message =
  { origin;  role
  ; content = [ Types.Text text ]
  ; name = None
  ; tool_call_id = None
  ; metadata
  }
;;

(* Test-local encoder: the byte count is the transmitted text length, so a
   budget in the assertions below is readable as a character count. The
   production caller injects the canonical MASC message encoder instead. *)
let measure_message_bytes (m : Types.message) =
  List.fold_left
    (fun acc (block : Types.content_block) ->
       match block with
       | Types.Text text -> acc + String.length text
       | Types.Thinking _ | Types.ReasoningDetails _ | Types.RedactedThinking _ | Types.ToolUse _
       | Types.ToolResult _ | Types.ToolReference _ | Types.Image _ | Types.Document _ | Types.Audio _ -> acc)
    0
    m.content
;;

let total_bytes messages =
  List.fold_left (fun acc m -> acc + measure_message_bytes m) 0 messages
;;

(* [padded tag bytes] is a message whose measured size is [bytes] and whose
   leading characters identify it, so a cut point stays observable. *)
let padded ~role ~tag bytes =
  let filler = String.make (max 0 (bytes - String.length tag)) 'x' in
  message ~role (tag ^ filler)
;;

let atom_bytes = 1_000
let user i = padded ~role:Types.User ~tag:(Printf.sprintf "user-%d|" i) atom_bytes
let assistant i =
  padded ~role:Types.Assistant ~tag:(Printf.sprintf "assistant-%d|" i) atom_bytes
;;
let tool i = padded ~role:Types.Tool ~tag:(Printf.sprintf "tool-%d|" i) atom_bytes

let extra_context =
  message
    ~origin:Types.System_context
    ~role:Types.User
    "extra-system-context"
;;

(* [atoms n] builds [n] atoms alternating [user] and [assistant]+2 tools so
   both atom shapes and tool attachment are exercised. The assistant atoms
   weigh three times the user atoms, which is the non-uniformity a count-based
   window cannot see. *)
let atoms n =
  List.concat
    (List.init n (fun i ->
       if i mod 2 = 0
       then [ user i ]
       else [ assistant i; tool i; tool (i + 1000) ]))
;;

let is_preamble (m : Types.message) =
  List.mem_assoc Window.preamble_marker_key m.metadata
;;

let count_atoms messages =
  List.fold_left
    (fun count (m : Types.message) ->
       match m.role with
       | Types.User | Types.Assistant ->
         if is_preamble m
         then count
         else (
           if m.origin = Types.Conversation then
             (if Window.is_working_state m then count else count + 1)
           else count)
       | Types.System | Types.Tool -> count)
    0
    messages
;;

let first_text (messages : Types.message list) =
  match messages with
  | [] -> "<none>"
  | message :: _ ->
    (match message.content with
     | Types.Text text :: _ -> text
     | [] | (Types.Thinking _ | Types.ReasoningDetails _ | Types.RedactedThinking _ | Types.ToolUse _
             | Types.ToolResult _ | Types.ToolReference _ | Types.Image _ | Types.Document _ | Types.Audio _) :: _ ->
       "<none>")
;;

(* A capacity no synthetic history in this file can reach, for the cases that
   exercise structure rather than the budget. *)
let unbounded_capacity = 100_000_000

let project ?(allow_empty_history = false) ?(capacity_bytes = unbounded_capacity)
    ?(reserved_bytes = 0) history =
  Window.project
    ~allow_empty_history
    ~measure_message_bytes
    ~capacity_bytes
    ~reserved_bytes
    history
;;

let ok_exn ~what result =
  match result with
  | Ok messages -> messages
  | Error error ->
    Alcotest.failf "%s: %s" what (Window.budget_error_to_string error)
;;

(* The contract, stated once. Everything the projection keeps — pinned
   messages and the synthetic preamble included — has to fit alongside the
   caller's reservation. *)
let fits_budget ~capacity_bytes ~reserved_bytes projected =
  Alcotest.(check bool)
    (Printf.sprintf
       "transmitted %d + reserved %d fits capacity %d"
       (total_bytes projected)
       reserved_bytes
       capacity_bytes)
    true
    (total_bytes projected + reserved_bytes <= capacity_bytes)
;;

let test_identity_when_everything_fits () =
  let history = atoms ((2 * k) - 1) in
  let projected = ok_exn ~what:"identity" (project history) in
  Alcotest.(check bool)
    "physically unchanged when the whole history fits" true
    (projected == history)
;;

let test_empty_list_identity () =
  let projected = ok_exn ~what:"empty" (project []) in
  Alcotest.(check int) "empty stays empty" 0 (List.length projected)
;;

let test_cut_when_over_capacity () =
  (* 4K atoms against a capacity that cannot hold them: the projection must
     cut, and what it returns must fit. *)
  let history = atoms (4 * k) in
  let capacity_bytes = 60_000 in
  let reserved_bytes = 5_000 in
  let projected =
    ok_exn ~what:"cut" (project ~capacity_bytes ~reserved_bytes history)
  in
  Alcotest.(check bool)
    "history was cut" true
    (count_atoms projected < count_atoms history);
  fits_budget ~capacity_bytes ~reserved_bytes projected
;;

let test_heavy_atoms_cut_below_the_count_threshold () =
  (* The regression this module exists for (#26551). The history holds fewer
     than [2 * k] atoms, so an atom-count window is the identity — but the
     atoms are heavy enough that transmitting all of them exceeds capacity.
     The cut must happen on bytes. *)
  let atom_count = (2 * k) - 1 in
  let history = atoms atom_count in
  let capacity_bytes = total_bytes history / 2 in
  let reserved_bytes = 0 in
  let projected =
    ok_exn ~what:"heavy atoms" (project ~capacity_bytes ~reserved_bytes history)
  in
  Alcotest.(check bool)
    "an atom-count window would not have cut here" true
    (atom_count < 2 * k);
  Alcotest.(check bool)
    "history was cut" true
    (count_atoms projected < atom_count);
  fits_budget ~capacity_bytes ~reserved_bytes projected
;;

let test_next_shrink_capacity_clamps_to_lopsided_newest_atom () =
  let pinned =
    message
      ~origin:Types.System_context
      ~role:Types.User
      "pinned-context"
  in
  let oldest = padded ~role:Types.User ~tag:"oldest|" 400 in
  let newest = padded ~role:Types.User ~tag:"newest|" 600 in
  let history = [ pinned; oldest; newest ] in
  let target_capacity_bytes = total_bytes history / 2 in
  match
    Window.next_shrink_capacity_bytes
      ~target_capacity_bytes
      (Window.measure_history ~measure_message_bytes history)
  with
  | None -> Alcotest.fail "two non-empty atoms must have a smaller boundary"
  | Some capacity_bytes ->
    Alcotest.(check bool)
      "structural minimum clamps above the raw half target"
      true
      (capacity_bytes > target_capacity_bytes);
    let projected =
      ok_exn
        ~what:"lopsided structural shrink"
        (project ~capacity_bytes history)
    in
    Alcotest.(check int) "oldest atom was removed" 1 (count_atoms projected);
    Alcotest.(check bool)
      "pinned context survived"
      true
      (List.exists (fun message -> message == pinned) projected);
    Alcotest.(check bool)
      "newest atom survived"
      true
      (List.exists (fun message -> message == newest) projected);
    Alcotest.(check bool)
      "capacity includes the conservative preamble reserve"
      true
      (capacity_bytes > total_bytes projected);
    fits_budget ~capacity_bytes ~reserved_bytes:0 projected
;;

let test_next_shrink_capacity_ignores_materialized_preamble () =
  let preamble =
    message
      ~origin:Types.Agent_instruction ~metadata:[ (Window.preamble_marker_key, `Bool true) ]
      ~role:Types.User
      "synthetic preamble"
  in
  let newest = padded ~role:Types.User ~tag:"newest|" 600 in
  match
    Window.next_shrink_capacity_bytes
      ~target_capacity_bytes:500
      (Window.measure_history ~measure_message_bytes [ preamble; newest ])
  with
  | None -> ()
  | Some _ ->
    Alcotest.fail
      "a materialized preamble must not create a retry boundary before the newest atom"
;;

let test_next_shrink_rejects_larger_framed_retry () =
  let oldest = padded ~role:Types.User ~tag:"oldest|" 100 in
  let newest = padded ~role:Types.Assistant ~tag:"newest|" 600 in
  match
    Window.next_shrink_capacity_bytes
      ~target_capacity_bytes:350
      (Window.measure_history ~measure_message_bytes [ oldest; newest ])
  with
  | None -> ()
  | Some capacity_bytes ->
    Alcotest.failf
      "synthetic framing expanded a 700-byte refusal into a %d-byte retry"
      capacity_bytes
;;

(* #33217: a one-line user message as the oldest atom. Dropping it alone
   saves fewer bytes than the preamble the cut adds, so the first boundary
   at or below the target frames larger than the rejected window; the next
   boundary frames smaller and is the answer. Answering [None] here stopped
   the shrink walk on both official-client lanes before any smaller view was
   tried. *)
let test_next_shrink_walks_past_a_boundary_that_frames_larger () =
  let one_line = message ~role:Types.User "a" in
  let middle = padded ~role:Types.User ~tag:"middle|" 5_000 in
  let newest = padded ~role:Types.Assistant ~tag:"newest|" 5_000 in
  let history = [ one_line; middle; newest ] in
  let rejected_window_bytes = total_bytes history in
  (* The target sits above the whole history: that is the shape in which the
     first boundary (everything but the one-line atom) is at or below the
     target, and the only shape in which it can frame larger. It is the
     bounded retry of a lane whose history is under half its capacity. *)
  match
    Window.next_shrink_capacity_bytes
      ~target_capacity_bytes:(2 * rejected_window_bytes)
      (Window.measure_history ~measure_message_bytes history)
  with
  | None ->
    Alcotest.fail
      "the boundary after the one-line atom frames smaller and must be named"
  | Some capacity_bytes ->
    Alcotest.(check bool)
      "the named view is strictly smaller than the rejected window"
      true
      (capacity_bytes < rejected_window_bytes);
    let projected =
      ok_exn ~what:"walk past the first boundary" (project ~capacity_bytes history)
    in
    Alcotest.(check int) "only the newest atom remains" 1 (count_atoms projected);
    Alcotest.(check bool)
      "the newest atom survived"
      true
      (List.exists (fun m -> m == newest) projected);
    Alcotest.(check bool) "the cut is framed" true (List.exists is_preamble projected);
    fits_budget ~capacity_bytes ~reserved_bytes:0 projected
;;

(* When even the newest atom alone frames larger than the rejected window,
   the empty history is the next smaller view for a caller that allows it.
   The one-candidate answer stopped at the newest atom and said there was
   none. *)
let test_next_shrink_reaches_the_empty_history_past_a_larger_clamp () =
  let one_line = message ~role:Types.User "a" in
  let newest = padded ~role:Types.Assistant ~tag:"newest|" 5_000 in
  let history = [ one_line; newest ] in
  let rejected_window_bytes = total_bytes history in
  match
    Window.next_shrink_capacity_bytes
      ~allow_empty_history:true
      ~target_capacity_bytes:(2 * rejected_window_bytes)
      (Window.measure_history ~measure_message_bytes history)
  with
  | None -> Alcotest.fail "the empty history is a smaller view and must be named"
  | Some capacity_bytes ->
    Alcotest.(check bool)
      "the named view is strictly smaller than the rejected window"
      true
      (capacity_bytes < rejected_window_bytes);
    let projected =
      ok_exn
        ~what:"empty-history view past a larger clamp"
        (project ~allow_empty_history:true ~capacity_bytes history)
    in
    Alcotest.(check int) "no organic atom remains" 0 (count_atoms projected);
    Alcotest.(check bool) "the floor is framed" true (List.exists is_preamble projected)
;;

let test_bootstrap_floor_drops_the_only_prior_atom () =
  let pinned =
    message
      ~origin:Types.System_context
      ~role:Types.User
      "pinned-context"
  in
  let only_prior_atom = padded ~role:Types.User ~tag:"prior|" 600 in
  let history = [ pinned; only_prior_atom ] in
  let floor_capacity_bytes =
    match Window.minimum_capacity_bytes (Window.measure_history ~measure_message_bytes history) with
    | Some capacity -> capacity
    | None -> Alcotest.fail "a single prior atom must have a bootstrap floor"
  in
  let projected =
    ok_exn
      ~what:"bootstrap floor"
      (project ~allow_empty_history:true ~capacity_bytes:floor_capacity_bytes history)
  in
  Alcotest.(check int) "all prior atoms were removed" 0 (count_atoms projected);
  Alcotest.(check bool)
    "pinned context survived"
    true
    (List.exists (fun message -> message == pinned) projected);
  Alcotest.(check bool)
    "zero-history floor carries the omission preamble"
    true
    (List.exists is_preamble projected);
  fits_budget ~capacity_bytes:floor_capacity_bytes ~reserved_bytes:0 projected
;;

let test_bootstrap_next_shrink_reaches_zero_history () =
  let only_prior_atom = padded ~role:Types.Assistant ~tag:"prior|" 600 in
  match
    Window.next_shrink_capacity_bytes
      ~allow_empty_history:true
      ~target_capacity_bytes:300
      (Window.measure_history ~measure_message_bytes [ only_prior_atom ])
  with
  | None -> Alcotest.fail "bootstrap shrink must remove the only prior atom"
  | Some capacity_bytes ->
    let projected =
      ok_exn
        ~what:"single-atom bootstrap shrink"
        (project
           ~allow_empty_history:true
           ~capacity_bytes
           [ only_prior_atom ])
    in
    Alcotest.(check int) "no organic atom remains" 0 (count_atoms projected);
    Alcotest.(check bool) "the floor is framed" true (List.exists is_preamble projected)
;;

let test_cut_point_is_stable_while_the_budget_holds () =
  (* Inside one window the retained head does not move, which is what keeps
     the provider prompt-cache prefix byte-identical between jumps. The
     capacity is chosen so a cut is already in force: a plateau that holds
     only because nothing was cut would not test anything. *)
  let capacity_bytes = 400_000 in
  let projected_after n =
    ok_exn ~what:"plateau" (project ~capacity_bytes (atoms n))
  in
  let head_after n =
    first_text (List.filter (fun m -> not (is_preamble m)) (projected_after n))
  in
  Alcotest.(check bool)
    "a cut is in force at the plateau" true
    (count_atoms (projected_after (4 * k)) < 4 * k);
  Alcotest.(check string)
    "cut point unchanged while the tail grows"
    (head_after (4 * k))
    (head_after ((4 * k) + 1))
;;

let test_exact_cut_when_no_quantized_cut_fits () =
  (* The first grid line past message 0 still keeps about half of this
     history, which the budget cannot hold, so it can only be met by an exact
     cut. Correctness outranks cache reuse, and the result must still fit. *)
  let history = atoms (k - 1) in
  let capacity_bytes = total_bytes history / 4 in
  let projected =
    ok_exn ~what:"exact cut" (project ~capacity_bytes history)
  in
  Alcotest.(check bool)
    "history was cut" true
    (count_atoms projected < count_atoms history);
  fits_budget ~capacity_bytes ~reserved_bytes:0 projected
;;

(* The point of the window is how many turns a keeper can still see. Reasoning
   blocks a dialect never replays are deleted before serialization, so charging
   the budget for them buys nothing and costs conversation. This is the feature
   in one assertion: the same budget, the same history, more of it transmitted
   once the unsent bytes stop being counted. *)
module Provider_config = Agent_core.Llm_provider.Provider_config
module Capabilities = Agent_core.Llm_provider.Capabilities

let non_replaying_config =
  Provider_config.make
    ~kind:Provider_config.OpenAI_compat
    ~model_id:"model-a"
    ~base_url:"https://provider.example"
    ~model_capabilities_override:
      { Capabilities.default_capabilities with
        supports_reasoning = true
      ; reasoning_replay_override = Capabilities.Force_no_replay
      }
    ()
;;

(* Each assistant atom carries a reasoning block roughly the size of its text,
   so the unsent share is large enough to move the cut rather than round away. *)
let deliberating_history n =
  List.concat
    (List.init n (fun i ->
       [ user i
       ; message
           ~role:Types.Assistant
           ~metadata:[]
           (Printf.sprintf "assistant-%d|" i)
       ]))
;;

(* The suite's shared encoder counts transmitted text only, which is what makes
   its budgets readable as character counts. That model cannot express this
   case: MASC budgets with [Keeper_context_core.message_to_json], which counts
   every block including the reasoning the wire will delete — that gap is the
   whole defect. So this case measures every block. *)
let measure_all_blocks (m : Types.message) =
  List.fold_left
    (fun acc (block : Types.content_block) ->
       match block with
       | Types.Text text -> acc + String.length text
       | Types.Thinking { content; _ } -> acc + String.length content
       | Types.ReasoningDetails _
       | Types.RedactedThinking _
       | Types.ToolUse _
       | Types.ToolResult _ | Types.ToolReference _
       | Types.Image _
       | Types.Document _
       | Types.Audio _ -> acc)
    0
    m.content
;;

let total_all_blocks messages =
  List.fold_left (fun acc m -> acc + measure_all_blocks m) 0 messages
;;

let project_all ~capacity_bytes history =
  Window.project
    ~allow_empty_history:false
    ~measure_message_bytes:measure_all_blocks
    ~capacity_bytes
    ~reserved_bytes:0
    history
;;

let test_dropping_unsent_reasoning_widens_the_window () =
  let config = non_replaying_config in
  let history =
    List.map
      (fun (m : Types.message) ->
         match m.role with
         | Types.Assistant ->
           { m with
             Types.content =
               Types.Thinking
                 { content = String.make atom_bytes 'r'; signature = None }
               :: m.content
           }
         | Types.User | Types.Tool | Types.System -> m)
      (deliberating_history (2 * k))
  in
  let capacity_bytes = total_all_blocks history / 4 in
  let raw = ok_exn ~what:"raw cut" (project_all ~capacity_bytes history) in
  (* The window measures history; the dialect's projection runs on the wire
     form. These messages hold no media, so an empty store converts them. *)
  let media_store = Agent_core.History.Memory_store.create () in
  let media_ok = function
    | Ok value -> value
    | Error error ->
      Alcotest.fail (Agent_core.Error.to_string (Agent_core.Error.Media error))
  in
  let transmitted =
    match
      Agent_core.Llm_provider.Complete_common.transmitted_history ~config
        (media_ok (Agent_core.History.to_wire_messages media_store history))
    with
    | Ok messages ->
      List.map (fun message -> media_ok (Agent_core.History.of_wire_message media_store message))
        messages
    | Error error ->
      Alcotest.failf
        "transmitted history: %s"
        (Agent_core.Llm_provider.Reasoning_history_projection.error_to_string error)
  in
  Alcotest.(check bool)
    "the wire drops reasoning this dialect never replays" true
    (total_all_blocks transmitted < total_all_blocks history);
  let projected =
    ok_exn ~what:"projected cut" (project_all ~capacity_bytes transmitted)
  in
  Alcotest.(check bool)
    "so the same budget carries more of the conversation" true
    (count_atoms projected > count_atoms raw)
;;

let test_tool_results_stay_with_their_call () =
  let history = atoms (4 * k) in
  let projected =
    ok_exn ~what:"tool pairing" (project ~capacity_bytes:60_000 history)
  in
  let tool_never_opens_atom =
    let rec scan ~previous_organic = function
      | [] -> true
      | (m : Types.message) :: rest ->
        (match m.role with
         | Types.Tool ->
           (match previous_organic with
            | Some Types.Assistant | Some Types.Tool ->
              scan ~previous_organic:(Some Types.Tool) rest
            | Some Types.User | Some Types.System | None -> false)
         | (Types.User | Types.Assistant | Types.System) as role ->
           scan ~previous_organic:(Some role) rest)
    in
    scan ~previous_organic:None projected
  in
  Alcotest.(check bool)
    "every tool message follows its assistant atom" true tool_never_opens_atom
;;

let test_preamble_on_assistant_head () =
  (* All-assistant atoms: after the cut the head organic message is an
     assistant turn, which requires the synthetic user preamble. *)
  let history =
    List.concat (List.init (4 * k) (fun i -> [ assistant i; tool i ]))
  in
  let projected =
    ok_exn ~what:"preamble" (project ~capacity_bytes:60_000 history)
  in
  match projected with
  | head :: _ ->
    Alcotest.(check bool) "head is the tagged preamble" true (is_preamble head);
    Alcotest.(check bool)
      "preamble is a user message" true
      (head.role = Types.User)
  | [] -> Alcotest.fail "projection returned an empty list"
;;

let test_no_preamble_when_nothing_is_cut () =
  let history = atoms (2 * k) in
  let projected = ok_exn ~what:"no cut" (project history) in
  Alcotest.(check bool)
    "no preamble when the whole history fits" false
    (List.exists is_preamble projected)
;;

let test_extra_context_pinned () =
  let historical =
    { extra_context with origin = Llm_provider.Types.Historical_system_context; metadata = [] }
  in
  let historical_window =
    ok_exn ~what:"historical context" (project ~capacity_bytes:60_000
      (historical :: atoms (4 * k) @ [extra_context]))
  in
  Alcotest.(check bool) "historical context can leave the window" false
    (List.exists (fun (m : Types.message) ->
       m.origin = Types.Historical_system_context)
      historical_window);
  let history = atoms (4 * k) @ [ extra_context ] in
  let projected =
    ok_exn ~what:"pinned" (project ~capacity_bytes:60_000 history)
  in
  Alcotest.(check bool)
    "extra context survives the cut" true
    (List.exists
       (fun (m : Types.message) ->
          m.origin = Types.System_context)
       projected);
  let padded_history = extra_context :: atoms ((2 * k) - 1) in
  let unchanged = ok_exn ~what:"pinned identity" (project padded_history) in
  Alcotest.(check bool)
    "tagged message does not trigger a cut on its own" true
    (unchanged == padded_history)
;;

(* The Anthropic lane stores each request's context carrier as a [System]
   row of historical origin, right after the user or tool span it was sent
   with. Such a row must leave the window with that span: pinned, every
   carrier ever stored stays forever, and a cut that drops its user leaves it
   heading the window, where the turn-scoped codec refuses it. *)
let test_stored_historical_context_leaves_with_its_span () =
  let historical i =
    { (padded ~role:Types.System ~tag:(Printf.sprintf "historical-%d|" i) atom_bytes) with
      origin = Types.Historical_system_context }
  in
  let history =
    List.concat (List.init (4 * k) (fun i -> [ user i; historical i; assistant i ]))
  in
  let projected =
    ok_exn ~what:"stored historical context" (project ~capacity_bytes:60_000 history)
  in
  let is_historical (m : Types.message) = m.origin = Types.Historical_system_context in
  let index_after ~prefix (m : Types.message) =
    let text = first_text [ m ] in
    if String.starts_with ~prefix text
    then (
      let rest = String.sub text (String.length prefix) (String.length text - String.length prefix) in
      Option.map (fun bar -> String.sub rest 0 bar) (String.index_opt rest '|'))
    else None
  in
  Alcotest.(check bool) "the cut removed older context rows" true
    (List.length (List.filter is_historical projected) < 4 * k);
  let rec each_follows_its_user = function
    | (previous : Types.message) :: (current :: _ as rest) ->
      (not (is_historical current)
       || (previous.role = Types.User
           && Option.is_some (index_after ~prefix:"user-" previous)
           && index_after ~prefix:"user-" previous = index_after ~prefix:"historical-" current))
      && each_follows_its_user rest
    | [ _ ] | [] -> true
  in
  Alcotest.(check bool) "every kept context row follows the user it was sent after" true
    (each_follows_its_user projected);
  Alcotest.(check bool) "no context row heads the window" false
    (match List.filter (fun m -> not (is_preamble m)) projected with
     | first :: _ -> is_historical first
     | [] -> false)
;;

let test_pinned_bytes_are_charged_before_atoms () =
  (* Pinned messages cannot be dropped, so they are spent from the budget
     first. With the pinned block alone over capacity the projection refuses
     instead of cutting atoms that cannot help. *)
  let pinned =
    message
      ~origin:Types.System_context
      ~role:Types.User
      (String.make 50_000 'p')
  in
  match project ~capacity_bytes:10_000 (pinned :: atoms 4) with
  | Ok _ -> Alcotest.fail "expected a typed refusal, not a projection"
  | Error (Window.Reservation_exceeds_capacity { undroppable_bytes; _ }) ->
    Alcotest.(check bool)
      "refusal reports the undroppable bytes" true
      (undroppable_bytes >= 50_000)
  | Error (Window.Newest_atom_exceeds_available _ as other) ->
    Alcotest.failf
      "expected Reservation_exceeds_capacity, got %s"
      (Window.budget_error_to_string other)
;;

let test_reservation_exceeding_capacity_is_typed () =
  match project ~capacity_bytes:1_000 ~reserved_bytes:1_000 (atoms 4) with
  | Ok _ -> Alcotest.fail "expected a typed refusal, not a projection"
  | Error (Window.Reservation_exceeds_capacity { capacity_bytes; reserved_bytes; _ })
    ->
    Alcotest.(check int) "capacity is reported" 1_000 capacity_bytes;
    Alcotest.(check int) "reservation is reported" 1_000 reserved_bytes
  | Error (Window.Newest_atom_exceeds_available _ as other) ->
    Alcotest.failf
      "expected Reservation_exceeds_capacity, got %s"
      (Window.budget_error_to_string other)
;;

let test_single_oversized_atom_is_typed () =
  (* Splitting an atom would separate a tool result from its call, so an atom
     larger than the whole history budget is refused rather than truncated. *)
  let heavy i =
    padded ~role:Types.User ~tag:(Printf.sprintf "heavy-%d|" i) 500_000
  in
  match project ~capacity_bytes:1_000_000 ~reserved_bytes:900_000
          [ heavy 0; heavy 1 ]
  with
  | Ok _ -> Alcotest.fail "expected a typed refusal, not a projection"
  | Error (Window.Newest_atom_exceeds_available { newest_atom_bytes; _ }) ->
    Alcotest.(check int)
      "refusal reports the atom size" 500_000 newest_atom_bytes
  | Error (Window.Reservation_exceeds_capacity _ as other) ->
    Alcotest.failf
      "expected Newest_atom_exceeds_available, got %s"
      (Window.budget_error_to_string other)
;;

let test_never_returns_an_over_budget_projection () =
  (* Termination guard. A projection that returned an over-budget list would
     be refused by the provider without shrinking the next assembly, because a
     failed turn adds no history — the request would repeat byte-for-byte.
     Every accepted capacity across the range must therefore either fit or
     refuse. *)
  let history = atoms (5 * k) in
  let reserved_bytes = 1_000 in
  let projected_count = ref 0 in
  List.iter
    (fun capacity_bytes ->
       match project ~capacity_bytes ~reserved_bytes history with
       | Ok projected ->
         incr projected_count;
         fits_budget ~capacity_bytes ~reserved_bytes projected
       | Error _ -> ())
    [ 5_000; 20_000; 60_000; 150_000; 400_000; 900_000; 2_000_000 ];
  (* Without this the case passes vacuously: a projection that refused every
     capacity would assert nothing at all. *)
  Alcotest.(check bool)
    "at least one capacity produced a projection to check" true
    (!projected_count > 0)
;;

let has_tag tag messages =
  let width = String.length tag in
  List.exists
    (fun (m : Types.message) ->
       match m.content with
       | [ Types.Text text ] ->
         String.length text >= width && String.equal (String.sub text 0 width) tag
       | [] | Types.Text _ :: _ :: _
       | (Types.Thinking _ | Types.ReasoningDetails _ | Types.RedactedThinking _ | Types.ToolUse _
          | Types.ToolResult _ | Types.ToolReference _ | Types.Image _ | Types.Document _ | Types.Audio _) :: _ -> false)
    messages
;;

let test_leading_orphan_tools_drop_with_first_atom () =
  let history = tool 9000 :: tool 9001 :: atoms (4 * k) in
  Alcotest.(check bool)
    "the orphan run is present before projection" true
    (has_tag "tool-9000|" history);
  let projected =
    ok_exn ~what:"orphan tools" (project ~capacity_bytes:60_000 history)
  in
  Alcotest.(check bool)
    "orphan head tools are not transmitted" false
    (has_tag "tool-9000|" projected)
;;

let test_deterministic () =
  let history = atoms ((2 * k) + 7) in
  let capacity_bytes = 90_000 in
  let a = ok_exn ~what:"first" (project ~capacity_bytes history) in
  let b = ok_exn ~what:"second" (project ~capacity_bytes history) in
  Alcotest.(check int) "same length" (List.length a) (List.length b);
  Alcotest.(check bool)
    "same head" true
    (String.equal (first_text a) (first_text b))
;;

(* The carried range: the atoms at or after the front, pinned context in
   place, the preamble when the kept head is not a user message. *)
let test_from_atom_view_keeps_the_atoms_from_the_front () =
  let history = extra_context :: atoms 5 in
  let projection, transmitted_bytes =
    Window.project_from_atom ~first_message:0 ~measure_message_bytes ~first_atom:3 history
  in
  Alcotest.(check int) "two atoms kept" 2 (count_atoms projection.Window.messages);
  Alcotest.(check int) "three dropped" 3 projection.Window.dropped_atoms;
  Alcotest.(check int) "five counted" 5 projection.Window.atom_count;
  Alcotest.(check bool) "pinned context survives" true
    (List.exists (fun (m : Types.message) -> m == extra_context) projection.Window.messages);
  Alcotest.(check int) "transmitted bytes are the kept messages' bytes"
    (total_bytes projection.Window.messages) transmitted_bytes
;;

(* The Librarian working state opens a summarized range under its own tag:
   pinned like the per-turn context, but not read as that context. *)
let test_from_atom_view_keeps_the_working_state_under_its_own_tag () =
  let working_state =
    message ~origin:Types.Agent_instruction ~metadata:Window.working_state_metadata ~role:Types.User "working-state"
  in
  Alcotest.(check bool) "the working state is not the per-turn context" false
    (Window.is_extra_context working_state);
  Alcotest.(check bool) "the per-turn context is not a working state" false
    (Window.is_working_state extra_context);
  let history = working_state :: atoms 5 in
  let projection, _ = Window.project_from_atom ~first_message:0 ~measure_message_bytes ~first_atom:3 history in
  Alcotest.(check int) "two atoms kept" 2 (count_atoms projection.Window.messages);
  Alcotest.(check int) "three dropped" 3 projection.Window.dropped_atoms;
  Alcotest.(check int) "five counted" 5 projection.Window.atom_count;
  Alcotest.(check bool) "the working state survives the cut" true
    (List.exists (fun (m : Types.message) -> m == working_state) projection.Window.messages)
;;

let test_from_atom_view_at_zero_is_the_whole_history () =
  let history = atoms 4 in
  let projection, _ = Window.project_from_atom ~first_message:0 ~measure_message_bytes ~first_atom:0 history in
  Alcotest.(check bool) "the input list itself" true (projection.Window.messages == history);
  Alcotest.(check int) "nothing dropped" 0 projection.Window.dropped_atoms
;;

let test_from_atom_view_past_the_newest_atom_keeps_it () =
  let history = atoms 4 in
  let projection, _ = Window.project_from_atom ~first_message:0 ~measure_message_bytes ~first_atom:40 history in
  Alcotest.(check int) "one atom" 1 (count_atoms projection.Window.messages);
  Alcotest.(check int) "three dropped" 3 projection.Window.dropped_atoms;
  let projection, _ = Window.project_from_atom ~first_message:0 ~measure_message_bytes ~first_atom:(-3) history in
  Alcotest.(check int) "a negative front is the whole history" 0 projection.Window.dropped_atoms
;;

let test_saved_summary_controls_only_empty_suffix_preamble () =
  let project ~announced ~first_atom history =
    let projection, bytes = Window.project_from_atom ~first_message:0
      ~allow_empty_history:true ~history_already_announced:announced
      ~measure_message_bytes ~first_atom history in
    Alcotest.(check int) "bytes come from exactly the transmitted messages"
      (total_bytes projection.Window.messages) bytes;
    projection.Window.messages in
  let history = extra_context :: atoms 4 in
  let covered = project ~announced:true ~first_atom:4 history in
  Alcotest.(check bool) "saved summary needs no omission preamble" false
    (List.exists is_preamble covered);
  Alcotest.(check int) "only pinned summary context remains" 1 (List.length covered);
  Alcotest.(check bool) "ordinary empty-history projection still announces omission" true
    (List.exists is_preamble (project ~announced:false ~first_atom:4 history));
  Alcotest.(check bool) "assistant suffix still needs a valid opening message" true
    (List.exists is_preamble
      (project ~announced:true ~first_atom:1 [extra_context; user 0; assistant 1; tool 1]));
  Alcotest.(check bool) "initial pinned-only input has no fabricated history" false
    (List.exists is_preamble (project ~announced:true ~first_atom:0 [extra_context]))
;;

(* The front fixes the cut before any size is read, so an atom the cut
   leaves out is never measured: a production measure encodes the message,
   and a carried range opens near the newest atom of a long history. *)
let test_from_atom_view_measures_only_what_it_sends () =
  let history = extra_context :: atoms 40 in
  List.iter
    (fun (allow_empty_history, first_atom) ->
       let measured = ref [] in
       let counting_measure (m : Types.message) =
         measured := m :: !measured;
         measure_message_bytes m
       in
       let projection, bytes =
         Window.project_from_atom ~first_message:0 ~allow_empty_history
           ~measure_message_bytes:counting_measure ~first_atom history
       in
       let sent = projection.Window.messages in
       Alcotest.(check int) "bytes are the sent messages' bytes" (total_bytes sent) bytes;
       List.iter
         (fun (m : Types.message) ->
            if not (List.exists (fun (s : Types.message) -> s == m) sent)
            then Alcotest.failf "front %d measured a message it does not send" first_atom)
         !measured)
    [ false, 0; false, 1; false, 20; false, 39; false, 40; true, 40 ]
;;

(* A position is the atom index plus the message that opens the atom. The
   opener is the first message [annotate] gives the index: pinned context is
   no atom and shifts nothing, and a tool result joins the assistant's atom
   without becoming its opener. *)
let test_opening_digest_names_the_first_message_of_each_atom () =
  let history = [ user 0; extra_context; assistant 1; tool 1 ] in
  let digest_at = Window.atom_opening_digest history in
  let alone message = Window.atom_opening_digest [ message ] 0 in
  Alcotest.(check (option string)) "atom 0 opens with the user message" (alone (user 0))
    (digest_at 0);
  Alcotest.(check (option string))
    "atom 1 opens with the assistant, past the pinned context" (alone (assistant 1))
    (digest_at 1);
  Alcotest.(check bool) "different messages, different digests" true
    (digest_at 0 <> digest_at 1);
  let joined = Window.atom_opening_digest (history @ [ tool 2 ]) in
  Alcotest.(check (option string)) "a later tool result leaves atom 1's opener" (digest_at 1)
    (joined 1);
  Alcotest.(check (option string)) "no atom 2" None (digest_at 2);
  Alcotest.(check (option string)) "no negative atom" None (digest_at (-1));
  match digest_at 0 with
  | Some digest -> Alcotest.(check int) "sha256 hex" 64 (String.length digest)
  | None -> Alcotest.fail "atom 0 exists"
;;

let test_opening_index_counts_atoms_and_defers_encoding () =
  let histories =
    [ []
    ; [ user 0; extra_context; assistant 1; tool 1 ]
    ; [ tool 0; tool 1; user 2; tool 2 ]
    ; [ message ~role:Types.System "pinned"
      ; message ~origin:Types.Historical_system_context ~role:Types.Assistant "orphan"
      ; user 1
      ]
    ]
  in
  List.iter
    (fun history ->
       let labelled, expected_count = Window.annotate history in
       let count, digest_at = Window.atom_opening_index history in
       Alcotest.(check int) "the index retains annotate's actual count" expected_count count;
       for atom = -1 to count do
         let expected =
           List.find_opt
             (fun (_message, label) ->
                match label with Window.Pinned -> false | Atom index -> index = atom)
             labelled
           |> Option.map (fun (message, _label) ->
             Agent_core.Checkpoint.message_to_json message |> Yojson.Safe.to_string
             |> Agent_core_sha256.digest_string |> Agent_core_sha256.to_hex)
         in
         Alcotest.(check (option string)) "exact opening-message bytes" expected (digest_at atom)
       done)
    histories;
  let invalid =
    { (assistant 0) with
      content = [ Types.ToolUse { id = "fixture"; name = "fixture"; input = `Float nan } ]
    }
  in
  let count, digest_at = Window.atom_opening_index [ invalid ] in
  Alcotest.(check int) "construction does not encode the invalid opener" 1 count;
  Alcotest.(check (option string)) "out of bounds does not encode it" None (digest_at 1);
  match digest_at 0 with
  | _ -> Alcotest.fail "the existing writer error must occur at lookup"
  | exception Yojson.Json_error _ -> ()
;;

let test_measured_history_preserves_exact_occurrences () =
  let encode message =
    Yojson.Safe.to_string (Agent_core.Checkpoint.message_to_json message)
  in
  let bytes message = String.length (encode message) in
  let tool_input value =
    Types.make_message ~role:Types.Assistant
      [ Types.ToolUse
          { id = "same-call"; name = "same-tool"
          ; input = `Assoc [ "value", `Float value; "body", `String (String.make 1000 'x') ]
          } ]
  in
  let positive = tool_input 0.0 and negative = tool_input (-0.0) in
  Alcotest.(check bool) "signed zero has different canonical bytes" true
    (encode positive <> encode negative);
  let pinned = message ~role:Types.System "current context" in
  let history = [ pinned; positive; negative; positive ] in
  let calls = ref [] in
  let measured = Window.measure_history ~measure_message_bytes:(fun value ->
    calls := value :: !calls;
    bytes value) history in
  let expected_calls = history @ [ Window.preamble_message ] in
  Alcotest.(check bool) "each occurrence in order, then reserve" true
    (List.equal ( == ) expected_calls (List.rev !calls));
  let expected_total = List.fold_left (fun sum value -> sum + bytes value) 0 history in
  Alcotest.(check int) "exact rejected size" expected_total (Window.measured_bytes measured);
  let floor = bytes pinned + bytes Window.preamble_message in
  Alcotest.(check (option int)) "exact floor" (Some floor)
    (Window.minimum_capacity_bytes measured);
  Alcotest.(check (option int)) "oldest atom removed with exact signed bytes"
    (Some (floor + bytes negative + bytes positive))
    (Window.next_shrink_capacity_bytes ~target_capacity_bytes:expected_total measured);
  Alcotest.(check bool) "bounds reuse the original measurements" true
    (List.equal ( == ) expected_calls (List.rev !calls))
;;

exception Measurement_failed

let test_measured_history_keeps_no_atom_and_error_boundaries () =
  let pinned = message ~role:Types.System "pinned" in
  let history = [ Window.preamble_message; pinned ] in
  let calls = ref [] in
  let measured = Window.measure_history ~measure_message_bytes:(fun value ->
    calls := value :: !calls;
    measure_message_bytes value) history in
  Alcotest.(check int) "materialized preamble contributes to rejected size"
    (total_bytes history) (Window.measured_bytes measured);
  Alcotest.(check (option int)) "no atom has no next boundary" None
    (Window.next_shrink_capacity_bytes ~allow_empty_history:true ~target_capacity_bytes:0 measured);
  Alcotest.(check (option int)) "no atom has no floor" None
    (Window.minimum_capacity_bytes measured);
  Alcotest.(check bool) "no additional preamble measurement" true
    (List.equal ( == ) history (List.rev !calls));
  let bad = message ~role:Types.User "encoding fails here" in
  calls := [];
  Alcotest.check_raises "original failure precedes synthetic reserve" Measurement_failed
    (fun () ->
       ignore (Window.measure_history ~measure_message_bytes:(fun value ->
         calls := value :: !calls;
         if value == bad then raise Measurement_failed;
         measure_message_bytes value) [ Window.preamble_message; pinned; bad ]));
  Alcotest.(check bool) "original occurrence order reaches the first error" true
    (List.equal ( == ) [ Window.preamble_message; pinned; bad ] (List.rev !calls))
;;

let[@inline never] measured_history_release_fixture () =
  let payload = String.make (1024 * 1024) 'x' in
  let original = message ~role:Types.User payload in
  let original_weak = Weak.create 1 and payload_weak = Weak.create 1 in
  Weak.set original_weak 0 (Some original);
  Weak.set payload_weak 0 (Some payload);
  let measured = Window.measure_history ~measure_message_bytes [ original ] in
  measured, original_weak, payload_weak, ref (Some original)
;;

let test_measured_history_releases_source_graphs () =
  let measured, original, payload, caller = measured_history_release_fixture () in
  let collect () = for _ = 1 to 8 do Gc.full_major () done in
  collect ();
  Alcotest.(check bool) "caller keeps original alive" true (Weak.check original 0);
  Alcotest.(check bool) "caller keeps payload alive" true (Weak.check payload 0);
  ignore (Sys.opaque_identity !caller);
  caller := None;
  collect ();
  Alcotest.(check bool) "scalar measurements release original" false (Weak.check original 0);
  Alcotest.(check bool) "scalar measurements release payload" false (Weak.check payload 0);
  Alcotest.(check int) "rejected size remains usable" (1024 * 1024)
    (Window.measured_bytes measured);
  ignore (Window.minimum_capacity_bytes measured);
  ignore (Sys.opaque_identity measured)
;;

let test_outside_context_pinned_and_excluded_from_atoms () =
  let outside_context =
    message
      ~origin:Types.Outside_context
      ~role:Types.User
      "## Active goals\n- ephemeral per-request outside context"
  in
  Alcotest.(check bool) "Outside_context is NOT is_extra_context (does not reopen turn or suppress ledger samples)"
    false (Window.is_extra_context outside_context);
  Alcotest.(check bool) "Outside_context satisfies is_outside_context"
    true (Window.is_outside_context outside_context);
  Alcotest.(check bool) "System_context does not satisfy is_outside_context"
    false (Window.is_outside_context extra_context);
  let durable = [ user 0; assistant 1; tool 1 ] in
  let durable_count, durable_digest = Window.atom_opening_index durable in
  let with_outside = durable @ [ outside_context ] in
  let labelled, outside_count = Window.annotate with_outside in
  let with_outside_count, with_outside_digest =
    Window.atom_opening_index with_outside
  in
  Alcotest.(check int) "Outside_context adds zero durable atoms"
    durable_count outside_count;
  Alcotest.(check int) "atom_opening_index matches annotate count"
    durable_count with_outside_count;
  Alcotest.(check bool) "Outside_context is labelled Pinned" true
    (match List.rev labelled with
     | (m, Window.Pinned) :: _ -> m == outside_context
     | [] | (_, Window.Atom _) :: _ -> false);
  for i = 0 to durable_count do
    Alcotest.(check (option string))
      (Printf.sprintf "atom %d opening digest unchanged by trailing Outside_context" i)
      (durable_digest i) (with_outside_digest i)
  done;
  let with_both = durable @ [ extra_context; outside_context ] in
  let both_count, both_digest = Window.atom_opening_index with_both in
  Alcotest.(check int) "System_context + Outside_context both add zero atoms"
    durable_count both_count;
  Alcotest.(check (option string)) "newest durable atom opener unchanged with both carriers"
    (durable_digest (durable_count - 1)) (both_digest (both_count - 1));
  let projected =
    ok_exn ~what:"outside context pinned across cut"
      (project ~capacity_bytes:60_000 (atoms (4 * k) @ [ outside_context ]))
  in
  Alcotest.(check bool) "Outside_context survives tail window cut" true
    (List.exists (fun (m : Types.message) -> m.origin = Types.Outside_context) projected)
;;

(* A whole history whose message numbers differ from its atom indexes: a
   pinned row heads it, another stands inside the tail, and tool rows join
   the atom their call opened. Messages 5 onwards are the tail, which drops
   atoms 0 and 1. *)
let numbered_history =
  [ extra_context
  ; user 0
  ; assistant 0
  ; tool 0
  ; tool 1
  ; user 1
  ; assistant 1
  ; tool 2
  ; extra_context
  ; user 2
  ; assistant 2
  ]
;;

let tail_first_message = 5
let tail_dropped_atoms = 2
let numbered_tail = List.filteri (fun index _ -> index >= tail_first_message) numbered_history

let message_position =
  Alcotest.testable
    (fun formatter -> function
       | Window.Before_list -> Format.pp_print_string formatter "before the list"
       | Window.Position atom -> Format.fprintf formatter "atom %d" atom
       | Window.Past_list -> Format.pp_print_string formatter "past the list")
    ( = )
;;

(* The digest of an atom is worked out once for one value of [openings]: every
   later answer is the first one's string, whichever domain asks. *)
let test_an_opening_digest_is_worked_out_once () =
  let openings = Window.openings_from ~first_message:tail_first_message numbered_tail in
  let atoms = List.init (Window.openings_atom_count openings) Fun.id in
  let answers () = List.map (Window.opening_digest openings) atoms in
  let asked_together = List.init 3 (fun _ -> Domain.spawn answers) |> List.map Domain.join in
  let fresh = List.map (Window.atom_opening_digest numbered_tail) atoms in
  List.iter
    (Alcotest.(check (list (option string))) "each domain is given the messages' digests" fresh)
    asked_together;
  let kept = answers () in
  Alcotest.(check (list (option string))) "and so is a later question" fresh kept;
  List.iter2
    (fun first again ->
       match first, again with
       | Some first, Some again ->
         Alcotest.(check bool) "a later answer is the kept string" true (first == again)
       | None, _ | _, None -> Alcotest.fail "an atom of the list has no digest")
    kept
    (answers ());
  Alcotest.(check (option string))
    "an atom past the list has none"
    None
    (Window.opening_digest openings (List.length atoms))
;;

let test_a_message_count_on_a_tail_reads_the_whole_history_atom () =
  let whole = Window.openings numbered_history in
  let tail = Window.openings_from ~first_message:tail_first_message numbered_tail in
  Alcotest.check message_position "a count that ends on a tool result gives the atom it joins"
    (Window.Position 1)
    (Window.atom_at_or_after whole ~message:3);
  Alcotest.check message_position "a count that ends on a pinned row gives the next atom"
    (Window.Position (4 - tail_dropped_atoms))
    (Window.atom_at_or_after tail ~message:8);
  for message = tail_first_message to List.length numbered_history do
    let on_whole =
      match Window.atom_at_or_after whole ~message with
      | Window.Position atom -> Window.Position (atom - tail_dropped_atoms)
      | (Window.Before_list | Window.Past_list) as off -> off
    in
    Alcotest.check message_position
      (Printf.sprintf "count %d names the same atom on the tail" message)
      on_whole
      (Window.atom_at_or_after tail ~message)
  done;
  Alcotest.check message_position "a count before the tail" Window.Before_list
    (Window.atom_at_or_after tail ~message:(tail_first_message - 1));
  Alcotest.check message_position "a count past the tail" Window.Past_list
    (Window.atom_at_or_after tail ~message:(List.length numbered_history + 1))
;;

(* [grid_history] is 7 atoms over 13 messages of 1,000 bytes each. Atoms
   open at messages 0, 1, 4, 5, 8, 9 and 12, and every assistant atom carries
   two tool results, so the atoms weigh 1, 3, 1, 3, 1, 3 and 1 thousand bytes.
   With a window of 4 messages the grid lines 0, 4, 8 and 12 offer cuts at
   atoms 0, 2, 4 and 6. *)
let grid_window = 4
let grid_history = atoms 7

let grid_cut ?(first_message = 0) ~available_bytes history =
  let capacity_bytes = available_bytes + measure_message_bytes Window.preamble_message in
  match
    Window.project_with_drop_from ~first_message ~window_messages:grid_window
      ~measure_message_bytes ~capacity_bytes ~reserved_bytes:0 history
  with
  | Ok projection -> projection
  | Error error -> Alcotest.failf "grid cut: %s" (Window.budget_error_to_string error)
;;

let texts (projection : Window.projection) = List.map (fun m -> first_text [ m ]) projection.messages

let test_empty_tail_announces_only_omitted_history () =
  List.iter
    (fun tail ->
       let capacity_bytes = total_bytes (Window.preamble_message :: tail) in
       let cut ~first_message history =
         Window.project_with_drop_from ~first_message ~allow_empty_history:true
           ~measure_message_bytes ~capacity_bytes ~reserved_bytes:0 history
         |> ok_exn ~what:"empty tail"
       in
       let whole = cut ~first_message:0 (user 0 :: tail) in
       let suffix = cut ~first_message:1 tail in
       let initial = cut ~first_message:0 tail in
       Alcotest.(check bool) "the whole cut announces the omitted atom" true
         (List.exists is_preamble whole.messages);
       Alcotest.(check (list string)) "the empty tail sends the same preamble and pinned rows"
         (texts whole) (texts suffix);
       fits_budget ~capacity_bytes ~reserved_bytes:0 suffix.messages;
       Alcotest.(check bool) "an initially empty history stays unchanged" true
         (initial.messages == tail))
    [ []; [ extra_context ] ]
;;

let test_the_grid_counts_message_numbers () =
  Alcotest.(check int) "9,000 bytes keep atoms 2 to 6, which open at message 4" 2
    (grid_cut ~available_bytes:9_000 grid_history).dropped_atoms;
  Alcotest.(check int) "4,500 bytes skip atom 5, which opens off the grid, for atom 6" 6
    (grid_cut ~available_bytes:4_500 grid_history).dropped_atoms;
  (* Counted with the pinned rows, atoms would open at messages 3, 4, 7, 8, ...
     and the grid would offer atoms 0, 1, 3 and 5: 9,000 bytes would cut at
     atom 3. *)
  let pinned = List.init 3 (fun _ -> extra_context) in
  Alcotest.(check int) "pinned rows ahead of the history do not move the grid" 2
    (grid_cut ~available_bytes:(9_000 + total_bytes pinned) (pinned @ grid_history)).dropped_atoms
;;

let test_a_tail_cuts_where_the_whole_history_does () =
  let tail_from first_message = List.filteri (fun index _ -> index >= first_message) grid_history in
  List.iter
    (fun available_bytes ->
       let whole = grid_cut ~available_bytes grid_history in
       let tail = grid_cut ~first_message:4 ~available_bytes (tail_from 4) in
       Alcotest.(check int)
         (Printf.sprintf "%d bytes cut the same atom on a tail from message 4" available_bytes)
         whole.dropped_atoms (tail.dropped_atoms + 2);
       Alcotest.(check (list string))
         (Printf.sprintf "%d bytes send the same messages" available_bytes)
         (texts whole) (texts tail))
    [ 5_000; 1_500 ];
  Alcotest.(check int)
    "a tail from message 5 offers no cut before the grid line at message 8" 1
    (grid_cut ~first_message:5 ~available_bytes:8_500 (tail_from 5)).dropped_atoms
;;

(* A tail of [grid_history] carries, from each of its atoms, the range the
   whole history carries from the same atom: the same messages, the preamble
   ahead of an assistant head included, and the same bytes. Atoms open at
   messages 0, 1, 4, 5, 8, 9 and 12, and a tail starts at each of them. *)
let test_a_range_from_a_tail_is_the_whole_history_range () =
  let atom_count = 7 in
  List.iteri
    (fun atoms_before first_message ->
       let tail = List.filteri (fun index _ -> index >= first_message) grid_history in
       for first_atom = 0 to atom_count - atoms_before - 1 do
         let whole, whole_bytes =
           Window.project_from_atom ~first_message:0 ~measure_message_bytes
             ~first_atom:(first_atom + atoms_before) grid_history
         in
         let on_tail, tail_bytes =
           Window.project_from_atom ~first_message ~measure_message_bytes ~first_atom tail
         in
         let label = Printf.sprintf "tail from message %d, atom %d" first_message first_atom in
         Alcotest.(check (list string)) (label ^ " sends the same messages") (texts whole) (texts on_tail);
         Alcotest.(check int) (label ^ " weighs the same") whole_bytes tail_bytes
       done)
    [ 0; 1; 4; 5; 8; 9; 12 ]
;;

(* A request opens at the later of its own place and the lane's capacity cut.
   A tail that starts at or before the grid line before the place opens it at
   the message the whole history does, whatever the capacity is (RFC
   keeper-checkpoint-cost-follows-what-a-turn-touches, S3f). *)
let test_a_tail_from_the_line_before_a_place_opens_where_the_whole_history_does () =
  let openers = [ 0; 1; 4; 5; 8; 9; 12 ] in
  let opens_at ~first_message ~available_bytes ~place =
    let list = List.drop first_message grid_history in
    let first_atom = (grid_cut ~first_message ~available_bytes list).dropped_atoms in
    Int.max place (Window.sends_from (Window.openings_from ~first_message list) ~first_atom)
  in
  List.iter
    (fun place ->
       let line = Tail_window_laws.reach_back [ grid_window ] place in
       List.filter (fun first_message -> first_message <= line) openers
       |> List.iter (fun first_message ->
         for whole_messages = 1 to List.length grid_history do
           let available_bytes = (1_000 * whole_messages) + 500 in
           Alcotest.(check int)
             (Printf.sprintf "place %d on a tail from message %d with %d bytes" place first_message
                available_bytes)
             (opens_at ~first_message:0 ~available_bytes ~place)
             (opens_at ~first_message ~available_bytes ~place)
         done))
    openers
;;

let test_a_request_start_on_a_tail_is_a_whole_history_number () =
  let whole = Window.openings numbered_history in
  let tail = Window.openings_from ~first_message:tail_first_message numbered_tail in
  Alcotest.(check int) "a request that leaves out nothing starts at message 0" 0
    (Window.sends_from whole ~first_atom:0);
  Alcotest.(check int) "a pinned row before the first sent atom is sent with it" 8
    (Window.sends_from tail ~first_atom:(4 - tail_dropped_atoms));
  for first_atom = 0 to Window.openings_atom_count tail do
    Alcotest.(check int)
      (Printf.sprintf "a request from tail atom %d starts where the whole history says" first_atom)
      (Window.sends_from whole ~first_atom:(first_atom + tail_dropped_atoms))
      (Window.sends_from tail ~first_atom);
    Alcotest.check message_position
      (Printf.sprintf "the start of tail atom %d reads back as that atom" first_atom)
      (Window.Position first_atom)
      (Window.atom_at_or_after tail ~message:(Window.sends_from tail ~first_atom))
  done
;;

let () =
  Alcotest.run
    "runtime_model_input_tail_window"
    [ ( "tail_window"
      , [ Alcotest.test_case "measured history preserves exact occurrences" `Quick
            test_measured_history_preserves_exact_occurrences
        ; Alcotest.test_case "measured history keeps no-atom and error boundaries" `Quick
            test_measured_history_keeps_no_atom_and_error_boundaries
        ; Alcotest.test_case "measured history releases source graphs" `Quick
            test_measured_history_releases_source_graphs
        ; Alcotest.test_case "identity when everything fits" `Quick
            test_identity_when_everything_fits
        ; Alcotest.test_case "empty list identity" `Quick
            test_empty_list_identity
        ; Alcotest.test_case "cut when over capacity" `Quick
            test_cut_when_over_capacity
        ; Alcotest.test_case "heavy atoms cut below the count threshold" `Quick
            test_heavy_atoms_cut_below_the_count_threshold
        ; Alcotest.test_case
            "next shrink clamps to lopsided newest atom"
            `Quick
            test_next_shrink_capacity_clamps_to_lopsided_newest_atom
        ; Alcotest.test_case
            "next shrink ignores materialized preamble"
            `Quick
            test_next_shrink_capacity_ignores_materialized_preamble
        ; Alcotest.test_case
            "next shrink rejects larger framed retry"
            `Quick
            test_next_shrink_rejects_larger_framed_retry
        ; Alcotest.test_case
            "next shrink walks past a boundary that frames larger"
            `Quick
            test_next_shrink_walks_past_a_boundary_that_frames_larger
        ; Alcotest.test_case
            "next shrink reaches the empty history past a larger clamp"
            `Quick
            test_next_shrink_reaches_the_empty_history_past_a_larger_clamp
        ; Alcotest.test_case
            "bootstrap floor drops the only prior atom"
            `Quick
            test_bootstrap_floor_drops_the_only_prior_atom
        ; Alcotest.test_case
            "bootstrap next shrink reaches zero history"
            `Quick
            test_bootstrap_next_shrink_reaches_zero_history
        ; Alcotest.test_case "cut point is stable while the budget holds" `Quick
            test_cut_point_is_stable_while_the_budget_holds
        ; Alcotest.test_case "exact cut when no quantized cut fits" `Quick
            test_exact_cut_when_no_quantized_cut_fits
        ; Alcotest.test_case "opening digest names the first message of each atom"
            `Quick test_opening_digest_names_the_first_message_of_each_atom
        ; Alcotest.test_case "an opening digest is worked out once" `Quick
            test_an_opening_digest_is_worked_out_once
        ; Alcotest.test_case "opening index counts atoms and defers encoding"
            `Quick test_opening_index_counts_atoms_and_defers_encoding
        ; Alcotest.test_case "dropping unsent reasoning widens the window"
            `Quick test_dropping_unsent_reasoning_widens_the_window
        ; Alcotest.test_case "tool results stay with their call" `Quick
            test_tool_results_stay_with_their_call
        ; Alcotest.test_case "preamble on assistant head" `Quick
            test_preamble_on_assistant_head
        ; Alcotest.test_case "no preamble when nothing is cut" `Quick
            test_no_preamble_when_nothing_is_cut
        ; Alcotest.test_case "extra context pinned" `Quick
            test_extra_context_pinned
        ; Alcotest.test_case "outside context pinned and excluded from atoms" `Quick
            test_outside_context_pinned_and_excluded_from_atoms
        ; Alcotest.test_case "stored historical context leaves with its span" `Quick
            test_stored_historical_context_leaves_with_its_span
        ; Alcotest.test_case "pinned bytes are charged before atoms" `Quick
            test_pinned_bytes_are_charged_before_atoms
        ; Alcotest.test_case "reservation exceeding capacity is typed" `Quick
            test_reservation_exceeding_capacity_is_typed
        ; Alcotest.test_case "single oversized atom is typed" `Quick
            test_single_oversized_atom_is_typed
        ; Alcotest.test_case "never returns an over-budget projection" `Quick
            test_never_returns_an_over_budget_projection
        ; Alcotest.test_case "leading orphan tools drop" `Quick
            test_leading_orphan_tools_drop_with_first_atom
        ; Alcotest.test_case "from-atom view keeps the atoms from the front" `Quick
            test_from_atom_view_keeps_the_atoms_from_the_front
        ; Alcotest.test_case "from-atom view keeps the working state under its own tag" `Quick
            test_from_atom_view_keeps_the_working_state_under_its_own_tag
        ; Alcotest.test_case "from-atom view at zero is the whole history" `Quick
            test_from_atom_view_at_zero_is_the_whole_history
        ; Alcotest.test_case "from-atom view past the newest atom keeps it" `Quick
            test_from_atom_view_past_the_newest_atom_keeps_it
        ; Alcotest.test_case "saved summary controls empty suffix preamble" `Quick
            test_saved_summary_controls_only_empty_suffix_preamble
        ; Alcotest.test_case "from-atom view measures only what it sends" `Quick
            test_from_atom_view_measures_only_what_it_sends
        ; Alcotest.test_case "deterministic" `Quick test_deterministic
        ] )
    ; ( "message counts"
      , [ Alcotest.test_case "a count on a tail reads the whole history's atom" `Quick
            test_a_message_count_on_a_tail_reads_the_whole_history_atom
        ; Alcotest.test_case "a request start on a tail is a whole-history number" `Quick
            test_a_request_start_on_a_tail_is_a_whole_history_number
        ] )
    ; ( "message grid"
      , [ Alcotest.test_case "the grid counts message numbers" `Quick
            test_the_grid_counts_message_numbers
        ; Alcotest.test_case "a tail cuts where the whole history does" `Quick
            test_a_tail_cuts_where_the_whole_history_does
        ; Alcotest.test_case "a tail from the line before a place opens where the whole does" `Quick
            test_a_tail_from_the_line_before_a_place_opens_where_the_whole_history_does
        ; Alcotest.test_case "an empty tail announces only omitted history" `Quick
            test_empty_tail_announces_only_omitted_history
        ; Alcotest.test_case "a range from a tail is the whole history's range" `Quick
            test_a_range_from_a_tail_is_the_whole_history_range
        ] )
    ]
;;
