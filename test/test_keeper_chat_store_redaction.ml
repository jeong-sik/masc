open Test_keeper_chat_store_fixture

module K = Masc.Keeper_chat_store
module B = Masc.Keeper_chat_blocks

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
               att.K.name (Agent_core_sha256.to_hex sha256)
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
        match
          Attachment_store.get_bytes_by_sha256 attachment_store
            ~sha256:(Result.get_ok (Attachment_store.parse_id att.K.id))
        with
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
          ; "nested", `Assoc
              [ "count", `Int 3; "none", `Null; "text", `String "줄 1\n\"줄 2\""
              ; "cmd", `String ("curl -u reader:" ^ shown ^ " https://example.invalid && report")
              ; "argv", `List [ `String "curl"; `String "--proxy-user"; `String ("test:" ^ shown) ]
              ]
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

let suites =
  [ ( "attachments and secrets"
    , [ Alcotest.test_case "blob failure does not commit attachment metadata"
            `Quick test_attachment_blob_failure_does_not_commit_chat
      ; Alcotest.test_case "attachment dimensions survive the reference swap"
            `Quick test_attachment_dimensions_survive_the_reference_swap
      ; Alcotest.test_case "text attachments are redacted in the store and the blob store"
            `Quick test_text_attachments_are_redacted_wherever_they_are_stored
      ; Alcotest.test_case "append_turn redacts projected secrets" `Quick
            test_append_turn_redacts_projected_secrets
      ; Alcotest.test_case "append_turn masks the secrets of a command" `Quick
            test_append_turn_masks_the_secrets_of_a_command
      ; Alcotest.test_case "append_turn redacts github hosts.yml token"
            `Quick test_append_turn_redacts_github_hosts_token
      ; Alcotest.test_case "github hosts secret file is the keeper runtime one"
            `Quick test_github_hosts_secret_file_is_the_keeper_runtime_one
      ; Alcotest.test_case "load redacts raw persisted secret rows" `Quick
            test_load_redacts_raw_persisted_secret_rows
      ; Alcotest.test_case "supplied thinking blocks are redacted" `Quick
            test_append_turn_redacts_supplied_thinking_blocks
      ; Alcotest.test_case "supplied rich block strings are redacted" `Quick
            test_append_turn_redacts_all_supplied_block_strings
      ; Alcotest.test_case "raw persisted blocks and audio redacted on load"
            `Quick test_load_redacts_raw_persisted_blocks_and_audio
      ; Alcotest.test_case "assistant message audio redacted on append" `Quick
            test_append_assistant_message_redacts_audio
      ] )
  ]
