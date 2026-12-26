open Test_keeper_chat_store_fixture

module K = Masc.Keeper_chat_store
module B = Masc.Keeper_chat_blocks

let audio_path ~base_dir token =
  Filename.concat
    (Filename.concat (Common.masc_dir_from_base_path ~base_path:base_dir) "audio")
    (token ^ ".mp3")

let json_audio_expired = function
  | `Assoc fields -> (
      match List.assoc_opt "audio" fields with
      | Some (`Assoc audio_fields) -> (
          match List.assoc_opt "expired" audio_fields with
          | Some (`Bool b) -> b
          | _ -> false)
      | _ -> false)
  | _ -> false

(* The history endpoint marks audio clips as expired when the
   underlying MP3 has been reaped, so the dashboard can show a fallback
   instead of a broken native player. *)
let test_audio_clip_marked_expired_when_file_missing () =
  let base_dir = temp_base_path "keeper-chat-store-audio-expired" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-audio-expired" in
      let token = "voice-token-missing" in
      K.append_assistant_message_result ~base_dir ~keeper_name
        ~content:"I will say this out loud now."
        ~surface:(Masc.Surface_ref.Dashboard { session_id = None })
        ~audio:
          { K.token
          ; audio_url = None
          ; mime = "audio/mpeg"
          ; duration_sec = None
          ; message_text = "I will say this out loud now."
          ; device_id = None
          ; expired = false
          }
        () |> Result.get_ok |> ignore;
      let messages = K.load ~base_dir ~keeper_name in
      let rows = Yojson.Safe.Util.to_list (K.to_json_array ~base_dir messages) in
      Alcotest.(check int) "one json row" 1 (List.length rows);
      Alcotest.(check bool) "missing file marks clip expired" true
        (json_audio_expired (List.hd rows));
      (* Create the file and reload: the clip is no longer expired. *)
      let path = audio_path ~base_dir token in
      mkdir_p (Filename.dirname path);
      write_file path "mp3-bytes";
      let rows_present = Yojson.Safe.Util.to_list (K.to_json_array ~base_dir messages) in
      Alcotest.(check bool) "present file does not mark expired" false
        (json_audio_expired (List.hd rows_present)))

let test_audio_clip_expired_persists_roundtrip () =
  let base_dir = temp_base_path "keeper-chat-store-audio-expired-rt" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-audio-expired-rt" in
      let path = chat_path ~base_dir ~keeper_name in
      write_file path
        ({|{"id":"audio-redact","role":"assistant","content":"hello","ts":1.0,"audio":{|}
        ^ {|"token":"voice-token-rt","mime":"audio/mpeg","message_text":"hello","expired":true}|}
        ^ "}\n");
      match K.load ~base_dir ~keeper_name with
      | [ msg ] -> (
          match msg.K.audio with
          | Some a ->
              Alcotest.(check bool) "expired flag round-trips" true a.K.expired
          | None -> Alcotest.fail "audio field missing")
      | messages ->
          Alcotest.failf "expected 1 row, got %d" (List.length messages))

let test_audio_url_and_device_id_persist () =
  let base_dir = temp_base_path "keeper-chat-store-audio-url" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-audio-url" in
      K.append_assistant_message_result ~base_dir ~keeper_name
        ~content:"voice line"
        ~audio:
          { K.token = "voice-token-url"
          ; audio_url = Some "https://example.com/audio.mp3"
          ; mime = "audio/mpeg"
          ; duration_sec = Some 1.5
          ; message_text = "voice line"
          ; device_id = Some "device-42"
          ; expired = false
          }
        () |> Result.get_ok |> ignore;
      let raw = read_file (chat_path ~base_dir ~keeper_name) in
      Alcotest.(check bool) "audio_url persisted"
        true
        (String_util.contains_substring raw "\"audio_url\":\"https://example.com/audio.mp3\"");
      Alcotest.(check bool) "device_id persisted"
        true
        (String_util.contains_substring raw "\"device_id\":\"device-42\"");
      let messages = K.load ~base_dir ~keeper_name in
      match K.to_json_array messages with
      | `List [ `Assoc fields ] -> (
          match List.assoc_opt "audio" fields with
          | Some (`Assoc audio_fields) ->
              Alcotest.(check (option string)) "audio_url round-trips"
                (Some "https://example.com/audio.mp3")
                (Option.bind (List.assoc_opt "audio_url" audio_fields) (function
                   | `String s -> Some s | _ -> None));
              Alcotest.(check (option string)) "device_id round-trips"
                (Some "device-42")
                (Option.bind (List.assoc_opt "device_id" audio_fields) (function
                   | `String s -> Some s | _ -> None))
          | _ -> Alcotest.fail "audio field missing or malformed")
      | _ -> Alcotest.fail "expected one json row")

let test_invalid_audio_token_treated_as_expired () =
  let base_dir = temp_base_path "keeper-chat-store-audio-token" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-audio-token" in
      K.append_assistant_message_result ~base_dir ~keeper_name
        ~content:"voice line"
        ~audio:
          { K.token = "../../../etc/passwd"
          ; audio_url = None
          ; mime = "audio/mpeg"
          ; duration_sec = None
          ; message_text = "voice line"
          ; device_id = None
          ; expired = false
          }
        () |> Result.get_ok |> ignore;
      let messages = K.load ~base_dir ~keeper_name in
      let rows = Yojson.Safe.Util.to_list (K.to_json_array ~base_dir messages) in
      Alcotest.(check int) "one json row" 1 (List.length rows);
      Alcotest.(check bool) "invalid token marks clip expired" true
        (json_audio_expired (List.hd rows)))

(* backend-driven rich chat blocks. *)

let json_blocks = function
  | `Assoc fields -> (
      match List.assoc_opt "blocks" fields with
      | Some (`List items) -> Some items
      | _ -> None)
  | _ -> None

let test_assistant_row_gets_backend_blocks () =
  let base_dir = temp_base_path "keeper-chat-store-blocks" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-blocks" in
      K.append_turn ~base_dir ~keeper_name
        ~user_content:"show me"
        ~user_attachments:[]
        ~assistant_content:"Here is the shot.\n\n![shot](https://x.com/screen.png)\n\nSee https://x.com/post for context."
        ();
      let messages = K.load ~base_dir ~keeper_name in
      let asst = List.find (fun (m : K.chat_message) -> K.Role.equal m.role K.Role.Assistant) messages in
      Alcotest.(check bool) "assistant has blocks" true
        (Option.is_some asst.K.blocks);
      let rows = Yojson.Safe.Util.to_list (K.to_json_array messages) in
      let asst_json = List.find (fun row ->
        match row with
        | `Assoc fields -> (
            match List.assoc_opt "role" fields with
            | Some (`String "assistant") -> true
            | _ -> false)
        | _ -> false) rows in
      match json_blocks asst_json with
      | Some items -> Alcotest.(check int) "blocks serialized" 3 (List.length items)
      | None -> Alcotest.fail "assistant json missing blocks")

let test_user_and_tool_rows_have_no_blocks () =
  let base_dir = temp_base_path "keeper-chat-store-blocks-no-user" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-blocks-no-user" in
      K.append_turn ~base_dir ~keeper_name
        ~user_content:"https://x.com/post"
        ~user_attachments:[]
        ~tool_calls:[ { K.call_id = "t1"; execution_id = None; call_name = "Read"; args = "{}" } ]
        ~assistant_content:"done"
        ();
      let messages = K.load ~base_dir ~keeper_name in
      let user = List.find (fun (m : K.chat_message) -> K.Role.equal m.role K.Role.User) messages in
      let tool = List.find (fun (m : K.chat_message) -> K.Role.equal m.role K.Role.Tool) messages in
      Alcotest.(check bool) "user row has no blocks" true (user.K.blocks = None);
      Alcotest.(check bool) "tool row has no blocks" true (tool.K.blocks = None))

let test_blocks_roundtrip_and_drop_malformed () =
  let base_dir = temp_base_path "keeper-chat-store-blocks-rt" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-blocks-rt" in
      let path = chat_path ~base_dir ~keeper_name in
      write_file path
        ({|{"id":"block-redact","role":"assistant","content":"hello","ts":1.0,"blocks":[{|}
        ^ {|"t":"p","html":"hello"},{"t":"image","src":"https://x.com/a.png","cap":"a"},{|}
        ^ {|"t":"link","url":"https://x.com","title":"x.com","meta":"x.com"},{|}
        ^ {|"t":"unknown","x":1}]}|}
        ^ "\n");
      let messages = K.load ~base_dir ~keeper_name in
      match messages with
      | [ msg ] -> (
          match msg.K.blocks with
          | Some blocks -> Alcotest.(check int) "valid blocks kept, malformed dropped" 3 (List.length blocks)
          | None -> Alcotest.fail "blocks missing")
      | messages -> Alcotest.failf "expected 1 row, got %d" (List.length messages))

let test_to_json_array_appends_trace_block_to_assistant_turn () =
  let base_dir = temp_base_path "keeper-chat-store-turn-trace" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-turn-trace" in
      let tref = Ids.Turn_ref.make ~trace_id:"trace-ui" ~absolute_turn:12 in
      K.append_turn ~base_dir ~keeper_name ~user_content:"status"
        ~user_attachments:[]
        ~tool_calls:[ { K.call_id = "exec-1"; execution_id = None; call_name = "keeper_tasks_list"; args = "{}" } ]
        ~turn_ref:tref ~assistant_content:"done" ();
      let messages = K.load ~base_dir ~keeper_name in
      let trace_block_by_turn_ref turn_ref =
        if Ids.Turn_ref.equal turn_ref tref
        then
          Some
            (B.Trace
               {
                 omitted = 0;
                 trace =
                   [
                     B.Trace_think
                       {
                         text = "checking tasks";
                         content_withheld = false;
                         ts = Some "2026-07-01T00:00:00Z";
                         agent_core_block_index = None;
                       };
                     B.Trace_tool
                         {
                           name = "keeper_tasks_list";
                           tool_call_id = Some "provider-1";
                           execution_id =
                             Some (Ids.Execution_id.of_string "exec-1");
                           status = Some B.Trace_tool_ok;
                           dur = Some "1ms";
                         args = Some (`Assoc []);
                         result = Some (`Assoc [ ("ok", `Bool true) ]);
                         ts = Some "2026-07-01T00:00:01Z";
                         agent_core_block_index = None;
                       };
                   ];
               })
        else None
      in
      let rows =
        Yojson.Safe.Util.to_list
          (K.to_json_array ~trace_block_by_turn_ref messages)
      in
      let assistant =
        List.find
          (function
            | `Assoc fields -> (
                match List.assoc_opt "role" fields with
                | Some (`String "assistant") -> true
                | _ -> false)
            | _ -> false)
          rows
      in
      match json_blocks assistant with
      | Some blocks ->
        let last = List.nth blocks (List.length blocks - 1) in
        let open Yojson.Safe.Util in
        Alcotest.(check string) "trace block appended" "trace"
          (last |> member "t" |> to_string);
        Alcotest.(check int) "trace keeps thinking and tool" 2
          (last |> member "trace" |> to_list |> List.length)
      | None -> Alcotest.fail "assistant json missing blocks")

let assistant_row rows =
  List.find
    (function
      | `Assoc fields -> (
          match List.assoc_opt "role" fields with
          | Some (`String "assistant") -> true
          | _ -> false)
      | _ -> false)
    rows

let stream_contract_of row =
  let open Yojson.Safe.Util in
  member "stream_contract" row

let test_to_json_array_stream_contract_without_turn_ref () =
  let base_dir = temp_base_path "keeper-chat-store-stream-contract-unjoined" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-stream-contract-unjoined" in
      K.append_user_message ~base_dir ~keeper_name ~content:"unjoined hi" ();
      let rows =
        Yojson.Safe.Util.to_list
          (K.to_json_array (K.load ~base_dir ~keeper_name))
      in
      match rows with
      | [ row ] ->
          let open Yojson.Safe.Util in
          let contract = stream_contract_of row in
          Alcotest.(check string) "source" "keeper_chat_store"
            (contract |> member "source" |> to_string);
          Alcotest.(check string) "status" "history_without_turn_ref"
            (contract |> member "status" |> to_string);
          Alcotest.(check string) "delivery receipt absent" "no_delivery_receipt"
            (contract |> member "delivery_receipt" |> to_string);
          Alcotest.(check bool) "reason says no turn_ref" true
            (String_util.contains_substring
               (contract |> member "reason" |> to_string)
               "no persisted turn_ref")
      | other ->
          Alcotest.failf "expected one row, got %d" (List.length other))

let test_to_json_array_stream_contract_trace_join () =
  let base_dir = temp_base_path "keeper-chat-store-stream-contract-trace" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-stream-contract-trace" in
      let tref = Ids.Turn_ref.make ~trace_id:"trace-stream" ~absolute_turn:5 in
      K.append_turn ~base_dir ~keeper_name ~user_content:"inspect"
        ~user_attachments:[] ~turn_ref:tref ~assistant_content:"done" ();
      let trace_block_by_turn_ref turn_ref =
        if Ids.Turn_ref.equal turn_ref tref then
          Some
            (B.Trace
               { omitted = 0
               ; trace =
                   [ B.Trace_think
                       { text = "thinking";
                         content_withheld = false;
                         ts = Some "2026-07-05T00:00:00Z";
                         agent_core_block_index = None;
                       };
                   ];
               })
        else None
      in
      let rows =
        Yojson.Safe.Util.to_list
          (K.to_json_array ~trace_block_by_turn_ref
             (K.load ~base_dir ~keeper_name))
      in
      let contract = stream_contract_of (assistant_row rows) in
      let open Yojson.Safe.Util in
      Alcotest.(check string) "source" "backend_turn_trace"
        (contract |> member "source" |> to_string);
      Alcotest.(check string) "status" "backend_trace_join"
        (contract |> member "status" |> to_string);
      Alcotest.(check string) "turn_ref" "trace-stream#5"
        (contract |> member "turn_ref" |> to_string);
      Alcotest.(check string) "trace join is not delivery receipt"
        "no_delivery_receipt"
        (contract |> member "delivery_receipt" |> to_string);
      Alcotest.(check int) "trace event count" 1
        (contract |> member "trace_event_count" |> to_int))

let test_to_json_array_stream_contract_trace_unavailable () =
  let base_dir =
    temp_base_path "keeper-chat-store-stream-contract-no-trace"
  in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-stream-contract-no-trace" in
      let tref =
        Ids.Turn_ref.make ~trace_id:"trace-no-events" ~absolute_turn:9
      in
      K.append_turn ~base_dir ~keeper_name ~user_content:"inspect"
        ~user_attachments:[] ~turn_ref:tref ~assistant_content:"done" ();
      let trace_block_by_turn_ref _turn_ref = None in
      let rows =
        Yojson.Safe.Util.to_list
          (K.to_json_array ~trace_block_by_turn_ref
             (K.load ~base_dir ~keeper_name))
      in
      let contract = stream_contract_of (assistant_row rows) in
      let open Yojson.Safe.Util in
      Alcotest.(check string) "source" "keeper_chat_store"
        (contract |> member "source" |> to_string);
      Alcotest.(check string) "status" "history_without_stream_events"
        (contract |> member "status" |> to_string);
      Alcotest.(check string) "turn_ref" "trace-no-events#9"
        (contract |> member "turn_ref" |> to_string);
      Alcotest.(check string) "missing trace is not delivery receipt"
        "no_delivery_receipt"
        (contract |> member "delivery_receipt" |> to_string);
      Alcotest.(check bool) "reason says no retained trace" true
        (String_util.contains_substring
           (contract |> member "reason" |> to_string)
           "no retained trajectory/internal-history events"))

let json_string_list json =
  Yojson.Safe.Util.to_list json |> List.map Yojson.Safe.Util.to_string

let test_to_json_array_stream_contract_lifecycle_replay () =
  let base_dir =
    temp_base_path "keeper-chat-store-stream-contract-lifecycle"
  in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-stream-contract-lifecycle" in
      let tref =
        Ids.Turn_ref.make ~trace_id:"trace-lifecycle" ~absolute_turn:6
      in
      let stream_lifecycle =
        [ K.Run_started
        ; K.Text_message_start
        ; K.Text_message_end
        ; K.Run_finished
        ]
      in
      K.append_turn ~base_dir ~keeper_name ~user_content:"inspect"
        ~user_attachments:[]
        ~tool_calls:[ { K.call_id = "toolu_life"; execution_id = None; call_name = "Read"; args = "{}" } ]
        ~turn_ref:tref ~stream_lifecycle ~assistant_content:"done" ();
      (match K.load ~base_dir ~keeper_name with
       | [ user; tool; assistant ] ->
           Alcotest.(check bool) "user row carries no stream lifecycle" true
             (Option.is_none user.stream_lifecycle);
           Alcotest.(check bool) "tool row carries no stream lifecycle" true
             (Option.is_none tool.stream_lifecycle);
           Alcotest.(check (option (list string)))
             "stream lifecycle roundtrips on assistant row"
             (Some
                [ "RUN_STARTED"
                ; "TEXT_MESSAGE_START"
                ; "TEXT_MESSAGE_END"
                ; "RUN_FINISHED"
                ])
             (Option.map
                (List.map (fun event ->
                   match event with
                   | K.Run_started -> "RUN_STARTED"
                   | K.Text_message_start -> "TEXT_MESSAGE_START"
                   | K.Text_message_end -> "TEXT_MESSAGE_END"
                   | K.Run_finished -> "RUN_FINISHED"
                   | K.Run_error -> "RUN_ERROR"))
                assistant.stream_lifecycle)
       | messages ->
           Alcotest.failf "expected user/tool/assistant rows, got %d"
             (List.length messages));
      let trace_block_by_turn_ref turn_ref =
        if Ids.Turn_ref.equal turn_ref tref then
          Some
            (B.Trace
               { omitted = 0
               ; trace =
                   [ B.Trace_think
                       { text = "retained trace";
                         content_withheld = false;
                         ts = Some "2026-07-05T00:00:00Z";
                         agent_core_block_index = None;
                       };
                   ];
               })
        else None
      in
      let rows =
        Yojson.Safe.Util.to_list
          (K.to_json_array ~trace_block_by_turn_ref
             (K.load ~base_dir ~keeper_name))
      in
      let contract = stream_contract_of (assistant_row rows) in
      let open Yojson.Safe.Util in
      Alcotest.(check string) "source" "backend_stream_lifecycle"
        (contract |> member "source" |> to_string);
      Alcotest.(check string) "status" "backend_lifecycle_replay"
        (contract |> member "status" |> to_string);
      Alcotest.(check string) "terminal event" "RUN_FINISHED"
        (contract |> member "event_name" |> to_string);
      Alcotest.(check string) "lifecycle replay is server-side only"
        "server_lifecycle_replay_only"
        (contract |> member "delivery_receipt" |> to_string);
      Alcotest.(check (list string)) "lifecycle events"
        [ "RUN_STARTED"; "TEXT_MESSAGE_START"; "TEXT_MESSAGE_END"; "RUN_FINISHED" ]
        (json_string_list (contract |> member "lifecycle_events")))

let test_malformed_stream_lifecycle_reads_none () =
  let base_dir = temp_base_path "keeper-chat-store-lifecycle-bad" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-store-lifecycle-bad" in
      let path = chat_path ~base_dir ~keeper_name in
      let invalid_payload = Read_drop_reason.to_wire Read_drop_reason.Invalid_payload in
      let before = drop_value invalid_payload in
      write_file path
        ({|{"id":"bad-lifecycle","role":"assistant","content":"x","ts":1.0,"turn_ref":"trace-life#7","stream_lifecycle":["RUN_STARTED","NOT_A_REAL_EVENT"]}|}
        ^ "\n");
      (match K.load ~base_dir ~keeper_name with
       | [ m ] ->
           Alcotest.(check bool) "malformed lifecycle reads as None" true
             (Option.is_none m.stream_lifecycle);
           Alcotest.(check bool) "turn_ref still parsed" true
             (Option.is_some m.turn_ref)
       | messages ->
           Alcotest.failf "expected 1 message, got %d" (List.length messages));
      Alcotest.(check (float 0.001)) "drop counted as invalid payload"
        1.0
        (drop_value invalid_payload -. before))

let suites =
  [ ( "audio expiry"
    , [ Alcotest.test_case "missing file marks clip expired" `Quick
            test_audio_clip_marked_expired_when_file_missing
      ; Alcotest.test_case "expired flag round-trips" `Quick
            test_audio_clip_expired_persists_roundtrip
      ; Alcotest.test_case "audio_url and device_id persist" `Quick
            test_audio_url_and_device_id_persist
      ; Alcotest.test_case "invalid audio token treated as expired" `Quick
            test_invalid_audio_token_treated_as_expired
      ] )
  ; ( "blocks and stream contract"
    , [ Alcotest.test_case "assistant row gets backend blocks" `Quick
            test_assistant_row_gets_backend_blocks
      ; Alcotest.test_case "user and tool rows have no blocks" `Quick
            test_user_and_tool_rows_have_no_blocks
      ; Alcotest.test_case "blocks roundtrip and malformed dropped" `Quick
            test_blocks_roundtrip_and_drop_malformed
      ; Alcotest.test_case "assistant history appends trace block" `Quick
            test_to_json_array_appends_trace_block_to_assistant_turn
      ; Alcotest.test_case "history stream contract marks no turn_ref" `Quick
            test_to_json_array_stream_contract_without_turn_ref
      ; Alcotest.test_case "history stream contract joins turn trace" `Quick
            test_to_json_array_stream_contract_trace_join
      ; Alcotest.test_case "history stream contract marks missing trace" `Quick
            test_to_json_array_stream_contract_trace_unavailable
      ; Alcotest.test_case "history stream contract replays durable lifecycle" `Quick
            test_to_json_array_stream_contract_lifecycle_replay
      ; Alcotest.test_case "malformed stream lifecycle reads as None" `Quick
            test_malformed_stream_lifecycle_reads_none
      ] )
  ]
