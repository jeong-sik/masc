open Agent_core

let invocation tool_use_id =
  let schedule : Tool_contract.schedule =
    { planned_index = 0
    ; batch_index = 0
    ; batch_size = 1
    ; execution_mode = Tool_contract.Serial
    }
  in
  Tool_contract.Invocation.create
    ~tool_use_id
    ~turn:0
    ~schedule
    ~completion:Tool_contract.Continue_after_success
;;

let check_context_backend label expected ctx =
  Alcotest.(check bool) label true (Context.concurrency_backend ctx = expected)
;;

let check_response_format label expected actual =
  Alcotest.(check string)
    label
    (Types.show_response_format expected)
    (Types.show_response_format actual)
;;

(* Helper: build a minimal checkpoint for testing *)
let make_checkpoint
      ?(provider_binding = None)
      ?(session_id = "test-session")
      ?(agent_name = "test-agent")
      ?(model = "claude-sonnet-5")
      ?(system_prompt = Some "You are helpful.")
      ?(messages = [])
      ?(usage = Types.empty_usage)
      ?(turn_count = 0)
      ?(tools = [])
      ?(tool_choice = None)
      ?(context = Context.create_sync ())
      ?(enable_thinking = None)
      ?(preserve_thinking = None)
      ?(reasoning_effort = None)
      ()
  : Checkpoint.t
  =
  { provider_binding; version = Checkpoint.checkpoint_version
  ; session_id
  ; agent_name
  ; model
  ; system_prompt
  ; messages
  ; usage
  ; turn_count
  ; created_at = 1000.0
  ; tools
  ; tool_choice
  ; disable_parallel_tool_use = false
  ; temperature = None
  ; top_p = None
  ; top_k = None
  ; min_p = None
  ; enable_thinking
  ; preserve_thinking
  ; response_format = Types.Off
  ; reasoning_effort
  ; cache_system_prompt = false
  ; context
  ; pending_input = None
  ; working_context = None
  }
;;

let reported_tool_failure =
  Types.Tool_failed { failure_kind = Types.Reported_tool_error; error_class = None }
;;

let replace_json_field name value = function
  | `Assoc fields ->
    `Assoc
      (List.map
         (fun (field_name, field_value) ->
            if String.equal name field_name
            then field_name, value
            else field_name, field_value)
         fields)
  | json -> json
;;

let update_json_field name update = function
  | `Assoc fields ->
    `Assoc
      (List.map
         (fun (field_name, field_value) ->
            if String.equal name field_name
            then field_name, update field_value
            else field_name, field_value)
         fields)
  | json -> json
;;

let update_first_json update = function
  | `List (first :: rest) -> `List (update first :: rest)
  | json -> json
;;

let append_json_field name value = function
  | `Assoc fields -> `Assoc (fields @ [ name, value ])
  | json -> json
;;

let checkpoint_json_with_tool_result ?(extra_fields = []) outcome =
  let block =
    Llm_provider.Types.ToolResult
      { tool_use_id = "tool-result-outcome"
      ; content = "result"
      ; outcome
      ; json = None
      ; content_blocks = None
      }
    |> Llm_provider.Api_common.content_block_to_json
    |> function
    | `Assoc fields -> `Assoc (fields @ extra_fields)
    | json ->
      Alcotest.failf
        "provider ToolResult must serialize to an object, got %s"
        (Yojson.Safe.to_string json)
  in
  match Checkpoint.to_json (make_checkpoint ()) with
  | `Assoc fields ->
    let message = `Assoc [ "origin", `String "conversation";  "role", `String "tool"; "content", `List [ block ] ] in
    `Assoc (("messages", `List [ message ]) :: List.remove_assoc "messages" fields)
  | json ->
    Alcotest.failf
      "checkpoint must serialize to an object, got %s"
      (Yojson.Safe.to_string json)
;;

(* Helper: a sample tool_schema *)
let sample_tool_schema : Types.tool_schema =
  Types.tool_schema_of_params
    ~name:"get_weather"
    ~description:"Get weather for a city"
    ~parameters:
      [ { Types.name = "city"
        ; description = "City name"
        ; param_type = Types.String
        ; required = true
        }
      ; { Types.name = "units"
        ; description = "Temperature units"
        ; param_type = Types.String
        ; required = false
        }
      ]
    ()
;;

let sample_echo_tool =
  Tool.create
    ~name:"echo"
    ~description:"Echo input"
    ~parameters:
      [ { name = "msg"
        ; description = "Message"
        ; param_type = Types.String
        ; required = true
        }
      ]
    (fun input ->
       let msg = Yojson.Safe.Util.(input |> member "msg" |> to_string) in
       Ok { Types.content = msg; content_blocks = None; _meta = None })
;;

let message ?(metadata = []) role content : Types.message =
  { origin = Llm_provider.Types.Conversation;  role; content = [ content ]; name = None; tool_call_id = None; metadata }
;;

let test_tool_reference_survives_checkpoint () =
  let open Types in
  let checkpoint =
    make_checkpoint
      ~messages:
        [ message
            Tool
            (ToolResult
               { tool_use_id = "load-1"
               ; content = "now callable:\n- masc_board_list"
               ; outcome = Tool_succeeded
               ; json = None
               ; content_blocks = Some [ ToolReference { tool_name = "masc_board_list" } ]
               })
        ]
      ()
  in
  match Checkpoint.of_json (Checkpoint.to_json checkpoint) with
  | Error error -> Alcotest.fail (Error.to_string error)
  | Ok
      { messages =
          [ { content =
                [ ToolResult { content_blocks = Some [ ToolReference { tool_name } ]; _ } ]
            ; _
            }
          ]
      ; _
      } -> Alcotest.(check string) "reference name survives" "masc_board_list" tool_name
  | Ok _ -> Alcotest.fail "checkpoint did not preserve the tool reference"
;;

let check_checkpoint_rejected label checkpoint =
  match Checkpoint.to_json_result checkpoint with
  | Error (Error.Serialization _) -> ()
  | Error error -> Alcotest.failf "%s: unexpected error: %s" label (Error.to_string error)
  | Ok _ -> Alcotest.failf "%s: malformed public checkpoint was serialized" label
;;

let check_checkpoint_json_contract checkpoint =
  match Checkpoint.to_json_result checkpoint with
  | Error error -> Alcotest.fail ("valid checkpoint was rejected: " ^ Error.to_string error)
  | Ok json ->
    ignore (Yojson.Safe.to_string json);
    (match Checkpoint.of_json json with
     | Ok _ -> ()
     | Error error ->
       Alcotest.fail ("serializer emitted an undecodable checkpoint: " ^ Error.to_string error))
;;

let test_nested_wire_errors () =
  let wrap ?(fields = []) children =
    `Assoc
      ([ "type", `String "tool_result"
       ; "tool_use_id", `String "outer"
       ; "content", `List children ]
       @ fields)
  in
  let refusal json =
    match Checkpoint.wire_content_block_of_json json with
    | Error (Error.Serialization (Error.JsonParseError { detail })) -> detail
    | Error error -> Alcotest.fail (Error.to_string error)
    | Ok _ -> Alcotest.fail "invalid nested block accepted"
  in
  let blank_id =
    `Assoc [ "type", `String "tool_use"; "id", `String " "; "name", `String "read" ]
  in
  let bad_text = [ "text_content", `Bool false ] in
  let missing_provenance = wrap ~fields:[ "is_error", `Bool true ] [] in
  Alcotest.(check string) "provider refusal precedes durable fields"
    (refusal blank_id)
    (refusal (wrap ~fields:bad_text [ missing_provenance; blank_id ]));
  Alcotest.(check string) "nested provenance is required"
    (refusal missing_provenance)
    (refusal (wrap [ missing_provenance; wrap ~fields:bad_text [] ]))
;;

let test_checkpoint_preserves_yojson_bytes () =
  let open Types in
  let raw = String.init 256 Char.chr in
  let text = String.concat "" [ "한글"; String.make 1025 'x'; raw; "\n\"\\\000\127" ] in
  let messages =
    [ message ~metadata:[ "weight", `Float (-0.0); "text", `String text ] User (Text text)
    ; message Assistant (Text (String.make 65537 'a'))
    ]
  in
  let cp = make_checkpoint ~system_prompt:(Some text) ~messages ~tools:[sample_tool_schema] () in
  let expected = Yojson.Safe.to_string (Checkpoint.to_json cp) in
  Alcotest.(check string) "document bytes" expected (Checkpoint.to_string cp);
  let pieces memo value =
    match Checkpoint.to_pieces_with_encoding_memo memo value with
    | _, None -> Alcotest.fail "valid checkpoint left the memo path"
    | parts, Some decoded -> String.concat "" parts, decoded
  in
  Alcotest.(check string) "cold message pieces" expected
    (fst (pieces (Checkpoint.create_encoding_memo ()) cp));
  match Checkpoint.of_string_with_encoding_memo expected with
  | Error error -> Alcotest.fail (Error.to_string error)
  | Ok (loaded, memo) ->
    let bytes, decoded = pieces memo loaded in
    Alcotest.(check string) "held message pieces" expected bytes;
    Alcotest.(check bool) "held decoded messages were reused" true
      (List.equal ( == ) loaded.messages decoded.messages)
;;

(* 한 턴의 단계별 저장처럼 같은 레코드 뒤에 메시지를 붙여 가며 저장한다. memo 가
   앞 저장의 인코딩을 다시 써도 바이트는 [to_string] 과 같아야 한다. 값은 같고
   [-0.0] 만 [0.0] 으로 바뀐 새 레코드는 다시 인코딩돼야 하고, 계약을 어긴 저장이
   거절된 뒤에도 memo 는 다음 저장에 맞는 바이트를 낸다. *)
let test_encoding_memo_writes_to_string_bytes () =
  let open Types in
  let history =
    [ message ~metadata:[ "weight", `Float (-0.0) ] User (Text "hello \"quoted\" \xed\x95\x9c")
    ; { origin = Llm_provider.Types.Conversation;  role = Assistant
      ; content =
          [ Text "Let me check."
          ; ToolUse
              { id = "t1"
              ; name = "search"
              ; input = `Assoc [ "q", `String "test"; "limit", `Float 0.5 ]
              }
          ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ; message
        Tool
        (ToolResult
           { tool_use_id = "t1"
           ; content = "found it"
           ; outcome = reported_tool_failure
           ; json = Some (`Assoc [ "rows", `Int 3 ])
           ; content_blocks =
               Some [ Image { media_type = "image/png"; source = Stored (History.stored_of_raw "image") } ]
           })
    ]
  in
  let memo = Checkpoint.create_encoding_memo () in
  let check_same label cp =
    Alcotest.(check string)
      label
      (Checkpoint.to_string cp)
      (String.concat "" (fst (Checkpoint.to_pieces_with_encoding_memo memo cp)))
  in
  let checkpoint ~turn_count messages =
    make_checkpoint ~messages ~tools:[ sample_tool_schema ] ~turn_count ()
  in
  check_same "first save" (checkpoint ~turn_count:1 history);
  let appended = history @ [ message Assistant (Text "done") ] in
  check_same "a save that appends to the same records" (checkpoint ~turn_count:2 appended);
  let zero_flipped =
    List.map
      (fun (m : message) ->
         { m with
           metadata =
             List.map
               (fun (key, value) ->
                  match value with
                  | `Float _ -> key, `Float 0.0
                  | other -> key, other)
               m.metadata
         })
      appended
  in
  check_same "rebuilt records whose zero changed sign" (checkpoint ~turn_count:3 zero_flipped);
  let refused =
    checkpoint
      ~turn_count:4
      (zero_flipped @ [ message Assistant (ToolUse { id = ""; name = "read"; input = `Assoc [] }) ])
  in
  (match Checkpoint.to_pieces_with_encoding_memo memo refused with
   | (_ : string list * Checkpoint.t option) ->
     Alcotest.fail "a checkpoint with an empty tool id was written"
   | exception Invalid_argument _ -> ());
  check_same "the save after a refusal" (checkpoint ~turn_count:5 zero_flipped)
;;

(* 저장은 문서를 한 문자열로 합치지 않는다. memo 가 찬 다음 저장은 앞 저장이
   인코딩한 메시지 조각을 그대로 돌려주므로, 그 저장이 새로 할당하는 양은 문서
   크기에 비하면 없는 것과 같아야 한다. 조각을 [String.concat] 으로 합쳐 넘기던
   판에서는 저장마다 문서 한 벌이 통째로 더 할당됐다 — 라이브 정본 체크포인트는
   111MB 이고 5.6초마다 다시 쓰인다(2026-09-16 측정).

   픽스처는 메시지 배열뿐 아니라 system prompt 와 tool 스키마도 싣는다. 머리
   부분은 memo 가 덮지 않아 저장마다 다시 인코딩되므로, 예산이 그 몫까지 같이
   센다. *)
let history_messages_in_the_fixture = 200
let bytes_per_fixture_message = 40_000
let bytes_of_fixture_system_prompt = 20_000
let least_fixture_document_bytes = 4_000_000
let document_bytes_per_byte_a_second_save_may_allocate = 8.0

let document_bytes pieces =
  List.fold_left (fun total piece -> total + String.length piece) 0 pieces
;;

let test_a_second_save_does_not_allocate_the_document_again () =
  let open Types in
  let history =
    List.init history_messages_in_the_fixture (fun index ->
      message
        User
        (Text (String.make bytes_per_fixture_message 'x' ^ string_of_int index)))
  in
  let cp =
    make_checkpoint
      ~messages:history
      ~system_prompt:(Some (String.make bytes_of_fixture_system_prompt 's'))
      ~tools:[ sample_tool_schema ]
      ~turn_count:1
      ()
  in
  let memo = Checkpoint.create_encoding_memo () in
  let written = document_bytes (fst (Checkpoint.to_pieces_with_encoding_memo memo cp)) in
  Alcotest.(check bool)
    (Printf.sprintf "the fixture document is %d bytes" written)
    true
    (written > least_fixture_document_bytes);
  let before = Gc.allocated_bytes () in
  let pieces, (_ : Checkpoint.t option) = Checkpoint.to_pieces_with_encoding_memo memo cp in
  let allocated = Gc.allocated_bytes () -. before in
  Alcotest.(check int) "the second save writes the same bytes" written (document_bytes pieces);
  Alcotest.(check bool)
    (Printf.sprintf "the second save allocated %.0f bytes for %d" allocated written)
    true
    (allocated *. document_bytes_per_byte_a_second_save_may_allocate
     < float_of_int written)
;;

(* 다음 턴은 디스크에서 다시 읽는 대신 저장이 돌려준 checkpoint 에서 시작한다.
   그러려면 그 값이 저장한 값이 아니라 쓴 바이트를 읽은 값이어야 한다: wire 는
   [ToolResult.json] 을 싣지 않는다. *)
let written_checkpoint_fixture () =
  let open Types in
  make_checkpoint
    ~messages:
      [ message ~metadata:[ "weight", `Float (-0.0) ] User (Text "hello \xed\x95\x9c")
      ; message
          Tool
          (ToolResult
             { tool_use_id = "t1"
             ; content = "{\"rows\":3}"
             ; outcome = Tool_succeeded
             ; json = Some (`Assoc [ "rows", `Int 3 ])
             ; content_blocks = None
             })
      ]
    ~tools:[ sample_tool_schema ]
    ~turn_count:1
    ()
;;

let tool_result_json (cp : Checkpoint.t) =
  List.find_map
    (fun (m : Types.message) ->
       List.find_map
         (function
           | Types.ToolResult { json; _ } -> Some json
           | Types.Text _ | Types.Thinking _ | Types.RedactedThinking _
           | Types.ToolUse _ | Types.ToolReference _ | Types.Image _ | Types.Document _ | Types.Audio _
           | Types.ReasoningDetails _ -> None)
         m.content)
    cp.messages
;;

let saved_and_written memo cp =
  match Checkpoint.to_pieces_with_encoding_memo memo cp with
  | pieces, Some written -> String.concat "" pieces, written
  | _, None -> Alcotest.fail "a successful save returned no written checkpoint"
;;

let loaded_or_fail bytes =
  match Checkpoint.of_string bytes with
  | Ok cp -> cp
  | Error error -> Alcotest.fail (Error.to_string error)
;;

let test_the_written_checkpoint_is_what_a_load_of_the_bytes_gives () =
  let memo = Checkpoint.create_encoding_memo () in
  let saved = written_checkpoint_fixture () in
  let bytes, written = saved_and_written memo saved in
  let loaded = loaded_or_fail bytes in
  Alcotest.(check bool) "the saved value still carries the parsed json" true
    (tool_result_json saved = Some (Some (`Assoc [ "rows", `Int 3 ])));
  Alcotest.(check bool) "the written value is the loaded one, json dropped" true
    (tool_result_json written = Some None && tool_result_json loaded = Some None);
  Alcotest.(check bool) "its messages equal the loaded messages" true
    (written.messages = loaded.messages);
  Alcotest.(check string) "it encodes to the bytes written" bytes
    (Checkpoint.to_string written);
  Alcotest.(check string) "its context is the loaded context"
    (Yojson.Safe.to_string (Context.to_json loaded.context))
    (Yojson.Safe.to_string (Context.to_json written.context))
;;

(* 저장한 쪽은 저장 뒤에도 자기 context 를 계속 바꾼다. 돌려준 값의 context 가
   그 표와 같은 것이면 다음 턴이 저장 뒤의 변경을 읽는다. *)
let test_the_written_checkpoint_owns_its_context () =
  let memo = Checkpoint.create_encoding_memo () in
  let saved = written_checkpoint_fixture () in
  Context.set saved.context "turn_note" (`String "at save");
  let _bytes, written = saved_and_written memo saved in
  Context.set saved.context "turn_note" (`String "after save");
  Alcotest.(check bool) "the written context does not see a later change" true
    (Context.get written.context "turn_note" = Some (`String "at save"))
;;

(* 다음 턴의 첫 저장이 히스토리 전체를 다시 인코딩하지 않으려면, 돌려준
   checkpoint 의 레코드도 memo 에 걸려야 한다. 예산은 위 테스트와 같다. *)
let fixture_history () =
  let open Types in
  List.init history_messages_in_the_fixture (fun index ->
    message User (Text (String.make bytes_per_fixture_message 'x' ^ string_of_int index)))
;;

let check_a_cheap_save ~label ~memo ~document_bytes:written_bytes next =
  let before = Gc.allocated_bytes () in
  let pieces, written = Checkpoint.to_pieces_with_encoding_memo memo next in
  let allocated = Gc.allocated_bytes () -. before in
  Alcotest.(check string) (label ^ ": the save writes the bytes of to_string")
    (Checkpoint.to_string next) (String.concat "" pieces);
  Alcotest.(check bool)
    (Printf.sprintf "%s: the save allocated %.0f bytes for %d" label allocated written_bytes)
    true
    (allocated *. document_bytes_per_byte_a_second_save_may_allocate
     < float_of_int written_bytes);
  match written with
  | Some written -> written
  | None -> Alcotest.fail (label ^ ": a successful save returned no written checkpoint")
;;

let test_a_save_from_the_written_checkpoint_reuses_its_encodings () =
  let open Types in
  let memo = Checkpoint.create_encoding_memo () in
  let first =
    make_checkpoint ~messages:(fixture_history ()) ~tools:[ sample_tool_schema ] ~turn_count:1 ()
  in
  let bytes, written = saved_and_written memo first in
  let next =
    { written with
      messages = written.messages @ [ message Assistant (Text "next turn") ]
    ; turn_count = 2
    }
  in
  ignore
    (check_a_cheap_save ~label:"from the written checkpoint" ~memo
       ~document_bytes:(String.length bytes) next
     : Checkpoint.t)
;;

(* 운영의 저장은 [to_json_result] 가 아니라 이 memo 경로다. [ToolResult.json] 은
   wire 에 쓰이지 않으므로, 거기에 중복 키나 NaN 이 있어도 저장이 거절되면 안 된다. *)
let test_unretained_tool_result_json_does_not_refuse_the_memo_save () =
  let open Types in
  let duplicate = `Assoc [ "same", `Int 1; "same", `Int 2 ] in
  [ "duplicate key", `Assoc [ "nested", duplicate ]
  ; "NaN", `Assoc [ "nested", `List [ `Float Float.nan ] ]
  ; "-infinity", `Assoc [ "nested", `List [ `Float Float.neg_infinity ] ]
  ]
  |> List.iter (fun (label, json) ->
    let checkpoint =
      make_checkpoint
        ~messages:
          [ message
              Tool
              (ToolResult
                 { tool_use_id = "call-1"
                 ; content = "result"
                 ; outcome = Tool_succeeded
                 ; json = Some json
                 ; content_blocks = None
                 })
          ]
        ()
    in
    let memo = Checkpoint.create_encoding_memo () in
    match Checkpoint.to_pieces_with_encoding_memo memo checkpoint with
    | exception Invalid_argument detail ->
      Alcotest.failf "%s: the memo save refused the unretained json: %s" label detail
    | pieces, (_ : Checkpoint.t option) ->
      (match Checkpoint.of_string (String.concat "" pieces) with
       | Ok
           { Checkpoint.messages =
               [ { Types.content = [ ToolResult { content = "result"; json = None; _ } ]; _ } ]
           ; _
           } -> ()
       | Ok _ -> Alcotest.failf "%s: the saved ToolResult is not content with json = None" label
       | Error error ->
         Alcotest.failf "%s: the saved document does not decode: %s" label (Error.to_string error)))
;;

(* 재시작 뒤 첫 턴은 파일을 읽어 시작한다. 그 읽기가 memo 를 채우면 첫 저장도
   히스토리를 다시 인코딩하거나 디코드하지 않고, 돌려준 값은 읽은 레코드를 그대로
   쓴다. *)
let test_a_read_checkpoint_saves_without_encoding_its_messages () =
  let open Types in
  let bytes =
    Checkpoint.to_string
      (make_checkpoint ~messages:(fixture_history ()) ~tools:[ sample_tool_schema ] ~turn_count:1 ())
  in
  let read, memo =
    match Checkpoint.of_string_with_encoding_memo bytes with
    | Ok read -> read
    | Error error -> Alcotest.fail (Error.to_string error)
  in
  Alcotest.(check bool) "the read is what of_string gives" true
    (read.messages = (loaded_or_fail bytes).messages);
  let next =
    { read with
      messages = read.messages @ [ message Assistant (Text "first turn after a restart") ]
    ; turn_count = 2
    }
  in
  let written =
    check_a_cheap_save ~label:"from a read" ~memo ~document_bytes:(String.length bytes) next
  in
  let rec shares_the_read read_messages written_messages =
    match read_messages, written_messages with
    | [], _ -> true
    | read_message :: read_rest, written_message :: written_rest ->
      read_message == written_message && shares_the_read read_rest written_rest
    | _ :: _, [] -> false
  in
  Alcotest.(check bool) "the written value keeps the read records" true
    (shares_the_read read.messages written.messages)
;;

(* 파일의 JSON 이 저장 검사를 통과하지 못하는 메시지는 memo 에 들어가지 않는다.
   그래서 그 메시지를 담은 저장은 빈 memo 로 저장할 때처럼 거절된다. *)
let test_a_read_message_a_save_would_refuse_is_not_held () =
  let open Types in
  let finite =
    make_checkpoint
      ~messages:
        [ message User (Text "before")
        ; message Assistant (ToolUse { id = "t1"; name = "search"; input = `Assoc [ "limit", `Float 1.5 ] })
        ]
      ~tools:[ sample_tool_schema ]
      ~turn_count:1
      ()
  in
  let finite_bytes = Checkpoint.to_string finite in
  let marker = "\"limit\":1.5" in
  let rec find at =
    if at + String.length marker > String.length finite_bytes
    then Alcotest.fail "the fixture does not carry its finite number"
    else if String.equal (String.sub finite_bytes at (String.length marker)) marker
    then at
    else find (at + 1)
  in
  let at = find 0 in
  let bytes =
    String.sub finite_bytes 0 at
    ^ "\"limit\":NaN"
    ^ String.sub finite_bytes (at + String.length marker)
        (String.length finite_bytes - at - String.length marker)
  in
  let read, memo =
    match Checkpoint.of_string_with_encoding_memo bytes with
    | Ok read -> read
    | Error error -> Alcotest.fail ("the fixture with NaN did not read: " ^ Error.to_string error)
  in
  let refused memo =
    match Checkpoint.to_pieces_with_encoding_memo memo read with
    | (_ : string list * Checkpoint.t option) -> false
    | exception Invalid_argument _ -> true
  in
  Alcotest.(check bool) "an empty memo refuses the read checkpoint" true
    (refused (Checkpoint.create_encoding_memo ()));
  Alcotest.(check bool) "the memo filled by the read refuses it too" true (refused memo)
;;

(* 다른 빌드나 다른 writer 가 쓴 문서는 같은 메시지를 다른 바이트로 담을 수 있다
   (필드 순서 같은 것). 그 바이트를 그대로 들고 있으면, 그 뒤 저장은 이 빌드의
   인코더가 쓰지 않는 바이트를 계속 쓴다. *)
let test_a_read_message_the_encoder_writes_differently_is_not_held () =
  let open Types in
  let canonical =
    Checkpoint.to_string
      (make_checkpoint
         ~messages:[ message User (Text "first"); message Assistant (Text "second") ]
         ~tools:[ sample_tool_schema ]
         ~turn_count:1
         ())
  in
  let reorder_first_message (key, value) =
    if not (String.equal key "messages")
    then key, value
    else (
      match value with
      | `List (`Assoc first :: rest) -> key, `List (`Assoc (List.rev first) :: rest)
      | _ -> Alcotest.fail "the fixture has no message object")
  in
  let reordered =
    match Yojson.Safe.from_string canonical with
    | `Assoc fields -> Yojson.Safe.to_string (`Assoc (List.map reorder_first_message fields))
    | _ -> Alcotest.fail "the fixture is not an object"
  in
  Alcotest.(check bool) "the reordered document is another byte string" true
    (not (String.equal reordered canonical));
  let read, memo =
    match Checkpoint.of_string_with_encoding_memo reordered with
    | Ok read -> read
    | Error error -> Alcotest.fail (Error.to_string error)
  in
  let next =
    { read with messages = read.messages @ [ message User (Text "third") ]; turn_count = 2 }
  in
  let pieces, (_ : Checkpoint.t option) = Checkpoint.to_pieces_with_encoding_memo memo next in
  Alcotest.(check string) "the save writes the encoder's bytes for every message"
    (Checkpoint.to_string next) (String.concat "" pieces)
;;

(* 인코더가 다르게 쓰는 메시지를 memo 가 들고 있으면, 저장이 돌려준 값이 쓴
   바이트를 읽은 값과 달라진다. 이 빌드의 인코더는 텍스트의 잘못된 UTF-8 을
   고쳐 쓴다. *)
let test_a_read_message_the_encoder_rewrites_is_not_held () =
  let open Types in
  let canonical =
    Checkpoint.to_string
      (make_checkpoint ~messages:[ message User (Text "first") ] ~tools:[ sample_tool_schema ]
         ~turn_count:1 ())
  in
  let marker = "\"text\":\"first\"" in
  let rec find at =
    if at + String.length marker > String.length canonical
    then Alcotest.fail "the fixture does not carry its text"
    else if String.equal (String.sub canonical at (String.length marker)) marker
    then at
    else find (at + 1)
  in
  let at = find 0 in
  let raw =
    String.sub canonical 0 at
    ^ "\"text\":\"fi\xffrst\""
    ^ String.sub canonical (at + String.length marker)
        (String.length canonical - at - String.length marker)
  in
  let read, memo =
    match Checkpoint.of_string_with_encoding_memo raw with
    | Ok read -> read
    | Error error -> Alcotest.fail ("the document with a raw byte did not read: " ^ Error.to_string error)
  in
  let next =
    { read with messages = read.messages @ [ message Assistant (Text "second") ]; turn_count = 2 }
  in
  let bytes, written = saved_and_written memo next in
  Alcotest.(check bool) "the returned value is what a load of the written bytes gives" true
    (written.messages = (loaded_or_fail bytes).messages)
;;

let test_image_carriers_remain_canonical () =
  let open Types in
  let stored = History.stored_of_raw "image" in
  let images =
    [ Image { media_type = "image/png"; source = Stored stored }
    ; Image { media_type = "image/png"; source = Url "https://images.invalid/old.png" }
    ; Image { media_type = "image/png"; source = File_id "file_history_image" }
    ]
  in
  let messages =
    [ make_message ~role:User images
    ; make_message ~role:Assistant
        [ ToolUse { id = "image-tool"; name = "inspect"; input = `Assoc [] } ]
    ; make_message ~role:Tool
        [ ToolResult { tool_use_id = "image-tool"; content = ""; outcome = Tool_succeeded
                     ; json = None; content_blocks = Some images } ]
    ]
  in
  let json = Checkpoint.to_json (make_checkpoint ~messages ()) in
  let open Yojson.Safe.Util in
  let saved_images = json |> member "messages" |> to_list |> List.hd
                     |> member "content" |> to_list in
  let expected_sources =
    [ `Assoc [ "type", `String "stored"; "media_type", `String "image/png"
             ; "sha256", `String (Agent_core_sha256.to_hex stored.sha256)
             ; "bytes", `Int stored.bytes ]
    ; `Assoc [ "type", `String "url"; "media_type", `String "image/png"
             ; "data", `String "https://images.invalid/old.png" ]
    ; `Assoc [ "type", `String "file_id"; "media_type", `String "image/png"
             ; "data", `String "file_history_image" ]
    ]
  in
  List.iter2 (fun image expected ->
    Alcotest.(check bool) "checkpoint keeps the history media source fields" true
      (Yojson.Safe.equal (image |> member "source") expected))
    saved_images expected_sources;
  match Checkpoint.of_json json with
  | Error error -> Alcotest.fail (Error.to_string error)
  | Ok restored ->
    Alcotest.(check bool) "history and nested tool images survive replay" true
      (restored.messages = messages)
;;

(* Real tool dispatch transports a PNG into the next model request, including
   after checkpoint reload. No claim about semantic image recognition. *)
let test_tool_image_survives_dispatch_and_checkpoint () =
  Eio_main.run @@ fun env ->
  let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a14sAAAAASUVORK5CYII=" in
  let summary = "artifact.png: original PNG bytes" in
  let blocks =
    [ Llm_provider.Types.image_block ~media_type:"image/png" ~source:(Llm_provider.Types.Base64 png) ]
  in
  let media_store = History.Memory_store.create () in
  let calls = ref 0 in
  let tool =
    Tool.create ~name:"inspect_image" ~description:"Read an image" ~parameters:[]
      (fun _ ->
         incr calls;
         Ok { Types.content = summary; content_blocks = Some blocks; _meta = None })
  in
  let agent =
    Agent.create ~media_store ~config:(Types.default_config ~model:"test-model")
      ~net:(Eio.Stdenv.net env) ~tools:[ tool ] ()
  in
  let options = Agent.options agent in
  let uses =
    [ Llm_provider.Types.ToolUse { id = "image-1"; name = "inspect_image"; input = `Assoc [] } ]
  in
  let report =
    Agent_tools.execute_tools
      ~context:(Agent.context agent) ~tools:[ tool ] ~hooks:options.hooks
      ~event_bus:None ~tracer:options.tracer ~agent_name:"image-review"
      ~turn_count:0 ~usage:Types.empty_usage uses
    |> Result.get_ok
  in
  let results =
    match Agent_turn.make_tool_results ~media_store report.completed_results with
    | Ok results -> results
    | Error error -> Alcotest.fail (Error.to_string error)
  in
  let history_blocks =
    match History.of_wire_blocks media_store blocks with
    | Ok history_blocks -> history_blocks
    | Error error -> Alcotest.fail (History.show_media_error error)
  in
  let message role content : Types.message =
    { origin = Llm_provider.Types.Conversation;  role; content; name = None; tool_call_id = None; metadata = [] }
  in
  let history_uses =
    match History.of_wire_blocks media_store uses with
    | Ok history_uses -> history_uses
    | Error error -> Alcotest.fail (History.show_media_error error)
  in
  let messages =
    [ message Types.User [ Types.Text "Inspect" ]
    ; message Types.Assistant history_uses
    ; message Types.Tool results
    ]
  in
  let original = make_checkpoint ~messages () in
  let restored = Checkpoint.of_json (Checkpoint.to_json original) |> Result.get_ok in
  Alcotest.(check int) "one real tool invocation" 1 !calls;
  List.iter
    (fun checkpoint ->
       match List.rev checkpoint.Checkpoint.messages with
       | { Types.content = [ Types.ToolResult { content; content_blocks = Some actual; _ } ]; _ } :: _ ->
         Alcotest.(check string) "independent summary survives" summary content;
         Alcotest.(check bool) "the image is held by reference" true (actual = history_blocks)
       | _ -> Alcotest.fail "image result missing")
    [ original; restored ];
  let config =
    Llm_provider.Provider_config.make ~kind:Anthropic ~model_id:"test-model"
      ~base_url:"https://api.anthropic.com" ~max_tokens:1024 ()
  in
  let request checkpoint =
    match History.to_wire_messages media_store checkpoint.Checkpoint.messages with
    | Error error -> Alcotest.fail (History.show_media_error error)
    | Ok messages ->
      Llm_provider.Backend_anthropic.build_request ~config ~messages ()
      |> Yojson.Safe.from_string
  in
  Alcotest.(check bool) "next provider request identical after resume" true
    (request original = request restored);
  let rec image_data = function
    | `Assoc fields ->
      (match List.assoc_opt "type" fields, List.assoc_opt "source" fields with
       | Some (`String "image"), Some (`Assoc source) ->
         List.assoc_opt "data" source = Some (`String png)
       | _ -> List.exists (fun (_, value) -> image_data value) fields)
    | `List items -> List.exists image_data items
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ -> false
  in
  Alcotest.(check bool) "provider receives PNG as image, not text" true
    (image_data (request restored))
;;

(* The decoder names the path of the element that fails, so these pin the
   error for a failure deep inside nested lists: it must name the message and
   the JSON path down to the refused value. *)
let checkpoint_json_with_raw_messages messages =
  match Checkpoint.to_json (make_checkpoint ()) with
  | `Assoc fields ->
    `Assoc (("messages", `List messages) :: List.remove_assoc "messages" fields)
  | json ->
    Alcotest.failf "checkpoint must serialize to an object, got %s" (Yojson.Safe.to_string json)
;;

let reasoning_message details =
  `Assoc
    [ "origin", `String "conversation";  "role", `String "assistant"
    ; ( "content"
      , `List [ `Assoc [ "type", `String "reasoning_details"; "details", `List details ] ] )
    ]
;;

let detail index = `Assoc [ "type", `String "reasoning.text"; "text", `String (string_of_int index) ]

let decode_detail json =
  match Checkpoint.of_json json with
  | Ok _ -> Alcotest.fail "the damaged checkpoint was accepted"
  | Error (Error.Serialization (Error.JsonParseError { detail })) -> detail
  | Error error -> Alcotest.failf "expected a JsonParseError, got %s" (Error.to_string error)
;;

let test_a_failure_deep_in_nested_lists_names_its_element () =
  let valid = reasoning_message (List.init 2_000 detail) in
  let duplicated =
    `Assoc [ "type", `String "reasoning.text"; "text", `String "a"; "text", `String "b" ]
  in
  let damaged = reasoning_message [ detail 0; detail 1; duplicated ] in
  (match Checkpoint.of_json (checkpoint_json_with_raw_messages [ valid ]) with
   | Ok _ -> ()
   | Error error -> Alcotest.failf "a valid checkpoint was refused: %s" (Error.to_string error));
  Alcotest.(check string)
    "a duplicated detail field names message, block and detail"
    "Checkpoint v19 message[1]: $.content[0].details[2] has field text twice"
    (decode_detail (checkpoint_json_with_raw_messages [ valid; damaged ]));
  let unknown_field =
    `Assoc [ "origin", `String "conversation";  "role", `String "user"; "content", `List []; "extra", `Bool true ]
  in
  Alcotest.(check string)
    "an unknown message field names the message"
    "Checkpoint v19 message[2]: $ has unknown field extra"
    (decode_detail (checkpoint_json_with_raw_messages [ valid; valid; unknown_field ]))
;;

(* A tool result may hold tool results, to any depth. A validator that checked
   a failing element again to name it did so at every level, so a bad leaf this
   deep was checked 2^34 times and decoding never returned. One pass names the
   whole path. *)
let nested_tool_result_depth = 32

let test_a_bad_leaf_under_nested_tool_results_fails_once_with_its_path () =
  let tool_result content =
    `Assoc
      [ "type", `String "tool_result"
      ; "tool_use_id", `String "call-1"
      ; "content", `List [ content ]
      ; "is_error", `Bool false
      ; "text_content", `String ""
      ]
  in
  let rec nest depth leaf = if depth = 0 then leaf else nest (depth - 1) (tool_result leaf) in
  let bad_leaf = `Assoc [ "type", `String "text"; "text", `Int 1 ] in
  let message =
    `Assoc
      [ "origin", `String "conversation";  "role", `String "tool"
      ; "content", `List [ nest nested_tool_result_depth bad_leaf ]
      ]
  in
  let path =
    String.concat "" (List.init nested_tool_result_depth (fun _ -> ".content[0]"))
  in
  Alcotest.(check string)
    "the error names every level down to the leaf"
    (Printf.sprintf
       "Checkpoint v19 message[0]: $.content[0]%s.text must be a string"
       path)
    (decode_detail (checkpoint_json_with_raw_messages [ message ]))
;;

(* Hard cut: v18 bytes are not read. A v18 checkpoint carried the
   required [mcp_sessions] array; the version gate refuses it before any
   field is looked at, so no v18 reader exists. *)
let test_a_v18_checkpoint_is_refused () =
  match Checkpoint.to_json (make_checkpoint ()) with
  | `Assoc fields ->
    let v18 =
      `Assoc
        (("version", `Int 18)
         :: ("mcp_sessions", `List [])
         :: List.remove_assoc "version" fields)
    in
    (match Checkpoint.of_json v18 with
     | Error (Error.Serialization (Error.VersionMismatch { expected = 19; got = 18 })) -> ()
     | Error error -> Alcotest.failf "expected a version mismatch, got %s" (Error.to_string error)
     | Ok _ -> Alcotest.fail "a v18 checkpoint was read")
  | json -> Alcotest.failf "checkpoint must serialize to an object, got %s" (Yojson.Safe.to_string json)
;;

(* v19 has no [mcp_sessions] field. A current-version object that still
   carries one is an unknown field, not a field to ignore. *)
let test_a_v19_checkpoint_with_mcp_sessions_is_refused () =
  match Checkpoint.to_json (make_checkpoint ()) with
  | `Assoc fields ->
    (match Checkpoint.of_json (`Assoc (("mcp_sessions", `List []) :: fields)) with
     | Error (Error.Serialization _) -> ()
     | Error error -> Alcotest.failf "expected a serialization error, got %s" (Error.to_string error)
     | Ok _ -> Alcotest.fail "a v19 checkpoint with mcp_sessions was read")
  | json -> Alcotest.failf "checkpoint must serialize to an object, got %s" (Yojson.Safe.to_string json)
;;

let image_message source =
  `Assoc
    [ "origin", `String "conversation"; "role", `String "user"
    ; ( "content"
      , `List [ `Assoc [ "type", `String "image"; "source", source ] ] )
    ]
;;

(* History holds no media bytes, so a base64 payload in a message is refused
   rather than read into history. *)
let test_a_base64_media_source_is_refused () =
  let base64 =
    `Assoc [ "type", `String "base64"; "media_type", `String "image/png"; "data", `String "aW1hZ2U=" ]
  in
  let stored = History.stored_of_raw "image" in
  let reference =
    `Assoc
      [ "type", `String "stored"; "media_type", `String "image/png"
      ; "sha256", `String (Agent_core_sha256.to_hex stored.sha256)
      ; "bytes", `Int stored.bytes ]
  in
  (match Checkpoint.of_json (checkpoint_json_with_raw_messages [ image_message reference ]) with
   | Ok _ -> ()
   | Error error -> Alcotest.failf "a stored reference was refused: %s" (Error.to_string error));
  Alcotest.(check string)
    "the base64 source is named"
    "Checkpoint v19 message[0]: $.content[0].source is a base64 source; history holds media by reference"
    (decode_detail (checkpoint_json_with_raw_messages [ image_message base64 ]))
;;

(* The History decoder reads each block; which role may carry a ToolResult is
   a message rule the checkpoint keeps. *)
let test_a_tool_result_outside_a_tool_message_is_refused () =
  let message =
    `Assoc
      [ "origin", `String "conversation"; "role", `String "user"
      ; ( "content"
        , `List
            [ `Assoc
                [ "type", `String "tool_result"; "tool_use_id", `String "call-1"
                ; "content", `String "done"; "is_error", `Bool false ] ] )
      ]
  in
  Alcotest.(check string)
    "the role rule is kept"
    "Checkpoint v19 message[0]: ToolResult requires role tool"
    (decode_detail (checkpoint_json_with_raw_messages [ message ]))
;;

let test_usage_payload_coverage_contract () =
  let open Alcotest in
  let observed : Types.api_usage =
    {input_tokens=5; output_tokens=0; cache_creation_input_tokens=0;
     cache_read_input_tokens=0; cost_usd=Some 0.0} in
  let usage = Types.add_usage Types.empty_usage observed |> Types.add_missing_usage in
  let json = Checkpoint.usage_to_json usage in
  let fields = match json with `Assoc fields -> fields | _ -> fail "usage must be an object" in
  let invalid =
    [ "coverage absent", `Assoc (List.remove_assoc "missing_usage_responses" fields);
      "coverage duplicated", `Assoc (("missing_usage_responses", `Int 1)::fields);
      "coverage negative", `Assoc (("missing_usage_responses", `Int (-1))::List.remove_assoc "missing_usage_responses" fields);
      "coverage exceeds responses", `Assoc (("missing_usage_responses", `Int 3)::List.remove_assoc "missing_usage_responses" fields);
      "coverage not integer", `Assoc (("missing_usage_responses", `Float 1.0)::List.remove_assoc "missing_usage_responses" fields);
      "missing usage without cost gap", `Assoc (("pricing_gap", `Null)::List.remove_assoc "pricing_gap" fields) ] in
  List.iter (fun (label, bad_usage) ->
    check bool (label ^ " standalone decoder refuses") true
      (Result.is_error (Checkpoint.usage_of_json bad_usage));
    let full = match Checkpoint.to_json (make_checkpoint ~usage ()) with
      | `Assoc fields -> `Assoc (("usage", bad_usage)::List.remove_assoc "usage" fields)
      | _ -> fail "checkpoint must be an object" in
    check bool (label ^ " full decoder refuses") true
      (Result.is_error (Checkpoint.of_json full))) invalid;
  let cp = make_checkpoint ~usage () in
  let restored = Checkpoint.to_json cp |> Checkpoint.of_json |> Result.get_ok in
  check int "known subtotal retained" 5 restored.usage.total_input_tokens;
  check int "missing payload retained" 1 restored.usage.missing_usage_responses;
  check bool "typed missing-usage gap retained" true
    (restored.usage.pricing_gap = Some Types.Usage_not_reported)
;;

let test_typed_message_origins_survive_full_checkpoint () =
  let open Types in
  let original = make_message ~role:User [Text "actual request"] in
  let controls = List.map (fun origin ->
    make_message ~origin ~role:User [Text "runtime supplied context"])
    [System_context; Historical_system_context; Recovery_instruction;
     Tool_result_followup; Agent_instruction] in
  let base = make_checkpoint ~messages:[original] () in
  let target = {base with messages=original::controls} in
  let restored = Checkpoint.of_json (Checkpoint.to_json target) |> Result.get_ok in
  Alcotest.(check bool) "full checkpoint preserves exact source identities" true
    (List.equal Message_value.equal target.messages restored.messages);
  let fields = match Checkpoint.message_to_json original with
    | `Assoc fields -> fields | _ -> Alcotest.fail "expected message object" in
  let without = List.remove_assoc "origin" fields in
  List.iter (fun fields ->
    let json = `Assoc fields in
    Alcotest.(check bool) "single-message decode rejects ambiguous origin" true
      (Result.is_error (Checkpoint.message_of_json json));
    Alcotest.(check bool) "full-checkpoint decode rejects ambiguous origin" true
      (Result.is_error (Checkpoint.of_json (checkpoint_json_with_raw_messages [json]))))
    [without; ("origin",`Null)::without; ("origin",`String "unknown")::without;
     ("origin",`String "conversation")::fields]
;;

let test_provider_binding_persistence () =
  let module Source = Llm_provider.Types.Reasoning_source in
  let source = Source.create
      ~provider_kind:Llm_provider.Provider_kind.OpenAI_compat
      ~provider_instance:(Source.provider_instance
        ~base_url:"https://endpoint.example/private?token=not-persisted"
        ~request_path:"/v1/chat/completions")
      ~canonical_model_id:"shared-model"
      ~replay_contract:Llm_provider.Reasoning_replay_contract.{
        replay_policy=All_assistant_messages; streaming=No_streaming_reasoning;
        output_wire=No_output_control;content_carrier=Canonical_blocks}
    |> Result.get_ok in
  let cp = make_checkpoint ~model:"shared-model" ~provider_binding:(Some source)
    ~messages:[Types.assistant_msg "no reasoning artifact"] () in
  let same_binding = function Some actual -> Source.equal source actual | None -> false in
  let json = Checkpoint.to_json cp in
  let restored = Checkpoint.of_json json |> Result.get_ok in
  Alcotest.(check bool) "text-only checkpoint retains actual producer" true
    (same_binding restored.provider_binding);
  let state = ((Agent_checkpoint.build_resume ~checkpoint:restored ()) |> Result.get_ok).state in
  Alcotest.(check bool) "state restore retains producer" true (same_binding state.provider_binding);
  let captured = Agent_checkpoint.build_checkpoint ~pending_input:None ~state
    ~tools:Tool_set.empty ~context:restored.context () in
  Alcotest.(check bool) "capture retains producer" true (same_binding captured.provider_binding);
  let memo = Checkpoint.create_encoding_memo () in
  let pieces, _ = Checkpoint.to_pieces_with_encoding_memo memo cp in
  let memo_restored = Checkpoint.of_string (String.concat "" pieces) |> Result.get_ok in
  Alcotest.(check bool) "piece encoder retains binding" true (same_binding memo_restored.provider_binding);
  let missing = match json with `Assoc fields -> `Assoc(List.remove_assoc "provider_binding" fields) | value -> value in
  Alcotest.(check bool) "missing binding rejected" true (Result.is_error(Checkpoint.of_json missing));
  let malformed = replace_json_field "provider_binding" (`Assoc []) json in
  Alcotest.(check bool) "malformed binding rejected" true (Result.is_error(Checkpoint.of_json malformed));
  let duplicate = match json with `Assoc fields -> `Assoc(("provider_binding",`Null)::fields) | value -> value in
  Alcotest.(check bool) "duplicate binding rejected" true (Result.is_error(Checkpoint.of_json duplicate));
  let old = replace_json_field "version" (`Int 14) json in
  Alcotest.(check bool) "unbound older schema is rejected" true (Result.is_error(Checkpoint.of_json old));
  let unbound = Checkpoint.of_json (replace_json_field "provider_binding" `Null json) |> Result.get_ok in
  Alcotest.(check bool) "explicit unrecorded binding is preserved" true (unbound.provider_binding=None);
  let binding_json = Yojson.Safe.Util.member "provider_binding" json in
  let duplicated_contract = match binding_json with
    | `Assoc fields -> `Assoc(List.map(fun(key,value) ->
      if key="replay_contract" then key,(match value with
        | `Assoc ((name,value)::_ as entries) -> `Assoc((name,value)::entries)
        | value -> value) else key,value) fields)
    | value -> value in
  Alcotest.(check bool) "ambiguous replay contract rejected" true
    (Result.is_error(Checkpoint.of_json (replace_json_field "provider_binding" duplicated_contract json)));
  Alcotest.(check (list string)) "no URL or credential fields"
    ["canonical_model_id";"provider_instance_id";"provider_kind";"replay_contract"]
    (Yojson.Safe.Util.keys binding_json |> List.sort String.compare)
;;

let test_schema_carriers_survive_checkpoint () =
  let domain = `Assoc [ "type", `String "object"; "name", `String "annotation"
                      ; "schema", `Assoc [ "type", `String "string" ] ] in
  let named = Types.Named_schema
    { name = "answer"; schema = domain; strict = Some true; description = Some "Answer" }
  in
  List.iter (fun schema ->
    let response_format = Types.JsonSchema schema in
    let checkpoint = { (make_checkpoint ()) with response_format } in
    let restored = Checkpoint.of_string (Checkpoint.to_string checkpoint) |> Result.get_ok in
    check_response_format "checkpoint preserves raw/named authority"
      response_format restored.response_format;
    let ambiguous = `Assoc [ "type", `String "json_schema"
                          ; "schema", Types.json_schema_to_json schema ] in
    let saved = Checkpoint.to_json checkpoint
      |> replace_json_field "response_format" ambiguous in
    Alcotest.(check bool) "ambiguous saved schema is refused before resume" true
      (Result.is_error (Checkpoint.of_json saved)))
    [ Types.Raw_schema domain; named ]
;;

let () =
  let open Alcotest in
  run
    "Checkpoint"
    [ "provider_binding", [Alcotest.test_case "actual producer roundtrip without reasoning" `Quick test_provider_binding_persistence]
    ; ( "message origins", [test_case "full and strict message origins" `Quick
            test_typed_message_origins_survive_full_checkpoint] )
    ; ( "media replay"
      , [ test_case "image carriers remain canonical" `Quick
            test_image_carriers_remain_canonical
        ; test_case "tool PNG reaches provider after checkpoint" `Quick
            test_tool_image_survives_dispatch_and_checkpoint
        ; test_case "tool reference survives checkpoint" `Quick
            test_tool_reference_survives_checkpoint ] )
    ; ( "v19 contract"
      , [ test_case "a failure deep in nested lists names its element" `Quick
            test_a_failure_deep_in_nested_lists_names_its_element
        ; test_case "a bad leaf under nested tool results fails once with its path" `Quick
            test_a_bad_leaf_under_nested_tool_results_fails_once_with_its_path ] )
    ; ( "version"
      , [ test_case "checkpoint_version is 19" `Quick (fun () ->
            check int "version" 19 Checkpoint.checkpoint_version)
        ; test_case "version field in to_json" `Quick (fun () ->
            let cp = make_checkpoint () in
            let json = Checkpoint.to_json cp in
            let v = Yojson.Safe.Util.(json |> member "version" |> to_int) in
            check int "version" 19 v)
        ; test_case "wrong version returns Error" `Quick (fun () ->
            let cp = make_checkpoint () in
            let json = Checkpoint.to_json cp in
            let bad =
              match json with
              | `Assoc pairs ->
                `Assoc
                  (List.map
                     (fun (k, v) -> if k = "version" then k, `Int 999 else k, v)
                     pairs)
              | other -> other
            in
            check bool "is error" true (Result.is_error (Checkpoint.of_json bad)))
        ; test_case "a v18 checkpoint is refused" `Quick test_a_v18_checkpoint_is_refused
        ; test_case "a v19 checkpoint with mcp_sessions is refused" `Quick
            test_a_v19_checkpoint_with_mcp_sessions_is_refused
        ; test_case "a base64 media source is refused" `Quick
            test_a_base64_media_source_is_refused
        ; test_case "a ToolResult outside a tool message is refused" `Quick
            test_a_tool_result_outside_a_tool_message_is_refused
        ; test_case "to_json_result rejects a malformed public checkpoint" `Quick (fun () ->
            let malformed =
              { (make_checkpoint ()) with version = Checkpoint.checkpoint_version - 1 }
            in
            match Checkpoint.to_json_result malformed with
            | Error (Error.Serialization _) -> ()
            | Error error -> fail ("unexpected error: " ^ Error.to_string error)
            | Ok _ -> fail "invalid current checkpoint was serialized")
        ; test_case "to_json_result Ok is serializable and decodable" `Quick (fun () ->
            check_checkpoint_json_contract (make_checkpoint ()))
        ; test_case "document and memo preserve compact Yojson bytes" `Quick
            test_checkpoint_preserves_yojson_bytes
        ; test_case "the encoding memo writes the bytes of to_string" `Quick
            test_encoding_memo_writes_to_string_bytes
        ; test_case "a second save does not allocate the document again" `Quick
            test_a_second_save_does_not_allocate_the_document_again
        ; test_case "the written checkpoint is what a load of the bytes gives" `Quick
            test_the_written_checkpoint_is_what_a_load_of_the_bytes_gives
        ; test_case "the written checkpoint owns its context" `Quick
            test_the_written_checkpoint_owns_its_context
        ; test_case "a save from the written checkpoint reuses its encodings" `Quick
            test_a_save_from_the_written_checkpoint_reuses_its_encodings
        ; test_case "a read checkpoint saves without encoding its messages" `Quick
            test_a_read_checkpoint_saves_without_encoding_its_messages
        ; test_case "an unretained ToolResult.json does not refuse the memo save" `Quick
            test_unretained_tool_result_json_does_not_refuse_the_memo_save
        ; test_case "a read message a save would refuse is not held" `Quick
            test_a_read_message_a_save_would_refuse_is_not_held
        ; test_case "a read message the encoder writes differently is not held" `Quick
            test_a_read_message_the_encoder_writes_differently_is_not_held
        ; test_case "a read message the encoder rewrites is not held" `Quick
            test_a_read_message_the_encoder_rewrites_is_not_held
        ; test_case "drop_unencodable_json is None for an encodable checkpoint" `Quick (fun () ->
            match Checkpoint.drop_unencodable_json (make_checkpoint ()) with
            | None -> ()
            | Some _ -> Alcotest.fail "an encodable checkpoint has nothing to drop")
        ; test_case "drop_unencodable_json drops a duplicate-key ToolUse input" `Quick (fun () ->
            let poisoned =
              make_checkpoint
                ~messages:
                  [ message
                      Types.Assistant
                      (Types.ToolUse
                         { id = "call-1"
                         ; name = "read"
                         ; input = `Assoc [ ("k", `Int 1); ("k", `Int 2) ]
                         })
                  ]
                ()
            in
            check_checkpoint_rejected "duplicate-key ToolUse input" poisoned;
            match Checkpoint.drop_unencodable_json poisoned with
            | None -> Alcotest.fail "a duplicate-key payload is droppable"
            | Some recovered -> check_checkpoint_json_contract recovered)
        ; test_case "drop_unencodable_json is None when only ToolResult.json is unencodable" `Quick (fun () ->
            (* The wire does not write the field, so the checkpoint encodes and
               there is nothing to recover. *)
            let checkpoint =
              make_checkpoint
                ~messages:
                  [ message
                      Types.Tool
                      (Types.ToolResult
                         { tool_use_id = "call-1"
                         ; content = "result"
                         ; outcome = Tool_succeeded
                         ; json = Some (`Assoc [ ("k", `Int 1); ("k", `Int 2) ])
                         ; content_blocks = None
                         })
                  ]
                ()
            in
            check_checkpoint_json_contract checkpoint;
            match Checkpoint.drop_unencodable_json checkpoint with
            | None -> ()
            | Some _ -> Alcotest.fail "an encodable checkpoint has nothing to drop")
        ; test_case "drop_unencodable_json is None for a non-payload refusal" `Quick (fun () ->
            (* An identifier violation is not a json payload problem: there is
               nothing to drop, so recovery must not offer a copy and the
               caller keeps the original refusal. *)
            let malformed =
              make_checkpoint
                ~messages:
                  [ message
                      Types.Assistant
                      (Types.ToolUse { id = ""; name = "read"; input = `Assoc [] })
                  ]
                ()
            in
            check_checkpoint_rejected "empty ToolUse.id" malformed;
            match Checkpoint.drop_unencodable_json malformed with
            | None -> ()
            | Some _ -> Alcotest.fail "a shape refusal has no droppable payload")
        ; test_case "nested wire refusals retain precedence" `Quick test_nested_wire_errors
        ; test_case "blank tool identifiers are rejected" `Quick (fun () ->
            let tool_use id name =
              make_checkpoint
                ~messages:
                  [ message
                      Types.Assistant
                      (Types.ToolUse { id; name; input = `Assoc [] })
                  ]
                ()
            in
            let tool_result tool_use_id =
              make_checkpoint
                ~messages:
                  [ message
                      Types.Tool
                      (Types.ToolResult
                         { tool_use_id
                         ; content = "result"
                         ; outcome = Tool_succeeded
                         ; json = None
                         ; content_blocks = None
                         })
                  ]
                ()
            in
            check_checkpoint_rejected "empty ToolUse.id" (tool_use "" "read");
            check_checkpoint_rejected "empty ToolUse.name" (tool_use "call-1" "");
            check_checkpoint_rejected "blank ToolUse.id" (tool_use " \t" "read");
            check_checkpoint_rejected "blank ToolUse.name" (tool_use "call-1" " \n");
            check_checkpoint_rejected "empty ToolResult.tool_use_id" (tool_result "");
            check_checkpoint_rejected "blank ToolResult.tool_use_id" (tool_result "\n "))
        ; test_case "non-finite JSON is rejected at every public path" `Quick (fun () ->
            let cases value =
              let metadata =
                make_checkpoint
                  ~messages:
                    [ message
                        ~metadata:
                          [ "trace", `Assoc [ "nested", `List [ `Float value ] ] ]
                        Types.Assistant
                        (Types.Text "answer")
                    ]
                  ()
              in
              let tool_input =
                make_checkpoint
                  ~messages:
                    [ message
                        Types.Assistant
                        (Types.ToolUse
                           { id = "call-1"
                           ; name = "read"
                           ; input = `Assoc [ "nested", `List [ `Float value ] ]
                           })
                    ]
                  ()
              in
              let context = Context.create_sync () in
              Context.set context "nested" (`Assoc [ "value", `Float value ]);
              let input_schema =
                `Assoc
                  [ "type", `String "object"
                  ; ( "properties"
                    , `Assoc
                        [ ( "count"
                          , `Assoc
                              [ "type", `String "number"; "default", `Float value ] )
                        ] )
                  ]
              in
              let tool_schema =
                match
                  Types.tool_schema_of_input_schema
                    ~name:"count"
                    ~description:"Count"
                    ~input_schema
                    ()
                with
                | Ok schema -> schema
                | Error detail -> fail ("test schema construction failed: " ^ detail)
              in
              [ "created_at", { (make_checkpoint ()) with created_at = value }
              ; ( "estimated_cost_usd"
                , { (make_checkpoint ()) with
                    usage = { Types.empty_usage with estimated_cost_usd = value }
                  } )
              ; "temperature", { (make_checkpoint ()) with temperature = Some value }
              ; "top_p", { (make_checkpoint ()) with top_p = Some value }
              ; "min_p", { (make_checkpoint ()) with min_p = Some value }
              ; "message metadata", metadata
              ; "ToolUse.input", tool_input
              ; "Context value", make_checkpoint ~context ()
              ; ( "working_context"
                , { (make_checkpoint ()) with
                    working_context = Some (`Assoc [ "nested", `Float value ])
                  } )
              ; ( "response schema"
                , { (make_checkpoint ()) with
                    response_format =
                      Types.JsonSchema (Types.Raw_schema (`Assoc [ "nested", `Float value ]))
                  } )
              ; "tool input schema", make_checkpoint ~tools:[ tool_schema ] ()
              ]
            in
            [ "NaN", Float.nan
            ; "+infinity", Float.infinity
            ; "-infinity", Float.neg_infinity
            ]
            |> List.iter (fun (number, value) ->
              cases value
              |> List.iter (fun (path, checkpoint) ->
                check_checkpoint_rejected (number ^ " in " ^ path) checkpoint)))
        ; test_case "nested duplicate JSON is rejected at every public path" `Quick (fun () ->
            let duplicate = `Assoc [ "same", `Int 1; "same", `Int 2 ] in
            let metadata =
              make_checkpoint
                ~messages:
                  [ message
                      ~metadata:[ "trace", `Assoc [ "nested", duplicate ] ]
                      Types.Assistant
                      (Types.Text "answer")
                  ]
                ()
            in
            let tool_input =
              make_checkpoint
                ~messages:
                  [ message
                      Types.Assistant
                      (Types.ToolUse
                         { id = "call-1"
                         ; name = "read"
                         ; input = `Assoc [ "nested", duplicate ]
                         })
                  ]
                ()
            in
            let context = Context.create_sync () in
            Context.set context "value" (`Assoc [ "nested", duplicate ]);
            let reasoning_details =
              make_checkpoint
                ~messages:
                  [ message
                      Types.Assistant
                      (Types.ReasoningDetails
                         { reasoning_content = None
                         ; details =
                             [ { Types.raw = `Assoc [ "nested", duplicate ]; text = None } ]
                         })
                  ]
                ()
            in
            let cases =
              [ "message metadata", metadata
              ; "ToolUse.input", tool_input
              ; "Context value", make_checkpoint ~context ()
              ; ( "working_context"
                , { (make_checkpoint ()) with
                    working_context = Some (`Assoc [ "nested", duplicate ])
                  } )
              ; ( "response schema"
                , { (make_checkpoint ()) with
                    response_format =
                      Types.JsonSchema (Types.Raw_schema (`Assoc [ "nested", duplicate ]))
                  } )
              ; "ReasoningDetails.raw", reasoning_details
              ]
            in
            List.iter
              (fun (path, checkpoint) -> check_checkpoint_rejected path checkpoint)
              cases;
            match Checkpoint.to_json tool_input with
            | _ -> fail "throwing serializer accepted a duplicate public JSON value"
            | exception Invalid_argument message ->
              check
                bool
                "throwing API keeps Invalid_argument"
                true
                (String.starts_with ~prefix:"Checkpoint.to_json:" message))
        ; test_case "an unretained ToolResult.json does not refuse the save" `Quick (fun () ->
            (* [ToolResult.json] is the parse of [content]. The wire writes
               [content] and never the parse, so a duplicate key or a
               non-finite number in it must not refuse the checkpoint. *)
            let duplicate = `Assoc [ "same", `Int 1; "same", `Int 2 ] in
            [ "duplicate key", `Assoc [ "nested", duplicate ]
            ; "NaN", `Assoc [ "nested", `List [ `Float Float.nan ] ]
            ; "+infinity", `Assoc [ "nested", `List [ `Float Float.infinity ] ]
            ]
            |> List.iter (fun (label, json) ->
              let checkpoint =
                make_checkpoint
                  ~messages:
                    [ message
                        Types.Tool
                        (Types.ToolResult
                           { tool_use_id = "call-1"
                           ; content = "result"
                           ; outcome = Tool_succeeded
                           ; json = Some json
                           ; content_blocks = None
                           })
                    ]
                  ()
              in
              match Checkpoint.to_json_result checkpoint with
              | Error error ->
                fail (label ^ ": the unretained json refused the save: " ^ Error.to_string error)
              | Ok encoded ->
                (match Checkpoint.of_json encoded with
                 | Ok
                     { Checkpoint.messages =
                         [ { Types.content =
                               [ Types.ToolResult { content = "result"; json = None; _ } ]
                           ; _
                           }
                         ]
                     ; _
                     } -> ()
                 | Ok _ -> fail (label ^ ": the restored ToolResult is not content with json = None")
                 | Error error ->
                   fail (label ^ ": the saved checkpoint does not decode: " ^ Error.to_string error))))
        ; test_case "old version 4 is rejected" `Quick (fun () ->
            match Checkpoint.of_json (`Assoc [ "version", `Int 4 ]) with
            | Error (Error.Serialization (Error.VersionMismatch { got = 4; _ })) -> ()
            | Error error -> fail ("unexpected error: " ^ Error.to_string error)
            | Ok _ -> fail "checkpoint v4 must be rejected")
        ; test_case "released v5 is rejected" `Quick (fun () ->
            let json =
              match Checkpoint.to_json (make_checkpoint ()) with
              | `Assoc fields ->
                `Assoc (("version", `Int 5) :: List.remove_assoc "version" fields)
              | _ -> fail "current checkpoint serializer must return an object"
            in
            match Checkpoint.of_json json with
            | Error (Error.Serialization (Error.VersionMismatch { got = 5; _ })) -> ()
            | Error error -> fail ("unexpected error: " ^ Error.to_string error)
            | Ok _ -> fail "checkpoint v5 must be rejected")
        ; test_case "released v6 is rejected" `Quick (fun () ->
            let json =
              match Checkpoint.to_json (make_checkpoint ()) with
              | `Assoc fields ->
                `Assoc (("version", `Int 6) :: List.remove_assoc "version" fields)
              | _ -> fail "current checkpoint serializer must return an object"
            in
            match Checkpoint.of_json json with
            | Error (Error.Serialization (Error.VersionMismatch { got = 6; _ })) -> ()
            | Error error -> fail ("unexpected error: " ^ Error.to_string error)
            | Ok _ -> fail "checkpoint v6 must be rejected")
        ; test_case "version 7 is rejected" `Quick (fun () ->
            match Checkpoint.of_json (`Assoc [ "version", `Int 7 ]) with
            | Error (Error.Serialization (Error.VersionMismatch { got = 7; _ })) -> ()
            | Error error -> fail ("unexpected error: " ^ Error.to_string error)
            | Ok _ -> fail "checkpoint v7 must be rejected")
        ; test_case "released v8 is rejected" `Quick (fun () ->
            let json =
              match Checkpoint.to_json (make_checkpoint ()) with
              | `Assoc fields ->
                `Assoc (("version", `Int 8) :: List.remove_assoc "version" fields)
              | _ -> fail "current checkpoint serializer must return an object"
            in
            match Checkpoint.of_json json with
            | Error (Error.Serialization (Error.VersionMismatch { got = 8; _ })) -> ()
            | Error error -> fail ("unexpected error: " ^ Error.to_string error)
            | Ok _ -> fail "checkpoint v8 must be rejected")
        ; test_case "released v9 is rejected" `Quick (fun () ->
            let json =
              match Checkpoint.to_json (make_checkpoint ()) with
              | `Assoc fields ->
                `Assoc (("version", `Int 9) :: List.remove_assoc "version" fields)
              | _ -> fail "current checkpoint serializer must return an object"
            in
            match Checkpoint.of_json json with
            | Error (Error.Serialization (Error.VersionMismatch { got = 9; _ })) -> ()
            | Error error -> fail ("unexpected error: " ^ Error.to_string error)
            | Ok _ -> fail "checkpoint v9 must be rejected")
        ; test_case "missing version is rejected explicitly" `Quick (fun () ->
            match Checkpoint.of_json (`Assoc []) with
            | Error (Error.Serialization (Error.JsonParseError { detail })) ->
              check string "missing detail" "Checkpoint is missing version" detail
            | Error error -> fail ("unexpected error: " ^ Error.to_string error)
            | Ok _ -> fail "checkpoint without version must be rejected")
        ; test_case "non-integer version is rejected explicitly" `Quick (fun () ->
            match Checkpoint.of_json (`Assoc [ "version", `String "6" ]) with
            | Error (Error.Serialization (Error.JsonParseError { detail })) ->
              check string "type detail" "Checkpoint version must be an integer" detail
            | Error error -> fail ("unexpected error: " ^ Error.to_string error)
            | Ok _ -> fail "string checkpoint version must be rejected")
        ; test_case "duplicate version is rejected explicitly" `Quick (fun () ->
            let ambiguous = `Assoc [ "version", `Int 6; "version", `Int 6 ] in
            match Checkpoint.of_json ambiguous with
            | Error (Error.Serialization (Error.JsonParseError { detail })) ->
              check string "duplicate detail" "Checkpoint duplicates field version" detail
            | Error error -> fail ("unexpected error: " ^ Error.to_string error)
            | Ok _ -> fail "duplicate v6 version must be rejected")
        ] )
    ; ( "roundtrip_basic"
      , [ test_case "raw/named schema authority" `Quick test_schema_carriers_survive_checkpoint
        ; test_case "empty checkpoint roundtrip" `Quick (fun () ->
            let cp = make_checkpoint () in
            let json = Checkpoint.to_json cp in
            let cp2 = Result.get_ok (Checkpoint.of_json json) in
            check string "session_id" cp.session_id cp2.session_id;
            check string "agent_name" cp.agent_name cp2.agent_name;
            check int "turn_count" cp.turn_count cp2.turn_count)
        ; test_case "to_string / of_string roundtrip" `Quick (fun () ->
            let cp = make_checkpoint ~session_id:"s1" ~turn_count:5 () in
            let s = Checkpoint.to_string cp in
            let cp2 = Result.get_ok (Checkpoint.of_string s) in
            check string "session_id" "s1" cp2.session_id;
            check int "turn_count" 5 cp2.turn_count)
        ; test_case "system_prompt None roundtrip" `Quick (fun () ->
            let cp = make_checkpoint ~system_prompt:None () in
            let cp2 = Result.get_ok (Checkpoint.of_json (Checkpoint.to_json cp)) in
            check (option string) "system_prompt" None cp2.system_prompt)
        ; test_case "system_prompt Some roundtrip" `Quick (fun () ->
            let cp = make_checkpoint ~system_prompt:(Some "Be concise.") () in
            let cp2 = Result.get_ok (Checkpoint.of_json (Checkpoint.to_json cp)) in
            check (option string) "system_prompt" (Some "Be concise.") cp2.system_prompt)
        ; test_case "reasoning effort exact roundtrip" `Quick (fun () ->
            let cp =
              make_checkpoint
                ~reasoning_effort:(Some Llm_provider.Reasoning_effort.Max)
                ()
            in
            let json = Checkpoint.to_json cp in
            check
              string
              "wire value"
              "max"
              Yojson.Safe.Util.(json |> member "reasoning_effort" |> to_string);
            let cp2 = Result.get_ok (Checkpoint.of_json json) in
            check
              (option string)
              "typed value"
              (Some "max")
              (Option.map Llm_provider.Reasoning_effort.to_string cp2.reasoning_effort))
        ; test_case "context roundtrip" `Quick (fun () ->
            let ctx = Context.create_sync () in
            Context.set_scoped ctx Context.Session "trace_id" (`String "abc");
            Context.set_scoped ctx Context.User "theme" (`String "dark");
            let cp = make_checkpoint ~context:ctx () in
            let cp2 = Result.get_ok (Checkpoint.of_json (Checkpoint.to_json cp)) in
            check
              bool
              "session state restored"
              true
              (Context.get_scoped cp2.context Context.Session "trace_id"
               = Some (`String "abc"));
            check
              bool
              "user state restored"
              true
              (Context.get_scoped cp2.context Context.User "theme" = Some (`String "dark")))
        ] )
    ; ( "messages"
      , [ test_case "Text message roundtrip" `Quick (fun () ->
            let msgs =
              [ { origin = Llm_provider.Types.Conversation;  Types.role = Types.User
                ; content = [ Types.Text "Hello" ]
                ; name = None
                ; tool_call_id = None
                ; metadata = []
                }
              ; { origin = Llm_provider.Types.Conversation;  Types.role = Types.Assistant
                ; content = [ Types.Text "Hi there" ]
                ; name = None
                ; tool_call_id = None
                ; metadata = []
                }
              ]
            in
            let cp = make_checkpoint ~messages:msgs () in
            let cp2 = Result.get_ok (Checkpoint.of_json (Checkpoint.to_json cp)) in
            check int "message count" 2 (List.length cp2.messages);
            let first = List.hd cp2.messages in
            check bool "user role" true (first.role = Types.User);
            match List.hd first.content with
            | Types.Text t -> check string "text" "Hello" t
            | _ -> fail "expected Text")
        ; test_case "ToolUse message roundtrip" `Quick (fun () ->
            let msgs =
              [ { origin = Llm_provider.Types.Conversation;  Types.role = Types.Assistant
                ; content =
                    [ Types.ToolUse
                        { id = "id1"
                        ; name = "get_weather"
                        ; input = `Assoc [ "city", `String "Seoul" ]
                        }
                    ]
                ; name = None
                ; tool_call_id = None
                ; metadata = []
                }
              ]
            in
            let cp = make_checkpoint ~messages:msgs () in
            let cp2 = Result.get_ok (Checkpoint.of_json (Checkpoint.to_json cp)) in
            match (List.hd cp2.messages).content with
            | [ Types.ToolUse { id; name; _ } ] ->
              check string "id" "id1" id;
              check string "name" "get_weather" name
            | _ -> fail "expected ToolUse")
        ; test_case "ToolResult message roundtrip" `Quick (fun () ->
            let msgs =
              [ { origin = Llm_provider.Types.Conversation;  Types.role = Types.Tool
                ; content =
                    [ Types.ToolResult
                        { tool_use_id = "id1"
                        ; content = "Sunny 22C"
                        ; outcome = Tool_succeeded
                        ; json = None
                        ; content_blocks = None
                        }
                    ]
                ; name = None
                ; tool_call_id = None
                ; metadata = []
                }
              ]
            in
            let cp = make_checkpoint ~messages:msgs () in
            let cp2 = Result.get_ok (Checkpoint.of_json (Checkpoint.to_json cp)) in
            check bool "tool role" true ((List.hd cp2.messages).role = Types.Tool);
            match (List.hd cp2.messages).content with
            | [ Types.ToolResult { tool_use_id; content; outcome; _ } ] ->
              check string "id" "id1" tool_use_id;
              check string "content" "Sunny 22C" content;
              check bool "is_error" false (Types.tool_result_outcome_is_error outcome)
            | _ -> fail "expected ToolResult")
        ; test_case "ToolResult with JSON content decodes with json None" `Quick (fun () ->
            let msgs =
              [ { origin = Llm_provider.Types.Conversation;  Types.role = Types.Tool
                ; content =
                    [ Types.ToolResult
                        { tool_use_id = "id-json"
                        ; content = {|{"status":"ok","items":[1,2,3]}|}
                        ; outcome = Tool_succeeded
                        ; json = None
                        ; content_blocks = None
                        }
                    ]
                ; name = None
                ; tool_call_id = None
                ; metadata = []
                }
              ]
            in
            let cp = make_checkpoint ~messages:msgs () in
            let cp2 = Result.get_ok (Checkpoint.of_json (Checkpoint.to_json cp)) in
            match (List.hd cp2.messages).content with
            | [ Types.ToolResult { tool_use_id; content; outcome; json; _ } ] ->
              check string "id" "id-json" tool_use_id;
              check string "content" {|{"status":"ok","items":[1,2,3]}|} content;
              check bool "json is None" true (json = None);
              check bool "is_error" false (Types.tool_result_outcome_is_error outcome)
            | _ -> fail "expected ToolResult")
        ; test_case "nested ToolResult provenance roundtrip" `Quick (fun () ->
            let nested_failure =
              Types.ToolResult
                { tool_use_id = "nested-failure"
                ; content = "legacy failure without attribution"
                ; outcome =
                    Tool_failed
                      { failure_kind = Types.Unattributed_tool_error; error_class = None }
                ; json = None
                ; content_blocks = None
                }
            in
            let outer_result =
              Types.ToolResult
                { tool_use_id = "outer-result"
                ; content = "nested result"
                ; outcome = Tool_succeeded
                ; json = None
                ; content_blocks = Some [ nested_failure ]
                }
            in
            let messages =
              [ { origin = Llm_provider.Types.Conversation;  Types.role = Types.Tool
                ; content = [ outer_result ]
                ; name = None
                ; tool_call_id = None
                ; metadata = []
                }
              ]
            in
            let restored =
              make_checkpoint ~messages ()
              |> Checkpoint.to_json
              |> Checkpoint.of_json
              |> Result.get_ok
            in
            match (List.hd restored.messages).content with
            | [ Types.ToolResult
                  { content_blocks =
                      Some
                        [ Types.ToolResult
                            { outcome =
                                Tool_failed
                                  { failure_kind = Types.Unattributed_tool_error
                                  ; error_class = None
                                  }
                            ; _
                            }
                        ]
                  ; _
                  }
              ] -> ()
            | _ -> fail "nested ToolResult provenance was not preserved")
        ; test_case
            "typed failed ToolResult survives execution projection and checkpoint"
            `Quick
            (fun () ->
               let execution_result : Agent_tools.tool_execution_result =
                 { invocation = invocation "failed-1"
                 ; tool_name = "Execute"
                 ; input = `Assoc [ "cwd", `String "/missing" ]
                 ; content = "working directory is unavailable"
                 ; content_blocks = None
                 ; outcome =
                     Tool_failed
                       { failure_kind = Agent_tools.Validation_error
                       ; error_class = Some Types.Deterministic
                       }
                 }
               in
               let media_store = Agent_core.History.Memory_store.create () in
               let content = Agent_turn.make_tool_results ~media_store [ execution_result ] |> Result.get_ok in
               let block = List.hd content in
               let wire_json =
                 Agent_core.History.to_wire_block media_store block
                 |> Result.get_ok
                 |> Llm_provider.Api_common.content_block_to_json
               in
               let open Yojson.Safe.Util in
               check
                 bool
                 "provider wire omits failure_kind"
                 true
                 (wire_json |> member "failure_kind" = `Null);
               check
                 bool
                 "provider wire omits error_class"
                 true
                 (wire_json |> member "error_class" = `Null);
               let messages =
                 [ { origin = Llm_provider.Types.Conversation;  Types.role = Types.Tool
                   ; content
                   ; name = None
                   ; tool_call_id = Some "failed-1"
                   ; metadata = []
                   }
                 ]
               in
               let checkpoint = make_checkpoint ~messages () in
               let checkpoint_json = Checkpoint.to_json checkpoint in
               let stored_block =
                 checkpoint_json
                 |> member "messages"
                 |> index 0
                 |> member "content"
                 |> index 0
               in
               check
                 bool
                 "checkpoint stores failure_kind"
                 true
                 (stored_block |> member "failure_kind" <> `Null);
               check
                 bool
                 "checkpoint stores error_class"
                 true
                 (stored_block |> member "error_class" <> `Null);
               let restored = Result.get_ok (Checkpoint.of_json checkpoint_json) in
               match (List.hd restored.messages).content with
               | [ Types.ToolResult
                     { outcome =
                         Tool_failed
                           { failure_kind = Types.Validation_error
                           ; error_class = Some Types.Deterministic
                           }
                     ; _
                     }
                 ] -> ()
               | _ -> fail "expected typed ToolResult")
        ; test_case "failed ToolResult without provenance is rejected" `Quick (fun () ->
            let checkpoint_json =
              checkpoint_json_with_tool_result reported_tool_failure
            in
            check
              bool
              "rejected"
              true
              (Result.is_error (Checkpoint.of_json checkpoint_json)))
        ; test_case "success with failure provenance is rejected" `Quick (fun () ->
            let checkpoint_json =
              checkpoint_json_with_tool_result
                ~extra_fields:
                  [ ( "failure_kind"
                    , Types.tool_failure_kind_to_yojson Types.Validation_error )
                  ]
                Types.Tool_succeeded
            in
            check
              bool
              "rejected"
              true
              (Result.is_error (Checkpoint.of_json checkpoint_json)))
        ; test_case "error_class without failure_kind is rejected" `Quick (fun () ->
            let checkpoint_json =
              checkpoint_json_with_tool_result
                ~extra_fields:
                  [ "error_class", Types.tool_error_class_to_yojson Types.Deterministic ]
                reported_tool_failure
            in
            check
              bool
              "rejected"
              true
              (Result.is_error (Checkpoint.of_json checkpoint_json)))
        ; test_case "duplicate failure_kind is rejected" `Quick (fun () ->
            let checkpoint_json =
              checkpoint_json_with_tool_result
                ~extra_fields:
                  [ ( "failure_kind"
                    , Types.tool_failure_kind_to_yojson Types.Validation_error )
                  ; ( "failure_kind"
                    , Types.tool_failure_kind_to_yojson Types.Recoverable_tool_error )
                  ]
                reported_tool_failure
            in
            check
              bool
              "rejected"
              true
              (Result.is_error (Checkpoint.of_json checkpoint_json)))
        ; test_case "duplicate error_class is rejected" `Quick (fun () ->
            let checkpoint_json =
              checkpoint_json_with_tool_result
                ~extra_fields:
                  [ ( "failure_kind"
                    , Types.tool_failure_kind_to_yojson Types.Validation_error )
                  ; "error_class", Types.tool_error_class_to_yojson Types.Deterministic
                  ; "error_class", Types.tool_error_class_to_yojson Types.Transient
                  ]
                reported_tool_failure
            in
            check
              bool
              "rejected"
              true
              (Result.is_error (Checkpoint.of_json checkpoint_json)))
        ; test_case "empty messages roundtrip" `Quick (fun () ->
            let cp = make_checkpoint ~messages:[] () in
            let cp2 = Result.get_ok (Checkpoint.of_json (Checkpoint.to_json cp)) in
            check int "no messages" 0 (List.length cp2.messages))
        ; test_case "canonical tool turn content blocks" `Quick (fun () ->
            let msgs =
              [ { origin = Llm_provider.Types.Conversation;  Types.role = Types.Assistant
                ; content =
                    [ Types.Text "Let me check."
                    ; Types.ToolUse
                        { id = "t1"
                        ; name = "search"
                        ; input = `Assoc [ "q", `String "test" ]
                        }
                    ]
                ; name = None
                ; tool_call_id = None
                ; metadata = []
                }
              ; { origin = Llm_provider.Types.Conversation;  Types.role = Types.Tool
                ; content =
                    [ Types.ToolResult
                        { tool_use_id = "t1"
                        ; content = "found it"
                        ; outcome = Tool_succeeded
                        ; json = None
                        ; content_blocks = None
                        }
                    ]
                ; name = None
                ; tool_call_id = None
                ; metadata = []
                }
              ]
            in
            let cp = make_checkpoint ~messages:msgs () in
            let cp2 = Result.get_ok (Checkpoint.of_json (Checkpoint.to_json cp)) in
            check int "2 messages" 2 (List.length cp2.messages);
            let first = List.hd cp2.messages in
            check int "2 blocks in first" 2 (List.length first.content))
        ; test_case "user ToolResult is rejected" `Quick (fun () ->
            let messages =
              [ { origin = Llm_provider.Types.Conversation;  Types.role = Types.User
                ; content =
                    [ Types.ToolResult
                        { tool_use_id = "t1"
                        ; content = "invalid role/content pair"
                        ; outcome = Tool_succeeded
                        ; json = None
                        ; content_blocks = None
                        }
                    ]
                ; name = None
                ; tool_call_id = None
                ; metadata = []
                }
              ]
            in
            match Checkpoint.to_json (make_checkpoint ~messages ()) with
            | _ -> fail "invalid current checkpoint was serialized"
            | exception Invalid_argument message ->
              check
                bool
                "serializer rejects non-canonical role/content"
                true
                (String.starts_with ~prefix:"Checkpoint.to_json:" message))
        ; test_case "message metadata roundtrip" `Quick (fun () ->
            let replay_metadata =
              [ ( "replay.namespace"
                , `Assoc
                    [ "kind", `String "state_snapshot"
                    ; "version", `Int 1
                    ; "payload", `Assoc [ "goal", `String "ship" ]
                    ] )
              ]
            in
            let msgs =
              [ { origin = Llm_provider.Types.Conversation;  Types.role = Types.Assistant
                ; content = [ Types.Text "Visible reply" ]
                ; name = Some "agent_role_a"
                ; tool_call_id = Some "call_1"
                ; metadata = replay_metadata
                }
              ]
            in
            let cp = make_checkpoint ~messages:msgs () in
            let cp2 = Result.get_ok (Checkpoint.of_json (Checkpoint.to_json cp)) in
            match cp2.messages with
            | [ msg ] ->
              check (option string) "name" (Some "agent_role_a") msg.name;
              check (option string) "tool_call_id" (Some "call_1") msg.tool_call_id;
              check
                string
                "metadata preserved"
                (Yojson.Safe.to_string (`Assoc replay_metadata))
                (Yojson.Safe.to_string (`Assoc msg.metadata))
            | _ -> fail "expected one message")
        ] )
    ; ( "usage"
      , [ test_case "payload coverage required and consistent" `Quick
            test_usage_payload_coverage_contract
        ; test_case "usage roundtrip" `Quick (fun () ->
            let u : Types.usage_stats =
              { total_input_tokens = 1000
              ; total_output_tokens = 500
              ; total_cache_creation_input_tokens = 200
              ; total_cache_read_input_tokens = 100
              ; api_calls = 3
              ; missing_usage_responses = 0
              ; estimated_cost_usd = 0.0
              ; pricing_gap = None
              }
            in
            let cp = make_checkpoint ~usage:u () in
            let cp2 = Result.get_ok (Checkpoint.of_json (Checkpoint.to_json cp)) in
            check int "input" 1000 cp2.usage.total_input_tokens;
            check int "output" 500 cp2.usage.total_output_tokens;
            check int "cache_create" 200 cp2.usage.total_cache_creation_input_tokens;
            check int "cache_read" 100 cp2.usage.total_cache_read_input_tokens;
            check int "api_calls" 3 cp2.usage.api_calls)
        ; test_case "empty usage roundtrip" `Quick (fun () ->
            let cp = make_checkpoint ~usage:Types.empty_usage () in
            let cp2 = Result.get_ok (Checkpoint.of_json (Checkpoint.to_json cp)) in
            check int "input" 0 cp2.usage.total_input_tokens;
            check int "api_calls" 0 cp2.usage.api_calls)
        ; test_case "usage pricing gap roundtrip" `Quick (fun () ->
            let usage =
              { Types.empty_usage with
                estimated_cost_usd = 1.0
              ; pricing_gap = Some (Types.Pricing_unavailable "custom-model")
              }
            in
            let decoded =
              Checkpoint.usage_of_json (Checkpoint.usage_to_json usage) |> Result.get_ok
            in
            check (float 0.001) "known cost" 1.0 decoded.estimated_cost_usd;
            check bool "typed gap" true (decoded.pricing_gap = usage.pricing_gap))
        ; test_case "unknown usage field rejected" `Quick (fun () ->
            let json =
              match Checkpoint.usage_to_json Types.empty_usage with
              | `Assoc fields -> `Assoc (fields @ [ "extra", `String "x" ])
              | _ -> fail "usage_to_json must encode an object"
            in
            match Checkpoint.usage_of_json json with
            | Error (Error.Serialization (Error.JsonParseError { detail })) ->
              check
                string
                "schema mismatch detail"
                "Checkpoint v19 usage schema mismatch (missing=[], unknown=[extra], \
                 duplicate=[])"
                detail
            | Error _ -> fail "expected a JsonParseError"
            | Ok _ -> fail "unknown field must be rejected")
        ] )
    ; ( "tools"
      , [ test_case "tool_schema roundtrip" `Quick (fun () ->
            let cp = make_checkpoint ~tools:[ sample_tool_schema ] () in
            let cp2 = Result.get_ok (Checkpoint.of_json (Checkpoint.to_json cp)) in
            check int "1 tool" 1 (List.length cp2.tools);
            let t = List.hd cp2.tools in
            check string "name" "get_weather" t.name;
            check string "desc" "Get weather for a city" t.description;
            check int "2 params" 2 (List.length t.parameters);
            let p1 = List.hd t.parameters in
            check string "param name" "city" p1.name;
            check bool "required" true p1.required)
        ; test_case "authoritative schema is a v19 wire" `Quick (fun () ->
            let input_schema : Yojson.Safe.t =
              `Assoc
                [ "type", `String "object"
                ; "properties", `Assoc [ "city", `Assoc [ "type", `String "string" ] ]
                ]
            in
            let tool =
              match
                Types.tool_schema_of_input_schema
                  ~name:"weather"
                  ~description:"Weather"
                  ~input_schema
                  ()
              with
              | Ok schema -> schema
              | Error detail -> fail detail
            in
            let json = Checkpoint.to_json (make_checkpoint ~tools:[ tool ] ()) in
            let open Yojson.Safe.Util in
            check int "new wire version" 19 (json |> member "version" |> to_int);
            check
              string
              "authoritative schema persisted"
              (Yojson.Safe.to_string input_schema)
              (json
               |> member "tools"
               |> index 0
               |> member "input_schema"
               |> Yojson.Safe.to_string))
        ; test_case "empty tools roundtrip" `Quick (fun () ->
            let cp = make_checkpoint ~tools:[] () in
            let cp2 = Result.get_ok (Checkpoint.of_json (Checkpoint.to_json cp)) in
            check int "no tools" 0 (List.length cp2.tools))
        ; test_case "param_type variants" `Quick (fun () ->
            let params =
              List.map
                (fun (n, pt) ->
                   { Types.name = n; description = n; param_type = pt; required = true })
                [ "s", Types.String
                ; "i", Types.Integer
                ; "n", Types.Number
                ; "b", Types.Boolean
                ; "a", Types.Array
                ; "o", Types.Object
                ]
            in
            let tool : Types.tool_schema =
              Types.tool_schema_of_params
                ~name:"multi"
                ~description:"test"
                ~parameters:params
                ()
            in
            let cp = make_checkpoint ~tools:[ tool ] () in
            let cp2 = Result.get_ok (Checkpoint.of_json (Checkpoint.to_json cp)) in
            let t = List.hd cp2.tools in
            check int "6 params" 6 (List.length t.parameters))
        ] )
    ; ( "tool_choice"
      , [ test_case "Auto roundtrip" `Quick (fun () ->
            let cp = make_checkpoint ~tool_choice:(Some Types.Auto) () in
            let cp2 = Result.get_ok (Checkpoint.of_json (Checkpoint.to_json cp)) in
            check bool "auto" true (cp2.tool_choice = Some Types.Auto))
        ; test_case "Any roundtrip" `Quick (fun () ->
            let cp = make_checkpoint ~tool_choice:(Some Types.Any) () in
            let cp2 = Result.get_ok (Checkpoint.of_json (Checkpoint.to_json cp)) in
            check bool "any" true (cp2.tool_choice = Some Types.Any))
        ; test_case "Tool name roundtrip" `Quick (fun () ->
            let cp = make_checkpoint ~tool_choice:(Some (Types.Tool "search")) () in
            let cp2 = Result.get_ok (Checkpoint.of_json (Checkpoint.to_json cp)) in
            check bool "tool" true (cp2.tool_choice = Some (Types.Tool "search")))
        ; test_case "None roundtrip" `Quick (fun () ->
            let cp = make_checkpoint ~tool_choice:None () in
            let cp2 = Result.get_ok (Checkpoint.of_json (Checkpoint.to_json cp)) in
            check bool "none" true (cp2.tool_choice = None))
        ; test_case "None_ roundtrip" `Quick (fun () ->
            let cp = make_checkpoint ~tool_choice:(Some Types.None_) () in
            let cp2 = Result.get_ok (Checkpoint.of_json (Checkpoint.to_json cp)) in
            check bool "none_" true (cp2.tool_choice = Some Types.None_))
        ] )
    ; ( "model"
      , [ test_case "Opus model roundtrip" `Quick (fun () ->
            let cp = make_checkpoint ~model:"claude-opus-5-5" () in
            let cp2 = Result.get_ok (Checkpoint.of_json (Checkpoint.to_json cp)) in
            check string "model" "claude-opus-5-5" cp2.model)
        ; test_case "Custom model roundtrip" `Quick (fun () ->
            let cp = make_checkpoint ~model:"my-model-v1" () in
            let cp2 = Result.get_ok (Checkpoint.of_json (Checkpoint.to_json cp)) in
            check string "custom" "my-model-v1" cp2.model)
        ] )
    ; ( "helpers"
      , [ test_case "message_count" `Quick (fun () ->
            let msgs =
              [ { origin = Llm_provider.Types.Conversation;  Types.role = Types.User
                ; content = [ Types.Text "a" ]
                ; name = None
                ; tool_call_id = None
                ; metadata = []
                }
              ; { origin = Llm_provider.Types.Conversation;  Types.role = Types.Assistant
                ; content = [ Types.Text "b" ]
                ; name = None
                ; tool_call_id = None
                ; metadata = []
                }
              ; { origin = Llm_provider.Types.Conversation;  Types.role = Types.User
                ; content = [ Types.Text "c" ]
                ; name = None
                ; tool_call_id = None
                ; metadata = []
                }
              ]
            in
            let cp = make_checkpoint ~messages:msgs () in
            check int "count" 3 (Checkpoint.message_count cp))
        ; test_case "token_usage returns usage" `Quick (fun () ->
            let u : Types.usage_stats =
              { total_input_tokens = 42
              ; total_output_tokens = 10
              ; total_cache_creation_input_tokens = 0
              ; total_cache_read_input_tokens = 0
              ; api_calls = 1
              ; missing_usage_responses = 0
              ; estimated_cost_usd = 0.0
              ; pricing_gap = None
              }
            in
            let cp = make_checkpoint ~usage:u () in
            let result = Checkpoint.token_usage cp in
            check int "input" 42 result.total_input_tokens)
        ; test_case "Agent.checkpoint captures live state" `Quick (fun () ->
            Eio_main.run
            @@ fun env ->
            let net = Eio.Stdenv.net env in
            let config =
              { (Types.default_config ~model:"test-model") with
                name = "checkpoint-agent"
              ; tool_choice = Some Types.Auto
              }
            in
            let agent = Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~net ~config ~tools:[ sample_echo_tool ] () in
            Agent.set_state
              agent
              { (Agent.state agent) with
                messages =
                  [ { origin = Llm_provider.Types.Conversation;  Types.role = Types.User
                    ; content = [ Types.Text "hello" ]
                    ; name = None
                    ; tool_call_id = None
                    ; metadata = []
                    }
                  ; { origin = Llm_provider.Types.Conversation;  Types.role = Types.Assistant
                    ; content = [ Types.Text "hi" ]
                    ; name = None
                    ; tool_call_id = None
                    ; metadata = []
                    }
                  ]
              ; turn_count = 2
              ; usage =
                  { Types.total_input_tokens = 9
                  ; total_output_tokens = 4
                  ; total_cache_creation_input_tokens = 0
                  ; total_cache_read_input_tokens = 0
                  ; api_calls = 1
                  ; missing_usage_responses = 0
                  ; estimated_cost_usd = 0.0
                  ; pricing_gap = None
                  }
              };
            let cp = Agent.checkpoint ~session_id:"sess-1" agent in
            check string "session_id" "sess-1" cp.session_id;
            check string "agent_name" "checkpoint-agent" cp.agent_name;
            check int "turn_count" 2 cp.turn_count;
            check int "message_count" 2 (Checkpoint.message_count cp);
            check int "tool_count" 1 (List.length cp.tools);
            check
              (option string)
              "tool_choice auto"
              (Some "auto")
              (match cp.tool_choice with
               | Some Types.Auto -> Some "auto"
               | _ -> None))
        ; test_case "Agent.checkpoint preserves working_context sidecar" `Quick (fun () ->
            Eio_main.run
            @@ fun env ->
            let net = Eio.Stdenv.net env in
            let agent =
              Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~config:(Types.default_config ~model:"test-model") ~net ()
            in
            let sidecar =
              `Assoc
                [ "kind", `String "test_context_v1"
                ; "max_tokens", `Int 4096
                ; "generation", `Int 3
                ]
            in
            let cp =
              Agent.checkpoint ~session_id:"sess-sidecar" ~working_context:sidecar agent
            in
            Alcotest.(check bool)
              "sidecar preserved"
              true
              (match cp.working_context with
               | Some json -> json = sidecar
               | None -> false))
        ] )
    ; ( "build_resume"
      , [ test_case "roundtrip preserves fields" `Quick (fun () ->
            let ctx = Context.create_sync () in
            Context.set ctx "key" (`String "val");
            let cp =
              make_checkpoint
                ~agent_name:"resume-agent"
                ~model:"claude-opus-5-5"
                ~system_prompt:(Some "Be precise.")
                ~turn_count:3
                ~context:ctx
                ()
            in
            let { Agent_checkpoint.state; context = ctx2; _ } =
              (Agent_checkpoint.build_resume ~checkpoint:cp () |> Result.get_ok)
            in
            check string "agent_name" "resume-agent" state.config.name;
            check int "turn_count" 3 state.turn_count;
            check
              (option string)
              "system_prompt"
              (Some "Be precise.")
              state.config.system_prompt;
            check
              bool
              "context preserved"
              true
              (Context.get ctx2 "key" = Some (`String "val")))
        ; test_case "eio_context rehydrates checkpoint context backend" `Quick (fun () ->
            Eio_main.run
            @@ fun _env ->
            let ctx = Context.create_sync () in
            Context.set ctx "key" (`String "val");
            let cp = make_checkpoint ~context:ctx () in
            let { Agent_checkpoint.context = ctx2; _ } =
              (Agent_checkpoint.build_resume ~checkpoint:cp ~eio_context:true () |> Result.get_ok)
            in
            check_context_backend "rehydrated backend" Context.Eio_mutex ctx2;
            check
              bool
              "context preserved"
              true
              (Context.get ctx2 "key" = Some (`String "val")))
        ; test_case "override config takes precedence" `Quick (fun () ->
            let cp =
              make_checkpoint
                ~agent_name:"orig-agent"
                ~model:"claude-sonnet-5"
                ~enable_thinking:(Some true)
                ~preserve_thinking:(Some true)
                ~reasoning_effort:(Some Llm_provider.Reasoning_effort.High)
                ()
            in
            let override =
              { (Types.default_config ~model:"test-model") with
                name = "current-agent"
              ; system_prompt = Some "current runtime prompt"
              ; enable_thinking = Some false
              ; preserve_thinking = Some false
              ; reasoning_effort = Some Llm_provider.Reasoning_effort.Max
              }
            in
            let { Agent_checkpoint.state; _ } =
              (Agent_checkpoint.build_resume ~checkpoint:cp ~config:override () |> Result.get_ok)
            in
            check string "agent_name from caller" "current-agent" state.config.name;
            check string "model from caller" "test-model" state.config.model;
            check
              (option string)
              "system prompt from caller"
              (Some "current runtime prompt")
              state.config.system_prompt;
            check
              (option bool)
              "enable_thinking from override"
              (Some false)
              state.config.enable_thinking;
            check
              (option bool)
              "preserve_thinking from override"
              (Some false)
              state.config.preserve_thinking;
            check
              (option string)
              "reasoning_effort from override"
              (Some "max")
              (Option.map
                 Llm_provider.Reasoning_effort.to_string
                 state.config.reasoning_effort))
        ; test_case "caller config does not inherit checkpoint opinions" `Quick (fun () ->
            let cp =
              make_checkpoint
                ~enable_thinking:(Some true)
                ~preserve_thinking:(Some true)
                ~reasoning_effort:(Some Llm_provider.Reasoning_effort.High)
                ()
            in
            let override = Types.default_config ~model:"test-model" in
            let { Agent_checkpoint.state; _ } =
              (Agent_checkpoint.build_resume ~checkpoint:cp ~config:override () |> Result.get_ok)
            in
            check
              (option bool)
              "enable_thinking from caller"
              None
              state.config.enable_thinking;
            check
              (option bool)
              "preserve_thinking from caller"
              None
              state.config.preserve_thinking;
            check
              (option string)
              "reasoning_effort from caller"
              None
              (Option.map
                 Llm_provider.Reasoning_effort.to_string
                 state.config.reasoning_effort))
        ; test_case "override context replaces checkpoint context" `Quick (fun () ->
            let cp_ctx = Context.create_sync () in
            Context.set cp_ctx "old" (`String "old-val");
            let cp = make_checkpoint ~context:cp_ctx () in
            let new_ctx = Context.create_sync () in
            Context.set new_ctx "new" (`String "new-val");
            let { Agent_checkpoint.context = result_ctx; _ } =
              (Agent_checkpoint.build_resume ~checkpoint:cp ~context:new_ctx () |> Result.get_ok)
            in
            check
              bool
              "has new key"
              true
              (Context.get result_ctx "new" = Some (`String "new-val"));
            check bool "no old key" true (Context.get result_ctx "old" = None))
        ; test_case "build_checkpoint -> build_resume roundtrip" `Quick (fun () ->
            Eio_main.run
            @@ fun env ->
            let net = Eio.Stdenv.net env in
            let config =
              { (Types.default_config ~model:"test-model") with
                name = "roundtrip-agent"
              ; system_prompt = Some "Be brief."
              ; temperature = Some 0.5
              }
            in
            let agent = Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~net ~config () in
            Agent.set_state
              agent
              { (Agent.state agent) with
                messages =
                  [ { origin = Llm_provider.Types.Conversation;  Types.role = Types.User
                    ; content = [ Types.Text "test" ]
                    ; name = None
                    ; tool_call_id = None
                    ; metadata = []
                    }
                  ]
              ; turn_count = 7
              };
            let cp = Agent.checkpoint ~session_id:"rt-sess" agent in
            let { Agent_checkpoint.state; _ } =
              (Agent_checkpoint.build_resume ~checkpoint:cp () |> Result.get_ok)
            in
            check string "name" "roundtrip-agent" state.config.name;
            check int "turn_count" 7 state.turn_count;
            check
              (option string)
              "system_prompt"
              (Some "Be brief.")
              state.config.system_prompt;
            check int "messages" 1 (List.length state.messages))
        ; test_case
            "Agent.resume rehydrates JSON checkpoint context for Eio"
            `Quick
            (fun () ->
               Eio_main.run
               @@ fun env ->
               let net = Eio.Stdenv.net env in
               let ctx = Context.create_sync () in
               Context.set ctx "resume-key" (`String "resume-value");
               let cp = make_checkpoint ~context:ctx () in
               let decoded =
                 match Checkpoint.of_json (Checkpoint.to_json cp) with
                 | Ok cp -> cp
                 | Error err ->
                   Alcotest.fail
                     (Printf.sprintf
                        "checkpoint decode failed: %s"
                        (Agent_core.Error.to_string err))
               in
               let agent = (Agent.resume ~media_store:(Agent_core.History.Memory_store.create ()) ~net ~checkpoint:decoded () |> Result.get_ok) in
               let resumed_context = Agent.context agent in
               check_context_backend
                 "agent context backend"
                 Context.Eio_mutex
                 resumed_context;
               check
                 bool
                 "context value preserved"
                 true
                 (Context.get resumed_context "resume-key" = Some (`String "resume-value")))
        ] )
    ; ( "error_cases"
      , [ test_case "malformed JSON string" `Quick (fun () ->
            check
              bool
              "error"
              true
              (Result.is_error (Checkpoint.of_string "not json at all")))
        ; test_case "missing required field" `Quick (fun () ->
            let bad = `Assoc [ "version", `Int 1 ] in
            check bool "error" true (Result.is_error (Checkpoint.of_json bad)))
        ; test_case "wrong type for field" `Quick (fun () ->
            let cp = make_checkpoint () in
            let json = Checkpoint.to_json cp in
            let bad =
              match json with
              | `Assoc pairs ->
                `Assoc
                  (List.map
                     (fun (k, v) ->
                        if k = "turn_count" then k, `String "not_int" else k, v)
                     pairs)
              | other -> other
            in
            check bool "error" true (Result.is_error (Checkpoint.of_json bad)))
        ; test_case "empty JSON object" `Quick (fun () ->
            check bool "error" true (Result.is_error (Checkpoint.of_json (`Assoc []))))
        ; test_case "any string is valid model" `Quick (fun () ->
            let cp = make_checkpoint () in
            let json = Checkpoint.to_json cp in
            let custom =
              match json with
              | `Assoc pairs ->
                `Assoc
                  (List.map
                     (fun (k, v) ->
                        if k = "model" then k, `String "my-custom-model" else k, v)
                     pairs)
              | other -> other
            in
            check bool "ok" true (Result.is_ok (Checkpoint.of_json custom)))
        ; test_case "invalid role returns Error" `Quick (fun () ->
            let cp =
              make_checkpoint
                ~messages:
                  [ { origin = Llm_provider.Types.Conversation;  Types.role = Types.User
                    ; content = [ Types.Text "hello" ]
                    ; name = None
                    ; tool_call_id = None
                    ; metadata = []
                    }
                  ]
                ()
            in
            let json = Checkpoint.to_json cp in
            let bad =
              match json with
              | `Assoc pairs ->
                `Assoc
                  (List.map
                     (fun (k, v) ->
                        if k = "messages"
                        then (
                          match v with
                          | `List (`Assoc msg_fields :: rest) ->
                            let msg_fields =
                              List.map
                                (fun (mk, mv) ->
                                   if mk = "role" then mk, `String "bad_role" else mk, mv)
                                msg_fields
                            in
                            k, `List (`Assoc msg_fields :: rest)
                          | other -> k, other)
                        else k, v)
                     pairs)
              | other -> other
            in
            check bool "error" true (Result.is_error (Checkpoint.of_json bad)))
        ; test_case "invalid param_type returns Error" `Quick (fun () ->
            let cp = make_checkpoint ~tools:[ sample_tool_schema ] () in
            let json = Checkpoint.to_json cp in
            let bad =
              match json with
              | `Assoc pairs ->
                `Assoc
                  (List.map
                     (fun (k, v) ->
                        if k = "tools"
                        then (
                          match v with
                          | `List (`Assoc tool_fields :: rest_tools) ->
                            let tool_fields =
                              List.map
                                (fun (tk, tv) ->
                                   if tk = "parameters"
                                   then (
                                     match tv with
                                     | `List (`Assoc param_fields :: rest_params) ->
                                       let param_fields =
                                         List.map
                                           (fun (pk, pv) ->
                                              if pk = "param_type"
                                              then pk, `String "bad_type"
                                              else pk, pv)
                                           param_fields
                                       in
                                       tk, `List (`Assoc param_fields :: rest_params)
                                     | other -> tk, other)
                                   else tk, tv)
                                tool_fields
                            in
                            k, `List (`Assoc tool_fields :: rest_tools)
                          | other -> k, other)
                        else k, v)
                     pairs)
              | other -> other
            in
            check bool "error" true (Result.is_error (Checkpoint.of_json bad)))
        ; test_case "invalid tool_choice returns Error" `Quick (fun () ->
            let cp = make_checkpoint ~tool_choice:(Some Types.Auto) () in
            let json = Checkpoint.to_json cp in
            let bad =
              match json with
              | `Assoc pairs ->
                `Assoc
                  (List.map
                     (fun (k, v) ->
                        if k = "tool_choice"
                        then "tool_choice", `Assoc [ "type", `Int 3 ]
                        else k, v)
                     pairs)
              | other -> other
            in
            check bool "error" true (Result.is_error (Checkpoint.of_json bad)))
        ; test_case "unknown content block returns Error" `Quick (fun () ->
            let cp =
              make_checkpoint
                ~messages:
                  [ { origin = Llm_provider.Types.Conversation;  Types.role = Types.User
                    ; content = [ Types.Text "hello" ]
                    ; name = None
                    ; tool_call_id = None
                    ; metadata = []
                    }
                  ]
                ()
            in
            let json = Checkpoint.to_json cp in
            let bad =
              match json with
              | `Assoc pairs ->
                `Assoc
                  (List.map
                     (fun (k, v) ->
                        if k = "messages"
                        then (
                          match v with
                          | `List (`Assoc msg_fields :: rest) ->
                            let msg_fields =
                              List.map
                                (fun (mk, mv) ->
                                   if mk = "content"
                                   then mk, `List [ `Assoc [ "type", `String "mystery" ] ]
                                   else mk, mv)
                                msg_fields
                            in
                            k, `List (`Assoc msg_fields :: rest)
                          | other -> k, other)
                        else k, v)
                     pairs)
              | other -> other
            in
            check bool "error" true (Result.is_error (Checkpoint.of_json bad)))
        ; test_case "message metadata must be object" `Quick (fun () ->
            let cp =
              make_checkpoint
                ~messages:
                  [ { origin = Llm_provider.Types.Conversation;  Types.role = Types.Assistant
                    ; content = [ Types.Text "hello" ]
                    ; name = None
                    ; tool_call_id = None
                    ; metadata = []
                    }
                  ]
                ()
            in
            let json = Checkpoint.to_json cp in
            let bad =
              match json with
              | `Assoc pairs ->
                `Assoc
                  (List.map
                     (fun (k, v) ->
                        if k = "messages"
                        then (
                          match v with
                          | `List (`Assoc msg_fields :: rest) ->
                            ( k
                            , `List
                                (`Assoc (("metadata", `String "bad") :: msg_fields)
                                 :: rest) )
                          | other -> k, other)
                        else k, v)
                     pairs)
              | other -> other
            in
            check bool "error" true (Result.is_error (Checkpoint.of_json bad)))
        ; test_case "current v19 rejects unknown nested message field" `Quick (fun () ->
            let message : Types.message =
              { origin = Llm_provider.Types.Conversation;  role = Types.User
              ; content = [ Types.Text "hello" ]
              ; name = None
              ; tool_call_id = None
              ; metadata = []
              }
            in
            let bad =
              make_checkpoint ~messages:[ message ] ()
              |> Checkpoint.to_json
              |> update_json_field
                   "messages"
                   (update_first_json (append_json_field "unexpected" (`Bool true)))
            in
            check
              bool
              "unknown message field"
              true
              (Result.is_error (Checkpoint.of_json bad)))
        ; test_case "current v19 rejects normalized empty metadata" `Quick (fun () ->
            let message : Types.message =
              { origin = Llm_provider.Types.Conversation;  role = Types.User
              ; content = [ Types.Text "hello" ]
              ; name = None
              ; tool_call_id = None
              ; metadata = []
              }
            in
            let bad =
              make_checkpoint ~messages:[ message ] ()
              |> Checkpoint.to_json
              |> update_json_field
                   "messages"
                   (update_first_json (append_json_field "metadata" (`Assoc [])))
            in
            check bool "empty metadata" true (Result.is_error (Checkpoint.of_json bad)))
        ; test_case "current v19 preserves blank reasoning content" `Quick (fun () ->
            let message : Types.message =
              { origin = Llm_provider.Types.Conversation;  role = Types.Assistant
              ; content =
                  [ Types.ReasoningDetails
                      { reasoning_content = Some "reasoning"
                      ; details =
                          [ { raw = `Assoc [ "text", `String "reasoning" ]
                            ; text = Some "reasoning"
                            }
                          ]
                      }
                  ]
              ; name = None
              ; tool_call_id = None
              ; metadata = []
              }
            in
            let bad =
              make_checkpoint ~messages:[ message ] ()
              |> Checkpoint.to_json
              |> update_json_field
                   "messages"
                   (update_first_json (fun message_json ->
                      update_json_field
                        "content"
                        (update_first_json
                           (replace_json_field "reasoning_content" (`String " ")))
                        message_json))
            in
            let restored = Result.get_ok (Checkpoint.of_json bad) in
            (match (List.hd restored.messages).content with
             | [ Types.ReasoningDetails { reasoning_content = Some " "; _ } ] -> ()
             | _ -> fail "blank reasoning_content was silently normalized");
            let open Yojson.Safe.Util in
            check
              string
              "blank reasoning content"
              " "
              (restored
               |> Checkpoint.to_json
               |> member "messages"
               |> index 0
               |> member "content"
               |> index 0
               |> member "reasoning_content"
               |> to_string))
        ; test_case "current v19 rejects duplicate nested content field" `Quick (fun () ->
            let message : Types.message =
              { origin = Llm_provider.Types.Conversation;  role = Types.User
              ; content = [ Types.Text "hello" ]
              ; name = None
              ; tool_call_id = None
              ; metadata = []
              }
            in
            let bad =
              make_checkpoint ~messages:[ message ] ()
              |> Checkpoint.to_json
              |> update_json_field
                   "messages"
                   (update_first_json (fun message_json ->
                      update_json_field
                        "content"
                        (update_first_json
                           (append_json_field "text" (`String "duplicate")))
                        message_json))
            in
            check
              bool
              "duplicate content field"
              true
              (Result.is_error (Checkpoint.of_json bad)))
        ; test_case "current v19 rejects unknown nested tool field" `Quick (fun () ->
            let bad =
              make_checkpoint ~tools:[ sample_tool_schema ] ()
              |> Checkpoint.to_json
              |> update_json_field
                   "tools"
                   (update_first_json (append_json_field "legacy" (`Bool true)))
            in
            check
              bool
              "unknown tool field"
              true
              (Result.is_error (Checkpoint.of_json bad)))
        ; test_case "current v19 rejects noncanonical response format" `Quick (fun () ->
            let bad =
              make_checkpoint ()
              |> Checkpoint.to_json
              |> replace_json_field "response_format" (`Bool true)
            in
            check
              bool
              "legacy response format"
              true
              (Result.is_error (Checkpoint.of_json bad)))
        ; test_case "current v19 rejects duplicate context keys" `Quick (fun () ->
            let bad =
              make_checkpoint ()
              |> Checkpoint.to_json
              |> replace_json_field
                   "context"
                   (`Assoc [ "channel", `String "one"; "channel", `String "two" ])
            in
            check bool "duplicate context" true (Result.is_error (Checkpoint.of_json bad)))
        ; test_case "current v19 rejects normalized reasoning effort" `Quick (fun () ->
            let bad =
              make_checkpoint ()
              |> Checkpoint.to_json
              |> replace_json_field "reasoning_effort" (`String " HIGH ")
            in
            check
              bool
              "noncanonical reasoning effort"
              true
              (Result.is_error (Checkpoint.of_json bad)))
        ; test_case "working_context value decodes on exact schema" `Quick (fun () ->
            let cp = make_checkpoint () in
            let working_context =
              `Assoc [ "kind", `String "ctx"; "generation", `Int 1 ]
            in
            let json =
              match Checkpoint.to_json cp with
              | `Assoc pairs ->
                `Assoc
                  (List.map
                     (fun (k, v) ->
                        match k with
                        | "working_context" -> k, working_context
                        | _ -> k, v)
                     pairs)
              | other -> other
            in
            let decoded = Result.get_ok (Checkpoint.of_json json) in
            check
              (option (testable Yojson.Safe.pp Yojson.Safe.equal))
              "working context"
              (Some working_context)
              decoded.working_context)
        ] )
    ; ( "Agent.checkpoint"
      , [ test_case "Agent.checkpoint passes working_context" `Quick (fun () ->
            Eio_main.run
            @@ fun env ->
            let net = Eio.Stdenv.net env in
            let agent =
              Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
                ~net
                ~config:
                  { (Types.default_config ~model:"test-model") with name = "wc-test" }
                ()
            in
            let wc =
              `Assoc [ "kind", `String "test_context_v1"; "max_tokens", `Int 4096 ]
            in
            let cp = Agent.checkpoint ~working_context:wc agent in
            check
              (option (testable Yojson.Safe.pp Yojson.Safe.equal))
              "working_context roundtrip"
              (Some wc)
              cp.working_context)
        ; test_case "Agent.checkpoint omits working_context by default" `Quick (fun () ->
            Eio_main.run
            @@ fun env ->
            let net = Eio.Stdenv.net env in
            let agent =
              Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
                ~net
                ~config:
                  { (Types.default_config ~model:"test-model") with name = "wc-none" }
                ()
            in
            let cp = Agent.checkpoint agent in
            check
              (option (testable Yojson.Safe.pp Yojson.Safe.equal))
              "working_context absent"
              None
              cp.working_context)
        ] )
    ]
;;
