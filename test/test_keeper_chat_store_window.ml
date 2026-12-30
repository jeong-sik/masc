open Test_keeper_chat_store_fixture

module K = Masc.Keeper_chat_store

module MS = Masc.Keeper_world_observation_message_scope

let recent_roles lines =
  List.map
    (fun (line : MS.recent_direct_line) ->
      MS.direct_line_role_to_label line.role)
    lines

let user_row id content =
  Yojson.Safe.to_string (`Assoc
    [ "id", `String id; "role", `String "user"; "content", `String content; "ts", `Float 1.0 ])
  ^ "\n"

let opened_transcript ~base_dir ~keeper_name =
  match K.open_transcript ~base_dir ~keeper_name with
  | Ok (Some transcript) -> transcript
  | Ok None -> Alcotest.fail "the transcript has no row"
  | Error detail -> Alcotest.fail detail

(* The rows from the last one back to the first one [until] names. *)
let read_back transcript ~until =
  K.fold_back transcript ~init:[] ~f:(fun later ~at (row : K.chat_message) ->
    let rows = (at, row.id, row.content) :: later in
    if String.equal row.id until
    then Masc.Private_jsonl_scan.Stop rows
    else Masc.Private_jsonl_scan.Continue rows)
  |> Result.map (function
    | Masc.Private_jsonl_scan.Reached_end rows | Masc.Private_jsonl_scan.Stopped rows -> rows)

let test_transcript_reads_from_the_end_back () =
  let base_dir = temp_base_path "keeper-chat-back" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) (fun () ->
    with_eio_fs @@ fun () ->
    let keeper_name = "read-back" in
    let find id =
      K.find_back ~base_dir ~keeper_name (fun row ->
        if String.equal row.id id then Some row.content else None) in
    let found = Alcotest.(result (option string) string) in
    Alcotest.(check bool) "a missing file has no transcript to read" true
      (Result.map Option.is_none (K.open_transcript ~base_dir ~keeper_name) = Ok true);
    Alcotest.check found "and no row" (Ok None) (find "a");
    let a = user_row "a" "first" and b = user_row "b" "second" and broken = "{broken\n" in
    write_file (chat_path ~base_dir ~keeper_name)
      (a ^ b ^ broken ^ user_row "c" "third" ^ user_row "b" "second again");
    let transcript = opened_transcript ~base_dir ~keeper_name in
    K.append_user_message ~base_dir ~keeper_name ~content:"later" ();
    let at_c = String.length (a ^ b ^ broken) in
    let rows = Alcotest.(result (list (triple int string string)) string) in
    let c = at_c, "c", "third"
    and last = at_c + String.length (user_row "c" "third"), "b", "second again" in
    Alcotest.check rows "the last row at the opening comes first and the reader stops it"
      (Ok [ c; last ]) (read_back transcript ~until:"c");
    Alcotest.check rows "to the first row, without the one that does not decode"
      (Ok [ 0, "a", "first"; String.length a, "b", "second"; c; last ])
      (read_back transcript ~until:"none");
    Alcotest.check found "the newest row that answers is the answer" (Ok (Some "second again"))
      (find "b");
    Alcotest.check found "a question no row answers" (Ok None) (find "none"))

(* What a reader keeps of an opening is good for the next one only while the
   rows and the redaction policy it was read under stand. *)
let test_transcript_continues_until_its_rows_or_policy_change () =
  let base_dir = temp_base_path "keeper-chat-continues" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) (fun () ->
    with_eio_fs @@ fun () ->
    let keeper_name = "continues" in
    let path = chat_path ~base_dir ~keeper_name in
    let secret_file = Filename.concat
        (Filename.concat (secret_root_default ~base_dir ~keeper_name) "env") "TOKEN" in
    let later_secret = "newly-projected-secret-value" in
    let opened () = opened_transcript ~base_dir ~keeper_name in
    let texts transcript =
      match read_back transcript ~until:"none" with
      | Ok rows -> List.map (fun (_, _, content) -> content) rows
      | Error detail -> Alcotest.fail detail in
    write_file secret_file "original-projected-secret-value\n";
    write_file path (user_row "a" later_secret ^ user_row "b" "second");
    let first = opened () in
    Alcotest.(check (list string)) "nothing hides the text yet" [ later_secret; "second" ]
      (texts first);
    K.append_user_message ~base_dir ~keeper_name ~content:"third" ();
    let grown = opened () in
    Alcotest.(check bool) "appended rows leave the earlier ones" true
      (K.continues grown ~earlier:first);
    write_file secret_file ("original-projected-secret-value\n" ^ later_secret ^ "\n");
    let hidden = opened () in
    Alcotest.(check bool) "another policy reads other text" false
      (K.continues hidden ~earlier:grown);
    Alcotest.(check bool) "which hides the new secret" false
      (List.exists (fun text -> String_util.contains_substring text later_secret) (texts hidden));
    write_file path (user_row "a" later_secret);
    let cut = opened () in
    Alcotest.(check bool) "a shorter file lost rows" false (K.continues cut ~earlier:hidden);
    write_file path (user_row "other" "another file" ^ user_row "b" "second" ^ user_row "c" "third");
    Alcotest.(check bool) "another first row is another file" false
      (K.continues (opened ()) ~earlier:cut);
    Alcotest.(check bool) "and an opening of the file before it is not read on" true
      (Result.is_error (read_back cut ~until:"none")))

let test_recent_direct_context_renders_prior_reply_and_tool_evidence () =
  let base_dir = temp_base_path "keeper-chat-recent-context" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-recent-context" in
      K.append_turn ~base_dir ~keeper_name
        ~user_content:"what were you doing"
        ~user_attachments:[]
        ~surface:(Masc.Surface_ref.Dashboard { session_id = None })
        ~assistant_content:"I was reading the board."
        ();
      K.append_turn ~base_dir ~keeper_name
        ~user_content:"what did you actually check"
        ~user_attachments:[]
        ~tool_calls:
          [ { K.call_id = "toolu_board";
              execution_id = None;
              call_name = "masc_board_list";
              args = {|{"limit":20}|} } ]
        ~surface:(Masc.Surface_ref.Dashboard { session_id = None })
        ~assistant_content:"This time I checked the board list."
        ();
      let lines =
        K.load ~base_dir ~keeper_name
        |> MS.recent_direct_conversation_of_messages ~limit:4
      in
      Alcotest.(check (list string)) "bounded tail keeps prior reply and tool"
        [ "assistant"; "user"; "tool_call"; "assistant" ]
        (recent_roles lines);
      let rendered = MS.render_recent_direct_conversation_context lines in
      Alcotest.(check bool) "previous assistant utterance is visible" true
        (String_util.contains_substring rendered "I was reading the board.");
      Alcotest.(check bool) "tool evidence keeps only call name" true
        (String_util.contains_substring rendered "tool_call: masc_board_list");
      Alcotest.(check bool) "tool args are not prompt evidence" false
        (String_util.contains_substring rendered {|{"limit":20}|}))

let with_direct_calls ?(before_read = fun _ -> ()) f =
  with_eio_fs (fun () ->
    let base_dir = temp_base_path "direct-tools" in
    Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) (fun () ->
      let meta = make_meta "tool-preview" in
      let keeper_name = meta.name and config = Masc.Workspace.default_config base_dir in
      let surface = Masc.Surface_ref.Dashboard { session_id = None } in
      let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
      let turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn:1 in
      let delivery_key = failure_key "original" in
      let call index call_name : K.tool_call =
        { call_id = "same-provider-call"; call_name;
          execution_id = Some (Ids.Execution_id.of_string ("step-" ^ string_of_int index));
          args = {|{"private":"not for the prompt"}|} }
      in
      let names = ["keeper_skill"] @ List.init 32 (fun _ -> "Execute") @ ["Read"; "Execute"; "Execute"] in
      K.append_user_message_once ~base_dir ~keeper_name ~delivery_key ~surface
        ~content:"Which change shipped?" () |> Result.get_ok |> ignore;
      K.append_assistant_message_once ~base_dir ~keeper_name ~delivery_key ~surface ~turn_ref
        ~tool_calls:(List.mapi call names) ~content:"Verified the change." () |> Result.get_ok |> ignore;
      before_read (chat_path ~base_dir ~keeper_name);
      let rows = K.load_all ~base_dir ~keeper_name in
      let recent limit = MS.collect_recent_direct_conversation ~limit ~config ~meta () in
      f ~rows ~recent ~names))

let read_sequence (line : MS.recent_direct_line) =
  let open Yojson.Safe.Util in
  let json = Yojson.Safe.from_string line.content in
  Alcotest.(check (list string)) "no tool payload in the prompt" ["sequence"]
    (to_assoc json |> List.map fst);
  member "sequence" json |> to_list |> List.map (fun run ->
    Alcotest.(check (list string)) "only names and counts" ["count"; "tool"]
      (to_assoc run |> List.map fst |> List.sort String.compare);
    member "tool" run |> to_string, member "count" run |> to_int)

let test_recent_direct_tool_sequences () =
  let open Alcotest in
  with_direct_calls @@ fun ~rows ~recent ~names ->
  let pure limit = MS.recent_direct_conversation_of_messages ~limit rows in
  List.iter (fun limit ->
    check bool "reverse read agrees with full history" true (recent limit = pure limit))
    [0; 1; 2; 3; 8];
  check (list string) "only the reply fits" ["assistant"] (recent_roles (recent 1));
  check (list string) "the question survives a long tool run" ["user"; "tool_call"; "assistant"]
    (recent_roles (recent 3));
  match recent 3, recent 2 with
  | [question; tools; reply], [at_limit; _] ->
      check string "which user input" "Which change shipped?" question.content;
      check string "which response" "Verified the change." reply.content;
      check bool "retained writer provenance" true
        (MS.writers (recent 3) = MS.writers (MS.recent_direct_conversation_of_messages [ List.hd rows ]));
      let runs = read_sequence tools in
      let steps = list (pair string int) in
      check steps "the same name in two runs stays separate"
        ["keeper_skill", 1; "Execute", 32; "Read", 1; "Execute", 2] runs;
      check steps "the last available line holds the whole run" runs (read_sequence at_limit);
      check (list string) "each committed name in its original place" names
        (List.concat_map (fun (name, count) -> List.init count (fun _ -> name)) runs)
  | _ -> fail "expected the answer, evidence and original question"

let test_tool_gap () =
  let open Alcotest in
  let before_read path =
    let inject line =
      if String.trim line = "" then line
      else
        let record = Yojson.Safe.from_string line in
        if Yojson.Safe.Util.member "execution_id" record = `String "step-17"
        then "{\n" ^ line
        else line
    in
    let updated = read_file path |> String.split_on_char '\n' |> List.map inject in
    write_file path (String.concat "\n" updated)
  in
  with_direct_calls ~before_read @@ fun ~rows ~recent ~names ->
  check (list string) "the ordinary reader still returns all readable calls" names
    (List.filter_map (fun (row : K.chat_message) -> row.tool_call_name) rows);
  match recent 4 with
  | [question; first; second; reply] ->
      check string "earlier valid input remains visible" "Which change shipped?" question.content;
      check string "later valid reply remains visible" "Verified the change." reply.content;
      let steps = list (pair string int) in
      check steps "calls before the broken row" ["keeper_skill", 1; "Execute", 16]
        (read_sequence first);
      check steps "calls after the broken row" ["Execute", 16; "Read", 1; "Execute", 2]
        (read_sequence second)
  | _ -> fail "unreadable row did not separate the two sequences"

let test_recent_direct_tool_boundaries () =
  let open Alcotest in
  let module D = Keeper_chat_delivery_identity in
  with_direct_calls @@ fun ~rows ~recent:_ ~names:_ ->
  let stored = List.filter (fun (row : K.chat_message) -> row.role = K.Role.Tool) rows in
  let one = List.nth stored 0 and two = List.nth stored 1 and three = List.nth stored 2 in
  let preview rows = MS.recent_direct_conversation_of_messages ~limit:8 rows in
  let distinct label row =
    check (list string) label ["tool_call"; "tool_call"] (recent_roles (preview [one; row]))
  in
  let provenance = Option.get two.delivery_provenance in
  distinct "different delivery"
    { two with delivery_provenance = Some { provenance with delivery_key = failure_key "another" } };
  distinct "different turn"
    { two with turn_ref = Some (Ids.Turn_ref.make ~trace_id:"other" ~absolute_turn:1) };
  distinct "unknown turn" { two with turn_ref = None };
  distinct "different channel" { two with surface = Some Masc.Surface_ref.Agent };
  distinct "different conversation" { two with conversation_id = Some "elsewhere" };
  distinct "uncommitted row" { two with execution_id = None };
  distinct "delivery without execution"
    { two with delivery_provenance = Some { provenance with transcript_slot = D.Tool_delivery { ordinal = 1 } } };
  distinct "unrelated execution" { two with execution_id = one.execution_id };
  distinct "same execution twice"
    { two with execution_id = one.execution_id; delivery_provenance = Some { provenance with
        transcript_slot = D.Tool_call { ordinal = 1; execution_id = Option.get one.execution_id } } };
  distinct "skipped ordinal" three;
  distinct "delegation has a position for its receipt" { two with tool_call_name = Some "masc_keeper_delegate" };
  check (list string) "an omitted row still separates calls" ["tool_call"; "tool_call"]
    (recent_roles (preview [one; { one with content = "" }; two]));
  let long prefix (row : K.chat_message) =
    { row with tool_call_name = Some (prefix ^ String.make 230 'x') }
  in
  let a = long "a" one and b = long "b" two and c = long "c" three in
  match preview [a; b; c] with
  | [first; last] ->
      check (option string) "split before exceeding the line limit" a.tool_call_name (Some first.content);
      check (list (pair string int)) "no clipping inside a sequence"
        [Option.get b.tool_call_name, 1; Option.get c.tool_call_name, 1] (read_sequence last)
  | _ -> fail "expected two bounded tool lines"

let test_recent_direct_context_omits_transport_failure_as_self_reply () =
  let base_dir = temp_base_path "keeper-chat-recent-failure" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-recent-failure" in
      append_failed_request ~base_dir ~keeper_name
        ~user_content:"please answer this"
        ~user_attachments:[]
        ~surface:(Masc.Surface_ref.Dashboard { session_id = None })
        ~diagnostic:"Keeper request failed: timeout"
        ();
      let lines =
        K.load ~base_dir ~keeper_name
        |> MS.recent_direct_conversation_of_messages
      in
      Alcotest.(check (list string)) "failed request keeps user only"
        [ "user" ] (recent_roles lines);
      let rendered = MS.render_recent_direct_conversation_context lines in
      Alcotest.(check bool) "failure text is not a self utterance" false
        (String_util.contains_substring rendered "Keeper request failed"))

let test_recent_direct_context_omits_voice_audio_self_echo () =
  let base_dir = temp_base_path "keeper-chat-recent-voice" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-recent-voice" in
      K.append_assistant_message_result ~base_dir ~keeper_name
        ~content:"I will say this out loud now."
        ~surface:(Masc.Surface_ref.Dashboard { session_id = None })
        ~audio:
          { K.token = "voice-token-1"
          ; audio_url = None
          ; mime = "audio/mpeg"
          ; duration_sec = None
          ; message_text = "I will say this out loud now."
          ; device_id = None
          ; expired = false
          }
        () |> Result.get_ok |> ignore;
      let lines =
        K.load ~base_dir ~keeper_name
        |> MS.recent_direct_conversation_of_messages
      in
      Alcotest.(check (list string)) "voice self-output is not prompt context"
        [] (recent_roles lines);
      let rendered = MS.render_recent_direct_conversation_context lines in
      Alcotest.(check bool) "spoken text is not re-injected" false
        (String_util.contains_substring rendered "I will say this out loud now."))

let test_direct_owner_context_excludes_connector_turns () =
  with_eio_fs (fun () ->
    let base_dir = temp_base_path "keeper-chat-direct-owner-gate" in
    Fun.protect
      ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
      (fun () ->
        let meta = make_meta "keeper-chat-direct-owner-gate" in
        let keeper_name = meta.name in
        K.append_turn ~base_dir ~keeper_name
          ~user_content:"what did you just say"
          ~user_attachments:[]
          ~surface:(Masc.Surface_ref.Dashboard { session_id = None })
          ~assistant_content:"I just answered from direct chat."
          ();
        let config = Masc.Workspace.default_config base_dir in
        let operation_id = Keeper_chat_operation.Operation_id.of_string "live" |> Result.get_ok in
        K.append_user_message_once ~base_dir ~keeper_name ~delivery_key:(failure_key "live")
          ~content:"current request" ~attachments:[] ()
        |> Result.get_ok |> ignore;
        let context ?(input_operations = [ operation_id, "current request" ]) ?(user_blocks = [])
            ?(goes_on = false) ~direct_reply ~channel () =
          let direct_message =
            Masc.Keeper_invocation_contract.direct_message
              ~input_operations
              ~media_store:(Agent_core.History.Memory_store.create ())
              ~keeper_name ~prompt:"current request" ~direct_reply ~channel
              ~user_blocks ~attachments:[] ()
            |> Result.get_ok
          in
          Masc.Keeper_direct_turn_prompt.recent_conversation ~config ~meta ~goes_on direct_message
          |> MS.render_recent_direct_conversation_context
        in
        let owner_context = context ~direct_reply:true ~channel:"" () in
        Alcotest.(check bool) "admitted input is supplied separately" false
          (String_util.contains_substring owner_context "current request");
        let image =
          Masc.Keeper_multimodal_input.User_image
            (Url_ref { value = "https://example.org/image.png"; mime_type = Some "image/png" })
        in
        (* Since #60856 the executor lists an operation only when the input it
           renders carries that operation's own text
           (Keeper_chat_operation_batch.supplies_message). An image-only input
           is rendered with its text in front, so the row is supplied and left
           out; a different text block does not carry it, so the operation is
           not listed and the transcript row stays. *)
        List.iter
          (fun (user_blocks, supplied) ->
             let input_operations =
               if Masc.Keeper_chat_operation_batch.supplies_message
                    ~message:"current request" ~user_blocks
               then [ operation_id, "current request" ]
               else []
             in
             Alcotest.(check bool) "executor lists the operation only when supplied"
               supplied (input_operations <> []);
             let user_blocks =
               Masc.Keeper_chat_operation_batch.member_blocks
                 ~message:"current request" ~user_blocks
             in
             let rendered =
               context ~input_operations ~user_blocks ~direct_reply:true ~channel:"" ()
             in
             if supplied then
               Alcotest.(check bool) "supplied input is not repeated from the transcript" false
                 (String_util.contains_substring rendered "current request")
             else
               check_contains ~name:"blocks omit the original question" ~needle:"current request"
                 rendered)
          [ [ image ], true; [ Masc.Keeper_multimodal_input.User_text "different" ], false ];
        check_contains ~name:"keep original request on resume" ~needle:"current request"
          (context ~goes_on:true ~direct_reply:true ~channel:"" ());
        Alcotest.(check bool) "owner direct receives recent transcript" true
          (String_util.contains_substring
             owner_context
             "I just answered from direct chat.");
        Alcotest.(check string) "connector channel suppresses transcript" ""
          (context ~direct_reply:true ~channel:"discord" ());
        Alcotest.(check string) "non-direct turn suppresses transcript" ""
          (context ~direct_reply:false ~channel:"" ())))

let test_window_keeps_tool_lines_of_retained_turns () =
  let base_dir = temp_base_path "keeper-chat-store-window" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-window" in
      (* 51 turns of (user, tool, assistant) = 102 primaries; the window
         keeps the last 100 primaries (50 full turns) and trims the
         leading turn's orphaned tool line. *)
      for i = 1 to 51 do
        K.append_turn ~base_dir ~keeper_name
          ~user_content:(Printf.sprintf "u%d" i)
          ~user_attachments:[]
          ~tool_calls:
            [ { K.call_id = Printf.sprintf "t%d" i; execution_id = None; call_name = "Read"; args = "{}" } ]
          ~assistant_content:(Printf.sprintf "a%d" i)
          ()
      done;
      let lifecycle : K.approval_lifecycle =
        { approval_id = "appr_window"
        ; tool_name = Some "Execute"
        ; held_tool = None
        ; phase = Keeper_approval_lifecycle.Approval_resolved_approved
        ; artifact_ref = None
        ; call_summary = None
        ; decided_by = None
        }
      in
      (match K.append_approval_lifecycle_once ~base_dir ~keeper_name ~lifecycle with
       | Ok (K.Appended _) -> ()
       | Ok (K.Already_present _) | Error _ ->
         Alcotest.fail "window fixture lifecycle row was not appended");
      let messages = K.load ~base_dir ~keeper_name in
      Alcotest.(check int) "50 full turns and system receipt survive" 151
        (List.length messages);
      let primaries =
        List.filter
          (fun (m : K.chat_message) ->
            K.Role.equal m.role K.Role.User
            || K.Role.equal m.role K.Role.Assistant)
          messages
      in
      Alcotest.(check int) "primary window is 100" 100 (List.length primaries);
      match messages with
      | first :: _ ->
          Alcotest.(check string) "window starts at a user line, not an orphan tool"
            "user" (K.Role.to_label first.role);
          Alcotest.(check string) "oldest retained turn is turn 2" "u2" first.content
      | [] -> Alcotest.fail "expected non-empty window")

let test_window_drops_old_tool_lines_before_the_conversation () =
  (* Every request to one keeper was answered with a few hundred tool calls,
     so the window carried 388 tool rows and the 400-row guard left 11 user
     rows and one assistant row of a two-day transcript (msx-retro-mania,
     2026-09-14). The guard now bounds tool rows on their own: the oldest
     tool row goes first, and every user and assistant row stays. *)
  let base_dir = temp_base_path "keeper-chat-store-tool-cap" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-tool-cap" in
      let tools_per_turn = 200 in
      for turn = 1 to 3 do
        K.append_turn ~base_dir ~keeper_name
          ~user_content:(Printf.sprintf "u%d" turn)
          ~user_attachments:[]
          ~tool_calls:
            (List.init tools_per_turn (fun i ->
               { K.call_id = Printf.sprintf "t%d-%03d" turn i
               ; execution_id = None
               ; call_name = "masc_msx_step"
               ; args = "{}"
               }))
          ~assistant_content:(Printf.sprintf "a%d" turn)
          ()
      done;
      let messages = K.load ~base_dir ~keeper_name in
      let primaries =
        List.filter (fun (m : K.chat_message) -> not (K.Role.equal m.role K.Role.Tool)) messages
      in
      Alcotest.(check (list string)) "every user and assistant row survives 600 tool rows"
        [ "u1"; "a1"; "u2"; "a2"; "u3"; "a3" ]
        (List.map (fun (m : K.chat_message) -> m.content) primaries);
      let tool_rows_of turn =
        let prefix = Printf.sprintf "t%d-" turn in
        List.filter
          (fun (m : K.chat_message) ->
            K.Role.equal m.role K.Role.Tool
            && (match m.tool_call_id with
                | Some id -> String.starts_with ~prefix id
                | None -> false))
          messages
        |> List.length
      in
      Alcotest.(check int) "the window holds the newest 300 tool rows" 300
        (List.length messages - List.length primaries);
      Alcotest.(check int) "the newest turn keeps every tool row" tools_per_turn (tool_rows_of 3);
      Alcotest.(check int) "the middle turn keeps its newest 100" 100 (tool_rows_of 2);
      Alcotest.(check int) "the oldest turn keeps its conversation, not its tools" 0 (tool_rows_of 1);
      match messages with
      | first :: _ -> Alcotest.(check string) "the window still opens on the oldest user line" "u1" first.content
      | [] -> Alcotest.fail "expected non-empty window")

(* Both bounds at once, and each queue meeting a row the other bound already
   took out. A hundred light turns (two tool rows each) fill the conversation
   bound; thirty heavy turns (ten tool rows each) then push the oldest light
   turns out from the front, their tool rows with them, and push the tool
   bound past 300, which takes the remaining light tool rows. The window
   ends up with the newest fifty turns' conversation and exactly the heavy
   turns' 300 tool rows. *)
let test_window_keeps_whole_newest_turns_when_both_bounds_overflow () =
  let base_dir = temp_base_path "keeper-chat-store-both-bounds" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-both-bounds" in
      let light_turns = 100 in
      let heavy_turns = 30 in
      let tools_in turn = if turn <= light_turns then 2 else 10 in
      let turns = light_turns + heavy_turns in
      for turn = 1 to turns do
        K.append_turn ~base_dir ~keeper_name
          ~user_content:(Printf.sprintf "u%d" turn)
          ~user_attachments:[]
          ~tool_calls:
            (List.init (tools_in turn) (fun i ->
               { K.call_id = Printf.sprintf "t%d-%d" turn i
               ; execution_id = None
               ; call_name = "masc_msx_step"
               ; args = "{}"
               }))
          ~assistant_content:(Printf.sprintf "a%d" turn)
          ()
      done;
      let page = K.load_page ~base_dir ~keeper_name () in
      let expected =
        List.concat_map
          (fun turn ->
            let tools =
              if turn <= light_turns
              then []
              else List.init (tools_in turn) (fun i -> Printf.sprintf "tool t%d-%d" turn i)
            in
            (Printf.sprintf "user u%d" turn :: tools) @ [ Printf.sprintf "assistant a%d" turn ])
          (List.init 50 (fun index -> turns - 49 + index))
      in
      let describe (m : K.chat_message) =
        match m.tool_call_id with
        | Some id -> K.Role.to_label m.role ^ " " ^ id
        | None -> K.Role.to_label m.role ^ " " ^ m.content
      in
      Alcotest.(check (list string))
        "the newest fifty turns' conversation and the heavy turns' tool rows"
        expected (List.map describe page.K.messages);
      Alcotest.(check bool) "older rows were left out" true page.K.has_more)

let test_orphan_leading_tool_lines_trimmed () =
  let base_dir = temp_base_path "keeper-chat-store-orphan" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-orphan" in
      let path = chat_path ~base_dir ~keeper_name in
      write_file path
        ({|{"id":"orphan-tool","role":"tool","content":"{}","ts":1.0,"tool_call_id":"t0","tool_call_name":"Read"}|}
        ^ "\n"
        ^ {|{"id":"orphan-user","role":"user","content":"hi","ts":2.0}|} ^ "\n"
        ^ {|{"id":"orphan-assistant","role":"assistant","content":"yo","ts":2.0}|} ^ "\n");
      let messages = K.load ~base_dir ~keeper_name in
      Alcotest.(check (list string)) "leading orphan tool trimmed"
        [ "user"; "assistant" ] (roles messages))

let test_leading_failure_tool_batch_is_retained () =
  let base_dir = temp_base_path "keeper-chat-store-leading-failure-tools" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-leading-failure-tools" in
      (match
         K.append_request_failure_once ~base_dir ~keeper_name
           ~delivery_key:(failure_key "failed-tool-batch")
           ~content:"Keeper request failed: projection rejected"
           ~tool_calls:
             [ { K.call_id = "failure-call"
               ; execution_id = None; call_name = "Read"
               ; args = {|{"path":"lib/a.ml"}|}
               }
             ]
              ()
       with
       | Ok _ -> ()
       | Error detail -> Alcotest.fail detail);
      match K.load ~base_dir ~keeper_name with
      | [ tool; failure ] ->
        Alcotest.(check string) "tool row remains first" "tool"
          (K.Role.to_label tool.role);
        Alcotest.(check (option string)) "tool identity retained"
          (Some "failure-call") tool.tool_call_id;
        Alcotest.(check bool) "terminal row proves failure batch" true
          (K.Role.equal failure.role K.Role.Request_failure)
      | messages ->
        Alcotest.failf "expected failure tool batch, got roles [%s]"
          (String.concat "; " (roles messages)))

let test_identified_tool_only_history_is_not_trimmed () =
  let base_dir = temp_base_path "keeper-chat-store-identified-tool-only" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-identified-tool-only" in
      let request_id =
        match
          Keeper_chat_delivery_identity.Request_id.of_string
            "identified-tool-only"
        with
        | Ok request_id -> request_id
        | Error detail -> Alcotest.fail detail
      in
      let delivery_key =
        Keeper_chat_delivery_identity.Operation request_id
      in
      (match
         K.append_tool_calls_once ~base_dir ~keeper_name ~delivery_key
           ~tool_calls:
             [ { K.call_id = "call-only"
               ; execution_id = None; call_name = "Read"
               ; args = {|{"path":"lib/a.ml"}|}
               }
             ]
           ()
       with
       | Ok _ -> ()
       | Error detail -> Alcotest.fail detail);
      match K.load ~base_dir ~keeper_name with
      | [ tool ] ->
        Alcotest.(check string) "identified tool-only row survives" "tool"
          (K.Role.to_label tool.role);
        Alcotest.(check bool) "durable identity remains available" true
          (Option.is_some tool.delivery_provenance)
      | messages ->
        Alcotest.failf "expected one identified tool row, got %d"
          (List.length messages))

(* A lane larger than the tail-read bound must still
   yield exactly the window a full scan would — the bound only caps
   bytes read, never changes window semantics. 5,200 x ~1 KiB lines
   ≈ 5.3 MiB > the 4 MiB tail bound, so [load] starts mid-file. *)
let test_tail_bounded_load_matches_full_scan_window () =
  let base_dir = temp_base_path "keeper-chat-store-tail" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-tail" in
      let path = chat_path ~base_dir ~keeper_name in
      let padding = String.make 1000 'x' in
      let total = 5200 in
      let buf = Buffer.create (total * 1100) in
      for i = 1 to total do
        let role = if i mod 2 = 1 then "user" else "assistant" in
        let line =
          Yojson.Safe.to_string
            (`Assoc
               [ ("id", `String (Printf.sprintf "tail-%04d" i))
               ; ("role", `String role);
                 ("content", `String (Printf.sprintf "msg-%04d %s" i padding));
                 ("ts", `Float (float_of_int i));
               ])
        in
        Buffer.add_string buf line;
        Buffer.add_char buf '\n'
      done;
      write_file path (Buffer.contents buf);
      let messages = K.load ~base_dir ~keeper_name in
      Alcotest.(check int) "window is 100 primaries" 100 (List.length messages);
      let content_prefix (m : K.chat_message) = String.sub m.K.content 0 8 in
      (match messages with
       | first :: _ ->
           Alcotest.(check string) "window starts at line 5101"
             "msg-5101" (content_prefix first);
           Alcotest.(check string) "line 5101 is a user line" "user" (K.Role.to_label first.K.role)
       | [] -> Alcotest.fail "expected non-empty window");
      (match List.rev messages with
       | last :: _ ->
           Alcotest.(check string) "window ends at line 5200"
             "msg-5200" (content_prefix last);
           Alcotest.(check string) "line 5200 is an assistant line"
             "assistant" (K.Role.to_label last.K.role)
       | [] -> Alcotest.fail "expected non-empty window"))

(* Backward paging. Raw JSONL with controlled ts so the
   page boundaries are exact. *)
let write_numbered_lane ~path ~total ~pad_bytes =
  let padding = String.make pad_bytes 'x' in
  let buf = Buffer.create (total * (pad_bytes + 80)) in
  for i = 1 to total do
    Buffer.add_string buf
      (Yojson.Safe.to_string
         (`Assoc
            [ ("id", `String (Printf.sprintf "page-%04d" i))
            ; ("role", `String (if i mod 2 = 1 then "user" else "assistant"));
              ("content", `String (Printf.sprintf "msg-%04d %s" i padding));
              ("ts", `Float (float_of_int i));
            ]));
    Buffer.add_char buf '\n'
  done;
  write_file path (Buffer.contents buf)

let content_no (m : K.chat_message) =
  int_of_string (String.sub m.K.content 4 4)

(* A small page narrows the conversation, never the tool rows of a turn that
   fits the full window: a row pushed out by a smaller tool budget is older
   than nothing the next page reads, so it would be on no page at all. *)
let test_load_page_small_window_keeps_the_tool_rows_of_a_turn () =
  let base_dir = temp_base_path "keeper-chat-store-page-tools" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-page-tools" in
      let tools = 100 in
      let row ~id ~role ~ts extra =
        Yojson.Safe.to_string
          (`Assoc
             ([ ("id", `String id)
              ; ("role", `String role)
              ; ("content", `String "{}")
              ; ("ts", `Float ts)
              ]
             @ extra))
        ^ "\n"
      in
      let buf = Buffer.create 16384 in
      Buffer.add_string buf (row ~id:"u" ~role:"user" ~ts:1.0 []);
      for i = 1 to tools do
        Buffer.add_string buf
          (row
             ~id:(Printf.sprintf "t-%03d" i)
             ~role:"tool"
             ~ts:(1.0 +. float_of_int i)
             [ ("tool_call_id", `String (Printf.sprintf "toolu_%d" i))
             ; ("tool_call_name", `String "Read")
             ])
      done;
      Buffer.add_string buf
        (row ~id:"a" ~role:"assistant" ~ts:(float_of_int (tools + 2)) []);
      write_file (chat_path ~base_dir ~keeper_name) (Buffer.contents buf);
      let page =
        K.load_page ~base_dir ~keeper_name ~before:1000.0 ~max_total:100 ()
      in
      let tool_rows =
        List.filter
          (fun (m : K.chat_message) -> K.Role.equal m.K.role K.Role.Tool)
          page.K.messages
      in
      Alcotest.(check int) "every tool row of the turn is on the page" tools
        (List.length tool_rows))

let window_pool_jobs () =
  let open Yojson.Safe.Util in
  let lanes = Pool_wait.to_json () in
  [ "read"; "background" ]
  |> List.concat_map (fun lane -> lanes |> member lane |> member "by_name" |> to_list)
  |> List.filter (fun job ->
    String.ends_with ~suffix:"Keeper_chat_store_history_window.load_page"
      (job |> member "name" |> to_string))
  |> List.fold_left (fun total job -> total + (job |> member "count" |> to_int)) 0

(* The window is read by one pool job, a paged one too, and it is the window a
   read without a pool returns. *)
let test_load_page_reads_as_one_pool_job () =
  let base_dir = temp_base_path "keeper-chat-store-page-pool" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-page-pool" in
      write_numbered_lane
        ~path:(chat_path ~base_dir ~keeper_name)
        ~total:300 ~pad_bytes:0;
      let numbers (page : K.page) = List.map content_no page.K.messages, page.K.has_more in
      let newest () = numbers (K.load_page ~base_dir ~keeper_name ()) in
      let older () = numbers (K.load_page ~base_dir ~keeper_name ~before:250.0 ()) in
      let newest_in_place = newest () and older_in_place = older () in
      Eio_main.run @@ fun env ->
      Eio.Switch.run @@ fun sw ->
      Domain_pool_ref.set
        (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
      Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
      let window = Alcotest.(pair (list int) bool) in
      let before = window_pool_jobs () in
      Alcotest.check window "the newest window" newest_in_place (newest ());
      Alcotest.(check int) "one pool job" 1 (window_pool_jobs () - before);
      Alcotest.check window "an older window" older_in_place (older ());
      Alcotest.(check int) "one more pool job" 2 (window_pool_jobs () - before))

let test_load_page_walks_backward_small_file () =
  let base_dir = temp_base_path "keeper-chat-store-page-small" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-page-small" in
      write_numbered_lane
        ~path:(chat_path ~base_dir ~keeper_name)
        ~total:300 ~pad_bytes:0;
      (* Page 1: strictly older than ts 250 → window 150..249. *)
      let p1 = K.load_page ~base_dir ~keeper_name ~before:250.0 () in
      Alcotest.(check int) "window size" 100 (List.length p1.K.messages);
      Alcotest.(check int) "first" 150 (content_no (List.hd p1.K.messages));
      Alcotest.(check int) "last" 249
        (content_no (List.hd (List.rev p1.K.messages)));
      Alcotest.(check bool) "older rows remain" true p1.K.has_more;
      (* Page 2: walk with the oldest returned ts. *)
      let p2 = K.load_page ~base_dir ~keeper_name ~before:150.0 () in
      Alcotest.(check int) "page2 first" 50 (content_no (List.hd p2.K.messages));
      (* Final page: fewer rows than the window, nothing older. *)
      let p3 = K.load_page ~base_dir ~keeper_name ~before:50.0 () in
      Alcotest.(check int) "page3 size" 49 (List.length p3.K.messages);
      Alcotest.(check int) "page3 first" 1 (content_no (List.hd p3.K.messages));
      Alcotest.(check bool) "history exhausted" false p3.K.has_more;
      (* before older than everything → empty, exhausted. *)
      let p4 = K.load_page ~base_dir ~keeper_name ~before:1.0 () in
      Alcotest.(check int) "empty page" 0 (List.length p4.K.messages);
      Alcotest.(check bool) "empty page exhausted" false p4.K.has_more)

(* A smaller window takes fewer rows at the same user/assistant share, walks
   the same history in more pages, and the default is untouched. *)
let test_load_page_max_total_scales_the_window_and_walks_the_same_history () =
  let base_dir = temp_base_path "keeper-chat-store-page-limit" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-page-limit" in
      write_numbered_lane
        ~path:(chat_path ~base_dir ~keeper_name)
        ~total:300 ~pad_bytes:0;
      let default_page = K.load_page ~base_dir ~keeper_name ~before:250.0 () in
      let explicit_default =
        K.load_page ~base_dir ~keeper_name ~before:250.0 ~max_total:400 ()
      in
      Alcotest.(check (list string)) "an explicit 400 is the default window"
        (List.map (fun (m : K.chat_message) -> m.K.id) default_page.K.messages)
        (List.map (fun (m : K.chat_message) -> m.K.id) explicit_default.K.messages);
      let above = K.load_page ~base_dir ~keeper_name ~before:250.0 ~max_total:9999 () in
      Alcotest.(check int) "a limit above the window is the window" 100
        (List.length above.K.messages);
      (* 100 rows of a primaries-only lane: a quarter of the budget is the
         primary bound, so 25 rows come back. *)
      let small = K.load_page ~base_dir ~keeper_name ~before:250.0 ~max_total:100 () in
      Alcotest.(check int) "a 100-row budget keeps 25 primaries" 25
        (List.length small.K.messages);
      Alcotest.(check int) "it is the newest 25 before the cursor" 225
        (content_no (List.hd small.K.messages));
      Alcotest.(check bool) "older rows remain" true small.K.has_more;
      let tiny = K.load_page ~base_dir ~keeper_name ~before:250.0 ~max_total:0 () in
      Alcotest.(check int) "a zero limit still returns one row" 1
        (List.length tiny.K.messages);
      (* Walking with the small window reaches every row, once. *)
      let rec walk before acc =
        let page = K.load_page ~base_dir ~keeper_name ~before ~max_total:100 () in
        match page.K.messages with
        | [] -> acc
        | first :: _ as messages ->
            let acc = List.map content_no messages @ acc in
            if page.K.has_more then walk first.K.ts acc else acc
      in
      let seen = walk 301.0 [] |> List.sort compare in
      Alcotest.(check (list int)) "every row once, none repeated"
        (List.init 300 (fun i -> i + 1)) seen)

let test_load_page_binary_search_large_file () =
  let base_dir = temp_base_path "keeper-chat-store-page-large" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-page-large" in
      (* ~5.3 MiB: larger than both the 4 MiB window slice and the
         256 KiB probe, so find_cut's loop actually narrows. *)
      write_numbered_lane
        ~path:(chat_path ~base_dir ~keeper_name)
        ~total:5200 ~pad_bytes:1000;
      let p = K.load_page ~base_dir ~keeper_name ~before:5000.0 () in
      Alcotest.(check int) "window size" 100 (List.length p.K.messages);
      Alcotest.(check int) "first" 4900 (content_no (List.hd p.K.messages));
      Alcotest.(check int) "last" 4999
        (content_no (List.hd (List.rev p.K.messages)));
      Alcotest.(check bool) "older rows remain" true p.K.has_more;
      (* Tail mode on the same file reports more history too. *)
      let tail = K.load_page ~base_dir ~keeper_name () in
      Alcotest.(check int) "tail last" 5200
        (content_no (List.hd (List.rev tail.K.messages)));
      Alcotest.(check bool) "tail has_more" true tail.K.has_more)

let suites =
  [ ( "paging"
    , [ Alcotest.test_case "load_page walks backward (small file)" `Quick
            test_load_page_walks_backward_small_file
      ; Alcotest.test_case "load_page reads as one pool job" `Quick
            test_load_page_reads_as_one_pool_job
      ; Alcotest.test_case "load_page max_total scales the window" `Quick
            test_load_page_max_total_scales_the_window_and_walks_the_same_history
      ; Alcotest.test_case "load_page small window keeps a turn's tool rows"
            `Quick test_load_page_small_window_keeps_the_tool_rows_of_a_turn
      ; Alcotest.test_case "load_page binary search (large file)" `Quick
            test_load_page_binary_search_large_file
      ] )
  ; ( "window"
    , [ Alcotest.test_case "window counts primaries only" `Quick
            test_window_keeps_tool_lines_of_retained_turns
      ; Alcotest.test_case "window drops old tool lines before the conversation" `Quick
            test_window_drops_old_tool_lines_before_the_conversation
      ; Alcotest.test_case "window keeps whole newest turns when both bounds overflow" `Quick
            test_window_keeps_whole_newest_turns_when_both_bounds_overflow
      ; Alcotest.test_case "orphan leading tool lines trimmed" `Quick
            test_orphan_leading_tool_lines_trimmed
      ; Alcotest.test_case "leading failure tool batch is retained" `Quick
            test_leading_failure_tool_batch_is_retained
      ; Alcotest.test_case "identified tool-only history is retained" `Quick
            test_identified_tool_only_history_is_not_trimmed
      ; Alcotest.test_case "tail-bounded load matches full-scan window (RFC-0226 P2)"
            `Quick test_tail_bounded_load_matches_full_scan_window
      ; Alcotest.test_case "a transcript is read from its end back" `Quick
            test_transcript_reads_from_the_end_back
      ; Alcotest.test_case "an opening continues while its rows and policy stand" `Quick
            test_transcript_continues_until_its_rows_or_policy_change
      ] )
  ; ( "recent context"
    , [ Alcotest.test_case "recent context renders reply and tool evidence" `Quick
            test_recent_direct_context_renders_prior_reply_and_tool_evidence
      ; Alcotest.test_case "ordered direct tools leave room for the question" `Quick
            test_recent_direct_tool_sequences
      ; Alcotest.test_case "direct tools never cross delivery or execution boundaries" `Quick
            test_recent_direct_tool_boundaries
      ; Alcotest.test_case "recent context omits transport failure as reply" `Quick
            test_recent_direct_context_omits_transport_failure_as_self_reply
      ; Alcotest.test_case "recent context omits voice audio self echo" `Quick
            test_recent_direct_context_omits_voice_audio_self_echo
      ; Alcotest.test_case "recent context is owner-direct only" `Quick
            test_direct_owner_context_excludes_connector_turns
      ; Alcotest.test_case "unreadable rows separate contiguous tool slots" `Quick
            test_tool_gap
      ] )
  ]
