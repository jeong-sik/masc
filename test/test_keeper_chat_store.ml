module K = Masc.Keeper_chat_store
module B = Masc.Keeper_chat_blocks
module MS = Masc.Keeper_world_observation_message_scope
module P = Masc.Otel_metric_store

(* The transcript block this suite renders takes its prose from the
   [world.transcript.*] slots of config/prompts/keeper.md, rendered through the
   prompt registry. Loading them into the registry is what
   [Prompt_defaults.init] does below; the registry locates config/prompts
   itself under Dune. *)
let () =
  Masc.Prompt_defaults.init ()
;;

let rec mkdir_p dir =
  if dir = "" || dir = "." || dir = "/" then ()
  else if Sys.file_exists dir then ()
  else begin
    mkdir_p (Filename.dirname dir);
    Unix.mkdir dir 0o755
  end

let temp_base_path prefix =
  Filename.concat (Filename.get_temp_dir_name ())
    (Printf.sprintf "%s-%d-%d" prefix (Unix.getpid ()) (Random.bits ()))

let write_file path content =
  mkdir_p (Filename.dirname path);
  let oc = open_out path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc content)

let read_file path =
  let ic = open_in_bin path in
  Fun.protect
    ~finally:(fun () -> close_in_noerr ic)
    (fun () -> really_input_string ic (in_channel_length ic))

let with_eio_fs f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect ~finally:Fs_compat.clear_fs f

let secret_root_default ~base_dir ~keeper_name =
  Filename.concat
    (Filename.concat
       (Common.masc_dir_from_base_path ~base_path:base_dir)
       "secrets")
    (Workspace_utils.safe_filename keeper_name)

let drop_value reason =
  P.metric_value_or_zero P.metric_persistence_read_drops
    ~labels:[("surface", "keeper_chat_store"); ("reason", reason)]
    ()

let chat_path ~base_dir ~keeper_name =
  Filename.concat
    (Filename.concat
       (Common.masc_dir_from_base_path ~base_path:base_dir)
       "keeper_chat")
    (Workspace_utils_backend_setup.sanitize_namespace_segment keeper_name ^ ".jsonl")

let make_meta name =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
         [ ("name", `String name)
         ; ("trace_id", `String ("test-trace-" ^ name))
         ])
  with
  | Ok meta -> meta
  | Error err -> failwith ("meta_of_json failed: " ^ err)

let failure_key value =
  match Keeper_chat_delivery_identity.Request_id.of_string value with
  | Ok id -> Keeper_chat_delivery_identity.Operation id
  | Error detail -> Alcotest.fail detail

(* [Alcotest.(check bool)] prints only [false] when a substring assertion on a
   strict-reader error text fails, so the actual detail is never shown (PR
   #44148 review). Asserting through [Alcotest.failf] prints the detail itself. *)
let check_contains ~name ~needle detail =
  if not (String_util.contains_substring detail needle) then
    Alcotest.failf "%s: %S is missing from %S" name needle detail

let append_failed_request ~base_dir ~keeper_name ~user_content ~user_attachments
    ?surface ?turn_ref ~diagnostic () =
  let delivery_key = failure_key "failure-test-operation" in
  K.append_user_message_once ~base_dir ~keeper_name ~delivery_key
    ~content:user_content ~attachments:user_attachments ?surface ()
  |> Result.get_ok |> ignore;
  K.append_request_failure_once ~base_dir ~keeper_name ~delivery_key
    ~content:diagnostic
    ~route:(Lazy.from_val { K.Row_route.surface; conversation_id = None })
    ?turn_ref () |> Result.get_ok |> ignore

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

let roles messages =
  List.map (fun (m : K.chat_message) -> K.Role.to_label m.role) messages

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

(* Appending an image retains both display metadata and the exact wire bytes
   under a validated durable blob reference. *)
let test_attachment_blob_failure_does_not_commit_chat () =
  let base_dir = temp_base_path "keeper-chat-blob-failure" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) (fun () ->
    Unix.mkdir base_dir 0o700;
    let masc_root = Common.masc_dir_from_base_path ~base_path:base_dir in
    Unix.mkdir masc_root 0o700;
    let blocker = open_out (Filename.concat masc_root "attachments") in
    close_out blocker;
    let request_id =
      match Keeper_chat_delivery_identity.Request_id.of_string "blocked-image-request" with
      | Ok id -> id
      | Error detail -> Alcotest.fail detail
    in
    let png_b64 = Base64.encode_string "\x89PNG\r\n\x1a\nblocked-png" in
    let result = K.append_user_message_once ~base_dir ~keeper_name:"blocked-image"
        ~delivery_key:(Keeper_chat_delivery_identity.Operation request_id)
        ~content:"look"
        ~attachments:[{K.id="blocked-att"; att_type=Attachment_store.Image; name="image.png";
          size=19; mime_type="image/png"; data=png_b64; width=None; height=None}] () in
    Alcotest.(check bool) "unretained attachment cannot be committed" true (Result.is_error result);
    Alcotest.(check int) "no chat row points at missing bytes" 0
      (List.length (K.load ~base_dir ~keeper_name:"blocked-image")))

let test_attachment_dimensions_survive_the_reference_swap () =
  let base_dir = temp_base_path "keeper-chat-store-att" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-att" in
      (* A 2x1 PNG header: signature, IHDR length, type, width, height, then
         tail bytes the store never reads. The header is real; the rest does
         not need to be a decodable image. *)
      let png =
        String.concat ""
          [ "\x89PNG\r\n\x1a\n"; "\x00\x00\x00\x0d"; "IHDR"
          ; "\x00\x00\x00\x02"; "\x00\x00\x00\x01"; "\x08\x06\x00\x00\x00" ]
      in
      K.append_turn ~base_dir ~keeper_name
        ~user_content:"look"
        ~user_attachments:
          [ { K.id = "att-1"; att_type = Attachment_store.Image; name = "dot.png"
            ; size = String.length png; mime_type = "image/png"
            ; data = Base64.encode_string png
            ; width = None; height = None } ]
        ~tool_calls:[]
        ~surface:(Masc.Surface_ref.Dashboard { session_id = None })
        ~assistant_content:"done"
        ();
      match K.load ~base_dir ~keeper_name with
      | user :: _ ->
        (match (user : K.chat_message).attachments with
         | Some [ att ] ->
           Alcotest.(check (option int)) "width measured at the swap"
             (Some 2) att.K.width;
           Alcotest.(check (option int)) "height measured at the swap"
             (Some 1) att.K.height;
           (match Attachment_store.parse_id att.K.id with
            | Ok sha256 ->
                Alcotest.(check string) "attachment data is canonical URL"
                  (Attachment_store.url_of_id att.K.id) att.K.data;
                let store = Attachment_store.create ~base_path:base_dir in
                (match Attachment_store.get_bytes_by_sha256 store ~sha256 with
                 | Ok (Some stored) ->
                     Alcotest.(check string) "retained payload round trips through Attachment_store"
                       png stored
                 | Ok None -> Alcotest.fail "stored attachment missing"
                 | Error err -> Alcotest.fail (Attachment_store.get_error_to_string err))
            | Error detail ->
                Alcotest.failf "image has no canonical Attachment_store id: %s" detail);
           (* The dashboard row exposes the same size without re-measuring:
              the reference cannot be decoded again. *)
           (match K.to_json_array [ user ] with
            | `List [ `Assoc fields ] ->
              (match List.assoc_opt "attachments" fields with
               | Some (`List [ `Assoc att_fields ]) ->
                 Alcotest.(check (option int)) "dashboard width"
                   (Some 2)
                   (Option.bind
                      (List.assoc_opt "width" att_fields)
                      (function `Int v -> Some v | _ -> None));
                 Alcotest.(check (option int)) "dashboard height"
                   (Some 1)
                   (Option.bind
                      (List.assoc_opt "height" att_fields)
                      (function `Int v -> Some v | _ -> None))
               | other ->
                 Alcotest.failf "dashboard attachments shape: %s"
                   (Yojson.Safe.to_string
                      (Option.value other ~default:`Null)))
            | `List rows ->
              Alcotest.failf "dashboard row shape: %d rows" (List.length rows)
            | other ->
              Alcotest.failf "dashboard row shape: %s"
                (Yojson.Safe.to_string other))
         | other ->
           Alcotest.failf "expected one attachment, got %d"
             (List.length (Option.value other ~default:[])))
      | other ->
        Alcotest.failf "expected a user row, got %d rows" (List.length other))

let test_text_attachments_are_redacted_wherever_they_are_stored () =
  let base_dir = temp_base_path "keeper-chat-store-text-att" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-text-att" in
      let secret = "sk-ant-api03-TESTSECRETVALUE12345678901234567890" in
      let txt_body = "plain note with " ^ secret in
      let md_body = "# Design\n- keep markdown attachments durable\n" in
      let json_body = Printf.sprintf {|{"ok":true,"token":%S}|} secret in
      let malformed_b64 = "!!!not-valid-base64!!!" in
      K.append_turn ~base_dir ~keeper_name
        ~user_content:"review these files"
        ~user_attachments:
          [ { K.id = "att-txt"; att_type = Attachment_store.Document; name = "notes.txt"
            ; size = String.length txt_body; mime_type = "text/plain"
            ; data = Base64.encode_string txt_body
            ; width = None; height = None }
          ; { K.id = "att-md"; att_type = Attachment_store.Document; name = "README.md"
            ; size = String.length md_body; mime_type = "text/markdown"
            ; data = md_body
            ; width = None; height = None }
          ; { K.id = "att-json"; att_type = Attachment_store.Document; name = "payload.json"
            ; size = String.length json_body; mime_type = "application/json"
            ; data = Base64.encode_string json_body
            ; width = None; height = None }
          ; { K.id = "att-bad-b64"; att_type = Attachment_store.Document; name = "corrupt.txt"
            ; size = String.length malformed_b64; mime_type = "text/plain"
            ; data = malformed_b64
            ; width = None; height = None }
          ]
        ~tool_calls:[]
        ~surface:(Masc.Surface_ref.Dashboard { session_id = None })
        ~assistant_content:"reviewed"
        ();
      let blob_store = Tool_blob_store.create ~base_path:base_dir in
      let decode_blob att =
        Alcotest.(check bool)
          ("attachment " ^ att.K.name ^ " data is never silently emptied")
          true (att.K.data <> "");
        match Tool_output.decode_from_agent_core att.K.data with
        | Tool_output.Decoded { sha256; _ } ->
          (match Tool_blob_store.fetch blob_store ~sha256 with
           | Ok (Some content) -> content
           | Ok None ->
             Alcotest.failf "missing Tool_blob_store payload for %s (sha256=%s)"
               att.K.name sha256
           | Error err ->
             Alcotest.failf "Tool_blob_store fetch failed for %s: %s"
               att.K.name (Tool_blob_store.fetch_error_to_string err))
        | Tool_output.Not_marker | Tool_output.Invalid_marker _ ->
          Alcotest.failf "expected Tool_output.Decoded reference for %s, got %S"
            att.K.name att.K.data
      in
      (* Base64 UTF-8 text is a Text attachment now (RFC
         a-keeper-answers-slack-with-rich-blocks-and-files §3.5); it is
         redacted before the store keeps it. *)
      let attachment_store = Attachment_store.create ~base_path:base_dir in
      let stored_text att =
        Alcotest.(check string) ("attachment " ^ att.K.name ^ " points at the store")
          (Attachment_store.url_of_id att.K.id) att.K.data;
        match Attachment_store.get_bytes attachment_store ~id:att.K.id with
        | Ok (Some bytes) -> bytes
        | Ok None -> Alcotest.failf "missing attachment bytes for %s" att.K.name
        | Error _ -> Alcotest.failf "attachment read failed for %s" att.K.name
      in
      match K.load ~base_dir ~keeper_name with
      | user :: _ ->
        (match (user : K.chat_message).attachments with
         | Some [ att_txt; att_md; att_json; att_bad ] ->
           let stored_txt = stored_text att_txt in
           check_contains ~name:"notes.txt content preserved" ~needle:"plain note with" stored_txt;
           Alcotest.(check bool) "notes.txt secret redacted" false
             (String_util.contains_substring stored_txt secret);
           let stored_md = decode_blob att_md in
           Alcotest.(check string) "README.md raw text preserved" md_body stored_md;
           let stored_json = stored_text att_json in
           check_contains ~name:"payload.json content preserved" ~needle:{|"ok":true|} stored_json;
           Alcotest.(check bool) "payload.json secret redacted" false
             (String_util.contains_substring stored_json secret);
           let stored_bad = decode_blob att_bad in
           Alcotest.(check string) "invalid base64 preserved rather than dropped"
             malformed_b64 stored_bad
         | other ->
           Alcotest.failf "expected 4 attachments, got %d"
             (List.length (Option.value other ~default:[])))
      | other ->
        Alcotest.failf "expected user row, got %d rows" (List.length other))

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

let test_passive_rows_never_evict_the_direct_preview () =
  with_eio_fs (fun () ->
    let base_dir = temp_base_path "keeper-chat-direct-preview-passive" in
    Fun.protect
      ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
      (fun () ->
        let meta = make_meta "keeper-chat-direct-preview-passive" in
        let keeper_name = meta.name in
        K.append_turn ~base_dir ~keeper_name
          ~user_content:"what did you just say"
          ~user_attachments:[]
          ~surface:(Masc.Surface_ref.Dashboard { session_id = None })
          ~assistant_content:"I just answered from direct chat."
          ();
        (* [load] keeps the newest 100 conversation rows. More passive rows than
           that arrive after the direct exchange. *)
        for index = 1 to 120 do
          let request_id =
            match
              Keeper_chat_delivery_identity.Request_id.of_string
                (Printf.sprintf "overheard-%d" index)
            with
            | Ok id -> id
            | Error detail -> Alcotest.fail detail
          in
          match
            K.append_user_message_once ~base_dir ~keeper_name
              ~delivery_key:
                (Keeper_chat_delivery_identity.Connector_message request_id)
              ~content:(Printf.sprintf "overheard %d" index)
              ~disposition:
                (if index mod 2 = 0
                 then K.Passive_row
                 else
                   K.Reaction_row
                     { emoji = "👍"; reacted_message_id = string_of_int index })
              ()
          with
          | Ok (K.Appended _) -> ()
          | Ok (K.Already_present _) ->
            Alcotest.failf "passive row %d was already present" index
          | Error error -> Alcotest.fail error
        done;
        let config = Masc.Workspace.default_config base_dir in
        Alcotest.(check (list string))
          "the preview keeps the direct exchange behind the passive rows"
          [ "what did you just say"; "I just answered from direct chat." ]
          (MS.collect_recent_direct_conversation ~config ~meta ()
           |> List.map (fun (line : MS.recent_direct_line) -> line.content))))

let test_append_turn_redacts_projected_secrets () =
  let base_dir = temp_base_path "keeper-chat-store-redact" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-redact" in
      let root = secret_root_default ~base_dir ~keeper_name in
      let env_secret = "chat.secret!" in
      let file_secret = "file.secret!" in
      write_file (Filename.concat (Filename.concat root "env") "GH_TOKEN")
        (env_secret ^ "\n");
      write_file
        (Filename.concat (Filename.concat root "files") "home/keeper/key")
        file_secret;
      K.append_turn ~base_dir ~keeper_name
        ~user_content:("use " ^ env_secret)
        ~user_attachments:
          [ { K.id = "att-1";
              att_type = Attachment_store.Document;
              name = "secret.txt";
              size = String.length file_secret;
              mime_type = "text/plain";
              data = file_secret;
              width = None;
              height = None } ]
        ~tool_calls:
          [ { K.call_id = "toolu_1";
              execution_id = None;
              call_name = "keeper_exec";
              args = {|{"token":"|} ^ env_secret ^ {|"}|} } ]
        ~assistant_content:("done " ^ file_secret)
        ();
      let raw = read_file (chat_path ~base_dir ~keeper_name) in
      Alcotest.(check bool) "env secret not persisted" false
        (String_util.contains_substring raw env_secret);
      Alcotest.(check bool) "file secret not persisted" false
        (String_util.contains_substring raw file_secret);
      let messages = K.load ~base_dir ~keeper_name in
      let rendered = Yojson.Safe.to_string (K.to_json_array messages) in
      Alcotest.(check bool) "loaded view stays redacted" false
        (String_util.contains_substring rendered env_secret);
      Alcotest.(check bool) "redaction marker present" true
        (String_util.contains_substring rendered "[REDACTED]"))

(* The value is fake. No projected secret holds it and it has no known token
   shape: only its place in the command says that it is a secret. *)
let test_append_turn_masks_the_secrets_of_a_command () =
  let base_dir = temp_base_path "keeper-chat-store-command-secret" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-command-secret" in
      let value = "abc123fakefake" in
      let args shown =
        `Assoc
          [ "command", `String
                ("AUTH=\"Bearer " ^ shown ^ "\" tool --password " ^ shown ^ " --retry 3 && DB_PASSWORD=" ^ shown
                 ^ " deploy")
          ; "argv", `List [ `String "tool"; `String "--password"; `String shown; `String "run" ]
          ; "timeout_sec", `Float 1.5
          ; "run_in_background", `Bool false
          ; "nested", `Assoc [ "count", `Int 3; "none", `Null; "text", `String "줄 1\n\"줄 2\"" ]
          ]
      in
      K.append_turn ~base_dir ~keeper_name ~user_content:"run it" ~user_attachments:[]
        ~tool_calls:
          [ { K.call_id = "toolu_1"; execution_id = None; call_name = "Execute"
            ; args = Yojson.Safe.to_string (args value) } ]
        ~assistant_content:"done"
        ~blocks:
          [ B.Trace
              { trace =
                  [ B.Trace_tool
                      { name = "Execute"; tool_call_id = Some "toolu_1"; execution_id = None
                      ; status = Some B.Trace_tool_ok; dur = None; args = Some (args value)
                      ; result = None; ts = None; agent_core_block_index = None } ]
              ; omitted = 0 } ]
        ();
      let raw = read_file (chat_path ~base_dir ~keeper_name) in
      Alcotest.(check bool) "the value is not in the file" false
        (String_util.contains_substring raw value);
      let json = Alcotest.testable (Yojson.Safe.pretty_print ~std:false) Yojson.Safe.equal in
      let messages = K.load ~base_dir ~keeper_name in
      let row role = List.find (fun (m : K.chat_message) -> K.Role.equal m.role role) messages in
      Alcotest.check json "only the value of the tool row differs" (args "[REDACTED]")
        (Yojson.Safe.from_string (row K.Role.Tool).K.content);
      match (row K.Role.Assistant).K.blocks with
      | Some [ B.Trace { trace = [ B.Trace_tool { args = Some stored; _ } ]; _ } ] ->
        Alcotest.check json "only the value of the trace step differs" (args "[REDACTED]") stored
      | Some _ | None -> Alcotest.fail "expected one trace step with arguments")

(* #28925 gap 2: the GitHub CLI credential lives in
   [.masc/keepers/<name>/github-cli/hosts.yml], outside the generic secret
   projection roots, so the plain [snapshot] never captured it. The token
   value here is deliberately NOT GitHub-prefix shaped so the structural
   pattern layer cannot mask it — only the exact-value hosts.yml snapshot
   can, which is exactly what this test pins. *)
let test_append_turn_redacts_github_hosts_token () =
  let base_dir = temp_base_path "keeper-chat-store-gh-hosts" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-gh-hosts" in
      let gh_token = "hosts.yml-only.credential.42" in
      let hosts_path =
        match
          Masc.Keeper_github_identity.secret_files_of_base_path
            ~base_path:base_dir ~keeper_name
        with
        | [ path ] -> path
        | paths ->
          Alcotest.failf "expected one github secret file, got %d"
            (List.length paths)
      in
      write_file hosts_path
        (String.concat "\n"
           [ "github.com:"
           ; "    user: keeper-bot"
           ; "    oauth_token: " ^ gh_token
           ; "    git_protocol: https"
           ; "" ]);
      K.append_turn ~base_dir ~keeper_name
        ~user_content:"show me the gh credential"
        ~user_attachments:[]
        ~tool_calls:[]
        ~assistant_content:("the token is " ^ gh_token)
        ();
      let raw = read_file (chat_path ~base_dir ~keeper_name) in
      Alcotest.(check bool) "hosts.yml token not persisted" false
        (String_util.contains_substring raw gh_token);
      let messages = K.load ~base_dir ~keeper_name in
      let rendered = Yojson.Safe.to_string (K.to_json_array messages) in
      Alcotest.(check bool) "loaded view stays redacted" false
        (String_util.contains_substring rendered gh_token);
      Alcotest.(check bool) "redaction marker present" true
        (String_util.contains_substring rendered "[REDACTED]"))

(* The login writes hosts.yml under the keeper's runtime directory, so the
   redaction snapshot has to look there too. *)
let test_github_hosts_secret_file_is_the_keeper_runtime_one () =
  let base_dir = temp_base_path "keeper-chat-store-gh-hosts" in
  let keeper_name = "keeper-chat-gh-hosts" in
  let expected =
    Filename.concat
      (Filename.concat
         (Filename.concat (Common.keepers_runtime_dir_of_base ~base_path:base_dir) keeper_name)
         "github-cli")
      "hosts.yml"
  in
  Alcotest.(check (list string)) "hosts.yml is read from the keeper runtime dir" [ expected ]
    (Masc.Keeper_github_identity.secret_files_of_base_path ~base_path:base_dir ~keeper_name)

let test_load_redacts_raw_persisted_secret_rows () =
  let base_dir = temp_base_path "keeper-chat-store-read-redact" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-read-redact" in
      let root = secret_root_default ~base_dir ~keeper_name in
      let secret = "persisted.secret!" in
      write_file (Filename.concat (Filename.concat root "env") "GH_TOKEN") secret;
      let path = chat_path ~base_dir ~keeper_name in
      write_file path
        (Yojson.Safe.to_string
           (`Assoc
              [ ("id", `String "raw-secret-row")
              ; ("role", `String "assistant");
                ("content", `String ("old row " ^ secret));
                ("ts", `Float 1.0) ])
         ^ "\n");
      match K.load ~base_dir ~keeper_name with
      | [ msg ] ->
          Alcotest.(check bool) "raw persisted value hidden on read" false
            (String_util.contains_substring msg.K.content secret);
          Alcotest.(check bool) "marker present on read" true
            (String_util.contains_substring msg.K.content "[REDACTED]")
      | messages ->
          Alcotest.failf "expected 1 message, got %d" (List.length messages))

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

(* Closed server failure records and terminal result authority. *)

let test_request_failure_roundtrip () =
  let base_dir = temp_base_path "keeper-chat-store-kind" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-kind" in
      append_failed_request ~base_dir ~keeper_name
        ~user_content:"ping"
        ~user_attachments:[]
        ~surface:(Masc.Surface_ref.Dashboard { session_id = None })
        ~diagnostic:"Keeper request failed: boom"
        ();
      match K.load ~base_dir ~keeper_name with
      | [ user; asst ] ->
          Alcotest.(check bool) "accepted input is a user row" true
            (K.Role.equal user.role K.Role.User);
          Alcotest.(check bool) "failed request is a server row" true
            (K.Role.equal asst.role K.Role.Request_failure);
          Alcotest.(check bool) "server diagnostic has no generated speech blocks" true
            (asst.blocks = None);
          let raw = read_file (chat_path ~base_dir ~keeper_name) in
          Alcotest.(check bool) "failure row persists its single classifier" true
            (String_util.contains_substring raw {|"role":"request_failure"|})
      | messages ->
          Alcotest.failf "expected 2 rows, got %d" (List.length messages))

(* A passive row keeps its disposition across a reload and names no mention
   even when only the disposition is given, a later append still succeeds
   beside it, the strict read accepts it, an ordinary row reads as
   [Conversation], and a persisted disposition that is not known drops the row
   on the lenient read and fails the strict read with its reason. *)
let test_passive_row_disposition_roundtrip () =
  let base_dir = temp_base_path "keeper-chat-store-passive-disposition" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
      let keeper_name = "keeper-passive" in
      let connector_key value =
        match Keeper_chat_delivery_identity.Request_id.of_string value with
        | Ok id -> Keeper_chat_delivery_identity.Connector_message id
        | Error detail -> Alcotest.fail detail in
      let speaker = { K.speaker_id = Some "u1"; speaker_name = Some "ann";
                      speaker_authority = K.External } in
      let append ?disposition ~key content =
        match K.append_user_message_once ~base_dir ~keeper_name
            ~delivery_key:(connector_key key) ~content ~speaker
            ?disposition () with
        | Ok (K.Appended _) -> ()
        | Ok (K.Already_present _) -> Alcotest.failf "%s was already present" key
        | Error error -> Alcotest.fail error in
      let passive_text = "ask @keeper-passive later" in
      Alcotest.(check bool) "the passive text names a Keeper when parsed" true
        (Masc.Keeper_lane_mentions.mention_ids_of_content passive_text <> []);
      append ~key:"ordinary" "hello @keeper-passive";
      (* Only the disposition is given: the default [Parse_mentions] policy
         must not put the literal name into a passive row. *)
      append ~key:"overheard" ~disposition:K.Passive_row passive_text;
      append ~key:"after-passive" "a later ordinary row";
      let check_rows rows =
        match rows with
        | [ordinary; passive; later] ->
          Alcotest.(check bool) "an ordinary row reads as Conversation" true
            (ordinary.K.disposition = K.Conversation);
          Alcotest.(check bool) "an ordinary row keeps its parsed mention" true
            (ordinary.K.mentions <> []);
          Alcotest.(check bool) "a passive row keeps its disposition" true
            (passive.K.disposition = K.Passive_row);
          Alcotest.(check int) "a passive row names no mention" 0
            (List.length passive.K.mentions);
          Alcotest.(check bool) "a row after a passive row reads as Conversation" true
            (later.K.disposition = K.Conversation)
        | rows -> Alcotest.failf "expected 3 rows, got %d" (List.length rows) in
      check_rows (K.load ~base_dir ~keeper_name);
      (match K.load_all_result ~base_dir ~keeper_name with
       | Ok rows -> check_rows rows
       | Error error ->
         Alcotest.failf "strict load rejected a passive row: %s"
           (K.strict_decode_error_to_string error));
      let path = chat_path ~base_dir ~keeper_name in
      let raw = read_file path in
      Alcotest.(check bool) "the passive row persists its disposition" true
        (String_util.contains_substring raw {|"disposition":"passive"|});
      Alcotest.(check int) "only the passive row persists a disposition" 1
        (String.split_on_char '\n' raw
         |> List.filter (fun line -> String_util.contains_substring line {|"disposition"|})
         |> List.length);
      let unknown_line =
        {|{"id":"row-unknown","role":"user","content":"x","ts":1.0,"disposition":"shout"}|} in
      let oc = open_out_gen [ Open_append ] 0o600 path in
      output_string oc (unknown_line ^ "\n");
      close_out oc;
      Alcotest.(check int) "an unknown disposition drops its row" 3
        (List.length (K.load ~base_dir ~keeper_name));
      match K.load_all_result ~base_dir ~keeper_name with
      | Ok _ -> Alcotest.fail "strict load accepted an unknown disposition"
      | Error error ->
        Alcotest.(check string) "the strict error names the disposition"
          (Printf.sprintf "%s:4 unknown chat row disposition \"shout\"" path)
          (K.strict_decode_error_to_string error))

module PC = Masc.Keeper_passive_context

let passive_room = "discord:guild:room"
let passive_other_room = "discord:guild:other"

let request_id value =
  match Keeper_chat_delivery_identity.Request_id.of_string value with
  | Ok id -> id
  | Error detail -> Alcotest.fail detail

let appended_row_id = function
  | Ok (K.Appended { row_id }) -> row_id
  | Ok (K.Already_present _) -> Alcotest.fail "the row was already present"
  | Error error -> Alcotest.fail error

(* A transcript written the way the Discord path writes it: passive rows keyed
   by their message, a trigger's user row and its terminal row keyed by the
   operation. *)
let with_passive_transcript name run =
  let base_dir = temp_base_path name in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
      let keeper_name = "keeper-passive-quote" in
      let speaker =
        { K.speaker_id = Some "u1"; speaker_name = Some "ann";
          speaker_authority = K.External }
      in
      let passive ?(conversation_id = passive_room) message_id content =
        appended_row_id
          (K.append_user_message_once ~base_dir ~keeper_name
             ~delivery_key:
               (Keeper_chat_delivery_identity.Connector_message
                  (request_id ("passive-" ^ message_id)))
             ~content ~speaker ~conversation_id ~external_message_id:message_id
             ~disposition:K.Passive_row ())
      in
      let operation op = Keeper_chat_delivery_identity.Operation (request_id op) in
      let trigger ?(conversation_id = passive_room) ?message_id ?passive_quote op =
        K.append_user_message_once ~base_dir ~keeper_name
          ~delivery_key:(operation op) ~content:("trigger " ^ op) ~speaker
          ~conversation_id ?external_message_id:message_id ?passive_quote ()
      in
      let reply op =
        ignore
          (appended_row_id
             (K.append_assistant_message_once ~base_dir ~keeper_name
                ~delivery_key:(operation op) ~content:("reply " ^ op)
                ~conversation_id:passive_room ()))
      in
      (* Stands for the operation ledger. *)
      let ledger = ref [] in
      let succeed op = ledger := op :: !ledger in
      let succeeded id =
        Ok (List.mem (Keeper_chat_delivery_identity.Request_id.to_string id) !ledger)
      in
      let rows () =
        match K.load_all_result ~base_dir ~keeper_name with
        | Ok rows -> rows
        | Error error -> Alcotest.fail (K.strict_decode_error_to_string error)
      in
      run ~base_dir ~keeper_name ~passive ~trigger ~reply ~succeed ~succeeded ~rows)

let quote_shape (quote : K.passive_quote) =
  quote.earlier_row_ids, quote.through_row_id, quote.omitted_older

let selected ~succeeded ~trigger rows =
  match
    PC.select ~succeeded ~conversation_id:passive_room
      ~trigger_message_id:trigger rows
  with
  | Ok quote -> quote
  | Error error -> Alcotest.fail (PC.error_to_string error)

let check_selected label expected ~succeeded ~trigger rows =
  Alcotest.(check (option (triple (list string) string int)))
    label expected
    (Option.map quote_shape (selected ~succeeded ~trigger rows))

let required_quote ~succeeded ~trigger rows =
  match selected ~succeeded ~trigger rows with
  | Some quote -> quote
  | None -> Alcotest.fail "expected rows to quote"

let test_passive_quote_is_read_only_after_its_operation_succeeds () =
  with_passive_transcript "keeper-passive-quote-read"
    (fun ~base_dir:_ ~keeper_name:_ ~passive ~trigger ~reply ~succeed ~succeeded
         ~rows ->
      let first = passive "101" "one" in
      ignore (passive ~conversation_id:passive_other_room "102" "elsewhere");
      ignore (appended_row_id (trigger "op-plain"));
      let second = passive "103" "two" in
      let third = passive "105" "three" in
      check_selected "newer rows and other rooms are not quoted"
        (Some ([ first ], second, 0)) ~succeeded ~trigger:"104" (rows ());
      let quote = required_quote ~succeeded ~trigger:"104" (rows ()) in
      ignore (appended_row_id (trigger ~message_id:"104" ~passive_quote:quote "op-undelivered"));
      reply "op-undelivered";
      check_selected "a reply row alone reads nothing"
        (Some ([ first; second ], third, 0)) ~succeeded ~trigger:"106" (rows ());
      succeed "op-plain";
      check_selected "the success of an operation that quoted nothing reads nothing"
        (Some ([ first; second ], third, 0)) ~succeeded ~trigger:"106" (rows ());
      ignore (appended_row_id (trigger ~message_id:"104" ~passive_quote:quote "op-posted"));
      succeed "op-posted";
      check_selected "a success without a reply row covers what it quoted"
        (Some ([], third, 0)) ~succeeded ~trigger:"106" (rows ());
      check_selected "nothing is left before a trigger already read past"
        None ~succeeded ~trigger:"104" (rows ()))

let test_late_passive_quote_preserves_coverage () =
  with_passive_transcript "keeper-passive-quote-late"
    (fun ~base_dir:_ ~keeper_name:_ ~passive ~trigger ~reply:_ ~succeed
         ~succeeded ~rows ->
      let record op message_id quote =
        ignore (appended_row_id (trigger ~message_id ~passive_quote:quote op))
      in
      ignore (passive "101" "one");
      let oldest = required_quote ~succeeded ~trigger:"150" (rows ()) in
      ignore (passive "201" "two");
      let middle = required_quote ~succeeded ~trigger:"250" (rows ()) in
      ignore (passive "301" "three");
      let newest = required_quote ~succeeded ~trigger:"350" (rows ()) in
      (* Neither the first nor the last user row holds the furthest quote. *)
      record "op-middle" "250" middle;
      record "op-newest" "350" newest;
      record "op-oldest" "150" oldest;
      succeed "op-newest";
      succeed "op-middle";
      succeed "op-oldest";
      let fourth = passive "401" "four" in
      check_selected "the late success keeps the newest quote covered"
        (Some ([], fourth, 0)) ~succeeded ~trigger:"450" (rows ()))

let test_passive_quote_preserves_later_message_written_first () =
  with_passive_transcript "keeper-passive-quote-inverted"
    (fun ~base_dir:_ ~keeper_name:_ ~passive ~trigger ~reply:_ ~succeed
         ~succeeded ~rows ->
      let newer = passive "300" "later message written first" in
      let older = passive "100" "earlier message written later" in
      let quote = required_quote ~succeeded ~trigger:"200" (rows ()) in
      Alcotest.(check (triple (list string) string int))
        "first trigger quotes only the earlier message"
        ([], older, 0) (quote_shape quote);
      ignore (appended_row_id (trigger ~message_id:"200" ~passive_quote:quote "op-first"));
      succeed "op-first";
      check_selected "the later trigger still quotes the unseen message"
        (Some ([], newer, 0)) ~succeeded ~trigger:"400" (rows ()))

let test_passive_quote_coverage_is_conversation_scoped () =
  with_passive_transcript "keeper-passive-quote-conversation-scope"
    (fun ~base_dir:_ ~keeper_name:_ ~passive ~trigger ~reply:_ ~succeed
         ~succeeded ~rows ->
      let row = passive "100" "only in this conversation" in
      let quote = required_quote ~succeeded ~trigger:"200" (rows ()) in
      ignore
        (appended_row_id
           (trigger ~conversation_id:passive_other_room ~message_id:"200"
              ~passive_quote:quote "op-other-room"));
      succeed "op-other-room";
      check_selected "a foreign conversation cannot consume the passive row"
        (Some ([], row, 0)) ~succeeded ~trigger:"300" (rows ()))

let test_succeeded_passive_quote_requires_trigger_id () =
  with_passive_transcript "keeper-passive-quote-missing-trigger"
    (fun ~base_dir:_ ~keeper_name:_ ~passive ~trigger ~reply:_ ~succeed
         ~succeeded ~rows ->
      let older = passive "100" "earlier message" in
      let quote = required_quote ~succeeded ~trigger:"200" (rows ()) in
      ignore (appended_row_id (trigger ~passive_quote:quote "op-missing-id"));
      check_selected "an unsettled quote does not consume the eligible row"
        (Some ([], older, 0)) ~succeeded ~trigger:"300" (rows ());
      succeed "op-missing-id";
      match
        PC.select ~succeeded ~conversation_id:passive_room
          ~trigger_message_id:"300" (rows ())
      with
      | Error (PC.Quote_trigger_id_unavailable { operation_id }) ->
        Alcotest.(check string) "the error identifies the operation"
          "op-missing-id" operation_id
      | Error (PC.Trigger_id_not_a_message_id _ | PC.Quoted_row_not_found _
              | PC.Operation_unread _) | Ok _ ->
        Alcotest.fail "a successful quote requires its recorded trigger ID")

let test_passive_quote_keeps_the_newest_lines () =
  with_passive_transcript "keeper-passive-quote-limit"
    (fun ~base_dir:_ ~keeper_name:_ ~passive ~trigger:_ ~reply:_ ~succeed:_
         ~succeeded ~rows ->
      let limit = MS.default_recent_direct_limit in
      let ids =
        List.init (limit + 2) (fun index ->
          passive
            (string_of_int (101 + index))
            (if index = limit + 1
             then "first part\n" ^ String.make 700 'x'
             else Printf.sprintf "line %d" index))
      in
      let newest = List.nth ids (limit + 1) in
      let quote = required_quote ~succeeded ~trigger:"999" (rows ()) in
      Alcotest.(check (triple (list string) string int))
        "the newest rows are quoted and the older ones counted"
        (List.filteri (fun index _ -> index >= 2 && index <= limit) ids, newest, 2)
        (quote_shape quote);
      match PC.quoted_lines ~conversation_id:passive_room quote (rows ()) with
      | Error error -> Alcotest.fail (PC.error_to_string error)
      | Ok lines ->
        Alcotest.(check int) "one line per quoted row" limit (List.length lines);
        Alcotest.(check (list string)) "lines keep transcript order"
          (List.init (limit - 1) (fun index -> Printf.sprintf "line %d" (index + 2)))
          (List.filteri (fun index _ -> index < limit - 1) lines
           |> List.map (fun (line : PC.line) -> line.text));
        let long = List.nth lines (limit - 1) in
        Alcotest.(check string) "the speaker is the recorded name" "ann" long.speaker;
        Alcotest.(check bool) "a long body is one line with its cut marked" true
          (String.starts_with ~prefix:"first part x" long.text
           && String.ends_with ~suffix:"..." long.text
           && not (String.contains long.text '\n')))

let test_passive_quote_bounds_and_errors () =
  with_passive_transcript "keeper-passive-quote-errors"
    (fun ~base_dir:_ ~keeper_name:_ ~passive ~trigger ~reply:_ ~succeed:_
         ~succeeded ~rows ->
      let shorter = passive "99" "older by number" in
      ignore (passive "1001" "newer by number");
      check_selected "message ids order as numbers, not as text"
        (Some ([], shorter, 0)) ~succeeded ~trigger:"100" (rows ());
      (match
         PC.select ~succeeded ~conversation_id:passive_room
           ~trigger_message_id:"msg-1" (rows ())
       with
       | Error (PC.Trigger_id_not_a_message_id { message_id }) ->
         Alcotest.(check string) "the error names the id" "msg-1" message_id
       | Error (PC.Quoted_row_not_found _ | PC.Operation_unread _ | PC.Quote_trigger_id_unavailable _) | Ok _ ->
         Alcotest.fail "a trigger id that is no message id bounded a quote");
      let quoted_ids ids =
        match List.rev ids with
        | through_row_id :: older ->
          { K.through_row_id; earlier_row_ids = List.rev older; omitted_older = 0 }
        | [] -> Alcotest.fail "a quote needs a row"
      in
      let refused label id =
        match
          PC.quoted_lines ~conversation_id:passive_room (quoted_ids [ id ])
            (rows ())
        with
        | Error (PC.Quoted_row_not_found { row_id }) ->
          Alcotest.(check string) label id row_id
        | Error (PC.Trigger_id_not_a_message_id _ | PC.Operation_unread _ | PC.Quote_trigger_id_unavailable _) | Ok _ ->
          Alcotest.failf "%s was read" label
      in
      let ordinary = appended_row_id (trigger "op-ordinary") in
      refused "an ordinary row" ordinary;
      refused "a passive row of another conversation"
        (passive ~conversation_id:passive_other_room "98" "elsewhere");
      ignore
        (appended_row_id (trigger ~message_id:"100" ~passive_quote:(quoted_ids [ shorter ]) "op-asked"));
      match
        PC.select
          ~succeeded:(fun _ -> Error "ledger closed")
          ~conversation_id:passive_room ~trigger_message_id:"100" (rows ())
      with
      | Error (PC.Operation_unread { operation_id; detail }) ->
        Alcotest.(check (pair string string))
          "an unanswered ledger is an error, not an unread quote"
          ("op-asked", "ledger closed") (operation_id, detail)
      | Error (PC.Trigger_id_not_a_message_id _ | PC.Quoted_row_not_found _ | PC.Quote_trigger_id_unavailable _)
      | Ok _ ->
        Alcotest.fail "a quote was selected without knowing the position")

let test_passive_quote_row_contract () =
  with_passive_transcript "keeper-passive-quote-contract"
    (fun ~base_dir ~keeper_name ~passive ~trigger ~reply:_ ~succeed:_
         ~succeeded:_ ~rows ->
      let first = passive "101" "one" in
      let second = passive "102" "two" in
      let quote =
        { K.earlier_row_ids = [ first ]; through_row_id = second; omitted_older = 3 }
      in
      let trigger_row = appended_row_id (trigger ~passive_quote:quote "op-retried") in
      (match trigger "op-retried" with
       | Ok (K.Already_present { row_id }) ->
         Alcotest.(check string) "a retry finds the same row" trigger_row row_id
       | Ok (K.Appended _) -> Alcotest.fail "a retry wrote a second user row"
       | Error error -> Alcotest.fail error);
      let stored =
        List.find_map
          (fun (row : K.chat_message) ->
             if String.equal row.id trigger_row then row.passive_quote else None)
          (rows ())
      in
      Alcotest.(check (option (triple (list string) string int)))
        "the retried row keeps what it first quoted"
        (Some (quote_shape quote))
        (Option.map quote_shape stored);
      let path = chat_path ~base_dir ~keeper_name in
      let before = read_file path in
      (match
         K.append_user_message_once ~base_dir ~keeper_name
           ~delivery_key:
             (Keeper_chat_delivery_identity.Connector_message (request_id "m3"))
           ~content:"overheard" ~disposition:K.Passive_row ~passive_quote:quote ()
       with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "a passive row accepted a quote");
      Alcotest.(check string) "the refused row was not written" before (read_file path);
      List.iter
        (fun (label, unreadable) ->
           (match trigger ~passive_quote:unreadable ("op-" ^ label) with
            | Error _ -> ()
            | Ok _ -> Alcotest.failf "a quote with %s was written" label);
           Alcotest.(check string) "an unreadable quote never reaches the file" before
             (read_file path))
        [ "repeat", { quote with earlier_row_ids = [ second ] }
        ; "blank", { quote with through_row_id = " " }
        ; "count", { quote with omitted_older = -1 }
        ];
      let rows_before = List.length (K.load ~base_dir ~keeper_name) in
      let bad_rows =
        [ {|{"id":"bad-role","role":"assistant","content":"x","ts":1.0,"passive_quote":{"through_row_id":"a","earlier_row_ids":[],"omitted_older":0}}|}
        ; {|{"id":"bad-repeat","role":"user","content":"x","ts":1.0,"passive_quote":{"through_row_id":"a","earlier_row_ids":["a"],"omitted_older":0}}|}
        ; {|{"id":"bad-count","role":"user","content":"x","ts":1.0,"passive_quote":{"through_row_id":"a","earlier_row_ids":[],"omitted_older":-1}}|}
        ; {|{"id":"bad-extra","role":"user","content":"x","ts":1.0,"passive_quote":{"through_row_id":"a","earlier_row_ids":[],"omitted_older":0,"at":1}}|}
        ; {|{"id":"bad-passive","role":"user","content":"x","ts":1.0,"disposition":"passive","passive_quote":{"through_row_id":"a","earlier_row_ids":[],"omitted_older":0}}|}
        ; {|{"id":"bad-blank","role":"user","content":"x","ts":1.0,"passive_quote":{"through_row_id":" ","earlier_row_ids":[],"omitted_older":0}}|}
        ; {|{"id":"bad-number","role":"user","content":"x","ts":1.0,"passive_quote":{"through_row_id":"a","earlier_row_ids":[1],"omitted_older":0}}|}
        ]
      in
      List.iter
        (fun line ->
           let channel = open_out_gen [ Open_append ] 0o600 path in
           output_string channel (line ^ "\n");
           close_out channel;
           (match K.load_all_result ~base_dir ~keeper_name with
            | Ok _ -> Alcotest.failf "strict load accepted %s" line
            | Error _ -> ());
           Alcotest.(check int) "a row with an untrusted quote is dropped" rows_before
             (List.length (K.load ~base_dir ~keeper_name));
           let channel = open_out_gen [ Open_trunc; Open_wronly ] 0o600 path in
           output_string channel before;
           close_out channel)
        bad_rows)

(* A reaction row keeps the emoji and the message it was put on as one typed
   value. It has no message id of its own, and the writer and both readers
   refuse one that does. *)
let test_reaction_row_contract () =
  let base_dir = temp_base_path "keeper-chat-store-reaction-row" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
      let keeper_name = "keeper-reaction" in
      let reaction : K.reaction = { emoji = "👍"; reacted_message_id = "101" } in
      let append ?external_message_id ?(reaction = reaction) key =
        K.append_user_message_once ~base_dir ~keeper_name
          ~delivery_key:
            (Keeper_chat_delivery_identity.Connector_message (request_id key))
          ~content:"reacted 👍 to message_id 101 @keeper-reaction"
          ~speaker:
            { K.speaker_id = Some "u1"; speaker_name = Some "ann";
              speaker_authority = K.External }
          ?external_message_id
          ~disposition:(K.Reaction_row reaction)
          ()
      in
      ignore (appended_row_id (append "reaction-1") : string);
      (match append "reaction-1" with
       | Ok (K.Already_present _) -> ()
       | Ok (K.Appended _) -> Alcotest.fail "a redelivery wrote a second row"
       | Error error -> Alcotest.fail error);
      let path = chat_path ~base_dir ~keeper_name in
      let before = read_file path in
      List.iter
        (fun (label, refused) ->
           (match refused () with
            | Error _ -> ()
            | Ok _ -> Alcotest.failf "%s was written" label);
           Alcotest.(check string) (label ^ " never reaches the file") before
             (read_file path))
        [ ( "a reaction row with a message id"
          , fun () -> append ~external_message_id:"555" "reaction-2" )
        ; ( "a reaction without an emoji"
          , fun () -> append ~reaction:{ reaction with emoji = " " } "reaction-3" )
        ; ( "a reaction without a message"
          , fun () ->
              append ~reaction:{ reaction with reacted_message_id = "" } "reaction-4" )
        ];
      (match K.load_all_result ~base_dir ~keeper_name with
       | Ok [ row ] ->
         Alcotest.(check bool) "the row reads back as that reaction" true
           (row.K.disposition = K.Reaction_row reaction);
         Alcotest.(check int) "it names no mention" 0 (List.length row.K.mentions);
         Alcotest.(check (option string)) "it has no message id" None
           row.K.external_message_id
       | Ok rows -> Alcotest.failf "expected 1 row, got %d" (List.length rows)
       | Error error -> Alcotest.fail (K.strict_decode_error_to_string error));
      let valid = {|{"kind":"reaction","emoji":"👍","message_id":"101"}|} in
      let line ?(role = "user") ?(extra = "") disposition =
        Printf.sprintf
          {|{"id":"bad","role":"%s","content":"x","ts":1.0,"disposition":%s%s}|}
          role disposition extra
      in
      List.iter
        (fun bad ->
           let channel = open_out_gen [ Open_append ] 0o600 path in
           output_string channel (bad ^ "\n");
           close_out channel;
           (match K.load_all_result ~base_dir ~keeper_name with
            | Ok _ -> Alcotest.failf "strict load accepted %s" bad
            | Error _ -> ());
           Alcotest.(check int) "an untrusted reaction row is dropped" 1
             (List.length (K.load ~base_dir ~keeper_name));
           let channel = open_out_gen [ Open_trunc; Open_wronly ] 0o600 path in
           output_string channel before;
           close_out channel)
        [ line {|{"kind":"reaction","emoji":"👍"}|}
        ; line {|{"kind":"reaction","emoji":" ","message_id":"101"}|}
        ; line {|{"kind":"other","emoji":"👍","message_id":"101"}|}
        ; line {|{"kind":"reaction","emoji":"👍","message_id":"101","by":"u1"}|}
        ; line {|{"kind":"reaction","emoji":"👍","message_id":101}|}
        ; line ~role:"assistant" valid
        ; line ~extra:{|,"external_message_id":"555"|} valid
        ; line
            ~extra:
              {|,"passive_quote":{"through_row_id":"a","earlier_row_ids":[],"omitted_older":0}|}
            valid
        ])

(* A window of four rows keeps one conversation row. Reaction rows take none of
   that room. *)
let test_a_reaction_takes_no_conversation_room () =
  let base_dir = temp_base_path "keeper-chat-store-reaction-window" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
      let keeper_name = "keeper-reaction-window" in
      let append ?disposition key content =
        K.append_user_message_once ~base_dir ~keeper_name
          ~delivery_key:
            (Keeper_chat_delivery_identity.Connector_message (request_id key))
          ~content
          ~speaker:
            { K.speaker_id = Some "u1"; speaker_name = Some "ann";
              speaker_authority = K.External }
          ?disposition
          ()
        |> appended_row_id
      in
      let react key =
        append
          ~disposition:(K.Reaction_row { emoji = "👍"; reacted_message_id = "101" })
          key "reacted 👍 to message_id 101"
      in
      let message = append "window-message" "hello" in
      let first = react "window-reaction-1" in
      let second = react "window-reaction-2" in
      let page : K.page = K.load_page ~base_dir ~keeper_name ~max_total:4 () in
      Alcotest.(check (list string)) "the message stays beside the reactions"
        [ message; first; second ]
        (List.map (fun (row : K.chat_message) -> row.id) page.messages))

let test_failure_completed_output_roundtrip () =
  let base_dir = temp_base_path "keeper-chat-store-failure-output" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
      let keeper_name = "keeper-failure-output" in
      let operation_id = match Keeper_chat_delivery_identity.Request_id.of_string
          "failure-output-operation" with
        | Ok value -> value
        | Error error -> Alcotest.fail error in
      let delivery_key = Keeper_chat_delivery_identity.Operation operation_id in
      let blocks =
        [ Masc.Keeper_chat_blocks.Image { src = "/api/v1/media/completed"; cap = Some "completed"; mime_type = None }
        ; Masc.Keeper_chat_blocks.Voice
            { secs = Some 1.; wave = None; via = None; size = None
            ; transcript = Some "completed audio"; src = Some "/api/v1/voice/audio/completed" }
        ] in
      (match K.append_user_message_once ~base_dir ~keeper_name ~delivery_key
          ~content:"make media"
          ~speaker:{ K.speaker_id = None; speaker_name = None; speaker_authority = K.Owner } () with
       | Ok _ -> () | Error error -> Alcotest.fail error);
      let append_failure () = K.append_request_failure_once ~base_dir ~keeper_name
          ~delivery_key ~content:"provider disconnected after media"
          ~turn_ref:(Ids.Turn_ref.make ~trace_id:"failure-output" ~absolute_turn:1)
          ~blocks () in
      (match append_failure () with Ok _ -> () | Error error -> Alcotest.fail error);
      let before = read_file (chat_path ~base_dir ~keeper_name) in
      (match append_failure () with Ok _ -> () | Error error -> Alcotest.fail error);
      Alcotest.(check string) "re-entry preserves one failure terminal" before
        (read_file (chat_path ~base_dir ~keeper_name));
      (match K.append_assistant_message_once ~base_dir ~keeper_name ~delivery_key
          ~content:"must not create a contradictory terminal" () with
       | Ok (K.Already_present _) -> ()
       | Ok (K.Appended _) -> Alcotest.fail "failure and reply used different terminal authority"
       | Error error -> Alcotest.fail error);
      Alcotest.(check string) "success cannot append after the same failed terminal" before
        (read_file (chat_path ~base_dir ~keeper_name));
      let messages = K.load ~base_dir ~keeper_name in
      (match messages with
       | [_user; failure] ->
         Alcotest.(check bool) "completed media survives failure reload" true
           (failure.blocks = Some blocks)
       | _ -> Alcotest.fail "expected accepted input and one failure terminal");
      let trace = B.Trace { trace =
          [B.Trace_reason { text = "completed reasoning"; detail = None; ts = None }]
          ; omitted = 0 } in
      let projected = K.to_json_array
          ~trace_block_by_turn_ref:(fun _ -> Some trace) messages in
      (match projected with
       | `List [_user; `Assoc fields] ->
         Alcotest.(check bool) "failure history preserves completed media and trace" true
           (List.assoc_opt "blocks" fields = Some (B.blocks_to_yojson (blocks @ [trace])));
         Alcotest.(check bool) "failure history has one row classifier" false
           (List.mem_assoc "kind" fields)
       | _ -> Alcotest.fail "failure history projection lost its terminal row");
      let pending = MS.pending_messages_of_messages ~targets:[keeper_name] messages in
      Alcotest.(check int) "completed output does not acknowledge failed input" 1
        (List.length pending))

let test_failure_after_reply_preserves_terminal_authority () =
  let base_dir = temp_base_path "keeper-chat-terminal-authority" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) (fun () ->
    let keeper_name = "keeper-terminal-authority" in
    let delivery_key = failure_key "terminal-authority-operation" in
    let append = K.append_assistant_message_once ~base_dir ~keeper_name ~delivery_key
        ~content:"completed reply" () in
    (match append with Ok _ -> () | Error error -> Alcotest.fail error);
    let before = read_file (chat_path ~base_dir ~keeper_name) in
    (match K.append_request_failure_once ~base_dir ~keeper_name ~delivery_key
        ~content:"later delivery failed" () with
     | Ok (K.Already_present _) -> ()
     | Ok (K.Appended _) -> Alcotest.fail "a later failure replaced or duplicated speech"
     | Error error -> Alcotest.fail error);
    Alcotest.(check string) "later delivery failure cannot erase persisted speech" before
      (read_file (chat_path ~base_dir ~keeper_name)))

(* The route a caller derives from a stored record is read only by the call
   that writes the row; a call that finds the row present leaves it unread. *)
let test_failure_route_is_read_only_when_the_row_is_written () =
  let base_dir = temp_base_path "keeper-chat-failure-route" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) (fun () ->
    let keeper_name = "keeper-failure-route" in
    let delivery_key = failure_key "failure-route-operation" in
    let route conversation_id =
      lazy { K.Row_route.surface = None; conversation_id = Some conversation_id }
    in
    let append route =
      K.append_request_failure_once ~base_dir ~keeper_name ~delivery_key
        ~content:"the server restarted" ~route ()
    in
    let first = route "written-route" in
    (match append first with
     | Ok (K.Appended _) -> ()
     | Ok (K.Already_present _) -> Alcotest.fail "the first failure row was already present"
     | Error error -> Alcotest.fail error);
    Alcotest.(check bool) "the call that writes the row reads its route" true
      (Lazy.is_val first);
    let second = route "unread-route" in
    (match append second with
     | Ok (K.Already_present _) -> ()
     | Ok (K.Appended _) -> Alcotest.fail "a present failure row was written again"
     | Error error -> Alcotest.fail error);
    Alcotest.(check bool) "a call that finds the row present leaves its route unread"
      false (Lazy.is_val second);
    match K.load ~base_dir ~keeper_name with
    | [ row ] ->
      Alcotest.(check (option string)) "the row carries the written route"
        (Some "written-route") row.K.conversation_id
    | rows -> Alcotest.failf "expected one failure row, got %d" (List.length rows))

let test_unknown_row_contract_cannot_acknowledge_input () =
  List.iter
    (fun unknown ->
       let base_dir = temp_base_path "keeper-chat-store-kind-invalid" in
       Fun.protect
         ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
         (fun () ->
            let keeper_name = "keeper-chat-kind-invalid" in
            let path = chat_path ~base_dir ~keeper_name in
            let turn_ref = Ids.Turn_ref.make ~trace_id:"kind-authority" ~absolute_turn:1 in
            let user =
              `Assoc
                [ "id", `String "pending-user"; "role", `String "user"
                ; "content", `String "please check"; "ts", `Float 1.0
                ; "speaker_authority", `String "owner"
                ; "turn_ref", `String (Ids.Turn_ref.to_string turn_ref)
                ]
            in
            let assistant =
              `Assoc
                [ "id", `String "invalid-kind"; "role", `String "assistant"
                ; "content", `String "done"; "ts", `Float 2.0
                ; "turn_ref", `String (Ids.Turn_ref.to_string turn_ref)
                ; "unexpected_metadata", unknown
                ]
            in
            let invalid_payload = Read_drop_reason.to_wire Read_drop_reason.Invalid_payload in
            let before = drop_value invalid_payload in
            write_file path
              (Yojson.Safe.to_string user ^ "\n"
               ^ Yojson.Safe.to_string assistant ^ "\n");
            let messages = K.load ~base_dir ~keeper_name in
            Alcotest.(check (list string)) "invalid assistant is excluded"
              [ "pending-user" ] (List.map (fun (m : K.chat_message) -> m.id) messages);
            Alcotest.(check (float 0.001)) "invalid kind is reported" 1.0
              (drop_value invalid_payload -. before);
            let pending = MS.pending_messages_of_messages ~targets:[ keeper_name ] messages in
            Alcotest.(check int) "input remains pending" 1 (List.length pending);
            match K.load_all_result ~base_dir ~keeper_name with
            | Error _ -> ()
            | Ok _ -> Alcotest.fail "strict reader accepted an invalid kind"))
    [ `String "weird"; `String ""; `String " "; `Int 1; `Null; `Bool false ]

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

let test_append_turn_redacts_supplied_thinking_blocks () =
  let base_dir = temp_base_path "keeper-chat-store-thinking-redact" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-thinking-redact" in
      let root = secret_root_default ~base_dir ~keeper_name in
      let secret = "thinking.secret!" in
      write_file (Filename.concat (Filename.concat root "env") "GH_TOKEN") secret;
      K.append_turn
        ~base_dir
        ~keeper_name
        ~user_content:"think"
        ~user_attachments:[]
        ~assistant_content:"done"
        ~blocks:
          [ B.Thinking
              { content = "private reasoning uses " ^ secret; redacted = false }
          ]
        ();
      let raw = read_file (chat_path ~base_dir ~keeper_name) in
      Alcotest.(check bool) "thinking secret not persisted" false
        (String_util.contains_substring raw secret);
      Alcotest.(check bool) "redaction marker persisted" true
        (String_util.contains_substring raw "[REDACTED]");
      let messages = K.load ~base_dir ~keeper_name in
      let assistant =
        List.find
          (fun (m : K.chat_message) -> K.Role.equal m.role K.Role.Assistant)
          messages
      in
      match assistant.K.blocks with
      | Some [ B.Thinking thinking ] ->
        Alcotest.(check bool) "thinking content redacted on load" false
          (String_util.contains_substring thinking.content secret);
        Alcotest.(check bool) "thinking redaction marker visible" true
          (String_util.contains_substring thinking.content "[REDACTED]")
      | Some _ -> Alcotest.fail "expected exactly one thinking block"
      | None -> Alcotest.fail "assistant thinking block missing")

let test_append_turn_redacts_all_supplied_block_strings () =
  let base_dir = temp_base_path "keeper-chat-store-rich-block-redact" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-rich-block-redact" in
      let root = secret_root_default ~base_dir ~keeper_name in
      let secret = "rich-block.secret!" in
      write_file (Filename.concat (Filename.concat root "env") "GH_TOKEN") secret;
      K.append_turn
        ~base_dir
        ~keeper_name
        ~user_content:"render"
        ~user_attachments:[]
        ~assistant_content:"done"
        ~blocks:
          [ B.Code
              { cap = Some ("shell " ^ secret)
              ; html = "echo " ^ secret
              ; source = Some ("source " ^ secret)
              }
          ; B.Mermaid
              { source = "graph TD\nA[" ^ secret ^ "]"
              ; caption = Some ("flow " ^ secret)
              }
          ; B.Trace
              { omitted = 0
              ; trace =
                  [ B.Trace_think
                      { text = "thinking " ^ secret
                      ; content_withheld = false
                      ; ts = Some ("ts-" ^ secret)
                      ; agent_core_block_index = None
                      }
                  ; B.Trace_reason
                      { text = "reason " ^ secret
                      ; detail = Some ("detail " ^ secret)
                      ; ts = None
                      }
                  ; B.Trace_tool
                      { name = "tool " ^ secret
                      ; tool_call_id = Some ("call " ^ secret)
                      ; execution_id =
                          Some (Ids.Execution_id.of_string "exec-redaction-test")
                      ; status = Some B.Trace_tool_err
                      ; dur = Some ("dur " ^ secret)
                      ; args =
                          Some
                            (`Assoc
                              [ "token", `String secret
                              ; "api_token", `String "plain-non-pattern-value"
                              ; "nested", `List [ `String ("nested " ^ secret) ]
                              ; "key " ^ secret, `String "benign value"
                              ])
                      ; result =
                          Some
                            (`Assoc
                              [ "password", `String "ordinary-value"
                              ; "summary", `String ("result " ^ secret)
                              ])
                      ; ts = Some ("ts " ^ secret)
                      ; agent_core_block_index = None
                      }
                  ]
              }
          ]
        ();
      let raw = read_file (chat_path ~base_dir ~keeper_name) in
      Alcotest.(check bool) "rich block secret not persisted" false
        (String_util.contains_substring raw secret);
      Alcotest.(check bool) "sensitive keyed value not persisted" false
        (String_util.contains_substring raw "plain-non-pattern-value");
      Alcotest.(check bool) "sensitive password value not persisted" false
        (String_util.contains_substring raw "ordinary-value");
      Alcotest.(check bool) "rich block redaction marker persisted" true
        (String_util.contains_substring raw "[REDACTED]");
      let messages = K.load ~base_dir ~keeper_name in
      let assistant =
        List.find
          (fun (m : K.chat_message) -> K.Role.equal m.role K.Role.Assistant)
          messages
      in
      match assistant.K.blocks with
      | Some blocks ->
        let json = Yojson.Safe.to_string (B.blocks_to_yojson blocks) in
        Alcotest.(check bool) "loaded blocks hide secret" false
          (String_util.contains_substring json secret);
        Alcotest.(check bool) "loaded blocks hide sensitive keyed value" false
          (String_util.contains_substring json "plain-non-pattern-value");
        Alcotest.(check bool) "loaded blocks hide sensitive password value" false
          (String_util.contains_substring json "ordinary-value");
        Alcotest.(check bool) "loaded blocks keep redaction marker" true
          (String_util.contains_substring json "[REDACTED]")
      | None -> Alcotest.fail "assistant rich blocks missing")

(* Read-boundary redaction: rows written before this PR (or by any path that
   bypasses the write-boundary redactors) must still have caller-supplied
   blocks and audio scrubbed before they are served by [load] / [to_json_array]. *)
let test_load_redacts_raw_persisted_blocks_and_audio () =
  let base_dir = temp_base_path "keeper-chat-store-raw-blocks-audio-redact" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-raw-blocks-audio-redact" in
      let root = secret_root_default ~base_dir ~keeper_name in
      let secret = "raw-blocks-audio.secret!" in
      write_file (Filename.concat (Filename.concat root "env") "GH_TOKEN") secret;
      let path = chat_path ~base_dir ~keeper_name in
      let audio_json =
        `Assoc
          [ ("token", `String "voice-token-raw")
          ; ("mime", `String "audio/mpeg")
          ; ("message_text", `String ("caption " ^ secret))
          ; ("audio_url", `String ("https://cdn.example.com/audio?sig=" ^ secret))
          ]
      in
      let blocks_json =
        B.blocks_to_yojson
          [ B.Text { html = "paragraph " ^ secret }
          ; B.Code { cap = None; html = "code " ^ secret; source = None }
          ]
      in
      let row =
        `Assoc
          [ ("id", `String "raw-rich-secret-row")
          ; ("role", `String "assistant")
          ; ("content", `String ("content " ^ secret))
          ; ("ts", `Float 1.0)
          ; ("audio", audio_json)
          ; ("blocks", blocks_json)
          ]
      in
      write_file path (Yojson.Safe.to_string row ^ "\n");
      let messages = K.load ~base_dir ~keeper_name in
      match messages with
      | [ msg ] ->
        Alcotest.(check bool) "raw content redacted on load" false
          (String_util.contains_substring msg.K.content secret);
        (match msg.K.audio with
         | Some audio ->
           Alcotest.(check bool) "raw audio message_text redacted on load" false
             (String_util.contains_substring audio.message_text secret);
           let audio_url_contains_secret =
             match audio.audio_url with
             | Some url -> String_util.contains_substring url secret
             | None -> false
           in
           Alcotest.(check bool) "raw audio audio_url redacted on load" false
             audio_url_contains_secret
         | None -> Alcotest.fail "raw audio missing");
        Alcotest.(check bool) "raw blocks redacted on load" false
          (match msg.K.blocks with
           | Some blocks ->
             String_util.contains_substring (Yojson.Safe.to_string (B.blocks_to_yojson blocks)) secret
           | None -> true);
        let json = K.to_json_array messages in
        let s = Yojson.Safe.to_string json in
        Alcotest.(check bool) "to_json_array hides raw persisted secret" false
          (String_util.contains_substring s secret);
        Alcotest.(check bool) "redaction marker present in served payload" true
          (String_util.contains_substring s "[REDACTED]")
      | messages ->
        Alcotest.failf "expected 1 message, got %d" (List.length messages))

(* Write-boundary redaction: assistant-initiated messages can carry a synthesized
   voice clip; [message_text] and [audio_url] are caller/free-form surfaces and
   must be scrubbed before [encode_line] persists them. *)
let test_append_assistant_message_redacts_audio () =
  let base_dir = temp_base_path "keeper-chat-store-assistant-audio-redact" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-assistant-audio-redact" in
      let root = secret_root_default ~base_dir ~keeper_name in
      let secret = "assistant-audio.secret!" in
      write_file (Filename.concat (Filename.concat root "env") "GH_TOKEN") secret;
      K.append_assistant_message_result ~base_dir ~keeper_name
        ~content:("spoken " ^ secret)
        ~audio:
          { K.token = "voice-token-redact"
          ; audio_url = Some ("https://cdn.example.com/audio?sig=" ^ secret)
          ; mime = "audio/mpeg"
          ; duration_sec = Some 1.23
          ; message_text = "caption " ^ secret
          ; device_id = Some "device-1"
          ; expired = false
          }
        () |> Result.get_ok |> ignore;
      let raw = read_file (chat_path ~base_dir ~keeper_name) in
      Alcotest.(check bool) "assistant content secret not persisted" false
        (String_util.contains_substring raw secret);
      Alcotest.(check bool) "assistant audio_url secret not persisted" false
        (String_util.contains_substring raw ("https://cdn.example.com/audio?sig=" ^ secret));
      Alcotest.(check bool) "assistant audio message_text secret not persisted" false
        (String_util.contains_substring raw ("caption " ^ secret));
      Alcotest.(check bool) "redaction marker persisted" true
        (String_util.contains_substring raw "[REDACTED]");
      let messages = K.load ~base_dir ~keeper_name in
      match messages with
      | [ msg ] ->
        Alcotest.(check bool) "loaded assistant content redacted" false
          (String_util.contains_substring msg.K.content secret);
        (match msg.K.audio with
         | Some audio ->
           Alcotest.(check bool) "loaded audio message_text redacted" false
             (String_util.contains_substring audio.message_text secret);
           let audio_url_contains_secret =
             match audio.audio_url with
             | Some url -> String_util.contains_substring url secret
             | None -> false
           in
           Alcotest.(check bool) "loaded audio audio_url redacted" false
             audio_url_contains_secret
         | None -> Alcotest.fail "loaded audio missing")
      | messages ->
        Alcotest.failf "expected 1 message, got %d" (List.length messages))

(* append_turn stamps the supplied turn_ref on every row of the
   completed turn, it round-trips through load, and to_json_array exposes it
   for the history endpoint. *)
let test_turn_ref_persisted_on_turn_rows () =
  let base_dir = temp_base_path "keeper-chat-store-turnref" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-turnref" in
      let tref = Ids.Turn_ref.make ~trace_id:"trace-abc" ~absolute_turn:7 in
      K.append_turn ~base_dir ~keeper_name ~user_content:"do it"
        ~user_attachments:[]
        ~tool_calls:[ { K.call_id = "t1"; execution_id = None; call_name = "Read"; args = "{}" } ]
        ~turn_ref:tref ~assistant_content:"done" ();
      let messages = K.load ~base_dir ~keeper_name in
      List.iter
        (fun (m : K.chat_message) ->
          match m.turn_ref with
          | Some tr ->
              Alcotest.(check string)
                (Printf.sprintf "turn_ref on %s row" (K.Role.to_label m.role))
                "trace-abc#7"
                (Ids.Turn_ref.to_string tr)
          | None -> Alcotest.fail "missing turn_ref on a completed-turn row")
        messages;
      let s = Yojson.Safe.to_string (K.to_json_array messages) in
      Alcotest.(check bool) "turn_ref present in to_json_array" true
        (String_util.contains_substring s "trace-abc#7"))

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

(* A malformed persisted turn_ref is surfaced as a read drop and reads as
   [None] — never repaired — while the row itself stays valid. *)
let test_turn_ref_malformed_reads_none () =
  let base_dir = temp_base_path "keeper-chat-store-turnref-bad" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-turnref-bad" in
      let path = chat_path ~base_dir ~keeper_name in
      write_file path
        ({|{"id":"bad-turn-ref","role":"assistant","content":"x","ts":1.0,"turn_ref":"no-separator"}|}
        ^ "\n");
      match K.load ~base_dir ~keeper_name with
      | [ m ] ->
          Alcotest.(check bool) "malformed turn_ref reads as None" true
            (m.turn_ref = None)
      | messages ->
          Alcotest.failf "expected 1 message, got %d" (List.length messages))

(* Half a provenance pair answers no question, so the row reader refuses to
   decode it: a delivery_key without its transcript_slot cannot say which row
   of the delivery this is. It is a read drop, not a row drop — the message
   still loads, exactly as for a malformed turn_ref. *)
let test_half_provenance_reads_none () =
  let base_dir = temp_base_path "keeper-chat-store-half-provenance" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-half-provenance" in
      let path = chat_path ~base_dir ~keeper_name in
      let invalid_payload = Read_drop_reason.to_wire Read_drop_reason.Invalid_payload in
      let before = drop_value invalid_payload in
      write_file path
        ({|{"id":"half-pair","role":"user","content":"x","ts":1.0,"delivery_key":{"kind":"operation","operation_id":"kmsg-half-pair"}}|}
        ^ "\n");
      (match K.load ~base_dir ~keeper_name with
       | [ m ] ->
           Alcotest.(check bool) "row survives the half pair" true
             (String.equal m.K.content "x");
           Alcotest.(check bool) "half pair reads as None" true
             (m.K.delivery_provenance = None)
       | messages ->
           Alcotest.failf "expected 1 message, got %d" (List.length messages));
      Alcotest.(check (float 0.001)) "drop counted as invalid payload"
        1.0
        (drop_value invalid_payload -. before))

(* The same undecodable row is not cosmetic: the append-once reader must
   fail rather than skip it, because skipping would report "not appended
   yet" for a delivery that may already be on disk. This pins the
   [chat_message.delivery_provenance] contract in the .mli. *)
let test_half_provenance_blocks_append_once () =
  let base_dir = temp_base_path "keeper-chat-store-half-provenance-append" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-half-provenance-append" in
      let path = chat_path ~base_dir ~keeper_name in
      write_file path
        ({|{"id":"half-pair","role":"user","content":"x","ts":1.0,"delivery_key":{"kind":"operation","operation_id":"kmsg-half-pair"}}|}
        ^ "\n");
      let request_id =
        match
          Keeper_chat_delivery_identity.Request_id.of_string "kmsg-after-half"
        with
        | Ok request_id -> request_id
        | Error detail -> Alcotest.fail detail
      in
      let delivery_key = Keeper_chat_delivery_identity.Operation request_id in
      match
        K.append_user_message_once ~base_dir ~keeper_name ~delivery_key
          ~content:"blocked" ()
      with
      | Error _ -> ()
      | Ok _ ->
          Alcotest.fail
            "append-once accepted a file holding an undecodable provenance row")

(* The idempotent append-once paths persist the exact delivery provenance on
   the row; load and [to_json_array] preserve both the delivery key and the
   transcript slot so every consumer uses the append-once SSOT. *)
let test_delivery_key_round_trip_to_json_array () =
  let base_dir = temp_base_path "keeper-chat-store-delivery-key" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-delivery-key" in
      let request_id =
        match
          Keeper_chat_delivery_identity.Request_id.of_string
            "kmsg-turn-identity-1"
        with
        | Ok request_id -> request_id
        | Error detail -> Alcotest.fail detail
      in
      let delivery_key =
        Keeper_chat_delivery_identity.Operation request_id
      in
      (match
         K.append_user_message_once ~base_dir ~keeper_name ~delivery_key
           ~content:"hello" ()
       with
       | Ok (K.Appended _) -> ()
       | Ok (K.Already_present _) ->
           Alcotest.fail "user row unexpectedly already present"
       | Error detail -> Alcotest.fail detail);
      (match
         K.append_assistant_message_once ~base_dir ~keeper_name ~delivery_key
           ~content:"hi" ()
       with
       | Ok (K.Appended _) -> ()
       | Ok (K.Already_present _) ->
           Alcotest.fail "assistant row unexpectedly already present"
       | Error detail -> Alcotest.fail detail);
      let messages = K.load ~base_dir ~keeper_name in
      Alcotest.(check int) "two rows loaded" 2 (List.length messages);
      List.iter
        (fun (m : K.chat_message) ->
          match m.delivery_provenance with
          | Some provenance ->
              Alcotest.(check bool)
                (Printf.sprintf "delivery_key on %s row"
                   (K.Role.to_label m.role))
                true
                (Keeper_chat_delivery_identity.delivery_key_equal
                   provenance.delivery_key
                   delivery_key)
          | None ->
              Alcotest.fail "missing delivery_provenance on append-once row")
        messages;
      let open Yojson.Safe.Util in
      match K.to_json_array messages with
      | `List rows ->
          List.iter
            (fun row ->
              let key_json = row |> member "delivery_key" in
              Alcotest.(check string) "delivery_key kind" "operation"
                (key_json |> member "kind" |> to_string);
              Alcotest.(check string) "delivery_key operation_id"
                "kmsg-turn-identity-1"
                (key_json |> member "operation_id" |> to_string);
              let slot_kind = row |> member "transcript_slot" |> member "kind" |> to_string in
              let expected_slot =
                match row |> member "role" |> to_string with
                | "user" -> "accepted_user"
                | "assistant" -> "terminal_result"
                | role -> Alcotest.failf "unexpected role %s" role
              in
              Alcotest.(check string) "transcript slot kind" expected_slot slot_kind)
            rows
      | _ -> Alcotest.fail "to_json_array must return a list")

(* Rows written by the plain append paths carry no delivery identity; the
   history payload omits the field entirely (shape unchanged for them). *)
let test_delivery_key_absent_on_plain_append () =
  let base_dir = temp_base_path "keeper-chat-store-delivery-key-absent" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-delivery-key-absent" in
      K.append_turn ~base_dir ~keeper_name ~user_content:"hi"
        ~user_attachments:[] ~assistant_content:"hello" ();
      let messages = K.load ~base_dir ~keeper_name in
      List.iter
        (fun (m : K.chat_message) ->
          Alcotest.(check bool) "plain append row has no delivery_key" true
            (m.delivery_provenance = None))
        messages;
      let open Yojson.Safe.Util in
      match K.to_json_array messages with
      | `List rows ->
          List.iter
            (fun row ->
              Alcotest.(check bool) "delivery_key field omitted" true
                (row |> member "delivery_key" |> ( = ) `Null);
              Alcotest.(check bool) "transcript_slot field omitted" true
                (row |> member "transcript_slot" |> ( = ) `Null))
            rows
      | _ -> Alcotest.fail "to_json_array must return a list")

(* A malformed persisted delivery_key is surfaced as a read drop and reads
   as [None] — the row itself stays valid, same convention as turn_ref. *)
let test_delivery_key_malformed_reads_none () =
  let base_dir = temp_base_path "keeper-chat-store-delivery-key-bad" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-delivery-key-bad" in
      let path = chat_path ~base_dir ~keeper_name in
      let invalid_payload = Read_drop_reason.to_wire Read_drop_reason.Invalid_payload in
      let before = drop_value invalid_payload in
      write_file path
        ({|{"id":"bad-delivery-key","role":"user","content":"x","ts":1.0,"delivery_key":{"kind":"not_a_kind","request_id":"kmsg-1"}}|}
        ^ "\n");
      (match K.load ~base_dir ~keeper_name with
       | [ m ] ->
           Alcotest.(check bool) "malformed delivery_key reads as None" true
             (m.delivery_provenance = None)
       | messages ->
           Alcotest.failf "expected 1 message, got %d" (List.length messages));
      Alcotest.(check (float 0.001)) "drop counted as invalid payload" 1.0
        (drop_value invalid_payload -. before))

let operation_delivery_key value =
  match Keeper_chat_delivery_identity.Request_id.of_string value with
  | Ok request_id -> Keeper_chat_delivery_identity.Operation request_id
  | Error detail -> Alcotest.fail detail

let persisted_provenance_row ~id ~role ~content ~delivery_key ~transcript_slot
    ?execution_id ?tool_call_name () =
  let provenance : Keeper_chat_delivery_identity.delivery_provenance =
    { delivery_key; transcript_slot }
  in
  `Assoc
    ([ "id", `String id
     ; "role", `String role
     ; "content", `String content
     ; "ts", `Float 1.0
     ]
     @ Keeper_chat_delivery_identity.delivery_provenance_fields provenance
     @ Option.fold ~none:[]
         ~some:(fun execution_id -> [ "execution_id", `String execution_id ])
         execution_id
     @ Option.fold ~none:[]
         ~some:(fun tool_call_name ->
           [ "tool_call_name", `String tool_call_name ])
         tool_call_name)
;;

let persisted_canonical_tool_row ~id ~delivery_key ~execution_id ~ordinal =
  persisted_provenance_row ~id ~role:"tool" ~content:"{}" ~delivery_key
    ~transcript_slot:
      (Keeper_chat_delivery_identity.Tool_call
         { execution_id = Ids.Execution_id.of_string execution_id; ordinal })
    ~execution_id ~tool_call_name:"Read" ()
;;

let test_duplicate_provenance_poisons_whole_delivery_key () =
  let base_dir = temp_base_path "keeper-chat-store-duplicate-provenance" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-duplicate-provenance" in
      let path = chat_path ~base_dir ~keeper_name in
      let delivery_key = operation_delivery_key "kmsg-duplicate-provenance" in
      let row id =
        persisted_provenance_row ~id ~role:"user" ~content:"hello"
          ~delivery_key
          ~transcript_slot:Keeper_chat_delivery_identity.Accepted_user ()
      in
      write_file path
        (String.concat "\n"
           [ Yojson.Safe.to_string (row "duplicate-a")
           ; Yojson.Safe.to_string (row "duplicate-b")
           ]
         ^ "\n");
      let before = read_file path in
      (match
         K.append_assistant_message_once ~base_dir ~keeper_name ~delivery_key
           ~content:"must not append" ()
       with
       | Error _ -> ()
       | Ok _ ->
         Alcotest.fail
           "a duplicate accepted-user provenance did not quarantine its delivery");
      Alcotest.(check string) "quarantined delivery stays byte-identical" before
        (read_file path);
      match
        K.append_user_message_once ~base_dir ~keeper_name
          ~delivery_key:(operation_delivery_key "kmsg-unrelated-after-duplicate")
          ~content:"fresh" ()
      with
      | Ok (K.Appended _) -> ()
      | Ok (K.Already_present _) -> Alcotest.fail "fresh delivery already existed"
      | Error detail ->
        Alcotest.failf "duplicate provenance poisoned an unrelated delivery: %s"
          detail)
;;

let settled_failure key content =
  { K.Settled_failure.delivery_key = operation_delivery_key key
  ; content
  ; failure_kind = None
  ; turn_ref = None
  ; route = lazy K.Row_route.none
  ; tool_calls = lazy []
  }
;;

let settled_failure_rows path =
  read_file path |> String.split_on_char '\n'
  |> List.filter (fun line -> String.trim line <> "")
  |> List.length
;;

let test_settlement_reuses_an_existing_terminal_failure () =
  let base_dir = temp_base_path "keeper-chat-store-terminal-failure" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
      let keeper_name = "keeper-chat-terminal-failure" in
      let path = chat_path ~base_dir ~keeper_name in
      let delivery_key = operation_delivery_key "kmsg-detailed-failure" in
      let content = "The model provider refused the request" in
      let row_id =
        match K.append_request_failure_once ~base_dir ~keeper_name ~delivery_key ~content () with
        | Ok (K.Appended { row_id }) -> row_id
        | Ok (K.Already_present _) -> Alcotest.fail "the terminal row already existed"
        | Error detail -> Alcotest.fail detail
      in
      let before = read_file path in
      let route = lazy (Alcotest.fail "a reused row must not force the settlement route") in
      let tool_calls = lazy (Alcotest.fail "a reused row must not read the tool calls") in
      let generic = "The operation could not complete" in
      (match K.append_settled_failure_once ~base_dir ~keeper_name
          ~delivery_key ~content:generic ~route ~tool_calls () with
       | Ok (K.Already_present { row_id = existing }) ->
         Alcotest.(check string) "single settlement returns the terminal row" row_id existing
       | Ok (K.Appended _) -> Alcotest.fail "the single settlement added a second failure"
       | Error detail -> Alcotest.fail detail);
      let candidate =
        { (settled_failure "kmsg-detailed-failure" generic) with route; tool_calls }
      in
      (match K.append_settled_failures_once ~base_dir ~keeper_name [ (), candidate ] with
       | Ok [ (), Ok (K.Already_present { row_id = existing }) ] ->
         Alcotest.(check string) "batch settlement returns the terminal row" row_id existing
       | Ok [ (), Ok (K.Appended _) ] -> Alcotest.fail "batch settlement added a second failure"
       | Ok [ (), Error detail ] -> Alcotest.fail detail
       | Ok ([] | _ :: _ :: _) -> Alcotest.fail "batch settlement returned the wrong number of receipts"
       | Error detail -> Alcotest.fail detail);
      Alcotest.(check string) "both settlement paths preserve the detailed row bytes" before
        (read_file path);
      let assistant_key = operation_delivery_key "kmsg-assistant-then-settlement" in
      (match K.append_assistant_message_once ~base_dir ~keeper_name
          ~delivery_key:assistant_key ~content:"Assistant output" () with
       | Ok (K.Appended _) -> ()
       | Ok (K.Already_present _) -> Alcotest.fail "the assistant row already existed"
       | Error detail -> Alcotest.fail detail);
      (match K.append_settled_failure_once ~base_dir ~keeper_name
          ~delivery_key:assistant_key ~content:generic ~route:(lazy K.Row_route.none)
          ~tool_calls:(lazy []) () with
       | Ok (K.Appended _) -> ()
       | Ok (K.Already_present _) -> Alcotest.fail "assistant output absorbed the settlement failure"
       | Error detail -> Alcotest.fail detail);
      Alcotest.(check int) "assistant output and its settlement both remain" 3
        (settled_failure_rows path))
;;

(* One read answers every failure as the single append would: an earlier row
   is found, a missing one is appended once, and a key repeated in the batch
   reuses the row the batch added. A second batch changes nothing. *)
let test_settled_failure_batch_answers_each_failure_once () =
  let base_dir = temp_base_path "keeper-chat-store-settled-failure-batch" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-settled-failure-batch" in
      let path = chat_path ~base_dir ~keeper_name in
      let earlier =
        match
          K.append_settled_failure_once ~base_dir ~keeper_name
            ~delivery_key:(operation_delivery_key "kmsg-batch-earlier")
            ~content:"earlier failure" ~route:(lazy K.Row_route.none) ~tool_calls:(lazy []) ()
        with
        | Ok (K.Appended { row_id }) -> row_id
        | Ok (K.Already_present _) -> Alcotest.fail "the earlier failure already existed"
        | Error detail -> Alcotest.fail detail
      in
      let batch =
        [ "earlier", settled_failure "kmsg-batch-earlier" "earlier failure"
        ; "first", settled_failure "kmsg-batch-new" "new failure"
        ; "repeat", settled_failure "kmsg-batch-new" "new failure"
        ; "second", settled_failure "kmsg-batch-other" "other failure"
        ]
      in
      let answers =
        match K.append_settled_failures_once ~base_dir ~keeper_name batch with
        | Ok answers -> answers
        | Error detail -> Alcotest.fail detail
      in
      let answer tag =
        match List.assoc_opt tag answers with
        | Some (Ok answer) -> answer
        | Some (Error detail) -> Alcotest.failf "%s was refused: %s" tag detail
        | None -> Alcotest.failf "%s has no answer" tag
      in
      Alcotest.(check (list string)) "every failure is answered beside its tag"
        [ "earlier"; "first"; "repeat"; "second" ] (List.map fst answers);
      (match answer "earlier" with
       | K.Already_present { row_id } ->
         Alcotest.(check string) "the earlier row answers" earlier row_id
       | K.Appended _ -> Alcotest.fail "the earlier failure was appended again");
      let first =
        match answer "first" with
        | K.Appended { row_id } -> row_id
        | K.Already_present _ -> Alcotest.fail "the new failure already existed"
      in
      (match answer "repeat" with
       | K.Already_present { row_id } ->
         Alcotest.(check string) "a repeated key reuses the batch's row" first row_id
       | K.Appended _ -> Alcotest.fail "a repeated key was appended twice");
      (match answer "second" with
       | K.Appended _ -> ()
       | K.Already_present _ -> Alcotest.fail "the other failure already existed");
      Alcotest.(check int) "one row per failure" 3 (settled_failure_rows path);
      let before = read_file path in
      (match K.append_settled_failures_once ~base_dir ~keeper_name batch with
       | Ok answers ->
         List.iter (fun (tag, answer) -> match answer with
           | Ok (K.Already_present _) -> ()
           | Ok (K.Appended _) -> Alcotest.failf "%s was appended again" tag
           | Error detail -> Alcotest.failf "%s was refused: %s" tag detail) answers
       | Error detail -> Alcotest.fail detail);
      Alcotest.(check string) "a second batch leaves the transcript unchanged" before
        (read_file path))
;;

(* The batch writes the row the single append writes: same role, redacted
   content, route and provenance; only the id and time are minted per row. *)
let test_settled_failure_batch_writes_the_single_append_row () =
  let base_dir = temp_base_path "keeper-chat-store-settled-failure-parity" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let route =
        { K.Row_route.surface = Some (Masc.Surface_ref.Dashboard { session_id = Some "session" })
        ; conversation_id = Some "conversation"
        }
      in
      let delivery_key = operation_delivery_key "kmsg-batch-parity" in
      let content = "Keeper request failed: parity" in
      (match
         K.append_settled_failure_once ~base_dir ~keeper_name:"single-keeper" ~delivery_key
           ~content ~route:(lazy route) ~tool_calls:(lazy []) ()
       with
       | Ok (K.Appended _) -> ()
       | Ok (K.Already_present _) | Error _ -> Alcotest.fail "the single append wrote nothing");
      (match
         K.append_settled_failures_once ~base_dir ~keeper_name:"batch-keeper"
           [ ( ()
             , { K.Settled_failure.delivery_key
               ; content
               ; failure_kind = None
               ; turn_ref = None
               ; route = lazy route
               ; tool_calls = lazy []
               } )
           ]
       with
       | Ok [ (), Ok (K.Appended _) ] -> ()
       | Ok _ | Error _ -> Alcotest.fail "the batch wrote nothing");
      let row keeper_name =
        match K.load ~base_dir ~keeper_name with
        | [ (row : K.chat_message) ] ->
          ( row.role, row.content
          , Option.map Masc.Surface_ref.to_json row.surface, row.conversation_id
          , Option.map
              (fun (provenance : Keeper_chat_delivery_identity.delivery_provenance) ->
                 Keeper_chat_delivery_identity.delivery_provenance_fields provenance)
              row.delivery_provenance )
        | rows -> Alcotest.failf "%s holds %d rows" keeper_name (List.length rows)
      in
      Alcotest.(check bool) "the batch row equals the single row apart from id and time" true
        (row "single-keeper" = row "batch-keeper"))
;;

(* A quarantined key refuses only its own failure; the rest of the batch is
   appended and the quarantined rows stay as they were. *)
let test_settled_failure_batch_refuses_only_a_quarantined_key () =
  let base_dir = temp_base_path "keeper-chat-store-settled-failure-quarantine" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-settled-failure-quarantine" in
      let path = chat_path ~base_dir ~keeper_name in
      let row id =
        persisted_provenance_row ~id ~role:"user" ~content:"hello"
          ~delivery_key:(operation_delivery_key "kmsg-batch-quarantined")
          ~transcript_slot:Keeper_chat_delivery_identity.Accepted_user ()
      in
      let quarantined =
        String.concat "\n"
          [ Yojson.Safe.to_string (row "duplicate-a")
          ; Yojson.Safe.to_string (row "duplicate-b")
          ]
        ^ "\n"
      in
      write_file path quarantined;
      match
        K.append_settled_failures_once ~base_dir ~keeper_name
          [ "quarantined", settled_failure "kmsg-batch-quarantined" "must not append"
          ; "fresh", settled_failure "kmsg-batch-fresh" "fresh failure"
          ]
      with
      | Error detail -> Alcotest.failf "one quarantined key refused the batch: %s" detail
      | Ok answers ->
        (match List.assoc_opt "quarantined" answers with
         | Some (Error _) -> ()
         | Some (Ok _) | None -> Alcotest.fail "a quarantined key accepted a failure");
        (match List.assoc_opt "fresh" answers with
         | Some (Ok (K.Appended _)) -> ()
         | Some (Ok (K.Already_present _)) | Some (Error _) | None ->
           Alcotest.fail "the fresh failure was not appended");
        Alcotest.(check bool) "the quarantined rows stay as they were" true
          (String.starts_with ~prefix:quarantined (read_file path));
        Alcotest.(check int) "only the fresh failure was added" 3 (settled_failure_rows path))
;;

let test_duplicate_tool_ordinal_poisons_whole_delivery_key () =
  let base_dir = temp_base_path "keeper-chat-store-duplicate-tool-ordinal" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-duplicate-tool-ordinal" in
      let path = chat_path ~base_dir ~keeper_name in
      let delivery_key = operation_delivery_key "kmsg-duplicate-tool-ordinal" in
      write_file path
        (String.concat "\n"
           [ persisted_canonical_tool_row ~id:"tool-a" ~delivery_key
               ~execution_id:"exec-ordinal-a" ~ordinal:0
             |> Yojson.Safe.to_string
           ; persisted_canonical_tool_row ~id:"tool-b" ~delivery_key
               ~execution_id:"exec-ordinal-b" ~ordinal:0
             |> Yojson.Safe.to_string
           ]
         ^ "\n");
      match
        K.append_assistant_message_once ~base_dir ~keeper_name ~delivery_key
          ~content:"must not append" ()
      with
      | Error _ -> ()
      | Ok _ ->
        Alcotest.fail
          "duplicate tool ordinals did not quarantine the whole delivery")
;;

let canonical_tool_call ~call_id ~execution_id ~call_name =
  { K.call_id = call_id
  ; execution_id = Some (Ids.Execution_id.of_string execution_id)
  ; call_name
  ; args = "{}"
  }
;;

let test_execution_id_cannot_cross_delivery_keys () =
  let base_dir = temp_base_path "keeper-chat-store-cross-delivery-execution" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-cross-delivery-execution" in
      let execution_id = "exec-one-delivery-only" in
      let first_key = operation_delivery_key "kmsg-execution-owner" in
      let second_key = operation_delivery_key "kmsg-execution-reuse" in
      let call = canonical_tool_call ~call_id:"provider-a" ~execution_id
          ~call_name:"Read" in
      (match
         K.append_tool_calls_once ~base_dir ~keeper_name ~delivery_key:first_key
           ~tool_calls:[ call ] ()
       with
       | Ok (K.Appended _) -> ()
       | Ok (K.Already_present _) -> Alcotest.fail "first execution already existed"
       | Error detail -> Alcotest.fail detail);
      let reused = { call with call_id = "provider-b"; call_name = "Write" } in
      (match
         K.append_tool_calls_once ~base_dir ~keeper_name ~delivery_key:second_key
           ~tool_calls:[ reused ] ()
       with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "one execution_id authorized two delivery keys");
      Alcotest.(check int) "only the owning execution row remains" 1
        (List.length (K.load ~base_dir ~keeper_name)))
;;

let test_existing_execution_reuse_poisons_both_delivery_keys () =
  let base_dir = temp_base_path "keeper-chat-store-existing-execution-reuse" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-existing-execution-reuse" in
      let path = chat_path ~base_dir ~keeper_name in
      let first_key = operation_delivery_key "kmsg-existing-execution-a" in
      let second_key = operation_delivery_key "kmsg-existing-execution-b" in
      let execution_id = "exec-existing-reuse" in
      write_file path
        (String.concat "\n"
           [ persisted_canonical_tool_row ~id:"execution-a"
               ~delivery_key:first_key ~execution_id ~ordinal:0
             |> Yojson.Safe.to_string
           ; persisted_canonical_tool_row ~id:"execution-b"
               ~delivery_key:second_key ~execution_id ~ordinal:0
             |> Yojson.Safe.to_string
           ]
         ^ "\n");
      let check_poisoned label delivery_key =
        match
          K.append_assistant_message_once ~base_dir ~keeper_name ~delivery_key
            ~content:"must not append" ()
        with
        | Error _ -> ()
        | Ok _ -> Alcotest.failf "%s reused execution delivery was writable" label
      in
      check_poisoned "first" first_key;
      check_poisoned "second" second_key;
      match
        K.append_user_message_once ~base_dir ~keeper_name
          ~delivery_key:(operation_delivery_key "kmsg-after-existing-reuse")
          ~content:"fresh" ()
      with
      | Ok (K.Appended _) -> ()
      | Ok (K.Already_present _) -> Alcotest.fail "fresh delivery already existed"
      | Error detail ->
        Alcotest.failf "execution reuse poisoned an unrelated delivery: %s" detail)
;;

let test_execution_id_cannot_cross_tool_ordinals () =
  let base_dir = temp_base_path "keeper-chat-store-cross-ordinal-execution" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-cross-ordinal-execution" in
      let delivery_key = operation_delivery_key "kmsg-execution-ordinal-owner" in
      let execution_id = "exec-one-ordinal-only" in
      let first = canonical_tool_call ~call_id:"provider-a" ~execution_id
          ~call_name:"Read" in
      (match
         K.append_tool_calls_once ~base_dir ~keeper_name ~delivery_key
           ~tool_calls:[ first ] ()
       with
       | Ok (K.Appended _) -> ()
       | Ok (K.Already_present _) -> Alcotest.fail "first ordinal already existed"
       | Error detail -> Alcotest.fail detail);
      let second = { first with call_id = "provider-b"; call_name = "Write" } in
      (match
         K.append_tool_calls_once ~base_dir ~keeper_name ~delivery_key
           ~tool_calls:[ first; second ] ()
       with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "one execution_id authorized two tool ordinals");
      Alcotest.(check int) "only the owning ordinal remains" 1
        (List.length (K.load ~base_dir ~keeper_name)))
;;

let test_blank_execution_id_is_rejected_before_append () =
  let base_dir = temp_base_path "keeper-chat-store-blank-execution" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-blank-execution" in
      let delivery_key = operation_delivery_key "kmsg-blank-execution" in
      let call = canonical_tool_call ~call_id:"provider-blank" ~execution_id:"   "
          ~call_name:"Read" in
      (match
         K.append_tool_calls_once ~base_dir ~keeper_name ~delivery_key
           ~tool_calls:[ call ] ()
       with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "blank canonical execution_id was persisted");
      Alcotest.(check int) "blank execution writes no row" 0
        (List.length (K.load ~base_dir ~keeper_name)))
;;

let test_append_once_tool_slots_keep_identity_kinds_separate () =
  let base_dir = temp_base_path "keeper-chat-store-tool-slot-kinds" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-tool-slot-kinds" in
      let delivery_key = operation_delivery_key "kmsg-tool-slot-kinds" in
      let execution_id = Ids.Execution_id.of_string "exec-tool-slot" in
      let tool_calls =
        [ { K.call_id = "provider-call"
          ; execution_id = Some execution_id
          ; call_name = "Read"
          ; args = "{}"
          }
        ; { K.call_id = ""
          ; execution_id = None
          ; call_name = "Write"
          ; args = "{}"
          }
        ]
      in
      (match
         K.append_tool_calls_once ~base_dir ~keeper_name ~delivery_key
           ~tool_calls ()
       with
       | Ok (K.Appended _) -> ()
       | Ok (K.Already_present _) -> Alcotest.fail "tool rows already existed"
       | Error detail -> Alcotest.fail detail);
      (match
         K.append_tool_calls_once ~base_dir ~keeper_name ~delivery_key
           ~tool_calls ()
       with
       | Ok (K.Already_present _) -> ()
       | Ok (K.Appended _) -> Alcotest.fail "tool rows were appended twice"
       | Error detail -> Alcotest.fail detail);
      let changed_execution =
        { (List.hd tool_calls) with
          execution_id = Some (Ids.Execution_id.of_string "exec-conflict")
        }
        :: List.tl tool_calls
      in
      (match
         K.append_tool_calls_once ~base_dir ~keeper_name ~delivery_key
           ~tool_calls:changed_execution ()
       with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "same delivery ordinal accepted a changed execution");
      let promoted_delivery =
        let canonical = List.hd tool_calls in
        let delivery = List.nth tool_calls 1 in
        [ canonical
        ; { delivery with
            execution_id = Some (Ids.Execution_id.of_string "exec-promoted")
          }
        ]
      in
      (match
         K.append_tool_calls_once ~base_dir ~keeper_name ~delivery_key
           ~tool_calls:promoted_delivery ()
       with
       | Error _ -> ()
       | Ok _ ->
         Alcotest.fail
           "delivery-only ordinal was overwritten by a later canonical execution");
      match K.load ~base_dir ~keeper_name with
      | [ canonical; delivery_only ] ->
        Alcotest.(check (option string)) "canonical provider id"
          (Some "provider-call") canonical.tool_call_id;
        Alcotest.(check (option string)) "canonical execution id"
          (Some "exec-tool-slot")
          (Option.map Ids.Execution_id.to_string canonical.execution_id);
        (match canonical.delivery_provenance with
         | Some
             { transcript_slot =
                 Keeper_chat_delivery_identity.Tool_call
                   { execution_id = stored; ordinal = 0 }
             ; _
             } ->
           Alcotest.(check bool) "canonical slot keeps exact execution" true
             (Ids.Execution_id.equal stored execution_id)
         | _ -> Alcotest.fail "canonical tool row used the wrong transcript slot");
        Alcotest.(check (option string)) "unnamed provider id stays absent"
          None delivery_only.tool_call_id;
        Alcotest.(check (option string)) "delivery-only execution stays absent"
          None
          (Option.map Ids.Execution_id.to_string delivery_only.execution_id);
        (match delivery_only.delivery_provenance with
         | Some
             { transcript_slot =
                 Keeper_chat_delivery_identity.Tool_delivery { ordinal = 1 }
             ; _
             } -> ()
         | _ -> Alcotest.fail "delivery-only tool row used an execution slot")
      | rows -> Alcotest.failf "expected two tool rows, got %d" (List.length rows))
;;

let test_persisted_tool_execution_identity_is_one_ssot () =
  let base_dir = temp_base_path "keeper-chat-store-tool-execution-ssot" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-tool-execution-ssot" in
      let path = chat_path ~base_dir ~keeper_name in
      let delivery_key operation_id =
        `Assoc
          [ "kind", `String "operation"
          ; "operation_id", `String operation_id
          ]
      in
      let tool_call_slot execution_id =
        `Assoc
          [ "kind", `String "tool_call"
          ; "execution_id", `String execution_id
          ; "ordinal", `Int 0
          ]
      in
      let tool_delivery_slot =
        `Assoc [ "kind", `String "tool_delivery"; "ordinal", `Int 0 ]
      in
      let accepted_user_slot = `Assoc [ "kind", `String "accepted_user" ] in
      let row ?(role = "tool") ~id ~operation_id ?execution_id transcript_slot =
        `Assoc
          ([ "id", `String id
           ; "role", `String role
           ; "content", `String "{}"
           ; "ts", `Float 1.0
           ; "tool_call_name", `String "Read"
           ; "delivery_key", delivery_key operation_id
           ; "transcript_slot", transcript_slot
           ]
           @ Option.fold ~none:[]
               ~some:(fun value -> [ "execution_id", `String value ])
               execution_id)
      in
      let rows =
        [ row ~id:"mismatch" ~operation_id:"kmsg-exec-mismatch"
            ~execution_id:"exec-row"
            (tool_call_slot "exec-slot")
        ; row ~id:"missing" ~operation_id:"kmsg-exec-missing"
            (tool_call_slot "exec-slot-only")
        ; row ~id:"delivery-has-exec" ~operation_id:"kmsg-delivery-has-exec"
            ~execution_id:"exec-forbidden"
            tool_delivery_slot
        ; row ~id:"blank-exec" ~operation_id:"kmsg-blank-exec"
            ~execution_id:"   "
            (tool_call_slot "exec-slot-blank-row")
        ; row ~role:"assistant" ~id:"tool-slot-assistant-role"
            ~operation_id:"kmsg-tool-slot-assistant-role"
            ~execution_id:"exec-role"
            (tool_call_slot "exec-role")
        ; row ~id:"accepted-user-tool-role"
            ~operation_id:"kmsg-accepted-user-tool-role"
            accepted_user_slot
        ; row ~role:"assistant" ~id:"settled-failure-assistant-role"
            ~operation_id:"kmsg-settled-failure-assistant-role"
            (`Assoc ["kind", `String "settled_failure"])
        ]
      in
      let invalid_payload = Read_drop_reason.to_wire Read_drop_reason.Invalid_payload in
      let before = drop_value invalid_payload in
      write_file path
        (String.concat "\n" (List.map Yojson.Safe.to_string rows) ^ "\n");
      Alcotest.(check int) "all inconsistent rows are dropped" 0
        (List.length (K.load ~base_dir ~keeper_name));
      Alcotest.(check (float 0.001)) "each inconsistency is reported" 7.0
        (drop_value invalid_payload -. before);
      let before_repair = read_file path in
      (match K.append_settled_failure_once ~base_dir ~keeper_name
          ~delivery_key:(operation_delivery_key "kmsg-settled-failure-assistant-role")
          ~content:"authoritative failed settlement" ~route:(lazy K.Row_route.none)
          ~tool_calls:(lazy []) () with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "an assistant row acknowledged a settled failure");
      Alcotest.(check string) "invalid failure provenance is preserved for repair"
        before_repair (read_file path);
      let delivery_key = operation_delivery_key "kmsg-exec-mismatch" in
      (match
        K.append_tool_calls_once ~base_dir ~keeper_name ~delivery_key
          ~tool_calls:
            [ { K.call_id = "provider"
              ; execution_id = Some (Ids.Execution_id.of_string "exec-new")
              ; call_name = "Read"
              ; args = "{}"
              }
            ]
          ()
      with
      | Error _ -> ()
      | Ok _ ->
          Alcotest.fail
            "append-once ignored an inconsistent persisted execution identity");
      let fresh_execution_id = Ids.Execution_id.of_string "exec-fresh" in
      (match
         K.append_tool_calls_once
           ~base_dir
           ~keeper_name
           ~delivery_key:(operation_delivery_key "kmsg-exec-fresh")
           ~tool_calls:
             [ { K.call_id = "provider-fresh"
               ; execution_id = Some fresh_execution_id
               ; call_name = "Read"
               ; args = "{}"
               }
             ]
           ()
       with
       | Ok (K.Appended _) -> ()
       | Ok (K.Already_present _) -> Alcotest.fail "fresh delivery already existed"
       | Error detail ->
         Alcotest.failf
           "unrelated invalid provenance blocked a fresh operation: %s"
           detail);
      match K.load ~base_dir ~keeper_name with
      | [ fresh ] ->
        Alcotest.(check (option string)) "fresh canonical execution persists"
          (Some "exec-fresh")
          (Option.map Ids.Execution_id.to_string fresh.execution_id)
      | loaded ->
        Alcotest.failf "expected only the fresh valid row, got %d" (List.length loaded))
;;

(* Async/queued user rows are accepted before a turn_ref exists. The terminal
   assistant's typed delivery key is the only authority that may join that
   user row into the exact turn transcript; a different operation must not
   leak in even when it is adjacent in the same chat file. *)
let test_transcript_joins_accepted_user_by_delivery_key () =
  let base_dir = temp_base_path "keeper-chat-store-transcript-delivery" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-transcript-delivery" in
      let matching_key = operation_delivery_key "kmsg-transcript-match" in
      let other_key = operation_delivery_key "kmsg-transcript-other" in
      let turn_ref =
        Ids.Turn_ref.make ~trace_id:"trace-delivery" ~absolute_turn:7
      in
      (match
         K.append_user_message_once
           ~base_dir
           ~keeper_name
           ~delivery_key:matching_key
           ~content:"accepted before turn"
           ()
       with
       | Ok (K.Appended _) -> ()
       | Ok (K.Already_present _) -> Alcotest.fail "matching user already present"
       | Error detail -> Alcotest.fail detail);
      (match
         K.append_user_message_once
           ~base_dir
           ~keeper_name
           ~delivery_key:other_key
           ~content:"different operation"
           ()
       with
       | Ok (K.Appended _) -> ()
       | Ok (K.Already_present _) -> Alcotest.fail "other user already present"
       | Error detail -> Alcotest.fail detail);
      (match
         K.append_assistant_message_once
           ~base_dir
           ~keeper_name
           ~delivery_key:matching_key
           ~content:"terminal reply"
           ~turn_ref
           ()
       with
       | Ok (K.Appended _) -> ()
       | Ok (K.Already_present _) -> Alcotest.fail "assistant already present"
       | Error detail -> Alcotest.fail detail);
      let transcript =
        K.load ~base_dir ~keeper_name
        |> K.transcript_of_messages ~turn_ref
      in
      (match transcript.user with
       | [ message ] ->
         Alcotest.(check string)
           "matching accepted user"
           "accepted before turn"
           message.content
       | rows ->
         Alcotest.failf "expected one joined user row, got %d" (List.length rows));
      (match transcript.assistant with
       | [ message ] ->
         Alcotest.(check string) "terminal assistant" "terminal reply" message.content
       | rows ->
         Alcotest.failf
           "expected one terminal assistant row, got %d"
           (List.length rows)))

let test_transcript_of_messages_joins_turn_ref () =
  let base_dir = temp_base_path "keeper-chat-store-transcript" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-transcript" in
      let tref_a = Ids.Turn_ref.make ~trace_id:"trace-xyz" ~absolute_turn:3 in
      let tref_b = Ids.Turn_ref.make ~trace_id:"trace-xyz" ~absolute_turn:4 in
      K.append_turn ~base_dir ~keeper_name ~user_content:"request A"
        ~user_attachments:[] ~turn_ref:tref_a ~assistant_content:"reply A" ();
      K.append_turn ~base_dir ~keeper_name ~user_content:"request B"
        ~user_attachments:[] ~turn_ref:tref_b ~assistant_content:"reply B" ();
      let messages = K.load ~base_dir ~keeper_name in
      let t = K.transcript_of_messages messages ~turn_ref:tref_a in
      (match t.user with
       | [ m ] ->
           Alcotest.(check string) "operator request content" "request A"
             m.content
       | other ->
           Alcotest.failf "expected 1 user line, got %d" (List.length other));
      (match t.assistant with
       | [ m ] ->
           Alcotest.(check string) "keeper reply content" "reply A" m.content
       | other ->
           Alcotest.failf "expected 1 assistant line, got %d"
             (List.length other));
      (* Turn B's rows must not leak into turn A's transcript. *)
      List.iter
        (fun (m : K.chat_message) ->
          Alcotest.(check bool)
            "no turn-B content in turn-A transcript" false
            (String_util.contains_substring m.content "B"))
        (t.user @ t.assistant);
      let json =
        K.turn_transcript_to_json ~keeper:keeper_name ~turn_ref:tref_a t
      in
      let s = Yojson.Safe.to_string json in
      Alcotest.(check bool) "found=true when rows present" true
        (String_util.contains_substring s "\"found\":true");
      Alcotest.(check bool) "turn_ref echoed" true
        (String_util.contains_substring s "trace-xyz#3"))

(* An unmatched turn_ref yields empty lists and found=false — explicit
   absence, never a fabricated transcript. *)
let test_transcript_absent_returns_empty () =
  let base_dir = temp_base_path "keeper-chat-store-transcript-absent" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-transcript-absent" in
      let tref = Ids.Turn_ref.make ~trace_id:"trace-present" ~absolute_turn:1 in
      K.append_turn ~base_dir ~keeper_name ~user_content:"hi"
        ~user_attachments:[] ~turn_ref:tref ~assistant_content:"hello" ();
      let messages = K.load ~base_dir ~keeper_name in
      let missing =
        Ids.Turn_ref.make ~trace_id:"trace-absent" ~absolute_turn:99
      in
      let t = K.transcript_of_messages messages ~turn_ref:missing in
      Alcotest.(check int) "no user lines" 0 (List.length t.user);
      Alcotest.(check int) "no assistant lines" 0 (List.length t.assistant);
      let json =
        K.turn_transcript_to_json ~keeper:keeper_name ~turn_ref:missing t
      in
      Alcotest.(check bool) "found=false when no rows match" true
        (String_util.contains_substring (Yojson.Safe.to_string json) "\"found\":false"))

let test_approval_lifecycle_rows_are_typed_idempotent_system_receipts () =
  let base_dir = temp_base_path "keeper-chat-approval-lifecycle" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-approval-lifecycle" in
      let approval_id = "appr_01test" in
      let resolved : K.approval_lifecycle =
        { approval_id
        ; tool_name = Some "Execute"
        ; held_tool = None
        ; phase = Keeper_approval_lifecycle.Approval_resolved_approved
        ; artifact_ref = None
        ; call_summary = None
        ; decided_by = None
        }
      in
      (match K.append_approval_lifecycle_once ~base_dir ~keeper_name ~lifecycle:resolved with
       | Ok (K.Appended _) -> ()
       | Ok (K.Already_present _) | Error _ -> Alcotest.fail "first resolution was not appended");
      (match K.append_approval_lifecycle_once ~base_dir ~keeper_name ~lifecycle:resolved with
       | Ok (K.Already_present _) -> ()
       | Ok (K.Appended _) | Error _ -> Alcotest.fail "resolution retry was not idempotent");
      let resolved_without_optional_tool = { resolved with tool_name = None } in
      (match
         K.append_approval_lifecycle_once
           ~base_dir
           ~keeper_name
           ~lifecycle:resolved_without_optional_tool
       with
       | Ok (K.Already_present _) -> ()
       | Ok (K.Appended _) | Error _ ->
         Alcotest.fail "resolution retry without display metadata conflicted");
      let conflicting = { resolved with phase = Keeper_approval_lifecycle.Approval_resolved_rejected } in
      (match K.append_approval_lifecycle_once ~base_dir ~keeper_name ~lifecycle:conflicting with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "conflicting resolution reused the lifecycle slot");
      let artifact_ref =
        Tool_output.make_artifact_ref
          ~sha256:(String.make 64 'a')
          ~bytes:7
          ~preview:"applied"
          ~mime:"text/plain"
        |> Result.get_ok
      in
      let replay : K.approval_lifecycle =
        { approval_id
        ; tool_name = Some "Execute"
        ; held_tool = None
        ; phase = Keeper_approval_lifecycle.Approval_replay_applied
        ; artifact_ref = Some artifact_ref
        ; call_summary = None
        ; decided_by = None
        }
      in
      (match K.append_approval_lifecycle_once ~base_dir ~keeper_name ~lifecycle:replay with
       | Ok (K.Appended _) -> ()
       | Ok (K.Already_present _) | Error _ -> Alcotest.fail "replay receipt was not appended");
      let continuation : K.approval_lifecycle =
        { approval_id
        ; tool_name = Some "Execute"
        ; held_tool = None
        ; phase = Keeper_approval_lifecycle.Approval_continuation_recorded
        ; artifact_ref = None
        ; call_summary = None
        ; decided_by = None
        }
      in
      (match
         K.append_approval_lifecycle_once
           ~base_dir
           ~keeper_name
           ~lifecycle:continuation
       with
       | Ok (K.Appended _) -> ()
       | Ok (K.Already_present _) | Error _ ->
         Alcotest.fail "continuation receipt was not appended");
      let messages = K.load_all ~base_dir ~keeper_name in
      Alcotest.(check (list string)) "system rows are durable and ordered"
        [ "system"; "system"; "system" ] (roles messages);
      let phases =
        List.filter_map
          (fun (message : K.chat_message) ->
            Option.map (fun lifecycle -> lifecycle.K.phase) message.approval_lifecycle)
          messages
      in
      Alcotest.(check int) "three typed phases" 3 (List.length phases);
      let json = K.to_json_array messages |> Yojson.Safe.to_string in
      Alcotest.(check bool) "history exposes lifecycle metadata" true
        (String_util.contains_substring json "\"approval_lifecycle\"");
      Alcotest.(check bool) "history exposes replay artifact identity" true
        (String_util.contains_substring json (String.make 64 'a'));
      let turn_ref = Ids.Turn_ref.make ~trace_id:"approval-system" ~absolute_turn:1 in
      let transcript = K.transcript_of_messages messages ~turn_ref in
      Alcotest.(check int) "system receipt is not keeper transcript" 0
        (List.length transcript.assistant))
;;

let test_approval_lifecycle_redacts_and_compares_artifact_preview () =
  let base_dir = temp_base_path "keeper-chat-approval-lifecycle-redact" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-approval-lifecycle-redact" in
      let secret = "approval.preview.secret!" in
      let root = secret_root_default ~base_dir ~keeper_name in
      write_file (Filename.concat (Filename.concat root "env") "APPROVAL_SECRET") secret;
      let artifact_ref =
        Tool_output.make_artifact_ref
          ~sha256:(String.make 64 'c')
          ~bytes:23
          ~preview:("result " ^ secret)
          ~mime:"text/plain"
        |> Result.get_ok
      in
      let lifecycle : K.approval_lifecycle =
        { approval_id = "appr_preview_redaction"
        ; tool_name = Some ("Execute " ^ secret)
        ; held_tool = None
        ; phase = Keeper_approval_lifecycle.Approval_replay_applied
        ; artifact_ref = Some artifact_ref
        ; call_summary = Some ("git log -- " ^ secret)
        ; decided_by = None
        }
      in
      (match K.append_approval_lifecycle_once ~base_dir ~keeper_name ~lifecycle with
       | Ok (K.Appended _) -> ()
       | Ok (K.Already_present _) | Error _ ->
         Alcotest.fail "redacted lifecycle was not appended");
      (match K.append_approval_lifecycle_once ~base_dir ~keeper_name ~lifecycle with
       | Ok (K.Already_present _) -> ()
       | Ok (K.Appended _) | Error _ ->
         Alcotest.fail "redacted lifecycle retry was not idempotent");
      let raw = read_file (chat_path ~base_dir ~keeper_name) in
      Alcotest.(check bool) "lifecycle secret is not persisted" false
        (String_util.contains_substring raw secret);
      Alcotest.(check bool) "lifecycle redaction marker is persisted" true
        (String_util.contains_substring raw "[REDACTED]");
      let conflicting_ref = Tool_output.with_preview artifact_ref "different preview" in
      let conflicting = { lifecycle with artifact_ref = Some conflicting_ref } in
      (match K.append_approval_lifecycle_once ~base_dir ~keeper_name ~lifecycle:conflicting with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "conflicting artifact preview reused the replay slot"))
;;

(* The line of an Execute approval is the command. The values are fake: only their
   place in it says that they are secrets. The known one goes whole, though a [;]
   ends the word it starts. *)
let test_the_approval_row_masks_the_secrets_of_its_command () =
  let base_dir = temp_base_path "keeper-chat-approval-command-secret" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-approval-command-secret" in
      let value = "not-a-real-value" in
      let known = "known;fake.value" in
      let root = secret_root_default ~base_dir ~keeper_name in
      write_file (Filename.concat (Filename.concat root "env") "APPROVAL_SECRET") known;
      let command shown_value shown_known =
        Printf.sprintf
          "DB_PASSWORD=%s tool --password %s --token %s -d '{\"password\":\"%s\"}' && echo after"
          shown_value shown_value shown_known shown_value
      in
      let approval_id = "appr_command_secret" in
      let row phase call_summary : K.approval_lifecycle =
        { approval_id; tool_name = Some "Execute"; held_tool = None; phase
        ; artifact_ref = None; call_summary; decided_by = None }
      in
      let append lifecycle =
        match K.append_approval_lifecycle_once ~base_dir ~keeper_name ~lifecycle with
        | Ok (K.Appended _) -> ()
        | Ok (K.Already_present _) | Error _ -> Alcotest.fail "the row was not appended"
      in
      append
        (row Keeper_approval_lifecycle.Approval_requested (Some (command value known)));
      let shown = Some (command "[REDACTED]" "[REDACTED]") in
      let copied =
        Option.bind (K.approval_request_lifecycle ~base_dir ~keeper_name ~approval_id)
          (fun request -> request.K.call_summary)
      in
      Alcotest.(check (option string)) "the line a later row copies" shown copied;
      append (row Keeper_approval_lifecycle.Approval_resolved_approved copied);
      let raw = read_file (chat_path ~base_dir ~keeper_name) in
      Alcotest.(check bool) "the value is not in the file" false
        (String_util.contains_substring raw value);
      Alcotest.(check bool) "nor is a part of the known one" false
        (String_util.contains_substring raw "fake.value");
      Alcotest.(check (list (option string))) "each row shows the rest of the command"
        [ shown; shown ]
        (List.filter_map
           (fun (m : K.chat_message) ->
              Option.map (fun lifecycle -> lifecycle.K.call_summary) m.approval_lifecycle)
           (K.load_all ~base_dir ~keeper_name)))
;;

let test_approval_replay_reconciliation_appends_one_typed_correction () =
  let base_dir = temp_base_path "keeper-chat-approval-replay-correction" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-approval-replay-correction" in
      let artifact_ref character bytes =
        Tool_output.make_artifact_ref
          ~sha256:(String.make 64 character)
          ~bytes
          ~preview:""
          ~mime:"text/plain"
        |> Result.get_ok
      in
      let stale : K.approval_lifecycle =
        { approval_id = "appr_replay_correction"
        ; tool_name = Some "tool_execute"
        ; held_tool = None
        ; phase = Keeper_approval_lifecycle.Approval_replay_failed
        ; artifact_ref = Some (artifact_ref 'd' 955)
        ; call_summary = None
        ; decided_by = None
        }
      in
      let canonical : K.approval_lifecycle =
        { stale with
          phase = Keeper_approval_lifecycle.Approval_replay_applied
        ; artifact_ref = Some (artifact_ref 'a' 497)
        }
      in
      (match K.append_approval_lifecycle_once ~base_dir ~keeper_name ~lifecycle:stale with
       | Ok (K.Appended _) -> ()
       | Ok (K.Already_present _) | Error _ ->
         Alcotest.fail "stale replay fixture was not appended");
      (match
         K.append_approval_lifecycle_once
           ~base_dir
           ~keeper_name
           ~lifecycle:canonical
       with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "strict append hid a conflicting replay receipt");
      (match
         K.reconcile_approval_replay_lifecycle_once
           ~base_dir
           ~keeper_name
           ~lifecycle:canonical
       with
       | Ok (K.Appended _) -> ()
       | Ok (K.Already_present _) | Error _ ->
         Alcotest.fail "canonical replay correction was not appended");
      (match
         K.reconcile_approval_replay_lifecycle_once
           ~base_dir
           ~keeper_name
           ~lifecycle:canonical
       with
       | Ok (K.Already_present _) -> ()
       | Ok (K.Appended _) | Error _ ->
         Alcotest.fail "canonical replay correction was not idempotent");
      (match
         K.reconcile_approval_replay_lifecycle_once
           ~base_dir
           ~keeper_name
           ~lifecycle:stale
       with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "stale replay overrode the correction authority");
      let resolution =
        { canonical with
          phase = Keeper_approval_lifecycle.Approval_resolved_approved
        ; artifact_ref = None
        }
      in
      (match
         K.reconcile_approval_replay_lifecycle_once
           ~base_dir
           ~keeper_name
           ~lifecycle:resolution
       with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "replay reconciliation accepted a resolution phase");
      let messages = K.load_all ~base_dir ~keeper_name in
      Alcotest.(check int) "original plus correction" 2 (List.length messages);
      let phases =
        List.filter_map
          (fun (message : K.chat_message) ->
             Option.map
               (fun lifecycle -> lifecycle.K.phase)
               message.approval_lifecycle)
          messages
      in
      Alcotest.(check int) "both replay phases remain visible" 2 (List.length phases);
      (match phases with
       | [ Keeper_approval_lifecycle.Approval_replay_failed; Keeper_approval_lifecycle.Approval_replay_applied ] -> ()
       | _ -> Alcotest.fail "correction did not preserve ordered replay history");
      let slots =
        List.filter_map
          (fun (message : K.chat_message) ->
             Option.map
               (fun provenance -> provenance.Keeper_chat_delivery_identity.transcript_slot)
               message.delivery_provenance)
          messages
      in
      (match slots with
       | [ Keeper_chat_delivery_identity.Approval_replay
         ; Keeper_chat_delivery_identity.Approval_replay_correction
         ] -> ()
       | _ -> Alcotest.fail "correction did not use its typed provenance slot");
      let correction = List.nth messages 1 in
      (* What makes this row a correction is its slot and its phase, both
         checked above. The store used to also compose a Korean sentence
         saying so; a row that carries no prose is what keeps a reader from
         depending on that wording again. *)
      Alcotest.(check string) "the correction row composes no prose" ""
        correction.content;
      match correction.approval_lifecycle with
      | Some { phase = Keeper_approval_lifecycle.Approval_replay_applied; _ } -> ()
      | Some _ | None ->
        Alcotest.fail "correction row does not carry the canonical phase")
;;

let test_all_replay_terminal_phases_roundtrip () =
  let base_dir = temp_base_path "keeper-chat-approval-terminal-phases" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-approval-terminal-phases" in
      let artifact_ref =
        Tool_output.make_artifact_ref
          ~sha256:(String.make 64 'b')
          ~bytes:9
          ~preview:"terminal"
          ~mime:"text/plain"
        |> Result.get_ok
      in
      let phases =
        [ Keeper_approval_lifecycle.Approval_replay_applied
        ; Keeper_approval_lifecycle.Approval_replay_applied_with_warning
        ; Keeper_approval_lifecycle.Approval_replay_failed
        ; Keeper_approval_lifecycle.Approval_replay_indeterminate
        ]
      in
      List.iteri
        (fun index phase ->
          let lifecycle : K.approval_lifecycle =
            { approval_id = Printf.sprintf "appr_phase_%d" index
            ; tool_name = Some "Execute"
            ; held_tool = None
            ; phase
            ; artifact_ref = Some artifact_ref
            ; call_summary = None
            ; decided_by = None
            }
          in
          match K.append_approval_lifecycle_once ~base_dir ~keeper_name ~lifecycle with
          | Ok (K.Appended _) -> ()
          | Ok (K.Already_present _) | Error _ ->
            Alcotest.failf "terminal phase %d was not appended" index)
        phases;
      let actual =
        K.load_all ~base_dir ~keeper_name
        |> List.filter_map (fun (message : K.chat_message) ->
          Option.map (fun lifecycle -> lifecycle.K.phase) message.approval_lifecycle)
      in
      Alcotest.(check int) "all terminal phases survived" 4 (List.length actual);
      Alcotest.(check bool) "terminal phase order preserved" true (actual = phases))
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

let test_request_failure_kind_turn_ref_and_redaction () =
  with_eio_fs @@ fun () ->
  let base_dir = temp_base_path "keeper-chat-failure-kind" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) (fun () ->
    let keeper_name = "keeper-failure-kind" in
    let key1 = failure_key "kmsg-failure-kind-1" in
    let key2 = failure_key "kmsg-failure-kind-2" in
    let tref1 = Ids.Turn_ref.make ~trace_id:"trace-fail" ~absolute_turn:1 in
    let tref2 = Ids.Turn_ref.make ~trace_id:"trace-fail" ~absolute_turn:2 in
    let dirty_diag =
      "HTTP 401 reading /Users/alice/.masc/accounts/p1/key and /tmp/run.log token sk-ant-api03-verysecretvalue12345"
    in
    (match K.append_user_message_once ~base_dir ~keeper_name ~delivery_key:key1
        ~content:"please check" () with
     | Ok _ -> () | Error err -> Alcotest.fail err);
    (match K.append_request_failure_once ~base_dir ~keeper_name ~delivery_key:key1
        ~failure_kind:Keeper_request_failure.Failure_kind.Key_refused
        ~turn_ref:tref1 ~content:dirty_diag () with
     | Ok (K.Appended _) -> ()
     | Ok (K.Already_present _) -> Alcotest.fail "unexpected duplicate"
     | Error err -> Alcotest.fail err);
    (match K.append_settled_failure_once ~base_dir ~keeper_name ~delivery_key:key2
        ~failure_kind:Keeper_request_failure.Failure_kind.Not_started
        ~turn_ref:tref2 ~route:(lazy K.Row_route.none) ~tool_calls:(lazy [])
        ~content:"spawn refused at /private/var/tmp/cli.sock" () with
     | Ok (K.Appended _) -> ()
     | Ok (K.Already_present _) -> Alcotest.fail "unexpected duplicate settled"
     | Error err -> Alcotest.fail err);
    let rows =
      match K.load_all_result ~base_dir ~keeper_name with
      | Ok rows -> rows
      | Error err -> Alcotest.fail (K.strict_decode_error_to_string err)
    in
    (match rows with
     | [ user; req_fail; settled_fail ] ->
       Alcotest.(check bool) "user has no failure_kind" true (user.failure_kind = None);
       Alcotest.(check bool) "request_failure keeps Key_refused" true
         (req_fail.failure_kind = Some Keeper_request_failure.Failure_kind.Key_refused);
       Alcotest.(check bool) "request_failure keeps turn_ref" true
         (Option.equal Ids.Turn_ref.equal req_fail.turn_ref (Some tref1));
       List.iter (fun forbidden ->
         if String_util.contains_substring req_fail.content forbidden then
           Alcotest.failf "request_failure leaked %S in %S" forbidden req_fail.content)
         [ "/Users/"; "/tmp/"; ".masc/"; "sk-ant-" ];
       Alcotest.(check bool) "settled_failure keeps Not_started" true
         (settled_fail.failure_kind = Some Keeper_request_failure.Failure_kind.Not_started);
       Alcotest.(check bool) "settled_failure keeps turn_ref" true
         (Option.equal Ids.Turn_ref.equal settled_fail.turn_ref (Some tref2));
       if String_util.contains_substring settled_fail.content "/private/" then
         Alcotest.failf "settled_failure leaked path in %S" settled_fail.content
     | _ -> Alcotest.failf "expected 3 rows, got %d" (List.length rows));
    let transcript = K.transcript_of_messages ~turn_ref:tref1 rows in
    Alcotest.(check int) "tref1 matches 1 failure row" 1 (List.length transcript.assistant);
    Alcotest.(check int) "tref1 joins its accepted user" 1 (List.length transcript.user);
    let projected = K.to_json_array ~trace_block_by_turn_ref:(fun _ -> None) rows in
    (match projected with
     | `List [ _; `Assoc fields1; `Assoc fields2 ] ->
       Alcotest.(check bool) "projected request_failure carries failure_kind" true
         (List.assoc_opt "failure_kind" fields1 = Some (`String "key_refused"));
       Alcotest.(check bool) "projected settled_failure carries failure_kind" true
         (List.assoc_opt "failure_kind" fields2 = Some (`String "not_started"))
     | _ -> Alcotest.fail "unexpected to_json_array shape");
    let blocking_file = Filename.concat base_dir "not-a-dir" in
    Out_channel.with_open_bin blocking_file (fun oc -> Out_channel.output_string oc "x");
    let blocked_base = Filename.concat blocking_file "Users/alice/.masc/sub" in
    (match K.append_request_failure_once ~base_dir:blocked_base ~keeper_name
        ~delivery_key:key1 ~failure_kind:Keeper_request_failure.Failure_kind.Not_started
        ~content:"ignored" () with
     | Ok _ -> Alcotest.fail "blocked base_dir must fail append"
     | Error persist_err ->
       (* #54306: the diagnostic that stays inside the workspace keeps the
          store path that failed, so an operator can find the file. The
          redaction guards the same text where it leaves the workspace, so
          its assertions move to the outbound projection below. *)
       Alcotest.(check bool) "report_store_failure keeps the failed store path" true
         (String_util.contains_substring persist_err "not-a-dir");
       Alcotest.(check bool) "report_store_failure keeps the .masc segment" true
         (String_util.contains_substring persist_err ".masc/");
       let projected_err = Keeper_request_failure.sanitize_person_text persist_err in
       List.iter (fun forbidden ->
         if String_util.contains_substring projected_err forbidden then
           Alcotest.failf "projected report_store_failure leaked %S in %S" forbidden
             projected_err)
         [ "/Users/"; "/tmp/"; "/var/"; ".masc/"; "not-a-dir" ];
       Alcotest.(check bool) "projected report_store_failure redacts server paths" true
         (String_util.contains_substring projected_err "[REDACTED_PATH]"));
    let direct_store_err =
      Masc.Keeper_chat_store_paths.report_store_failure
        ~operation:Keeper_chat_store_operation.Append
        ~keeper_name
        ~what:"append"
        (Sys_error "/Users/alice/repo/.masc/keeper_chat/k.jsonl: Permission denied (sk-ant-api03-secret123456)")
    in
    (* Same contract on the direct diagnostic: the raw detail keeps the exact
       store path for the operator, and the workspace-boundary projection
       replaces the path token and any secret the exception carried. *)
    Alcotest.(check bool) "direct report_store_failure keeps the store path" true
      (String_util.contains_substring direct_store_err
         "/Users/alice/repo/.masc/keeper_chat/k.jsonl");
    let projected_direct = Keeper_request_failure.sanitize_person_text direct_store_err in
    List.iter (fun forbidden ->
      if String_util.contains_substring projected_direct forbidden then
        Alcotest.failf "projected direct report_store_failure leaked %S in %S" forbidden
          projected_direct)
      [ "/Users/"; ".masc/"; "sk-ant-" ];
    Alcotest.(check bool) "projected direct report_store_failure emits [REDACTED_PATH]" true
      (String_util.contains_substring projected_direct "[REDACTED_PATH]"))
;;

let test_failure_kind_tolerant_decode_and_read_drops () =
  let base_dir = temp_base_path "keeper-chat-failure-kind-drops" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) (fun () ->
    let keeper_name = "keeper-failure-kind-drops" in
    let path = chat_path ~base_dir ~keeper_name in
    let drops_before = drop_value "invalid_payload" in
    write_file path
      (String.concat "\n"
         [ {|{"id":"legacy-fail","role":"request_failure","content":"legacy failure","ts":1.0}|}
         ; {|{"id":"bad-kind","role":"request_failure","content":"bad kind","failure_kind":"invented","ts":2.0}|}
         ; {|{"id":"wrong-role","role":"assistant","content":"hi","failure_kind":"not_started","ts":3.0}|}
         ]
       ^ "\n");
    let rows = K.load ~base_dir ~keeper_name in
    let drops_after = drop_value "invalid_payload" in
    Alcotest.(check int) "legacy and malformed rows stay readable" 3 (List.length rows);
    Alcotest.(check bool) "read drops recorded for bad/misplaced failure_kind" true
      (drops_after -. drops_before >= 2.0);
    List.iter (fun (row : K.chat_message) ->
      Alcotest.(check bool) ("row failure_kind decoded as None: " ^ row.id) true
        (row.failure_kind = None)) rows)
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
  let non_obj = Decode.parse_json_decoded ~file_path:"mem.jsonl" (`List [ `Int 1 ]) in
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

let () =
  Alcotest.run "keeper_chat_store"
    [
      ( "paging (RFC-0228)",
        [
          Alcotest.test_case "load_page walks backward (small file)" `Quick
            test_load_page_walks_backward_small_file;
          Alcotest.test_case "load_page reads as one pool job" `Quick
            test_load_page_reads_as_one_pool_job;
          Alcotest.test_case "load_page max_total scales the window" `Quick
            test_load_page_max_total_scales_the_window_and_walks_the_same_history;
          Alcotest.test_case "load_page small window keeps a turn's tool rows"
            `Quick test_load_page_small_window_keeps_the_tool_rows_of_a_turn;
          Alcotest.test_case "load_page binary search (large file)" `Quick
            test_load_page_binary_search_large_file;
        ] );
      ( "persistence_read_drops",
        [
          Alcotest.test_case "parsed JSON retains strict row decoding" `Quick
            test_strict_row_from_parsed_json_contract;
          Alcotest.test_case "malformed rows increment drop metrics" `Quick
            test_load_records_malformed_row_drops;
          Alcotest.test_case "strict load rejects malformed rows" `Quick
            test_load_all_result_rejects_malformed_row;
          Alcotest.test_case "strict load checks speaker authority" `Quick
            test_load_all_result_speaker_authority_contract;
          Alcotest.test_case "strict load rejects an undecodable surface" `Quick
            test_load_all_result_rejects_invalid_surface;
          Alcotest.test_case "tool row without name dropped" `Quick
            test_tool_row_missing_name_dropped;
          Alcotest.test_case "retired kind row dropped (kind-contract)" `Quick
            test_retired_kind_row_dropped;
          Alcotest.test_case "unknown role row dropped (RFC-0232)" `Quick
            test_unknown_role_row_dropped;
          Alcotest.test_case "single-pass decode preserves first-occurrence, unknown key, and slice line numbers"
            `Quick test_single_pass_decode_first_occurrence_unknown_key_and_whitespace;
        ] );
      ( "audio_expiry (RFC-0235 P3)",
        [
          Alcotest.test_case "missing file marks clip expired" `Quick
            test_audio_clip_marked_expired_when_file_missing;
          Alcotest.test_case "expired flag round-trips" `Quick
            test_audio_clip_expired_persists_roundtrip;
          Alcotest.test_case "audio_url and device_id persist" `Quick
            test_audio_url_and_device_id_persist;
          Alcotest.test_case "invalid audio token treated as expired" `Quick
            test_invalid_audio_token_treated_as_expired;
        ] );
      ( "backend_blocks (RFC-0235 P3)",
        [
          Alcotest.test_case "assistant row gets backend blocks" `Quick
            test_assistant_row_gets_backend_blocks;
          Alcotest.test_case "user and tool rows have no blocks" `Quick
            test_user_and_tool_rows_have_no_blocks;
          Alcotest.test_case "blocks roundtrip and malformed dropped" `Quick
            test_blocks_roundtrip_and_drop_malformed;
          Alcotest.test_case "supplied thinking blocks are redacted" `Quick
            test_append_turn_redacts_supplied_thinking_blocks;
          Alcotest.test_case "supplied rich block strings are redacted" `Quick
            test_append_turn_redacts_all_supplied_block_strings;
          Alcotest.test_case "raw persisted blocks and audio redacted on load"
            `Quick test_load_redacts_raw_persisted_blocks_and_audio;
          Alcotest.test_case "assistant message audio redacted on append" `Quick
            test_append_assistant_message_redacts_audio;
          Alcotest.test_case "assistant history appends trace block" `Quick
            test_to_json_array_appends_trace_block_to_assistant_turn;
          Alcotest.test_case "history stream contract marks no turn_ref" `Quick
            test_to_json_array_stream_contract_without_turn_ref;
          Alcotest.test_case "history stream contract joins turn trace" `Quick
            test_to_json_array_stream_contract_trace_join;
          Alcotest.test_case "history stream contract marks missing trace" `Quick
            test_to_json_array_stream_contract_trace_unavailable;
          Alcotest.test_case "history stream contract replays durable lifecycle" `Quick
            test_to_json_array_stream_contract_lifecycle_replay;
          Alcotest.test_case "malformed stream lifecycle reads as None" `Quick
            test_malformed_stream_lifecycle_reads_none;
        ] );
      ( "failure_records",
        [
          Alcotest.test_case "server failure roundtrip" `Quick
            test_request_failure_roundtrip;
          Alcotest.test_case "passive row keeps its disposition and names no mention" `Quick
            test_passive_row_disposition_roundtrip;
          Alcotest.test_case "passive rows never evict the direct preview" `Quick
            test_passive_rows_never_evict_the_direct_preview;
          Alcotest.test_case "a passive quote is read only after its operation succeeds"
            `Quick test_passive_quote_is_read_only_after_its_operation_succeeds;
          Alcotest.test_case "a late success preserves existing passive quote coverage" `Quick
            test_late_passive_quote_preserves_coverage;
          Alcotest.test_case "passive quote preserves later message written first" `Quick
            test_passive_quote_preserves_later_message_written_first;
          Alcotest.test_case "passive quote coverage is conversation scoped" `Quick
            test_passive_quote_coverage_is_conversation_scoped;
          Alcotest.test_case "a succeeded passive quote requires a trigger ID"
            `Quick test_succeeded_passive_quote_requires_trigger_id;
          Alcotest.test_case "a passive quote keeps the newest lines" `Quick
            test_passive_quote_keeps_the_newest_lines;
          Alcotest.test_case "passive quote bounds and errors" `Quick
            test_passive_quote_bounds_and_errors;
          Alcotest.test_case "passive quote row contract" `Quick
            test_passive_quote_row_contract;
          Alcotest.test_case "reaction row contract" `Quick
            test_reaction_row_contract;
          Alcotest.test_case "a reaction takes no conversation room" `Quick
            test_a_reaction_takes_no_conversation_room;
          Alcotest.test_case "completed output survives failure reload" `Quick
            test_failure_completed_output_roundtrip;
          Alcotest.test_case "failure after reply preserves terminal authority" `Quick
            test_failure_after_reply_preserves_terminal_authority;
          Alcotest.test_case "failure route is read only when the row is written" `Quick
            test_failure_route_is_read_only_when_the_row_is_written;
          Alcotest.test_case "unknown row contract cannot acknowledge input" `Quick
            test_unknown_row_contract_cannot_acknowledge_input;
        ] );
      ( "approval_lifecycle",
        [ Alcotest.test_case
            "typed system receipts are idempotent and transcript-neutral"
            `Quick
            test_approval_lifecycle_rows_are_typed_idempotent_system_receipts
        ; Alcotest.test_case
            "artifact previews are redacted and compared"
            `Quick
            test_approval_lifecycle_redacts_and_compares_artifact_preview
        ; Alcotest.test_case
            "an approval row masks the secrets of its command"
            `Quick
            test_the_approval_row_masks_the_secrets_of_its_command
        ; Alcotest.test_case
            "stale replay receipt gets one typed correction"
            `Quick
            test_approval_replay_reconciliation_appends_one_typed_correction
        ; Alcotest.test_case
            "all replay terminal phases roundtrip"
            `Quick
            test_all_replay_terminal_phases_roundtrip
        ] );
      ( "speaker_identity",
        [
          Alcotest.test_case "external speaker roundtrip" `Quick
            test_speaker_external_roundtrip;
          Alcotest.test_case "ambient user line roundtrip (RFC-0226)" `Quick
            test_append_user_message_roundtrip;
          Alcotest.test_case "owner speaker roundtrip" `Quick
            test_speaker_owner_roundtrip;
          Alcotest.test_case "agent session speaker roundtrip" `Quick
            test_speaker_agent_session_roundtrip;
          Alcotest.test_case "unknown authority reported, not guessed" `Quick
            test_unknown_speaker_authority_reported_not_guessed;
        ] );
      ( "tool_call_persistence",
        [
          Alcotest.test_case "append_turn roundtrip" `Quick
            test_append_turn_roundtrip;
          Alcotest.test_case "blob failure does not commit attachment metadata"
            `Quick test_attachment_blob_failure_does_not_commit_chat;
          Alcotest.test_case "attachment dimensions survive the reference swap"
            `Quick test_attachment_dimensions_survive_the_reference_swap;
          Alcotest.test_case "text attachments are redacted in the store and the blob store"
            `Quick test_text_attachments_are_redacted_wherever_they_are_stored;
          Alcotest.test_case "provider and canonical ids stay separate" `Quick
            test_tool_identities_persist_and_project_separately;
          Alcotest.test_case "tool-only continuations omit assistant rows" `Quick
            test_tool_only_continuations_do_not_fabricate_assistant_rows;
          Alcotest.test_case "structured-only assistant rows survive reload"
            `Quick test_structured_only_assistant_row_survives_reload;
          Alcotest.test_case "missing-id rows rejected" `Quick
            test_missing_id_rows_are_rejected;
          Alcotest.test_case "rows without a float ts are dropped and counted" `Quick
            test_rows_without_float_ts_are_dropped_and_counted;
          Alcotest.test_case "message id minted unique and stable (R3)" `Quick
            test_message_id_minted_unique_and_stable;
          Alcotest.test_case "chat_path size grows on append (cache key)" `Quick
            test_chat_path_size_grows_on_append;
          Alcotest.test_case "to_json_array exposes id (R3)" `Quick
            test_to_json_array_exposes_id;
          Alcotest.test_case "recent context renders reply and tool evidence" `Quick
            test_recent_direct_context_renders_prior_reply_and_tool_evidence;
          Alcotest.test_case "recent context omits transport failure as reply" `Quick
            test_recent_direct_context_omits_transport_failure_as_self_reply;
          Alcotest.test_case "recent context omits voice audio self echo" `Quick
            test_recent_direct_context_omits_voice_audio_self_echo;
          Alcotest.test_case "recent context is owner-direct only" `Quick
            test_direct_owner_context_excludes_connector_turns;
          Alcotest.test_case "append_turn redacts projected secrets" `Quick
            test_append_turn_redacts_projected_secrets;
          Alcotest.test_case "append_turn masks the secrets of a command" `Quick
            test_append_turn_masks_the_secrets_of_a_command;
          Alcotest.test_case "append_turn redacts github hosts.yml token"
            `Quick test_append_turn_redacts_github_hosts_token;
          Alcotest.test_case "github hosts secret file is the keeper runtime one"
            `Quick test_github_hosts_secret_file_is_the_keeper_runtime_one;
          Alcotest.test_case "load redacts raw persisted secret rows" `Quick
            test_load_redacts_raw_persisted_secret_rows;
          Alcotest.test_case "window counts primaries only" `Quick
            test_window_keeps_tool_lines_of_retained_turns;
          Alcotest.test_case "window drops old tool lines before the conversation" `Quick
            test_window_drops_old_tool_lines_before_the_conversation;
          Alcotest.test_case "window keeps whole newest turns when both bounds overflow" `Quick
            test_window_keeps_whole_newest_turns_when_both_bounds_overflow;
          Alcotest.test_case "orphan leading tool lines trimmed" `Quick
            test_orphan_leading_tool_lines_trimmed;
          Alcotest.test_case "leading failure tool batch is retained" `Quick
            test_leading_failure_tool_batch_is_retained;
          Alcotest.test_case "identified tool-only history is retained" `Quick
            test_identified_tool_only_history_is_not_trimmed;
          Alcotest.test_case "tail-bounded load matches full-scan window (RFC-0226 P2)"
            `Quick test_tail_bounded_load_matches_full_scan_window;
          Alcotest.test_case "turn_ref stamped on turn rows + json (RFC-0233 §7)"
            `Quick test_turn_ref_persisted_on_turn_rows;
          Alcotest.test_case "malformed turn_ref reads as None (RFC-0233 §7)"
            `Quick test_turn_ref_malformed_reads_none;
          Alcotest.test_case "delivery_key round-trips to history json" `Quick
            test_delivery_key_round_trip_to_json_array;
          Alcotest.test_case "delivery_key omitted on plain append rows"
            `Quick test_delivery_key_absent_on_plain_append;
          Alcotest.test_case "malformed delivery_key reads as None" `Quick
            test_delivery_key_malformed_reads_none;
          Alcotest.test_case "half a provenance pair reads as None" `Quick
            test_half_provenance_reads_none;
          Alcotest.test_case "half a provenance pair blocks append-once"
            `Quick test_half_provenance_blocks_append_once;
          Alcotest.test_case "duplicate provenance poisons its delivery key"
            `Quick test_duplicate_provenance_poisons_whole_delivery_key;
          Alcotest.test_case "settlement reuses an existing terminal failure"
            `Quick test_settlement_reuses_an_existing_terminal_failure;
          Alcotest.test_case "settled failure batch answers each failure once"
            `Quick test_settled_failure_batch_answers_each_failure_once;
          Alcotest.test_case "settled failure batch refuses only a quarantined key"
            `Quick test_settled_failure_batch_refuses_only_a_quarantined_key;
          Alcotest.test_case "settled failure batch writes the single append row"
            `Quick test_settled_failure_batch_writes_the_single_append_row;
          Alcotest.test_case "duplicate tool ordinal poisons its delivery key"
            `Quick test_duplicate_tool_ordinal_poisons_whole_delivery_key;
          Alcotest.test_case "execution id cannot cross delivery keys" `Quick
            test_execution_id_cannot_cross_delivery_keys;
          Alcotest.test_case "existing execution reuse poisons both deliveries"
            `Quick test_existing_execution_reuse_poisons_both_delivery_keys;
          Alcotest.test_case "execution id cannot cross tool ordinals" `Quick
            test_execution_id_cannot_cross_tool_ordinals;
          Alcotest.test_case "blank execution id is rejected before append"
            `Quick test_blank_execution_id_is_rejected_before_append;
          Alcotest.test_case "append-once tool slots keep identity kinds separate"
            `Quick test_append_once_tool_slots_keep_identity_kinds_separate;
          Alcotest.test_case "persisted tool execution identity has one SSOT"
            `Quick test_persisted_tool_execution_identity_is_one_ssot;
          Alcotest.test_case
            "transcript_of_messages joins turn_ref (RFC-0233 §7)" `Quick
            test_transcript_of_messages_joins_turn_ref;
          Alcotest.test_case
            "transcript joins accepted user by exact delivery key" `Quick
            test_transcript_joins_accepted_user_by_delivery_key;
          Alcotest.test_case
            "transcript absent returns empty + found=false (RFC-0233 §7)"
            `Quick test_transcript_absent_returns_empty;
          Alcotest.test_case "purge plan removes the chat store" `Quick
            test_purge_plan_removes_chat_store;
          Alcotest.test_case "a transcript is read from its end back" `Quick
            test_transcript_reads_from_the_end_back;
          Alcotest.test_case "an opening continues while its rows and policy stand" `Quick
            test_transcript_continues_until_its_rows_or_policy_change;
          Alcotest.test_case "request_failure persists typed failure_kind, turn_ref, and path redaction"
            `Quick test_request_failure_kind_turn_ref_and_redaction;
          Alcotest.test_case "legacy and invalid failure_kind values decode tolerantly" `Quick
            test_failure_kind_tolerant_decode_and_read_drops;
        ] );
    ]
