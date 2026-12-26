open Test_keeper_chat_store_fixture

module K = Masc.Keeper_chat_store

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

let suites =
  [ ( "delivery identity"
    , [ Alcotest.test_case "turn_ref stamped on turn rows + json (RFC-0233 §7)"
            `Quick test_turn_ref_persisted_on_turn_rows
      ; Alcotest.test_case "malformed turn_ref reads as None (RFC-0233 §7)"
            `Quick test_turn_ref_malformed_reads_none
      ; Alcotest.test_case "delivery_key round-trips to history json" `Quick
            test_delivery_key_round_trip_to_json_array
      ; Alcotest.test_case "delivery_key omitted on plain append rows"
            `Quick test_delivery_key_absent_on_plain_append
      ; Alcotest.test_case "malformed delivery_key reads as None" `Quick
            test_delivery_key_malformed_reads_none
      ; Alcotest.test_case "half a provenance pair reads as None" `Quick
            test_half_provenance_reads_none
      ; Alcotest.test_case "half a provenance pair blocks append-once"
            `Quick test_half_provenance_blocks_append_once
      ; Alcotest.test_case "duplicate provenance poisons its delivery key"
            `Quick test_duplicate_provenance_poisons_whole_delivery_key
      ; Alcotest.test_case "duplicate tool ordinal poisons its delivery key"
            `Quick test_duplicate_tool_ordinal_poisons_whole_delivery_key
      ; Alcotest.test_case "execution id cannot cross delivery keys" `Quick
            test_execution_id_cannot_cross_delivery_keys
      ; Alcotest.test_case "existing execution reuse poisons both deliveries"
            `Quick test_existing_execution_reuse_poisons_both_delivery_keys
      ; Alcotest.test_case "execution id cannot cross tool ordinals" `Quick
            test_execution_id_cannot_cross_tool_ordinals
      ; Alcotest.test_case "blank execution id is rejected before append"
            `Quick test_blank_execution_id_is_rejected_before_append
      ; Alcotest.test_case "append-once tool slots keep identity kinds separate"
            `Quick test_append_once_tool_slots_keep_identity_kinds_separate
      ; Alcotest.test_case "persisted tool execution identity has one SSOT"
            `Quick test_persisted_tool_execution_identity_is_one_ssot
      ] )
  ; ( "transcripts"
    , [ Alcotest.test_case
            "transcript_of_messages joins turn_ref (RFC-0233 §7)" `Quick
            test_transcript_of_messages_joins_turn_ref
      ; Alcotest.test_case
            "transcript joins accepted user by exact delivery key" `Quick
            test_transcript_joins_accepted_user_by_delivery_key
      ; Alcotest.test_case
            "transcript absent returns empty + found=false (RFC-0233 §7)"
            `Quick test_transcript_absent_returns_empty
      ] )
  ]
