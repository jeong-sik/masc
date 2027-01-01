(** Tests for {!Keeper_carried_front} (RFC keeper-context-window-in-tokens
    §10.4): where the carried range starts when no ledger holds the pair. *)

module Front = Masc.Keeper_carried_front
module Ledger = Masc.Keeper_model_input_ledger
module Window = Runtime_model_input_tail_window
module Types = Agent_core.Types

open Alcotest

(* The digest a record written by a turn whose front was atom [atom] carries;
   the records below are never checked against a history. *)
let carried_digest = function
  | Model_input_front.At_atom digest -> digest
  | Model_input_front.After_history _ | Model_input_front.Empty_history ->
    Alcotest.fail "expected a nonempty carried window"
;;

let recorded_digest atom =
  Agent_core_sha256.digest_string (Printf.sprintf "front-%d" atom)
  |> Agent_core_sha256.to_hex

let seed = function
  | Some (s : Front.seed) -> s.first_atom, s.source
  | None -> fail "a seed was expected"
;;

let source =
  testable
    (fun fmt s -> Format.pp_print_string fmt (Front.source_to_string s))
    ( = )
;;

let composer_t =
  testable
    (fun fmt c ->
       Format.pp_print_string fmt
         (match c with
          | Front.Composes_from_the_history -> "composes from the history"
          | Front.Hands_over_its_own_list -> "hands over its own list"
          | Front.Not_materialized -> "not materialized"))
    ( = )
;;

(* Every execution kind answers, and a runtime the catalog does not
   materialize answers that it is unknown rather than either. *)
let test_the_composer_is_read_from_the_execution_kind () =
  let agent_core =
    Runtime_execution.Agent_core
      (Runtime_account_access.seal_api
         (Agent_core.Llm_provider.Provider_config.make
            ~kind:Agent_core.Llm_provider.Provider_config.OpenAI_compat
            ~model_id:"model-a"
            ~base_url:"https://provider.example"
            ()))
  in
  check composer_t "agent core composes from the history" Front.Composes_from_the_history
    (Front.composer_of_execution agent_core);
  check composer_t "claude code hands over its own list" Front.Hands_over_its_own_list
    (Front.composer_of_execution
       (Runtime_execution.Claude_code { cli_path = "claude"; account_home = Masc_test_deps.claude_account (); model = None; timeout_s = 1. }));
  check composer_t "codex hands over its own list" Front.Hands_over_its_own_list
    (Front.composer_of_execution
       (Runtime_execution.Codex_app_server { cli_path = "codex"; account_home = Masc_test_deps.codex_account (); model = None; speed = None; timeout_s = 1. }));
  check composer_t "not in the catalog" Front.Not_materialized (Front.composer_of_runtime None)
;;

(* A ledger is built the way the turn driver builds one, by observing a
   request: its turn growth is abstract outside the ledger. *)
let ledger_with ~first_atom ~atom_count ends : Ledger.t =
  let request : Ledger.request =
    { prefix_digest = "f"
    ; first_atom
    ; atom_count
    ; ends
    ; tail_bytes = 0
    ; turn_context = false
    ; turn_boundary = None
    ; finished_turn = Ledger.Carried_whole
    ; demote_before = 0
    ; working_state = None
    }
  in
  (Ledger.observe ~digest_at:(fun _ -> None) None request None).Ledger.ledger
;;

let test_of_ledger_reads_the_last_request_front () =
  let ledger =
    ledger_with
      ~first_atom:7
      ~atom_count:20
      (Ledger.Carried_atoms { front_digest = "seven"; end_digest = "nineteen" })
  in
  let first_atom, src = seed (Front.of_ledger ledger) in
  check int "the ledger's front" 7 first_atom;
  check source "ledger" Front.Ledger src;
  check string "named by the digest the ledger recorded for it" "seven"
    (carried_digest (Option.get (Front.of_ledger ledger)).front);
  check bool "a ledger whose last request carried no atom names no front" true
    (Option.is_none
       (Front.of_ledger (ledger_with ~first_atom:0 ~atom_count:0 Ledger.No_atom_carried)))
;;

let text_message role text : Types.message =
  { origin = Llm_provider.Types.Conversation;  role; content = [ Types.Text text ]; name = None; tool_call_id = None; metadata = [] }
;;

(* [exchanges n] is [2n] atoms: a user message and an assistant reply each. *)
let exchanges n =
  List.concat_map
    (fun i ->
       [ text_message Types.User (Printf.sprintf "ask %d" i)
       ; text_message Types.Assistant (Printf.sprintf "answer %d" i)
       ])
    (List.init n Fun.id)
;;

let seed_at history first_atom : Front.seed =
  match Window.atom_opening_digest history first_atom with
  | Some front_digest -> { first_atom; front = Model_input_front.At_atom front_digest; source = Front.Ledger }
  | None -> fail "the seed's own history has the atom"
;;

let dropped =
  testable
    (fun fmt d -> Format.pp_print_string fmt (Front.dropped_front_to_string d))
    ( = )
;;

let kept_or_dropped = result (of_pp (fun fmt (s : Front.seed) -> Format.pp_print_int fmt s.first_atom)) dropped

(* 2026-09-17, msx-retro-mania: the attempt that measured the front added one
   atom it never saved, so the next turn's history was one atom shorter than
   the one the front was measured on. The front's atom opens with the same
   message in both, and the position holds. *)
let test_a_history_one_unsaved_atom_shorter_keeps_the_front () =
  let measured_on = exchanges 6 in
  let s = seed_at measured_on 8 in
  let next_turn = List.filteri (fun index _ -> index < 11) measured_on in
  check kept_or_dropped "the same message at atom 8" (Ok s)
    (Front.for_history ~digest_at:(Window.atom_opening_digest next_turn) s)
;;

(* A purge before the front pulls every later atom one index back: the index
   now opens with another message. A purge that took the front's own atom
   along with everything after it leaves no atom at the index. *)
let test_a_purge_drops_the_front_with_its_reason () =
  let measured_on = exchanges 6 in
  let s = seed_at measured_on 8 in
  let purged_before = List.filteri (fun index _ -> index <> 2) measured_on in
  check kept_or_dropped "another message at atom 8" (Error Front.Front_message_differs)
    (Front.for_history ~digest_at:(Window.atom_opening_digest purged_before) s);
  let cut_short = List.filteri (fun index _ -> index < 8) measured_on in
  check kept_or_dropped "no atom 8" (Error Front.Front_atom_missing)
    (Front.for_history ~digest_at:(Window.atom_opening_digest cut_short) s)
;;

(* The front atom is an assistant message; the tool result that answers it
   arrives after the front was measured and joins the same atom. The
   position is the opening message's, so the seed still holds. *)
let test_a_tool_result_joining_the_front_atom_keeps_the_front () =
  let assistant_call = text_message Types.Assistant "calling a tool" in
  let measured_on = exchanges 2 @ [ assistant_call ] in
  let s = seed_at measured_on 4 in
  let tool_result =
    { (text_message Types.Tool "tool output") with Types.tool_call_id = Some "call-1" }
  in
  let later = measured_on @ [ tool_result; text_message Types.User "next" ] in
  check kept_or_dropped "the tool result does not move the position" (Ok s)
    (Front.for_history ~digest_at:(Window.atom_opening_digest later) s)
;;

(* An [Empty_history] seed opens at atom 0. One that names a later atom names
   no front, so it falls as [Front_atom_missing] even on a history that holds
   that many atoms. A record no longer makes such a seed: a floor is written as
   [Floor] and dropped before it becomes one. This checks the guard in
   [for_history] that keeps the seed type total. *)
let test_an_empty_history_seed_past_atom_0_names_no_atom () =
  let history = exchanges 100 in
  let floor =
    { Front.first_atom = List.length history
    ; front = Model_input_front.Empty_history
    ; source = Front.Turn_record { turn = 2 }
    }
  in
  check kept_or_dropped "an empty-history seed past atom 0 names no atom"
    (Error Front.Front_atom_missing)
    (Front.for_history ~digest_at:(Window.atom_opening_digest history) floor)
;;

(* [since_seq] is exclusive and the ring's first entry carries seq 0. *)
let ring_cursor () =
  match Log.Ring.recent ~limit:1 () with
  | entry :: _ -> entry.Log.Ring.seq
  | [] -> -1
;;

(* The WARN lines one report writes on [keeper]'s log, oldest first. *)
let warnings_reported ~keeper read =
  let cursor = ring_cursor () in
  Front.warn_seed_read_failures ~keeper_name:keeper ~runtime_id:"glm" read;
  Log.Ring.recent ~since_seq:cursor ~order:`Oldest_first ()
  |> List.filter (fun (entry : Log.Ring.entry) ->
    Option.equal String.equal entry.Log.Ring.keeper_name (Some keeper)
    && String.equal entry.Log.Ring.module_name "Keeper"
    && (match entry.Log.Ring.level with
        | Log.Warn -> true
        | Log.Debug | Log.Info | Log.Error -> false))
;;

let test_a_seed_read_reports_each_failure_once () =
  let unreadable = Some { Front.count = 2; first_reason = "fixture row" } in
  let boundary_error = Some "turn boundary line 3: fixture" in
  check int "a clean read writes nothing" 0
    (List.length (warnings_reported ~keeper:"warn-clean" Front.no_seed_read));
  check int "a seed alone writes nothing" 0
    (List.length
       (warnings_reported ~keeper:"warn-seed"
          { Front.no_seed_read with
            Front.seed =
              Some
                { Front.first_atom = 3
                ; front = Model_input_front.At_atom (recorded_digest 3)
                ; source = Front.Ledger
                }
          }));
  check int "unreadable records write one line" 1
    (List.length
       (warnings_reported ~keeper:"warn-unreadable" { Front.no_seed_read with Front.unreadable }));
  (match
     warnings_reported ~keeper:"warn-boundary" { Front.no_seed_read with Front.boundary_error }
   with
   | [ entry ] ->
     check bool "the boundary line carries the store's detail" true
       (Astring.String.is_infix ~affix:"turn boundary line 3: fixture" entry.Log.Ring.message);
     check bool "and the runtime whose request it started" true
       (Astring.String.is_infix ~affix:"glm" entry.Log.Ring.message)
   | other -> failf "expected one boundary line, got %d" (List.length other));
  check int "both failures write a line each" 2
    (List.length
       (warnings_reported ~keeper:"warn-both"
          { Front.no_seed_read with Front.unreadable; boundary_error }))
;;

let test_clamp_keeps_the_front_on_an_atom () =
  check int "below zero" 0 (Front.clamp ~atom_count:5 (-2));
  check int "past the newest" 4 (Front.clamp ~atom_count:5 9);
  check int "inside" 3 (Front.clamp ~atom_count:5 3);
  check int "empty history" 0 (Front.clamp ~atom_count:0 3)
;;

let test_origin_json_names_its_kind () =
  let kind origin =
    Yojson.Safe.Util.(Front.origin_to_json origin |> member "kind" |> to_string)
  in
  check string "ledger" "ledger" (kind (Front.Carried Front.Ledger));
  check string "turn record" "turn_record" (kind (Front.Carried (Front.Turn_record { turn = 3 })));
  check string "rule 1" "turn_start_after_refusal"
    (kind (Front.Carried Front.Turn_start_after_refusal));
  check string "rule 8" "this_turn_start_after_refusal"
    (kind (Front.Carried Front.This_turn_start_after_refusal));
  check string "the read end" "covered" (kind (Front.Covered { end_atom = 4 }));
  check string "turn start" "turn_start" (kind (Front.Turn_start { end_atom = 12 }));
  check int "and the turn start names its atom" 12
    Yojson.Safe.Util.(Front.origin_to_json (Front.Turn_start { end_atom = 12 }) |> member "end_atom" |> to_int);
  let unknown = Front.Turn_start_unknown { reason = "boundary read failed: fixture" } in
  check string "unknown turn start" "turn_start_unknown" (kind unknown);
  check string "and the unknown turn start names its reason" "boundary read failed: fixture"
    Yojson.Safe.Util.(Front.origin_to_json unknown |> member "reason" |> to_string)
;;

(* The Agent Core request reports an unknown turn start by the origin of the
   range it composed: only a range that opened there is reported. *)
let test_only_an_unknown_start_origin_warns () =
  let keeper_name = "front-origin" in
  let latest () =
    match Log.Ring.recent ~limit:1 () with
    | [] -> -1
    | entry :: _ -> entry.Log.Ring.seq
  in
  let warnings ~since =
    Log.Ring.recent ~since_seq:since ~min_level:(Log.level_to_int Log.Warn) ()
    |> List.filter (fun (entry : Log.Ring.entry) ->
      Option.equal String.equal entry.keeper_name (Some keeper_name))
    |> List.length
  in
  let before_unknown = latest () in
  Front.warn_if_origin_is_unknown_start ~keeper_name
    (Front.Turn_start_unknown { reason = "no end line matches" });
  check int "a range opened at the unknown start is reported" 1
    (warnings ~since:before_unknown);
  let before_others = latest () in
  List.iter (Front.warn_if_origin_is_unknown_start ~keeper_name)
    [ Front.Turn_start { end_atom = 3 }; Front.Covered { end_atom = 2 } ];
  check int "a range opened anywhere else is not" 0 (warnings ~since:before_others)
;;

(* Turn records name a range's start by message number (RFC
   keeper-checkpoint-cost-follows-what-a-turn-touches §4 S3c1). The history
   below opens with a pinned context message, so atom [k] opens at message
   [k + 1] and a record read as an atom index would name the wrong atom. *)
let pinned_context : Types.message =
  { origin = Llm_provider.Types.System_context
  ; role = Types.System
  ; content = [ Types.Text "context" ]
  ; name = None
  ; tool_call_id = None
  ; metadata = []
  }
;;

let offset_history = pinned_context :: exchanges 2

let witness_of history atom =
  match Window.opening_witness (Window.openings history) atom with
  | Some witness -> witness
  | None -> fail "the history has the atom"
;;

let recorded ?(trace = "trace-1") ?(runtime = "glm") ?(refused = false) ~turn
      ~transmitted_atoms model_input_front : Turn_record.t =
  let window =
    { Turn_record.transmitted_atoms; measurement = Turn_record.Wire_shape; model_input_front }
  in
  { request_observations = []
  ; execution_ids = []
  ; keeper = "alpha"
  ; agent_name = "alpha-agent"
  ; turn_kind = Turn_record.Direct
  ; trace_id = trace
  ; absolute_turn = turn
  ; turn_ref = Ids.Turn_ref.make ~trace_id:trace ~absolute_turn:turn
  ; prompt_link = Prompt_capture_link.Legacy_prompt_link
  ; blocks = []
  ; input_components = None
  ; tool_surface_ref = None
  ; runtime_profile = runtime
  ; selected_model = None
  ; finish_reason = Some "completed"
  ; context_window = None
  ; provider_context_window = None
  ; price_input_per_million = None
  ; price_output_per_million = None
  ; request_latency_ms = None
  ; ttfrc_ms = None
  ; request_wire_observation = None
  ; model_input_window = Some window
  ; response_observed_model_input =
      (if refused then None else Some { runtime_profile = runtime; window })
  ; refused_model_input =
      (if refused
       then
         Some
           { runtime_profile = runtime
           ; window
           ; refusal = Turn_record.Model_error_not_retryable
           }
       else None)
  ; raw_trace_run_ref = None
  ; sampling = { temperature = None; top_p = None; max_tokens = None; enable_thinking = None }
  ; usage =
      { input_tokens = None
      ; output_tokens = None
      ; cache_creation_input_tokens = None
      ; cache_read_input_tokens = None
      ; scope = Runtime_usage_scope.Per_request
      ; input_provenance = None
      }
  ; turn_output_tokens = None
  ; causal_origin = None
  ; ts = 1_787_600_000.
  }
;;

let read_rows ?(runtime_id = "glm") history records =
  Front.seed_read_of_rows ~trace_id:"trace-1" ~runtime_id ~openings:(Window.openings history)
    (List.map Turn_record.to_json records)
;;

let dropped_reasons (read : Front.seed_read) =
  List.map
    (function
      | Front.Dropped_seed { turn; reason; front = _ } -> "seed", turn, reason
      | Front.Dropped_refused_start { refused; reason } -> "refused", refused.turn, reason)
    read.dropped
;;

let dropped_t =
  list
    (triple string int
       (testable (fun fmt d -> Format.pp_print_string fmt (Front.dropped_front_to_string d)) ( = )))
;;

let test_observe_names_the_front_by_the_message_that_opens_it () =
  let openings = Window.openings offset_history in
  let observed dropped_atoms =
    match
      Window.observe openings { Window.messages = []; dropped_atoms; atom_count = 4 }
    with
    | Some observation -> observation.Window.model_input_front
    | None -> fail "the history has every witness"
  in
  let message = function
    | Model_input_front.Stored.At_atom { message; digest = _ } -> "at_atom", message
    | Model_input_front.Stored.From_first_atom { message; digest = _ } -> "from_first_atom", message
    | Model_input_front.Stored.After_history { message; digest = _ } -> "after_history", message
    | Model_input_front.Stored.Empty_history -> "empty_history", -1
    | Model_input_front.Stored.Floor -> "floor", -1
    | Model_input_front.Stored.Handoff_list -> "handoff_list", -1
  in
  check (pair string int) "a window that skipped atoms 0 and 1 opens at message 3"
    ("at_atom", 3) (message (observed 2));
  check (pair string int) "a window that skipped nothing names the first atom's message"
    ("from_first_atom", 1) (message (observed 0));
  check (pair string int) "a window that carried no atom names the last atom's message"
    ("after_history", 4) (message (observed 4));
  check (pair string int) "a history with no atom is empty" ("empty_history", -1)
    (message
       (match
          Window.observe (Window.openings [])
            { Window.messages = []; dropped_atoms = 0; atom_count = 0 }
        with
        | Some observation -> observation.Window.model_input_front
        | None -> fail "an empty history needs no witness"))
;;

(* A tail from message 3 on holds atoms 2 and 3 of the history. *)
let test_a_tail_carried_whole_names_its_first_atom_as_a_later_one () =
  let tail = List.filteri (fun index _ -> index >= 3) offset_history in
  match
    Window.observe
      (Window.openings_from ~first_message:3 tail)
      { Window.messages = tail; dropped_atoms = 0; atom_count = 2 }
  with
  | Some { Window.model_input_front = Model_input_front.Stored.At_atom witness; transmitted_atoms } ->
    check int "both atoms went" 2 transmitted_atoms;
    check bool "named as the whole history names atom 2" true
      (witness = witness_of offset_history 2)
  | Some
      { Window.model_input_front =
          Model_input_front.Stored.(
            From_first_atom _ | After_history _ | Empty_history | Floor | Handoff_list)
      ; _
      }
  | None -> fail "the request left out the messages before the tail"
;;

let test_a_recorded_front_reads_as_the_atom_its_message_opens () =
  let witness = witness_of offset_history 2 in
  check int "atom 2 opens at message 3" 3 witness.message;
  let read =
    read_rows offset_history
      [ recorded ~turn:5 ~transmitted_atoms:2 (Model_input_front.Stored.At_atom witness) ]
  in
  let first_atom, src = seed read.seed in
  check int "the seed is the atom that message opens" 2 first_atom;
  check source "the record's turn" (Front.Turn_record { turn = 5 }) src;
  check string "witnessed by the recorded digest" witness.digest
    (carried_digest (Option.get read.seed).front);
  check dropped_t "nothing dropped" [] (dropped_reasons read);
  let after =
    read_rows offset_history
      [ recorded ~turn:6 ~transmitted_atoms:0
          (Model_input_front.Stored.After_history (witness_of offset_history 3))
      ]
  in
  check int "an empty window opens past the last atom it names" 4 (fst (seed after.seed))
;;

let test_a_recorded_front_the_history_does_not_open_is_dropped () =
  let witness = witness_of offset_history 2 in
  let rows = [ recorded ~turn:5 ~transmitted_atoms:2 (Model_input_front.Stored.At_atom witness) ] in
  let replaced =
    List.mapi
      (fun i message -> if i = 3 then text_message Types.User "asked again" else message)
      offset_history
  in
  let read = read_rows replaced rows in
  check bool "no seed" true (Option.is_none read.seed);
  check dropped_t "another message opens that atom" [ "seed", 5, Front.Front_message_differs ]
    (dropped_reasons read);
  let shorter = read_rows (List.filteri (fun i _ -> i < 3) offset_history) rows in
  check bool "no seed on a shorter history" true (Option.is_none shorter.seed);
  check dropped_t "no atom opens at that message" [ "seed", 5, Front.Front_atom_missing ]
    (dropped_reasons shorter)
;;

let test_a_whole_history_record_leaves_the_older_front () =
  let read =
    read_rows offset_history
      [ recorded ~turn:4 ~transmitted_atoms:3
          (Model_input_front.Stored.At_atom (witness_of offset_history 1))
      ; recorded ~turn:5 ~transmitted_atoms:4
          (Model_input_front.Stored.From_first_atom (witness_of offset_history 0))
      ]
  in
  check (pair int source) "the older record's front stands"
    (1, Front.Turn_record { turn = 4 }) (seed read.seed)
;;

let test_a_floor_record_drops_the_seed () =
  let read =
    read_rows offset_history
      [ recorded ~turn:4 ~transmitted_atoms:3
          (Model_input_front.Stored.At_atom (witness_of offset_history 1))
      ; recorded ~turn:5 ~transmitted_atoms:0 Model_input_front.Stored.Floor
      ]
  in
  check bool "the floor leaves no seed, not the older front" true (Option.is_none read.seed);
  check dropped_t "and drops no position" [] (dropped_reasons read)
;;

let test_a_handoff_list_record_names_no_place_in_the_history () =
  let rows ~refused =
    [ recorded ~turn:4 ~transmitted_atoms:3
        (Model_input_front.Stored.At_atom (witness_of offset_history 1))
    ; recorded ~turn:5 ~refused ~transmitted_atoms:2 Model_input_front.Stored.Handoff_list
    ]
  in
  let answered = read_rows offset_history (rows ~refused:false) in
  check bool "the newest answer went to a handoff list, so no older front seeds" true
    (Option.is_none answered.seed);
  check dropped_t "and no position was lost" [] (dropped_reasons answered);
  let refused = read_rows offset_history (rows ~refused:true) in
  check bool "a refused handoff list refuses no place either" true
    (Option.is_none refused.refused_start);
  check dropped_t "and drops nothing" [] (dropped_reasons refused)
;;

let test_a_refused_whole_history_starts_at_the_first_atom () =
  let read =
    read_rows offset_history
      [ recorded ~turn:6 ~refused:true ~transmitted_atoms:4
          (Model_input_front.Stored.From_first_atom (witness_of offset_history 0))
      ]
  in
  match read.refused_start with
  | Some refused ->
    check int "the refused range opened on atom 0" 0 refused.first_atom;
    check int "from that record" 6 refused.turn
  | None -> fail "the refusal stands for this runtime"
;;

let test_a_record_with_the_old_window_keys_does_not_decode () =
  let row =
    Turn_record.to_json
      (recorded ~turn:5 ~transmitted_atoms:2
         (Model_input_front.Stored.At_atom (witness_of offset_history 2)))
  in
  check bool "the record decodes" true (Result.is_ok (Turn_record.of_json row));
  let with_total =
    match row with
    | `Assoc fields -> `Assoc (("total_atoms", `Int 4) :: fields)
    | _ -> fail "a record is an object"
  in
  check bool "a total_atoms key is refused" true (Result.is_error (Turn_record.of_json with_total))
;;

let () =
  run
    "keeper_carried_front"
    [ ( "reads"
      , [ test_case "composer from the execution kind" `Quick
            test_the_composer_is_read_from_the_execution_kind
        ; test_case "a seed read reports each failure once" `Quick
            test_a_seed_read_reports_each_failure_once
        ; test_case "an empty-history seed past atom 0 names no atom" `Quick
            test_an_empty_history_seed_past_atom_0_names_no_atom
        ] )
    ; ( "recorded front"
      , [ test_case "observe names the front by its message" `Quick
            test_observe_names_the_front_by_the_message_that_opens_it
        ; test_case "a tail carried whole names its first atom as a later one" `Quick
            test_a_tail_carried_whole_names_its_first_atom_as_a_later_one
        ; test_case "a recorded front reads as the atom its message opens" `Quick
            test_a_recorded_front_reads_as_the_atom_its_message_opens
        ; test_case "a recorded front the history does not open is dropped" `Quick
            test_a_recorded_front_the_history_does_not_open_is_dropped
        ; test_case "a whole-history record leaves the older front" `Quick
            test_a_whole_history_record_leaves_the_older_front
        ; test_case "a floor record drops the seed" `Quick test_a_floor_record_drops_the_seed
        ; test_case "a handoff list record names no place in the history" `Quick
            test_a_handoff_list_record_names_no_place_in_the_history
        ; test_case "a refused whole history starts at the first atom" `Quick
            test_a_refused_whole_history_starts_at_the_first_atom
        ; test_case "a record with the old window keys does not decode" `Quick
            test_a_record_with_the_old_window_keys_does_not_decode
        ] )
    ; ( "front"
      , [ test_case "of_ledger" `Quick test_of_ledger_reads_the_last_request_front
        ; test_case "one unsaved atom shorter keeps the front" `Quick
            test_a_history_one_unsaved_atom_shorter_keeps_the_front
        ; test_case "a purge drops the front with its reason" `Quick
            test_a_purge_drops_the_front_with_its_reason
        ; test_case "a joining tool result keeps the front" `Quick
            test_a_tool_result_joining_the_front_atom_keeps_the_front
        ; test_case "clamp" `Quick test_clamp_keeps_the_front_on_an_atom
        ; test_case "origin json" `Quick test_origin_json_names_its_kind
        ; test_case "only an unknown start origin warns" `Quick
            test_only_an_unknown_start_origin_warns
        ] )
    ]
;;
