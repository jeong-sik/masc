(** The list a fresh ACP session starts from ({!Keeper_acp_start_list}). The
    handoff list numbers its own messages, so a read end taken in the history
    reaches it by turn. *)

open Alcotest
open Masc
module Start_list = Keeper_acp_start_list
module Store = Keeper_canonical_turn_store
module Try = Keeper_turn_driver_try_provider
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
  Start_list.load ~keepers_dir ~keeper_id ~prefer_handoff:true ~initial messages
;;

let read_end_at ?(history = history) handoff end_atom =
  match
    Start_list.read_end ~history handoff (Try.Covered { end_atom; working_state = Some "state" })
  with
  | Try.Covered { end_atom; working_state = Some "state" } -> end_atom
  | Try.Covered { working_state = None | Some _; _ } | Try.No_read_end ->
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
  match Start_list.read_end ~history handoff Try.No_read_end with
  | Try.No_read_end -> ()
  | Try.Covered _ -> fail "a start with no read end got one"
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
      (Start_list.load ~keepers_dir ~keeper_id ~prefer_handoff:false ~initial:history history))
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
        ] )
    ]
;;
