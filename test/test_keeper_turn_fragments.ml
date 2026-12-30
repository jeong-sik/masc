(** Tests for {!Masc.Keeper_turn_fragments}: what an
    official-client turn left in its trace's history files is read back by
    the turn's [turn_ref], and a line the decoder refuses is a typed stop and
    not an untagged line. *)

open Alcotest

module Fragments = Masc.Keeper_turn_fragments
module History = Masc.Keeper_context_core_history
module Types = Agent_core.Types

let keeper_name = "keeper"
let trace_id = "trace"
let turn n = Ids.Turn_ref.make ~trace_id ~absolute_turn:n

let message ~role text : Types.message =
  { origin = Llm_provider.Types.Conversation;  role; content = [ Types.Text text ]; name = None; tool_call_id = None; metadata = [] }
;;

let with_session f =
  Eio_main.run
  @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_dir = Filename.temp_dir "turn-fragments-" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
       let session = Masc.Keeper_context_core.create_session ~session_id:trace_id ~base_dir in
       f session)
;;

let read ?(from = 0) session file =
  match Fragments.read ~session_dir:session.Keeper_types.session_dir ~from file with
  | Ok lines -> lines
  | Error detail -> fail detail
;;

let append_raw session file text =
  let path = Fragments.path ~session_dir:session.Keeper_types.session_dir file in
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_gen [ Open_wronly; Open_append; Open_creat ] 0o600 path (fun oc ->
    Out_channel.output_string oc text)
;;

let text_of (fragment : Fragments.fragment) =
  match fragment with
  | Fragments.Message { message; _ } -> Types.text_of_content message.content
  | Fragments.Tool_observation { observation; _ } -> "tool:" ^ observation.tool_name
;;

(* What the writer wrote, the reader hands back under the turn that wrote it. *)
let test_a_turns_fragments_come_back_by_its_turn_ref () =
  with_session
  @@ fun session ->
  History.persist_message ~keeper_name ~turn_ref:(turn 1) ~source:Masc.Keeper_types_support.Direct_user session
    (message ~role:Types.User "q1");
  History.persist_message ~keeper_name ~turn_ref:(turn 1) ~source:Masc.Keeper_types_support.Direct_assistant session
    (message ~role:Types.Assistant "a1");
  History.persist_message ~keeper_name ~turn_ref:(turn 2) ~source:Masc.Keeper_types_support.Direct_user session
    (message ~role:Types.User "q2");
  History.persist_tool_observation ~keeper_name ~turn_ref:(turn 1) session
    ~tool_name:"masc_tasks" ~outcome:Tool_result.Error;
  let main = read session Fragments.Main in
  let internal = read session Fragments.Internal in
  let both = Fragments.group_by_turn (main @ internal) in
  check (list string) "turn 1, main file then internal, in file order"
    [ "q1"; "a1"; "tool:masc_tasks" ]
    (List.map text_of (Fragments.fragments_of_turn both (turn 1)));
  check (list string) "turn 2 alone" [ "q2" ]
    (List.map text_of (Fragments.fragments_of_turn both (turn 2)));
  (match Fragments.fragments_of_turn (Fragments.group_by_turn internal) (turn 1) with
   | [ Fragments.Tool_observation { observation = { outcome = Masc.Keeper_librarian.Failed; _ }; _ } ] -> ()
   | _ -> fail "the observation's outcome is not the one written")
;;

let test_command_observations () =
  with_session
  @@ fun session ->
  let module Command = Masc.Keeper_command_result in
  let module Librarian = Masc.Keeper_librarian in
  let write n ?(tool_name = "tool_execute") ?command_result outcome =
    History.persist_tool_observation ~keeper_name ~turn_ref:(turn n) ?command_result
      session ~tool_name ~outcome
  in
  let observed : Command.t list =
    [ Process (Unix.WEXITED 0); Process (Unix.WEXITED 124); Process (Unix.WSIGNALED Sys.sigterm)
    ; Timed_out (Named_by_caller 2.5); Timed_out (Default 20.)
    ; Started "bg-receipt-7" ]
  in
  List.iteri (fun i command_result -> write (i + 1) ~command_result Tool_result.Ok) observed;
  write 11 ~command_result:Command.Effect_unknown Tool_result.Error;
  write 12 ~tool_name:"Execute" Tool_result.Ok;
  write 13 Tool_result.Unknown;
  write 14 Tool_result.Error;
  write 15 ~tool_name:"masc_tasks" Tool_result.Ok;
  write 16 ~command_result:Command.Unknown Tool_result.Error;
  write 17 ~command_result:Command.Unknown Tool_result.Unknown;
  write 18 ~command_result:(Command.Process (Unix.WEXITED 0)) Tool_result.Error;
  let grouped = Fragments.group_by_turn (read session Fragments.Internal) in
  let expect n outcome command_result =
    match Fragments.fragments_of_turn grouped (turn n) with
    | [ Fragments.Tool_observation { observation; _ } ] ->
      check bool (Printf.sprintf "call and command on turn %d" n) true
        (observation.outcome = outcome && observation.command_result = command_result)
    | _ -> failf "missing or extra tool observation on turn %d" n
  in
  List.iteri (fun i result -> expect (i + 1) Librarian.Succeeded (Some result)) observed;
  expect 11 Librarian.Failed (Some Command.Effect_unknown);
  expect 12 Librarian.Succeeded (Some Command.Unknown);
  expect 13 Librarian.Unknown None;
  expect 14 Librarian.Failed None;
  expect 15 Librarian.Succeeded None;
  expect 16 Librarian.Failed None;
  expect 17 Librarian.Unknown None;
  expect 18 Librarian.Failed (Some (Command.Process (Unix.WEXITED 0)))
;;

let test_ambiguous_command_evidence () =
  let module Command = Masc.Keeper_command_result in
  let decode tool fields =
    let row =
      `Assoc ([ "ts_unix", `Float 1.; "turn_ref", `String "trace#1"
              ; "kind", `String "tool_observation"; "tool_name", `String tool
              ; "outcome", `String "ok" ] @ fields)
    in
    Fragments.decode_line (Yojson.Safe.to_string row)
  in
  let exit = Command.evidence_field (Process (Unix.WEXITED 0)) in
  let reject = function
    | Error (Fragments.Malformed _) -> ()
    | _ -> fail "the observation must reject a duplicate or unexpected field"
  in
  reject (decode "tool_execute" [ exit; exit ]);
  reject (decode "masc_tasks" [ exit ]);
  let ambiguous =
    `Assoc [ "kind", `String "exit"; "code", `Int 0; "code", `Int 1 ]
  in
  match decode "Execute" [ Command.key, ambiguous ] with
  | Ok (Fragments.Fragment (Tool_observation { observation; _ })) ->
    check bool "ambiguous command status proves no exit" true
      (observation.command_result = Some Command.Unknown)
  | _ -> fail "a damaged command result must preserve the call"
;;

(* The reading before grouping: every line scanned again for each turn. *)
let scan_of_turn turn_ref lines =
  List.filter_map
    (fun (_, read) ->
       match read with
       | Ok (Fragments.Fragment fragment)
         when Ids.Turn_ref.equal (Fragments.fragment_turn_ref fragment) turn_ref -> Some fragment
       | Ok (Fragments.Fragment _) | Ok Fragments.Untagged | Error _ -> None)
    lines
;;

(* Turns interleave in both files, after an untagged line and a refused
   one. Grouping the lines once hands each turn the very fragments a scan of
   every line hands it, in the same order: the main file's first, then the
   internal file's. A turn no line names has none. *)
let test_grouping_once_hands_each_turn_what_a_scan_per_turn_does () =
  with_session
  @@ fun session ->
  append_raw session Fragments.Main
    {|{"ts_unix":1.0,"role":"user","content_blocks":[{"type":"text","text":"old"}]}
not json at all
|};
  let persist ~source ~role n text =
    History.persist_message ~keeper_name ~turn_ref:(turn n) ~source session (message ~role text)
  in
  let ask = persist ~source:Masc.Keeper_types_support.Direct_user ~role:Types.User in
  let reply = persist ~source:Masc.Keeper_types_support.Direct_assistant ~role:Types.Assistant in
  let think = persist ~source:Masc.Keeper_types_support.Internal_assistant ~role:Types.Assistant in
  let tool n tool_name =
    History.persist_tool_observation ~keeper_name ~turn_ref:(turn n) session ~tool_name
      ~outcome:Tool_result.Ok
  in
  ask 1 "q1";
  ask 2 "q2";
  tool 2 "t2a";
  reply 1 "a1";
  think 3 "i3";
  reply 2 "a2";
  tool 1 "t1";
  ask 3 "q3";
  think 2 "i2";
  ask 1 "q1b";
  tool 2 "t2b";
  let main = read session Fragments.Main in
  let internal = read session Fragments.Internal in
  let grouped = Fragments.group_by_turn (main @ internal) in
  List.iter
    (fun n ->
       let scanned = scan_of_turn (turn n) main @ scan_of_turn (turn n) internal in
       let fragments = Fragments.fragments_of_turn grouped (turn n) in
       check (list string) (Printf.sprintf "turn %d reads as the scan" n)
         (List.map text_of scanned) (List.map text_of fragments);
       check bool (Printf.sprintf "turn %d holds the scan's own fragments" n) true
         (List.equal ( == ) scanned fragments))
    [ 1; 2; 3; 4 ];
  check (list string) "turn 2: main in file order, then internal in file order"
    [ "q2"; "a2"; "tool:t2a"; "i2"; "tool:t2b" ]
    (List.map text_of (Fragments.fragments_of_turn grouped (turn 2)));
  check (list string) "a turn no line names" []
    (List.map text_of (Fragments.fragments_of_turn grouped (turn 4)))
;;

(* A line from before lines named their turn belongs to no turn. Each line
   comes with the offset it starts at, the first refused one is told by it,
   and a read that starts past a line does not meet it. A read that starts
   inside a line is refused. *)
let test_a_read_starts_at_the_line_it_is_given () =
  with_session
  @@ fun session ->
  let untagged = {|{"ts_unix":1.0,"role":"user","content_blocks":[{"type":"text","text":"old"}]}|} in
  let garbage = "not json at all" in
  append_raw session Fragments.Main (untagged ^ "\n" ^ garbage ^ "\n");
  History.persist_message ~keeper_name ~turn_ref:(turn 1) ~source:Masc.Keeper_types_support.Direct_user session (message ~role:Types.User "new");
  let garbage_at = String.length untagged + 1 in
  let named_at = garbage_at + String.length garbage + 1 in
  let shape lines =
    List.map
      (fun (offset, read) ->
         ( offset
         , match read with
           | Ok (Fragments.Fragment fragment) -> text_of fragment
           | Ok Fragments.Untagged -> "untagged"
           | Error (Fragments.Not_json _ | Fragments.Malformed _ | Fragments.Message_rejected _) ->
             "refused" ))
      lines
  in
  let refused_at lines = Option.map fst (Fragments.first_refused lines) in
  let whole = read session Fragments.Main in
  check (list (pair int string)) "every line where it starts"
    [ 0, "untagged"; garbage_at, "refused"; named_at, "new" ] (shape whole);
  check (option int) "the refused line" (Some garbage_at) (refused_at whole);
  let later = read ~from:named_at session Fragments.Main in
  check (list (pair int string)) "the lines before are not read" [ named_at, "new" ] (shape later);
  check (option int) "nor refused" None (refused_at later);
  List.iter
    (fun from ->
       match Fragments.read ~session_dir:session.Keeper_types.session_dir ~from Fragments.Main with
       | Error (_ : string) -> ()
       | Ok lines -> failf "a read from byte %d, where no line starts, gave %d lines" from (List.length lines))
    [ named_at + 1; 1_000_000 ]
;;

(* A tagged line the decoder cannot name is refused, never untagged: a wrong
   kind, an outcome this build does not know, a key the writer never
   writes, and a message the message decoder rejects. *)
let test_a_tagged_line_that_cannot_be_named_is_refused () =
  with_session
  @@ fun session ->
  append_raw session Fragments.Internal
    (String.concat "\n"
       [ {|{"ts_unix":1.0,"turn_ref":"trace#1","kind":"tool_observation","tool_name":"t","outcome":"maybe"}|}
       ; {|{"ts_unix":1.0,"turn_ref":"trace#1","kind":"message","role":"user","origin":"conversation","content_blocks":[],"extra":1}|}
       ; {|{"ts_unix":1.0,"turn_ref":"trace#1","kind":"message","role":"user","origin":"conversation"}|}
       ; {|{"ts_unix":1.0,"turn_ref":"not a ref","kind":"message"}|}
       ; {|{"ts_unix":1.0,"turn_ref":"trace#1","kind":"message","role":"oracle","origin":"conversation","content_blocks":[]}|}
       ; {|{"ts_unix":1.0,"turn_ref":"trace#1","kind":"tool_observation","tool_name":"t","outcome":"ok"}|}
       ]
     ^ "\n");
  let lines = read session Fragments.Internal in
  let kinds =
    List.map
      (fun (_, read) ->
         match read with
         | Ok (Fragments.Fragment _) -> "fragment"
         | Ok Fragments.Untagged -> "untagged"
         | Error (Fragments.Malformed _) -> "malformed"
         | Error (Fragments.Message_rejected _) -> "message_rejected"
         | Error (Fragments.Not_json _) -> "not_json")
      lines
  in
  check (list string) "each line is named for what is wrong with it"
    [ "malformed"; "malformed"; "malformed"; "malformed"; "message_rejected"; "fragment" ]
    kinds
;;

(* An append that died mid-line is not a line: it is neither a fragment nor
   a refusal. *)
let test_a_torn_tail_is_not_a_line () =
  with_session
  @@ fun session ->
  History.persist_message ~keeper_name ~turn_ref:(turn 1) ~source:Masc.Keeper_types_support.Direct_user session (message ~role:Types.User "whole");
  append_raw session Fragments.Main {|{"ts_unix":2.0,"turn_ref":"trace#2","ki|};
  let lines = read session Fragments.Main in
  (match lines with
   | [ (0, Ok (Fragments.Fragment _)) ] -> ()
   | _ -> failf "unexpected shape of %d lines" (List.length lines));
  check bool "the torn tail stops nothing" true (Option.is_none (Fragments.first_refused lines))
;;

let record session =
  Masc.Keeper_session_record.place ~base_path:session.Keeper_types.session_dir ~keeper_name
;;

let running_conversation session =
  match
    Result.bind (Keeper_id.Trace_id.of_string trace_id) (fun trace_id ->
      Masc.Keeper_session_record.conversation (record session) ~trace_id)
  with
  | Ok conversation -> conversation
  | Error detail -> fail detail
;;

let test_recent_messages_skip_tools_without_losing_provenance () =
  with_session @@ fun session ->
  let request = { (message ~role:Types.User (String.make 900 'x' ^ " remaining PR"))
    with metadata = Masc.Keeper_input_speaker.metadata
      (Masc.Keeper_input_speaker.Person Masc.Keeper_input_speaker.Owner) } in
  History.persist_message ~keeper_name ~turn_ref:(turn 1) ~source:Masc.Keeper_types_support.Direct_user session request;
  for _ = 1 to 30 do
    History.persist_message ~keeper_name ~turn_ref:(turn 1) ~source:Masc.Keeper_types_support.Direct_assistant session
      (message ~role:Types.Tool "tool result that must not displace the request");
    History.persist_tool_observation ~keeper_name ~turn_ref:(turn 1) session
      ~tool_name:"Execute" ~outcome:Tool_result.Ok
  done;
  History.persist_message ~keeper_name ~turn_ref:(turn 1) ~source:Masc.Keeper_types_support.Direct_assistant session
    (message ~role:Types.Assistant "PR remains; next read the changed consumer");
  let read file roles limit =
    match Fragments.read_recent_messages ~conversation:(running_conversation session)
      ~session_dir:session.Keeper_types.session_dir ~roles ~limit file with
    | Ok window -> window.Fragments.messages
    | Error detail -> fail detail in
  (match read Fragments.Main [Types.User; Types.Assistant] 2 with
   | [ first; second ] ->
     check string "full request" (Types.text_of_message request)
       (Types.text_of_message first.message);
     check bool "original speaker metadata" true (first.message.metadata = request.metadata);
     check bool "original turn" true (Ids.Turn_ref.equal first.turn_ref (turn 1));
     check (option string) "source" (Some "direct_user") first.source;
     check string "reply" "PR remains; next read the changed consumer"
       (Types.text_of_message second.message)
   | _ -> fail "conversation messages were lost");
  check int "tool-only file is not a reply" 0
    (List.length (read Fragments.Internal [Types.Assistant] 1));
  History.persist_message ~keeper_name ~turn_ref:(turn 2) ~source:Masc.Keeper_types_support.Internal_assistant session
    (message ~role:Types.Assistant "consumer checked; next publish verdict");
  check (list string) "latest autonomous conclusion" ["consumer checked; next publish verdict"]
    (List.map (fun (m : Fragments.observed_message) -> Types.text_of_message m.message)
       (read Fragments.Internal [Types.Assistant] 1))
;;

let test_recent_messages_distinguish_missing_and_corrupt () =
  with_session @@ fun session ->
  let read () = Fragments.read_recent_messages ~conversation:(running_conversation session)
      ~session_dir:session.Keeper_types.session_dir ~roles:[Types.Assistant] ~limit:1 Fragments.Main in
  check bool "missing history is absent" true (read () = Ok {Fragments.messages=[];prefix_omitted=false});
  History.persist_message ~keeper_name ~turn_ref:(turn 1) ~source:Masc.Keeper_types_support.Direct_assistant session (message ~role:Types.Assistant "old reply");
  append_raw session Fragments.Main "{broken\n";
  match read () with
  | Error _ -> ()
  | Ok _ -> fail "corruption silently became an older reply"
;;

let test_recent_messages_reject_complete_json_without_newline () =
  with_session @@ fun session ->
  History.persist_message ~keeper_name ~turn_ref:(turn 1) ~source:Masc.Keeper_types_support.Direct_assistant session
    (message ~role:Types.Assistant "committed reply");
  let file = Fragments.path ~session_dir:session.Keeper_types.session_dir Fragments.Main in
  let committed = In_channel.with_open_bin file In_channel.input_all in
  Out_channel.with_open_bin file (fun out ->
    output_string out (String.sub committed 0 (String.length committed - 1)));
  match Fragments.read_recent_messages ~conversation:(running_conversation session)
      ~session_dir:session.Keeper_types.session_dir
      ~roles:[Types.Assistant] ~limit:1 Fragments.Main with
  | Error _ -> ()
  | Ok _ -> fail "uncommitted JSON was presented as a previous reply"
;;

let test_recent_messages_report_a_tool_only_window () =
  with_session @@ fun session ->
  History.persist_message ~keeper_name ~turn_ref:(turn 1) ~source:Masc.Keeper_types_support.Internal_assistant session
    (message ~role:Types.Assistant "older reply outside physical window");
  (* One retained tool row alone exceeds the physical observation window. *)
  History.persist_message ~keeper_name ~turn_ref:(turn 2) ~source:Masc.Keeper_types_support.Internal_assistant session
    (message ~role:Types.Tool (String.make (Masc.Keeper_status_options_defaults.max_tail_bytes + 1) 'x'));
  match Fragments.read_recent_messages ~conversation:(running_conversation session)
      ~session_dir:session.Keeper_types.session_dir
      ~roles:[Types.Assistant] ~limit:1 Fragments.Internal with
  | Ok {messages=[];prefix_omitted=true} -> ()
  | Error detail -> fail detail
  | Ok _ -> fail "a clipped no-match window became full-history absence"
;;

(* The files keep the messages of the conversation a clear ended. An excerpt
   that begins at the first message after the clear has left nothing out, also
   when the window it is read from is shorter than the file. *)
let test_recent_messages_start_after_a_clear () =
  with_session @@ fun session ->
  let say number text =
    History.persist_message ~keeper_name ~turn_ref:(turn number)
      ~source:Masc.Keeper_types_support.Direct_assistant session (message ~role:Types.Assistant text)
  in
  let read () =
    match Fragments.read_recent_messages ~conversation:(running_conversation session)
        ~session_dir:session.Keeper_types.session_dir
        ~roles:[Types.Assistant] ~limit:8 Fragments.Main with
    | Ok window ->
      ( List.map (fun (m : Fragments.observed_message) -> Types.text_of_message m.message)
          window.Fragments.messages
      , window.prefix_omitted )
    | Error detail -> fail detail
  in
  let excerpt = pair (list string) bool in
  say 1 (String.make Masc.Keeper_status_options_defaults.max_tail_bytes 'x');
  say 1 "before";
  check excerpt "the end of the running conversation" ([ "before" ], true) (read ());
  Masc_test_deps.clear_session_record (record session) ~next_turn:(turn 2) ~chat_end:0;
  check excerpt "nothing of the ended one, and nothing left out" ([], false) (read ());
  say 2 "after";
  check excerpt "all of the next one" ([ "after" ], false) (read ())
;;

let () =
  run
    "keeper_turn_fragments"
    [ ( "fragments"
      , [ test_case "recent messages retain conversation and provenance" `Quick
            test_recent_messages_skip_tools_without_losing_provenance
        ; test_case "recent messages distinguish missing and corrupt" `Quick
            test_recent_messages_distinguish_missing_and_corrupt
        ; test_case "recent messages reject uncommitted valid JSON" `Quick
            test_recent_messages_reject_complete_json_without_newline
        ; test_case "tool-only tail reports prefix omission" `Quick
            test_recent_messages_report_a_tool_only_window
        ; test_case "recent messages start after a clear" `Quick
            test_recent_messages_start_after_a_clear
        ; test_case "a turn's fragments come back by its turn_ref" `Quick
            test_a_turns_fragments_come_back_by_its_turn_ref
        ; test_case "accepted, deferred and failed calls retain only observed child facts"
            `Quick test_command_observations
        ; test_case "ambiguous command facts never become a successful exit"
            `Quick test_ambiguous_command_evidence
        ; test_case "grouping once hands each turn what a scan per turn does" `Quick
            test_grouping_once_hands_each_turn_what_a_scan_per_turn_does
        ; test_case "a read starts at the line it is given" `Quick
            test_a_read_starts_at_the_line_it_is_given
        ; test_case "a tagged line that cannot be named is refused" `Quick
            test_a_tagged_line_that_cannot_be_named_is_refused
        ; test_case "a torn tail is not a line" `Quick test_a_torn_tail_is_not_a_line
        ] )
    ]
;;
