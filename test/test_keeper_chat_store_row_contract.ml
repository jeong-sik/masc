open Test_keeper_chat_store_fixture

module K = Masc.Keeper_chat_store
module B = Masc.Keeper_chat_blocks

let test_strict_row_from_parsed_json_contract () =
  let module Rows = Masc.Keeper_chat_store_transcript_rows in
  let module Decode = Masc.Keeper_chat_store_line_decode in
  let path = "captured-chat-row.jsonl" in
  let redaction = Masc.Keeper_secret_redaction.empty in
  let position = Rows.Byte_offset 17 in
  let json authority = `Assoc
    ["id",`String "original-row";"role",`String "user";"content",`String "original text";
     "ts",`Float 2.0;"speaker_authority",`String authority] in
  let read json = Rows.parse_transcript_json_strict ~path ~redaction ~position json in
  (match read (json "owner") with
   | `Message message ->
     Alcotest.(check string) "original identity" "original-row" message.K.id;
     Alcotest.(check string) "original content" "original text" message.content;
     Alcotest.(check bool) "typed speaker authority survives" true
       (Option.exists (fun speaker -> speaker.K.speaker_authority = K.Owner) message.speaker)
   | `Unreadable error -> Alcotest.fail (Decode.strict_decode_error_to_string error));
  (match read (json "admin") with
   | `Unreadable {location;cause=Decode.Unknown_speaker_authority "admin"} ->
     Alcotest.(check string) "byte location is retained" "captured-chat-row.jsonl at byte 17" location
   | `Unreadable error -> Alcotest.fail (Decode.strict_decode_error_to_string error)
   | `Message _ -> Alcotest.fail "parsed JSON accepted unknown authority");
  (match read `Null with
   | `Unreadable {cause=Decode.Invalid_row_contract _;_} -> ()
   | `Unreadable error -> Alcotest.fail (Decode.strict_decode_error_to_string error)
   | `Message _ -> Alcotest.fail "parsed JSON accepted an unreadable row");
  (match Rows.parse_transcript_row_strict ~path ~redaction ~position " \t " with
   | `Blank -> ()
   | `Message _ | `Unreadable _ -> Alcotest.fail "the text reader lost its blank-row behavior");
  match Rows.parse_transcript_row_strict ~path ~redaction ~position "{invalid-json" with
  | `Unreadable {cause=Decode.Invalid_row_contract _;_} -> ()
  | `Unreadable error -> Alcotest.fail (Decode.strict_decode_error_to_string error)
  | `Message _ | `Blank -> Alcotest.fail "the text reader accepted malformed JSON"

let test_load_records_malformed_row_drops () =
  let base_dir = temp_base_path "keeper-chat-store-drops" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-drop" in
      let path = chat_path ~base_dir ~keeper_name in
      let syntax_error = Read_drop_reason.to_wire Read_drop_reason.Json_syntax_error in
      let invalid_payload = Read_drop_reason.to_wire Read_drop_reason.Invalid_payload in
      let before_syntax_error = drop_value syntax_error in
      let before_invalid_payload = drop_value invalid_payload in
      write_file path
        (String.concat "\n"
           [
             Yojson.Safe.to_string
               (`Assoc
                  [ ("id", `String "valid-user")
                  ; ("role", `String "user");
                    ("content", `String "hello");
                    ("ts", `Float 1.0);
                  ]);
             "{not-json";
             Yojson.Safe.to_string (`Assoc [("role", `String "assistant")]);
             Yojson.Safe.to_string
               (`Assoc
                  [ ("id", `String "valid-assistant")
                  ; ("role", `String "assistant");
                    ("content", `String "world");
                    ("ts", `Float 2.0);
                  ]);
           ]
        ^ "\n");
      let messages = K.load ~base_dir ~keeper_name in
      Alcotest.(check int) "valid messages survive" 2 (List.length messages);
      Alcotest.(check (list string)) "content order"
        [ "hello"; "world" ]
        (List.map (fun (msg : K.chat_message) -> msg.content) messages);
      Alcotest.(check (float 0.001)) "malformed json increments json syntax error"
        1.0
        (drop_value syntax_error -. before_syntax_error);
      Alcotest.(check (float 0.001)) "missing content increments invalid payload"
        1.0
        (drop_value invalid_payload -. before_invalid_payload))

let test_load_all_result_rejects_malformed_row () =
  let base_dir = temp_base_path "keeper-chat-store-strict-load" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-strict-load" in
      let path = chat_path ~base_dir ~keeper_name in
      write_file path
        (Yojson.Safe.to_string
           (`Assoc
              [ "id", `String "valid-user"
              ; "role", `String "user"
              ; "content", `String "hello"
              ; "ts", `Float 1.0
              ])
         ^ "\n{not-json\n");
      match K.load_all_result ~base_dir ~keeper_name with
      | Ok _ -> Alcotest.fail "strict load accepted a malformed row"
      | Error error ->
        Alcotest.(check string)
          "error identifies the unreadable row"
          (Printf.sprintf "%s:2 unreadable chat row" path)
          (K.strict_decode_error_to_string error))
;;

let test_load_all_result_speaker_authority_contract () =
  let base_dir = temp_base_path "keeper-chat-store-strict-authority" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-strict-authority" in
      let path = chat_path ~base_dir ~keeper_name in
      write_file path
        ({|{"id":"valid-authority","role":"user","content":"owned","ts":1.0,"speaker_authority":"owner"}|}
         ^ "\n"
         ^ {|{"id":"missing-authority","role":"user","content":"historical","ts":2.0}|}
         ^ "\n");
      (match K.load_all_result ~base_dir ~keeper_name with
       | Error error ->
         Alcotest.failf "strict load rejected valid rows: %s"
           (K.strict_decode_error_to_string error)
       | Ok [ valid; historical ] ->
         (match valid.K.speaker with
          | Some speaker ->
            Alcotest.(check string)
              "known authority remains typed"
              "owner"
              (K.authority_label speaker.K.speaker_authority)
          | None -> Alcotest.fail "known authority lost its speaker");
         Alcotest.(check bool)
           "missing authority remains compatible"
           true
           (Option.is_none historical.K.speaker)
       | Ok messages ->
         Alcotest.failf "expected two strict rows, got %d" (List.length messages));
      write_file path
        ({|{"id":"missing-authority","role":"user","content":"identified","ts":3.0,"speaker_id":"speaker-7"}|}
         ^ "\n");
      (match K.load_all_result ~base_dir ~keeper_name with
       | Ok _ -> Alcotest.fail "strict load accepted speaker identity without authority"
       | Error error ->
         Alcotest.(check string)
           "identity requires typed authority"
           (Printf.sprintf
              "%s:1 speaker_id/speaker_name without speaker_authority"
              path)
           (K.strict_decode_error_to_string error));
      write_file path
        ({|{"id":"valid-before","role":"user","content":"before","ts":3.0,"speaker_authority":"owner"}|}
         ^ "\n"
         ^ {|{"id":"unknown-authority","role":"user","content":"unknown","ts":4.0,"speaker_authority":"admin"}|}
         ^ "\n"
         ^ {|{"id":"valid-after","role":"user","content":"after","ts":5.0,"speaker_authority":"external"}|}
         ^ "\n");
      (match K.load_all ~base_dir ~keeper_name with
       | [ before; unknown; after ] ->
         Alcotest.(check (list string))
           "permissive load keeps every row"
           [ "before"; "unknown"; "after" ]
           [ before.K.content; unknown.K.content; after.K.content ];
         Alcotest.(check bool)
           "unknown authority stays unresolved"
           true
           (Option.is_none unknown.K.speaker)
       | messages ->
         Alcotest.failf
           "permissive load dropped a mixed row: got %d"
           (List.length messages));
      match K.load_all_result ~base_dir ~keeper_name with
      | Ok _ -> Alcotest.fail "strict load accepted unknown speaker authority"
      | Error error ->
        Alcotest.(check string)
          "mixed strict load fails at the typed authority error"
          (Printf.sprintf "%s:2 unknown speaker_authority %S" path "admin")
          (K.strict_decode_error_to_string error))
;;

(* A persisted surface is the row's only routing identity. A row whose
   surface does not decode must not read as a direct (unscoped) row: the
   permissive readers drop it and count the drop, so it cannot leak into
   global history; the Librarian's counterpart reader uses
   [load_all_result] and moves its cursor past what it returns, so the
   same row stops it rather than being recorded with the wrong channel. *)
let test_load_all_result_rejects_invalid_surface () =
  let base_dir = temp_base_path "keeper-chat-store-strict-surface" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-strict-surface" in
      let path = chat_path ~base_dir ~keeper_name in
      let invalid_payload = Read_drop_reason.to_wire Read_drop_reason.Invalid_payload in
      write_file path
        ({|{"id":"valid-surface","role":"user","content":"routed","ts":1.0,"speaker_authority":"external","surface":{"kind":"slack","channel_id":"C1"}}|}
         ^ "\n"
         ^ {|{"id":"invalid-surface","role":"user","content":"unrouted","ts":2.0,"speaker_authority":"external","surface":{"kind":"carrier-pigeon"}}|}
         ^ "\n");
      let ids messages = List.map (fun (m : K.chat_message) -> m.K.id) messages in
      let before_load = drop_value invalid_payload in
      (match K.load ~base_dir ~keeper_name with
       | [ routed ] ->
         Alcotest.(check string)
           "global history keeps only the routed row"
           "valid-surface"
           routed.K.id;
         Alcotest.(check bool)
           "the kept row carries its decoded surface"
           true
           (Option.is_some routed.K.surface)
       | messages ->
         Alcotest.failf
           "global history kept an undecodable surface row: [%s]"
           (String.concat "; " (ids messages)));
      Alcotest.(check (float 0.001))
        "the dropped surface row is counted as a read drop"
        1.0
        (drop_value invalid_payload -. before_load);
      Alcotest.(check (list string))
        "permissive load_all drops the undecodable surface row"
        [ "valid-surface" ]
        (ids (K.load_all ~base_dir ~keeper_name));
      match K.load_all_result ~base_dir ~keeper_name with
      | Ok _ -> Alcotest.fail "strict load accepted a surface it could not decode"
      | Error error ->
        Alcotest.(check string)
          "strict load names the surface row"
          (Printf.sprintf
             "%s:2 invalid surface field: unknown surface kind carrier-pigeon"
             path)
          (K.strict_decode_error_to_string error))
;;

let test_append_turn_roundtrip () =
  let base_dir = temp_base_path "keeper-chat-store-turn" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-turn" in
      K.append_turn ~base_dir ~keeper_name
        ~user_content:"run the checks"
        ~user_attachments:[]
        ~tool_calls:
          [
            { K.call_id = " toolu_1 "; execution_id = None; call_name = "Read"; args = {|{"path":"x"}|} };
            (* Empty args normalise to "{}"; an unnamed provider call keeps no
               provider id and uses only its typed delivery ordinal. *)
            { K.call_id = ""; execution_id = None; call_name = "masc_status"; args = "  " };
          ]
        ~surface:(Masc.Surface_ref.Dashboard { session_id = None })
        ~assistant_content:"all green"
        ();
      let messages = K.load ~base_dir ~keeper_name in
      Alcotest.(check (list string)) "turn line order"
        [ "user"; "tool"; "tool"; "assistant" ]
        (roles messages);
      let tool1 = List.nth messages 1 in
      let tool2 = List.nth messages 2 in
      let asst = List.nth messages 3 in
      Alcotest.(check (option string)) "tool id persisted"
        (Some " toolu_1 ") tool1.tool_call_id;
      Alcotest.(check (option string)) "tool name persisted"
        (Some "Read") tool1.tool_call_name;
      Alcotest.(check string) "tool args persisted" {|{"path":"x"}|} tool1.content;
      (* Was [Some "tc-1"]. The positional fallback made this writer disagree
         with the log writer, which answers the same absence by omitting the
         field, so the dashboard join — matching on that id alone — could
         never pair the two rows and the step stayed pending (#21894). A call
         the provider did not name has no id to record. The delivery slot
         still resolves positionally; only the recorded field changed. *)
      Alcotest.(check (option string)) "an unnamed tool call records no id"
        None tool2.tool_call_id;
      Alcotest.(check string) "empty args normalised" "{}" tool2.content;
      Alcotest.(check (option string)) "surface label derives on every line"
        (Some "dashboard")
        (Option.map Masc.Surface_ref.lane_label asst.surface);
      Alcotest.(check (option string)) "assistant has no tool id"
        None asst.tool_call_id)

let test_tool_only_continuations_do_not_fabricate_assistant_rows () =
  let base_dir = temp_base_path "keeper-chat-tool-only" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-tool-only" in
      let tool_calls =
        [ { K.call_id = "call-1"; execution_id = None; call_name = "Read"; args = {|{"path":"x"}|} } ]
      in
      K.append_user_message ~base_dir ~keeper_name ~content:"inspect x" ();
      for _ = 1 to 2 do
        match K.append_tool_calls_result ~base_dir ~keeper_name ~tool_calls () with
        | Ok () -> ()
        | Error error -> Alcotest.fail error
      done;
      let history = K.load ~base_dir ~keeper_name in
      Alcotest.(check (list string)) "only durable user/tool rows"
        [ "user"; "tool"; "tool" ]
        (roles history);
      Alcotest.(check bool) "no fabricated assistant row" false
        (List.exists
           (fun (message : K.chat_message) ->
              K.Role.equal message.role K.Role.Assistant)
           history))

let test_structured_only_assistant_row_survives_reload () =
  let base_dir = temp_base_path "keeper-chat-structured-only" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-structured-only" in
      K.append_assistant_message_result ~base_dir ~keeper_name ~content:""
        ~blocks:[ B.Image { src = "https://example.com/generated.png"; cap = None; mime_type = None } ]
        () |> Result.get_ok |> ignore;
      match K.load ~base_dir ~keeper_name with
      | [ assistant ] ->
        Alcotest.(check string) "empty text is retained" "" assistant.content;
        Alcotest.(check bool) "structured payload is retained" true
          (Option.exists (fun blocks -> blocks <> []) assistant.blocks)
      | messages ->
        Alcotest.failf "expected one structured-only row, got %d"
          (List.length messages))

let test_missing_id_rows_are_rejected () =
  let base_dir = temp_base_path "keeper-chat-store-missing-id" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-missing-id" in
      let path = chat_path ~base_dir ~keeper_name in
      write_file path
        ({|{"role":"user","content":"hello","ts":1.0}|} ^ "\n"
        ^ {|{"role":"assistant","content":"world","ts":1.0}|} ^ "\n");
      Alcotest.(check int) "rows without current id are dropped" 0
        (K.load ~base_dir ~keeper_name |> List.length))

(* [encode_line] always writes a float [ts]; a row without one cannot be
   ordered, paged or joined, so the reader drops it as an invalid payload
   instead of stamping it with a default. *)
let test_rows_without_float_ts_are_dropped_and_counted () =
  let base_dir = temp_base_path "keeper-chat-store-missing-ts" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-missing-ts" in
      let path = chat_path ~base_dir ~keeper_name in
      let invalid_payload = Read_drop_reason.to_wire Read_drop_reason.Invalid_payload in
      let before = drop_value invalid_payload in
      write_file path
        ({|{"id":"no-ts","role":"user","content":"hello"}|} ^ "\n"
        ^ {|{"id":"string-ts","role":"assistant","content":"world","ts":"1.0"}|} ^ "\n"
        ^ {|{"id":"int-ts","role":"user","content":"again","ts":1}|} ^ "\n"
        ^ {|{"id":"float-ts","role":"assistant","content":"kept","ts":2.0}|} ^ "\n");
      (match K.load ~base_dir ~keeper_name with
       | [ m ] ->
           Alcotest.(check string) "only the float-ts row loads" "float-ts" m.K.id;
           Alcotest.(check (float 0.0)) "ts reads back as written" 2.0 m.K.ts
       | messages ->
           Alcotest.failf "expected one row, got %d" (List.length messages));
      Alcotest.(check (float 0.0)) "each ts-less row is one invalid_payload drop"
        (before +. 3.0) (drop_value invalid_payload))

(* R3: every persisted row carries a producer-assigned id that is
   non-empty, unique within a turn, and stable across reloads. *)
let test_message_id_minted_unique_and_stable () =
  let base_dir = temp_base_path "keeper-chat-store-id" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-id" in
      K.append_turn ~base_dir ~keeper_name ~user_content:"run the checks"
        ~user_attachments:[] ~assistant_content:"all green" ();
      let ids_of () =
        List.map (fun (m : K.chat_message) -> m.id) (K.load ~base_dir ~keeper_name)
      in
      let ids = ids_of () in
      List.iter
        (fun id ->
          Alcotest.(check bool) "row id is non-empty" true (String.length id > 0))
        ids;
      Alcotest.(check int) "ids are unique across the turn" (List.length ids)
        (List.length (List.sort_uniq String.compare ids));
      Alcotest.(check (list string)) "ids stable across reloads" ids (ids_of ()))

(* R3: the /chat/history payload surfaces the id so the dashboard keys off
   it instead of synthesising one. *)
let test_to_json_array_exposes_id () =
  let base_dir = temp_base_path "keeper-chat-store-id-json" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-id-json" in
      K.append_user_message ~base_dir ~keeper_name ~content:"hi" ();
      match K.to_json_array (K.load ~base_dir ~keeper_name) with
      | `List (`Assoc fields :: _) ->
          Alcotest.(check bool) "payload row carries an id" true
            (List.mem_assoc "id" fields)
      | _ -> Alcotest.fail "expected a non-empty json array of assoc rows")

(* The dashboard /chat/history cache keys freshness off [chat_path]'s
   (mtime, size): the store is append-only, so every persisted message
   must grow the file. Size is the load-bearing component (mtime
   granularity can collapse two appends into one clock tick). *)
let test_chat_path_size_grows_on_append () =
  let base_dir = temp_base_path "keeper-chat-store-path-freshness" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-path-freshness" in
      let path = K.chat_path ~base_dir ~keeper_name in
      Alcotest.(check bool) "path names the keeper's jsonl" true
        (Filename.basename path = keeper_name ^ ".jsonl");
      K.append_user_message ~base_dir ~keeper_name ~content:"first" ();
      Alcotest.(check bool) "append creates the file at chat_path" true
        (Sys.file_exists path);
      let size_after_first = (Unix.stat path).Unix.st_size in
      K.append_user_message ~base_dir ~keeper_name ~content:"second" ();
      let size_after_second = (Unix.stat path).Unix.st_size in
      Alcotest.(check bool) "second append strictly grows the file" true
        (size_after_second > size_after_first))

(* Speaker identity round-trips on the user line only. *)

let speaker_label (msg : K.chat_message) =
  match msg.speaker with
  | None -> "absent"
  | Some sp -> K.authority_label sp.speaker_authority

let test_speaker_external_roundtrip () =
  let base_dir = temp_base_path "keeper-chat-store-speaker-ext" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-speaker-ext" in
      K.append_turn ~base_dir ~keeper_name
        ~user_content:"hello from discord"
        ~user_attachments:[]
        ~surface:(Masc.Surface_ref.Gate { label = "discord"; address = [] })
        ~speaker:
          { K.speaker_id = Some "98791450001";
            speaker_name = Some "minsu";
            speaker_authority = K.External }
        ~assistant_content:"hi minsu"
        ();
      match K.load ~base_dir ~keeper_name with
      | [ user; assistant ] ->
          (match user.speaker with
           | Some sp ->
               Alcotest.(check (option string)) "speaker id persisted"
                 (Some "98791450001") sp.K.speaker_id;
               Alcotest.(check (option string)) "speaker name persisted"
                 (Some "minsu") sp.K.speaker_name;
               Alcotest.(check string) "authority external"
                 "external" (K.authority_label sp.K.speaker_authority)
           | None -> Alcotest.fail "user line lost its speaker");
          Alcotest.(check string) "assistant line carries no speaker"
            "absent" (speaker_label assistant)
      | messages ->
          Alcotest.failf "expected 2 messages, got %d" (List.length messages))

(* An inbound line recorded at delivery time stands alone —
   no paired assistant turn — and a later reply-path assistant append
   joins it on the same lane without duplicating the user line. *)
let test_append_user_message_roundtrip () =
  let base_dir = temp_base_path "keeper-chat-store-ambient" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-ambient" in
      K.append_user_message ~base_dir ~keeper_name
        ~content:"two humans chatting, no mention"
        ~surface:(Masc.Surface_ref.Gate { label = "discord"; address = [] })
        ~conversation_id:"discord:guild-1:channel:chan-7"
        ~external_message_id:"msg-7"
        ~speaker:
          { K.speaker_id = Some "55501";
            speaker_name = Some "jane";
            speaker_authority = K.External }
        ();
      K.append_assistant_message_result ~base_dir ~keeper_name
        ~content:"reply recorded separately"
        ~surface:(Masc.Surface_ref.Gate { label = "discord"; address = [] })
        ~conversation_id:"discord:guild-1:channel:chan-7" () |> Result.get_ok |> ignore;
      match K.load ~base_dir ~keeper_name with
      | [ user; assistant ] ->
          Alcotest.(check string) "lone user line first" "user" (K.Role.to_label user.K.role);
          Alcotest.(check string) "content"
            "two humans chatting, no mention" user.K.content;
          Alcotest.(check (option string)) "surface-derived label"
            (Some "discord")
            (Option.map Masc.Surface_ref.lane_label user.K.surface);
          Alcotest.(check (option string)) "conversation id"
            (Some "discord:guild-1:channel:chan-7") user.K.conversation_id;
          Alcotest.(check (option string)) "external message id"
            (Some "msg-7") user.K.external_message_id;
          (match user.speaker with
           | Some sp ->
               Alcotest.(check (option string)) "speaker id"
                 (Some "55501") sp.K.speaker_id;
               Alcotest.(check (option string)) "speaker name"
                 (Some "jane") sp.K.speaker_name;
               Alcotest.(check string) "authority external"
                 "external" (K.authority_label sp.K.speaker_authority)
           | None -> Alcotest.fail "ambient user line lost its speaker");
          Alcotest.(check string) "assistant joins the lane"
            "assistant" (K.Role.to_label assistant.K.role);
          Alcotest.(check (option string)) "assistant conversation id"
            (Some "discord:guild-1:channel:chan-7") assistant.K.conversation_id;
          Alcotest.(check (option string)) "assistant has no inbound message id"
            None assistant.K.external_message_id;
          Alcotest.(check string) "no duplicated user line"
            "reply recorded separately" assistant.K.content;
          let json_rows = K.to_json_array [ user; assistant ] in
          (match Yojson.Safe.Util.to_list json_rows with
          | user_json :: assistant_json :: _ ->
              Alcotest.(check string) "json conversation id"
                "discord:guild-1:channel:chan-7"
                Yojson.Safe.Util.(
                  user_json |> member "conversation_id" |> to_string);
              Alcotest.(check string) "json external message id" "msg-7"
                Yojson.Safe.Util.(
                  user_json |> member "external_message_id" |> to_string);
              Alcotest.(check string) "json assistant conversation id"
                "discord:guild-1:channel:chan-7"
                Yojson.Safe.Util.(
                  assistant_json |> member "conversation_id" |> to_string);
              Alcotest.(check bool) "json assistant omits inbound message id" true
                Yojson.Safe.Util.(
                  assistant_json |> member "external_message_id" = `Null);
              (* The typed surface must survive the read-serve emitter so the
                 dashboard rebuilds the connector deep-link on reload. *)
              let user_surface = Yojson.Safe.Util.member "surface" user_json in
              Alcotest.(check bool) "json omits duplicate source label" true
                Yojson.Safe.Util.(user_json |> member "source" = `Null);
              Alcotest.(check bool) "json user row carries structured surface"
                true (user_surface <> `Null);
              (match Masc.Surface_ref.of_json user_surface with
               | Ok s ->
                   Alcotest.(check string)
                     "surface round-trips to the discord gate lane" "discord"
                     (Masc.Surface_ref.lane_label s)
               | Error e ->
                   Alcotest.failf "surface did not round-trip from json: %s" e)
          | rows ->
              Alcotest.failf "expected 2 json rows, got %d"
                (List.length rows))
      | messages ->
          Alcotest.failf "expected 2 messages, got %d" (List.length messages))

let test_speaker_owner_roundtrip () =
  let base_dir = temp_base_path "keeper-chat-store-speaker-own" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-speaker-own" in
      K.append_turn ~base_dir ~keeper_name
        ~user_content:"deploy it"
        ~user_attachments:[]
        ~surface:(Masc.Surface_ref.Dashboard { session_id = None })
        ~speaker:
          { K.speaker_id = None;
            speaker_name = None;
            speaker_authority = K.Owner }
        ~assistant_content:"deploying"
        ();
      match K.load ~base_dir ~keeper_name with
      | [ user; _assistant ] -> (
          match user.speaker with
          | Some sp ->
              Alcotest.(check (option string)) "owner has no id"
                None sp.K.speaker_id;
              Alcotest.(check string) "authority owner"
                "owner" (K.authority_label sp.K.speaker_authority)
          | None -> Alcotest.fail "owner speaker lost")
      | messages ->
          Alcotest.failf "expected 2 messages, got %d" (List.length messages))

(* An agent session's line keeps its own authority and the name it gave
   (#55106); it does not read back as the operator's. *)
let test_speaker_agent_session_roundtrip () =
  let base_dir = temp_base_path "keeper-chat-store-speaker-agent" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-speaker-agent" in
      K.append_turn ~base_dir ~keeper_name
        ~user_content:"please review"
        ~user_attachments:[]
        ~surface:Masc.Surface_ref.Agent
        ~speaker:(K.agent_session_speaker "codex-session")
        ~assistant_content:"reviewing"
        ();
      match K.load ~base_dir ~keeper_name with
      | [ user; _assistant ] -> (
          match user.speaker with
          | Some sp ->
              Alcotest.(check (option string)) "agent session name persisted"
                (Some "codex-session") sp.K.speaker_id;
              Alcotest.(check string) "authority agent_session"
                "agent_session" (K.authority_label sp.K.speaker_authority)
          | None -> Alcotest.fail "agent session speaker lost")
      | messages ->
          Alcotest.failf "expected 2 messages, got %d" (List.length messages))

let test_unknown_speaker_authority_reported_not_guessed () =
  let base_dir = temp_base_path "keeper-chat-store-speaker-bad" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-speaker-bad" in
      let path = chat_path ~base_dir ~keeper_name in
      let invalid_payload = Read_drop_reason.to_wire Read_drop_reason.Invalid_payload in
      let before = drop_value invalid_payload in
      write_file path
        ({|{"id":"unknown-authority","role":"user","content":"hi","ts":1.0,"speaker_id":"x","speaker_authority":"admin"}|}
        ^ "\n");
      (match K.load ~base_dir ~keeper_name with
       | [ user ] ->
           Alcotest.(check string)
             "unknown authority yields no speaker, row kept"
             "absent" (speaker_label user)
       | messages ->
           Alcotest.failf "expected 1 message, got %d" (List.length messages));
      Alcotest.(check (float 0.001)) "unknown authority counted as drop"
        1.0
        (drop_value invalid_payload -. before))

let test_unknown_role_row_dropped () =
  (* A role label outside the closed sum cannot participate
     in lane semantics; the row is dropped and reported, never defaulted. *)
  let base_dir = temp_base_path "keeper-chat-store-role-bad" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-role-bad" in
      let path = chat_path ~base_dir ~keeper_name in
      let invalid_payload = Read_drop_reason.to_wire Read_drop_reason.Invalid_payload in
      let before = drop_value invalid_payload in
      write_file path
        ({|{"id":"role-user","role":"user","content":"hi","ts":1.0}|} ^ "\n"
        ^ {|{"id":"role-unknown","role":"operator","content":"injected","ts":2.0}|} ^ "\n"
        ^ {|{"id":"role-assistant","role":"assistant","content":"done","ts":3.0}|} ^ "\n");
      let messages = K.load ~base_dir ~keeper_name in
      Alcotest.(check (list string)) "unknown role row dropped"
        [ "user"; "assistant" ] (roles messages);
      Alcotest.(check (float 0.001)) "drop counted as invalid payload"
        1.0
        (drop_value invalid_payload -. before))

let test_tool_row_missing_name_dropped () =
  let base_dir = temp_base_path "keeper-chat-store-toolname" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-toolname" in
      let path = chat_path ~base_dir ~keeper_name in
      let invalid_payload = Read_drop_reason.to_wire Read_drop_reason.Invalid_payload in
      let before = drop_value invalid_payload in
      write_file path
        ({|{"id":"tool-name-user","role":"user","content":"hi","ts":1.0}|} ^ "\n"
        ^ {|{"id":"tool-name-missing","role":"tool","content":"{}","ts":1.0,"tool_call_id":"toolu_9"}|} ^ "\n"
        ^ {|{"id":"tool-name-assistant","role":"assistant","content":"done","ts":1.0}|} ^ "\n");
      let messages = K.load ~base_dir ~keeper_name in
      Alcotest.(check (list string)) "nameless tool row dropped"
        [ "user"; "assistant" ] (roles messages);
      Alcotest.(check (float 0.001)) "drop counted as invalid payload"
        1.0
        (drop_value invalid_payload -. before))

let test_retired_kind_row_dropped () =
  (* The store has no row-level `kind` or optional `assistant_kind`, and the
     row shape has no
     compatibility or migration path — a row that still carries the retired
     label is refused rather than read as assistant speech.  [validate_row_fields]
     therefore omits `kind` from its allowed list on purpose, so this test pins
     the drop (and the strict reader's error) against a later re-add of the
     label.  The retired `source` label sits on the allowed list for a
     different reason: tolerating it never restored a typed surface, while
     refusing it would delete the row. *)
  let base_dir = temp_base_path "keeper-chat-store-kind" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-kind" in
      let path = chat_path ~base_dir ~keeper_name in
      let invalid_payload = Read_drop_reason.to_wire Read_drop_reason.Invalid_payload in
      let before = drop_value invalid_payload in
      write_file path
        ({|{"id":"kind-user","role":"user","content":"hi","ts":1.0}|} ^ "\n"
        ^ {|{"id":"kind-retired","role":"assistant","content":"old","ts":2.0,"kind":"reply"}|} ^ "\n"
        ^ {|{"id":"kind-after","role":"assistant","content":"new","ts":3.0}|} ^ "\n");
      Alcotest.(check (list string)) "retired kind row dropped"
        [ "user"; "assistant" ]
        (roles (K.load ~base_dir ~keeper_name));
      Alcotest.(check (float 0.001)) "drop counted as invalid payload"
        1.0
        (drop_value invalid_payload -. before);
      match K.load_all_result ~base_dir ~keeper_name with
      | Ok _ -> Alcotest.fail "strict load accepted a retired kind row"
      | Error error ->
        check_contains ~name:"strict reader names the retired field"
          ~needle:{|unknown chat row field "kind"|}
          (K.strict_decode_error_to_string error))

let test_tool_identities_persist_and_project_separately () =
  let base_dir = temp_base_path "keeper-chat-store-execution-id" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-execution-id" in
      let execution_id = Ids.Execution_id.of_string "exec-canonical-7" in
      K.append_turn ~base_dir ~keeper_name ~user_content:"edit it"
        ~user_attachments:[]
        ~tool_calls:
          [ { K.call_id = "provider-call-7"
            ; execution_id = Some execution_id
            ; call_name = "Edit"
            ; args = "{}"
            }
          ]
        ~assistant_content:"done" ();
      let tool =
        K.load ~base_dir ~keeper_name
        |> List.find (fun (message : K.chat_message) ->
             K.Role.equal message.role K.Role.Tool)
      in
      Alcotest.(check (option string)) "provider id"
        (Some "provider-call-7") tool.tool_call_id;
      Alcotest.(check (option string)) "canonical execution id"
        (Some "exec-canonical-7")
        (Option.map Ids.Execution_id.to_string tool.execution_id);
      let projected = K.to_json_array [ tool ] in
      let row = projected |> Yojson.Safe.Util.to_list |> List.hd in
      Alcotest.(check (option string)) "provider id on history JSON"
        (Some "provider-call-7")
        (row |> Yojson.Safe.Util.member "tool_call_id"
         |> Yojson.Safe.Util.to_string_option);
      Alcotest.(check (option string)) "canonical id on history JSON"
        (Some "exec-canonical-7")
        (row |> Yojson.Safe.Util.member "execution_id"
         |> Yojson.Safe.Util.to_string_option))
;;

(* The chat store is a top-level per-keeper file, outside the runtime
   directory the purge plan removes, so it needs its own entry. Without one a
   purged keeper leaves its conversation on disk and a later keeper with the
   same name reads it back as its own history — the same failure the memory
   sidecars already hit. *)
let test_purge_plan_removes_chat_store () =
  let module Shutdown = Masc.Keeper_shutdown_types in
  let context =
    { Shutdown.requested_name = "keeper" }
  in
  let plan = Shutdown.dashboard_purge_artifact_plan ~keeper_name:"keeper" context in
  Alcotest.(check bool)
    "plan removes the chat store"
    true
    (List.exists (fun entry -> entry = Shutdown.Keeper_chat_store_artifact) plan)
;;

let test_single_pass_decode_first_occurrence_unknown_key_and_whitespace () =
  let module Codec = Masc.Keeper_chat_store_row_codec in
  let module Decode = Masc.Keeper_chat_store_line_decode in
  let module Rows = Masc.Keeper_chat_store_transcript_rows in
  let all_allowed =
    [ "id", `String "m1"
    ; "role", `String "user"
    ; "content", `String "hi"
    ; "ts", `Float 1.0
    ; "attachments", `List []
    ; "mentions", `List []
    ; "tool_call_id", `String "tc1"
    ; "execution_id", `String "ex1"
    ; "tool_call_name", `String "Read"
    ; "surface", `Null
    ; "conversation_id", `String "c1"
    ; "external_message_id", `String "e1"
    ; "workspace_id", `String "w1"
    ; "speaker_id", `String "s1"
    ; "speaker_name", `String "s"
    ; "speaker_authority", `String "owner"
    ; "audio", `Null
    ; "blocks", `Null
    ; "turn_ref", `String "t1"
    ; "failure_kind", `String "timeout"
    ; "stream_lifecycle", `List []
    ; "approval_lifecycle", `Null
    ; "delivery_key", `Null
    ; "transcript_slot", `Null
    ; "disposition", `String "passive"
    ; "passive_quote", `Null
    ; "source", `String "legacy"
    ]
  in
  Alcotest.(check (result unit string))
    "all 27 allowed row fields pass validate_row_fields"
    (Ok ())
    (Codec.validate_row_fields all_allowed);
  Alcotest.(check (result unit string))
    "retired kind stays rejected"
    (Error {|unknown chat row field "kind"|})
    (Codec.validate_row_fields [ "id", `String "m1"; "kind", `String "assistant" ]);
  Alcotest.(check (result unit string))
    "first unknown key wins in validate_row_fields"
    (Error {|unknown chat row field "z_unknown"|})
    (Codec.validate_row_fields
       [ "id", `String "m1"; "z_unknown", `Int 1; "a_unknown", `Int 2 ]);
  (* Duplicate JSON keys follow first-occurrence-wins parity with List.assoc_opt. *)
  let dup_json =
    `Assoc
      [ "id", `String "first-id"
      ; "id", `String "second-id"
      ; "role", `String "user"
      ; "role", `String "assistant"
      ; "content", `String "first content"
      ; "content", `String "second content"
      ; "ts", `Float 10.0
      ; "ts", `Float 20.0
      ; "source", `String "legacy-ignored"
      ]
  in
  let decoded = Decode.parse_json_decoded ~file_path:"mem.jsonl" dup_json in
  Alcotest.(check bool) "duplicate valid keys have no strict error" true
    (Option.is_none decoded.strict_decode_error);
  (match decoded.message with
   | Some msg ->
     Alcotest.(check string) "first id wins" "first-id" msg.id;
     Alcotest.(check string) "first role wins" "user" (K.Role.to_label msg.role);
     Alcotest.(check string) "first content wins" "first content" msg.content;
     Alcotest.(check (float 0.0)) "first ts wins" 10.0 msg.ts
   | None -> Alcotest.fail "expected valid message for duplicate known keys");
  let dup_with_unknown =
    `Assoc
      [ "id", `String "first-id"
      ; "id", `String "second-id"
      ; "role", `String "user"
      ; "content", `String "ok"
      ; "ts", `Float 10.0
      ; "first_bad", `Bool true
      ; "second_bad", `Bool false
      ]
  in
  let decoded_bad = Decode.parse_json_decoded ~file_path:"mem.jsonl" dup_with_unknown in
  Alcotest.(check bool) "unknown key after duplicates drops message" true
    (Option.is_none decoded_bad.message);
  Alcotest.(check bool) "first unknown key is reported in strict_decode_error" true
    (decoded_bad.strict_decode_error
     = Some (Decode.Invalid_row_contract {|unknown chat row field "first_bad"|}));
  let invalid_payload = Read_drop_reason.to_wire Read_drop_reason.Invalid_payload in
  let drops_before = drop_value invalid_payload in
  let non_obj = Decode.parse_json_decoded ~file_path:"mem.jsonl" (`List [ `Int 1 ]) in
  Alcotest.(check (float 0.001)) "non-object JSON is counted as one drop" 1.0
    (drop_value invalid_payload -. drops_before);
  Alcotest.(check bool) "non-object JSON returns None message" true
    (Option.is_none non_obj.message);
  Alcotest.(check bool) "non-object JSON reports Invalid_row_contract" true
    (non_obj.strict_decode_error
     = Some (Decode.Invalid_row_contract "chat row must be an object"));
  (* Whitespace-trimmed slice streaming preserves line numbers and handles CRLF/blanks. *)
  let row1 = {|{"id":"r1","role":"user","content":"one","ts":1.0}|} in
  let row2 = {|{"id":"r2","role":"assistant","content":"two","ts":2.0}|} in
  let payload = "\n  \t \r\n" ^ row1 ^ "\r\n\n  " ^ row2 ^ "  \n" in
  let permissive =
    Rows.parse_transcript_rows
      ~path:"slice.jsonl"
      ~redaction:Masc.Keeper_secret_redaction.empty
      payload
  in
  Alcotest.(check (list string)) "permissive slice reader decodes both rows"
    [ "r1"; "r2" ]
    (List.map (fun (m : K.chat_message) -> m.id) permissive);
  (match
     Rows.parse_transcript_rows_result
       ~path:"slice.jsonl"
       ~redaction:Masc.Keeper_secret_redaction.empty
       (row1 ^ "\n\n" ^ {|{"id":"r3","role":"user","content":"bad","ts":3.0,"kind":"old"}|} ^ "\n")
   with
   | Ok _ -> Alcotest.fail "expected strict reader to reject line 3"
   | Error err ->
     Alcotest.(check string) "strict reader preserves exact 1-based line number across blanks"
       "slice.jsonl:3" err.location)
;;

let suites =
  [ ( "persistence_read_drops"
    , [ Alcotest.test_case "parsed JSON retains strict row decoding" `Quick
            test_strict_row_from_parsed_json_contract
      ; Alcotest.test_case "malformed rows increment drop metrics" `Quick
            test_load_records_malformed_row_drops
      ; Alcotest.test_case "strict load rejects malformed rows" `Quick
            test_load_all_result_rejects_malformed_row
      ; Alcotest.test_case "strict load checks speaker authority" `Quick
            test_load_all_result_speaker_authority_contract
      ; Alcotest.test_case "strict load rejects an undecodable surface" `Quick
            test_load_all_result_rejects_invalid_surface
      ; Alcotest.test_case "tool row without name dropped" `Quick
            test_tool_row_missing_name_dropped
      ; Alcotest.test_case "retired kind row dropped (kind-contract)" `Quick
            test_retired_kind_row_dropped
      ; Alcotest.test_case "unknown role row dropped (RFC-0232)" `Quick
            test_unknown_role_row_dropped
      ; Alcotest.test_case "single-pass decode preserves first-occurrence, unknown key, and slice line numbers"
            `Quick test_single_pass_decode_first_occurrence_unknown_key_and_whitespace
      ] )
  ; ( "speaker_identity"
    , [ Alcotest.test_case "external speaker roundtrip" `Quick
            test_speaker_external_roundtrip
      ; Alcotest.test_case "ambient user line roundtrip (RFC-0226)" `Quick
            test_append_user_message_roundtrip
      ; Alcotest.test_case "owner speaker roundtrip" `Quick
            test_speaker_owner_roundtrip
      ; Alcotest.test_case "agent session speaker roundtrip" `Quick
            test_speaker_agent_session_roundtrip
      ; Alcotest.test_case "unknown authority reported, not guessed" `Quick
            test_unknown_speaker_authority_reported_not_guessed
      ] )
  ; ( "rows"
    , [ Alcotest.test_case "append_turn roundtrip" `Quick
            test_append_turn_roundtrip
      ; Alcotest.test_case "provider and canonical ids stay separate" `Quick
            test_tool_identities_persist_and_project_separately
      ; Alcotest.test_case "tool-only continuations omit assistant rows" `Quick
            test_tool_only_continuations_do_not_fabricate_assistant_rows
      ; Alcotest.test_case "structured-only assistant rows survive reload"
            `Quick test_structured_only_assistant_row_survives_reload
      ; Alcotest.test_case "missing-id rows rejected" `Quick
            test_missing_id_rows_are_rejected
      ; Alcotest.test_case "rows without a float ts are dropped and counted" `Quick
            test_rows_without_float_ts_are_dropped_and_counted
      ; Alcotest.test_case "message id minted unique and stable (R3)" `Quick
            test_message_id_minted_unique_and_stable
      ; Alcotest.test_case "chat_path size grows on append (cache key)" `Quick
            test_chat_path_size_grows_on_append
      ; Alcotest.test_case "to_json_array exposes id (R3)" `Quick
            test_to_json_array_exposes_id
      ; Alcotest.test_case "purge plan removes the chat store" `Quick
            test_purge_plan_removes_chat_store
      ] )
  ]
