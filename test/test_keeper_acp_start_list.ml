(** The list a fresh ACP session starts from ({!Keeper_acp_start_list}). The
    handoff list numbers its own messages, so a read end taken in the history
    reaches it by turn. *)

open Alcotest
open Masc
module Start_list = Keeper_acp_start_list
module Store = Keeper_canonical_turn_store
module Types = Agent_core.Types

let keeper_id = "acp-start-list"

let said ?origin ?(turn = []) role text =
  let metadata =
    List.map (fun turn -> Store.canonical_turn_id_metadata_key, `String turn) turn
  in
  Types.make_message ?origin ~metadata ~role [ Types.Text text ]
;;

(* A turn as the history holds it: its input, a tool round and its answer,
   three atoms. Its row has the input and the answer, two atoms. *)
let history_turn turn =
  let id = "call-" ^ turn in
  [ said ~turn:[ turn ] Types.User ("ask " ^ turn)
  ; Types.make_message
      ~role:Types.Assistant
      [ Types.ToolUse { id; name = "read_file"; input = `Assoc [] } ]
  ; Types.make_message
      ~tool_call_id:id
      ~role:Types.Tool
      [ Types.ToolResult
          { tool_use_id = id
          ; content = "ok"
          ; outcome = Types.Tool_succeeded
          ; json = None
          ; content_blocks = None
          }
      ]
  ; said Types.Assistant ("answer " ^ turn)
  ]
;;

let commit_row ~keepers_dir turn =
  match
    Store.commit_turn
      ~keepers_dir
      ~keeper_id
      ~turn_id:(Ids.Turn_id.of_string turn)
      ~runtime_kind:Store.Acp_cli
      ~runtime_id:"acp-fixture"
      ~user_input:("ask " ^ turn)
      ~input_speaker:None
      ~tool_calls_json:(`List [])
      ~assistant_output:("answer " ^ turn)
      ~usage_json:(`Assoc [])
      ~created_at:1.0
      ()
  with
  | Ok (_ : Store.canonical_turn) -> ()
  | Error error -> fail (Store.store_error_to_string error)
;;

let with_rows turns f =
  let dir = Filename.temp_dir "masc-acp-start-list-" "" |> Unix.realpath in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree dir)
    (fun () ->
       List.iter (commit_row ~keepers_dir:dir) turns;
       f dir)
;;

let turns = [ "t#1"; "t#2"; "t#3"; "t#4" ]
let history = List.concat_map history_turn turns

let handoff_of = function
  | Start_list.From_handoff handoff -> handoff
  | Start_list.From_turn _ -> fail "the store holds rows, so the start sends the handoff list"
;;

let start ?(initial = history) ~keepers_dir messages =
  Start_list.load
    ~keepers_dir
    ~keeper_id
    ~prefer_handoff:true
    ~history_front:Keeper_turn_history.starts_whole
    ~initial
    messages
;;

let read_end_at ?(history = history) handoff end_atom =
  match
    Start_list.read_end ~history handoff (Keeper_turn_continuity.Covered { end_atom; working_state = Some "state" })
  with
  | Keeper_turn_continuity.Covered { end_atom; working_state = Some "state" } -> end_atom
  | Keeper_turn_continuity.Covered { working_state = None | Some _; _ } | Keeper_turn_continuity.No_read_end ->
    fail "a read end keeps its working state"
;;

let texts messages =
  List.concat_map
    (fun (message : Types.message) ->
       List.filter_map
         (function
           | Types.Text text -> Some text
           | _ -> None)
         message.content)
    messages
;;

let test_the_range_opens_after_the_last_turn_read () =
  with_rows turns
  @@ fun keepers_dir ->
  let handoff = handoff_of (start ~keepers_dir history) in
  List.iter
    (fun (what, end_atom, expected) -> check int what expected (read_end_at handoff end_atom))
    [ "nothing of the list was read", 0, 0
    ; "the first turn was read", 3, 2
    ; "only the third turn's input was read, so all of it goes", 7, 4
    ; "every turn but the last was read", 9, 6
    ; "every turn was read", 12, 8
    ];
  check int "the history names none of the rows, so all of them go" 0
    (read_end_at ~history:(history_turn "u#1") handoff 3);
  match Start_list.read_end ~history handoff Keeper_turn_continuity.No_read_end with
  | Keeper_turn_continuity.No_read_end -> ()
  | Keeper_turn_continuity.Covered _ -> fail "a start with no read end got one"
;;

let test_the_list_keeps_system_context_and_nudges () =
  with_rows turns
  @@ fun keepers_dir ->
  let carrier = said ~origin:Types.System_context Types.System "world state" in
  let old_carrier = said ~origin:Types.Historical_system_context Types.System "an older world state" in
  let initial = (carrier :: history) @ [ old_carrier ] in
  let start = start ~initial ~keepers_dir (initial @ [ said Types.User "nudge" ]) in
  check (list string) "this turn's context, the rows, then what the hooks appended"
    [ "world state"
    ; "ask t#1"; "answer t#1"; "ask t#2"; "answer t#2"
    ; "ask t#3"; "answer t#3"; "ask t#4"; "answer t#4"
    ; "nudge"
    ]
    (texts (Start_list.messages start));
  check int "with every turn read, the range opens on the nudge" 8
    (read_end_at ~history:initial (handoff_of start) 12)
;;

let test_other_starts_send_the_turns_list () =
  let sends_the_turns_list what start =
    match start with
    | Start_list.From_turn messages -> check (list string) what (texts history) (texts messages)
    | Start_list.From_handoff _ -> fail (what ^ ": sent the handoff list")
  in
  with_rows [] (fun keepers_dir ->
    sends_the_turns_list "an empty store" (start ~keepers_dir history));
  with_rows turns (fun keepers_dir ->
    sends_the_turns_list "no rollover or refusal before the start"
      (Start_list.load
         ~keepers_dir
         ~keeper_id
         ~prefer_handoff:false
         ~history_front:Keeper_turn_history.starts_whole
         ~initial:history
         history))
;;

(* The turn holds only its history's last turn, and none of the stored turns:
   the history has the first of them, the second ran after its last save.
   Only the whole history tells the two apart. *)
let test_a_tail_takes_the_stored_turns_the_whole_history_lacks () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect ~finally:Fs_compat.clear_fs
  @@ fun () ->
  with_rows [ "t#1"; "t#5" ]
  @@ fun keepers_dir ->
  let session_id = "acp-start-list-trace" in
  let session_dir = Filename.concat keepers_dir session_id in
  Closed_turns_fixture.save ~keeper_name:keeper_id ~session_dir ~session_id history
    [ 4; 8; 12; 16 ];
  match
    Keeper_checkpoint_store.load_agent_core_tail_for_save ~keeper_name:keeper_id ~session_dir
      ~session_id ~from:12
  with
  | Error error -> fail (Keeper_checkpoint_store.checkpoint_load_error_to_string error)
  | Ok tail ->
    let turn_history = Keeper_turn_history.Tail tail in
    let messages = (Keeper_turn_history.checkpoint turn_history).messages in
    check (list string) "the turn's list" [ "ask t#4"; "answer t#4" ] (texts messages);
    let start =
      Start_list.load
        ~keepers_dir
        ~keeper_id
        ~prefer_handoff:false
        ~history_front:(Keeper_turn_history.front ~session_dir turn_history)
        ~initial:messages
        messages
    in
    check (list string) "the start adds the stored turn no message of the history holds"
      [ "ask t#4"; "answer t#4"; "ask t#5"; "answer t#5" ]
      (texts (Start_list.messages start))
;;

(* Larger than one message that Antigravity keeps whole. *)
let long_history =
  List.init 360 (fun index ->
    said
      (if index mod 2 = 0 then Types.User else Types.Assistant)
      (Printf.sprintf "message %d %s" index (String.make 1_000 'x')))
;;

(* The ledger keeps the agent's count for the range it was sent. A start that
   was cut again after the first choice sends the shorter one. *)
let test_the_ledger_gets_the_range_that_was_sent () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect ~finally:Fs_compat.clear_fs
  @@ fun () ->
  with_rows []
  @@ fun dir ->
  let runtime_id = "acp-start-list.agy" in
  let (_ : Keeper_client_tool_outbox.snapshot), carrier =
    Keeper_client_tool_outbox.run_carrier ~base_path:dir ~keeper_name:keeper_id
      ~artifact_reader_available:false ~viewer:Unowned_only ~read_media:None
    |> Keeper_client_tool_outbox.run_carrier_load
    |> Result.fold ~ok:Fun.id ~error:(fun message -> fail message)
  in
  let turn : Keeper_acp_start_range.turn =
    { keeper_name = keeper_id
    ; keepers_dir = dir
    ; base_path = dir
    ; runtime_id
    ; driver = Runtime_acp_driver.Antigravity
    ; input_source = Keeper_request_source.Keeper_history { trace_id = keeper_id }
    ; input_limit =
        Result.get_ok
          (Agent_core.Llm_provider.Input_budget.of_agent_window
             ~model_id:runtime_id
             ~max_context_tokens:400_000)
    ; initial_messages = long_history
    ; prepared =
        { messages = long_history
        ; system_prompt = "System prompt."
        ; start_context = ""
        ; composed_context = None
        ; turn_observation = None
        ; tools = []
        ; reasoning_effort = None
        }
    ; goal = "go on"
    ; carrier
    ; history_front = Keeper_turn_history.starts_whole
    ; turn_start = Keeper_carried_front.Turn_boundary { end_atom = 0 }
    ; carried_front_seed = None
    ; librarian_front = None
    ; argument_source = None
    ; capacity_bytes = Keeper_acp_compaction.unbounded_start_capacity_bytes
    ; unbounded_capacity_bytes = Keeper_acp_compaction.unbounded_start_capacity_bytes
    ; project_source = Result.ok
    ; on_window = None
    ; on_front = None
    }
  in
  let chosen =
    match Keeper_acp_start_range.choose turn ~prefer_handoff:false with
    | Ok chosen -> chosen
    | Error error -> fail (Agent_core.Error.to_string error)
  in
  check int "the window takes the whole history" (List.length long_history)
    (List.length (Keeper_acp_start_range.messages chosen));
  match
    Keeper_acp_start_range.open_with turn
      ~reduce_previous:(fun () -> false)
      ~use_meta_append:true
      chosen
  with
  | Error (Keeper_acp_start_fit.Over _) -> fail "no range fitted one message"
  | Error (Keeper_acp_start_fit.Failed error) -> fail (Agent_core.Error.to_string error)
  | Ok { on_ledger = None; message = _ } -> fail "a range of the history has a place in it"
  | Ok { on_ledger = Some { place; openings = _ }; message } ->
    let sent = texts message.messages in
    check bool "the message carries less than the window took" true
      (List.length sent < List.length long_history);
    check (list string) "the ledger's place is where the sent range starts"
      (texts (List.drop place.message long_history))
      sent
;;

let () =
  run
    "keeper_acp_start_list"
    [ ( "handoff list"
      , [ test_case "the range opens after the last turn read" `Quick
            test_the_range_opens_after_the_last_turn_read
        ; test_case "it keeps System context and nudges" `Quick
            test_the_list_keeps_system_context_and_nudges
        ; test_case "other starts send the turn's list" `Quick
            test_other_starts_send_the_turns_list
        ; test_case "a tail takes the stored turns the whole history lacks" `Quick
            test_a_tail_takes_the_stored_turns_the_whole_history_lacks
        ] )
    ; ( "opening message"
      , [ test_case "the ledger gets the range that was sent" `Quick
            test_the_ledger_gets_the_range_that_was_sent
        ] )
    ]
;;
