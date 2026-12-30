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
          }
      ; slots = cli
      ; unadmitted
      }
  ; resolved
  }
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
        ; shared = []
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

(* {1 Making room (§7.4)} *)

let room_question (value : Machine.t) : Masc.Librarian_room_result.question =
  let store = open_store value in
  { id = question_id
  ; memory =
      List.mapi
        (fun index fact -> Printf.sprintf "m%d" (index + 1), Types.memory_id fact)
        (Store.memory store).facts
  ; shared = []
  ; shown_memory = None
  ; basis = Log.snapshot_after (Store.tail store)
  ; trace =
      (match value.state with
       | Asking { asking = { asked = Room issued; _ }; _ } -> issued.trace
       | _ -> fail "expected a room ask")
  }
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

(* {1 Direct writes} *)

(* An open store that holds [port]. *)
let holding_port () =
  let place = started_place () in
  let value, answer = write place (booted place ~at:100.0) ~at:201.0 (remember port) in
  check string "the fixture's write" "written as commit 1" (write_text answer);
  place, value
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

let restart place value ~observed = Machine.restart_reading place value ~at:400.0 ~observed
