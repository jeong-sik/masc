(* What one event does to a Keeper's writer (RFC librarian-call-only-proposes
   §9.2, §9.3): each row of the writer's table and of the current ask's
   result, a late answer, a direct write while an ask is out, and an
   operator's act. No model is called: each ask's result is made here. *)

open Alcotest
module Machine = Masc.Librarian_machine
module Level = Masc.Librarian_level
module Store = Masc.Librarian_store
module Log = Masc.Librarian_log
module Log_store = Masc.Librarian_log_store
module Direct = Masc.Librarian_direct
module Effects = Masc.Librarian_effects
module Envelope = Masc.Librarian_envelope
module Answer = Masc.Librarian_answer
module Lane = Masc.Librarian_memory_lane
module Read_result = Masc.Librarian_read_result
module Unread = Masc.Librarian_unread
module Snapshot_codec = Masc.Keeper_memory_os_snapshot_codec
module Types = Masc.Keeper_memory_os_types
module Turn_log = Masc.Keeper_turn_log
module Turn_store = Masc.Keeper_turn_log_store
module Registry = Runtime_exact_output_registry
module Backpressure = Runtime_candidate_backpressure
module EO = Agent_core.Exact_output
module Digest = Agent_core.Checkpoint_objects

(* The writer's mailbox delivers a committed compaction epoch as one coalesced
   molt request. *)
let compaction_molt epoch_id =
  Machine.Molts_requested
    (Masc.Pending_molt_lattice.of_trigger
       (Masc.Librarian_lifecycle.Compaction_epoch_advanced { epoch_id }))
;;

let keeper_id = "keeper-a"

let turn_log =
  match Turn_log.Log_id.of_string (String.make 32 'a') with
  | Some id -> id
  | None -> fail "the test log id is not 32 hexadecimal characters"
;;

(* Every store where the log started but the chat, so a unit's range is
   its chat bytes. *)
let mark chat : Turn_log.mark =
  { trace = "trace-1"
  ; closed_messages = 4
  ; session = ""
  ; history_bytes = 0
  ; internal_bytes = 0
  ; chat_bytes = chat
  ; external_rows = 0
  }
;;

let new_place () : Machine.place =
  { memory_dir = Filename.temp_dir "memory" ""
  ; turns_dir = Filename.temp_dir "turns" ""
  ; keeper_id
  }
;;

let turns_path (place : Machine.place) =
  Turn_store.path_for_keepers_dir ~keepers_dir:place.turns_dir ~keeper_id
;;

let length place =
  match Fs_compat.file_size (turns_path place) with
  | Some length -> length
  | None -> fail "the turn log of the fixture is not there"
;;

(* Appends one line where the turn log ends and gives the offset it starts at. *)
let append place ~at_end line =
  match Turn_store.append ~path:(turns_path place) ~at_end (line, []) with
  | Ok { new_end = (_ : int); last_at } -> last_at
  | Error (_ : Turn_store.append_error) -> fail "the turn log of the fixture was not written"
;;

(* A place whose Keeper has a turn log and nothing else. *)
let started_place () =
  let place = new_place () in
  let (_ : int) =
    append place ~at_end:0 (Turn_log.Log_started { id = turn_log; at = 50.0; mark = mark 0 })
  in
  place
;;

(* One turn whose chat grew from [from] to [until]: a unit with items. *)
let close_turn place ~from ~until =
  let turn =
    append place ~at_end:(length place)
      (Turn_log.Opened
         { at = 101.0
         ; turn_ref = Ids.Turn_ref.make ~trace_id:"trace-1" ~absolute_turn:7
         ; runtime = "glm-main"
         ; task = No_task
         ; stimuli = []
         ; baseline = mark from
         })
  in
  let (_ : int) =
    append place ~at_end:(length place)
      (Turn_log.Closed
         { turn; at = 102.0; outcome = Completed; after = mark until; unattributed = []; own = [] })
  in
  ()
;;

let snapshot_path (place : Machine.place) =
  Masc.Keeper_memory_os_current_layout.path_for_keepers_dir ~keepers_dir:place.memory_dir
    ~keeper_id
;;

let log_path (place : Machine.place) =
  Log_store.path_for_keepers_dir ~keepers_dir:place.memory_dir ~keeper_id
;;

let file_bytes path = In_channel.with_open_bin path In_channel.input_all

let write_file path text =
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel text)
;;

let hex (digest : Digest.digest) = (digest :> string)
let other_snapshot () = Snapshot_codec.snapshot_bytes (Envelope.empty ~at:999.0 ~turn_log)

(* {1 Lane values} *)

let cli_binding = Agent_core.Checkpoint_objects.digest_of_bytes "fixture client"

let slot id : Lane.slot_key =
  { id; target = Cli { runtime_id = id; api_name = "claude-sonnet-5"; binding = cli_binding }; window = 200_000 }
;;

let fast = slot "claude_code.fast"
let wide = slot "claude_code.wide"
let not_held : Registry.resolved_lane = { slots = [] }

let declared ?(prompt = "memory prompt") ?(resolved = not_held) ?(unadmitted = []) cli
  : Machine.declared
  =
  { value =
      { question =
          { prompt
          ; answer_schemas =
              { Lane.range = `Assoc [ "type", `String "object" ]
              ; item_alone = `Assoc [ "type", `String "object" ]
              ; room = `Assoc [ "type", `String "object" ]
              }
          ; max_output_tokens = 4096
          ; thinking = None
          }
      ; slots = cli
      ; unadmitted
      }
  ; resolved
  }
;;

(* An admitted HTTP target, so a slot can carry a rate limit. *)
let admitted_target () =
  let target : EO.declared_target =
    { target_ref = "openrouter.probe"
    ; binding =
        Llm_provider.Provider_config.make ~kind:Llm_provider.Provider_config.OpenAI_compat
          ~provider_id:"openrouter" ~model_id:"z-ai/glm-5.3-flash"
          ~base_url:"https://openrouter.ai/api/v1" ~request_path:"/chat/completions" ()
    ; credential = EO.Credential_not_declared
    ; body_timeout_s = None
    ; model_declaration = EO.No_model_declaration
    }
  in
  match EO.load_resolver_snapshot ~catalog:(EO.Embedded_with_targets [ target ]) () with
  | Error (_ : EO.resolver_snapshot_error) -> fail "the fixture's resolver did not load"
  | Ok snapshot ->
    (match EO.admit_target_ref snapshot target.target_ref with
     | Ok admitted -> admitted
     | Error (_ : EO.target_catalog_admission_error) -> fail "the fixture's target was refused")
;;

(* A lane whose one slot its provider holds for 30 seconds from now. *)
let held_lane () : Registry.resolved_lane =
  let candidate =
    Backpressure.create_candidate ~binding:(Http_binding_unavailable "the machine test's slot")
  in
  Backpressure.note_rate_limit ~candidate ~retry_after:(Some 30.0);
  { slots =
      [ Http
          { slot_id = "openrouter.probe"
        ; admitted_target = admitted_target ()
        ; runtime_observation =
            Some
              { candidate
              ; quota_scope =
                  Runtime_quota_window.scope_of_credential ~provider_id:"machine-test" None
              ; window = Some 128_000
              }
          }
      ]
  }
;;

let held_slots (value : Machine.t) =
  match value.lane with
  | Some declared ->
    List.map (fun (key : Lane.slot_key) -> key.id) declared.value.slots
  | None -> []
;;

(* {1 Texts} *)

let stop_text : Store.stop -> string = function
  | Log_diverged { expected; observed } ->
    Printf.sprintf "diverged: the log names %s and the file is %s" (hex expected) (hex observed)
  | Memory_unreadable -> "memory unreadable"
  | Log_unreadable -> "log unreadable"
  | Store_unwritable -> "store unwritable"
  | Raised { detail } -> "raised: " ^ detail
;;

let claims store =
  String.concat "; "
    (List.map (fun (fact : Types.fact) -> fact.claim) (Store.memory store).facts)
;;

let state_text (value : Machine.t) =
  match value.state with
  | Idle { store; seen_turns = (_ : Machine.turn_version option) } -> "idle, holding: " ^ claims store
  | Asking { store; asking } -> Printf.sprintf "asking #%d, holding: %s" (Machine.Ticket.number asking.ask) (claims store)
  | Resting store -> "resting, holding: " ^ claims store
  | Refused_at_bottom store -> "refused at the bottom, holding: " ^ claims store
  | Stopped stop -> "stopped: " ^ stop_text stop
;;

let fiber_text : Machine.fiber_change -> string = function
  | Keep -> "keep"
  | Start asking -> Printf.sprintf "start #%d" (Machine.Ticket.number asking.ask)
  | Cancel -> "cancel"
  | Cancel_then_start asking -> Printf.sprintf "cancel, then start #%d" (Machine.Ticket.number asking.ask)
;;

let unavailable_text : Machine.unavailable -> string = function
  | Store_stopped stop -> "the store is stopped: " ^ stop_text stop
  | Writers_closed -> "writers closed"
  | Keeper_retired -> "the keeper is retired"
;;

let write_text : Machine.write_answer -> string = function
  | Written line -> Printf.sprintf "written as commit %d" line.seq
  | Already_held -> "already held"
  | Already_done -> "already done"
  | Recovery_required (Append_unconfirmed stop) -> "unconfirmed: " ^ stop_text stop
  | Recovery_required (Snapshot_pending _) -> "committed in journal"
  | Already_absent -> "already absent"
  | Refused refusal -> "refused: " ^ Direct.refusal_kind refusal
  | Not_a_snapshot (_ : Envelope.refusal) -> "not a snapshot"
  | Unavailable why -> unavailable_text why
;;

let target_text : Machine.skip_target option -> string = function
  | None -> "none"
  | Some (Head_item { turn_log = (_ : Turn_log.Log_id.t); line; item = { store; at } }) ->
    Printf.sprintf "item %s %d of the unit at %d" (Masc.Librarian_log_codec.store_token store) at line
  | Some (Unreadable_unit { turn_log = (_ : Turn_log.Log_id.t); line }) ->
    Printf.sprintf "the unit at %d" line
;;

let act_text : Machine.act_answer -> string = function
  | Done -> "done"
  | Not_done Nothing_to_resume -> "nothing to resume"
  | Not_done Not_stopped -> "not stopped"
  | Not_done Snapshot_mismatch -> "snapshot mismatch"
  | Not_done Snapshot_unreadable -> "snapshot unreadable"
  | Not_done Not_replaced -> "not replaced"
  | Not_done Turn_log_unread -> "turn log unread"
  | Not_done (Not_the_head { now }) -> "not the head, now " ^ target_text now
  | Not_done Not_the_faulted_line -> "not the faulted line"
  | Not_done Turn_log_stopped_on_line -> "the turn log is stopped on the line"
  | Not_done Content_unread -> "content unread"
  | Not_done (Act_unavailable why) -> unavailable_text why
;;

let cause_text : Log.cause -> string = function
  | Direct _ -> "a direct write"
  | Adopt _ -> "an adoption"
  | Read { slot; _ } -> "read by " ^ slot
  | Make_room { slot; _ } -> "made room by " ^ slot
  | Skip { hole = Content_missing _ } -> "skip: content missing"
  | Skip { hole = Unknown_span { before; after } } ->
    Printf.sprintf "skip: an unknown span from chat %d to %d" before.chat_bytes after.chat_bytes
  | Skip { hole = Item_exceeds_window _ } -> "skip: the item fits no slot"
  | Skip { hole = Turn_log_replaced { from; to_ } } ->
    Printf.sprintf "skip: turn log %c to %c"
      (Turn_log.Log_id.to_string from).[0] (Turn_log.Log_id.to_string to_).[0]
  | Skip { hole = Position_lost { offset; length } } ->
    Printf.sprintf "skip: offset %d of a file of %d bytes" offset length
  | Skip { hole = Line_unreadable { offset; sha } } ->
    Printf.sprintf "skip: the line at %d, %s" offset (hex sha)
  | Skip { hole = Operator_skipped { by; missing } } ->
    Printf.sprintf "skip by %s, %d units missing parts" by (List.length missing)
  | Molt_and_synthesize { slot; _ } -> "molt by " ^ slot
  | Checkpoint { compacted_lines; archived_entries; formation_segment = _ } ->
    Printf.sprintf "checkpoint %d/%d" compacted_lines archived_entries
;;

let not_applied_text (number, (why : Effects.why_not), (_ : Answer.new_fact option)) =
  match why with
  | Removed_during_flight { seq } -> Printf.sprintf "op %d: removed by commit %d" number seq
  | Unknown_ref | Ref_used_twice | Source_outside_question | Source_reserved_for_personal_memory
  | Not_valid_alone | Not_valid_in_room
  | Successor_unsupported | Promotion_refused -> Printf.sprintf "op %d: another reason" number
;;

(* {1 Steps} *)

let booted ?lane ?(last_ask = 0) place ~at =
  Machine.booted place ~at ~lane ~last_ask (Machine.boot place ~at)
;;

(* One event, checked as the state it leaves and what it does to the ask's
   fiber. *)
let step ?(at = 300.0) label place value event ~state ~fiber =
  let next = Machine.decide place value ~at event in
  check string (label ^ ": the state") state (state_text next);
  check string (label ^ ": the ask's fiber") fiber
    (fiber_text (Machine.fiber_change ~before:value ~after:next));
  next
;;

(* Use the real ticket when the case names the active ask. A case
   modelling an unrelated result must never manufacture a match. *)
let ticket (value : Machine.t) number =
  match value.state with
  | Asking { asking; _ } when Machine.Ticket.number asking.ask = number -> asking.ask
  | Idle _ | Asking _ | Resting _ | Refused_at_bottom _ | Stopped _ ->
    Machine.Ticket.issue ~after:(number - 1)
;;

(* How the fiber of [value]'s reading ask ends, with what it was asked for,
   as the writer posts it. A late answer is read as one whatever it was
   asked for, so with no reading ask out it says the width the narrowing
   gives now. *)
let ended (value : Machine.t) ask (result : Read_result.t) =
  let asked : Read_result.asked =
    match value.state with
    | Asking { asking = { asked = Read asked; _ }; _ } -> asked
    | Asking { asking = { asked = Room (_ : Masc.Librarian_room_result.asked); _ }; _ }
    | Idle _ | Resting _ | Refused_at_bottom _ | Stopped _ ->
      Read_range (Masc.Librarian_width.next value.narrowing)
  in
  Machine.Ask_ended { ask = ticket value ask; result = Read_ended { asked; result } }
;;

let write ?(trace = "turn") place value ~at w =
  Machine.write place value ~at ~by:Effects.Keeper ~trace w
;;

let resume place value ~at =
  Machine.resume place ~boot:(fun () -> Machine.boot place ~at) value ~at
;;

let open_store (value : Machine.t) =
  match value.state with
  | Idle { store; _ } | Asking { store; _ } | Resting store | Refused_at_bottom store -> store
  | Stopped stop -> fail ("the store is stopped: " ^ stop_text stop)
;;

let last_commit (value : Machine.t) =
  match Store.tail (open_store value) with
  | Committed line -> line
  | Started _ -> fail "nothing was committed"
;;

(* The width of the ask that is out (§7.6). *)
let asked_text (value : Machine.t) =
  match value.state with
  | Asking { asking = { asked = Read (Read_range width); _ }; _ } -> (
    match width with
    | All -> "all"
    | Units count -> Printf.sprintf "%d units" (count :> int)
    | Items count -> Printf.sprintf "%d items" (count :> int))
  | Asking { asking = { asked = Read Read_item_alone; _ }; _ } -> "the item alone"
  | Asking { asking = { asked = Room (_ : Masc.Librarian_room_result.asked); _ }; _ } ->
    "making room"
  | Idle _ | Resting _ | Refused_at_bottom _ | Stopped _ -> "no ask out"
;;

(* What a writer that holds no refused range asks: the first part of what is
   unread. *)
let first_part () =
  Printf.sprintf "%d units" (Env_config.KeeperMemoryOs.read_max_turns ())
;;

let late_answers () =
  Masc.Otel_metric_store.metric_value_or_zero
    Keeper_metrics.(to_string LibrarianLateAnswers)
    ~labels:[ "keeper", keeper_id ]
    ()
;;

let question_id =
  match
    Masc.Librarian_question_id.of_halves ~front:(String.make 32 'c') ~back:(String.make 32 'd')
  with
  | Some id -> id
  | None -> fail "the test question halves are not 32 hexadecimal characters"
;;

(* The question of the ask that is out: the first unread unit, read whole,
   and Memory as it is, its facts named m1, m2 and on. *)
let question place (value : Machine.t) : Read_result.question =
  let store = open_store value in
  let span, passed =
    match
      Unread.read ~turns_path:(turns_path place) ~until:(First_with_items 1) (Store.tail store)
    with
    | Ok { spans; stop = (_ : Unread.stop); bytes = (_ : int) } ->
      (match List.rev spans with
       | last :: earlier -> last, List.rev earlier
       | [] -> fail "nothing is unread")
    | Error (_ : Unread.read_error) -> fail "the turn log of the fixture was not read"
  in
  { id = question_id
  ; shown =
      Range
        { memory =
            List.mapi
              (fun index fact -> Printf.sprintf "m%d" (index + 1), Types.memory_id fact)
              (Store.memory store).facts
        ; units = [ "u1", span.line ]
        }
  ; shown_memory = None
  ; personal_sources = []
  ; basis = Log.snapshot_after (Store.tail store)
  ; reach = Unread.reach ~passed span Whole
  ; trace = "trace-1"
  ; missing = []
  ; offered = { units = 1; head_items = 1 }
  }
;;

let stated claim : Answer.new_fact =
  { claim; category = Types.Fact; basis = Types.Observed Types.Transcript; from_units = [ "u1" ] }
;;

let answered ?(working_state = Answer.Keep) (question : Read_result.question) ops : Read_result.t =
  Answered { question; answer = { question = question.id; ops; working_state }; slot = fast.id }
;;

let transcript = Types.Observed Types.Transcript

let remember ?(category = Types.Constraint) claim =
  Direct.Remember { claim; category; basis = transcript }
;;

let port = "the port is 8935"
let owner = "the owner is the release team"

(* A place with one unread turn and a writer asking about it. *)
let asking_place () =
  let place = started_place () in
  close_turn place ~from:0 ~until:64;
  place, booted ~lane:(declared [ fast ]) place ~at:100.0
;;

(* A writer whose ask failed with the turn still unread. *)
let resting ?(lane = declared [ fast ]) place =
  close_turn place ~from:0 ~until:64;
  let value = booted ~lane place ~at:100.0 in
  Machine.decide place value ~at:200.0 (ended value 1 (Ask_failed Raised))
;;

(* {1 Boot} *)

let test_boot () =
  check string "a Keeper with a turn log" "idle, holding: "
    (state_text (booted (started_place ()) ~at:100.0));
  check string "a Keeper without one" "stopped: store unwritable"
    (state_text (booted (new_place ()) ~at:100.0));
  let place = started_place () in
  close_turn place ~from:0 ~until:64;
  check string "a turn to read and no lane value" "idle, holding: "
    (state_text (booted place ~at:100.0));
  check string "with a lane value, the first ask" "asking #1, holding: "
    (state_text (booted ~lane:(declared [ fast ]) place ~at:100.0))
;;

(* {1 The table} *)

let test_first_item_before_gap () =
  let module Q = Masc.Librarian_question_units in
  let place = started_place () in
  let reset chat cause =
    Turn_log.Reset
      { at = 7.; cause; before = mark chat; after = mark chat; closed_before = [] }
  in
  let path = turns_path place in
  let prefix = Turn_store.scan_window_rows + 1 in
  let empty = reset 0 (Announced Recovered) in
  (match Turn_store.append ~path ~at_end:(length place)
           (empty, List.init (prefix - 1) (fun _ -> empty)) with
   | Ok _ -> ()
   | Error _ -> fail "failed to append an empty prefix");
  let idle = booted ~lane:(declared [ fast ]) place ~at:100.0 in
  let tail = Store.tail (open_store idle) in
  let read () = Unread.read ~turns_path:path ~until:To_end tail in
  check bool "only empty units" false (Unread.has_unread (read ()));
  close_turn place ~from:0 ~until:32;
  let empty_end = append place ~at_end:(length place) (reset 32 (Announced Recovered)) in
  let gap = append place ~at_end:(length place) (reset 32 Unannounced) in
  close_turn place ~from:32 ~until:64;
  check bool "a question before a gap" true (Unread.has_unread (read ()));
  let units width tail = Q.units ~turns_path:path ~width tail in
  let check_range width expected_after =
    match units width tail with
    | Error _ -> fail "the reset hid the earlier question"
    | Ok { before; head; after } ->
      check int "empty boundary history retained" prefix (List.length before);
      check bool "before is empty of items" false (List.exists Unread.has_items before);
      check bool "first unit begins work" true (Unread.has_items head);
      check int "no row after the gap is returned" empty_end head.past_line;
      check int "empty suffix follows the width" expected_after (List.length after)
  in
  check_range All 1;
  check_range Masc.Librarian_width.head_item 0;
  let asking =
    step "a lost hint" place idle Pulse ~state:"asking #1, holding: " ~fiber:"start #1"
  in
  let after =
    step "only the turn" place asking (ended asking 1 (answered (question place asking) []))
      ~state:"asking #2, holding: " ~fiber:"cancel, then start #2"
  in
  match units All (Store.tail (open_store after)) with
  | Error (No_head { stop = Unknown (line, _, _, _); conversation = Goes_on }) ->
    check int "empty unit may precede this exact gap" gap line
  | _ -> fail "the uncovered gap cannot be passed without a record"
;;

(* §5.6: a question shows one conversation. Reading stops at a history clear
   once a unit with items came before it, and a clear with nothing before it
   is passed on the way to the units it starts. *)
let test_a_question_stops_at_a_clear () =
  let module Q = Masc.Librarian_question_units in
  let place = started_place () in
  let turns_path = turns_path place in
  let clear chat =
    let (_ : int) =
      append place ~at_end:(length place)
        (Turn_log.Reset
           { at = 103.0
           ; cause = Announced Cleared
           ; before = mark chat
           ; after = mark chat
           ; closed_before = []
           })
    in
    ()
  in
  let conversation_text : Masc.Librarian_delivery_laws.conversation -> string = function
    | Goes_on -> "goes on"
    | Starts_over -> "starts over"
    | Ended -> "ended"
  in
  (* Which units of the range hold items, and what became of the
     conversation. *)
  let range label tail ~expected =
    match Q.units ~turns_path ~width:All tail with
    | Error (_ : Q.units_error) -> fail (label ^ ": the range was not read")
    | Ok { before; head; after } ->
      let units = before @ (head :: after) in
      let last = List.nth units (List.length units - 1) in
      let passed = List.filteri (fun index _ -> index < List.length units - 1) units in
      let reach = Unread.reach ~passed last Whole in
      check (pair (list bool) string) label expected
        (List.map Unread.has_items units, conversation_text reach.conversation);
      reach
  in
  let snapshot = Digest.digest_of_bytes "s" in
  let after (reach : Read_result.reach) =
    Log.Committed
      { seq = 2
      ; at = 105.0
      ; basis = snapshot
      ; after = snapshot
      ; revision = 0
      ; cause = Adopt { by = "operator"; observed = snapshot }
      ; effects = Effects.empty
      ; turn_log
      ; turn_log_offset = reach.turn_log_offset
      ; covers_through = Through { line = reach.line; within = reach.within }
      ; covered = reach.covered
      ; working_state = None
      }
  in
  close_turn place ~from:0 ~until:32;
  clear 32;
  close_turn place ~from:32 ~until:64;
  close_turn place ~from:64 ~until:96;
  let start =
    Log.Started
      { at = 50.0; turn_log; snapshot; revision = 0; turn_log_offset = 0; covered = mark 0 }
  in
  let first_turn =
    match Q.units ~turns_path ~width:Masc.Librarian_width.head_item start with
    | Ok { before = []; head; after = [] } -> Unread.reach ~passed:[] head Whole
    | Ok (_ : Q.range) | Error (_ : Q.units_error) -> fail "the first turn was not the head"
  in
  let ended =
    range "the turn before the clear, and the clear" start ~expected:([ true; false ], "ended")
  in
  let (_ : Read_result.reach) =
    range "the turns after it" (after ended) ~expected:([ true; true ], "goes on")
  in
  let (_ : Read_result.reach) =
    range "the same, once the turn before the clear was read" (after first_turn)
      ~expected:([ false; true; true ], "starts over")
  in
  ()
;;

let test_idle_turn_closed () =
  let place = started_place () in
  let value = booted ~lane:(declared [ fast ]) place ~at:100.0 in
  close_turn place ~from:0 ~until:64;
  let (_ : Machine.t) =
    step "a closed turn" place value Turn_closed ~state:"asking #1, holding: " ~fiber:"start #1"
  in
  ()
;;

let test_idle_pulse () =
  let place = started_place () in
  let value = booted ~lane:(declared [ fast ]) place ~at:100.0 in
  (match value.state with
   | Idle { seen_turns; store = (_ : Store.t) } ->
     check bool "the log has a version" true (Option.is_some seen_turns)
   | Asking _ | Resting _ | Refused_at_bottom _ | Stopped _ -> fail "the writer is not idle");
  let value =
    step "the same file version" place value Pulse ~state:"idle, holding: " ~fiber:"keep"
  in
  close_turn place ~from:0 ~until:64;
  let (_ : Machine.t) =
    step "a turn whose hint did not come" place value Pulse ~state:"asking #1, holding: "
      ~fiber:"start #1"
  in
  ()
;;

let test_idle_declaration_changed () =
  let place = started_place () in
  close_turn place ~from:0 ~until:64;
  let value = booted place ~at:100.0 in
  let value =
    step "a lane value" place value (Declaration_changed (Some (declared [ fast ])))
      ~state:"asking #1, holding: " ~fiber:"start #1"
  in
  check (list string) "is held" [ fast.id ] (held_slots value)
;;

let test_asking_turn_closed_and_pulse () =
  let place, value = asking_place () in
  close_turn place ~from:64 ~until:128;
  let value =
    step "another closed turn" place value Turn_closed ~state:"asking #1, holding: "
      ~fiber:"keep"
  in
  let (_ : Machine.t) =
    step "the pulse" place value Pulse ~state:"asking #1, holding: " ~fiber:"keep"
  in
  ()
;;

let test_asking_declaration_with_another_question () =
  let place, value = asking_place () in
  let value =
    step "another prompt" place value
      (Declaration_changed (Some (declared ~prompt:"another prompt" [ fast ])))
      ~state:"asking #2, holding: " ~fiber:"cancel, then start #2"
  in
  let (_ : Machine.t) =
    step "no lane value" place value (Declaration_changed None) ~state:"idle, holding: "
      ~fiber:"cancel"
  in
  ()
;;

let test_asking_declaration_with_other_slots () =
  let place, value = asking_place () in
  let value =
    step "other slots" place value (Declaration_changed (Some (declared [ fast; wide ])))
      ~state:"asking #1, holding: " ~fiber:"keep"
  in
  check (list string) "are held" [ fast.id; wide.id ] (held_slots value);
  let (_ : Machine.t) =
    step "the answer" place value
      (ended value 1 (answered (question place value) [ Add (stated owner) ]))
      ~state:("idle, holding: " ^ owner) ~fiber:"cancel"
  in
  ()
;;

let test_resting_turn_closed () =
  let place = started_place () in
  let value = resting place in
  close_turn place ~from:64 ~until:128;
  let (_ : Machine.t) =
    step "a closed turn" place value Turn_closed ~state:"resting, holding: " ~fiber:"keep"
  in
  ()
;;

let test_resting_pulse () =
  let place = started_place () in
  let value = resting ~lane:(declared ~resolved:(held_lane ()) [ fast ]) place in
  let (_ : Machine.t) =
    step ~at:(Unix.gettimeofday () +. 1.0) "every slot held" place value Pulse
      ~state:"resting, holding: " ~fiber:"keep"
  in
  let place = started_place () in
  let (_ : Machine.t) =
    step "a slot that may be called" place (resting place) Pulse ~state:"asking #2, holding: "
      ~fiber:"start #2"
  in
  ()
;;

let test_resting_declaration_changed () =
  let place = started_place () in
  let value = resting place in
  let value =
    step "the value held, published again" place value
      (Declaration_changed (Some (declared [ fast ])))
      ~state:"resting, holding: " ~fiber:"keep"
  in
  let (_ : Machine.t) =
    step "another value" place value (Declaration_changed (Some (declared [ wide ])))
      ~state:"asking #2, holding: " ~fiber:"start #2"
  in
  ()
;;

(* A key or body timeout changed in the registry comes with the same lane
   value. The rest reads the new resolution: here no slot of it is held, so
   the next pulse asks. *)
let test_resting_same_value_new_resolution () =
  let place = started_place () in
  let at = Unix.gettimeofday () +. 1.0 in
  let value = resting ~lane:(declared ~resolved:(held_lane ()) [ fast ]) place in
  let value =
    step ~at "the value held, its resolution published again" place value
      (Declaration_changed (Some (declared [ fast ])))
      ~state:"resting, holding: " ~fiber:"keep"
  in
  let (_ : Machine.t) =
    step ~at "the pulse reads the new resolution" place value Pulse ~state:"asking #2, holding: "
      ~fiber:"start #2"
  in
  ()
;;

let test_stopped () =
  let place = new_place () in
  let value = booted place ~at:100.0 in
  let value =
    step "a closed turn" place value Turn_closed ~state:"stopped: store unwritable" ~fiber:"keep"
  in
  let value = step "the pulse" place value Pulse ~state:"stopped: store unwritable" ~fiber:"keep" in
  let value =
    step "a lane value" place value (Declaration_changed (Some (declared [ fast ])))
      ~state:"stopped: store unwritable" ~fiber:"keep"
  in
  check (list string) "is held for the boot" [ fast.id ] (held_slots value)
;;

(* An answer to an ask that is not out is not committed in any state, and
   only one that carried an answer is counted. *)
let test_late_answers () =
  let place, asking = asking_place () in
  let answer = answered (question place asking) [ Add (stated owner) ] in
  let idle = Machine.decide place asking ~at:200.0 (Declaration_changed None) in
  let resting_place = started_place () in
  let rested = resting resting_place in
  let stopped_place = new_place () in
  let stopped = booted stopped_place ~at:100.0 in
  let logs () = [ file_bytes (log_path place); file_bytes (log_path resting_place) ] in
  let before = logs () in
  let counted = late_answers () in
  let late label place value result ~state =
    let (_ : Machine.t) = step label place value (ended value 1 result) ~state ~fiber:"keep" in
    ()
  in
  late "an answer when idle" place idle answer ~state:"idle, holding: ";
  late "an answer when resting" resting_place rested answer ~state:"resting, holding: ";
  late "an answer when stopped" stopped_place stopped answer ~state:"stopped: store unwritable";
  late "a failed ask when idle" place idle (Ask_failed Raised) ~state:"idle, holding: ";
  check (list string) "nothing is committed" before (logs ());
  check (float 0.0) "the answers are counted" (counted +. 3.0) (late_answers ())
;;

(* A late result may still be in the mailbox when the diagnostic
   number is reused. Retain the original event across that boundary. *)
let test_ask_identity () =
  let place, first = asking_place () in
  Fun.protect ~finally:(fun () ->
    Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
  @@ fun () ->
  let stale = ended first 1 (answered (question place first) [ Add (stated owner) ]) in
  let idle = Machine.decide place first ~at:101. (Declaration_changed None) in
  let issue last_ask =
    Machine.decide place { idle with last_ask } ~at:102.
      (Declaration_changed (Some (declared [ fast ])))
  in
  let before = file_bytes (log_path place) in
  List.iter (fun n ->
    let next = issue n in
    check int "display wraps without a negative number" 1 next.last_ask;
    (match Machine.fiber_change ~before:first ~after:next with
     | Cancel_then_start _ -> ()
     | _ -> fail "a new question needs its own fiber");
    let held = Machine.decide place next ~at:103. stale in
    check bool "unrelated completion is dropped" true (held == next);
    check string "stale result did not commit" before (file_bytes (log_path place)))
    [ Int.max_int; 0 ];
  let current = issue Int.max_int in
  let live = ended current 1 (answered (question place current) [ Add (stated port) ]) in
  let after = Machine.decide place current ~at:104. live in
  let once = file_bytes (log_path place) in
  check int "current answer commits" 1 (last_commit after).seq;
  ignore (Machine.decide place after ~at:105. live : Machine.t);
  check string "a repeated result commits nothing" once (file_bytes (log_path place))
;;

(* {1 The current ask's result} *)

let test_an_answer () =
  let place, value = asking_place () in
  let question = question place value in
  close_turn place ~from:64 ~until:128;
  let value =
    step "the answer" place value
      (ended value 1 (answered question [ Add (stated owner) ]))
      ~state:("asking #2, holding: " ^ owner) ~fiber:"cancel, then start #2"
  in
  let line = last_commit value in
  check string "is committed" ("read by " ^ fast.id) (cause_text line.cause);
  check int "and reading stands past the unit" question.reach.turn_log_offset line.turn_log_offset
;;

let test_nothing_to_ask () =
  let place, value = asking_place () in
  let (_ : Machine.t) =
    step "the ask found nothing, the turn log still has the unit" place value
      (ended value 1 Nothing_to_ask) ~state:"asking #2, holding: " ~fiber:"cancel, then start #2"
  in
  ()
;;

let test_repeated_empty_while_unread () =
  let place, first = asking_place () in
  let second = Machine.decide place first ~at:300.0 (ended first 1 Nothing_to_ask) in
  let resting =
    step "a repeated empty response cannot spin on the same unread head"
      place second (ended second 2 Nothing_to_ask) ~state:"resting, holding: " ~fiber:"cancel"
  in
  check bool "a repeated contradiction is visible as a read failure" true
    (Level.alarms (Running { machine = resting; unread = true; request_behind = false })
     = [ Level.E3 ]);
  let third =
    step "a pulse retries without spending an extra ticket"
      place resting Pulse ~state:"asking #3, holding: " ~fiber:"start #3"
  in
  let value =
    Machine.decide place third ~at:400.0 (ended third 3 (answered (question place third) []))
  in
  check int "one commit, no skipped head" 1 (last_commit value).seq
;;

let test_empty_results_across_cuts () =
  let place = started_place () in
  let path = turns_path place in
  let header = file_bytes path in
  let replaced_before_delivery state n size =
    write_file path header;
    (match Masc.Librarian_question_units.units ~turns_path:path ~width:All
             (Store.tail (open_store state)) with
     | Error (No_head { stop = Exhausted; conversation = Goes_on }) -> ()
     | _ -> fail "the worker did not see an empty log");
    close_turn place ~from:0 ~until:size;
    Machine.decide place state ~at:(300.0 +. float_of_int n) (ended state n Nothing_to_ask)
  in
  close_turn place ~from:0 ~until:1;
  let first = booted ~lane:(declared [ fast ]) place ~at:100.0 in
  let second = replaced_before_delivery first 1 10 in
  let third = replaced_before_delivery second 2 100 in
  check string "a new input gets a new read, without an error or a pulse"
    "asking #3, holding: " (state_text third);
  let value =
    Machine.decide place third ~at:400.0 (ended third 3 (answered (question place third) []))
  in
  check int "the current input is credited" 100 (last_commit value).covered.chat_bytes
;;

let test_refused_snapshot_after_commit () =
  let place = started_place () in
  let empty = Envelope.empty ~at:50.0 ~turn_log in
  write_file (snapshot_path place)
    (Snapshot_codec.snapshot_bytes { empty with revision = Int.max_int });
  close_turn place ~from:0 ~until:64;
  let first = booted ~lane:(declared [ fast ]) place ~at:100.0 in
  let one = question place first in
  close_turn place ~from:64 ~until:128;
  let second = Machine.decide place first ~at:305.0 (ended first 1 (answered one [])) in
  let two = question place second in
  let reply : Answer.t =
    { question = two.id; working_state = Keep; ops = [ Add (stated owner) ] }
  in
  let answer =
    match Answer.of_json ~asked:two.id (Answer.to_json reply) with
    | Ok answer -> answer
    | Error _ -> fail "a valid answer must pass the wire decoder"
  in
  let parked =
    Machine.decide place second ~at:310.0
      (ended second 2 (Answered { question = two; answer; slot = fast.id }))
  in
  check string "one unread unit after the snapshot revision was exhausted"
    "resting, holding: " (state_text parked);
  check int "the second unit did not move the cursor"
    one.reach.turn_log_offset (last_commit parked).turn_log_offset;
  let unread =
    Unread.has_unread
      (Unread.read ~turns_path:(turns_path place) ~until:(First_with_items 1)
         (Store.tail (open_store parked)))
  in
  check bool "the current head needs another attempt" true unread;
  check bool "the earlier commit cannot hide a parked reader" true
    (Level.alarms (Running { machine = parked; unread; request_behind = false }) = [ Level.W1 ])
;;

let test_no_answer () =
  let place, value = asking_place () in
  let question = question place value in
  let (_ : Machine.t) =
    step "the lane the ask started with" place value
      (ended value 1 (No_answer { question; slots = [ fast, Refused Unsized ] }))
      ~state:"resting, holding: " ~fiber:"cancel"
  in
  let moved =
    Machine.decide place value ~at:200.0 (Declaration_changed (Some (declared [ wide ])))
  in
  let (_ : Machine.t) =
    step "a new lane value with no slot in the result" place moved
      (ended moved 1 (No_answer { question; slots = [ fast, Silent Busy ] }))
      ~state:"asking #2, holding: " ~fiber:"cancel, then start #2"
  in
  let grown =
    Machine.decide place value ~at:200.0 (Declaration_changed (Some (declared [ fast; wide ])))
  in
  let (_ : Machine.t) =
    step "a new lane value with a slot in the result" place grown
      (ended grown 1 (No_answer { question; slots = [ fast, Silent Busy ] }))
      ~state:"resting, holding: " ~fiber:"cancel"
  in
  ()
;;

(* §7.6: a refusal of a question wider than one item narrows by what it
   carried and asks again at once, units first and then the head unit's
   items. Silence says nothing of size, so it does not narrow: the writer
   rests. *)
let test_a_refusal_narrows () =
  let place, value = asking_place () in
  check string "the first ask reads the first part" (first_part ()) (asked_text value);
  let refused value ask offered =
    let question = { (question place value) with offered } in
    Machine.decide place value ~at:300.0
      (ended value ask (No_answer { question; slots = [ fast, Refused (Sized Input_too_large) ] }))
  in
  let moved =
    Machine.decide place value ~at:200.0 (Declaration_changed (Some (declared [ wide ])))
  in
  let fresh = refused moved 1 { units = 4; head_items = 2 } in
  check string "a foreign result cannot park the new walk"
    "asking #2, holding: " (state_text fresh);
  check string "its old refusal cannot narrow it" (first_part ()) (asked_text fresh);
  let refreshed =
    Machine.decide place fresh ~at:300.5 (Declaration_changed (Some (declared [ wide ])))
  in
  let current = { (question place refreshed) with offered = { units = 4; head_items = 2 } } in
  let ended_current =
    Machine.decide place refreshed ~at:301.0
      (ended refreshed 2 (No_answer { question = current; slots = [ wide, Silent Busy ] }))
  in
  check string "only one reissue for that change" "resting, holding: " (state_text ended_current);
  check bool "the current wide walk rested on silence" true
    (match ended_current.last_read with
     | Some (Lane { one_item = false; silent = true; _ }) -> true
     | _ -> false);
  let units = refused value 1 { units = 4; head_items = 2 } in
  check string "four units refused: two" "2 units" (asked_text units);
  let fewer = refused units 2 { units = 2; head_items = 2 } in
  check string "two refused: one" "1 units" (asked_text fewer);
  let items = refused fewer 3 { units = 1; head_items = 6 } in
  check string "one unit refused: half its items" "3 items" (asked_text items);
  let (_ : Machine.t) =
    step "a busy lane says nothing of size" place items
      (ended items 4 (No_answer { question = question place items; slots = [ fast, Silent Busy ] }))
      ~state:"resting, holding: " ~fiber:"cancel"
  in
  ()
;;

(* §7.6: a backlog is asked a part at a time. Each commit moves the read end
   past its part only, and the next part is asked at once, so every turn is
   read once and in order. *)
let test_a_backlog_is_read_in_parts () =
  Masc_test_deps.with_file_owned_values
    [ Env_config.KeeperMemoryOs.read_max_turns_env_key, "2" ]
  @@ fun () ->
  let place = started_place () in
  let turns = 5 in
  for turn = 0 to turns - 1 do
    close_turn place ~from:(turn * 64) ~until:((turn + 1) * 64)
  done;
  let rec read (value : Machine.t) parts =
    if List.length parts > turns then fail "the backlog was asked again after it was read";
    match value.state with
    | Asking { asking = { asked = Read (Read_range width); ask; _ }; store } ->
      let range =
        match
          Masc.Librarian_question_units.units ~turns_path:(turns_path place) ~width
            (Store.tail store)
        with
        | Ok range -> range
        | Error (_ : Masc.Librarian_question_units.units_error) ->
          fail "the unread turns of the fixture were not read"
      in
      let last, passed =
        match List.rev range.after with
        | last :: earlier -> last, range.before @ (range.head :: List.rev earlier)
        | [] -> range.head, range.before
      in
      let units = 1 + List.length range.after in
      let question =
        { (question place value) with
          reach = Unread.reach ~passed last Whole
        ; offered = { units; head_items = 1 }
        }
      in
      read
        (Machine.decide place value ~at:300.0
           (ended value (Machine.Ticket.number ask) (answered question [])))
        ((units, question.reach.line) :: parts)
    | Idle _ -> List.rev parts
    | Asking _ | Resting _ | Refused_at_bottom _ | Stopped _ ->
      fail ("the backlog was not read: " ^ state_text value)
  in
  let parts = read (booted ~lane:(declared [ fast ]) place ~at:100.0) [] in
  check (list int) "two turns at a time, then the one left" [ 2; 2; 1 ] (List.map fst parts);
  let ends = List.map snd parts in
  check (list int) "each part ends after the one before" (List.sort_uniq Int.compare ends) ends
;;

(* {1 The bottom (§7.4)} *)

(* The same question shown alone: the writer reads [shown] for what an
   answer may do, and the test question's id stands for either. *)
let alone_of (question : Read_result.question) : Read_result.question =
  match question.shown with
  | Range { units; _ } | Item_alone { units } -> { question with shown = Item_alone { units }; shown_memory = None }
;;

let asked_of (value : Machine.t) =
  match value.state with
  | Asking { asking = { asked = Read (Read_range (_ : Masc.Librarian_width.width)); _ }; _ } ->
    "the item with Memory"
  | Asking { asking = { asked = Read Read_item_alone; _ }; _ } -> "the item alone"
  | Asking { asking = { asked = Room (_ : Masc.Librarian_room_result.asked); _ }; _ } ->
    "making room"
  | Idle _ | Resting _ | Refused_at_bottom _ | Stopped _ -> "no ask out"
;;

let facts_held (value : Machine.t) which =
  List.length (Masc.Librarian_bottom.known value.bottom which question_id)
;;

let sized fact : (Lane.slot_key * Masc.Librarian_slot_outcome.unanswered) list =
  [ fast, Refused (Sized fact) ]
;;

(* Every slot refused the head item with Memory for the input's size: the
   item alone is asked at once, and its ask holds the fact, so it will not
   call that slot for the item with Memory again. *)
let test_the_item_with_memory_gives_way_to_the_item_alone () =
  let place, value = asking_place () in
  let question = question place value in
  let alone =
    step "every slot sized for the input" place value
      (ended value 1 (No_answer { question; slots = sized Input_too_large }))
      ~state:"asking #2, holding: " ~fiber:"cancel, then start #2"
  in
  check string "what is asked" "the item alone" (asked_of alone);
  check int "the fact is held" 1 (facts_held alone With_memory);
  match alone.state with
  | Asking { asking; _ } ->
    check int "and the ask starts with it" 1
      (List.length (Masc.Librarian_bottom.known asking.bottom With_memory question.id))
  | Idle _ | Resting _ | Refused_at_bottom _ | Stopped _ -> fail "no ask is out"
;;

(* The item alone fits no slot either: it is skipped for its size, reading
   moves past it and the facts about it go. *)
let test_an_item_that_fits_no_slot_alone_is_skipped () =
  let place, value = asking_place () in
  let question = question place value in
  let alone =
    Machine.decide place value ~at:300.0
      (ended value 1 (No_answer { question; slots = sized Input_too_large }))
  in
  let passed =
    step "every slot sized the item alone for the input" place alone
      (ended alone 2 (No_answer { question = alone_of question; slots = sized Input_too_large }))
      ~state:"idle, holding: " ~fiber:"cancel"
  in
  let line = last_commit passed in
  check string "is passed" "skip: the item fits no slot" (cause_text line.cause);
  check int "reading stands past it" question.reach.turn_log_offset line.turn_log_offset;
  check int "no fact is left" 0 (facts_held passed With_memory + facts_held passed Alone)
;;

(* An item read alone adds and keeps the working state the question did not
   show, and the line says the answer tried to replace it. *)
let test_the_item_alone_keeps_the_working_state () =
  let place, value = asking_place () in
  let question = question place value in
  let alone =
    Machine.decide place value ~at:300.0
      (ended value 1 (No_answer { question; slots = sized Input_too_large }))
  in
  let read =
    step "the item alone answered" place alone
      (ended alone 2
         (answered ~working_state:(Answer.Set "a plan it never saw") (alone_of question)
            [ Add (stated owner) ]))
      ~state:("asking #3, holding: " ^ owner) ~fiber:"cancel, then start #3"
  in
  let line = last_commit read in
  (match line.cause with
   | Read { shown = Item_alone Not_valid_alone; _ } -> ()
   | Read { shown = With_memory | Item_alone Untouched; _ } | Make_room _ | Direct _ | Adopt _ | Skip _ | Molt_and_synthesize _ | Checkpoint _ ->
     fail "the line does not say the working state was kept");
  check (option string) "the working state is as it was" None line.working_state;
  check int "no fact is left" 0 (facts_held read With_memory + facts_held read Alone)
;;

(* Every slot sized and not all for the input: nothing is asked or read
   until an event can change the question. A direct write changes Memory,
   so the item with Memory is another question. *)
let test_a_bottom_sized_otherwise_waits_for_an_event () =
  let place, value = asking_place () in
  let question = question place value in
  let waiting =
    step "every slot sized, not all for the input" place value
      (ended value 1 (No_answer { question; slots = sized Output_over_reserve }))
      ~state:"refused at the bottom, holding: " ~fiber:"cancel"
  in
  let waiting =
    step "the pulse" place waiting Pulse ~state:"refused at the bottom, holding: " ~fiber:"keep"
  in
  let waiting =
    step "a closed turn" place waiting Turn_closed ~state:"refused at the bottom, holding: "
      ~fiber:"keep"
  in
  let written, answer = write place waiting ~at:301.0 (remember port) in
  check string "a direct write" "written as commit 1" (write_text answer);
  check string "asks again" ("asking #2, holding: " ^ port) (state_text written);
  check string "its fiber" "start #2" (fiber_text (Machine.fiber_change ~before:waiting ~after:written))
;;

(* A [Resume] at the bottom forgets the facts, so every slot is called again. *)
let test_resume_at_the_bottom_forgets_the_facts () =
  let place, value = asking_place () in
  let question = question place value in
  let waiting =
    Machine.decide place value ~at:300.0
      (ended value 1 (No_answer { question; slots = sized Window_reached }))
  in
  check int "the fact is held" 1 (facts_held waiting With_memory);
  let resumed, answer = resume place waiting ~at:301.0 in
  check string "the operator's resume" "done" (act_text answer);
  check string "asks again" "asking #2, holding: " (state_text resumed);
  check int "with no fact held" 0 (facts_held resumed With_memory)
;;

(* A verdict about a snapshot other than the one now is not used: the item
   with Memory is asked again, and the fact stays learnt. *)
let test_a_verdict_on_another_memory_asks_again () =
  let place, value = asking_place () in
  let question =
    { (question place value) with
      basis = Agent_core.Checkpoint_objects.digest_of_bytes "an older snapshot"
    }
  in
  let again =
    step "sized for the input, against an older snapshot" place value
      (ended value 1 (No_answer { question; slots = sized Input_too_large }))
      ~state:"asking #2, holding: " ~fiber:"cancel, then start #2"
  in
  check string "what is asked" "the item with Memory" (asked_of again);
  check int "the fact is learnt" 1 (facts_held again With_memory)
;;

(* A slot that gives no size keeps the writer above the item: a refusal
   without one, and a declared slot admission left out. *)
let test_a_slot_without_a_size_keeps_the_writer_above () =
  let place = started_place () in
  close_turn place ~from:0 ~until:64;
  let value = booted ~lane:(declared [ fast; wide ]) place ~at:100.0 in
  let (_ : Machine.t) =
    step "one slot sized for the input, one refused without a size" place value
      (ended value 1
         (No_answer
            { question = question place value
            ; slots = [ fast, Refused (Sized Input_too_large); wide, Refused Unsized ]
            }))
      ~state:"resting, holding: " ~fiber:"cancel"
  in
  let place = started_place () in
  close_turn place ~from:0 ~until:64;
  let value = booted ~lane:(declared ~unadmitted:[ "openrouter.down" ] [ fast ]) place ~at:100.0 in
  let (_ : Machine.t) =
    step "every walked slot sized for the input, one declared slot not admitted" place value
      (ended value 1 (No_answer { question = question place value; slots = sized Input_too_large }))
      ~state:"resting, holding: " ~fiber:"cancel"
  in
  ()
;;

let test_nothing_readable () =
  let place, value = asking_place () in
  let ({ reach; offered; _ } : Read_result.question) = question place value in
  let offered = { offered with head_items = 0 } in
  let value =
    step "a unit with nothing to read" place value
      (ended value 1
         (Nothing_readable
            { reach
            ; missing = [ { line = reach.line; parts = [ Chat_bytes { from = 0; until = 64 } ] } ]
            ; offered
            }))
      ~state:"idle, holding: " ~fiber:"cancel"
  in
  let line = last_commit value in
  check string "is passed" "skip: content missing" (cause_text line.cause);
  check int "and reading stands past it" reach.turn_log_offset line.turn_log_offset
;;

let test_span_unknown () =
  let place, value = asking_place () in
  let reach = (question place value).reach in
  let value =
    step "a span no unit holds" place value
      (ended value 1 (Span_unknown { before = mark 32; reach }))
      ~state:"idle, holding: " ~fiber:"cancel"
  in
  let line = last_commit value in
  check string "is passed up to where the reach covers" "skip: an unknown span from chat 32 to 64"
    (cause_text line.cause);
  check int "and reading stands past it" reach.turn_log_offset line.turn_log_offset
;;

let test_memory_diverged () =
  let place, value = asking_place () in
  let expected = Digest.digest_of_bytes "named" in
  let observed = Digest.digest_of_bytes "held" in
  let (_ : Machine.t) =
    step "Memory that is not the log's" place value
      (ended value 1 (Memory_diverged { expected; observed }))
      ~state:("stopped: " ^ stop_text (Log_diverged { expected; observed }))
      ~fiber:"cancel"
  in
  ()
;;

(* A snapshot the store does not open stops the store, as boot does for the
   same file; the writer does not rest and ask again on every pulse. *)
let test_snapshot_fault () =
  let place, value = asking_place () in
  let (_ : Machine.t) =
    step "no snapshot file" place value (ended value 1 (Snapshot_fault Absent))
      ~state:"stopped: memory unreadable" ~fiber:"cancel"
  in
  let place, value = asking_place () in
  let (_ : Machine.t) =
    step "a snapshot read that failed" place value (ended value 1 (Snapshot_fault Not_read))
      ~state:"stopped: store unwritable" ~fiber:"cancel"
  in
  ()
;;

let test_input_fault () =
  let place, value = asking_place () in
  let (_ : Machine.t) =
    step "a line that cannot be read" place value
      (ended value 1 (Input_fault (Line_unreadable { offset = 0 })))
      ~state:"resting, holding: " ~fiber:"cancel"
  in
  ()
;;

let test_ask_failed () =
  let place, value = asking_place () in
  let (_ : Machine.t) =
    step "an ask that raised" place value (ended value 1 (Ask_failed Raised))
      ~state:"resting, holding: " ~fiber:"cancel"
  in
  ()
;;

(* §13 F14: an answer whose question started where reading no longer stands
   is not committed. Only a commit of the current ask moves reading, and the
   ask after it has another number, so the old answer is late. *)
let test_an_answer_from_before_reading_moved () =
  let place, value = asking_place () in
  close_turn place ~from:64 ~until:128;
  let first = question place value in
  let value =
    Machine.decide place value ~at:200.0
      (ended value 1 (Nothing_readable { reach = first.reach; missing = [];
                                        offered = { first.offered with head_items = 0 } }))
  in
  let log = file_bytes (log_path place) in
  let counted = late_answers () in
  let (_ : Machine.t) =
    step "the answer to the first question" place value
      (ended value 1 (answered first [ Add (stated owner) ]))
      ~state:"asking #2, holding: " ~fiber:"keep"
  in
  check string "is not committed" log (file_bytes (log_path place));
  check (float 0.0) "and is counted" (counted +. 1.0) (late_answers ())
;;

(* {1 Making room (§7.4)} *)

let room_question (value : Machine.t) : Masc.Librarian_room_result.question =
  let store = open_store value in
  { id = question_id
  ; memory =
      List.mapi
        (fun index fact -> Printf.sprintf "m%d" (index + 1), Types.memory_id fact)
        (Store.memory store).facts
  ; shown_memory = None
  ; basis = Log.snapshot_after (Store.tail store)
  ; trace =
      (match value.state with
       | Asking { asking = { asked = Room issued; _ }; _ } -> issued.trace
       | _ -> fail "expected a room ask")
  }
;;

let room_outcomes outcome =
  Masc.Otel_metric_store.metric_value_or_zero
    Keeper_metrics.(to_string LibrarianRoomOutcomes)
    ~labels:[ "keeper", keeper_id; "outcome", outcome ]
    ()
;;

let room_ended ask (result : Masc.Librarian_room_result.t) =
  Machine.Ask_ended { ask; result = Room_ended result }
;;

let room_answered ?(working_state = Answer.Keep) question ops : Masc.Librarian_room_result.t =
  Room_answered
    { question
    ; answer = { question = question.Masc.Librarian_room_result.id; ops; working_state }
    ; slot = fast.id
    }
;;

(* The item read alone and committed with [owner], [before] written first
   while it was asked, and what follows it. *)
let after_the_item_alone ?(before = fun (_ : Machine.place) value -> value) ~state ~fiber () =
  let place, value = asking_place () in
  let question = question place value in
  let alone =
    before place
      (Machine.decide place value ~at:300.0
         (ended value 1 (No_answer { question; slots = sized Input_too_large })))
  in
  ( place
  , step "the item alone answered" place alone
      (ended alone 2 (answered (alone_of question) [ Add (stated owner) ]))
      ~state ~fiber )
;;

let making_room () =
  let place, room =
    after_the_item_alone ~state:("asking #3, holding: " ^ owner)
      ~fiber:"cancel, then start #3" ()
  in
  check string "is followed by" "making room" (asked_of room);
  place, room
;;

(* A matching fiber ticket cannot turn a malformed result into a
   commit. These events exercise the Writer's callback boundary, below
   the provider decoder and before any mutation of the store. *)
let test_checks_the_current_result () =
  let other = match Masc.Librarian_question_id.of_halves
    ~front:(String.make 32 'c') ~back:(String.make 32 'e') with
    | Some id -> id
    | None -> fail "invalid fixture id"
  in
  let refuses (place : Machine.place) value result =
    Fun.protect ~finally:(fun () ->
      Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
    @@ fun () ->
    let before = file_bytes (log_path place), file_bytes (snapshot_path place) in
    let next = Machine.decide place value ~at:400. result in
    check (pair string string) "a malformed callback has no effect" before
      (file_bytes (log_path place), file_bytes (snapshot_path place));
    match value.state, next.state with
    | Asking { asking = { asked = Read _; _ }; _ }, Resting _ ->
      (match next.last_read with Some (Ask_failed Read_failed) -> () | _ -> fail "read failure lost")
    | Asking { asking = { asked = Room _; _ }; _ }, Idle _ ->
      (match next.last_room with Some Not_judged -> () | _ -> fail "room failure lost")
    | _ -> fail "the malformed callback did not finish the issued ask"
  in
  let read_case case =
    let place, value = asking_place () in
    let q = question place value in
    let reply : Answer.t = { question = q.id; ops = [ Add (stated owner) ]; working_state = Keep } in
    refuses place value (case value q reply)
  in
  read_case (fun v q reply ->
    ended v 1 (Answered { question = q; answer = { reply with question = other }; slot = fast.id }));
  read_case (fun v q reply ->
    ended v 1 (Answered { question = q; answer = reply; slot = wide.id }));
  read_case (fun v q reply ->
    ended v 1 (Answered { question = alone_of q; answer = reply; slot = fast.id }));
  read_case (fun v _ _ -> room_ended (ticket v 1) (Room_failed Raised));
  read_case (fun v q _ ->
    ended v 1 (Nothing_readable { reach = q.reach; missing = []; offered = q.offered }));
  read_case (fun v q _ ->
    let reach =
      { q.reach with
        within = Item { store = External; at = 0 }
      ; turn_log_offset = q.reach.line }
    in
    ended v 1 (Nothing_readable { reach; missing = [];
                                  offered = { q.offered with head_items = 0 } }));
  read_case (fun v q _ ->
    let reach =
      { q.reach with
        within = Bound_item ({ store = External; at = 0 }, Digest.digest_of_bytes "partition")
      ; turn_log_offset = q.reach.line }
    in
    ended v 1 (Nothing_readable { reach; missing = [];
                                  offered = { q.offered with head_items = 0 } }));
  let room_case case =
    let place, room = making_room () in
    let q = room_question room in
    let reply : Answer.t =
      { question = q.id; ops = [ Drop { ref_ = "m1"; reason = "not needed" } ]; working_state = Keep }
    in
    refuses place room (case room q reply)
  in
  room_case (fun v q reply ->
    room_ended (ticket v 3) (Room_answered { question = q; answer = { reply with question = other }; slot = fast.id }));
  room_case (fun v q reply ->
    room_ended (ticket v 3) (Room_answered { question = { q with trace = "other" }; answer = reply; slot = fast.id }));
  room_case (fun v q reply ->
    room_ended (ticket v 3) (Room_answered { question = q; answer = reply; slot = wide.id }));
  room_case (fun v _ _ -> ended v 3 (Ask_failed Read_failed))
;;

(* An answer is committed only when it changes something, on a line that
   does not move reading. One about a fact removed while it was asked is
   not committed. Either way the next ask follows. *)
let test_making_room () =
  let counted = List.map room_outcomes [ "made"; "left_out"; "stale" ] in
  let place, room = making_room () in
  let read = last_commit room in
  let made =
    step "an answer that drops a fact" place room
      (room_ended (ticket room 3)
         (room_answered (room_question room) [ Drop { ref_ = "m1"; reason = "held elsewhere" } ]))
      ~state:"idle, holding: " ~fiber:"cancel"
  in
  let line = last_commit made in
  check string "is a line" ("made room by " ^ fast.id) (cause_text line.cause);
  check int "after the item's" (read.seq + 1) line.seq;
  check bool "that leaves reading where the item ended" true
    (line.covers_through = read.covers_through && line.turn_log_offset = read.turn_log_offset);
  let place, room = making_room () in
  let unchanged =
    step "an answer that changes nothing" place room
      (room_ended (ticket room 3)
         (room_answered ~working_state:(Answer.Set "") (room_question room) [ Add (stated port) ]))
      ~state:("idle, holding: " ^ owner) ~fiber:"cancel"
  in
  check int "writes no line" read.seq (last_commit unchanged).seq;
  let place, room = making_room () in
  let shown = room_question room in
  let retracted, (_ : Machine.write_answer) =
    write place room ~at:310.0
      (Direct.Retract { id = Types.memory_id_of_claim owner; reason = "moved" })
  in
  let stale =
    step "an answer about a fact retracted while it was asked" place retracted
      (room_ended (ticket room 3)
         (room_answered shown [ Revise { ref_ = "m1"; into = stated "the owner is the platform team" } ]))
      ~state:"idle, holding: " ~fiber:"cancel"
  in
  check int "is not committed" (last_commit retracted).seq (last_commit stale).seq;
  check (list (float 0.0)) "each end is counted once, under its outcome"
    (List.map (fun count -> count +. 1.0) counted)
    (List.map room_outcomes [ "made"; "left_out"; "stale" ])
;;

(* Making room is asked only about what the item was asked under, and it
   never holds reading up; a snapshot that is not the log's stops the store
   as for any ask. *)
let test_making_room_follows_the_item () =
  let (_ : Machine.place), (_ : Machine.t) =
    after_the_item_alone
      ~before:(fun place value ->
        let held, (_ : Machine.write_answer) = write place value ~at:310.0 (remember port) in
        fst
          (write place held ~at:320.0
             (Direct.Retract { id = Types.memory_id_of_claim port; reason = "moved" })))
      ~state:("idle, holding: " ^ owner) ~fiber:"cancel" ()
  in
  let place, room = making_room () in
  let (_ : Machine.t) =
    step "no slot answers" place room
      (room_ended (ticket room 3)
         (Room_not_answered { question = room_question room; slots = [ fast, Silent Busy ] }))
      ~state:("idle, holding: " ^ owner) ~fiber:"cancel"
  in
  let place, room = making_room () in
  let expected = Log.snapshot_after (Store.tail (open_store room)) in
  let observed = Digest.digest_of_bytes "held" in
  let (_ : Machine.t) =
    step "Memory that is not the log's" place room
      (room_ended (ticket room 3) (Room_memory_diverged { expected; observed }))
      ~state:("stopped: " ^ stop_text (Log_diverged { expected; observed }))
      ~fiber:"cancel"
  in
  (* The snapshot is replaced after the question was made: the line is not
     written, so the answer is not made. *)
  let place, room = making_room () in
  let shown = room_question room in
  let named = Digest.digest_of_bytes (file_bytes (snapshot_path place)) in
  let other = other_snapshot () in
  write_file (snapshot_path place) other;
  let stop : Store.stop =
    Log_diverged { expected = named; observed = Digest.digest_of_bytes other }
  in
  let made = room_outcomes "made" in
  let stopped = room_outcomes "store_stopped" in
  let (_ : Machine.t) =
    step "an answer whose line finds another snapshot" place room
      (room_ended (ticket room 3) (room_answered shown [ Drop { ref_ = "m1"; reason = "held elsewhere" } ]))
      ~state:("stopped: " ^ stop_text stop) ~fiber:"cancel"
  in
  check (pair (float 0.0) (float 0.0)) "is counted as the store's stop, not as made"
    (made, stopped +. 1.0)
    (room_outcomes "made", room_outcomes "store_stopped")
;;

(* {1 Direct writes} *)

(* An open store that holds [port]. *)
let holding_port () =
  let place = started_place () in
  let value, answer = write place (booted place ~at:100.0) ~at:201.0 (remember port) in
  check string "the fixture's write" "written as commit 1" (write_text answer);
  place, value
;;

(* The same store after its snapshot was replaced from outside. The first
   write finds it and stops the store. *)
let diverged () =
  let place, value = holding_port () in
  let named = Digest.digest_of_bytes (file_bytes (snapshot_path place)) in
  let other = other_snapshot () in
  write_file (snapshot_path place) other;
  let stop : Store.stop =
    Log_diverged { expected = named; observed = Digest.digest_of_bytes other }
  in
  let value, answer = write place value ~at:202.0 (remember owner) in
  check string "the write that finds the other snapshot"
    ("the store is stopped: " ^ stop_text stop)
    (write_text answer);
  check string "stops the store" ("stopped: " ^ stop_text stop) (state_text value);
  place, value, stop, other
;;

let test_write_when_idle () =
  let place, value = holding_port () in
  check string "the store holds the claim" ("idle, holding: " ^ port) (state_text value);
  let value, again = write place value ~at:202.0 (remember port) in
  check string "the same claim again moves its last_seen, so it is a commit"
    "written as commit 2" (write_text again);
  let log = file_bytes (log_path place) in
  let unchanged label w expected =
    let next, answer = write place value ~at:203.0 w in
    check string label expected (write_text answer);
    check string (label ^ ": the state is as it was") (state_text value) (state_text next);
    check string (label ^ ": no line is written") log (file_bytes (log_path place))
  in
  unchanged "the claim said another way" (remember ~category:Types.Lesson port) "already held";
  unchanged "a fact that is not held"
    (Direct.Retract { id = Types.memory_id_of_claim "never written"; reason = "wrong" })
    "already absent";
  unchanged "a claim that replaces a fact that is not held"
    (Direct.Supersede
       { old = Types.memory_id_of_claim "never written"
       ; claim = "the port is 9000"
       ; category = Types.Constraint
       ; basis = transcript
       })
    "refused: unknown_fact";
  let next, answer = write ~trace:" " place value ~at:203.0 (remember owner) in
  check string "a write on no trace" "refused: blank_trace" (write_text answer);
  check string "leaves the state" (state_text value) (state_text next)
;;

(* The write is committed while the ask is out, and the answer that comes
   after it cannot bring back the fact it removed. *)
let test_write_while_asking () =
  let place, value = holding_port () in
  close_turn place ~from:0 ~until:64;
  let value =
    Machine.decide place value ~at:205.0 (Declaration_changed (Some (declared [ fast ])))
  in
  let question = question place value in
  let next, answer =
    write place value ~at:210.0 (Direct.Retract { id = Types.memory_id_of_claim port; reason = "moved" })
  in
  check string "a retraction while an ask is out" "written as commit 2" (write_text answer);
  check string "is committed at once" "asking #1, holding: " (state_text next);
  check string "and the ask goes on" "keep"
    (fiber_text (Machine.fiber_change ~before:value ~after:next));
  let value =
    Machine.decide place next ~at:300.0
      (ended next 1
         (answered question
            [ Revise { ref_ = "m1"; into = stated "the port is 9000" }; Add (stated port) ]))
  in
  check string "the answer is committed without the fact" "idle, holding: " (state_text value);
  check (list string) "its ops on that fact are left out"
    [ "op 0: removed by commit 2"; "op 1: removed by commit 2" ]
    (List.map not_applied_text (last_commit value).effects.not_applied)
;;

let test_removed_and_restored_while_asking () =
  let place, value = holding_port () in
  close_turn place ~from:0 ~until:64;
  let value =
    Machine.decide place value ~at:205.0 (Declaration_changed (Some (declared [ fast ])))
  in
  let question = question place value in
  let retract = Direct.Retract { id = Types.memory_id_of_claim port; reason = "moved" } in
  let next =
    List.fold_left (fun state (seq, action) ->
      let state, answer = write place state ~at:(210.0 +. float_of_int seq) action in
      check string "committed during one ask" (Printf.sprintf "written as commit %d" seq)
        (write_text answer);
      state)
      value [ 2, retract; 3, remember port; 4, retract; 5, remember port ]
  in
  let value =
    Machine.decide place next ~at:300.0
      (ended next 1
         (answered question
            [ Drop { ref_ = "m1"; reason = "stale" }
            ; Add (stated port)
            ; Add (stated owner) ]))
  in
  let line = last_commit value in
  check (list string) "both stale ops cite the latest removal"
    [ "op 0: removed by commit 4"; "op 1: removed by commit 4" ]
    (List.map not_applied_text line.effects.not_applied);
  check bool "the direct restoration survives and the independent fact is added" true
    (List.is_empty line.effects.removed
     && List.map (fun (f : Types.fact) -> f.claim) line.effects.added = [ owner ])
;;

let test_append_failure_is_distinct_from_a_stopped_store () =
  let place, value = holding_port () in
  let log = log_path place in
  let alias = log ^ ".alias" in
  Unix.link log alias;
  Fun.protect ~finally:(fun () -> Sys.remove alias) (fun () ->
    let stopped, attempted = write place value ~at:202.0 (remember owner) in
    check string "the attempted append needs confirmation"
      "unconfirmed: store unwritable" (write_text attempted);
    let _, blocked = write place stopped ~at:203.0 (remember owner) in
    check string "no new append while stopped"
      "the store is stopped: store unwritable" (write_text blocked))
;;

let test_write_when_stopped () =
  let place, value, stop, (_ : string) = diverged () in
  let log = file_bytes (log_path place) in
  let next, answer = write place value ~at:203.0 (remember owner) in
  check string "a write to a stopped store"
    ("the store is stopped: " ^ stop_text stop)
    (write_text answer);
  check string "leaves it stopped" (state_text value) (state_text next);
  check string "and writes no line" log (file_bytes (log_path place))
;;

(* {1 Operator acts} *)

let test_resume () =
  let place, idle = holding_port () in
  let held = file_bytes (snapshot_path place) in
  let same, answer = resume place idle ~at:300.0 in
  check string "a store that is open" "nothing to resume" (act_text answer);
  check string "stays as it was" (state_text idle) (state_text same);
  write_file (snapshot_path place) (other_snapshot ());
  let stopped, (_ : Machine.write_answer) = write place idle ~at:202.0 (remember owner) in
  let still, answer = resume place stopped ~at:300.0 in
  check string "the boot ran" "done" (act_text answer);
  check string "and stopped the same way" (state_text stopped) (state_text still);
  write_file (snapshot_path place) held;
  let opened, answer = resume place still ~at:301.0 in
  check string "the boot ran again" "done" (act_text answer);
  check string "with the snapshot back, the store opens" ("idle, holding: " ^ port)
    (state_text opened);
  let resting_place = started_place () in
  let asked, answer = resume resting_place (resting resting_place) ~at:300.0 in
  check string "a resting writer" "done" (act_text answer);
  check string "asks again" "asking #2, holding: " (state_text asked)
;;

(* A write stops the store while ask 1 is out, and its answer is still in
   the mailbox after the resume. The resumed writer keeps the lane value and
   issues a fresh ticket, so that answer is late. *)
let test_resume_keeps_the_lane_and_the_last_number () =
  let place, value = asking_place () in
  let question = question place value in
  let held = file_bytes (snapshot_path place) in
  write_file (snapshot_path place) (other_snapshot ());
  let stopped, (_ : Machine.write_answer) = write place value ~at:201.0 (remember owner) in
  write_file (snapshot_path place) held;
  let resumed, answer = resume place stopped ~at:300.0 in
  check string "the boot ran" "done" (act_text answer);
  check string "and the next ask has the number after the last" "asking #2, holding: "
    (state_text resumed);
  let log = file_bytes (log_path place) in
  let (_ : Machine.t) =
    step "the answer to the ask before the stop" place resumed
      (ended value 1 (answered question [ Add (stated owner) ]))
      ~state:"asking #2, holding: " ~fiber:"keep"
  in
  check string "is not committed" log (file_bytes (log_path place))
;;

let test_adopt () =
  let place, stopped, (_ : Store.stop), other = diverged () in
  let log = file_bytes (log_path place) in
  let adopt value observed = Machine.adopt place value ~at:400.0 ~by:"operator-1" ~observed in
  let refused, answer = adopt stopped (Digest.digest_of_bytes "another snapshot") in
  check string "bytes the file does not hold" "snapshot mismatch" (act_text answer);
  check string "leave the store stopped" (state_text stopped) (state_text refused);
  check string "and the log as it was" log (file_bytes (log_path place));
  let opened, answer = adopt stopped (Digest.digest_of_bytes other) in
  check string "the bytes the file holds" "done" (act_text answer);
  check string "open the store with them" "idle, holding: " (state_text opened);
  let again, answer = adopt opened (Digest.digest_of_bytes other) in
  check string "a store that is open" "not stopped" (act_text answer);
  check string "stays as it was" (state_text opened) (state_text again);
  let value, answer = write place opened ~at:401.0 (remember owner) in
  check string "the next write follows the adoption" "written as commit 3" (write_text answer);
  check string "and is held" ("idle, holding: " ^ owner) (state_text value)
;;

(* Stop reason and the row on disk are two different observations. *)
let test_adopt_observes_the_tail_again () =
  let place, asking = asking_place () in
  Fun.protect ~finally:(fun () ->
    Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
  @@ fun () ->
  let q = question place asking in
  let result = answered ~working_state:(Set "last read") q [Add (stated port)] in
  let read = Machine.decide place asking ~at:200. (ended asking 1 result) in
  let held = last_commit read in
  let path = log_path place in
  let good = file_bytes path in
  let damaged = good ^ "broken\n" in
  write_file path damaged;
  let lost = booted place ~at:201. in
  (match lost.state with Stopped Log_unreadable -> () | _ -> fail "expected damaged journal");
  write_file path good;
  let other = " " ^ other_snapshot () in
  let observed = Digest.digest_of_bytes other in
  write_file (snapshot_path place) other;
  let adopt t = Machine.adopt place t ~at:204. ~by:"operator-1" ~observed in
  let resumed, answer = adopt lost in
  check string "repaired journal" "done" (act_text answer);
  let adopted = last_commit resumed in
  (match adopted.cause with
   | Adopt a ->
     check bool "original bytes of the accepted snapshot" true
       (a.observed = observed && adopted.after = observed && adopted.basis = held.after)
   | _ -> fail "a repaired position must not be reset");
  check bool "carry the last read exactly" true
    (adopted.turn_log = held.turn_log && adopted.turn_log_offset = held.turn_log_offset
     && adopted.covers_through = held.covers_through && adopted.covered = held.covered
     && adopted.working_state = Some "last read" && adopted.seq = held.seq + 1);
  check string "preserve noncanonical bytes" other (file_bytes (snapshot_path place));
  write_file path good;
  let diverged = booted place ~at:205. in
  (match diverged.state with Stopped (Log_diverged _) -> () | _ -> fail "expected a divergent log");
  let restart bytes =
    write_file path bytes;
    let fresh, answer = adopt diverged in
    check string "change since the stop" "done" (act_text answer);
    (match Store.tail (open_store fresh) with
     | Started s ->
       check bool "restart at the beginning, no unit passed" true
         (s.turn_log_offset = 0 && s.turn_log = turn_log && s.covered = mark 0 && s.snapshot = observed)
     | Committed _ -> fail "a missing position must not be guessed");
    let now = file_bytes path in
    check bool "damaged bytes survive" true (String.starts_with ~prefix:bytes now);
    let restarted = booted place ~lane:(declared [fast]) ~at:207. in
    check int "the first turn is read again" q.reach.line (question place restarted).reach.line;
    check string "normal boot adds no line" now (file_bytes path)
  in
  restart damaged;
  restart ""
;;

let test_adopt_needs_recovery_after_failed_confirmation () =
  let place, stopped, _, other = diverged () in
  let path = log_path place in
  let before = file_bytes path in
  let alias = path ^ ".other" in
  Unix.link path alias;
  let adopt value =
    Machine.adopt place value ~at:400.0 ~by:"operator-1" ~observed:(Digest.digest_of_bytes other)
  in
  let uncertain, answer = Fun.protect ~finally:(fun () -> Sys.remove alias) (fun () -> adopt stopped) in
  check string "binding failure" "the store is stopped: store unwritable" (act_text answer);
  let same, answer = adopt uncertain in
  check string "cannot bypass recovery" "the store is stopped: store unwritable" (act_text answer);
  check string "neither request appended" before (file_bytes path);
  let recovered, _ = Machine.resume place same ~at:402.0 ~boot:(fun () -> Machine.boot place ~at:402.0) in
  let _, answer = adopt recovered in
  check string "confirmed previous tail still needs adoption" "done" (act_text answer)
;;

let test_adopt_is_not_the_way_out_of_every_stop () =
  let place, (_ : Machine.t) = holding_port () in
  Sys.remove (snapshot_path place);
  let stopped = booted place ~at:300.0 in
  check string "a store without its snapshot" "stopped: memory unreadable" (state_text stopped);
  let same, answer =
    Machine.adopt place stopped ~at:400.0 ~by:"operator-1"
      ~observed:(Digest.digest_of_bytes "anything")
  in
  check string "is not adopted" "the store is stopped: memory unreadable" (act_text answer);
  check string "and stays stopped" (state_text stopped) (state_text same)
;;

(* {1 What the row reads}

   The writer keeps how its last asks ended for the operator's row (§12.2),
   as the model's [SetLast] and [SetRoom] set them. *)

let last_read_text (value : Machine.t) =
  match value.last_read with
  | None -> "none"
  | Some Committed -> "committed"
  | Some (Refused_not_all_sized { basis = (_ : Digest.digest); lane = (_ : Lane.t); slots = _ }) ->
    "refused, not every slot with a size"
  | Some (Lane { one_item; silent; basis = (_ : Digest.digest); slots = _ }) ->
    Printf.sprintf "lane, %s, %s"
      (if one_item then "one item" else "wider")
      (if silent then "a slot silent" else "none silent")
  | Some (Input_fault (Line_unreadable { offset })) -> Printf.sprintf "input fault: line at %d" offset
  | Some (Input_fault (Turn_log_replaced _ | Position_lost _ | Content_unreadable _)) -> "input fault"
  | Some (Ask_failed Raised) -> "failed: raised"
  | Some (Ask_failed Flow_stopped) -> "failed: flow stopped"
  | Some (Ask_failed Read_failed) -> "failed: read failed"
;;

let last_room_text (value : Machine.t) =
  match value.last_room with
  | None -> "none"
  | Some Made -> "made"
  | Some Unchanged -> "unchanged"
  | Some Stale -> "stale"
  | Some Not_judged -> "not judged"
  | Some (Fits_none { memory = (_ : Digest.digest); lane = (_ : Lane.t) }) -> "fits none"
;;

let last_basis (value : Machine.t) =
  match value.last_read with
  | Some (Refused_not_all_sized { basis; _ } | Lane { basis; _ }) -> hex basis
  | Some (Committed | Input_fault _ | Ask_failed _) | None -> fail "the last read is not the lane's"
;;

(* A boot holds none; a failed ask and an input fault are kept as they
   ended, and an ask with nothing to read keeps what the last one left. *)
let test_the_row_starts_empty_and_keeps_each_failure () =
  let place, value = asking_place () in
  check string "a boot holds no read" "none" (last_read_text value);
  check string "and no room" "none" (last_room_text value);
  check bool "and no read alone" false value.read_alone;
  let faulted =
    Machine.decide place value ~at:300.0
      (ended value 1 (Input_fault (Line_unreadable { offset = 0 })))
  in
  check string "an input fault, with the line the operator skips" "input fault: line at 0"
    (last_read_text faulted);
  let failed = resting (started_place ()) in
  check string "a failed ask" "failed: raised" (last_read_text failed)
;;

(* At one item the row says whether a slot declared now was silent: one not
   in the walk is, one that refused without a size is not. With none silent
   and not every slot giving a size, the end is the refusal E4 reads, with
   the snapshot the question was made against and the lane value declared
   then. *)
let test_a_one_item_rest_says_whether_a_slot_was_silent () =
  let place = started_place () in
  close_turn place ~from:0 ~until:64;
  let value = booted ~lane:(declared [ fast; wide ]) place ~at:100.0 in
  let shown = question place value in
  let rested =
    step "one slot sized, the other not in the walk" place value
      (ended value 1 (No_answer { question = shown; slots = sized Output_over_reserve }))
      ~state:"resting, holding: " ~fiber:"cancel"
  in
  check string "is a silent one-item rest" "lane, one item, a slot silent" (last_read_text rested);
  let place, value = asking_place () in
  let question = question place value in
  let rested =
    step "the one slot refused without a size" place value
      (ended value 1 (No_answer { question; slots = [ fast, Refused Unsized ] }))
      ~state:"resting, holding: " ~fiber:"cancel"
  in
  check string "is the refusal E4 reads" "refused, not every slot with a size"
    (last_read_text rested);
  check string "about the snapshot it was asked against" (hex question.basis) (last_basis rested);
  match rested.last_read with
  | Some (Refused_not_all_sized { lane; _ }) ->
    check bool "and the lane value declared then" true (Lane.equal (declared [ fast ]).value lane)
  | Some (Committed | Lane _ | Input_fault _ | Ask_failed _) | None ->
    fail "the last read is not that refusal"
;;

(* Every slot sized the item for its input: the item is asked alone, and
   then skipped for its size. Neither end is the refusal E4 reads, and the
   writer goes on. *)
let test_an_item_every_slot_sized_is_not_the_refusal_e4_reads () =
  let place, value = asking_place () in
  let question = question place value in
  let alone =
    Machine.decide place value ~at:300.0
      (ended value 1 (No_answer { question; slots = sized Input_too_large }))
  in
  check string "the item is asked alone" "lane, one item, none silent" (last_read_text alone);
  let passed =
    Machine.decide place alone ~at:310.0
      (ended alone 2 (No_answer { question = alone_of question; slots = sized Input_too_large }))
  in
  check string "the item was skipped for its size" "lane, one item, none silent"
    (last_read_text passed)
;;

let alarm_text : Level.alarm -> string = function
  | E1 -> "E1"
  | E2 -> "E2"
  | E3 -> "E3"
  | E4 -> "E4"
  | E5 -> "E5"
  | W1 -> "W1"
  | W2 -> "W2"
  | W3 -> "W3"
;;

(* The alarms of a writer with something unread. *)
let alarms_of (value : Machine.t) =
  List.map alarm_text (Level.alarms (Level.Running { machine = value; unread = true; request_behind = false }))
;;

let test_only_issued_slots_can_speak () =
  let place, value = asking_place () in
  let shown = question place value in
  let current =
    Machine.decide place value ~at:300.0 (Declaration_changed (Some (declared [ fast; wide ])))
  in
  let rested =
    Machine.decide place current ~at:301.0
      (ended current 1
         (No_answer
            { question = shown
            ; slots = [ fast, Refused (Sized Input_too_large); wide, Refused (Sized Input_too_large) ]
            }))
  in
  check string "an extra result from an unasked key cannot justify descent"
    "resting, holding: " (state_text rested);
  check int "nothing learnt about the new slot" 1 (facts_held rested With_memory);
  check string "the new slot has no outcome" "lane, one item, a slot silent" (last_read_text rested)
;;

let test_e4_requires_one_vote_from_every_current_slot () =
  let sample label issued current slots expect =
    let place = started_place () in
    close_turn place ~from:0 ~until:64;
    let value = booted ~lane:(declared issued) place ~at:100.0 in
    let shown = question place value in
    let changed =
      Machine.decide place value ~at:300.0 (Declaration_changed (Some (declared current)))
    in
    let machine =
      Machine.decide place changed ~at:301.0
        (ended changed 1 (No_answer { question = shown; slots }))
    in
    let alarms = Level.alarms (Running { machine; unread = true; request_behind = false }) in
    check bool label expect (List.mem Level.E4 alarms);
    if expect then check bool "a current unsized refusal is an error" true
        (Level.level alarms = Level.Error)
  in
  let unsized : Masc.Librarian_slot_outcome.unanswered = Refused Unsized in
  let sized : Masc.Librarian_slot_outcome.unanswered = Refused (Sized Output_over_reserve) in
  let both = [ fast; wide ] in
  sample "one sized and one unsized" both both [ wide, sized; fast, unsized ] true;
  sample "removed missing key" both [ fast ] [ fast, unsized ] true;
  sample "missing current key" both both [ fast, unsized ] false;
  sample "duplicate refusal" both both [ fast, unsized; fast, unsized; wide, sized ] false;
  sample "unissued key cannot complete a new declaration" [ fast ] both
    [ fast, unsized; wide, sized ] false;
  sample "only the removed key refused without a size" both [ wide ]
    [ fast, unsized; wide, sized ] false
;;

let test_e4_with_a_replayed_size () =
  let module Laws = Masc.Librarian_bottom_laws in
  let module Outcome = Masc.Librarian_slot_outcome in
  let check_second answer expect =
    let place = started_place () in
    close_turn place ~from:0 ~until:64;
    let keys = [ fast; wide ] in
    let initial = booted ~lane:(declared keys) place ~at:100.0 in
    let question = question place initial in
    let finish machine ask at slots =
      Machine.decide place machine ~at (ended machine ask (No_answer { question; slots }))
    in
    let first =
      finish initial 1 200.0 [ fast, Refused (Sized Input_too_large); wide, Silent Busy ]
    in
    let has_alarm machine =
      let alarms = Level.alarms (Running { machine; unread = true; request_behind = false }) in
      if List.mem Level.E4 alarms then (
        check bool "the refusal is an error" true (Level.level alarms = Level.Error);
        true)
      else false
    in
    check bool "silence gives no earlier E4 to carry" false (has_alarm first);
    let retry = Machine.decide place first ~at:300.0 Pulse in
    let known =
      match retry.state with
      | Asking { asking; _ } -> Masc.Librarian_bottom.known asking.bottom With_memory question.id
      | Idle _ | Resting _ | Refused_at_bottom _ | Stopped _ -> fail "no second ask"
    in
    let calls = Laws.call_list Lane.equal_slot_key known keys in
    check (list string) "only the previously silent slot" [ wide.id ]
      (List.map (fun (k : Lane.slot_key) -> k.id) calls);
    let visit k =
      if not (Lane.equal_slot_key k wide) then fail "asked the slot with a cached fact";
      answer
    in
    let replay fact : Outcome.unanswered = Refused (Sized fact) in
    let filled = List.map (Laws.fill Lane.equal_slot_key replay (Silent Not_called) known visit) keys in
    check bool "the uncached vote decides E4" expect (has_alarm (finish retry 2 310.0 filled))
  in
  check_second None false;
  check_second (Some (Refused Unsized)) true
;;

let test_e4_reads_the_judged_lane () =
  let place = started_place () in
  close_turn place ~from:0 ~until:64;
  let value = booted ~lane:(declared [ fast; wide ]) place ~at:100.0 in
  let change value cli =
    Machine.decide place value ~at:300.0 (Declaration_changed (Some (declared cli)))
  in
  let now = change value [ fast ] in
  let rested =
    Machine.decide place now ~at:301.0
      (ended now 1
         (No_answer
            { question = question place value; slots = [ fast, Refused Unsized; wide, Silent Busy ] }))
  in
  check (list string) "the removed slot cannot silence a current refusal" [ "E4"; "W1" ]
    (alarms_of rested);
  check (list string) "nothing unread" []
    (List.map alarm_text
       (Level.alarms (Running { machine = rested; unread = false; request_behind = false })));
  let changed = change rested [ fast; wide ] in
  check (list string) "the original lane is different from the one judged" [ "W1" ]
    (alarms_of changed);
  let back = change changed [ fast ] in
  check (list string) "the last verdict applies to this declaration again" [ "E4"; "W1" ]
    (alarms_of back)
;;

let test_e4_ends_on_an_unrelated_completion () =
  let place, value = asking_place () in
  let shown = question place value in
  let change value at slot =
    Machine.decide place value ~at (Declaration_changed (Some (declared [ slot ])))
  in
  let bare =
    Machine.decide place value ~at:301.0
      (ended value 1 (No_answer { question = shown; slots = [ fast, Refused Unsized ] }))
  in
  let other = change bare 302.0 wide in
  check (list string) "the original verdict is inactive" [ "W1" ] (alarms_of other);
  let back = change other 303.0 fast in
  check (list string) "no completion yet" [ "E4"; "W1" ] (alarms_of back);
  let retried =
    Machine.decide place back ~at:304.0
      (ended back 2 (No_answer { question = shown; slots = [ wide, Refused (Sized Input_too_large) ] }))
  in
  check string "reissue the original question" "asking #3, holding: " (state_text retried);
  check int "retain the observed size for the other slot" 1 (facts_held retried With_memory);
  check string "the current slot was silent" "lane, one item, a slot silent"
    (last_read_text retried);
  check (list string) "the completion replaces the previous refusal" [ "W1" ] (alarms_of retried)
;;

let test_missing_solo_callback () =
  let place, value = asking_place () in
  Fun.protect ~finally:(fun () ->
    Fs_compat.remove_tree place.memory_dir;
    Fs_compat.remove_tree place.turns_dir)
  @@ fun () ->
  let q = question place value in
  let alone =
    Machine.decide place value ~at:201.0
      (ended value 1 (No_answer { question = q; slots = sized Input_too_large }))
  in
  let callback ask asked units head_items =
    let result : Read_result.t =
      Nothing_readable { reach = q.reach; missing = []; offered = { units; head_items } }
    in
    Machine.decide place alone ~at:202.0
      (Ask_ended { ask; result = Read_ended { asked; result } })
  in
  let bytes () = file_bytes (log_path place), file_bytes (snapshot_path place) in
  let old = bytes () in
  let current = ticket alone 2 in
  let stale = callback (ticket value 1) Read_item_alone 1 0 in
  (match Machine.fiber_change ~before:alone ~after:stale with
   | Keep -> ()
   | _ -> fail "an old completion consumed the current ticket");
  check (pair string string) "no write on late delivery" old (bytes ());
  List.iter
    (fun (reported, units, items) ->
       let next = callback current reported units items in
       check (pair string string) "rejected delivery cannot move the journal" old (bytes ());
       match next.state, next.last_read with
       | Resting _, Some (Ask_failed Read_failed) -> ()
       | _ -> fail "a malformed callback must finish only the current ask")
    [ Read_range Masc.Librarian_width.head_item, 1, 0
    ; Read_item_alone, 2, 0
    ; Read_item_alone, 0, 0
    ; Read_item_alone, -1, 0
    ; Read_item_alone, 1, -1
    ; Read_item_alone, 1, 1
    ];
  let done_ = callback current Read_item_alone 1 0 in
  let line = last_commit done_ in
  (match line.cause with
   | Skip { hole = Content_missing [] } ->
     check int "only the issued unit passed" q.reach.turn_log_offset line.turn_log_offset
   | _ -> fail "a whole missing solo item should have been passed once");
  let saved = bytes () in
  ignore (Machine.decide place done_ ~at:203.0
    (ended alone 2 (Nothing_readable
       { reach = q.reach; missing = []; offered = { units = 1; head_items = 0 } })) : Machine.t);
  check (pair string string) "duplicate cannot pass another item" saved (bytes ())
;;

let test_spurious_alone_cannot_skip () =
  let place, value = asking_place () in
  let original = question place value in
  let bytes = file_bytes (log_path place) in
  let forged =
    Machine.Ask_ended
      { ask = ticket value 1
      ; result =
          Read_ended
            { asked = Read_item_alone
            ; result = No_answer { question = alone_of original; slots = sized Input_too_large }
            }
      }
  in
  let after = Machine.decide place value ~at:301.0 forged in
  check string "a range cannot skip by reporting that it ran alone" "resting, holding: "
    (state_text after);
  check string "failure" "failed: read failed" (last_read_text after);
  check int "nothing learnt" 0 (facts_held after Alone);
  let alone =
    Machine.decide place value ~at:302.0
      (ended value 1 (No_answer { question = original; slots = sized Input_too_large }))
  in
  let wider = { (alone_of original) with offered = { units = 1; head_items = 2 } } in
  let rejected =
    Machine.decide place alone ~at:303.0
      (ended alone 2 (No_answer { question = wider; slots = sized Input_too_large }))
  in
  check string "a wider result cannot skip the item" "failed: read failed" (last_read_text rejected);
  check string "neither result committed a skip" bytes (file_bytes (log_path place))
;;

let test_no_answer_shape () =
  let place, value = asking_place () in
  let bytes = file_bytes (log_path place) in
  let refusal current ask units head_items =
    let claimed = { (question place current) with offered = { units; head_items } } in
    Machine.decide place current ~at:301.0
      (ended current ask (No_answer { question = claimed; slots = sized Input_too_large }))
  in
  let invalid after =
    check string "rejected before learning" "failed: read failed" (last_read_text after);
    check int "no cached fact" 0 (facts_held after With_memory)
  in
  List.iter
    (fun (units, items) -> invalid (refusal value 1 units items))
    [ 1, 0; 1, -1; 0, 1; -1, 1; 2, -1 ];
  let sparse = refusal value 1 2 0 in
  check string "missing head with a later visible unit" "1 units" (asked_text sparse);
  check int "a wider range never seeds the bottom" 0 (facts_held sparse With_memory);
  invalid (refusal sparse 2 2 1);
  let narrow = refusal sparse 2 1 6 in
  check string "one unit may have several items" "3 items" (asked_text narrow);
  invalid (refusal narrow 3 1 4);
  invalid (refusal narrow 3 2 1);
  check string "no position change" bytes (file_bytes (log_path place))
;;

(* E4 reads the refusal the last ask left, not the writer's state: it stays
   on while the pulse asks the item again (#54141). Other slots are another
   lane value and a write is another Memory, so the refusal is off until an
   ask judges that question. *)
let test_e4_stands_while_the_pulse_asks_the_item_again () =
  let place, value = asking_place () in
  let question = question place value in
  let refused value ask =
    Machine.decide place value ~at:300.0
      (ended value ask (No_answer { question; slots = [ fast, Refused Unsized ] }))
  in
  let rested = refused value 1 in
  check (list string) "the rest" [ "E4"; "W1" ] (alarms_of rested);
  let again =
    step "the pulse" place rested Pulse ~state:"asking #2, holding: " ~fiber:"start #2"
  in
  check (list string) "while the item is asked again" [ "E4"; "W1" ] (alarms_of again);
  check (list string) "and when it is refused again" [ "E4"; "W1" ] (alarms_of (refused again 2));
  let other_slots =
    Machine.decide place again ~at:310.0 (Declaration_changed (Some (declared [ fast; wide ])))
  in
  check (list string) "other slots declared" [ "W1" ] (alarms_of other_slots);
  let written, (_ : Machine.write_answer) = write place again ~at:310.0 (remember port) in
  check (list string) "a write since" [ "W1" ] (alarms_of written)
;;

(* A declared slot the registry did not admit said nothing (§7.2). With one,
   the end at one item is a silent lane end whatever the walked slots said,
   and E4 stays off: the operator's row names the slot that is missing, not
   an item the lane refused. *)
let test_a_slot_not_admitted_is_a_silent_slot () =
  let place = started_place () in
  close_turn place ~from:0 ~until:64;
  let value = booted ~lane:(declared ~unadmitted:[ "openrouter.down" ] [ fast ]) place ~at:100.0 in
  let rested =
    step "the walked slot refused without a size" place value
      (ended value 1
         (No_answer { question = question place value; slots = [ fast, Refused Unsized ] }))
      ~state:"resting, holding: " ~fiber:"cancel"
  in
  check string "the end is a silent one" "lane, one item, a slot silent" (last_read_text rested);
  check (list string) "and E4 is off" [ "W1" ] (alarms_of rested)
;;

(* The item read alone marks the read, and the room ask after it that every
   slot refused for its input says so with the Memory and the lane value it
   was asked with. A range read after it is one with Memory again and
   empties the room's verdict. *)
let test_an_item_read_alone_and_a_room_that_fits_no_slot () =
  let place, room = making_room () in
  check string "the item alone was committed" "committed" (last_read_text room);
  check bool "and read without Memory" true room.read_alone;
  let shown = room_question room in
  let fits_none =
    step "every slot refused the room for its input" place room
      (room_ended (ticket room 3) (Room_not_answered { question = shown; slots = sized Input_too_large }))
      ~state:("idle, holding: " ^ owner) ~fiber:"cancel"
  in
  check string "fits none" "fits none" (last_room_text fits_none);
  (match fits_none.last_room with
   | Some (Fits_none { memory; lane }) ->
     check string "with the Memory it showed" (hex shown.basis) (hex memory);
     check bool "and the lane value it was asked with" true
       (Lane.equal (declared [ fast ]).value lane)
   | Some (Made | Unchanged | Stale | Not_judged) | None -> fail "the room does not fit none");
  close_turn place ~from:64 ~until:128;
  let asking = Machine.decide place fits_none ~at:400.0 Turn_closed in
  let read =
    Machine.decide place asking ~at:410.0
      (ended asking 4 (answered (question place asking) [ Add (stated port) ]))
  in
  check string "a range read" "committed" (last_read_text read);
  check bool "is not alone" false read.read_alone;
  check string "and empties the room" "none" (last_room_text read)
;;

(* The declaration can change only its slots during a walk. The
   answer comes from the original walk, and a room-size verdict is
   about the keys that remain admitted at completion. *)
let test_changed_slots_during_walk () =
  let change place value =
    Machine.decide place value ~at:316. (Declaration_changed (Some (declared [ wide ])))
  in
  let place, value = asking_place () in
  let shown = question place value in
  let held = change place value in
  let current =
    Machine.decide place held ~at:317. (ended value 1 (answered shown [ Add (stated owner) ]))
  in
  check int "an issued slot can answer" 1 (last_commit current).seq;
  let place, room = making_room () in
  let shown = room_question room in
  let held = change place room in
  let before = file_bytes (log_path place) in
  let after =
    Machine.decide place held ~at:318.
      (room_ended (ticket room 3) (Room_not_answered {
         question = shown; slots = [ wide, Refused (Sized Input_too_large) ] }))
  in
  check string "a new slot cannot speak for a previous request" "not judged" (last_room_text after);
  check string "nothing committed for a refusal" before (file_bytes (log_path place))
;;

(* The lane that made the room question is the lane named by E5.
   An intervening declaration can change what should be tried next. *)
let test_room_requires_all_original_slots () =
  let all = declared [ fast; wide ] in
  let change place value lane =
    Machine.decide place value ~at:320. (Declaration_changed (Some lane))
  in
  let run ~molt ~all_refused =
    let place = started_place () in
    Fun.protect ~finally:(fun () ->
      Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
    @@ fun () ->
    if not molt then close_turn place ~from:0 ~until:64;
    let initial = booted place ~lane:all ~at:100. in
    let input = Masc.Librarian_slot_outcome.Refused (Sized Input_too_large) in
    let room =
      if molt then (
        let current, _ = write place initial ~at:101. (remember port) in
        Machine.decide place current ~at:102. (compaction_molt 9))
      else (
        let q = question place initial in
        let alone = Machine.decide place initial ~at:101.
          (ended initial 1 (No_answer { question = q; slots = [ fast,input; wide,input ] })) in
        Machine.decide place alone ~at:102.
          (ended alone 2 (answered (alone_of q) [ Add (stated owner) ])))
    in
    let issued = room_question room in
    let now = change place room (declared [ fast ]) in
    let slots = [ fast, input; wide, (if all_refused then input else Silent Busy) ] in
    let after = Machine.decide place now ~at:321.
      (room_ended (ticket room room.last_ask) (Room_not_answered { question = issued; slots })) in
    check bool "a different lane cannot show E5" false (List.mem "E5" (alarms_of after));
    let back = change place after all in
    check bool "restored lane needs both refusals" all_refused (List.mem "E5" (alarms_of back))
  in
  List.iter (fun molt -> List.iter (fun all_refused -> run ~molt ~all_refused)
                [ false; true ]) [ false; true ]
;;

let test_chunks_use_current_snapshot () =
  let check_split ~issued ~now ~rewrite ~expect =
    let place = started_place () in
    Fun.protect ~finally:(fun () ->
      Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
    @@ fun () ->
    let initial = booted place ~lane:(declared issued) ~at:100. in
    let v, _ = write place initial ~at:101. (remember port) in
    let v, _ = write place v ~at:102. (remember ~category:Types.Fact owner) in
    let original = Machine.decide place v ~at:103. (compaction_molt 12) in
    let question = room_question original in
    let held = Machine.decide place original ~at:104.
      (Declaration_changed (Some (declared now))) in
    let ready =
      if rewrite then fst (write place held ~at:105. (remember "updated before the refusal"))
      else held
    in
    let slots = [ fast, Masc.Librarian_slot_outcome.Refused (Sized Input_too_large) ] in
    let result : Masc.Librarian_room_result.t = Room_not_answered { question; slots } in
    let after = Machine.decide place ready ~at:106.
      (room_ended (ticket original original.last_ask) result) in
    check bool "the current lane and bytes determine whether to split" expect
      (match after.state with
       | Asking { asking = { asked = Room { category_filter = Some _; _ }; _ }; _ } -> true
       | Idle _ -> false
       | _ -> fail "expected a category or normal reading")
  in
  check_split ~issued:[fast; wide] ~now:[fast] ~rewrite:false ~expect:true;
  check_split ~issued:[fast] ~now:[fast; wide] ~rewrite:false ~expect:false;
  check_split ~issued:[fast] ~now:[fast] ~rewrite:true ~expect:false
;;

(* Each other end of a room ask is kept as it ended. *)
let test_each_room_end_is_kept () =
  let place, room = making_room () in
  let made =
    Machine.decide place room ~at:320.0
      (room_ended (ticket room 3)
         (room_answered (room_question room) [ Drop { ref_ = "m1"; reason = "held elsewhere" } ]))
  in
  check string "an answer committed" "made" (last_room_text made);
  let place, room = making_room () in
  let unchanged =
    Machine.decide place room ~at:320.0 (room_ended (ticket room 3) (room_answered (room_question room) []))
  in
  check string "an answer that changes nothing" "unchanged" (last_room_text unchanged);
  let place, room = making_room () in
  let shown = room_question room in
  let retracted, (_ : Machine.write_answer) =
    write place room ~at:310.0
      (Direct.Retract { id = Types.memory_id_of_claim owner; reason = "moved" })
  in
  let stale =
    Machine.decide place retracted ~at:320.0
      (room_ended (ticket room 3) (room_answered shown [ Drop { ref_ = "m1"; reason = "held elsewhere" } ]))
  in
  check string "an answer about a fact gone" "stale" (last_room_text stale);
  let place, room = making_room () in
  let failed = Machine.decide place room ~at:320.0 (room_ended (ticket room 3) (Room_failed Raised)) in
  check string "a failed ask" "not judged" (last_room_text failed)
;;

(* {1 Restarting reading (§12.4)} *)

let other_log =
  match Turn_log.Log_id.of_string (String.make 32 'b') with
  | Some id -> id
  | None -> fail "the other log id is not 32 hexadecimal characters"
;;

(* The turn log file is now another one: [id]'s first line and, with
   [until], one closed turn. *)
let replace_turn_log ?until place ~id =
  Sys.remove (turns_path place);
  let (_ : int) =
    append place ~at_end:0 (Turn_log.Log_started { id; at = 60.0; mark = mark 0 })
  in
  Option.iter (fun until -> close_turn place ~from:0 ~until) until
;;

let test_idle_pulse_after_equal_length_replacement () =
  let place = started_place () in
  let value = booted ~lane:(declared [ fast ]) place ~at:100.0 in
  let path = turns_path place in
  let before = Unix.stat path in
  Unix.rename path (path ^ ".old");
  let (_ : int) =
    append place ~at_end:0 (Turn_log.Log_started { id = other_log; at = 60.0; mark = mark 0 })
  in
  Unix.utimes path before.st_atime before.st_mtime;
  check int "no append or length change" before.st_size (length place);
  let probing =
    step "the replacement itself wakes the reader" place value Pulse
      ~state:"asking #1, holding: " ~fiber:"start #1"
  in
  let replacement =
    match Masc.Librarian_question_units.units ~turns_path:path ~width:All
            (Store.tail (open_store probing)) with
    | Error (Turn_log_fault (Turn_log_replaced { observed = Some id; _ } as fault))
      when Turn_log.Log_id.equal id other_log -> fault
    | _ -> fail "an ask must see the new log id, without consulting a slot"
  in
  let rested = Machine.decide place probing ~at:102.0 (ended probing 1 (Input_fault replacement)) in
  check (list string) "a lost cursor stays visible until operator recovery" [ "E3" ] (alarms_of rested)
;;

let test_idle_pulse_lost_file () =
  let place = started_place () in
  let value = booted ~lane:(declared [ fast ]) place ~at:100.0 in
  let path = turns_path place in
  Sys.remove path;
  let probing =
    step "a failed observation needs a checked reader" place value Pulse
      ~state:"asking #1, holding: " ~fiber:"start #1"
  in
  match Masc.Librarian_question_units.units ~turns_path:path ~width:All
          (Store.tail (open_store probing)) with
  | Error (Turn_log_fault (Turn_log_replaced { observed = None; _ })) -> ()
  | _ -> fail "the missing file was silently treated as an empty log"
;;

let restart place value ~observed = Machine.restart_reading place value ~at:400.0 ~observed

(* A valid older tail and an unreadable tail can both replace the
   writer's last position while the operator is looking at the stop. *)
let test_adoption_history () =
  let exercise refused replace =
    let place = started_place () in
    Fun.protect ~finally:(fun () ->
      Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
    @@ fun () ->
    let module Chat = Masc.Keeper_chat_store in
    let module Units = Masc.Librarian_question_units in
    let base_dir = place.turns_dir in
    let stores : Masc.Librarian_unit_content.stores =
      { session_dir = (fun ~session:_ -> base_dir); base_path = base_dir; keeper_name = keeper_id }
    in
    let chat from content =
      let speaker : Chat.speaker =
        { speaker_id = Some "owner"; speaker_name = Some "Owner"; speaker_authority = Owner }
      in
      Chat.append_user_message ~base_dir ~keeper_name:keeper_id ~content ~speaker ();
      let until = (Unix.stat (Chat.chat_path ~base_dir ~keeper_name:keeper_id)).st_size in
      close_turn place ~from ~until;
      until
    in
    let read machine =
      let store = open_store machine in
      let from = Store.tail store in
      let lane =
        match machine.state with
        | Asking { asking; _ } -> asking.lane.value.question
        | _ -> fail "no reading ask after adoption"
      in
      let rows =
        match Units.units ~turns_path:(turns_path place) ~width:All from with
        | Ok range -> range
        | Error _ -> fail "expected unread turns"
      in
      let { Units.units; reach; trace; offered } =
        match Units.contents stores ~width:All rows with
        | Ok content -> content
        | Error _ -> fail "the stored messages must be readable"
      in
      match Masc.Librarian_question.make ~lane ~from ~shows:(With_memory (Store.memory store))
              ~reach ~trace ~offered units with
      | Made { question; _ } -> question
      | Nothing_readable _ -> fail "the chat must produce a question"
    in
    let boundary = chat 0 "first" in
    let first = booted ~lane:(declared [ fast ]) place ~at:100.0 in
    let path = log_path place in
    let initial = file_bytes path in
    let first_question = read first in
    ignore (chat boundary "second!" : int);
    let second =
      Machine.decide place first ~at:300.0
        (ended first 1 (answered ~working_state:(Set "after first") first_question []))
    in
    let next = read second in
    check bool "two distinct heads" true (next.reach.line > first_question.reach.line);
    let parked =
      if refused then (
        let alone =
          Machine.decide place second ~at:301.0
            (ended second 2 (No_answer { question = next; slots = sized Input_too_large }))
        in
        Machine.decide place alone ~at:302.0
          (ended alone 3
             (No_answer { question = alone_of next; slots = [ fast, Refused Unsized ] })))
      else Machine.decide place second ~at:301.0 (ended second 2 (Ask_failed Raised))
    in
    let prior = if refused then [ "E4"; "W1" ] else [ "E3" ] in
    check (list string) "alarm on second" prior (alarms_of parked);
    let snapshot = file_bytes (snapshot_path place) in
    write_file (snapshot_path place) (other_snapshot ());
    let stopped, _ = write place parked ~at:310.0 (remember owner) in
    (match stopped.state with
     | Stopped (Log_diverged _) -> ()
     | _ -> fail "the write should stop on the external change");
    write_file (snapshot_path place) snapshot;
    let same =
      match replace with
      | `Keep -> true
      | `Same_size ->
        let before = file_bytes path in
        let replacement =
          let row = { (last_commit parked) with working_state = Some "after other" } in
          initial ^ Yojson.Safe.to_string (Masc.Librarian_log_codec.to_json (Committed row)) ^ "\n"
        in
        check bool "replace only the stored working state" true
          (String.length before = String.length replacement && not (String.equal before replacement));
        write_file path replacement;
        false
      | `Earlier -> write_file path initial; false
      | `Broken -> write_file path (file_bytes path ^ "broken\n"); false
      | `Missing -> write_file path ""; false
    in
    let recovered, answer =
      Machine.adopt place stopped ~at:320.0 ~by:"operator-1"
        ~observed:(Digest.digest_of_bytes snapshot)
    in
    check string "adopt the same snapshot" "done" (act_text answer);
    check int "current journal decides the cursor"
      (if same || replace = `Same_size then next.reach.line else first_question.reach.line)
      (question place recovered).reach.line;
    check (list string) "only the exact predecessor can retain a verdict"
      (if same then prior else [ "W1" ]) (alarms_of recovered);
    let fresh = read recovered in
    (match replace with
     | `Keep | `Same_size ->
       check bool "unchanged input rows" true (fresh.reach = next.reach);
       check bool "same snapshot" true (fresh.basis = next.basis);
       check string "same content digest" next.id.back fresh.id.back;
       check bool "only a different working state changes the front" same
         (String.equal next.id.front fresh.id.front)
     | `Missing | `Broken | `Earlier -> ());
    check int "only current size facts" (if same && refused then 1 else 0)
      (List.length (Masc.Librarian_bottom.known recovered.bottom With_memory next.id));
    let asked, asking =
      match Machine.fiber_change ~before:stopped ~after:recovered with
      | Start ({ asked = Read (Read_range (Units _) as asked); _ } as asking) -> asked, asking
      | _ -> fail "adoption must start a new read of this fixture from its first part"
    in
    let calls id keys =
      let known = Masc.Librarian_bottom.known asking.bottom With_memory id in
      Masc.Librarian_bottom_laws.call_list Lane.equal_slot_key known keys
      |> List.map (fun (k : Lane.slot_key) -> k.id)
    in
    check (list string) "only a matching row can suppress a call"
      (if same && refused then [] else [ fast.id ]) (calls next.id asking.lane.value.slots);
    check (list string) "the regenerated question uses the adopted row"
      (if same && refused then [] else [ fast.id ]) (calls fresh.id asking.lane.value.slots);
    check (list string) "a changed window is a different key" [ fast.id ]
      (calls next.id [ { fast with window = fast.window + 1 } ]);
    if same && refused then (
      let chat_path = Chat.chat_path ~base_dir ~keeper_name:keeper_id in
      let body = file_bytes chat_path in
      (* The punctuation in the second message changes, leaving both
         byte boundaries and the adopted snapshot unchanged. *)
      write_file chat_path (String.map (function '!' -> '?' | c -> c) body);
      let revised = read recovered in
      check bool "the same byte range" true (revised.reach = fresh.reach);
      check string "the same memory" fresh.id.front revised.id.front;
      check bool "different message content" false (String.equal fresh.id.back revised.id.back);
      check (list string) "a new message cannot inherit a size fact" [ fast.id ]
        (calls revised.id asking.lane.value.slots));
    let committed = file_bytes path, file_bytes (snapshot_path place) in
    let another = Machine.Ticket.issue ~after:(Machine.Ticket.number asking.ask - 1) in
    let late ask =
      let result : Machine.ended =
        Read_ended { asked; result = answered next [ Add (stated owner) ] }
      in
      let held = Machine.decide place recovered ~at:321.0 (Ask_ended { ask; result }) in
      check (pair string string) "the new position is untouched" committed
        (file_bytes path, file_bytes (snapshot_path place));
      match Machine.fiber_change ~before:recovered ~after:held with
      | Keep -> ()
      | _ -> fail "a stale completion consumed the adopted read"
    in
    late (ticket second 2);
    late another
  in
  List.iter (exercise false) [ `Earlier; `Same_size; `Broken; `Missing; `Keep ];
  List.iter (exercise true) [ `Earlier; `Same_size; `Broken; `Missing; `Keep ]
;;

let test_adoption_after_room () =
  let place, room = making_room () in
  Fun.protect ~finally:(fun () ->
    Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
  @@ fun () ->
  let shown = room_question room in
  let last =
    Machine.decide place room ~at:330.0
      (room_ended (ticket room 3) (Room_not_answered { question = shown; slots = sized Input_too_large }))
  in
  check bool "last read was alone" true last.read_alone;
  check bool "the old room did not fit" true (List.mem "E5" (alarms_of last));
  let snapshot = file_bytes (snapshot_path place) in
  write_file (snapshot_path place) (other_snapshot ());
  let stopped, _ = write place last ~at:340.0 (remember port) in
  write_file (snapshot_path place) snapshot;
  write_file (log_path place) "";
  let resumed, answer =
    Machine.adopt place stopped ~at:350.0 ~by:"operator-1"
      ~observed:(Digest.digest_of_bytes snapshot)
  in
  check string "adopted" "done" (act_text answer);
  check (list string) "a fresh start retains neither W3 nor E5" [ "W1" ] (alarms_of resumed)
;;

let test_restart_clears_refusal () =
  let place, value = asking_place () in
  let question = question place value in
  let parked =
    Machine.decide place value ~at:300.0
      (ended value 1 (No_answer { question; slots = [ fast, Refused Unsized ] }))
  in
  replace_turn_log place ~id:other_log ~until:32;
  let kept, answer = restart place parked ~observed:turn_log in
  check string "wrong log" "not replaced" (act_text answer);
  check (list string) "the journal position did not change" [ "E4"; "W1" ] (alarms_of kept);
  let changed, answer = restart place kept ~observed:other_log in
  check string "confirmed cursor change" "done" (act_text answer);
  check (list string) "the next head carries no stale refusal" [ "W1" ] (alarms_of changed)
;;

let test_restart_on_another_turn_log () =
  let place, asking = asking_place () in
  let same, answer = restart place asking ~observed:turn_log in
  check string "the file reading stands in" "not replaced" (act_text answer);
  check string "changes nothing" (state_text asking) (state_text same);
  replace_turn_log place ~id:other_log ~until:32;
  let same, answer = restart place asking ~observed:turn_log in
  check string "an id the file does not name" "not replaced" (act_text answer);
  check string "leaves the ask out" "keep"
    (fiber_text (Machine.fiber_change ~before:asking ~after:same));
  let restarted, answer = restart place asking ~observed:other_log in
  check string "the id the file names" "done" (act_text answer);
  check string "asks again" "asking #2, holding: " (state_text restarted);
  check string "in place of the ask that was out" "cancel, then start #2"
    (fiber_text (Machine.fiber_change ~before:asking ~after:restarted));
  let line = last_commit restarted in
  check string "the line says what was passed" "skip: turn log a to b" (cause_text line.cause);
  check bool "names the new file" true (Turn_log.Log_id.equal line.turn_log other_log);
  check int "from its first line" 0 line.turn_log_offset;
  let (_ : Machine.t) =
    step "the answer about the new file's turn" place restarted
      (ended restarted 2 (answered (question place restarted) [ Add (stated owner) ]))
      ~state:("idle, holding: " ^ owner) ~fiber:"cancel"
  in
  let stopped_place = new_place () in
  let (_ : Machine.t), answer =
    restart stopped_place (booted stopped_place ~at:100.0) ~observed:other_log
  in
  check string "a stopped store" "the store is stopped: store unwritable" (act_text answer)
;;

let test_restart_after_a_repair () =
  let place, asking = asking_place () in
  let idle =
    step "the answer" place asking
      (ended asking 1 (answered (question place asking) []))
      ~state:"idle, holding: " ~fiber:"cancel"
  in
  let path = turns_path place in
  let original = file_bytes path in
  let cursor = Store.tail (open_store idle) in
  let log = file_bytes (log_path place) in
  let probe () =
    match Unread.interruption ~turns_path:path cursor with
    | Ok report -> report
    | Error _ -> fail "the cursor was lost"
  in
  let restore report observed expected =
    write_file path original;
    (match Unread.restart report ~observed with
     | Error refusal -> check bool "the stale diagnosis is refused" true (refusal = expected)
     | Ok _ -> fail "recording a hole after a repair duplicates reading");
    let _, answer = restart place idle ~observed:turn_log in
    check string "the restored position is healthy" "not replaced" (act_text answer);
    check string "no line appended" log (file_bytes (log_path place))
  in
  replace_turn_log place ~id:other_log;
  restore (probe ()) other_log No_restart;
  replace_turn_log place ~id:turn_log;
  restore (probe ()) turn_log Unavailable;
  write_file path (String.sub original 0 (String.length original - 1) ^ " ");
  restore (probe ()) turn_log No_restart
;;

(* A copy restored from before the turn: the same id, and the offset
   reading stands at is past its end. *)
let test_restart_where_the_position_is_lost () =
  let place, asking = asking_place () in
  let idle =
    step "the answer" place asking
      (ended asking 1 (answered (question place asking) [ Add (stated owner) ]))
      ~state:("idle, holding: " ^ owner) ~fiber:"cancel"
  in
  let offset = (last_commit idle).turn_log_offset in
  replace_turn_log place ~id:turn_log;
  let restarted, answer = restart place idle ~observed:turn_log in
  check string "the same id" "done" (act_text answer);
  check string "the line says where reading stood"
    (Printf.sprintf "skip: offset %d of a file of %d bytes" offset (length place))
    (cause_text (last_commit restarted).cause);
  check string "keeps Memory and finds nothing unread" ("idle, holding: " ^ owner)
    (state_text restarted)
;;

(* Equal offsets mean different things at EOF. A whole unit ends there,
   but a partly read unit must still have a complete line there. *)
let test_restart_cut_inside_a_unit () =
  let place, asking = asking_place () in
  let asked = question place asking in
  let line = asked.reach.line in
  let reach : Read_result.reach =
    { line
    ; within = Item { store = Chat; at = 0 }
    ; covered = mark 0
    ; turn_log_offset = line
    ; conversation = Goes_on
    }
  in
  let reading =
    step "only the first item" place asking
      (ended asking 1 (answered { asked with reach } []))
      ~state:"asking #2, holding: " ~fiber:"cancel, then start #2"
  in
  let tail = last_commit reading in
  let read tail = Unread.read ~turns_path:(turns_path place) ~until:To_end (Log.Committed tail) in
  (match read tail with
   | Ok { spans = [ { resume = Some { store = Chat; at = 0 }; _ } ]; _ } -> ()
   | _ -> fail "the retained line must resume after its item");
  Unix.truncate (turns_path place) line;
  let result = read tail in
  check bool "a partial read at the restored EOF is still unread" true (Unread.has_unread result);
  (match result with
   | Error (Fault (Position_lost { offset; length })) ->
     check (pair int int) "the exact cut" (line, line) (offset, length)
   | _ -> fail "the unit that must still be present has disappeared");
  Out_channel.with_open_gen [ Open_wronly; Open_append; Open_binary ] 0o600 (turns_path place)
    (fun channel -> Out_channel.output_string channel "partial");
  (match read tail with
   | Error (Fault (Position_lost { offset; length })) ->
     check (pair int int) "lost at the same boundary, locked length includes trailing bytes"
       (line, line + 7) (offset, length)
   | _ -> fail "a fragment is still not a complete unit");
  let restarted, answer = restart place reading ~observed:turn_log in
  check string "the lost unit is restartable" "done" (act_text answer);
  check string "records the observed length"
    (Printf.sprintf "skip: offset %d of a file of %d bytes" line (line + 7))
    (cause_text (last_commit restarted).cause)
;;

(* §9.2: a restart whose line does not reach the disk is refused, and the
   store stops as for any commit that appends no line. *)
let test_restart_that_appends_no_line () =
  let place, asking = asking_place () in
  replace_turn_log place ~id:other_log ~until:32;
  let named = Digest.digest_of_bytes (file_bytes (snapshot_path place)) in
  let other = other_snapshot () in
  write_file (snapshot_path place) other;
  let stop : Store.stop =
    Log_diverged { expected = named; observed = Digest.digest_of_bytes other }
  in
  let log = file_bytes (log_path place) in
  let stopped, answer = restart place asking ~observed:other_log in
  check string "is refused as the store stops" ("the store is stopped: " ^ stop_text stop)
    (act_text answer);
  check string "stops the store" ("stopped: " ^ stop_text stop) (state_text stopped);
  check string "appends no line" log (file_bytes (log_path place))
;;

(* §7.6 「비움」 and §7.4: an accepted restart forgets the refused widths and
   the head item's size facts. *)
let test_restart_forgets_widths_and_size_facts () =
  let place, value = asking_place () in
  let wider = { (question place value) with offered = { units = 4; head_items = 2 } } in
  let narrowed =
    Machine.decide place value ~at:300.0
      (ended value 1 (No_answer { question = wider; slots = sized Input_too_large }))
  in
  check string "a refusal of four units narrows" "2 units" (asked_text narrowed);
  check string "and is how the last ask ended" "lane, wider, none silent" (last_read_text narrowed);
  replace_turn_log place ~id:other_log ~until:32;
  let restarted, answer = restart place narrowed ~observed:other_log in
  check string "the restart" "done" (act_text answer);
  check string "reads from the first part again" (first_part ()) (asked_text restarted);
  check string "and forgets how the last ask ended" "none" (last_read_text restarted);
  let place, value = asking_place () in
  let alone =
    Machine.decide place value ~at:300.0
      (ended value 1 (No_answer { question = question place value; slots = sized Input_too_large }))
  in
  check int "the item's fact is held" 1 (facts_held alone With_memory);
  replace_turn_log place ~id:other_log ~until:32;
  let restarted, answer = restart place alone ~observed:other_log in
  check string "the restart at the bottom" "done" (act_text answer);
  check int "holds no fact" 0 (facts_held restarted With_memory + facts_held restarted Alone);
  check string "and reads the first part" (first_part ()) (asked_text restarted)
;;

(* A file that cannot be read now says nothing of the condition: the act is
   refused for that, and the ask that is out goes on. *)
let test_restart_on_an_unread_turn_log () =
  let place, asking = asking_place () in
  Sys.remove (turns_path place);
  Unix.mkdir (turns_path place) 0o700;
  let same, answer = restart place asking ~observed:other_log in
  check string "is refused as unread" "turn log unread" (act_text answer);
  check string "leaves the ask out" "keep"
    (fiber_text (Machine.fiber_change ~before:asking ~after:same))
;;

(* {1 Passing a line (§12.4)} *)

(* A line no reader decodes, written where the turn log ends. Gives the
   offset it starts at. *)
let bad_row = "not json"

let write_bad_line place =
  let offset = length place in
  Out_channel.with_open_gen [ Open_wronly; Open_append; Open_binary ] 0o600 (turns_path place)
    (fun channel -> Out_channel.output_string channel (bad_row ^ "\n"));
  offset
;;

let skip_line place value ~offset = Machine.skip_line place value ~at:400.0 ~offset

let test_recheck_line () =
  let module Q = Masc.Librarian_question_units in
  let exercise change expected =
    let place = started_place () in
    let bad = write_bad_line place in
    let after = length place in
    close_turn place ~from:0 ~until:32;
    let before = length place in
    let cursor = Store.tail (open_store (booted ~lane:(declared [ fast ]) place ~at:100.0)) in
    let path = turns_path place in
    let line =
      match Q.probe_line ~turns_path:path ~offset:bad cursor with
      | Ok line -> line
      | Error _ -> fail "no evidence for the faulted line"
    in
    change place path bad after;
    let outcome =
      match Q.confirm_line line with
      | Error Wrong_line -> "changed"
      | Error Read_failed -> "unavailable"
      | Error Writer_blocked -> "blocked"
      | Ok (Line_unreadable { offset; sha }, reach) ->
        check int "same start" bad offset;
        check int "same end" after reach.turn_log_offset;
        check string "same bytes" (hex (Digest.digest_of_bytes bad_row)) (hex sha);
        check bool "append only" true (before < length place);
        "confirmed"
      | Ok _ -> fail "unexpected hole"
    in
    check string "recheck" expected outcome
  in
  exercise (fun _ path bad _ -> Unix.truncate path bad) "changed";
  exercise (fun _ path _ after -> Unix.truncate path after) "changed";
  exercise
    (fun _ path bad _ ->
       Out_channel.with_open_gen [ Open_wronly; Open_binary ] 0o600 path (fun oc ->
           Out_channel.seek oc (Int64.of_int bad);
           Out_channel.output_string oc "new json"))
    "changed";
  exercise
    (fun place _ bad _ ->
       replace_turn_log place ~id:other_log;
       check int "same coordinate" bad (write_bad_line place);
       close_turn place ~from:0 ~until:32)
    "changed";
  exercise (fun _ path _ _ -> Sys.remove path; Unix.mkdir path 0o700) "unavailable";
  exercise (fun place _ _ _ -> close_turn place ~from:32 ~until:64) "confirmed"
;;

let test_fragment_cannot_shield_a_bad_line () =
  let module Q = Masc.Librarian_question_units in
  let place = started_place () in
  let bad = write_bad_line place in
  let second = write_bad_line place in
  let path = turns_path place in
  let cursor = Store.tail (open_store (booted ~lane:(declared [ fast ]) place ~at:100.0)) in
  let probe () = Q.probe_line ~turns_path:path ~offset:bad cursor in
  let line =
    match probe () with
    | Ok line -> line
    | Error _ -> fail "the second bad row stopped the writer first"
  in
  check bool "the first row could be passed" true (Result.is_ok (Q.confirm_line line));
  Unix.truncate path (second + String.length bad_row);
  (match probe () with
   | Error Writer_blocked -> ()
   | Ok _ | Error _ -> fail "only a fragment follows, so the writer stops on the first row");
  match Q.confirm_line line with
  | Error Wrong_line -> ()
  | Ok _ | Error _ -> fail "the original tail decision has become invalid"
;;

(* The line stands where a turn's [Opened] would be, and the turn's [Closed]
   names it. Reading stops on the line. The act passes it by its offset, and
   the turn is asked about without what the line said. *)
let test_skip_line_passes_the_line_reading_stops_on () =
  let place = started_place () in
  let bad = write_bad_line place in
  let (_ : int) =
    append place ~at_end:(length place)
      (Turn_log.Closed
         { turn = bad; at = 102.0; outcome = Completed; after = mark 64; unattributed = []; own = [] })
  in
  let asking = booted ~lane:(declared [ fast ]) place ~at:100.0 in
  let resting =
    step "the ask that met the line" place asking
      (ended asking 1 (Input_fault (Line_unreadable { offset = bad })))
      ~state:"resting, holding: " ~fiber:"cancel"
  in
  let same, answer = skip_line place resting ~offset:(bad + 1) in
  check string "an offset that is not the line's" "not the faulted line" (act_text answer);
  check string "leaves how the last ask ended"
    (Printf.sprintf "input fault: line at %d" bad)
    (last_read_text same);
  let passed, answer = skip_line place resting ~offset:bad in
  check string "the line's offset" "done" (act_text answer);
  check string "asks about the turn the line opened" "asking #2, holding: " (state_text passed);
  check string "and forgets how the last ask ended" "none" (last_read_text passed);
  let line = last_commit passed in
  check string "the line says which line was passed"
    (Printf.sprintf "skip: the line at %d, %s" bad (hex (Digest.digest_of_bytes bad_row)))
    (cause_text line.cause);
  check int "reading goes on just past it" (bad + String.length bad_row + 1) line.turn_log_offset;
  (match Unread.read ~turns_path:(turns_path place) ~until:To_end (Log.Committed line) with
   | Ok { spans = [ { source = Turn { opened = Opened_passed; unattributed; own; _ }; _ } ]; _ } ->
     check int "without the opening all chat is unattributed" 64 unattributed.chat.until;
     check int "the turn cannot claim chat" own.chat.until own.chat.from
   | _ -> fail "the passed opening was not replayed");
  let same, answer = skip_line place passed ~offset:bad in
  check string "a line reading stands past" "not the faulted line" (act_text answer);
  check string "leaves the ask out" "keep"
    (fiber_text (Machine.fiber_change ~before:passed ~after:same))
;;

(* A hole after the opening might have been a reset. Keep the metadata,
   suppress the split for both ranges and slices, including on replay. *)
let test_passed_gap_invalidates_the_baseline () =
  let place = started_place () in
  let turn =
    append place ~at_end:(length place)
      (Turn_log.Opened
         { at = 101.0
         ; turn_ref = Ids.Turn_ref.make ~trace_id:"trace-1" ~absolute_turn:7
         ; runtime = "glm-main"; task = No_task; stimuli = []; baseline = mark 32
         })
  in
  let bad = write_bad_line place in
  let own : Turn_log.slice = { bundle = Digest.digest_of_bytes "own"; skip = 0; take = 1 } in
  let prior = { own with bundle = Digest.digest_of_bytes "prior" } in
  let closed =
    append place ~at_end:(length place)
      (Turn_log.Closed
         { turn; at = 102.0; outcome = Completed; after = mark 64
         ; unattributed = [ prior ]; own = [ own ] })
  in
  let asking = booted ~lane:(declared [ fast ]) place ~at:100.0 in
  let passed, answer = skip_line place asking ~offset:bad in
  check string "passed only the gap" "done" (act_text answer);
  let tail = Store.tail (open_store passed) in
  match Unread.read ~turns_path:(turns_path place) ~until:To_end tail with
  | Ok { spans =
           [ { line; source = Turn { opened = Opened_read opened; unattributed; own = claimed; _ }; _ } ]
       ; stop = Log_end; _ } ->
    check int "only the closed row" closed line;
    check string "the opening is known" "glm-main" opened.runtime;
    check int "all chat is unattributed" 64 unattributed.chat.until;
    check int "the turn claims no chat" claimed.chat.until claimed.chat.from;
    (match unattributed.record, claimed.record with
     | Every_record { slices; _ }, Official_files _ ->
       check bool "each original slice once in order" true (slices = [ prior; own ])
     | _ -> fail "the baseline must not divide checkpoint content")
  | _ -> fail "the closed unit must survive the hole"
;;

(* The line is the last one, so the read of the tail that every append of
   the turn log starts with fails on it and the log grows no more. The act
   does not pass it: the writer keeps how the last ask ended, and E3 stays
   on. An [Opened] after the line does not tell that read where the next
   unit starts, so the read still meets the line. Once the turn's [Closed]
   is there the read ends before the line, and the line is passed. *)
let test_skip_line_does_not_pass_the_line_the_turn_log_stops_on () =
  let place = started_place () in
  let bad = write_bad_line place in
  let asking = booted ~lane:(declared [ fast ]) place ~at:100.0 in
  let resting =
    step "the ask that met the line" place asking
      (ended asking 1 (Input_fault (Line_unreadable { offset = bad })))
      ~state:"resting, holding: " ~fiber:"cancel"
  in
  let same, answer = skip_line place resting ~offset:bad in
  check string "the last line" "the turn log is stopped on the line" (act_text answer);
  check string "leaves the writer resting" "resting, holding: " (state_text same);
  check string "with how the last ask ended"
    (Printf.sprintf "input fault: line at %d" bad)
    (last_read_text same);
  check (list string) "and its alarm on" [ "E3" ] (alarms_of same);
  let turn =
    append place ~at_end:(length place)
      (Turn_log.Opened
         { at = 101.0
         ; turn_ref = Ids.Turn_ref.make ~trace_id:"trace-1" ~absolute_turn:7
         ; runtime = "glm-main"
         ; task = No_task
         ; stimuli = []
         ; baseline = mark 0
         })
  in
  let (_ : Machine.t), answer = skip_line place same ~offset:bad in
  check string "with a turn opened after it" "the turn log is stopped on the line"
    (act_text answer);
  let (_ : int) =
    append place ~at_end:(length place)
      (Turn_log.Closed
         { turn; at = 102.0; outcome = Completed; after = mark 64; unattributed = []; own = [] })
  in
  let passed, answer = skip_line place same ~offset:bad in
  check string "with that turn closed after it" "done" (act_text answer);
  check string "the fault is forgotten" "none" (last_read_text passed);
  check (list string) "the next head carries no stale line error" [ "W1" ] (alarms_of passed)
;;

(* The act passes nothing but the line reading stops on now: not a line
   behind a unit with items, not a line of another turn log, and nothing of
   a file that cannot be read or under a store that is stopped. *)
let test_skip_line_passes_no_other_line () =
  let place, asking = asking_place () in
  let bad = write_bad_line place in
  let same, answer = skip_line place asking ~offset:bad in
  check string "a unit with items comes first" "not the faulted line" (act_text answer);
  check string "leaves the ask out" "keep"
    (fiber_text (Machine.fiber_change ~before:asking ~after:same));
  replace_turn_log place ~id:other_log;
  let bad = write_bad_line place in
  let (_ : Machine.t), answer = skip_line place asking ~offset:bad in
  check string "another turn log is restarted, not passed" "not the faulted line"
    (act_text answer);
  Sys.remove (turns_path place);
  Unix.mkdir (turns_path place) 0o700;
  let (_ : Machine.t), answer = skip_line place asking ~offset:bad in
  check string "a file that cannot be read now" "turn log unread" (act_text answer);
  let stopped_place = new_place () in
  let (_ : Machine.t), answer =
    skip_line stopped_place (booted stopped_place ~at:100.0) ~offset:0
  in
  check string "a stopped store" "the store is stopped: store unwritable" (act_text answer)
;;

(* One source line and one ordinary line each fit, and their joined
   payload exceeds the limit. *)
let test_combined_growth () =
  let module Source = Masc.Keeper_memory_source_current in
  let module Render = Masc.Keeper_memory_os_render in
  let claim = String.make 180 'o' in
  let source : Source.t =
    { revision = 1; updated_at = 12.; trace_id = "bound"
    ; facts =
        [ { claim = String.make 180 's'; first_seen = 10.
          ; source =
              { path = "plan.txt"
              ; sha256 = Masc.Keeper_memory_file.(digest_to_wire (digest "v1"))
              }
          } ]
    ; invalidations = [] }
  in
  let source_lines = Source.budget_lines (Some source) in
  let source_bytes = String.length (String.concat "\n" source_lines) in
  let run read =
    let place, state =
      if read then asking_place () else
        let place = started_place () in
        place, booted place ~at:100.
    in
    Fun.protect ~finally:(fun () ->
      Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
    @@ fun () ->
    let path = Source.path_for_keepers_dir ~keepers_dir:place.memory_dir ~keeper_id in
    write_file path (Yojson.Safe.to_string (Source.to_json source));
    let commit () =
      if read then
        Machine.decide place state ~at:220.
          (ended state 1 (answered (question place state) [ Add (stated claim) ]))
      else
        let next, answer = write place state ~at:220. (remember ~category:Types.Fact claim) in
        check string "ordinary commit" "written as commit 1" (write_text answer);
        next
    in
    let after = Masc_test_deps.with_file_owned_values
        [ Env_config.KeeperMemoryOs.facts_max_bytes_env_key, "500" ] commit in
    let facts = (Store.memory (open_store after)).facts in
    let ordinary_bytes = String.length (Render.render_facts facts) in
    let total = ordinary_bytes + 1 + source_bytes in
    check bool "neither part triggers alone" true
      (ordinary_bytes < 500 && source_bytes < 500 && 500 < total);
    let growth (state : Machine.t) =
      match state.state with
      | Asking { asking = { asked = Room { molt_trigger = Some
          (Memory_growth_molt_requested { current_bytes; threshold_bytes }); _ }; _ }; _ } ->
        Some (current_bytes, threshold_bytes)
      | Asking _ | Idle _ | Resting _ | Refused_at_bottom _ | Stopped _ -> None
    in
    if read then
      check (option (pair int int)) "a read commit starts consolidation with the aggregate"
        (Some (total, 500)) (growth after)
    else (
      let held = Option.map (fun (g : Masc.Pending_molt_lattice.growth) ->
          g.current_bytes, g.threshold_bytes) after.pending_molt.growth in
      check (option (pair int int)) "direct commit latches aggregate growth" (Some (total, 500)) held;
      let activate () =
        Machine.decide place after ~at:221. (Declaration_changed (Some (declared [ fast ])))
      in
      check (option (pair int int)) "the same pair still qualifies" held (growth (activate ()));
      let oversized = Source.to_json
          { source with facts = List.map (fun (f : Source.fact) ->
            { f with first_seen = 1e18 }) source.facts } in
      let int_seen =
        match oversized with
        | `Assoc fields ->
          (match List.assoc "facts" fields with
           | `List [ `Assoc fact ] ->
             let fact = ("first_seen", `Int Int.max_int) :: List.remove_assoc "first_seen" fact in
             `Assoc (("facts", `List [ `Assoc fact ]) :: List.remove_assoc "facts" fields)
           | _ -> fail "missing source fact")
        | _ -> fail "missing source snapshot"
      in
      List.iter (fun raw ->
        write_file path raw;
        check (option (pair int int)) "source failure does not discharge pending work" held
          (growth (activate ()));
        check bool "invalid source is reported" true
          (Result.is_error (Source.read_budget_lines ~keepers_dir:place.memory_dir ~keeper_id)))
        [ "{"; Yojson.Safe.to_string int_seen; Yojson.Safe.to_string oversized ];
      Sys.remove path;
      let reduced = activate () in
      check bool "the source was removed before activation" true
        (growth reduced = None && Masc.Pending_molt_lattice.is_bottom reduced.pending_molt);
      let raw = Yojson.Safe.to_string oversized in
      write_file path raw;
      let next, receipt =
        Masc_test_deps.with_file_owned_values
          [ Env_config.KeeperMemoryOs.facts_max_bytes_env_key, "500" ] (fun () ->
            write place after ~at:222. (remember ~category:Types.Fact (String.make 520 'x')))
      in
      check string "a broken source cannot obscure a receipt" "written as commit 2"
        (write_text receipt);
      let ordinary = String.length (Render.render_facts (Store.memory (open_store next)).facts) in
      check (option int) "ordinary bytes alone establish growth" (Some ordinary)
        (Option.map (fun (g : Masc.Pending_molt_lattice.growth) -> g.current_bytes)
           next.pending_molt.growth);
      check string "the stored source is untouched" raw (Fs_compat.load_file path))
  in
  run false;
  run true
;;

let test_growth_expires_before_delivery () =
  let place, held = holding_port () in
  let bytes state =
    Masc.Keeper_memory_os_render.facts_payload_bytes
      ~ordinary_facts:(Store.memory (open_store state)).facts ~source_lines:[]
  in
  let current_bytes = bytes held in
  let ready = Machine.decide place held ~at:210.0 (Declaration_changed (Some (declared [ fast ]))) in
  let shrunk, _ =
    write place ready ~at:212.0 (Direct.Retract { id = Types.memory_id_of_claim port; reason = "moved" })
  in
  let threshold_bytes = bytes shrunk in
  check bool "the previous measurement would qualify" true (current_bytes > threshold_bytes);
  let growth =
    Masc.Pending_molt_lattice.of_trigger (Memory_growth_molt_requested { current_bytes; threshold_bytes })
  in
  let next = Machine.decide place shrunk ~at:213.0 (Molts_requested growth) in
  check string "a delayed growth request cannot ask about a shrunken store"
    "idle, holding: " (state_text next);
  check bool "the expired request left no pending work" true
    (Masc.Pending_molt_lattice.is_bottom next.pending_molt);
  let both =
    Masc.Pending_molt_lattice.latch growth (Compaction_epoch_advanced { epoch_id = 9 })
  in
  let next = Machine.decide place next ~at:214.0 (Molts_requested both) in
  check bool "the epoch still runs on a mixed wake" true
    (match next.state with
     | Asking
         { asking =
             { asked = Room { molt_trigger = Some (Compaction_epoch_advanced { epoch_id = 9 }); _ }
             ; _
             }
         ; _
         } -> true
     | _ -> false)
;;

let test_commit_through_mailbox_handover () =
  let module Batch = Masc.Pending_molt_lattice in
  let module Box = Batch.Mailbox in
  let place = started_place () in
  Fun.protect ~finally:(fun () ->
    Fs_compat.remove_tree place.memory_dir; Fs_compat.remove_tree place.turns_dir)
  @@ fun () ->
  Masc_test_deps.with_file_owned_values
    [ Env_config.KeeperMemoryOs.facts_max_bytes_env_key, "200" ] @@ fun () ->
  let held, _ =
    write place (booted place ~at:100.) ~at:201. (remember (String.make 240 'w')) in
  let growth = match Batch.triggers held.pending_molt with
    | [Memory_growth_molt_requested _ as request] -> request
    | _ -> fail "the committed growth must be pending" in
  let prior, initial = Box.create Batch.bottom in
  check bool "an empty writer needs no wake" false initial;
  let epoch = Masc.Librarian_lifecycle.Compaction_epoch_advanced { epoch_id = 7 } in
  check (option bool) "the first epoch wakes the writer" (Some true) (Box.send prior epoch);
  check (option bool) "the same epoch shares the wake" (Some false) (Box.send prior epoch);
  Box.seal prior ~pending:held.pending_molt;
  check (option bool) "the retired mailbox cannot accept work" None (Box.send prior growth);
  let successor, wake = Box.create (Box.carry prior) in
  check bool "the successor receives a wake" true wake;
  let taken = Box.take successor in
  check bool "one wake drains the mailbox" true (Batch.is_bottom (Box.take successor));
  let both = Batch.latch held.pending_molt epoch in
  check bool "growth from the writer and epoch from the mailbox" true (Batch.equal both taken);
  let boot = booted place ~at:202. in
  let newer = Masc.Librarian_lifecycle.Compaction_epoch_advanced { epoch_id = 3 } in
  check (option bool) "a later offer owns a separate wake" (Some true)
    (Box.send successor newer);
  let before = Machine.decide place boot ~at:203. (Molts_requested taken) in
  check bool "no request starts on an undeclared lane" true
    (match before.state with Idle _ -> true | _ -> false);
  check bool "the initial wake has no lane yet" true (Batch.equal both before.pending_molt);
  let declare = Machine.Declaration_changed (Some (declared [fast])) in
  let published = Machine.decide place before ~at:204. declare in
  (match published.state with
   | Asking { asking = { asked = Room { molt_trigger = Some actual; _ }; _ }; _ } ->
     check bool "the epoch names the consolidation" true (actual = epoch)
   | _ -> fail "the successor must start a room request");
  let interrupted phase =
    (Machine.interrupted phase ~before ~taken:Batch.bottom ~published Store.Store_unwritable).pending_molt
  in
  let restored = interrupted Before_follow in
  check bool "a pre-dispatch failure recovers both growth and epoch" true
    (Batch.equal both restored);
  let followed = interrupted Followed in
  check bool "a post-dispatch failure cannot replay the batch" true (Batch.is_bottom followed);
  Box.seal successor ~pending:followed;
  check bool "only the later offer survives dispatch and another seal" true
    (Batch.equal (Batch.latch Batch.bottom newer) (Box.carry successor));
  let recovered = Machine.decide place boot ~at:205. (Molts_requested restored) in
  let retried = Machine.decide place recovered ~at:206. declare in
  check bool "the recovered batch can launch" true
    (match Machine.fiber_change ~before:recovered ~after:retried with Start _ -> true | _ -> false)
;;

let test_growth_after_confirmed_read () =
  let place, reading = asking_place () in
  Fun.protect ~finally:(fun () ->
    Fs_compat.remove_tree place.memory_dir;
    Fs_compat.remove_tree place.turns_dir)
  @@ fun () ->
  Masc_test_deps.with_file_owned_values
    [ Env_config.KeeperMemoryOs.facts_max_bytes_env_key, "200" ]
  @@ fun () ->
  let log = log_path place in
  let snapshot = snapshot_path place in
  let contents () = file_bytes log, file_bytes snapshot in
  let initial = contents () in
  let answer state =
    let q = question place state in
    ended state state.last_ask (answered q [ Add (stated (String.make 220 'x')) ])
  in
  let old = answer reading in
  let alias = log ^ ".alias" in
  Unix.link log alias;
  let stopped =
    Fun.protect ~finally:(fun () -> Sys.remove alias)
      (fun () -> Machine.decide place reading ~at:210. old)
  in
  (match stopped.state with
   | Stopped Store_unwritable -> ()
   | _ -> fail "an unconfirmed append must stop this read");
  check bool "no growth notice for the failed attempt" true
    (Masc.Pending_molt_lattice.is_bottom stopped.pending_molt);
  check (pair string string) "this append did not land" initial (contents ());
  let _, adoption =
    Machine.adopt place stopped ~at:211. ~by:"operator"
      ~observed:(Digest.digest_of_bytes (snd initial))
  in
  (match adoption with
   | Not_done (Act_unavailable (Store_stopped Store_unwritable)) -> ()
   | _ -> fail "an unconfirmed append requires a new boot");
  let retry, resumed = resume place stopped ~at:212. in
  (match resumed with Done -> () | _ -> fail "resume failed");
  let held = Machine.decide place retry ~at:213. old in
  (match Machine.fiber_change ~before:retry ~after:held with
   | Keep -> ()
   | _ -> fail "an answer from before the stop replaced the new read");
  check (pair string string) "late answer left both files alone" initial (contents ());
  let next = Machine.decide place held ~at:214. (answer held) in
  let line = last_commit next in
  check int "one successful read" 1 line.seq;
  (match line.cause with
   | Read { question = committed; slot; _ } ->
     check bool "that line names the question that was asked" true
       (Masc.Librarian_question_id.equal committed question_id);
     check string "through the slot that answered" fast.id slot
   | _ -> fail "the confirmed append is not a read");
  check bool "the snapshot named by that read is visible" true
    (line.after = Digest.digest_of_bytes (file_bytes snapshot));
  let expected =
    Masc.Keeper_memory_os_render.facts_payload_bytes
      ~ordinary_facts:(Store.memory (open_store next)).facts ~source_lines:[]
  in
  check bool "the published facts exceed the threshold" true (expected > 200);
  match Machine.fiber_change ~before:held ~after:next with
  | Cancel_then_start { asked = Room { molt_trigger = Some
      (Memory_growth_molt_requested { current_bytes; threshold_bytes }); _ }; _ } ->
    check (pair int int) "only published growth launches the next job"
      (expected, 200) (current_bytes, threshold_bytes)
  | _ -> fail "expected a growth request after the confirmed read"
;;

let test_dispatch_after_read_growth () =
  let module Lattice = Masc.Pending_molt_lattice in
  let place, reading = asking_place () in
  let before = Machine.decide place reading ~at:211. (compaction_molt 12) in
  let published =
    Masc_test_deps.with_file_owned_values
      [ Env_config.KeeperMemoryOs.facts_max_bytes_env_key, "200" ] @@ fun () ->
    Machine.decide place before ~at:212.
      (ended before 1 (answered (question place before) [ Add (stated (String.make 220 'x')) ]))
  in
  (match Machine.fiber_change ~before ~after:published with
   | Cancel_then_start { asked = Room { molt_trigger = Some
         (Compaction_epoch_advanced { epoch_id = 12 }); _ }; _ } -> ()
   | _ -> fail "the read must replace its ticket with an epoch-labelled molt");
  let interrupt phase state =
    (Machine.interrupted phase ~before:state ~taken:Lattice.bottom ~published Store.Store_unwritable)
      .pending_molt
  in
  let restored = interrupt Before_follow before in
  check (option int) "the structural label remains" (Some 12) restored.compaction_epoch;
  check bool "the read's new growth is present too" true (Option.is_some restored.growth);
  check bool "a dispatched batch is spent" true (Lattice.is_bottom (interrupt Followed before));
  check bool "keeping the current ticket cannot resurrect a batch" true
    (Lattice.is_bottom (interrupt Before_follow published))
;;

let test_compaction_when_an_alone_read_loses_its_head () =
  let place = started_place () in
  let header = length place in
  close_turn place ~from:0 ~until:64;
  let first = booted ~lane:(declared [ fast ]) place ~at:100.0 in
  let offered = question place first in
  let pending = Machine.decide place first ~at:201.0 (compaction_molt 7) in
  Unix.truncate (turns_path place) header;
  let next =
    Machine.decide place pending ~at:202.0
      (ended pending 1 (No_answer { question = offered; slots = sized Input_too_large }))
  in
  match next.state with
  | Asking { asking =
      { ask; asked = Room { molt_trigger = Some (Compaction_epoch_advanced { epoch_id = 7 }); _ }; _ }
      ; _ } ->
    let idle = Machine.decide place next ~at:203.0 (room_ended ask (Room_failed Raised)) in
    check string "read queue drained" "idle, holding: " (state_text idle);
    check bool "no pending work" true (Masc.Pending_molt_lattice.is_bottom idle.pending_molt)
  | _ -> fail "an idle transition after the cut stranded a pending epoch"
;;

let test_compaction_during_a_parked_read () =
  let run why result =
    let place, first = asking_place () in
    let pending = Machine.decide place first ~at:201.0 (compaction_molt 5) in
    let pending = Machine.decide place pending ~at:202.0 (compaction_molt 7) in
    let molting =
      Machine.decide place pending ~at:203.0 (ended pending 1 (result (question place pending)))
    in
    let ticket =
      match molting.state with
      | Asking { asking =
          { ask
          ; asked = Room { molt_trigger = Some (Compaction_epoch_advanced { epoch_id = 7 })
                         ; category_filter = None; _ }
          ; _ }; _ } -> ask
      | _ -> failf "%s left a requested compaction stranded: %s" why (state_text molting)
    in
    check bool "the issued question owns all held reasons" true
      (Masc.Pending_molt_lattice.is_bottom molting.pending_molt);
    let reading =
      Machine.decide place molting ~at:204.0 (room_ended ticket (Room_failed Raised))
    in
    check string "the outstanding head gets one new read" "the item with Memory" (asked_of reading);
    let parked =
      Machine.decide place reading ~at:205.0 (ended reading 3 (result (question place reading)))
    in
    check string "no second consolidation without another request" "no ask out" (asked_of parked)
  in
  run "all slots sized" (fun question -> No_answer { question; slots = sized Output_over_reserve });
  run "busy" (fun question -> No_answer { question; slots = [ fast, Silent Busy ] });
  run "failed" (fun _ -> Ask_failed Raised)
;;

let test_fits_none_triggers_per_category_chunked_molt () =
  let place = started_place () in
  let v = booted place ~lane:(declared [ fast ]) ~at:100.0 in
  let add_fact v ~at ~category claim =
    fst
      (write place v ~at
         (Direct.Remember { claim; category; basis = Types.Observed Types.Transcript }))
  in
  let v = add_fact v ~at:101.0 ~category:Types.Constraint "keep WAL mode enabled" in
  let v = add_fact v ~at:102.0 ~category:Types.Fact "server port is 8935" in
  let v = add_fact v ~at:103.0 ~category:Types.Lesson "batch tool reads in parallel" in
  (* Trigger a full-memory structural molt *)
  let molting =
    Machine.decide place v ~at:200.0 (compaction_molt 1)
  in
  let ask_num, q =
    match molting.state with
    | Asking { asking = { ask; asked = Room { category_filter = None; _ }; _ }; _ } ->
      ask, room_question molting
    | _ -> fail "expected unchunked molt Asking state"
  in
  (* Full-memory molt hits Fits_none (every slot refused Input_too_large) ->
     machine must immediately fall back to per-category chunked molt! *)
  let chunk1 =
    Machine.decide place molting ~at:201.0
      (room_ended ask_num (Room_not_answered { question = q; slots = sized Input_too_large }))
  in
  let ask1 =
    match chunk1.state with
    | Asking { asking = { ask; asked = Room { category_filter = Some Types.Constraint; _ }; _ }; _ } ->
      ask
    | _ -> fail "expected first chunked molt for Constraint category"
  in
  let interrupted =
    Machine.interrupted Before_follow ~before:molting ~taken:Masc.Pending_molt_lattice.bottom
      ~published:chunk1 Store.Store_unwritable
  in
  check bool "a chunk transition cannot replay the issued full epoch" true
    (Masc.Pending_molt_lattice.is_bottom interrupted.pending_molt);
  check bool "remaining categories queued in pending_molt_categories" true
    (match chunk1.pending_molt_categories with
     | Some (Some (Masc.Librarian_lifecycle.Compaction_epoch_advanced { epoch_id = 1 }), [ Types.Fact; Types.Lesson ]) ->
       true
     | _ -> false);
  (* Answer chunk 1 -> automatically advances to chunk 2 (Fact) *)
  let chunk2 =
    Machine.decide place chunk1 ~at:202.0
      (room_ended ask1 (room_answered (room_question chunk1) []))
  in
  let ask2 =
    match chunk2.state with
    | Asking { asking = { ask; asked = Room { category_filter = Some Types.Fact; _ }; _ }; _ } ->
      ask
    | _ -> fail "expected second chunked molt for Fact category"
  in
  (* Even if chunk 2 ALSO hits Fits_none, it must NOT re-expand infinitely; it advances to chunk 3 (Lesson) *)
  let chunk3 =
    Machine.decide place chunk2 ~at:203.0
      (room_ended ask2
         (Room_not_answered { question = room_question chunk2; slots = sized Input_too_large }))
  in
  let ask3 =
    match chunk3.state with
    | Asking { asking = { ask; asked = Room { category_filter = Some Types.Lesson; _ }; _ }; _ } ->
      ask
    | _ -> fail "expected third chunked molt for Lesson category"
  in
  check bool "pending_molt_categories empty once final chunk dispatched" true
    (Option.is_none chunk3.pending_molt_categories);
  (* Answer chunk 3 -> returns cleanly to Idle (no spin, not trapped in Refused_at_bottom) *)
  let done_state =
    Machine.decide place chunk3 ~at:204.0
      (room_ended ask3 (room_answered (room_question chunk3) []))
  in
  match done_state.state with
  | Idle _ -> ()
  | _ -> failf "expected Idle after draining all chunked molt categories, got %s" (state_text done_state)
;;

let check_redaction ~external_config =
  let base_path = Filename.temp_dir "lib-machine-sec-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let keepers_dir =
    Filename.concat
      (Filename.concat (Common.masc_dir_from_base_path ~base_path) "config")
      "keepers"
  in
  Fs_compat.mkdir_p keepers_dir;
  let redaction_dir =
    Filename.concat (Filename.concat (Common.masc_dir_from_base_path ~base_path) "ssh") "redaction"
  in
  Fs_compat.mkdir_p redaction_dir;
  let opaque_secret = "OPAQUE_LIBRARIAN_TOKEN_77889900" in
  ignore
    (Fs_compat.save_file_atomic
       (Filename.concat redaction_dir (keeper_id ^ ".token"))
       opaque_secret
     : (unit, string) result);
  let place : Machine.place =
    { memory_dir = (if external_config then Filename.concat base_path "external-config" else keepers_dir)
    ; turns_dir = Filename.concat (Common.masc_dir_from_base_path ~base_path) "turns"
    ; keeper_id
    }
  in
  Fs_compat.mkdir_p place.memory_dir;
  Fs_compat.mkdir_p place.turns_dir;
  let (_ : int) =
    append place ~at_end:0 (Turn_log.Log_started { id = turn_log; at = 50.0; mark = mark 0 })
  in
  let v = booted place ~lane:(declared [ fast ]) ~at:100.0 in
  let v =
    fst
      (write place v ~at:101.0
         (Direct.Remember
            { claim = "deploy credential noted"
            ; category = Types.Fact
            ; basis = Types.Observed Types.Transcript
            }))
  in
  let molting =
    Machine.decide place v ~at:110.0 (compaction_molt 1)
  in
  let ask_num =
    match molting.state with
    | Asking { asking = { ask; _ }; _ } -> ask
    | _ -> fail "expected Asking for molt"
  in
  let q = room_question molting in
  let promo_op =
    Answer.Promote_to_world
      { refs = [ "m1" ]
      ; scope = "workspace"
      ; claim = "shared config uses " ^ opaque_secret
      ; category = Types.Validated_approach
      ; facets = [ "ops" ]
      }
  in
  let after_promo =
    Machine.decide place molting ~at:111.0 (room_ended ask_num (room_answered q [ promo_op ]))
  in
  let store_after =
    match after_promo.state with
    | Idle { store; _ } -> store
    | _ -> failf "expected Idle after promotion molt, got %s" (state_text after_promo)
  in
  (match Store.last_promotions store_after with
   | Some (_seq, [ promo ]) ->
     check bool "opaque per-keeper secret stripped from Promote_to_world claim" false
       (String_util.contains_substring promo.claim opaque_secret);
     check bool "[REDACTED] marker present in Promote_to_world claim" true
       (String_util.contains_substring promo.claim "[REDACTED]")
   | Some (_, promos) -> failf "expected 1 promotion, got %d" (List.length promos)
   | None -> fail "expected committed promotion with redacted opaque secret")
;;

let test_redaction () =
  check_redaction ~external_config:false;
  check_redaction ~external_config:true
;;

let test_pending_molt_categories_reset () =
  let p2 = started_place () in
  let v2 = booted p2 ~lane:(declared [ fast ]) ~at:100.0 in
  let add_f v ~at ~category claim =
    fst
      (write p2 v ~at
         (Direct.Remember { claim; category; basis = Types.Observed Types.Transcript }))
  in
  let v2 = add_f v2 ~at:101.0 ~category:Types.Constraint "rule-a" in
  let v2 = add_f v2 ~at:102.0 ~category:Types.Fact "fact-b" in
  let v2 = add_f v2 ~at:103.0 ~category:Types.Lesson "lesson-c" in
  let m2 = Machine.decide p2 v2 ~at:200.0 (compaction_molt 1) in
  let ask_m2 =
    match m2.state with
    | Asking { asking = { ask; _ }; _ } -> ask
    | _ -> fail "expected Asking"
  in
  let chunked =
    Machine.decide p2 m2 ~at:201.0
      (room_ended ask_m2
         (Room_not_answered { question = room_question m2; slots = sized Input_too_large }))
  in
  check bool "chunked molt populated pending_molt_categories" true
    (Option.is_some chunked.pending_molt_categories);
  (* (a) Pause via Declaration_changed None (Idle) then start a fresh full molt ->
         start_molt must clear stale pending_molt_categories! *)
  let ask_c1 =
    match chunked.state with
    | Asking { asking = { ask; _ }; _ } -> ask
    | _ -> fail "expected chunked Asking"
  in
  let paused = Machine.decide p2 chunked ~at:202.0 (Declaration_changed None) in
  let paused_idle =
    Machine.decide p2 paused ~at:203.0
      (room_ended ask_c1 (room_answered (room_question chunked) []))
  in
  let resumed_lane =
    Machine.decide p2 paused_idle ~at:204.0 (Declaration_changed (Some (declared [ fast ])))
  in
  (* Note: resuming lane while pending_molt_categories was present starts next chunk or
     a fresh start_molt from Stopped/Idle clears it. Test Stopped + adopt explicitly: *)
  let _ = resumed_lane in
  let diverged =
    Machine.decide p2 chunked ~at:205.0
      (room_ended ask_c1
         (Room_memory_diverged
            { expected = Digest.digest_of_bytes (file_bytes (snapshot_path p2))
            ; observed = Digest.digest_of_bytes (other_snapshot ())
            }))
  in
  check bool "Stopped transition clears pending_molt_categories" true
    (Option.is_none diverged.pending_molt_categories);
  (* Also verify start_molt clears pending_molt_categories directly when Idle with a stale queue *)
  let stale_idle =
    { paused_idle with
      lane = Some (declared [ fast ])
    ; pending_molt_categories = Some (None, [ Types.Lesson ])
    }
  in
  let fresh_molt =
    Machine.decide p2 stale_idle ~at:206.0 (compaction_molt 2)
  in
  check bool "start_molt clears stale pending_molt_categories" true
    (Option.is_none fresh_molt.pending_molt_categories);
  (* Also verify adopt clears any pending_molt_categories on Stopped *)
  let stale_stopped =
    { diverged with pending_molt_categories = Some (None, [ Types.Lesson ]) }
  in
  let adopted, adopt_act =
    Machine.adopt p2 stale_stopped ~at:207.0 ~by:"op-1"
      ~observed:(Digest.digest_of_bytes (file_bytes (snapshot_path p2)))
  in
  (match adopt_act with
   | Machine.Done -> ()
   | Machine.Not_done _ -> fail "expected adopt to succeed");
  check bool "adopt clears stale pending_molt_categories" true
    (Option.is_none adopted.pending_molt_categories)
;;

let () =
  run "librarian_machine"
    [ "boot", [ test_case "opens or stops, and asks" `Quick test_boot ]
    ; ( "chunked molt"
      , [ test_case "growth after a confirmed read and a new ticket" `Quick test_growth_after_confirmed_read
        ; test_case "aggregate growth on direct and read commits" `Quick test_combined_growth
        ; test_case "growth expires before delivery" `Quick test_growth_expires_before_delivery
        ; test_case "commit through mailbox handover" `Quick test_commit_through_mailbox_handover
        ; test_case "dispatch after a growing read" `Quick test_dispatch_after_read_growth
        ; test_case "compaction after a cut" `Quick test_compaction_when_an_alone_read_loses_its_head
        ; test_case "compaction during a parked read" `Quick test_compaction_during_a_parked_read
        ; test_case "Fits_none falls back to per-category chunked molt without looping" `Quick
            test_fits_none_triggers_per_category_chunked_molt
        ; test_case "workspace redaction with local and external config" `Quick test_redaction
        ; test_case "pending categories reset" `Quick test_pending_molt_categories_reset
        ] )
    ; ( "table"
      , [ test_case "the first item precedes a fault across scan windows" `Quick
            test_first_item_before_gap
        ; test_case "a question stops at a history clear" `Quick test_a_question_stops_at_a_clear
        ; test_case "idle, a closed turn" `Quick test_idle_turn_closed
        ; test_case "idle, the pulse" `Quick test_idle_pulse
        ; test_case "idle, a same-length replacement" `Quick test_idle_pulse_after_equal_length_replacement
        ; test_case "idle, lost turn file" `Quick test_idle_pulse_lost_file
        ; test_case "idle, a new declaration" `Quick test_idle_declaration_changed
        ; test_case "asking, a closed turn and the pulse" `Quick test_asking_turn_closed_and_pulse
        ; test_case "asking, another question side" `Quick
            test_asking_declaration_with_another_question
        ; test_case "asking, other slots" `Quick test_asking_declaration_with_other_slots
        ; test_case "resting, a closed turn" `Quick test_resting_turn_closed
        ; test_case "resting, the pulse" `Quick test_resting_pulse
        ; test_case "resting, a new declaration" `Quick test_resting_declaration_changed
        ; test_case "resting, the same value with a new resolution" `Quick
            test_resting_same_value_new_resolution
        ; test_case "stopped" `Quick test_stopped
        ; test_case "check the issued result before admitting it" `Quick test_checks_the_current_result
        ; test_case "ask identity after number reuse" `Quick test_ask_identity
        ; test_case "late answers" `Quick test_late_answers
        ] )
    ; ( "result"
      , [ test_case "an answer" `Quick test_an_answer
        ; test_case "snapshot refusal after a read" `Quick test_refused_snapshot_after_commit
        ; test_case "nothing to ask" `Quick test_nothing_to_ask
        ; test_case "repeated empty while unread" `Quick test_repeated_empty_while_unread
        ; test_case "empty results across cuts" `Quick test_empty_results_across_cuts
        ; test_case "no answer" `Quick test_no_answer
        ; test_case "a refusal narrows" `Quick test_a_refusal_narrows
        ; test_case "a backlog is read in parts" `Quick test_a_backlog_is_read_in_parts
        ; test_case "nothing readable" `Quick test_nothing_readable
        ; test_case "a span unknown" `Quick test_span_unknown
        ; test_case "Memory diverged" `Quick test_memory_diverged
        ; test_case "a snapshot fault" `Quick test_snapshot_fault
        ; test_case "an input fault" `Quick test_input_fault
        ; test_case "a failed ask" `Quick test_ask_failed
        ; test_case "an answer from before reading moved" `Quick
            test_an_answer_from_before_reading_moved
        ] )
    ; ( "bottom"
      , [ test_case "the item with Memory gives way to the item alone" `Quick
            test_the_item_with_memory_gives_way_to_the_item_alone
        ; test_case "an item that fits no slot alone is skipped" `Quick
            test_an_item_that_fits_no_slot_alone_is_skipped
        ; test_case "the item alone keeps the working state" `Quick
            test_the_item_alone_keeps_the_working_state
        ; test_case "a bottom sized otherwise waits for an event" `Quick
            test_a_bottom_sized_otherwise_waits_for_an_event
        ; test_case "resume at the bottom forgets the facts" `Quick
            test_resume_at_the_bottom_forgets_the_facts
        ; test_case "a verdict on another Memory asks again" `Quick
            test_a_verdict_on_another_memory_asks_again
        ; test_case "a slot without a size keeps the writer above" `Quick
            test_a_slot_without_a_size_keeps_the_writer_above
        ] )
    ; ( "making room"
      , [ test_case "an answer that changes something" `Quick test_making_room
        ; test_case "follows the item it was asked under" `Quick test_making_room_follows_the_item
        ] )
    ; ( "row"
      , [ test_case "starts empty and keeps each failure" `Quick
            test_the_row_starts_empty_and_keeps_each_failure
        ; test_case "a one-item rest says whether a slot was silent" `Quick
            test_a_one_item_rest_says_whether_a_slot_was_silent
        ; test_case "an item every slot sized is not the refusal E4 reads" `Quick
            test_an_item_every_slot_sized_is_not_the_refusal_e4_reads
        ; test_case "chunks require current refusal evidence" `Quick test_chunks_use_current_snapshot
        ; test_case "E5 needs all original slots" `Quick test_room_requires_all_original_slots
        ; test_case "slots changing during a walk" `Quick test_changed_slots_during_walk
        ; test_case "only issued slots can speak" `Quick test_only_issued_slots_can_speak
        ; test_case "adoption after room" `Quick test_adoption_after_room
        ; test_case "adoption history" `Quick test_adoption_history
        ; test_case "restart clears refusal" `Quick test_restart_clears_refusal
        ; test_case "E4 requires exactly one vote per current slot" `Quick
            test_e4_requires_one_vote_from_every_current_slot
        ; test_case "E4 with one replay and one new vote" `Quick test_e4_with_a_replayed_size
        ; test_case "E4 on the lane judged at completion" `Quick test_e4_reads_the_judged_lane
        ; test_case "E4 ends on an unrelated completion" `Quick test_e4_ends_on_an_unrelated_completion
        ; test_case "missing solo item checks identity before physical width" `Quick
            test_missing_solo_callback
        ; test_case "a spurious item-alone result cannot skip" `Quick test_spurious_alone_cannot_skip
        ; test_case "one-item and sparse ranges" `Quick test_no_answer_shape
        ; test_case "E4 stands while the pulse asks the item again" `Quick
            test_e4_stands_while_the_pulse_asks_the_item_again
        ; test_case "a slot not admitted is a silent slot" `Quick
            test_a_slot_not_admitted_is_a_silent_slot
        ; test_case "an item read alone and a room that fits no slot" `Quick
            test_an_item_read_alone_and_a_room_that_fits_no_slot
        ; test_case "each room end is kept" `Quick test_each_room_end_is_kept
        ] )
    ; ( "write"
      , [ test_case "when idle" `Quick test_write_when_idle
        ; test_case "while asking" `Quick test_write_while_asking
        ; test_case "repeated removals during one ask" `Quick test_removed_and_restored_while_asking
        ; test_case "when stopped" `Quick test_write_when_stopped
        ; test_case "an attempted append is distinct from a stopped store" `Quick
            test_append_failure_is_distinct_from_a_stopped_store
        ] )
    ; ( "operator"
      , [ test_case "resume" `Quick test_resume
        ; test_case "resume keeps the lane and the last number" `Quick
            test_resume_keeps_the_lane_and_the_last_number
        ; test_case "adopt after confirmation fails" `Quick
            test_adopt_needs_recovery_after_failed_confirmation
        ; test_case "adopt" `Quick test_adopt
        ; test_case "repaired, damaged or lost after stop" `Quick test_adopt_observes_the_tail_again
        ; test_case "adopt is not the way out of every stop" `Quick
            test_adopt_is_not_the_way_out_of_every_stop
        ; test_case "a repair before restart" `Quick test_restart_after_a_repair
        ; test_case "restart on another turn log" `Quick test_restart_on_another_turn_log
        ; test_case "restart where the position is lost" `Quick
            test_restart_where_the_position_is_lost
        ; test_case "restart when a partial unit is cut exactly at its first byte" `Quick
            test_restart_cut_inside_a_unit
        ; test_case "a restart that appends no line" `Quick test_restart_that_appends_no_line
        ; test_case "a restart forgets widths and size facts" `Quick
            test_restart_forgets_widths_and_size_facts
        ; test_case "a restart on an unread turn log" `Quick test_restart_on_an_unread_turn_log
        ; test_case "a skip of the line reading stops on" `Quick
            test_skip_line_passes_the_line_reading_stops_on
        ; test_case "a passed gap invalidates the baseline but retains the opened metadata"
            `Quick test_passed_gap_invalidates_the_baseline
        ; test_case "a skip of the line the turn log stops on" `Quick
            test_skip_line_does_not_pass_the_line_the_turn_log_stops_on
        ; test_case "a changed line cannot be passed" `Quick test_recheck_line
        ; test_case "a fragment cannot shield a bad line" `Quick
            test_fragment_cannot_shield_a_bad_line
        ; test_case "a skip of any other line" `Quick test_skip_line_passes_no_other_line
        ] )
    ]
;;
