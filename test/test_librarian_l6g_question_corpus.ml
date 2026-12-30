(* The question the Librarian asks, built by [Masc.Librarian_question.make]
   from the real [config/prompts/librarian.ask.md] and structured
   [Librarian_read_unit.t] values: the layout of its single User message and
   the JSON shape of each unit. *)

open Alcotest
module Question = Masc.Librarian_question
module Read_result = Masc.Librarian_read_result
module Read_unit = Masc.Librarian_read_unit
module Missing = Masc.Librarian_unit
module Log = Masc.Librarian_log
module Lane = Masc.Librarian_memory_lane
module Effects = Masc.Librarian_effects
module Current = Masc.Keeper_memory_os_current_types
module Types = Masc.Keeper_memory_os_types
module Turn_log = Masc.Keeper_turn_log
module Digest = Agent_core.Checkpoint_objects
module Agent = Agent_core.Types

let render_ask_prompt () =
  Prompt_registry.clear ();
  Prompt_registry.set_markdown_dir (Masc_test_deps.source_path "config/prompts");
  Masc.Prompt_defaults.init ();
  Fun.protect
    ~finally:Prompt_registry.clear
    (fun () ->
       match Prompt_registry.render_prompt_template "librarian.ask" [] with
       | Ok rendered -> rendered
       | Error detail -> failf "failed to render librarian.ask: %s" detail)
;;

let make_lane prompt : Lane.question_side =
  { prompt
  ; answer_schemas = Masc.Librarian_answer.schemas
  ; max_output_tokens = 4096
  }
;;

let turn_log =
  match Turn_log.Log_id.of_string (String.make 32 'c') with
  | Some id -> id
  | None -> fail "test log id must be 32 lowercase hex chars"
;;

let mark closed_messages : Turn_log.mark =
  { trace = "trace-l6g"
  ; closed_messages
  ; session = "session-l6g"
  ; history_bytes = 0
  ; internal_bytes = 0
  ; chat_bytes = 0
  ; external_rows = 0
  }
;;

let from_commit ?(working_state = Some "PR release blockers under review") () : Log.line =
  Log.Committed
    { seq = 1
    ; at = 1_763_400_000.0
    ; basis = Digest.digest_of_bytes "before"
    ; after = Digest.digest_of_bytes "after"
    ; revision = 2
    ; cause = Log.Adopt { by = "operator"; observed = Digest.digest_of_bytes "after" }
    ; effects = Effects.empty
    ; turn_log
    ; turn_log_offset = 0
    ; covers_through = Log.Before_first
    ; covered = mark 0
    ; working_state
    }
;;

let reach : Read_result.reach =
  { line = 420
  ; within = Log.Whole
  ; covered = mark 4
  ; turn_log_offset = 512
  ; conversation = Goes_on
  }
;;

let authored : Types.origin = { kind = Types.Authored; trace_id = "trace-l6g" }

let held ?(first_seen = 1_763_400_000.0) ?(category = Types.Fact) claim : Types.fact =
  Types.observed ~claim ~category ~now:first_seen ~origin:authored
;;

let memory_of facts : Current.t =
  { revision = 2
  ; updated_at = 1_763_400_000.0
  ; source = { kind = Current.Librarian; trace_id = "trace-l6g" }
  ; facts
  ; change = { added = []; removed = []; retained = 0; invalidated = [] }
  }
;;

let opened ?(runtime = "glm") () : Read_unit.opened_line =
  Opened_read { runtime; task = Turn_log.No_task; stimuli = [] }
;;

let offered_of (units : Read_unit.t list) : Masc.Librarian_width.offered =
  let item_count (u : Read_unit.t) =
    match u.kind with
    | Read_unit.Turn { unattributed; own; _ } -> List.length unattributed + List.length own
    | Read_unit.Reset { items; _ } -> List.length items
  in
  let non_empty = List.filter (fun n -> n > 0) (List.map item_count units) in
  { Masc.Librarian_width.units = List.length non_empty
  ; head_items = (match non_empty with head :: _ -> head | [] -> 0)
  }
;;

let make_question ?(working_state = Some "PR release blockers under review") prompt facts units =
  let lane = make_lane prompt in
  match
    Question.make ~lane
      ~from:(from_commit ~working_state ())
      ~shows:(With_memory { memory = memory_of facts; promoted = Some [] })
      ~reach ~trace:"trace-l6g" ~offered:(offered_of units) units
  with
  | Question.Made { question; text; schema = (_ : Yojson.Safe.t) } -> question, text
  | Question.Nothing_readable _ -> fail "expected Question.Made for non-empty units"
;;

let extract_trailing_lines prompt text =
  let prefix = prompt ^ "\nquestion: " in
  check bool "User message starts directly with rendered librarian.ask.md + question: line"
    true (String.starts_with ~prefix text);
  let rest = String.sub text (String.length prompt + 1) (String.length text - String.length prompt - 1) in
  match String.split_on_char '\n' (String.trim rest) with
  | [ q; mem; ws; (_ : string); units; q_end ] -> q, mem, ws, units, q_end
  | lines -> failf "expected 6 trailer lines after prompt, got %d" (List.length lines)
;;

let json_after_label label line =
  check bool ("line starts with " ^ label) true (String.starts_with ~prefix:label line);
  let raw = String.sub line (String.length label) (String.length line - String.length label) in
  Yojson.Safe.from_string raw
;;

let test_question_envelope_and_unit_wire_shapes () =
  let prompt = render_ask_prompt () in
  let existing = held ~category:Types.Constraint "Do not force-push to protected main" in
  let units : Read_unit.t list =
    [ { line = 100
      ; at = 1_763_600_000.0
      ; kind =
          Read_unit.Turn
            { turn = 10
            ; outcome = Turn_log.Completed
            ; opened = opened ()
            ; unattributed = []
            ; own =
                [ { index = 0
                  ; name = { store = Missing.Agent_core; at = 0 }
                  ; body =
                      Read_unit.Message
                        (Agent.make_message
                           ~origin:Agent.System_context
                           ~role:Agent.User
                           [ Agent.text_block "Recalled Memory: Do not force-push to protected main" ])
                  }
                ; { index = 1
                  ; name = { store = Missing.Agent_core; at = 1 }
                  ; body = Read_unit.Message (Agent.user_msg "Switch Staging smoke port to 18935 tomorrow")
                  }
                ; { index = 2
                  ; name = { store = Missing.Agent_core; at = 2 }
                  ; body =
                      Read_unit.Message
                        (Agent.make_message
                           ~role:Agent.Assistant
                           [ Agent.ToolUse { id = "call-9"; name = "health_probe"; input = `Null } ])
                  }
                ; { index = 3
                  ; name = { store = Missing.Agent_core; at = 3 }
                  ; body =
                      Read_unit.Message
                        (Agent.tool_result_msg ~tool_use_id:"call-9" ~content:"HTTP 200" ())
                  }
                ]
            }
      ; missing = []
      }
    ; { line = 220
      ; at = 1_763_600_120.0
      ; kind =
          Read_unit.Turn
            { turn = 18
            ; outcome = Turn_log.Close_missing
            ; opened = opened ~runtime:"claude_code" ()
            ; unattributed = []
            ; own =
                [ { index = 0
                  ; name = { store = Missing.Agent_core; at = 0 }
                  ; body = Read_unit.Message (Agent.user_msg "process crashed")
                  }
                ]
            }
      ; missing = []
      }
    ; { line = 340
      ; at = 1_763_600_240.0
      ; kind =
          Read_unit.Reset
            { cause = Turn_log.Cleared
            ; items =
                [ { index = 0
                  ; name = { store = Missing.Agent_core; at = 0 }
                  ; body = Read_unit.Message (Agent.user_msg "context cleared")
                  }
                ]
            }
      ; missing =
          [ Missing.Bundle { bundle = Digest.digest_of_bytes "b"; skip = 0; take = 2 }
          ; Missing.Chat_bytes { from = 10; until = 90 }
          ]
      }
    ]
  in
  let question, text = make_question prompt [ existing ] units in
  let q_line, mem_line, ws_line, units_line, q_end_line = extract_trailing_lines prompt text in
  check string "question line" ("question: " ^ question.id.front) q_line;
  check string "question-end line" ("question-end: " ^ question.id.back) q_end_line;
  let open Yojson.Safe.Util in
  let mem_json = json_after_label "memory: " mem_line |> to_list in
  check int "1 held fact in memory" 1 (List.length mem_json);
  check string "memory fact m1 name" "m1" (List.hd mem_json |> member "name" |> to_string);
  check string "working_state compact json" "PR release blockers under review"
    (json_after_label "working_state: " ws_line |> to_string);
  let units_json = json_after_label "units: " units_line |> to_list in
  check int "3 units emitted" 3 (List.length units_json);
  let u1 = List.nth units_json 0 in
  let u2 = List.nth units_json 1 in
  let u3 = List.nth units_json 2 in
  check string "u1 kind" "turn" (u1 |> member "kind" |> to_string);
  check bool "u1 carries closed_at string" true
    (match u1 |> member "closed_at" with `String s -> String.length s > 0 | _ -> false);
  let u1_own = u1 |> member "own" |> to_list in
  check string "System_context item omits prose and emits runtime_context" "system_context"
    (List.hd u1_own |> member "runtime_context" |> to_string);
  check bool "System_context item omits content field" true
    (List.hd u1_own |> member "content" = `Null);
  check string "u2 Close_missing emits closed_after_admission" "turn"
    (u2 |> member "kind" |> to_string);
  check bool "u2 omits own field" true (u2 |> member "own" = `Null);
  check int "u2 closed_after_admission has 1 item" 1
    (u2 |> member "closed_after_admission" |> to_list |> List.length);
  check string "u3 kind reset" "reset" (u3 |> member "kind" |> to_string);
  check string "u3 cause cleared" "cleared" (u3 |> member "cause" |> to_string);
  check int "u3 missing lists 2 descriptors" 2 (u3 |> member "missing" |> to_list |> List.length)
;;

(* Supply the model's decision explicitly. The writer can attest which
   version was changed and which evidence supports it. It cannot tell
   whether a natural-language correction is true. *)
let test_edition_specific_correction () =
  let module Answer = Masc.Librarian_answer in
  let prior = held ~category:Types.Constraint "2판은 승인이 필요하다" in
  let stays = held ~category:Types.Constraint "1판은 승인이 필요하다" in
  let facts = [ prior; stays ] in
  let corrected = "2판은 승인이 필요 없다" in
  let separate = "3판은 승인이 필요하다" in
  let prompt = render_ask_prompt () in
  let unit : Read_unit.t =
    { line = 420
    ; at = 1_763_600_000.0
    ; kind =
        Read_unit.Turn
          { turn = 17
          ; outcome = Turn_log.Rolled_over
          ; opened = opened ()
          ; unattributed = []
          ; own =
              [ { index = 0
                ; name = { store = Missing.Agent_core; at = 0 }
                ; body =
                    Read_unit.Message
                      (Agent.user_msg "정정합니다. 2판만 승인이 필요 없고, 1판과 3판은 필요합니다.")
                }
              ]
          }
    ; missing = []
    }
  in
  let question, text = make_question ~working_state:None prompt facts [ unit ] in
  let _, mem, _, units, _ = extract_trailing_lines prompt text in
  let open Yojson.Safe.Util in
  let ref_for (fact : Types.fact) =
    json_after_label "memory: " mem |> to_list
    |> List.find (fun row -> member "claim" row = `String fact.claim)
    |> member "name" |> to_string
  in
  let observed = json_after_label "units: " units |> index 0 in
  let from_units = [ member "name" observed |> to_string ] in
  let statement claim : Answer.new_fact =
    { claim; category = Types.Constraint; basis = Types.Observed Types.Transcript; from_units }
  in
  let ops : Answer.op list =
    [ Revise { ref_ = ref_for prior; into = statement corrected }
    ; Seen { ref_ = ref_for stays; from_units }
    ; Add (statement separate)
    ]
  in
  let wire = Answer.to_json { question = question.id; working_state = Keep; ops } in
  let answer =
    match Answer.of_json ~asked:question.id wire with
    | Ok answer -> answer
    | Error reason -> fail (Answer.rejection_kind reason)
  in
  let result =
    Masc.Librarian_plan.of_answer
      ~keeper:"editor"
      ~shown:(Read question.shown)
      ~facts
      ~removed_since:[]
      ~at:(unit.at +. 600.)
      ~trace_id:question.trace
      answer
  in
  check (list string) "the three rules coexist"
    (List.sort String.compare [ stays.claim; corrected; separate ])
    (List.map (fun (fact : Types.fact) -> fact.claim) result.facts |> List.sort String.compare);
  let effects = result.effects in
  check (list string) "only the first edition was confirmed" [ Types.memory_id stays ] effects.touched;
  (match effects.removed with
   | [ old, Effects.Revised_into id ] ->
     check string "replaced the second edition" prior.claim old.claim;
     check string "correction lineage" (Types.memory_id_of_claim corrected) id
   | _ -> fail "expected one targeted correction");
  List.iter
    (fun (fact : Types.fact) ->
       check (list int) "each rule cites this observation" [ unit.line ]
         (List.assoc (Types.memory_id fact) effects.sources))
    result.facts
;;

let test_prompt_contract () =
  Prompt_registry.clear ();
  Prompt_registry.set_markdown_dir (Masc_test_deps.source_path "config/prompts");
  Masc.Prompt_defaults.init ();
  Fun.protect
    ~finally:Prompt_registry.clear
    (fun () ->
       check bool "librarian.ask resolves from File source" true
         (match Prompt_registry.prompt_source "librarian.ask" with
          | Prompt_registry.File -> true
          | Prompt_registry.Override | Prompt_registry.Missing -> false);
       check bool "old librarian-l6 key is Missing" true
         (match Prompt_registry.prompt_source "librarian-l6" with
          | Prompt_registry.Missing -> true
          | Prompt_registry.File | Prompt_registry.Override -> false);
       (match Prompt_registry.render_prompt_template "librarian.ask" [] with
        | Ok rendered ->
          check bool "rendered librarian.ask prompt is non-empty" true
            (String.trim rendered <> "")
        | Error detail -> failf "librarian.ask failed to render: %s" detail);
       let ask_issues =
         Prompt_registry.validate_prompt_templates ()
         |> List.filter (fun (key, (_ : string)) -> String.equal key "librarian.ask")
       in
       check int "librarian.ask has zero undeclared template variables" 0
         (List.length ask_issues))
;;

let () =
  run "librarian_l6g_question_corpus"
    [ ( "question_make"
      , [ test_case "L6c Librarian_question.make prompt + unit JSON wire shapes" `Quick
            test_question_envelope_and_unit_wire_shapes
        ; test_case "one edition changes, one is confirmed and another is new" `Quick
            test_edition_specific_correction
        ] )
    ; "prompt_contract", [ test_case "librarian.ask.md registry contract" `Quick test_prompt_contract ]
    ]
;;
