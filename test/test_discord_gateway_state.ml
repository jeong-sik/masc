(* fixture-frame unit tests for the pure
   state machine.

   No live WSS, no Eio. Drives Discord_gateway_state.step with
   typed inputs constructed in-process. *)

open Alcotest
module S = Discord_gateway_state

(* ---------------------------------------------------------------- *)
(* Primitives                                                       *)
(* ---------------------------------------------------------------- *)

let test_opcode_round_trip () =
  let all =
    [ 0, S.Op_dispatch
    ; 1, S.Op_heartbeat
    ; 2, S.Op_identify
    ; 3, S.Op_status_update
    ; 6, S.Op_resume
    ; 7, S.Op_reconnect
    ; 9, S.Op_invalid_session
    ; 10, S.Op_hello
    ; 11, S.Op_heartbeat_ack
    ]
  in
  List.iter
    (fun (i, op) ->
      check int (Printf.sprintf "to_int %d" i) i (S.opcode_to_int op);
      match S.opcode_of_int i with
      | Ok op' when op' = op -> ()
      | Ok _ -> failf "of_int %d round-trip mismatch" i
      | Error msg -> failf "of_int %d unexpected error: %s" i msg)
    all;
  match S.opcode_of_int 99 with
  | Ok _ -> fail "expected error for unknown opcode 99"
  | Error _ -> ()

let test_intents_bitmask () =
  (* Discord intent bits (Gateway v10):
     GUILDS=1<<0, GUILD_MESSAGES=1<<9, GUILD_MESSAGE_REACTIONS=1<<10,
     DIRECT_MESSAGES=1<<12, DIRECT_MESSAGE_REACTIONS=1<<13,
     MESSAGE_CONTENT=1<<15 *)
  check int "Guilds alone" 1 (S.intents_bitmask [ S.Guilds ]);
  check int "Guild_messages alone" 512 (S.intents_bitmask [ S.Guild_messages ]);
  check int "Message_content alone" 32768
    (S.intents_bitmask [ S.Message_content ]);
  check int "all six (RFC-0203 default set)"
    (1 + 512 + 1024 + 4096 + 8192 + 32768)
    (S.intents_bitmask
       [ S.Guilds
       ; S.Guild_messages
       ; S.Guild_message_reactions
       ; S.Direct_messages
       ; S.Direct_message_reactions
       ; S.Message_content
       ]);
  check int "empty list" 0 (S.intents_bitmask [])

let policy_equal a b =
  match a, b with
  | S.Mention_only, S.Mention_only -> true
  | S.Mention_or_thread, S.Mention_or_thread -> true
  | S.All, S.All -> true
  | S.User_only x, S.User_only y -> String.equal x y
  | _ -> false

let test_parse_trigger_policy_accepts () =
  let cases =
    [ "mention_only", S.Mention_only
    ; "mention_or_thread", S.Mention_or_thread
    ; "all", S.All
    ; "user_only:1234567890", S.User_only "1234567890"
    ]
  in
  List.iter
    (fun (input, expected) ->
      match S.parse_trigger_policy input with
      | Ok p when policy_equal p expected -> ()
      | Ok _ -> failf "parse_trigger_policy %S: wrong variant" input
      | Error msg -> failf "parse_trigger_policy %S: %s" input msg)
    cases

let test_parse_trigger_policy_rejects () =
  let bad =
    [ "mention"; "user_only:"; "USER_ONLY:123"; "everything"; ""; "all "
    ; "user_only:0"; "user_only:01"; "user_only: 1"; "user_only:U123"
    ; "user_only:18446744073709551616" ]
  in
  List.iter
    (fun input ->
      match S.parse_trigger_policy input with
      | Ok _ -> failf "expected Error for %S" input
      | Error _ -> ())
    bad

(* "user_only:" names the policy but gives no user. The error says the id is
   missing instead of calling the policy name unknown. *)
let test_parse_trigger_policy_user_only_without_id () =
  match S.parse_trigger_policy "user_only:" with
  | Ok _ -> fail "expected Error for \"user_only:\""
  | Error msg ->
    check string "error message" "user_only:<id> requires non-empty id" msg

let test_trigger_policy_string_round_trip () =
  List.iter
    (fun policy ->
      let text = S.trigger_policy_to_string policy in
      match S.parse_trigger_policy text with
      | Ok parsed when policy_equal parsed policy -> ()
      | Ok _ -> failf "round trip of %S: wrong variant" text
      | Error msg -> failf "round trip of %S: %s" text msg)
    [ S.Mention_only; S.Mention_or_thread; S.All; S.User_only "1234567890" ]

let test_presence_status_strings () =
  let cases =
    [ S.Online, "online"
    ; S.Idle, "idle"
    ; S.Dnd, "dnd"
    ; S.Invisible, "invisible"
    ]
  in
  List.iter
    (fun (status, expected) ->
      check string expected expected (S.presence_status_to_string status))
    cases

(* ---------------------------------------------------------------- *)
(* parse_frame                                                      *)
(* ---------------------------------------------------------------- *)

let test_parse_frame_hello () =
  let json =
    `Assoc
      [ "op", `Int 10
      ; "d", `Assoc [ "heartbeat_interval", `Int 41250 ]
      ]
  in
  match S.parse_frame json with
  | Ok { op = S.Op_hello; s = None; t = None; _ } -> ()
  | Ok _ -> fail "parsed wrong opcode/seq/t for Hello"
  | Error msg -> fail msg

let test_parse_frame_dispatch_ready () =
  let json =
    `Assoc
      [ "op", `Int 0
      ; "s", `Int 1
      ; "t", `String "READY"
      ; "d", `Assoc [ "v", `Int 10 ]
      ]
  in
  match S.parse_frame json with
  | Ok { op = S.Op_dispatch; s = Some 1; t = Some "READY"; _ } -> ()
  | Ok _ -> fail "parsed wrong fields for dispatch READY envelope"
  | Error msg -> fail msg

let test_parse_frame_rejects_unknown_op () =
  let json = `Assoc [ "op", `Int 99; "d", `Null ] in
  match S.parse_frame json with
  | Ok _ -> fail "expected error for op=99"
  | Error _ -> ()

let test_parse_frame_rejects_missing_op () =
  let json = `Assoc [ "d", `Null ] in
  match S.parse_frame json with
  | Ok _ -> fail "expected error for missing op"
  | Error _ -> ()

(* ---------------------------------------------------------------- *)
(* decode_dispatch                                                  *)
(* ---------------------------------------------------------------- *)

let test_decode_dispatch_ready () =
  let payload =
    `Assoc
      [ "v", `Int 10
      ; "user",
        `Assoc
          [ "id", `String "1111"
          ; "username", `String "masc-bot"
          ; "global_name", `String "MASC Bot"
          ]
      ; "guilds", `List [ `Assoc [ "id", `String "2222" ] ]
      ; "session_id", `String "sess-abc"
      ; "resume_gateway_url",
        `String "wss://gateway-us-east1-d.discord.gg/"
      ]
  in
  match
    S.decode_dispatch ~bot_user_id:None ~event_name:"READY" ~payload
  with
  | Ok
      (S.Ready
        { session_id = "sess-abc"
        ; resume_gateway_url = "wss://gateway-us-east1-d.discord.gg/"
        ; bot_user_id = "1111"
        ; bot_user_name = Some "MASC Bot"
        ; guild_ids = [ "2222" ]
        }) ->
    ()
  | Ok _ -> fail "decoded wrong fields for READY"
  | Error msg -> fail msg

let test_decode_dispatch_ignored_for_unknown_event () =
  let payload = `Assoc [] in
  match
    S.decode_dispatch ~bot_user_id:None ~event_name:"WAVE_HAND" ~payload
  with
  | Ok (S.Ignored "WAVE_HAND") -> ()
  | Ok _ -> fail "expected Ignored \"WAVE_HAND\""
  | Error msg -> fail msg

(* ---------------------------------------------------------------- *)
(* step transitions                                                 *)
(* ---------------------------------------------------------------- *)

let mk_config () : S.config =
  { token = "test-token"
  ; intents = [ S.Guilds; S.Guild_messages ]
  ; bot_user_id = None
  ; trigger_policy = S.Mention_only
  }

let has_open_wss effects =
  List.exists (function S.Open_wss _ -> true | _ -> false) effects

let has_send_identify effects =
  List.exists
    (function
      | S.Send_frame { op = S.Op_identify; _ } -> true
      | _ -> false)
    effects

let has_schedule_heartbeat ~interval_ms effects =
  List.exists
    (function
      | S.Schedule_heartbeat { interval_ms = ms } -> ms = interval_ms
      | _ -> false)
    effects

let has_send_heartbeat effects =
  List.exists
    (function
      | S.Send_frame { op = S.Op_heartbeat; _ } -> true
      | _ -> false)
    effects

let status_update_frame effects =
  List.find_map
    (function
      | S.Send_frame ({ op = S.Op_status_update; _ } as frame) -> Some frame
      | _ -> None)
    effects

let has_status_update effects =
  Option.is_some (status_update_frame effects)

let json_field name = function
  | `Assoc fields -> List.assoc_opt name fields
  | _ -> None

let has_emit_ready ~session_id effects =
  List.exists
    (function
      | S.Emit_event (S.Ready { session_id = sid; _ }) ->
        String.equal sid session_id
      | _ -> false)
    effects

let test_step_connect_requested () =
  let m = S.create ~config:(mk_config ()) in
  let m', effects = S.step m ~now_mono:0.0 S.Connect_requested in
  (match S.state m' with
   | S.Awaiting_hello -> ()
   | _ -> fail "expected Awaiting_hello after Connect_requested");
  check bool "Open_wss effect emitted" true (has_open_wss effects)

let hello_frame ~heartbeat_interval : S.frame =
  { op = S.Op_hello
  ; s = None
  ; t = None
  ; d = `Assoc [ "heartbeat_interval", `Int heartbeat_interval ]
  }

let ready_frame ~session_id ~resume_url ~user_id : S.frame =
  { op = S.Op_dispatch
  ; s = Some 1
  ; t = Some "READY"
  ; d =
      `Assoc
        [ "v", `Int 10
        ; "user", `Assoc [ "id", `String user_id ]
        ; "application", `Assoc [ "id", `String "555" ]
        ; "guilds", `List []
        ; "session_id", `String session_id
        ; "resume_gateway_url", `String resume_url
        ]
  }

let test_hello_transition () =
  let m = S.create ~config:(mk_config ()) in
  let m, _ = S.step m ~now_mono:0.0 S.Connect_requested in
  let m', effects =
    S.step m ~now_mono:1.0
      (S.Frame_received (hello_frame ~heartbeat_interval:41250))
  in
  (match S.state m' with
   | S.Identifying -> ()
   | _ -> fail "expected Identifying after Hello");
  check bool "Send_frame Op_identify emitted" true (has_send_identify effects);
  check bool "Schedule_heartbeat 41250ms emitted" true
    (has_schedule_heartbeat ~interval_ms:41250 effects)

let test_ready_transition () =
  let m = S.create ~config:(mk_config ()) in
  let m, _ = S.step m ~now_mono:0.0 S.Connect_requested in
  let m, _ =
    S.step m ~now_mono:1.0
      (S.Frame_received (hello_frame ~heartbeat_interval:41250))
  in
  let m', effects =
    S.step m ~now_mono:2.0
      (S.Frame_received
         (ready_frame
            ~session_id:"sess-abc"
            ~resume_url:"wss://gateway-us-east1.discord.gg/"
            ~user_id:"1111"))
  in
  (match S.state m' with
   | S.Connected { session_id = "sess-abc"; _ } -> ()
   | _ -> fail "expected Connected with session_id=sess-abc");
  check bool "Emit_event Ready sess-abc" true
    (has_emit_ready ~session_id:"sess-abc" effects)

let test_connect_failed_schedules_backoff () =
  let m = S.create ~config:(mk_config ()) in
  let m, _ = S.step m ~now_mono:0.0 S.Connect_requested in
  (* Awaiting_hello: a connection attempt is in flight. A DNS/connect failure
     must reconnect with backoff, not unwind out of the drive loop. *)
  let m', effects =
    S.step m ~now_mono:1.0
      (S.Connect_failed { reason = "getaddrinfo returned no result" })
  in
  (match S.state m' with
   | S.Reconnect_pending _ -> ()
   | _ -> fail "expected Reconnect_pending after Connect_failed");
  check bool "Schedule_backoff effect emitted" true
    (List.exists (function S.Schedule_backoff _ -> true | _ -> false) effects);
  check bool "no Open_wss re-emitted synchronously" false (has_open_wss effects)

let test_connect_failed_ignored_when_idle () =
  let m = S.create ~config:(mk_config ()) in
  (* Disconnected: no connection attempt pending, so a stale connect failure
     is ignored (no state change, no backoff). *)
  let m', effects =
    S.step m ~now_mono:0.0 (S.Connect_failed { reason = "stale" })
  in
  (match S.state m' with
   | S.Disconnected -> ()
   | _ -> fail "expected Disconnected unchanged when idle");
  check bool "no Schedule_backoff when idle" false
    (List.exists (function S.Schedule_backoff _ -> true | _ -> false) effects)

let test_heartbeat_tick_when_connected () =
  let m = S.create ~config:(mk_config ()) in
  let m, _ = S.step m ~now_mono:0.0 S.Connect_requested in
  let m, _ =
    S.step m ~now_mono:1.0
      (S.Frame_received (hello_frame ~heartbeat_interval:41250))
  in
  let m, _ =
    S.step m ~now_mono:2.0
      (S.Frame_received
         (ready_frame
            ~session_id:"sess-1"
            ~resume_url:"wss://gateway.discord.gg/"
            ~user_id:"42"))
  in
  let _, effects = S.step m ~now_mono:43.0 S.Heartbeat_tick in
  check bool "heartbeat tick emits Send_frame Op_heartbeat" true
    (has_send_heartbeat effects)

(* ---------------------------------------------------------------- *)
(* Phase 1.5 — MESSAGE_CREATE / MESSAGE_REACTION_ADD + policy       *)
(* ---------------------------------------------------------------- *)

let message_create_payload
    ~id ~channel_id ~author_id ?guild_id ?username ?global_name
    ?message_reference_channel_id ?message_reference_message_id
    ?referenced_message_author_id ?author_bot ?webhook_id ?message_type
    ?(mentions = [])
    ?(attachments : Yojson.Safe.t list = [])
    ~content ~mention_ids ()
    : Yojson.Safe.t =
  let mentions_json =
    let full_mentions =
      List.map
        (fun (uid, uname, gname) ->
          `Assoc
            ([ ("id", `String uid) ]
             @ (match uname with
               | Some u -> [ ("username", `String u) ]
               | None -> [])
             @ match gname with
             | Some g -> [ ("global_name", `String g) ]
             | None -> []))
        mentions
    in
    let mentioned_ids =
      List.map
        (fun uid -> `Assoc [ ("id", `String uid) ])
        mention_ids
    in
    `List (full_mentions @ mentioned_ids)
  in
  let author_fields =
    ("id", `String author_id)
    :: (match username with
        | Some u -> [ ("username", `String u) ]
        | None -> [])
    @ (match global_name with
       | Some g -> [ ("global_name", `String g) ]
       | None -> [])
    @ (match author_bot with
       | Some b -> [ ("bot", `Bool b) ]
       | None -> [])
  in
  let base_fields =
    [ ("id", `String id)
    ; ("channel_id", `String channel_id)
    ; ("author", `Assoc author_fields)
    ; ("content", `String content)
    ; ("mentions", mentions_json)
    ]
    @ (match attachments with
       | [] -> [] (* Absent, as every pre-attachment fixture has it. *)
       | items -> [ ("attachments", `List items) ])
    @ (match webhook_id with
       | Some w -> [ ("webhook_id", `String w) ]
       | None -> [])
    @ (match message_type with
       | Some kind -> [ ("type", `Int kind) ]
       | None -> [])
  in
  let with_guild =
    match guild_id with
    | None -> base_fields
    | Some gid -> ("guild_id", `String gid) :: base_fields
  in
  let with_reference =
    match message_reference_channel_id, message_reference_message_id with
    | None, None -> with_guild
    | channel_id, message_id ->
        let fields =
          (match channel_id with
           | Some cid -> [ ("channel_id", `String cid) ]
           | None -> [])
          @
          match message_id with
          | Some mid -> [ ("message_id", `String mid) ]
          | None -> []
        in
        ("message_reference", `Assoc fields) :: with_guild
  in
  let with_referenced =
    match referenced_message_author_id with
    | None -> with_reference
    | Some author_id ->
        ( "referenced_message",
          `Assoc [ ("author", `Assoc [ ("id", `String author_id) ]) ] )
        :: with_reference
  in
  `Assoc with_referenced

let reaction_add_payload
    ~channel_id ~message_id ~user_id ~emoji_name ?emoji_id () : Yojson.Safe.t =
  let emoji_fields =
    ("name", `String emoji_name)
    :: (match emoji_id with
        | Some i -> [ ("id", `String i) ]
        | None -> [])
  in
  `Assoc
    [ ("channel_id", `String channel_id)
    ; ("message_id", `String message_id)
    ; ("user_id", `String user_id)
    ; ("emoji", `Assoc emoji_fields)
    ]

let test_decode_message_create_with_mention () =
  let payload =
    message_create_payload
      ~id:"MSG1"
      ~channel_id:"CH1"
      ~guild_id:"G1"
      ~author_id:"USER1"
      ~content:"<@BOT> hi"
      ~mention_ids:[ "BOT" ]
      ~message_reference_channel_id:"CH0"
      ~message_reference_message_id:"MSG0"
      ~referenced_message_author_id:"OTHER"
      ()
  in
  match
    S.decode_dispatch
      ~bot_user_id:(Some "BOT")
      ~event_name:"MESSAGE_CREATE"
      ~payload
  with
  | Ok
      (S.Message_create
        { channel_id = "CH1"
        ; message_id = "MSG1"
        ; guild_id = Some "G1"
        ; author_id = "USER1"
        ; author_name = None
        ; raw_content = "<@BOT> hi"
        ; bot_user_id = Some "BOT"
        ; mentions_bot = true
        ; explicit_mentions_bot = true
        ; message_reference_channel_id = Some "CH0"
        ; message_reference_message_id = Some "MSG0"
        ; referenced_message_author_id = Some "OTHER"
        ; _
        }) ->
      ()
  | Ok _ -> fail "decoded wrong MESSAGE_CREATE fields"
  | Error msg -> fail msg

(* Discord's Attachment object always carries [id], [filename], [size],
   [url] and [proxy_url]; [content_type] is optional. An entry missing a
   required field cannot be described to a reader, so it is dropped rather
   than shown half-named. *)

let attachment_payload ~content ~attachments =
  message_create_payload
    ~id:"MSG1"
    ~channel_id:"CH1"
    ~author_id:"USER1"
    ~content
    ~mention_ids:[]
    ~attachments
    ()

let decode_attachments ~content ~attachments =
  match
    S.decode_dispatch
      ~bot_user_id:(Some "BOT")
      ~event_name:"MESSAGE_CREATE"
      ~payload:(attachment_payload ~content ~attachments)
  with
  | Ok (S.Message_create { attachments; _ }) -> attachments
  | Ok _ -> fail "expected MESSAGE_CREATE"
  | Error msg -> fail msg

let test_decodes_attachments () =
  match
    decode_attachments
      ~content:"look"
      ~attachments:
        [ `Assoc
            [ ("id", `String "A1")
            ; ("filename", `String "photo.png")
            ; ("size", `Int 2103)
            ; ("url", `String "https://cdn.example/A1/photo.png")
            ; ("content_type", `String "image/png")
            ]
        ]
  with
  | [ a ] ->
      Alcotest.(check string) "id" "A1" a.S.ia_id;
      Alcotest.(check string) "filename" "photo.png" a.S.ia_filename;
      Alcotest.(check (option int)) "size" (Some 2103) a.S.ia_size;
      Alcotest.(check (option string))
        "content_type" (Some "image/png") a.S.ia_content_type
  | other ->
      fail
        (Printf.sprintf "expected one attachment, got %d" (List.length other))

(* [content_type] is optional in the wire format. Absent stays absent — the
   extension is not a safe guess for what the bytes are. *)
let test_attachment_without_content_type () =
  match
    decode_attachments
      ~content:""
      ~attachments:
        [ `Assoc
            [ ("id", `String "A2")
            ; ("filename", `String "notes")
            ; ("size", `Int 12)
            ; ("url", `String "https://cdn.example/A2/notes")
            ]
        ]
  with
  | [ a ] ->
      Alcotest.(check (option string))
        "content_type" None a.S.ia_content_type;
      Alcotest.(check (option int)) "size" (Some 12) a.S.ia_size
  | other ->
      fail
        (Printf.sprintf "expected one attachment, got %d" (List.length other))

let test_attachment_missing_required_field_is_dropped () =
  let decoded =
    decode_attachments
      ~content:"two files, one unusable"
      ~attachments:
        [ `Assoc
            [ ("id", `String "A3")
            ; ("filename", `String "good.txt")
            ; ("size", `Int 4)
            ; ("url", `String "https://cdn.example/A3/good.txt")
            ]
          (* No [url]: there is nothing to point a reader at. *)
        ; `Assoc
            [ ("id", `String "A4"); ("filename", `String "no-url.bin") ]
        ]
  in
  Alcotest.(check (list string))
    "only the usable one survives"
    [ "good.txt" ]
    (List.map (fun (a : S.inbound_attachment) -> a.S.ia_filename) decoded)

(* A photo posted with no caption arrives with [content] empty. The files are
   the message; without them there is nothing left to carry. *)
let test_caption_less_photo_still_carries_its_file () =
  match
    decode_attachments
      ~content:""
      ~attachments:
        [ `Assoc
            [ ("id", `String "A5")
            ; ("filename", `String "screenshot.png")
            ; ("size", `Int 88123)
            ; ("url", `String "https://cdn.example/A5/screenshot.png")
            ; ("content_type", `String "image/png")
            ]
        ]
  with
  | [ a ] ->
      Alcotest.(check string) "filename" "screenshot.png" a.S.ia_filename
  | other ->
      fail
        (Printf.sprintf "expected one attachment, got %d" (List.length other))

let test_no_attachments_field_decodes_empty () =
  let payload =
    message_create_payload
      ~id:"MSG9"
      ~channel_id:"CH1"
      ~author_id:"USER1"
      ~content:"plain"
      ~mention_ids:[]
      ()
  in
  match
    S.decode_dispatch
      ~bot_user_id:(Some "BOT")
      ~event_name:"MESSAGE_CREATE"
      ~payload
  with
  | Ok (S.Message_create { attachments = []; _ }) -> ()
  | Ok (S.Message_create _) -> fail "expected no attachments"
  | Ok _ -> fail "expected MESSAGE_CREATE"
  | Error msg -> fail msg

let contains_substring haystack needle =
  let hn = String.length haystack and nn = String.length needle in
  let rec at i = i + nn <= hn && (String.sub haystack i nn = needle || at (i + 1)) in
  at 0

let file ?content_type ~name ~size () =
  { S.ia_id = name
  ; S.ia_filename = name
  ; S.ia_size = (if size > 0 then Some size else None)
  ; S.ia_content_type = content_type
  }

(* The bug this closes: a photo posted with no caption arrives with [content]
   empty, and the gateway threw the whole message away as blank. *)
let test_caption_less_photo_is_not_a_blank_message () =
  let body =
    S.content_with_attachments
      ~content:""
      ~attachments:
        [ file
            ~content_type:"image/png"
            ~name:"screenshot.png"
            ~size:88123
            ()
        ]
  in
  Alcotest.(check bool) "not blank" false (String.trim body = "");
  Alcotest.(check bool)
    "names the file"
    true
    (contains_substring body "screenshot.png");
  Alcotest.(check bool)
    "the expiring URL stays off the message"
    false
    (contains_substring body "https://cdn.example/A5/screenshot.png")

let test_caption_keeps_its_text_above_the_files () =
  let body =
    S.content_with_attachments
      ~content:"  see this  "
      ~attachments:
        [ file ~name:"a.png" ~size:1 ()
        ; file ~name:"b.png" ~size:2 ()
        ]
  in
  match String.split_on_char '\n' body with
  | [ first; second; third ] ->
      Alcotest.(check string) "caption first" "  see this  " first;
      Alcotest.(check bool) "then a" true (contains_substring second "a.png");
      Alcotest.(check bool) "then b" true (contains_substring third "b.png")
  | other ->
      fail
        (Printf.sprintf "expected three lines, got %d" (List.length other))

let test_text_only_message_is_untouched () =
  Alcotest.(check string)
    "unchanged"
    "just words"
    (S.content_with_attachments ~content:"just words" ~attachments:[])

let test_attachment_caption_keeps_paragraphs () =
  let content = "    첫 줄\n    둘째 줄  \n\n" in
  let attachments = [ file ~name:"notes.txt" ~size:0 () ] in
  let suffix = "[file] notes.txt" in
  check string "caption and file boundary" (content ^ "\n" ^ suffix)
    (S.content_with_attachments ~content ~attachments);
  check string "whitespace-only caption stays absent" suffix
    (S.content_with_attachments ~content:" \n\t " ~attachments)

(* Author display name extraction. *)

let decode_author_name ~payload =
  match
    S.decode_dispatch
      ~bot_user_id:(Some "BOT")
      ~event_name:"MESSAGE_CREATE"
      ~payload
  with
  | Ok (S.Message_create { author_name; _ }) -> author_name
  | Ok _ -> fail "expected MESSAGE_CREATE"
  | Error msg -> fail msg

let test_decode_author_name_prefers_global_name () =
  let payload =
    message_create_payload
      ~id:"MSG10" ~channel_id:"CH1" ~author_id:"USER1"
      ~username:"minsu_handle" ~global_name:"Minsu"
      ~content:"hi" ~mention_ids:[] ()
  in
  Alcotest.(check (option string)) "global_name wins"
    (Some "Minsu") (decode_author_name ~payload)

let test_decode_author_name_falls_back_to_username () =
  let payload =
    message_create_payload
      ~id:"MSG11" ~channel_id:"CH1" ~author_id:"USER1"
      ~username:"minsu_handle"
      ~content:"hi" ~mention_ids:[] ()
  in
  Alcotest.(check (option string)) "username fallback"
    (Some "minsu_handle") (decode_author_name ~payload)

let test_decode_author_name_absent_when_payload_has_neither () =
  let payload =
    message_create_payload
      ~id:"MSG12" ~channel_id:"CH1" ~author_id:"USER1"
      ~content:"hi" ~mention_ids:[] ()
  in
  Alcotest.(check (option string)) "no name fields -> None"
    None (decode_author_name ~payload)

let test_decode_message_create_without_mention () =
  let payload =
    message_create_payload
      ~id:"MSG2"
      ~channel_id:"CH1"
      ~author_id:"USER1"
      ~content:"no mention here"
      ~mention_ids:[]
      ()
  in
  match
    S.decode_dispatch
      ~bot_user_id:(Some "BOT")
      ~event_name:"MESSAGE_CREATE"
      ~payload
  with
  | Ok (S.Message_create { mentions_bot = false; _ }) -> ()
  | Ok _ -> fail "expected mentions_bot=false"
  | Error msg -> fail msg

let test_decode_message_create_preserves_guild_id () =
  let payload =
    message_create_payload
      ~id:"MSG3"
      ~channel_id:"CH1"
      ~guild_id:"GUILD1"
      ~author_id:"USER1"
      ~content:"guild message"
      ~mention_ids:[]
      ()
  in
  match
    S.decode_dispatch
      ~bot_user_id:(Some "BOT")
      ~event_name:"MESSAGE_CREATE"
      ~payload
  with
  | Ok (S.Message_create { guild_id = Some "GUILD1"; _ }) -> ()
  | Ok (S.Message_create { guild_id = Some other; _ }) ->
      failf "expected guild_id=GUILD1, got %s" other
  | Ok (S.Message_create { guild_id = None; _ }) ->
      fail "expected guild_id to be preserved"
  | Ok _ -> fail "expected MESSAGE_CREATE"
  | Error msg -> fail msg

let test_decode_message_create_reply_ping_is_not_explicit_mention () =
  let payload =
    message_create_payload
      ~id:"MSG3"
      ~channel_id:"CH1"
      ~author_id:"USER1"
      ~content:"reply without visible mention"
      ~mention_ids:[ "BOT" ]
      ~message_reference_channel_id:"CH1"
      ~message_reference_message_id:"BOTMSG"
      ~referenced_message_author_id:"BOT"
      ~message_type:19
      ()
  in
  match
    S.decode_dispatch
      ~bot_user_id:(Some "BOT")
      ~event_name:"MESSAGE_CREATE"
      ~payload
  with
  | Ok
      (S.Message_create
        { mentions_bot = true
        ; explicit_mentions_bot = false
        ; replies_to_bot_with_ping = true
        ; message_reference_channel_id = Some "CH1"
        ; message_reference_message_id = Some "BOTMSG"
        ; referenced_message_author_id = Some "BOT"
        ; _
        }) ->
      ()
  | Ok _ -> fail "expected reply ping metadata without explicit mention"
  | Error msg -> fail msg

(* Discord mention -> display-name resolution. *)

(* The text a Keeper reads when no bot identity claims a mention: every user
   mention takes the name Discord supplied. *)
let render_by_names ~resolved_mentions raw_content =
  S.render_content ~self:Connector_self_mention.Bot_user_id_unknown
    ~resolved_mentions raw_content

let test_decode_message_create_resolves_mention_global_name () =
  let alice_id = "111111111111111111" in
  let payload =
    message_create_payload
      ~id:"MSG4"
      ~channel_id:"CH1"
      ~author_id:"USER1"
      ~content:("hello <@" ^ alice_id ^ ">")
      ~mention_ids:[]
      ~mentions:[ (alice_id, Some "alice_handle", Some "Alice") ]
      ()
  in
  match
    S.decode_dispatch
      ~bot_user_id:(Some "BOT")
      ~event_name:"MESSAGE_CREATE"
      ~payload
  with
  | Ok
      (S.Message_create
        { raw_content
        ; resolved_mentions
        ; mentions_bot = false
        ; explicit_mentions_bot = false
        ; _
        })
    when String.equal "hello @Alice"
           (render_by_names ~resolved_mentions raw_content) ->
      ()
  | Ok _ -> fail "expected resolved mention using global_name"
  | Error msg -> fail msg

let test_render_names_places_without_calling_keepers () =
  let resolved_mentions =
    S.resolved_mentions_of_message
      (`Assoc [ "content", `String "<#200> <@&600> <@&601>" ])
    |> S.name_place_mentions
         ~channel_name:(fun id -> if String.equal id "200" then Some "general" else None)
         ~role_name:(fun id -> if String.equal id "600" then Some "haneul" else None)
  in
  check string "channel and role names" "#general [role: haneul] <@&601>"
    (render_by_names ~resolved_mentions "<#200> <@&600> <@&601>")

(* The stored text is read for [@name] calls. A place name that would add or
   hide one keeps its wire form. *)
let test_place_names_cannot_change_who_is_called () =
  let raw = "<@&600> <#200> @lane_a" in
  let resolved_mentions =
    S.resolved_mentions_of_message (`Assoc [ "content", `String raw ])
    |> S.name_place_mentions
         ~channel_name:(fun _ -> Some "ops`x")
         ~role_name:(fun _ -> Some "@haneul")
  in
  let rendered = render_by_names ~resolved_mentions raw in
  check string "the names are not substituted" raw rendered;
  match Board_addressing.parse rendered with
  | Board_addressing.Raw_targets targets ->
    (* The wire form [<@&600>] already reads as the candidate ["&600"], with or
       without names. The role's name adds no call, and the channel's backtick
       hides none. *)
    check (list string) "the calls the wire text already had" [ "&600"; "lane_a" ] targets
  | Board_addressing.No_explicit_address
  | Board_addressing.Broadcast_all
  | Board_addressing.Unsupported_broadcast _ -> fail "expected the typed call"

let test_decode_message_create_resolves_mention_username_fallback () =
  let bob_id = "222222222222222222" in
  let payload =
    message_create_payload
      ~id:"MSG5"
      ~channel_id:"CH1"
      ~author_id:"USER1"
      ~content:("<@!" ^ bob_id ^ "> check this")
      ~mention_ids:[]
      ~mentions:[ (bob_id, Some "bob_user", None) ]
      ()
  in
  match
    S.decode_dispatch
      ~bot_user_id:(Some "BOT")
      ~event_name:"MESSAGE_CREATE"
      ~payload
  with
  | Ok
      (S.Message_create
        { raw_content
        ; resolved_mentions
        ; mentions_bot = false
        ; explicit_mentions_bot = false
        ; _
        })
    when String.equal "@bob_user check this"
           (render_by_names ~resolved_mentions raw_content) ->
      ()
  | Ok _ -> fail "expected resolved mention using username fallback"
  | Error msg -> fail msg

let test_decode_message_create_leaves_unknown_mention_untouched () =
  let unknown_id = "333333333333333333" in
  let payload =
    message_create_payload
      ~id:"MSG6"
      ~channel_id:"CH1"
      ~author_id:"USER1"
      ~content:("hey <@" ^ unknown_id ^ ">")
      ~mention_ids:[]
      ()
  in
  match
    S.decode_dispatch
      ~bot_user_id:(Some "BOT")
      ~event_name:"MESSAGE_CREATE"
      ~payload
  with
  | Ok (S.Message_create { raw_content; resolved_mentions; _ })
    when String.equal (render_by_names ~resolved_mentions raw_content)
           ("hey <@" ^ unknown_id ^ ">") ->
      ()
  | Ok _ -> fail "expected unknown mention left as raw snowflake"
  | Error msg -> fail msg

let test_decode_message_create_leaves_malformed_mention_unresolved () =
  let malformed_id = "333333333333333333" in
  let raw = "hey <@?" ^ malformed_id ^ ">" in
  let payload =
    message_create_payload
      ~id:"MSG6B"
      ~channel_id:"CH1"
      ~author_id:"USER1"
      ~content:raw
      ~mention_ids:[]
      ()
  in
  match
    S.decode_dispatch
      ~bot_user_id:(Some "BOT")
      ~event_name:"MESSAGE_CREATE"
      ~payload
  with
  | Ok
      (S.Message_create { raw_content; resolved_mentions = []; _ })
    when String.equal (render_by_names ~resolved_mentions:[] raw_content) raw
         && String.equal raw_content raw ->
      ()
  | Ok _ -> fail "expected malformed mention left unresolved"
  | Error msg -> fail msg

let test_decode_message_create_preserves_raw_content () =
  let alice_id = "111111111111111111" in
  let payload =
    message_create_payload
      ~id:"MSG7"
      ~channel_id:"CH1"
      ~author_id:"USER1"
      ~content:("hello <@" ^ alice_id ^ ">")
      ~mention_ids:[]
      ~mentions:[ (alice_id, Some "alice_handle", Some "Alice") ]
      ()
  in
  match
    S.decode_dispatch
      ~bot_user_id:(Some "BOT")
      ~event_name:"MESSAGE_CREATE"
      ~payload
  with
  | Ok
      (S.Message_create
        { raw_content
        ; resolved_mentions
        ; _
        })
    when String.equal raw_content ("hello <@" ^ alice_id ^ ">")
         && String.equal "hello @Alice"
              (render_by_names ~resolved_mentions raw_content) ->
      ()
  | Ok _ -> fail "expected raw_content preserved and content resolved"
  | Error msg -> fail msg

let test_decode_message_create_records_resolved_mentions () =
  let alice_id = "111111111111111111" in
  let channel_id = "444444444444444444" in
  let role_id = "555555555555555555" in
  let payload =
    message_create_payload
      ~id:"MSG8"
      ~channel_id:"CH1"
      ~author_id:"USER1"
      ~content:
        ("hi <@" ^ alice_id ^ "> in <#" ^ channel_id ^ "> and <@&"
       ^ role_id ^ ">")
      ~mention_ids:[]
      ~mentions:[ (alice_id, Some "alice_handle", Some "Alice") ]
      ()
  in
  match
    S.decode_dispatch
      ~bot_user_id:(Some "BOT")
      ~event_name:"MESSAGE_CREATE"
      ~payload
  with
  | Ok
      (S.Message_create
        { resolved_mentions =
            [ { mention_id
              ; mention_name = Some "Alice"
              ; mention_kind = S.User_mention
              ; _
              }
            ; { mention_id = channel_mention_id
              ; mention_name = None
              ; mention_kind = S.Channel_mention
              ; _
              }
            ; { mention_id = role_mention_id
              ; mention_name = None
              ; mention_kind = S.Role_mention
              ; _
              }
            ]
        ; _
        })
    when String.equal mention_id alice_id
         && String.equal channel_mention_id channel_id
         && String.equal role_mention_id role_id ->
      ()
  | Ok (S.Message_create { resolved_mentions; _ }) ->
      failf "unexpected resolved_mentions: %d items" (List.length resolved_mentions)
  | Ok _ -> fail "expected Message_create"
  | Error msg -> fail msg

let test_decode_reaction_add_unicode () =
  let payload =
    reaction_add_payload
      ~channel_id:"CH1"
      ~message_id:"MSG1"
      ~user_id:"USER1"
      ~emoji_name:"👍"
      ()
  in
  match
    S.decode_dispatch
      ~bot_user_id:None
      ~event_name:"MESSAGE_REACTION_ADD"
      ~payload
  with
  | Ok
      (S.Reaction_add
        { channel_id = "CH1"
        ; message_id = "MSG1"
        ; guild_id = None
        ; user_id = "USER1"
        ; reactor_name = None
        ; emoji = "👍"
        ; message_author_id = None
        ; bot_user_id = None
        }) ->
      ()
  | Ok _ -> fail "decoded wrong reaction fields"
  | Error msg -> fail msg

(* A server reaction names the account through [member] and may name the
   author of the message it was put on. *)
let test_decode_reaction_add_server_fields () =
  let decode member =
    let payload =
      `Assoc
        [ "channel_id", `String "CH1"
        ; "message_id", `String "MSG1"
        ; "guild_id", `String "G1"
        ; "user_id", `String "USER1"
        ; "message_author_id", `String "BOT"
        ; "member", member
        ; "emoji", `Assoc [ "name", `String "👍" ]
        ]
    in
    S.decode_dispatch ~bot_user_id:(Some "BOT")
      ~event_name:"MESSAGE_REACTION_ADD" ~payload
  in
  let user = `Assoc [ "username", `String "alice_handle"; "global_name", `String "Alice" ] in
  let check_name member expected =
    match decode member with
    | Ok
        (S.Reaction_add
          { guild_id = Some "G1"
          ; reactor_name
          ; message_author_id = Some "BOT"
          ; bot_user_id = Some "BOT"
          ; _
          }) ->
      check (option string) "reactor name" expected reactor_name
    | Ok _ -> fail "decoded wrong server reaction fields"
    | Error msg -> fail msg
  in
  check_name (`Assoc [ "nick", `String " 앨리스 "; "user", user ]) (Some "앨리스");
  check_name (`Assoc [ "nick", `Null; "user", user ]) (Some "Alice")

let test_decode_reaction_add_custom_emoji () =
  let payload =
    reaction_add_payload
      ~channel_id:"CH1"
      ~message_id:"MSG1"
      ~user_id:"USER1"
      ~emoji_name:"partyparrot"
      ~emoji_id:"7777"
      ()
  in
  match
    S.decode_dispatch
      ~bot_user_id:None
      ~event_name:"MESSAGE_REACTION_ADD"
      ~payload
  with
  | Ok (S.Reaction_add { emoji = "partyparrot:7777"; _ }) -> ()
  | Ok _ -> fail "expected emoji=\"partyparrot:7777\" for custom emoji"
  | Error msg -> fail msg

(* The store refuses a reaction row with a blank emoji, so a blank name can
   only end as a failed write. Reading it as undecodable puts it where a name
   Discord leaves out (a deleted custom emoji) already is. *)
let test_decode_reaction_add_blank_emoji_name_is_refused () =
  List.iter
    (fun (emoji_name, emoji_id) ->
      let payload =
        reaction_add_payload
          ~channel_id:"CH1"
          ~message_id:"MSG1"
          ~user_id:"USER1"
          ~emoji_name
          ?emoji_id
          ()
      in
      match
        S.decode_dispatch
          ~bot_user_id:None
          ~event_name:"MESSAGE_REACTION_ADD"
          ~payload
      with
      | Error _ -> ()
      | Ok _ -> failf "decoded a reaction whose emoji name is %S" emoji_name)
    [ "", None; "  ", None; "", Some "7777" ]

(* Drive into Connected with the given policy + bot user id, then
   feed a dispatch frame and inspect whether an Emit_event was
   produced. Returns true iff some Emit_event _ was in the effects. *)
let connected_with_policy ~policy ~bot_user_id =
  let config : S.config =
    { token = "test-token"
    ; intents = [ S.Guilds; S.Guild_messages ]
    ; bot_user_id = None
    ; trigger_policy = policy
    }
  in
  let m = S.create ~config in
  let m, _ = S.step m ~now_mono:0.0 S.Connect_requested in
  let m, _ =
    S.step m ~now_mono:1.0
      (S.Frame_received (hello_frame ~heartbeat_interval:41250))
  in
  let m, _ =
    S.step m ~now_mono:2.0
      (S.Frame_received
         (ready_frame
            ~session_id:"sess-1"
            ~resume_url:"wss://resume.discord.gg/"
            ~user_id:bot_user_id))
  in
  m

let has_emit_event effects =
  List.exists (function S.Emit_event _ -> true | _ -> false) effects

let has_emit_ambient effects =
  List.exists (function S.Emit_ambient _ -> true | _ -> false) effects

let dispatch_frame ~event_name ~payload ~seq : S.frame =
  { op = S.Op_dispatch
  ; s = Some seq
  ; t = Some event_name
  ; d = payload
  }

let test_status_change_connected_emits_status_update () =
  let m =
    connected_with_policy ~policy:S.Mention_only ~bot_user_id:"BOT"
  in
  let _, effects = S.step m ~now_mono:3.0 (S.Status_change S.Dnd) in
  let frame =
    match status_update_frame effects with
    | Some frame -> frame
    | None -> fail "expected Op_status_update frame"
  in
  check int "opcode 3" 3 (S.opcode_to_int frame.op);
  check (option int) "no sequence" None frame.s;
  check (option string) "no dispatch event name" None frame.t;
  check (option string) "status=dnd" (Some "dnd")
    (match json_field "status" frame.d with
     | Some (`String s) -> Some s
     | _ -> None);
  check (option bool) "afk=false for dnd" (Some false)
    (match json_field "afk" frame.d with
     | Some (`Bool b) -> Some b
     | _ -> None);
  check bool "activities is empty list" true
    (match json_field "activities" frame.d with
     | Some (`List []) -> true
     | _ -> false);
  check bool "since is null" true
    (match json_field "since" frame.d with
     | Some `Null -> true
     | _ -> false)

let test_status_change_idle_sets_afk () =
  let m =
    connected_with_policy ~policy:S.Mention_only ~bot_user_id:"BOT"
  in
  let _, effects = S.step m ~now_mono:3.0 (S.Status_change S.Idle) in
  let frame =
    match status_update_frame effects with
    | Some frame -> frame
    | None -> fail "expected Op_status_update frame"
  in
  check (option string) "status=idle" (Some "idle")
    (match json_field "status" frame.d with
     | Some (`String s) -> Some s
     | _ -> None);
  check (option bool) "afk=true for idle" (Some true)
    (match json_field "afk" frame.d with
     | Some (`Bool b) -> Some b
     | _ -> None)

let test_status_change_ignored_when_not_connected () =
  let m = S.create ~config:(mk_config ()) in
  let m', effects = S.step m ~now_mono:0.0 (S.Status_change S.Online) in
  (match S.state m' with
   | S.Disconnected -> ()
   | _ -> fail "presence update should not change disconnected state");
  check bool "no status frame while disconnected" false
    (has_status_update effects)

let test_policy_mention_only_message_with_mention_passes () =
  let m = connected_with_policy ~policy:S.Mention_only ~bot_user_id:"BOT" in
  let payload =
    message_create_payload
      ~id:"M1" ~channel_id:"C1" ~author_id:"U1" ~content:"hi <@BOT>"
      ~mention_ids:[ "BOT" ] ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:5))
  in
  check bool "Emit_event produced for mention_only + mentioned message"
    true (has_emit_event effects)

let test_policy_mention_only_message_without_mention_filtered () =
  let m = connected_with_policy ~policy:S.Mention_only ~bot_user_id:"BOT" in
  let payload =
    message_create_payload
      ~id:"M2" ~channel_id:"C1" ~author_id:"U1" ~content:"just chatting"
      ~mention_ids:[] ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:5))
  in
  check bool "Emit_event suppressed for mention_only + non-mention"
    false (has_emit_event effects)

(* Under every trigger policy a reaction someone else put on a message is
   delivered for record-only handling. It never starts a turn. *)
let check_reaction_is_record_only ~policy ~user_id =
  let m = connected_with_policy ~policy ~bot_user_id:"BOT" in
  let payload =
    reaction_add_payload
      ~channel_id:"C1" ~message_id:"M1" ~user_id ~emoji_name:"👍" ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_REACTION_ADD" ~payload ~seq:5))
  in
  check bool "no turn-starting event" false (has_emit_event effects);
  check bool "one record-only event" true (has_emit_ambient effects)

let test_policy_mention_only_reaction_is_record_only () =
  check_reaction_is_record_only ~policy:S.Mention_only ~user_id:"U1"

let test_policy_user_only_message_matching_author_passes () =
  let m =
    connected_with_policy
      ~policy:(S.User_only "101") ~bot_user_id:"BOT"
  in
  let payload =
    message_create_payload
      ~id:"M3" ~channel_id:"C1" ~author_id:"101" ~content:"hello"
      ~mention_ids:[] ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:5))
  in
  check bool "Emit_event produced when author matches user_only id"
    true (has_emit_event effects)

let test_policy_user_only_message_other_author_filtered () =
  let m =
    connected_with_policy
      ~policy:(S.User_only "101") ~bot_user_id:"BOT"
  in
  let payload =
    message_create_payload
      ~id:"M4" ~channel_id:"C1" ~author_id:"STRANGER" ~content:"hello"
      ~mention_ids:[ "BOT" ] (* mention shouldn't help user_only path *)
      ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:5))
  in
  check bool
    "Emit_event suppressed when author doesn't match user_only \
     (mention bypass not applied)"
    false (has_emit_event effects)

let test_policy_user_only_reaction_is_record_only () =
  check_reaction_is_record_only ~policy:(S.User_only "101") ~user_id:"101"

let test_policy_all_emits_messages_and_reactions () =
  let m = connected_with_policy ~policy:S.All ~bot_user_id:"BOT" in
  let msg =
    message_create_payload
      ~id:"M5" ~channel_id:"C1" ~author_id:"ANYONE" ~content:"."
      ~mention_ids:[] ()
  in
  let _, msg_effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload:msg ~seq:5))
  in
  check bool "Emit_event for any message under All" true
    (has_emit_event msg_effects);
  let react =
    reaction_add_payload
      ~channel_id:"C1" ~message_id:"M5" ~user_id:"ANYONE" ~emoji_name:"🎉"
      ()
  in
  let _, react_effects =
    S.step m ~now_mono:4.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_REACTION_ADD" ~payload:react
            ~seq:6))
  in
  check bool "a reaction starts no turn even under All" false
    (has_emit_event react_effects);
  check bool "it is delivered for record-only handling" true
    (has_emit_ambient react_effects)

(* ---------------------------------------------------------------- *)
(* Ambient lane recording. A message that fails the                 *)
(* trigger policy (and is not the bot's own echo) is delivered as   *)
(* Emit_ambient: record-only, never a turn. Policy decides exactly  *)
(* one thing — whether a turn starts.                               *)
(* ---------------------------------------------------------------- *)

let step_message m ~author_id ?(content = "ambient text") ?(mention_ids = []) () =
  let payload =
    message_create_payload
      ~id:"AMB" ~channel_id:"C1" ~author_id ~content
      ~mention_ids ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:9))
  in
  effects

let test_ambient_mention_only_plain_message () =
  let m = connected_with_policy ~policy:S.Mention_only ~bot_user_id:"BOT" in
  let effects = step_message m ~author_id:"U1" () in
  check bool "no turn for non-mention" false (has_emit_event effects);
  check bool "ambient delivery for non-mention" true
    (has_emit_ambient effects)

(* A message in a channel that is not a thread, replying to an earlier one
   with no typed mention. Says whether it started a turn and whether it was
   delivered as ambient. *)
let reply_effects ?(policy = S.Mention_only) ?(message_type = 19)
      ?(referenced_author = Some "BOT") ?(mention_ids = [ "BOT" ]) ?author_bot
      () =
  let m = connected_with_policy ~policy ~bot_user_id:"BOT" in
  let payload =
    message_create_payload
      ~id:"REPLY1"
      ~channel_id:"C1"
      ~author_id:"U1"
      ~content:"reply without visible mention"
      ~message_type
      ~mention_ids
      ~message_reference_channel_id:"C1"
      ~message_reference_message_id:"BOTMSG"
      ?referenced_message_author_id:referenced_author
      ?author_bot
      ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:9))
  in
  has_emit_event effects, has_emit_ambient effects

let test_reply_ping_to_the_bot_starts_a_turn () =
  let outcome = check (pair bool bool) in
  outcome "mention_only" (true, false) (reply_effects ());
  outcome "mention_or_thread outside a thread" (true, false)
    (reply_effects ~policy:S.Mention_or_thread ())

let test_other_replies_are_ambient () =
  let outcome = check (pair bool bool) in
  outcome "the ping is off" (false, true) (reply_effects ~mention_ids:[] ());
  outcome "a reply to someone else's message" (false, true)
    (reply_effects ~referenced_author:(Some "OTHER") ());
  outcome "the replied-to message was not sent" (false, true)
    (reply_effects ~referenced_author:None ());
  outcome "not a reply" (false, true) (reply_effects ~message_type:0 ());
  outcome "a bot replying" (false, true) (reply_effects ~author_bot:true ())

let test_ambient_absent_when_policy_passes () =
  let m = connected_with_policy ~policy:S.Mention_only ~bot_user_id:"BOT" in
  let effects =
    step_message m ~author_id:"U1" ~content:"<@BOT> ambient text"
      ~mention_ids:[ "BOT" ] ()
  in
  check bool "turn for mention" true (has_emit_event effects);
  check bool "no double delivery when policy passes" false
    (has_emit_ambient effects)

let test_ambient_user_only_other_author () =
  let m =
    connected_with_policy ~policy:(S.User_only "101") ~bot_user_id:"BOT"
  in
  let effects = step_message m ~author_id:"STRANGER" () in
  check bool "no turn for other author" false (has_emit_event effects);
  check bool "ambient delivery for other author" true
    (has_emit_ambient effects)

let test_ambient_never_for_self () =
  let m = connected_with_policy ~policy:S.All ~bot_user_id:"BOT" in
  let effects = step_message m ~author_id:"BOT" () in
  check bool "self echo never a turn" false (has_emit_event effects);
  check bool "self echo never ambient (outbound persisted at send)"
    false (has_emit_ambient effects)

(* ---------------------------------------------------------------- *)
(* self-skip guard. Bot-authored events *)
(* are suppressed regardless of trigger policy so a misconfigured   *)
(* User_only:<bot_id> or All policy can't loop the bot into itself. *)
(* ---------------------------------------------------------------- *)

let test_self_message_suppressed_under_all_policy () =
  let m = connected_with_policy ~policy:S.All ~bot_user_id:"BOT" in
  let payload =
    message_create_payload
      ~id:"SELF1" ~channel_id:"C1" ~author_id:"BOT" ~content:"echo"
      ~mention_ids:[] ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:7))
  in
  check bool
    "bot's own message suppressed even under All policy"
    false (has_emit_event effects)

let test_self_message_suppressed_when_user_only_targets_bot_id () =
  (* Operator footgun: pasted bot's own id as the user_only target.
     Without the self-skip guard this would loop. *)
  let m =
    connected_with_policy
      ~policy:(S.User_only "102") ~bot_user_id:"102"
  in
  let payload =
    message_create_payload
      ~id:"SELF2" ~channel_id:"C1" ~author_id:"102" ~content:"loop?"
      ~mention_ids:[] ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:8))
  in
  check bool
    "self-message suppressed even when User_only id collides with bot_user_id"
    false (has_emit_event effects)

let test_self_reaction_suppressed_under_all_policy () =
  let m = connected_with_policy ~policy:S.All ~bot_user_id:"BOT" in
  let payload =
    reaction_add_payload
      ~channel_id:"C1" ~message_id:"SELF1" ~user_id:"BOT" ~emoji_name:"✅"
      ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_REACTION_ADD" ~payload ~seq:9))
  in
  check bool
    "bot's own reaction suppressed even under All policy"
    false (has_emit_event effects);
  check bool "and it is not recorded" false (has_emit_ambient effects)

let test_non_self_message_still_emitted_under_all () =
  (* Regression guard: self-skip must not break the non-self path. *)
  let m = connected_with_policy ~policy:S.All ~bot_user_id:"BOT" in
  let payload =
    message_create_payload
      ~id:"OTHER1" ~channel_id:"C1" ~author_id:"VINCENT" ~content:"hi"
      ~mention_ids:[] ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:10))
  in
  check bool
    "non-self message still emits under All policy"
    true (has_emit_event effects)

(* ---------------------------------------------------------------- *)
(* #28609 — before READY the bot's identity is unknown, so the      *)
(* self-echo guard cannot judge. Messages and reactions wait for    *)
(* READY and are routed then, in arrival order, with the identity.  *)
(* ---------------------------------------------------------------- *)

let identifying_with_policy ~policy =
  let config : S.config =
    { token = "test-token"
    ; intents = [ S.Guilds; S.Guild_messages ]
    ; bot_user_id = None
    ; trigger_policy = policy
    }
  in
  let m = S.create ~config in
  let m, _ = S.step m ~now_mono:0.0 S.Connect_requested in
  let m, _ =
    S.step m ~now_mono:1.0
      (S.Frame_received (hello_frame ~heartbeat_interval:41250))
  in
  m

let step_ready m ~bot_user_id =
  S.step m ~now_mono:4.0
    (S.Frame_received
       (ready_frame
          ~session_id:"sess-1"
          ~resume_url:"wss://resume.discord.gg/"
          ~user_id:bot_user_id))

let emitted_message_ids effects =
  List.filter_map
    (function
      | S.Emit_event (S.Message_create { message_id; _ }) -> Some message_id
      | _ -> None)
    effects

let test_pre_ready_self_echo_never_recorded () =
  let m = identifying_with_policy ~policy:S.All in
  let payload =
    message_create_payload
      ~id:"ECHO1" ~channel_id:"C1" ~author_id:"BOT" ~content:"my own reply"
      ~mention_ids:[] ()
  in
  let m, before =
    S.step m ~now_mono:2.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:2))
  in
  check bool "no turn before READY" false (has_emit_event before);
  check bool "no ambient record before READY" false (has_emit_ambient before);
  let _, after = step_ready m ~bot_user_id:"BOT" in
  check bool "READY still emitted" true
    (has_emit_ready ~session_id:"sess-1" after);
  check (list string) "the echo is not a turn once the bot is known" []
    (emitted_message_ids after);
  check bool "the echo is not recorded as someone else's conversation" false
    (has_emit_ambient after)

let test_pre_ready_user_message_routed_after_ready () =
  let m = identifying_with_policy ~policy:S.Mention_only in
  let step_msg m ~id ~content ~mention_ids ~seq =
    let payload =
      message_create_payload
        ~id ~channel_id:"C1" ~author_id:"U1" ~content ~mention_ids ()
    in
    let m, effects =
      S.step m ~now_mono:2.0
        (S.Frame_received
           (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq))
    in
    check bool (id ^ " waits for READY") false
      (has_emit_event effects || has_emit_ambient effects);
    m
  in
  let m =
    step_msg m ~id:"ASK1" ~content:"<@BOT> first" ~mention_ids:[ "BOT" ] ~seq:2
  in
  let m =
    step_msg m ~id:"ASK2" ~content:"<@BOT> second" ~mention_ids:[ "BOT" ]
      ~seq:3
  in
  let m = step_msg m ~id:"CHAT1" ~content:"chatter" ~mention_ids:[] ~seq:4 in
  let m, after = step_ready m ~bot_user_id:"BOT" in
  (match after with
   | S.Emit_event (S.Ready _) :: _ -> ()
   | _ -> fail "READY must be surfaced before the deferred messages");
  check (list string)
    "mentions judged with the known identity, in arrival order"
    [ "ASK1"; "ASK2" ] (emitted_message_ids after);
  check bool "the non-mention is still recorded as ambient" true
    (has_emit_ambient after);
  let _, later = step_ready m ~bot_user_id:"BOT" in
  check (list string) "deferred messages are routed once, not again" []
    (emitted_message_ids later)

let test_pre_ready_self_reaction_suppressed () =
  let m = identifying_with_policy ~policy:S.All in
  let payload =
    reaction_add_payload
      ~channel_id:"C1" ~message_id:"M1" ~user_id:"BOT" ~emoji_name:"\u{2705}" ()
  in
  let m, before =
    S.step m ~now_mono:2.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_REACTION_ADD" ~payload ~seq:2))
  in
  check bool "no reaction event before READY" false (has_emit_event before);
  let _, after = step_ready m ~bot_user_id:"BOT" in
  check bool "the bot's own reaction stays suppressed after READY" false
    (List.exists
       (function
         | S.Emit_event (S.Reaction_add _) | S.Emit_ambient (S.Reaction_add _) -> true
         | _ -> false)
       after)

(* ---------------------------------------------------------------- *)
(* F940 — bot/webhook suppression. Another bot or a webhook must not *)
(* start a turn under the ambient policies (loop prevention), even   *)
(* when it @mentions the bot or posts in a tracked thread. It is     *)
(* still delivered as ambient (record-only). [User_only id] is an    *)
(* explicit per-snowflake opt-in and is honored.                     *)
(* ---------------------------------------------------------------- *)

let track_thread m ~thread_id ~parent_id ~seq =
  let frame : S.frame =
    { op = S.Op_dispatch
    ; s = Some seq
    ; t = Some "THREAD_CREATE"
    ; d =
        `Assoc
          [ ("id", `String thread_id)
          ; ("parent_id", `String parent_id)
          ; ("type", `Int 11)
          ]
    }
  in
  let m', _ = S.step m ~now_mono:2.5 (S.Frame_received frame) in
  m'

let test_decode_sets_author_is_bot_from_bot_flag () =
  let payload =
    message_create_payload
      ~id:"B1" ~channel_id:"C1" ~author_id:"OTHERBOT" ~content:"hi"
      ~mention_ids:[] ~author_bot:true ()
  in
  match S.decode_dispatch ~bot_user_id:None ~event_name:"MESSAGE_CREATE" ~payload with
  | Ok (S.Message_create { author_is_bot = true; _ }) -> ()
  | Ok _ -> fail "author.bot=true should set author_is_bot=true"
  | Error msg -> fail msg

let test_decode_sets_author_is_bot_from_webhook_id () =
  let payload =
    message_create_payload
      ~id:"W1" ~channel_id:"C1" ~author_id:"HOOK" ~content:"hi"
      ~mention_ids:[] ~webhook_id:"123456" ()
  in
  match S.decode_dispatch ~bot_user_id:None ~event_name:"MESSAGE_CREATE" ~payload with
  | Ok (S.Message_create { author_is_bot = true; _ }) -> ()
  | Ok _ -> fail "webhook_id present should set author_is_bot=true"
  | Error msg -> fail msg

let test_decode_human_author_is_not_bot () =
  let payload =
    message_create_payload
      ~id:"H1" ~channel_id:"C1" ~author_id:"VINCENT" ~content:"hi"
      ~mention_ids:[] ()
  in
  match S.decode_dispatch ~bot_user_id:None ~event_name:"MESSAGE_CREATE" ~payload with
  | Ok (S.Message_create { author_is_bot = false; _ }) -> ()
  | Ok _ -> fail "plain author should have author_is_bot=false"
  | Error msg -> fail msg

let test_forwarded_message_has_no_user_account_evidence () =
  let check_authorship name expected message_type fields =
    let payload =
      `Assoc
        ([ "id", `String "100"; "channel_id", `String "200"; "type", `Int message_type
         ; "author", `Assoc [ "id", `String "900000000000000001" ]
         ] @ fields)
    in
    match S.decode_dispatch ~bot_user_id:None ~event_name:"MESSAGE_CREATE" ~payload with
    | Ok (S.Message_create { author_is_user_message; _ }) ->
      check bool name expected author_is_user_message
    | Ok _ -> fail "expected a message event"
    | Error msg -> fail msg
  in
  let reference kind =
    "message_reference", `Assoc [ "type", `Int kind; "message_id", `String "123" ]
  in
  let snapshot = "message_snapshots", `List [ `Assoc [ "message", `Assoc [] ] ] in
  check_authorship "reply proves the author of the reply" true 19 [ reference 0 ];
  check_authorship "forward reference with a snapshot" false 0 [ reference 1; snapshot ];
  check_authorship "forward reference without a snapshot" false 0 [ reference 1 ];
  check_authorship "snapshot without a reference" false 0 [ snapshot ]

let test_bot_mention_suppressed_under_mention_only () =
  (* The reply-loop scenario: another bot @mentions our bot. Without
     suppression explicit_mentions_bot=true would start a turn. *)
  let m = connected_with_policy ~policy:S.Mention_only ~bot_user_id:"BOT" in
  let payload =
    message_create_payload
      ~id:"BL1" ~channel_id:"C1" ~author_id:"OTHERBOT"
      ~content:"<@BOT> are you there" ~mention_ids:[ "BOT" ]
      ~author_bot:true ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:11))
  in
  check bool "bot mention does not start a turn" false (has_emit_event effects);
  check bool "bot mention still recorded as ambient" true
    (has_emit_ambient effects)

let test_webhook_mention_suppressed_under_mention_only () =
  let m = connected_with_policy ~policy:S.Mention_only ~bot_user_id:"BOT" in
  let payload =
    message_create_payload
      ~id:"WH1" ~channel_id:"C1" ~author_id:"HOOK"
      ~content:"<@BOT> alert" ~mention_ids:[ "BOT" ]
      ~webhook_id:"999" ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:12))
  in
  check bool "webhook mention does not start a turn" false
    (has_emit_event effects);
  check bool "webhook mention still recorded as ambient" true
    (has_emit_ambient effects)

let test_human_mention_still_passes_under_mention_only () =
  (* Regression guard: bot suppression must not block real users. *)
  let m = connected_with_policy ~policy:S.Mention_only ~bot_user_id:"BOT" in
  let payload =
    message_create_payload
      ~id:"HM1" ~channel_id:"C1" ~author_id:"VINCENT"
      ~content:"<@BOT> hello" ~mention_ids:[ "BOT" ] ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:13))
  in
  check bool "human mention starts a turn" true (has_emit_event effects)

let test_bot_in_thread_suppressed_under_mention_or_thread () =
  (* The audit's specific case: a bot posts in a tracked thread under
     Mention_or_thread. is_thread=true, but author_is_bot must veto. *)
  let m =
    connected_with_policy ~policy:S.Mention_or_thread ~bot_user_id:"BOT"
  in
  let m = track_thread m ~thread_id:"T1" ~parent_id:"C1" ~seq:4 in
  let payload =
    message_create_payload
      ~id:"BT1" ~channel_id:"T1" ~author_id:"OTHERBOT"
      ~content:"thread chatter" ~mention_ids:[] ~author_bot:true ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:14))
  in
  check bool "bot in thread does not start a turn" false
    (has_emit_event effects);
  check bool "bot in thread still recorded as ambient" true
    (has_emit_ambient effects)

let test_human_in_thread_still_passes_under_mention_or_thread () =
  let m =
    connected_with_policy ~policy:S.Mention_or_thread ~bot_user_id:"BOT"
  in
  let m = track_thread m ~thread_id:"T1" ~parent_id:"C1" ~seq:4 in
  let payload =
    message_create_payload
      ~id:"HT1" ~channel_id:"T1" ~author_id:"VINCENT"
      ~content:"thread question" ~mention_ids:[] ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:15))
  in
  check bool "human in thread starts a turn" true (has_emit_event effects)

let test_bot_passes_when_user_only_targets_it () =
  (* Explicit per-snowflake opt-in: operator points User_only at a
     webhook/bot id on purpose. That intent is honored. *)
  let m =
    connected_with_policy ~policy:(S.User_only "103") ~bot_user_id:"BOT"
  in
  let payload =
    message_create_payload
      ~id:"UO1" ~channel_id:"C1" ~author_id:"103"
      ~content:"alert" ~mention_ids:[] ~author_bot:true ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:16))
  in
  check bool "explicit User_only opt-in honored for a bot author" true
    (has_emit_event effects)

(* ---------------------------------------------------------------- *)
(* Phase 1.4 — reconnect / resume arms                              *)
(* ---------------------------------------------------------------- *)

let has_schedule_backoff effects =
  List.exists (function S.Schedule_backoff _ -> true | _ -> false) effects

let has_close_wss effects =
  List.exists (function S.Close_wss _ -> true | _ -> false) effects

let has_open_wss_url ~url effects =
  List.exists
    (function S.Open_wss { url = u } -> String.equal u url | _ -> false)
    effects

let has_send_resume effects =
  List.exists
    (function
      | S.Send_frame { op = S.Op_resume; _ } -> true
      | _ -> false)
    effects

(* Build a state already at Connected (sess-x), to skip ceremony in
   each test below. *)
let connected_at ~session_id ~resume_url ~user_id =
  let m = S.create ~config:(mk_config ()) in
  let m, _ = S.step m ~now_mono:0.0 S.Connect_requested in
  let m, _ =
    S.step m ~now_mono:1.0
      (S.Frame_received (hello_frame ~heartbeat_interval:41250))
  in
  let m, _ =
    S.step m ~now_mono:2.0
      (S.Frame_received
         (ready_frame ~session_id ~resume_url ~user_id))
  in
  m

let test_wss_closed_from_connected_is_resumable () =
  let m =
    connected_at
      ~session_id:"sess-1"
      ~resume_url:"wss://resume.discord.gg/"
      ~user_id:"42"
  in
  let m', effects =
    S.step m ~now_mono:10.0
      (S.Wss_closed { code = 1006; reason = "network blip" })
  in
  (match S.state m' with
   | S.Reconnect_pending { resumable = true; _ } -> ()
   | _ -> fail "expected Reconnect_pending resumable=true");
  check bool "Schedule_backoff emitted" true
    (has_schedule_backoff effects)

let test_wss_closed_fatal_goes_to_failed () =
  let m =
    connected_at
      ~session_id:"sess-1"
      ~resume_url:"wss://resume.discord.gg/"
      ~user_id:"42"
  in
  let m', effects =
    S.step m ~now_mono:10.0
      (S.Wss_closed { code = 4014; reason = "disallowed intents" })
  in
  (match S.state m' with
   | S.Failed _ -> ()
   | _ -> fail "expected Failed for fatal close code 4014");
  check bool "fatal close releases the socket" true (has_close_wss effects);
  check bool "no Schedule_backoff on fatal close" false
    (has_schedule_backoff effects)

let test_wss_closed_invalidates_session () =
  let connected =
    connected_at
      ~session_id:"sess-1"
      ~resume_url:"wss://resume.discord.gg/"
      ~user_id:"42"
  in
  let check_close code =
    let closed, _ =
      S.step connected ~now_mono:10.0 (S.Wss_closed { code; reason = "" })
    in
    let awaiting_hello, _ = S.step closed ~now_mono:20.0 S.Backoff_elapsed in
    let _, effects =
      S.step awaiting_hello ~now_mono:21.0
        (S.Frame_received (hello_frame ~heartbeat_interval:41250))
    in
    check bool (Printf.sprintf "close %d starts a new session" code)
      true (has_send_identify effects)
  in
  List.iter check_close [4007; 4009]

let test_heartbeat_ack_timeout () =
  let m =
    connected_at
      ~session_id:"sess-1"
      ~resume_url:"wss://resume.discord.gg/"
      ~user_id:"42"
  in
  let m', effects =
    S.step m ~now_mono:10.0 S.Heartbeat_ack_timeout
  in
  (match S.state m' with
   | S.Reconnect_pending { resumable = true; _ } -> ()
   | _ -> fail "expected Reconnect_pending resumable=true");
  check bool "Close_wss emitted" true (has_close_wss effects);
  check bool "Schedule_backoff emitted" true
    (has_schedule_backoff effects)

(* Heartbeats start at Hello, so an unanswered one while Identifying is a
   dead socket as well. On 2026-09-11 an Identify never received READY and
   the ack timeout was ignored 114 times over 78 minutes; only a server
   restart reconnected. *)
let test_heartbeat_ack_timeout_while_identifying () =
  let m = S.create ~config:(mk_config ()) in
  let m, _ = S.step m ~now_mono:0.0 S.Connect_requested in
  let m, _ =
    S.step m ~now_mono:1.0
      (S.Frame_received (hello_frame ~heartbeat_interval:41250))
  in
  (match S.state m with
   | S.Identifying -> ()
   | _ -> fail "expected Identifying after Hello");
  let m', effects = S.step m ~now_mono:50.0 S.Heartbeat_ack_timeout in
  (match S.state m' with
   | S.Reconnect_pending { resumable = false; _ } -> ()
   | _ -> fail "expected Reconnect_pending resumable=false: no session yet");
  check bool "Close_wss emitted" true (has_close_wss effects);
  check bool "Schedule_backoff emitted" true
    (has_schedule_backoff effects)

let test_op_reconnect_from_server () =
  let m =
    connected_at
      ~session_id:"sess-1"
      ~resume_url:"wss://resume.discord.gg/"
      ~user_id:"42"
  in
  let reconnect_frame : S.frame =
    { op = S.Op_reconnect; s = None; t = None; d = `Null }
  in
  let m', effects =
    S.step m ~now_mono:10.0 (S.Frame_received reconnect_frame)
  in
  (match S.state m' with
   | S.Reconnect_pending { resumable = true; _ } -> ()
   | _ -> fail "expected Reconnect_pending after server Op_reconnect");
  check bool "Close_wss + Schedule_backoff" true
    (has_close_wss effects && has_schedule_backoff effects)

let test_op_invalid_session_resumable_true () =
  let m =
    connected_at
      ~session_id:"sess-1"
      ~resume_url:"wss://resume.discord.gg/"
      ~user_id:"42"
  in
  let invalid : S.frame =
    { op = S.Op_invalid_session; s = None; t = None; d = `Bool true }
  in
  let m', effects =
    S.step m ~now_mono:10.0 (S.Frame_received invalid)
  in
  (match S.state m' with
   | S.Reconnect_pending { resumable = true; _ } -> ()
   | _ -> fail "expected Reconnect_pending resumable=true");
  check bool "Schedule_backoff emitted" true
    (has_schedule_backoff effects)

let test_op_invalid_session_resumable_false () =
  let m =
    connected_at
      ~session_id:"sess-1"
      ~resume_url:"wss://resume.discord.gg/"
      ~user_id:"42"
  in
  let invalid : S.frame =
    { op = S.Op_invalid_session; s = None; t = None; d = `Bool false }
  in
  let m', _effects =
    S.step m ~now_mono:10.0 (S.Frame_received invalid)
  in
  (match S.state m' with
   | S.Reconnect_pending { resumable = false; _ } -> ()
   | _ -> fail "expected Reconnect_pending resumable=false")

let test_backoff_elapsed_resumable_uses_resume_url () =
  let m =
    connected_at
      ~session_id:"sess-1"
      ~resume_url:"wss://resume-host.discord.gg/"
      ~user_id:"42"
  in
  let m, _ =
    S.step m ~now_mono:10.0
      (S.Wss_closed { code = 1006; reason = "blip" })
  in
  let m', effects = S.step m ~now_mono:12.0 S.Backoff_elapsed in
  (match S.state m' with
   | S.Awaiting_hello -> ()
   | _ -> fail "expected Awaiting_hello after Backoff_elapsed (resumable)");
  check bool "Open_wss uses resume URL" true
    (has_open_wss_url ~url:"wss://resume-host.discord.gg/" effects)

let test_backoff_elapsed_non_resumable_uses_fresh_url () =
  (* Drive into Reconnect_pending(resumable=false) via
     Op_invalid_session with `d = `Bool false`. *)
  let m =
    connected_at
      ~session_id:"sess-1"
      ~resume_url:"wss://resume-host.discord.gg/"
      ~user_id:"42"
  in
  let invalid : S.frame =
    { op = S.Op_invalid_session; s = None; t = None; d = `Bool false }
  in
  let m, _ = S.step m ~now_mono:10.0 (S.Frame_received invalid) in
  let m', effects = S.step m ~now_mono:12.0 S.Backoff_elapsed in
  (match S.state m' with
   | S.Awaiting_hello -> ()
   | _ -> fail "expected Awaiting_hello after Backoff_elapsed (fresh)");
  check bool "Open_wss uses default gateway URL (not resume URL)" true
    (has_open_wss_url
       ~url:"wss://gateway.discord.gg/?v=10&encoding=json"
       effects)

let test_resume_round_trip_to_connected () =
  let m =
    connected_at
      ~session_id:"sess-1"
      ~resume_url:"wss://resume-host.discord.gg/"
      ~user_id:"42"
  in
  let m, _ =
    S.step m ~now_mono:10.0
      (S.Wss_closed { code = 1006; reason = "blip" })
  in
  let m, _ = S.step m ~now_mono:12.0 S.Backoff_elapsed in
  let m, effects =
    S.step m ~now_mono:13.0
      (S.Frame_received (hello_frame ~heartbeat_interval:41250))
  in
  (match S.state m with
   | S.Resuming -> ()
   | _ -> fail "expected Resuming after Hello on resume path");
  check bool "Send_frame Op_resume emitted (not Identify)" true
    (has_send_resume effects);
  let resumed : S.frame =
    { op = S.Op_dispatch
    ; s = Some 99
    ; t = Some "RESUMED"
    ; d = `Assoc []
    }
  in
  let m', _ = S.step m ~now_mono:14.0 (S.Frame_received resumed) in
  match S.state m' with
  | S.Connected { session_id = "sess-1"; last_seq = Some 99 } -> ()
  | _ -> fail "expected Connected sess-1 last_seq=99 after RESUMED"

(* ---------------------------------------------------------------- *)
(* Phase 1.4c — reconnect safety-net tests                         *)
(* ---------------------------------------------------------------- *)

let test_wss_closed_emits_close_wss () =
  (* Regression: Wss_closed from a connection state must emit Close_wss
     so the I/O layer can clear conn_ref. Without this, a stale conn_ref
     blocks the next Open_wss and the gateway stalls permanently in
     Awaiting_hello. *)
  let m =
    connected_at
      ~session_id:"sess-1"
      ~resume_url:"wss://resume.discord.gg/"
      ~user_id:"42"
  in
  let _m', effects =
    S.step m ~now_mono:10.0
      (S.Wss_closed { code = 1001; reason = "server requested reconnect" })
  in
  check bool "Close_wss emitted on Wss_closed from Connected" true
    (has_close_wss effects);
  check bool "Schedule_backoff also emitted" true
    (has_schedule_backoff effects)

let test_wss_closed_emits_close_wss_from_awaiting_hello () =
  (* Same regression check for Awaiting_hello (WSS opened but no Hello
     received before a remote close). *)
  let config =
    { S.token = "test-token"
    ; intents = [ S.Guilds; S.Message_content ]
    ; bot_user_id = None
    ; trigger_policy = S.Mention_only
    }
  in
  let m, _ = S.step (S.create ~config) ~now_mono:0.0 S.Connect_requested in
  (match S.state m with
   | S.Awaiting_hello -> ()
   | _ -> fail "expected Awaiting_hello");
  let _m', effects =
    S.step m ~now_mono:5.0
      (S.Wss_closed { code = 1000; reason = "remote close" })
  in
  check bool "Close_wss emitted on Wss_closed from Awaiting_hello" true
    (has_close_wss effects)

let test_awaiting_hello_timeout_escapes_to_reconnect () =
  (* Safety-net: Heartbeat_tick after the timeout threshold in
     Awaiting_hello should escape to Reconnect_pending instead of
     staying stuck forever. *)
  let config =
    { S.token = "test-token"
    ; intents = [ S.Guilds; S.Message_content ]
    ; bot_user_id = None
    ; trigger_policy = S.Mention_only
    }
  in
  let m, _ = S.step (S.create ~config) ~now_mono:0.0 S.Connect_requested in
  (match S.state m with
   | S.Awaiting_hello -> ()
   | _ -> fail "expected Awaiting_hello");
  (* Advance time past the 30s timeout *)
  let m', effects =
    S.step m ~now_mono:45.0 S.Heartbeat_tick
  in
  (match S.state m' with
   | S.Reconnect_pending _ -> ()
   | S.Disconnected | S.Awaiting_hello | S.Identifying | S.Resuming
   | S.Connected _ | S.Failed _ ->
     fail "expected Reconnect_pending after Awaiting_hello timeout");
  check bool "Close_wss emitted on Awaiting_hello timeout" true
    (has_close_wss effects);
  check bool "Schedule_backoff emitted" true
    (has_schedule_backoff effects)

let test_hello_timeout_emits_close_wss_and_backoff () =
  let config =
    { S.token = "test-token"
    ; intents = [ S.Guilds; S.Message_content ]
    ; bot_user_id = None
    ; trigger_policy = S.Mention_only
    }
  in
  let initial = S.create ~config in
  let m, _ = S.step initial ~now_mono:0.0 S.Connect_requested in
  let m', effects = S.step m ~now_mono:30.0 S.Hello_timeout in
  (match S.state m' with
   | S.Reconnect_pending { resumable = false; _ } -> ()
   | S.Disconnected | S.Awaiting_hello | S.Identifying | S.Resuming
   | S.Connected _ | S.Reconnect_pending { resumable = true; _ } | S.Failed _ ->
     fail "expected non-resumable Reconnect_pending after initial Hello_timeout");
  check bool "Close_wss emitted on Hello_timeout" true (has_close_wss effects);
  check bool "Schedule_backoff emitted on Hello_timeout" true
    (has_schedule_backoff effects);
  (* Ignored outside Awaiting_hello *)
  let still_disconnected, idle_effects =
    S.step initial ~now_mono:30.0 S.Hello_timeout
  in
  (match S.state still_disconnected with
   | S.Disconnected -> ()
   | S.Awaiting_hello | S.Identifying | S.Resuming | S.Connected _
   | S.Reconnect_pending _ | S.Failed _ ->
     fail "Hello_timeout in Disconnected must not transition");
  check bool "no Close_wss in Disconnected" false (has_close_wss idle_effects);
  check bool "no Schedule_backoff in Disconnected" false
    (has_schedule_backoff idle_effects)

let test_awaiting_hello_before_timeout_stays () =
  (* Heartbeat_tick arriving before the timeout should NOT trigger
     escape — still legitimately waiting for Hello. *)
  let config =
    { S.token = "test-token"
    ; intents = [ S.Guilds; S.Message_content ]
    ; bot_user_id = None
    ; trigger_policy = S.Mention_only
    }
  in
  let m, _ = S.step (S.create ~config) ~now_mono:0.0 S.Connect_requested in
  (* 10s < 30s timeout, should stay in Awaiting_hello *)
  let m', effects =
    S.step m ~now_mono:10.0 S.Heartbeat_tick
  in
  (match S.state m' with
   | S.Awaiting_hello -> ()
   | _ -> fail "expected Awaiting_hello (not timed out yet)");
  check bool "no Schedule_backoff before timeout" false
    (has_schedule_backoff effects)

(* ---------------------------------------------------------------- *)
(* Thread tracking + Mention_or_thread policy                      *)
(* ---------------------------------------------------------------- *)

let thread_create_frame ~thread_id ~parent_id ~seq : S.frame =
  { op = S.Op_dispatch
  ; s = Some seq
  ; t = Some "THREAD_CREATE"
  ; d =
      `Assoc
        [ ("id", `String thread_id)
        ; ("parent_id", `String parent_id)
        ; ("type", `Int 11)
        ]
  }

let guild_create_frame_with_threads ~threads ~seq : S.frame =
  let thread_items =
    List.map
      (fun (tid, pid) ->
         `Assoc [ ("id", `String tid); ("parent_id", `String pid); ("type", `Int 11) ])
      threads
  in
  { op = S.Op_dispatch
  ; s = Some seq
  ; t = Some "GUILD_CREATE"
  ; d =
      `Assoc
        [ ("id", `String "G1")
        ; ("name", `String "Test Guild")
        ; ("threads", `List thread_items)
        ]
  }

let has_emit_thread_tracked ~thread_id ~parent_channel_id effects =
  List.exists
    (function
      | S.Emit_event
          (S.Thread_tracked
            { thread_id = tid; parent_channel_id = pid }) ->
        String.equal tid thread_id && String.equal pid parent_channel_id
      | _ -> false)
    effects

let has_emit_threads_bulk_tracked effects =
  List.exists
    (function S.Emit_event (S.Threads_bulk_tracked _) -> true | _ -> false)
    effects

let test_decode_thread_create () =
  let payload =
    `Assoc [ ("id", `String "THR1"); ("parent_id", `String "PARENT1"); ("type", `Int 11) ]
  in
  match S.decode_dispatch ~bot_user_id:None ~event_name:"THREAD_CREATE" ~payload with
  | Ok (S.Thread_tracked { thread_id = "THR1"; parent_channel_id = "PARENT1" }) ->
      ()
  | Ok _ -> fail "decoded wrong THREAD_CREATE fields"
  | Error msg -> fail msg

let test_decode_thread_create_missing_fields () =
  let payload = `Assoc [ ("id", `String "THR1") ] in
  match S.decode_dispatch ~bot_user_id:None ~event_name:"THREAD_CREATE" ~payload with
  | Ok (S.Ignored _) -> ()
  | Ok _ -> fail "expected Ignored for THREAD_CREATE without parent_id"
  | Error msg -> fail msg

let test_decode_guild_create_with_threads () =
  let payload =
    `Assoc
      [ ("id", `String "G1")
      ; ("name", `String "Guild")
      ; ( "threads",
          `List
            [ `Assoc [ ("id", `String "T1"); ("parent_id", `String "C1"); ("type", `Int 11) ]
            ; `Assoc [ ("id", `String "T2"); ("parent_id", `String "C2"); ("type", `Int 12) ]
            ] )
      ]
  in
  match S.decode_dispatch ~bot_user_id:None ~event_name:"GUILD_CREATE" ~payload with
  | Ok (S.Threads_bulk_tracked { threads }) ->
      check int "2 threads parsed" 2 (List.length threads);
      let has tid pid = List.exists (fun (t, p) -> t = tid && p = pid) threads in
      check bool "T1 -> C1 present" true (has "T1" "C1");
      check bool "T2 -> C2 present" true (has "T2" "C2")
  | Ok _ -> fail "expected Threads_bulk_tracked"
  | Error msg -> fail msg

let test_decode_guild_create_without_threads () =
  let payload =
    `Assoc [ ("id", `String "G1"); ("name", `String "Guild") ]
  in
  match S.decode_dispatch ~bot_user_id:None ~event_name:"GUILD_CREATE" ~payload with
  | Ok (S.Ignored _) -> ()
  | Ok _ -> fail "expected Ignored for GUILD_CREATE without threads"
  | Error msg -> fail msg

let test_decode_thread_update_same_as_create () =
  let payload =
    `Assoc [ ("id", `String "THR1"); ("parent_id", `String "P1"); ("type", `Int 11) ]
  in
  match S.decode_dispatch ~bot_user_id:None ~event_name:"THREAD_UPDATE" ~payload with
  | Ok (S.Thread_tracked { thread_id = "THR1"; parent_channel_id = "P1" }) -> ()
  | Ok _ -> fail "THREAD_UPDATE should decode same as THREAD_CREATE"
  | Error msg -> fail msg

(* Step-level: THREAD_CREATE populates thread_parents and emits event *)
let test_step_thread_create_updates_registry () =
  let m = connected_with_policy ~policy:S.Mention_or_thread ~bot_user_id:"BOT" in
  let m', effects =
    S.step m ~now_mono:5.0
      (S.Frame_received (thread_create_frame ~thread_id:"THR1" ~parent_id:"CH1" ~seq:10))
  in
  check bool "Emit_event Thread_tracked emitted" true
    (has_emit_thread_tracked ~thread_id:"THR1" ~parent_channel_id:"CH1" effects);
  (* Verify thread_parents was updated: a message in THR1 should now
     pass Mention_or_thread policy without mention. *)
  let payload =
    message_create_payload
      ~id:"M_T1" ~channel_id:"THR1" ~author_id:"U1" ~content:"thread msg"
      ~mention_ids:[] ()
  in
  let _, effects2 =
    S.step m' ~now_mono:6.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:11))
  in
  check bool "Mention_or_thread: message in known thread passes" true
    (has_emit_event effects2)

let test_step_guild_create_bulk_tracks_threads () =
  let m = connected_with_policy ~policy:S.Mention_or_thread ~bot_user_id:"BOT" in
  let m', effects =
    S.step m ~now_mono:5.0
      (S.Frame_received
         (guild_create_frame_with_threads
            ~threads:[ ("T1", "C1"); ("T2", "C2"); ("T3", "C1") ]
            ~seq:10))
  in
  check bool "Emit_event Threads_bulk_tracked emitted" true
    (has_emit_threads_bulk_tracked effects);
  (* Messages in all three threads should now pass policy *)
  let test_thread m channel_id =
    let payload =
      message_create_payload
        ~id:"M" ~channel_id ~author_id:"U1" ~content:"hi"
        ~mention_ids:[] ()
    in
    let _, eff =
      S.step m ~now_mono:6.0
        (S.Frame_received
           (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:11))
    in
    has_emit_event eff
  in
  check bool "T1 (parent C1) passes" true (test_thread m' "T1");
  check bool "T2 (parent C2) passes" true (test_thread m' "T2");
  check bool "T3 (parent C1) passes" true (test_thread m' "T3")

(* Mention_or_thread: regular channel still requires mention *)
let test_policy_mention_or_thread_regular_channel_requires_mention () =
  let m = connected_with_policy ~policy:S.Mention_or_thread ~bot_user_id:"BOT" in
  let payload =
    message_create_payload
      ~id:"M1" ~channel_id:"REGULAR" ~author_id:"U1" ~content:"no mention"
      ~mention_ids:[] ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:5))
  in
  check bool "Mention_or_thread: regular channel without mention => suppressed"
    false (has_emit_event effects);
  check bool "Mention_or_thread: regular channel without mention => ambient"
    true (has_emit_ambient effects)

let test_policy_mention_or_thread_regular_channel_with_mention_passes () =
  let m = connected_with_policy ~policy:S.Mention_or_thread ~bot_user_id:"BOT" in
  let payload =
    message_create_payload
      ~id:"M2" ~channel_id:"REGULAR" ~author_id:"U1" ~content:"<@BOT> hi"
      ~mention_ids:[ "BOT" ] ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:5))
  in
  check bool "Mention_or_thread: regular channel with mention => passes"
    true (has_emit_event effects)

let test_policy_mention_or_thread_unknown_thread_still_requires_mention () =
  let m = connected_with_policy ~policy:S.Mention_or_thread ~bot_user_id:"BOT" in
  (* No THREAD_CREATE dispatched — "UNKNOWN_THR" is not in thread_parents *)
  let payload =
    message_create_payload
      ~id:"M3" ~channel_id:"UNKNOWN_THR" ~author_id:"U1" ~content:"hi"
      ~mention_ids:[] ()
  in
  let _, effects =
    S.step m ~now_mono:3.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:5))
  in
  check bool "Mention_or_thread: unknown thread => suppressed (no mention)"
    false (has_emit_event effects)

let test_policy_mention_or_thread_reaction_is_record_only () =
  check_reaction_is_record_only ~policy:S.Mention_or_thread ~user_id:"U1"

(* Regression: Mention_only ignores is_thread entirely *)
let test_policy_mention_only_ignores_thread () =
  let m = connected_with_policy ~policy:S.Mention_only ~bot_user_id:"BOT" in
  (* Register thread *)
  let m', _ =
    S.step m ~now_mono:5.0
      (S.Frame_received (thread_create_frame ~thread_id:"THR1" ~parent_id:"CH1" ~seq:10))
  in
  (* Thread_parents has THR1, but Mention_only ignores is_thread *)
  let payload =
    message_create_payload
      ~id:"M4" ~channel_id:"THR1" ~author_id:"U1" ~content:"thread msg"
      ~mention_ids:[] ()
  in
  let _, effects =
    S.step m' ~now_mono:6.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:11))
  in
  check bool "Mention_only: thread message without mention => suppressed"
    false (has_emit_event effects)

(* Thread tracking survives reconnect *)
let test_thread_registry_survives_reconnect () =
  let m = connected_with_policy ~policy:S.Mention_or_thread ~bot_user_id:"BOT" in
  (* Register thread *)
  let m, _ =
    S.step m ~now_mono:5.0
      (S.Frame_received (thread_create_frame ~thread_id:"THR1" ~parent_id:"CH1" ~seq:10))
  in
  (* Reconnect cycle *)
  let m, _ =
    S.step m ~now_mono:10.0
      (S.Wss_closed { code = 1006; reason = "blip" })
  in
  let m, _ = S.step m ~now_mono:12.0 S.Backoff_elapsed in
  let m, _ =
    S.step m ~now_mono:13.0
      (S.Frame_received (hello_frame ~heartbeat_interval:41250))
  in
  let resumed : S.frame =
    { op = S.Op_dispatch; s = Some 99; t = Some "RESUMED"; d = `Assoc [] }
  in
  let m, _ = S.step m ~now_mono:14.0 (S.Frame_received resumed) in
  (* Thread should still be tracked after reconnect *)
  let payload =
    message_create_payload
      ~id:"M5" ~channel_id:"THR1" ~author_id:"U1" ~content:"after reconnect"
      ~mention_ids:[] ()
  in
  let _, effects =
    S.step m ~now_mono:15.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:100))
  in
  check bool "thread_parents survives reconnect cycle" true
    (has_emit_event effects)

(* ── Thread removal lifecycle ─────────────────────────────────────── *)

let thread_delete_frame ~thread_id ~seq : S.frame =
  { op = S.Op_dispatch
  ; s = Some seq
  ; t = Some "THREAD_DELETE"
  ; d =
      `Assoc
        [ ("id", `String thread_id)
        ; ("guild_id", `String "G1")
        ; ("parent_id", `String "CH1")
        ; ("type", `Int 11)
        ]
  }

let thread_update_archived_frame ~thread_id ~parent_id ~seq : S.frame =
  { op = S.Op_dispatch
  ; s = Some seq
  ; t = Some "THREAD_UPDATE"
  ; d =
      `Assoc
        [ ("id", `String thread_id)
        ; ("parent_id", `String parent_id)
        ; ("type", `Int 11)
        ; ("thread_metadata", `Assoc [ ("archived", `Bool true) ])
        ]
  }

let has_emit_thread_removed ~thread_id effects =
  List.exists
    (function
      | S.Emit_event (S.Thread_removed { thread_id = tid }) ->
          String.equal tid thread_id
      | _ -> false)
    effects

(* Decode: THREAD_DELETE => Thread_removed *)
let test_decode_thread_delete () =
  let payload =
    `Assoc [ ("id", `String "THR1"); ("parent_id", `String "CH1") ]
  in
  match S.decode_dispatch ~bot_user_id:None ~event_name:"THREAD_DELETE" ~payload with
  | Ok (S.Thread_removed { thread_id = "THR1" }) -> ()
  | Ok _ -> fail "decoded THREAD_DELETE to wrong variant"
  | Error e -> fail (Printf.sprintf "THREAD_DELETE decode error: %s" e)

(* Decode: THREAD_DELETE missing id => Ignored *)
let test_decode_thread_delete_missing_id () =
  let payload = `Assoc [ ("parent_id", `String "CH1") ] in
  match S.decode_dispatch ~bot_user_id:None ~event_name:"THREAD_DELETE" ~payload with
  | Ok (S.Ignored _) -> ()
  | Ok _ -> fail "expected Ignored for THREAD_DELETE without id"
  | Error e -> fail (Printf.sprintf "THREAD_DELETE decode error: %s" e)

(* Decode: THREAD_UPDATE with archived=true => Thread_removed *)
let test_decode_thread_update_archived () =
  let payload =
    `Assoc
      [ ("id", `String "THR1")
      ; ("parent_id", `String "P1")
      ; ("thread_metadata", `Assoc [ ("archived", `Bool true) ])
      ]
  in
  match S.decode_dispatch ~bot_user_id:None ~event_name:"THREAD_UPDATE" ~payload with
  | Ok (S.Thread_removed { thread_id = "THR1" }) -> ()
  | Ok _ -> fail "THREAD_UPDATE archived=true should decode to Thread_removed"
  | Error e -> fail (Printf.sprintf "THREAD_UPDATE decode error: %s" e)

(* Decode: THREAD_UPDATE with archived=false => Thread_tracked (unchanged) *)
let test_decode_thread_update_active_still_tracked () =
  let payload =
    `Assoc
      [ ("id", `String "THR1")
      ; ("parent_id", `String "P1")
      ; ("thread_metadata", `Assoc [ ("archived", `Bool false) ])
      ]
  in
  match S.decode_dispatch ~bot_user_id:None ~event_name:"THREAD_UPDATE" ~payload with
  | Ok (S.Thread_tracked { thread_id = "THR1"; parent_channel_id = "P1" }) -> ()
  | Ok _ -> fail "THREAD_UPDATE archived=false should still be Thread_tracked"
  | Error e -> fail (Printf.sprintf "THREAD_UPDATE decode error: %s" e)

(* Step: THREAD_DELETE removes from thread_parents *)
let test_step_thread_delete_removes_from_registry () =
  let m = connected_with_policy ~policy:S.Mention_or_thread ~bot_user_id:"BOT" in
  (* Register thread *)
  let m, _ =
    S.step m ~now_mono:5.0
      (S.Frame_received (thread_create_frame ~thread_id:"THR1" ~parent_id:"CH1" ~seq:10))
  in
  (* Verify thread is tracked *)
  let payload1 =
    message_create_payload
      ~id:"M1" ~channel_id:"THR1" ~author_id:"U1" ~content:"in thread"
      ~mention_ids:[] ()
  in
  let _, effects1 =
    S.step m ~now_mono:6.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload:payload1 ~seq:11))
  in
  check bool "before delete: thread message passes policy" true
    (has_emit_event effects1);
  (* Delete thread *)
  let m, effects2 =
    S.step m ~now_mono:7.0
      (S.Frame_received (thread_delete_frame ~thread_id:"THR1" ~seq:12))
  in
  check bool "Thread_removed emitted" true
    (has_emit_thread_removed ~thread_id:"THR1" effects2);
  (* Verify thread is no longer tracked *)
  let payload3 =
    message_create_payload
      ~id:"M3" ~channel_id:"THR1" ~author_id:"U1" ~content:"after delete"
      ~mention_ids:[] ()
  in
  let _, effects3 =
    S.step m ~now_mono:8.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload:payload3 ~seq:13))
  in
  check bool "after delete: thread message suppressed (no longer tracked)" true
    (not (has_emit_event effects3))

(* Step: THREAD_UPDATE archived=true removes from thread_parents *)
let test_step_thread_update_archived_removes_from_registry () =
  let m = connected_with_policy ~policy:S.Mention_or_thread ~bot_user_id:"BOT" in
  (* Register thread *)
  let m, _ =
    S.step m ~now_mono:5.0
      (S.Frame_received (thread_create_frame ~thread_id:"THR1" ~parent_id:"CH1" ~seq:10))
  in
  (* Archive the thread *)
  let m, effects =
    S.step m ~now_mono:6.0
      (S.Frame_received
         (thread_update_archived_frame ~thread_id:"THR1" ~parent_id:"CH1" ~seq:11))
  in
  check bool "Thread_removed emitted on archive" true
    (has_emit_thread_removed ~thread_id:"THR1" effects);
  (* Verify thread is no longer tracked *)
  let payload =
    message_create_payload
      ~id:"M2" ~channel_id:"THR1" ~author_id:"U1" ~content:"in archived"
      ~mention_ids:[] ()
  in
  let _, effects2 =
    S.step m ~now_mono:7.0
      (S.Frame_received
         (dispatch_frame ~event_name:"MESSAGE_CREATE" ~payload ~seq:12))
  in
  check bool "after archive: thread message suppressed" true
    (not (has_emit_event effects2))

(* Step: deleting a non-existent thread is a no-op *)
let test_step_thread_delete_unknown_is_noop () =
  let m = connected_with_policy ~policy:S.Mention_or_thread ~bot_user_id:"BOT" in
  let _, effects =
    S.step m ~now_mono:5.0
      (S.Frame_received (thread_delete_frame ~thread_id:"NEVER_EXISTED" ~seq:10))
  in
  check bool "Thread_removed emitted for unknown thread" true
    (has_emit_thread_removed ~thread_id:"NEVER_EXISTED" effects)

(* ---------------------------------------------------------------- *)
(* Entry                                                            *)
(* ---------------------------------------------------------------- *)

(* A reader is told about a phase change, not about every gateway event that
   moves the sequence number (RFC-0480 §3.4). *)
let test_same_phase_ignores_sequence_numbers () =
  let connected last_seq = S.Connected { session_id = "fixture"; last_seq } in
  check bool "a new sequence number is the same phase" true
    (S.same_phase (connected (Some 1)) (connected (Some 2)));
  check bool "resuming is another phase" false (S.same_phase S.Resuming (connected None));
  check bool "another failure reason is another phase" false
    (S.same_phase (S.Failed "first") (S.Failed "second"))

module Question = Discord_question

let question ?(free_text = false) ?(multiple = false) labels =
  Question.make ~ask_id:"ask1" ~opener:"123" ~body:"배포 범위" ~multiple ~free_text ~labels
  |> Option.get
;;

let original_controls post =
  let open Yojson.Safe.Util in
  List.tl (Question.components post)
  |> List.concat_map (fun row -> member "components" row |> to_list)
;;

let discord_payload ?guild_id ?(actor = "123") ?(bot = "333") ?(kind = 3) post data =
  let user = `Assoc [ "id", `String actor ] in
  let identity =
    match guild_id with
    | None -> [ "user", user ]
    | Some guild -> [ "guild_id", `String guild; "member", `Assoc [ "user", user ] ]
  in
  `Assoc ([ "type", `Int kind; "id", `String "444"; "application_id", `String "555"
          ; "token", `String "fixture"; "channel_id", `String "888"; "data", data
          ; "message", `Assoc [ "channel_id", `String "888"; "id", `String "777"
                               ; "author", `Assoc [ "id", `String bot ]
                               ; "components", `List (Question.components post) ] ]
          @ identity)
;;

let press ?(values = []) control =
  let member = Yojson.Safe.Util.member in
  `Assoc [ "component_type", member "type" control; "custom_id", member "custom_id" control
         ; "values", `List (List.map (fun s -> `String s) values) ]
;;

let submission payload =
  match Question.parse ~bot_user_id:"333" payload with
  | Some (Defer s) -> s
  | Some (Refuse | Show_modal _) | None -> fail "a valid click was not deferred"
;;

let refused_question payload =
  match Question.parse ~bot_user_id:"333" payload with
  | Some Refuse -> true
  | Some (Defer _ | Show_modal _) | None -> false
;;

let test_message_document () =
  let payload = Yojson.Safe.from_string {|{
    "id":"99","channel_id":"222","author":{"id":"111"},"content":"",
    "flags":32768,"components":[
      {"type":17,"components":[
        {"type":9,"components":[{"type":10,"content":"본문 <@333>"}],
         "accessory":{"type":11,"description":"지도","media":{"url":"https://example.org/preview?secret"}}},
        {"type":24,"items":[{"label":"자료","components":[{"type":10,"content":"수치"}]}]},
        {"type":12,"items":[
          {"description":"분기별 실적","media":{"attachment_id":"1","url":"attachment://slide.png"}},
          {"spoiler":true,"description":"감춘 설명","media":{"attachment_id":"2","url":"attachment://hidden.png"}}]},
        {"type":1,"components":[{"type":2,"custom_id":"hidden_button","label":"버튼"}]}
      ]},{"type":17,"spoiler":true,"components":[{"type":10,"content":"비공개"}]},
      {"type":9876,"content":"unknown"}],
    "attachments":[
      {"id":"1","filename":"slide.png","description":"한 장","size":7,"url":"https://cdn.example/slide.png"},
      {"id":"2","filename":"hidden.png","description":"감춘 파일","size":7,"url":"https://cdn.example/hidden.png"},
      {"id":"3","filename":"extra.png","description":"연결 없음","size":7,"url":"https://cdn.example/extra.png"}]
  }|} in
  match S.decode_dispatch ~bot_user_id:(Some "333") ~event_name:"MESSAGE_CREATE" ~payload with
  | Ok (S.Message_create { rich_content; raw_content; attachments; explicit_mentions_bot; resolved_mentions; _ }) ->
    check string "no authored command" "" raw_content;
    check bool "no command or ping from displayed data" false explicit_mentions_bot;
    check int "no structured mention" 0 (List.length resolved_mentions);
    check (list string) "only the displayed upload is eligible for download"
      [ "1" ] (List.map (fun file -> file.S.ia_id) attachments);
    check string "only visible components"
      "본문 <@333>\n\n지도\n\n#### 자료\n\n수치\n\n분기별 실적\n\n한 장\n\n[스포일러로 가린 파일 1개는 읽지 않았습니다]\n\n[지원하지 않는 Discord 구성 요소 1개를 생략했습니다]"
      (Discord_message_body.append ~content:raw_content rich_content)
  | Ok _ | Error _ -> fail "component message was not decoded"
;;

let test_rich_byte_budget () =
  let file : S.inbound_attachment =
    { ia_id = "123"; ia_filename = "도표.png"; ia_size = Some 7; ia_content_type = None }
  in
  let files = "\n[file] 도표.png · 7 bytes" in
  let authored_content = "질문 <@123>" in
  let project ?(authored_content = authored_content) ?(attachments = [file]) max_bytes extra =
    let rich_content, _ = Discord_message_body.read
      (`Assoc [ "embeds", `List [ `Assoc [ "type", `String "rich"; "description", `String extra ] ] ])
    in
    S.inbound_body ~max_bytes ~authored_content ~rich_content ~attachments
  in
  let large = String.make 4096 'z' in
  let preview = authored_content ^ "\n\n서울\n[Discord rich content omitted]" in
  let bytes = String.length (preview ^ files) in
  for remaining = 0 to 3 do
    let limited = project (bytes + remaining) ("서울🎨" ^ large) in
    check string "stop before a split code point" preview limited.text;
    check string "the file line always fits" (preview ^ files) limited.content;
    check bool "partial display" true limited.rich_omitted
  done;
  let required = authored_content ^ files in
  let exact = String.length required in
  List.iter (fun budget ->
    let limited = project budget large in
    check string "no marker may displace required bytes" required limited.content;
    check bool "omission survives outside the text" true limited.rich_omitted)
    [exact - 1; exact; exact + 1];
  let small = project (exact + 2 + String.length "그림") "그림" in
  check string "an exact fit needs no marker" (authored_content ^ "\n\n그림" ^ files) small.content;
  check bool "complete display" false small.rich_omitted;
  let captionless = project ~authored_content:"" (String.length files - 1) large in
  check string "an upload needs no leading newline" (String.trim files) captionless.content;
  let only_display = project ~authored_content:"" ~attachments:[] 4096 ("글" ^ large) in
  check bool "a display-only message remains visible and bounded" true
    (String.length only_display.content <= 4096 &&
     String.starts_with ~prefix:"글" only_display.content &&
     String.ends_with ~suffix:"[Discord rich content omitted]" only_display.content)
;;

let test_unsupported_components () =
  let message = Yojson.Safe.from_string {|{
    "flags":32768,"components":[
      {"type":14},{"type":1,"components":[{"type":2,"label":"hidden"}]},
      {"type":4},{"type":18},{"type":19},{"type":21},{"type":22},{"type":23},
      {"type":25},{"type":26},
      {"type":17,"spoiler":true,"components":[{"type":987,"content":"secret"}]},
      {"type":17,"components":[{"type":987,"content":"<@333>","custom_id":"secret"}]},
      {"type":988,"spoiler":true,"content":"hidden"}
    ]}|}
  in
  let display, files = Discord_message_body.read message in
  check int "no file inferred" 0 (List.length files);
  check string "only the exposed unknown is reported, without its data"
    "[지원하지 않는 Discord 구성 요소 1개를 생략했습니다]"
    (Discord_message_body.append ~content:"" display);
  let display, _, notes = Discord_message_body.read_quote message in
  check bool "the omission is not quoted as someone else's words" true
    (Discord_message_body.is_empty display);
  check (list string) "the host reports it separately"
    [ "[지원하지 않는 Discord 구성 요소 1개를 생략했습니다]" ] notes
;;

let test_attachment_visibility () =
  let file id flags =
    let name = id ^ ".png" in
    `Assoc [ "id", `String id; "filename", `String name; "url", `String ("https://cdn.example/" ^ name)
           ; "description", `String ("caption " ^ id); "size", `Int 7; "flags", `Int flags ]
  in
  let read extra files =
    let payload = `Assoc ([ "id", `String "99"; "channel_id", `String "222"
                          ; "author", `Assoc [ "id", `String "111" ]; "content", `String ""
                          ; "attachments", `List files ] @ extra)
    in
    match S.decode_dispatch ~bot_user_id:None ~event_name:"MESSAGE_CREATE" ~payload with
    | Ok (S.Message_create { attachments; rich_content; _ }) ->
      Discord_message_body.append ~content:"" rich_content,
      List.map (fun attachment -> attachment.S.ia_id) attachments
    | Ok _ | Error _ -> fail "expected a message with attachments"
  in
  check (pair string (list string)) "a spoiler or a grid thumbnail is not a message attachment"
    ("caption 1\n\n[스포일러로 가린 파일 1개는 읽지 않았습니다]", ["1"])
    (read [] [file "1" 32; file "2" 40; file "3" 2; file "4" 10]);
  check (pair string (list string)) "a message of covered files alone is not an empty one"
    ("[스포일러로 가린 파일 2개는 읽지 않았습니다]", []) (read [] [file "1" 8; file "2" 8]);
  check (pair string (list string)) "duplicate entries cannot uncover a file"
    ("[스포일러로 가린 파일 1개는 읽지 않았습니다]", []) (read [] [file "1" 0; file "1" 8]);
  let components = Yojson.Safe.from_string {|[
    {"type":9,"components":[{"type":10,"content":"Map"}],
     "accessory":{"type":11,"media":{"attachment_id":"1"},"description":"city"}},
    {"type":24,"items":[{"label":"Plans","components":[{"type":13,"file":{"attachment_id":"2"}}]}]},
    {"type":17,"spoiler":true,"components":[{"type":13,"file":{"attachment_id":"3"}}]},
    {"type":13,"spoiler":true,"file":{"attachment_id":"4"}},
    {"type":12,"items":[{"media":{"attachment_id":"5"},"description":"hidden by attachment flags"}]},
    {"type":9,"components":[{"type":10,"content":"End"}],
     "accessory":{"type":11,"spoiler":true,"media":{"attachment_id":"6"},"description":"hidden thumbnail"}}
  ]|} in
  check (pair string (list string)) "V2 respects ancestry, file, thumbnail and attachment spoilers"
    ("Map\n\ncity\n\n#### Plans\n\nEnd\n\ncaption 1\n\ncaption 2\n\n[스포일러로 가린 파일 4개는 읽지 않았습니다]", ["1"; "2"])
    (read [ "flags", `Int Discord_message_body.components_v2; "components", components ]
       [file "1" 0; file "2" 0; file "3" 0; file "4" 0; file "5" 8; file "6" 0; file "7" 8]);
  let components = Yojson.Safe.from_string {|[
    {"type":17,"spoiler":true,"components":[
      {"type":10,"content":"hidden"},
      {"type":13,"spoiler":false,"file":{"attachment_id":"1"}},
      {"type":12,"items":[{"description":"hidden","media":{"attachment_id":"1"}}]}
    ]},
    {"type":13,"spoiler":"false","file":{"attachment_id":"2"}}
  ]|} in
  let v2 parts =
    read [ "flags", `Int Discord_message_body.components_v2; "components", parts ]
  in
  check (pair string (list string)) "a V2-only spoiler counts once and exposes no metadata"
    ("[스포일러로 가린 파일 1개는 읽지 않았습니다]", []) (v2 components [file "2" 0]);
  let visible = Yojson.Safe.from_string {|{"type":13,"file":{"attachment_id":"1"}}|} in
  check (pair string (list string)) "a file shown elsewhere is not unread"
    ("caption 1", ["1"])
    (v2 (`List (visible :: Yojson.Safe.Util.to_list components)) [file "1" 0])
;;

let test_component_uploads_without_top_level_files () =
  let payload = Yojson.Safe.from_string {|{
    "id":"99","channel_id":"222","author":{"id":"111"},"content":"",
    "flags":32768,"attachments":[],"components":[
      {"type":9,"components":[{"type":10,"content":"실적"}],
       "accessory":{"type":11,"media":{"attachment_id":"17","content_type":"image/png",
        "url":"https://cdn.discordapp.com/attachments/222/17/%EC%84%9C%EC%9A%B8.png?hm=private"},"description":"서울"}},
      {"type":12,"items":[{"media":{"attachment_id":"17","content_type":"image/png",
        "url":"https://cdn.discordapp.com/attachments/222/17/%EC%84%9C%EC%9A%B8.png?hm=another"}},
        {"media":{"url":"https://example.org/chart.png"},"description":"대전"},
        {"spoiler":true,"media":{"attachment_id":"18","url":"https://cdn.discordapp.com/attachments/222/18/b.png"},
          "description":"숨김"}]},
      {"type":24,"items":[{"label":"대화","components":[
        {"type":13,"name":"clip.ogg","size":345,"file":{"attachment_id":"19","content_type":"audio/ogg",
          "url":"https://cdn.discordapp.com/attachments/222/19/clip.ogg?ex=signed"}}
      ]}]}
    ]}|} in
  match S.decode_dispatch ~bot_user_id:None ~event_name:"MESSAGE_CREATE" ~payload with
  | Ok (S.Message_create { attachments; rich_content; _ }) ->
    let body = Discord_message_body.append ~content:"" rich_content in
    check string "visible alt text only"
      "실적\n\n서울\n\n대전\n\n#### 대화\n\n[스포일러로 가린 파일 1개는 읽지 않았습니다]" body;
    check (list (pair string (option int))) "only authenticated upload metadata, in display order"
      [ "17", None; "19", Some 345 ]
      (List.map (fun a -> a.S.ia_id, a.S.ia_size) attachments);
    check (list string) "decoded filenames, no URL or query"
      [ "서울.png"; "clip.ogg" ] (List.map (fun a -> a.S.ia_filename) attachments)
  | Ok _ -> fail "expected a message"
  | Error reason -> fail reason
;;

let test_shared_component_upload () =
  let media fields =
    `Assoc (("attachment_id", `String "17") ::
            ("url", `String "https://cdn.discordapp.com/attachments/222/17/plot.png") :: fields)
  in
  let gallery fields =
    `Assoc [ "type", `Int 12; "items", `List [ `Assoc [ "media", media fields ] ] ]
  in
  let file fields = `Assoc (("type", `Int 13) :: ("file", media []) :: fields) in
  let decode components =
    let payload = `Assoc [ "id", `String "99"; "channel_id", `String "222";
      "author", `Assoc [ "id", `String "111" ]; "content", `String "";
      "flags", `Int Discord_components.components_v2; "attachments", `List [];
      "components", `List components ] in
    match S.decode_dispatch ~bot_user_id:None ~event_name:"MESSAGE_CREATE" ~payload with
    | Ok (S.Message_create { attachments; _ }) ->
      List.map (fun a -> a.S.ia_id, a.S.ia_size, a.S.ia_content_type) attachments
    | Ok _ -> fail "expected a message"
    | Error reason -> fail reason
  in
  let png = "content_type", `String "image/png" and size = "size", `Int 68 in
  let image = gallery [png] and exact = file [size] in
  let check_files = check (list (triple string (option int) (option string))) in
  let expected = ["17", Some 68, Some "image/png"] in
  check_files "File supplies the size" expected (decode [image; exact]);
  check_files "gallery supplies the MIME type" expected (decode [exact; image]);
  check_files "different sizes" [] (decode [exact; file ["size", `Int 77]; image]);
  check_files "different MIME types" []
    (decode [image; gallery ["content_type", `String "image/jpeg"]; exact]);
  check_files "ambiguous size" [] (decode [image; file [size; size]; exact]);
  check_files "ambiguous MIME type" [] (decode [gallery [png; png]; exact])
;;

let test_component_upload_authority () =
  let file url = `Assoc [ "type", `Int 13; "file", `Assoc
    ["attachment_id", `String "44"; "url", `String url] ] in
  let url = "https://cdn.discordapp.com/attachments/222/44/file.mp3" in
  let listed = `Assoc [ "id", `String "44"; "filename", `String "file.mp3"; "url", `String url ] in
  let read ?(attachments = []) nodes =
    let _, files = Discord_message_body.read
      (`Assoc [ "channel_id", `String "222"; "flags", `Int Discord_components.components_v2;
                "attachments", `List attachments; "components", `List nodes ]) in
    List.length files
  in
  let hidden = `Assoc (("flags", `Int 8) :: Yojson.Safe.Util.to_assoc listed) in
  check int "component-only file" 1 (read [file url]);
  check int "cannot restore a hidden listing" 0 (read ~attachments:[hidden] [file url]);
  check int "duplicate listings cannot disambiguate visibility" 0
    (read ~attachments:[hidden; listed] [file url]);
  check int "conflicting declarations" 0 (read [file url; file (url ^ ".png")]);
  check int "a remote URL is not an attachment" 0 (read [file "https://example.org/name"]);
  check int "another attachment" 0
    (read [file "https://cdn.discordapp.com/attachments/222/45/file.mp3"]);
  check int "a different channel" 0
    (read [file "https://cdn.discordapp.com/attachments/333/44/file.mp3"]);
  check int "a hidden parent" 0
    (read [`Assoc [ "type", `Int 17; "spoiler", `Bool true; "components", `List [file url] ]])
;;

let test_embed_and_poll () =
  let render json =
    let rich_content, _ = Discord_message_body.read (Yojson.Safe.from_string json) in
    Discord_message_body.append ~content:"요약" rich_content
  in
  check string "authored media descriptions survive, link previews and URLs stay out"
    "요약\n\n문서\n\n그래프\n\n음성"
    (render {|{"embeds":[{"type":"rich","description":"문서",
      "image":{"url":"https://example.org","description":"그래프"},
      "audio":{"description":"음성"}},{"type":"link","description":"preview"}]}|});
  check string "preserve the table while ignoring previews and action URLs"
    "요약\n\n#### 표\n\n| 항목 | 값 |\n| --- | --- |\n| a\\|b | 001 |\n\n합계"
    (render {|{"embeds":[{"type":"rich","title":"표","fields":[{"name":"a|b","value":"001"}],
                "footer":{"text":"합계"},"url":"https://example.org/hidden"},
                {"type":"link","title":"자동 미리보기"}],"components":[{"type":10,"content":"no flag"}]}|});
  check string "nonsequential ids and zero votes after finalization"
    "요약\n\n점심\n\n| 선택지 | 최종 득표수 |\n| --- | --- |\n| A | 0 |\n| B | 12 |"
    (render {|{"poll":{"question":{"text":"점심"},"answers":[{"answer_id":6,"poll_media":{"text":"A"}},
               {"answer_id":4,"poll_media":{"text":"B"}}],
               "results":{"is_finalized":true,"answer_counts":[{"id":4,"count":12}]}}}|});
  check string "no invented tally before results"
    "요약\n\n| 선택지 |\n| --- |\n| 자료 |"
    (render {|{"poll":{"answers":[{"answer_id":9,"poll_media":{"text":"자료"}}]}}|})
;;

let test_overflow () =
  let open Yojson.Safe.Util in
  let labels = List.init 11 (fun i -> string_of_int (i + 1)) in
  let post = question ~free_text:true labels in
  let menu, write =
    match original_controls post with
    | [ first; _; _; menu; write ] ->
      check int "first button remains visible" 2 (member "type" first |> to_int);
      check bool "direct selection" true
        (Question.matches (submission (discord_payload post (press first)))
           ~multiple:false ~free_text:true ~labels);
      menu, write
    | _ -> fail "expected overflow and free writing"
  in
  check int "overflow" 25 (member "type" menu |> to_int);
  check int "separate write button" 2 (member "type" write |> to_int);
  let entries = member "groups" menu |> to_list |> List.hd |> member "components" |> to_list in
  check int "eight choices" 8 (List.length entries);
  let last = List.nth entries 7 in
  check int "menu action" 26 (member "type" last |> to_int);
  let answer = submission (discord_payload post (press last)) in
  check bool "menu action maps to the approved label" true
    (Question.matches answer ~multiple:false ~free_text:true ~labels);
  check bool "stale options rejected" false
    (Question.matches answer ~multiple:false ~free_text:true ~labels:(List.rev labels));
  let wrong_kind = `Assoc [ "component_type", `Int 2; "custom_id", member "custom_id" last ] in
  check bool "cannot claim it was a button" true (refused_question (discord_payload post wrong_kind));
  check int "no overflow beyond the limit" 13
    (List.length (original_controls (question ("more" :: "other" :: labels))))
;;

let test_question_dispatch () =
  let m = connected_with_policy ~policy:(S.User_only "999") ~bot_user_id:"333" in
  let post = question [ "가"; "나" ] in
  let payload = discord_payload post (press (List.nth (original_controls post) 1)) in
  let frame = dispatch_frame ~event_name:"INTERACTION_CREATE" ~payload ~seq:12 in
  let after, effects = S.step m ~now_mono:3.0 (S.Frame_received frame) in
  (match S.state after with
   | S.Connected { last_seq = Some 12; _ } -> ()
   | _ -> fail "interaction must advance the resume sequence");
  (match effects with
   | [ S.Respond_to_interaction delivery ] ->
     check bool "defer update without a callback secret" true
       (Discord_interaction.initial_body delivery = `Assoc [ "type", `Int 6 ])
   | _ -> fail "must not wait in message dispatch");
  let click = submission payload in
  check bool "original controls" true
    (Question.matches click ~multiple:false ~free_text:false ~labels:[ "가"; "나" ]);
  check bool "stale label" false
    (Question.matches click ~multiple:false ~free_text:false ~labels:[ "가"; "다" ]);
  check bool "different application" true
    (Option.is_none (Discord_interaction.receive ~application_id:"222" ~bot_user_id:"333" payload));
  let fake = discord_payload ~bot:"111" post (press (List.hd (original_controls post))) in
  check bool "other author" true (refused_question fake)
;;

let test_question_before_thread_dispatch () =
  let gateway = connected_with_policy ~policy:S.Mention_or_thread ~bot_user_id:"333" in
  let guild = guild_create_frame_with_threads ~threads:[ "887", "500"; "888", "600" ] ~seq:10 in
  let gateway, pending = S.step gateway ~now_mono:5.0 (S.Frame_received guild) in
  check bool "bulk thread registration is still queued" true (has_emit_threads_bulk_tracked pending);
  (* Do not run the queued effects. The interaction fiber can start first. *)
  let post = question [ "가"; "나" ] in
  let payload = discord_payload ~guild_id:"G1" post (press (List.hd (original_controls post))) in
  let frame = dispatch_frame ~event_name:"INTERACTION_CREATE" ~payload ~seq:11 in
  match S.step gateway ~now_mono:6.0 (S.Frame_received frame) with
  | _, [ S.Respond_to_interaction interaction ] ->
    check (option string) "interaction carries this thread's parent" (Some "600")
      (Discord_interaction.parent_channel_id interaction)
  | _ -> fail "expected the interaction before the dispatch queue drains"
;;

let test_question_multi () =
  let labels = [ "가"; "나"; "다" ] in
  let post = question ~multiple:true labels in
  let select values = discord_payload post (press ~values (List.hd (original_controls post))) in
  let valid values = Question.matches (submission (select values)) ~multiple:true ~free_text:false ~labels in
  check bool "two choices" true (valid [ "1"; "3" ]);
  check bool "a repeated choice" false (valid [ "1"; "1" ]);
  List.iter (fun values ->
    check bool "invalid selection" true (refused_question (select values)))
    [ []; [ "4" ]; [ "01" ] ]
;;

let test_question_text () =
  let post = question ~free_text:true [] in
  let click actor = discord_payload ~actor post (press (List.hd (original_controls post))) in
  let reply payload =
    Discord_interaction.receive ~application_id:"555" ~bot_user_id:"333" payload
    |> Option.get |> Discord_interaction.initial_body
  in
  let open Yojson.Safe.Util in
  let rejection = reply (click "124") in
  check int "private refusal" 64 (rejection |> member "data" |> member "flags" |> to_int);
  let opened = reply (click "123") in
  check int "modal first response" 9 (opened |> member "type" |> to_int);
  let modal = member "data" opened in
  let label = modal |> member "components" |> to_list |> List.hd in
  check int "label" 18 (label |> member "type" |> to_int);
  let input = member "component" label in
  let fill answer =
    let component = `Assoc [ "type", member "type" input; "custom_id", member "custom_id" input
                           ; "value", `String answer ] in
    discord_payload ~kind:5 post
      (`Assoc [ "custom_id", member "custom_id" modal
              ; "components", `List [ `Assoc [ "type", member "type" label; "component", component ] ] ])
  in
  check bool "blank submit refused" true (refused_question (fill " "));
  match (submission (fill "내일")).answer with
  | Written answer -> check string "text" "내일" answer
  | _ -> fail "missing modal input"
;;

let test_question_choice_named_like_write_button () =
  let write_label =
    question ~free_text:true [] |> original_controls |> List.hd
    |> Yojson.Safe.Util.member "label" |> Yojson.Safe.Util.to_string
  in
  let labels = [ write_label; "나중에" ] in
  let post = question ~free_text:true labels in
  match original_controls post with
  | [ menu; write ] ->
    let selected = submission (discord_payload post (press ~values:[ "1" ] menu)) in
    check bool "the identically named option can be chosen" true
      (Question.matches selected ~multiple:false ~free_text:true ~labels);
    (match Question.parse ~bot_user_id:"333" (discord_payload post (press write)) with
     | Some (Show_modal _) -> ()
     | Some (Refuse | Defer _) | None -> fail "the write button should still open a modal")
  | _ -> fail "the write button and choice must be separate controls"
;;

let test_v2_components () =
  let labels = List.init 26 string_of_int in
  let message = question labels in
  let fields = Question.fields message in
  check bool "V2 flag" true (List.assoc "flags" fields = `Int (1 lsl 15));
  check bool "no legacy content" false (List.mem_assoc "content" fields);
  check int "all choices" 26 (List.length (original_controls message));
  List.iter (fun row ->
    check bool "row capacity" true
      (Yojson.Safe.Util.(member "components" row |> to_list |> List.length) <= 5))
    (List.tl (Question.components message));
  let closed = Question.settled ~body:(Question.body message) ~notice:"저장됨" in
  check bool "text remains and buttons are gone" true
    (Yojson.Safe.Util.to_list (List.assoc "components" closed)
     |> List.for_all (fun x -> Yojson.Safe.Util.member "type" x = `Int 10));
  check bool "no silent drop for 26 multi choices" true
    (Option.is_none (Question.make ~ask_id:"ask1" ~opener:"123" ~body:"질문"
       ~multiple:true ~free_text:false ~labels))
;;

let test_question_settlement_text_limit () =
  let make body =
    Question.make ~ask_id:"ask1" ~opener:"123" ~body ~multiple:false
      ~free_text:true ~labels:[ "예"; "아니요" ]
  in
  let close body notice include_notice =
    let post = Option.get (make body) in
    let click = submission (discord_payload post (press (List.hd (original_controls post)))) in
    let fields = Question.settled ~body:click.body ~notice in
    let displays = if include_notice then [ body; notice ] else [ body ] in
    let contents =
      Yojson.Safe.Util.to_list (List.assoc "components" fields)
      |> List.map (fun item ->
           check bool "only text remains" true (Yojson.Safe.Util.member "type" item = `Int 10);
           Yojson.Safe.Util.(member "content" item |> to_string))
    in
    check bool "V2 flag retained" true (List.assoc "flags" fields = `Int Question.components_v2);
    check (list string) "full question, plus the notice only if it fits" displays contents;
    check bool "caller can choose a private notice" include_notice
      (Question.notice_fits ~body:click.body ~notice)
  in
  let body characters = String.make (characters - 1) 'x' ^ "문" in
  close (body 4000) "저장됨" false;
  close (body 3998) "저장됨" false;
  close (body 3997) "저장됨" true;
  close "질문" " " false;
  check bool "oversized question has no controls" true (Option.is_none (make (body 4001)))
;;

let () =
  run "discord_gateway_state"
    [ ( "question controls"
      , [ test_case "visible components independent of triggers" `Quick test_message_document
        ; test_case "rich content uses the remaining bytes" `Quick test_rich_byte_budget
        ; test_case "unsupported visible components get a notice" `Quick test_unsupported_components
        ; test_case "attachment visibility controls file IDs and captions" `Quick test_attachment_visibility
        ; test_case "component upload metadata" `Quick test_component_uploads_without_top_level_files
        ; test_case "gallery and File share an upload" `Quick test_shared_component_upload
        ; test_case "component upload authority" `Quick test_component_upload_authority
        ; test_case "embed fields and actual poll counts" `Quick test_embed_and_poll
        ; test_case "native overflow menu actions" `Quick test_overflow
        ; test_case "interaction is off the dispatch queue" `Quick test_question_dispatch
        ; test_case "thread parent before GUILD_CREATE dispatch drains" `Quick
            test_question_before_thread_dispatch
        ; test_case "validated multi select" `Quick test_question_multi
        ; test_case "label-based modal" `Quick test_question_text
        ; test_case "keep the write action distinct from a matching choice" `Quick
            test_question_choice_named_like_write_button
        ; test_case "component budget and edits" `Quick test_v2_components
        ; test_case "combined Text Display limit on settlement" `Quick
            test_question_settlement_text_limit ] )
    ; ( "primitives"
      , [ test_case "opcode round-trip" `Quick test_opcode_round_trip
        ; test_case "intents bitmask" `Quick test_intents_bitmask
        ; test_case "presence status strings" `Quick
            test_presence_status_strings
        ; test_case "parse_trigger_policy accepts 3 values" `Quick
            test_parse_trigger_policy_accepts
        ; test_case "parse_trigger_policy rejects others" `Quick
            test_parse_trigger_policy_rejects
        ; test_case "parse_trigger_policy names the missing user id" `Quick
            test_parse_trigger_policy_user_only_without_id
        ; test_case "trigger_policy string round trip" `Quick
            test_trigger_policy_string_round_trip
        ] )
    ; ( "parse_frame"
      , [ test_case "Hello envelope" `Quick test_parse_frame_hello
        ; test_case "dispatch READY envelope" `Quick
            test_parse_frame_dispatch_ready
        ; test_case "rejects unknown op" `Quick
            test_parse_frame_rejects_unknown_op
        ; test_case "rejects missing op" `Quick
            test_parse_frame_rejects_missing_op
        ] )
    ; ( "decode_dispatch"
      , [ test_case "READY payload" `Quick test_decode_dispatch_ready
        ; test_case "unknown event => Ignored" `Quick
            test_decode_dispatch_ignored_for_unknown_event
        ] )
    ; ( "step transitions"
      , [ test_case "Connect_requested → Awaiting_hello + Open_wss" `Quick
            test_step_connect_requested
        ; test_case "Hello → Identifying + Identify + Schedule_heartbeat"
            `Quick test_hello_transition
        ; test_case "READY → Connected + Emit_event Ready" `Quick
            test_ready_transition
        ; test_case "Heartbeat_tick (Connected) → Send_frame Op_heartbeat"
            `Quick test_heartbeat_tick_when_connected
        ; test_case
            "Connect_failed (Awaiting_hello) → Reconnect_pending + Schedule_backoff"
            `Quick test_connect_failed_schedules_backoff
        ; test_case "Connect_failed (idle) → ignored, no backoff" `Quick
            test_connect_failed_ignored_when_idle
        ] )
    ; ( "presence"
      , [ test_case "Status_change (Connected) → opcode 3 STATUS_UPDATE"
            `Quick test_status_change_connected_emits_status_update
        ; test_case "Status_change Idle sets afk=true" `Quick
            test_status_change_idle_sets_afk
        ; test_case "Status_change ignored before Connected" `Quick
            test_status_change_ignored_when_not_connected
        ] )
    ; ( "dispatch decode"
      , [ test_case "MESSAGE_CREATE with mention sets mentions_bot=true"
            `Quick test_decode_message_create_with_mention
        ; test_case "MESSAGE_CREATE without mention sets mentions_bot=false"
            `Quick test_decode_message_create_without_mention
        ; test_case "MESSAGE_CREATE preserves guild_id" `Quick
            test_decode_message_create_preserves_guild_id
        ; test_case "MESSAGE_CREATE reply-ping is not explicit mention"
            `Quick test_decode_message_create_reply_ping_is_not_explicit_mention
        ; test_case "MESSAGE_CREATE resolves mention to global_name" `Quick
            test_decode_message_create_resolves_mention_global_name
        ; test_case "MESSAGE_CREATE resolves mention to username fallback"
            `Quick
            test_decode_message_create_resolves_mention_username_fallback
        ; test_case "channel and role mentions take names" `Quick
            test_render_names_places_without_calling_keepers
        ; test_case "place names cannot change who is called" `Quick
            test_place_names_cannot_change_who_is_called
        ; test_case "MESSAGE_CREATE leaves unknown mention untouched" `Quick
            test_decode_message_create_leaves_unknown_mention_untouched
        ; test_case "MESSAGE_CREATE leaves malformed mention unresolved" `Quick
            test_decode_message_create_leaves_malformed_mention_unresolved
        ; test_case "MESSAGE_CREATE preserves raw_content" `Quick
            test_decode_message_create_preserves_raw_content
        ; test_case "MESSAGE_CREATE records resolved_mentions metadata" `Quick
            test_decode_message_create_records_resolved_mentions
        ; test_case "caption-less photo is not a blank message" `Quick
            test_caption_less_photo_is_not_a_blank_message
        ; test_case "caption keeps its text above the files" `Quick
            test_caption_keeps_its_text_above_the_files
        ; test_case "attachment caption keeps whitespace and paragraphs" `Quick
            test_attachment_caption_keeps_paragraphs
        ; test_case "text-only message is untouched" `Quick
            test_text_only_message_is_untouched
        ; test_case "attachments decode" `Quick test_decodes_attachments
        ; test_case "attachment without content_type" `Quick
            test_attachment_without_content_type
        ; test_case "attachment missing a required field is dropped" `Quick
            test_attachment_missing_required_field_is_dropped
        ; test_case "caption-less photo still carries its file" `Quick
            test_caption_less_photo_still_carries_its_file
        ; test_case "no attachments field decodes empty" `Quick
            test_no_attachments_field_decodes_empty
        ; test_case "author_name prefers global_name" `Quick
            test_decode_author_name_prefers_global_name
        ; test_case "author_name falls back to username" `Quick
            test_decode_author_name_falls_back_to_username
        ; test_case "author_name absent when payload has neither" `Quick
            test_decode_author_name_absent_when_payload_has_neither
        ; test_case "MESSAGE_REACTION_ADD unicode emoji" `Quick
            test_decode_reaction_add_unicode
        ; test_case "MESSAGE_REACTION_ADD custom emoji => name:id" `Quick
            test_decode_reaction_add_custom_emoji
        ; test_case "MESSAGE_REACTION_ADD blank emoji name is refused" `Quick
            test_decode_reaction_add_blank_emoji_name_is_refused
        ; test_case "server reaction names the account and the author" `Quick
            test_decode_reaction_add_server_fields
        ] )
    ; ( "trigger_policy filter"
      , [ test_case "mention_only + mentioned message => Emit_event" `Quick
            test_policy_mention_only_message_with_mention_passes
        ; test_case "mention_only + plain message => suppressed" `Quick
            test_policy_mention_only_message_without_mention_filtered
        ; test_case "mention_only + reaction => record-only" `Quick
            test_policy_mention_only_reaction_is_record_only
        ; test_case "user_only id + matching author => Emit_event" `Quick
            test_policy_user_only_message_matching_author_passes
        ; test_case
            "user_only id + other author + mention => suppressed (no \
             bypass)"
            `Quick test_policy_user_only_message_other_author_filtered
        ; test_case
            "user_only id + matching reactor => record-only"
            `Quick test_policy_user_only_reaction_is_record_only
        ; test_case "all => a message starts a turn, a reaction is record-only"
            `Quick test_policy_all_emits_messages_and_reactions
        ] )
    ; ( "ambient lane (RFC-0226)"
      , [ test_case "mention_only + plain message => Emit_ambient" `Quick
            test_ambient_mention_only_plain_message
        ; test_case "a reply that pings the bot => Emit_event" `Quick
            test_reply_ping_to_the_bot_starts_a_turn
        ; test_case "other replies => Emit_ambient" `Quick
            test_other_replies_are_ambient
        ; test_case "policy pass => Emit_event only, no ambient" `Quick
            test_ambient_absent_when_policy_passes
        ; test_case "user_only + other author => Emit_ambient" `Quick
            test_ambient_user_only_other_author
        ; test_case "self echo => neither event nor ambient" `Quick
            test_ambient_never_for_self
        ] )
    ; ( "self-skip guard"
      , [ test_case "self message suppressed under All" `Quick
            test_self_message_suppressed_under_all_policy
        ; test_case "self message suppressed when User_only id == bot id"
            `Quick
            test_self_message_suppressed_when_user_only_targets_bot_id
        ; test_case "self reaction suppressed under All" `Quick
            test_self_reaction_suppressed_under_all_policy
        ; test_case "non-self message still emits under All (regression)"
            `Quick test_non_self_message_still_emitted_under_all
        ] )
    ; ( "before READY (#28609)"
      , [ test_case "self echo before READY is never recorded" `Quick
            test_pre_ready_self_echo_never_recorded
        ; test_case "user messages before READY are routed after it" `Quick
            test_pre_ready_user_message_routed_after_ready
        ; test_case "self reaction before READY stays suppressed" `Quick
            test_pre_ready_self_reaction_suppressed
        ] )
    ; ( "bot/webhook suppression (F940)"
      , [ test_case "decode: author.bot=true => author_is_bot" `Quick
            test_decode_sets_author_is_bot_from_bot_flag
        ; test_case "decode: webhook_id present => author_is_bot" `Quick
            test_decode_sets_author_is_bot_from_webhook_id
        ; test_case "decode: plain author => not bot" `Quick
            test_decode_human_author_is_not_bot
        ; test_case "forwarded content carries no user account evidence" `Quick
            test_forwarded_message_has_no_user_account_evidence
        ; test_case "bot mention suppressed under Mention_only" `Quick
            test_bot_mention_suppressed_under_mention_only
        ; test_case "webhook mention suppressed under Mention_only" `Quick
            test_webhook_mention_suppressed_under_mention_only
        ; test_case "human mention still passes (regression)" `Quick
            test_human_mention_still_passes_under_mention_only
        ; test_case "bot in thread suppressed under Mention_or_thread" `Quick
            test_bot_in_thread_suppressed_under_mention_or_thread
        ; test_case "human in thread still passes (regression)" `Quick
            test_human_in_thread_still_passes_under_mention_or_thread
        ; test_case "User_only opt-in honored for bot author" `Quick
            test_bot_passes_when_user_only_targets_it
        ] )
    ; ( "reconnect / resume"
      , [ test_case
            "Wss_closed (Connected, non-fatal) → Reconnect_pending(resumable)"
            `Quick test_wss_closed_from_connected_is_resumable
        ; test_case "Wss_closed (code=4014 disallowed intents) → Failed"
            `Quick test_wss_closed_fatal_goes_to_failed
        ; test_case "invalid sequence or timed-out session starts a new session"
            `Quick test_wss_closed_invalidates_session
        ; test_case
            "Heartbeat_ack_timeout (Connected) → Close_wss + Schedule_backoff"
            `Quick test_heartbeat_ack_timeout
        ; test_case
            "Heartbeat_ack_timeout (Identifying) → Close_wss + fresh reconnect"
            `Quick test_heartbeat_ack_timeout_while_identifying
        ; test_case
            "Op_reconnect from server → Close_wss + Schedule_backoff"
            `Quick test_op_reconnect_from_server
        ; test_case
            "Op_invalid_session resumable=true → Reconnect_pending(resumable)"
            `Quick test_op_invalid_session_resumable_true
        ; test_case
            "Op_invalid_session resumable=false → Reconnect_pending(fresh)"
            `Quick test_op_invalid_session_resumable_false
        ; test_case
            "Backoff_elapsed (resumable) opens WSS via resume_gateway_url"
            `Quick test_backoff_elapsed_resumable_uses_resume_url
        ; test_case
            "Backoff_elapsed (non-resumable) opens default gateway URL"
            `Quick test_backoff_elapsed_non_resumable_uses_fresh_url
        ; test_case
            "Resume round trip: Connected → blip → Backoff → Hello → \
             Op_resume → RESUMED → Connected"
            `Quick test_resume_round_trip_to_connected
        ; test_case
            "Wss_closed from Connected emits Close_wss (conn_ref cleanup)"
            `Quick test_wss_closed_emits_close_wss
        ; test_case
            "Wss_closed from Awaiting_hello emits Close_wss"
            `Quick test_wss_closed_emits_close_wss_from_awaiting_hello
        ; test_case
            "Awaiting_hello timeout escapes to Reconnect_pending"
            `Quick test_awaiting_hello_timeout_escapes_to_reconnect
        ; test_case
            "Hello_timeout emits Close_wss and Schedule_backoff"
            `Quick test_hello_timeout_emits_close_wss_and_backoff
        ; test_case
            "Awaiting_hello before timeout stays in Awaiting_hello"
            `Quick test_awaiting_hello_before_timeout_stays
        ] )
    ; ( "thread decode"
      , [ test_case "THREAD_CREATE with id + parent_id => Thread_tracked" `Quick
            test_decode_thread_create
        ; test_case "THREAD_CREATE missing parent_id => Ignored" `Quick
            test_decode_thread_create_missing_fields
        ; test_case "GUILD_CREATE with threads => Threads_bulk_tracked" `Quick
            test_decode_guild_create_with_threads
        ; test_case "GUILD_CREATE without threads => Ignored" `Quick
            test_decode_guild_create_without_threads
        ; test_case "THREAD_UPDATE decodes same as THREAD_CREATE" `Quick
            test_decode_thread_update_same_as_create
        ; test_case "THREAD_DELETE => Thread_removed" `Quick
            test_decode_thread_delete
        ; test_case "THREAD_DELETE missing id => Ignored" `Quick
            test_decode_thread_delete_missing_id
        ; test_case "THREAD_UPDATE archived=true => Thread_removed" `Quick
            test_decode_thread_update_archived
        ; test_case "THREAD_UPDATE archived=false => Thread_tracked" `Quick
            test_decode_thread_update_active_still_tracked
        ] )
    ; ( "thread tracking + Mention_or_thread policy"
      , [ test_case
            "THREAD_CREATE dispatch updates thread_parents + emits event"
            `Quick test_step_thread_create_updates_registry
        ; test_case
            "GUILD_CREATE bulk tracks all threads"
            `Quick test_step_guild_create_bulk_tracks_threads
        ; test_case
            "Mention_or_thread: regular channel without mention => suppressed"
            `Quick test_policy_mention_or_thread_regular_channel_requires_mention
        ; test_case
            "Mention_or_thread: regular channel with mention => passes"
            `Quick test_policy_mention_or_thread_regular_channel_with_mention_passes
        ; test_case
            "Mention_or_thread: unknown thread => suppressed"
            `Quick test_policy_mention_or_thread_unknown_thread_still_requires_mention
        ; test_case
            "Mention_or_thread: reaction is record-only"
            `Quick test_policy_mention_or_thread_reaction_is_record_only
        ; test_case
            "Mention_only: ignores is_thread (no auto-respond in threads)"
            `Quick test_policy_mention_only_ignores_thread
        ; test_case
            "thread_parents survives reconnect cycle"
            `Quick test_thread_registry_survives_reconnect
        ; test_case
            "THREAD_DELETE removes from thread_parents"
            `Quick test_step_thread_delete_removes_from_registry
        ; test_case
            "THREAD_UPDATE archived=true removes from thread_parents"
            `Quick test_step_thread_update_archived_removes_from_registry
        ; test_case
            "THREAD_DELETE for unknown thread is a no-op"
            `Quick test_step_thread_delete_unknown_is_noop
        ] )
    ; ( "same phase"
      , [ test_case "a new sequence number is the same phase" `Quick
            test_same_phase_ignores_sequence_numbers
        ] )
    ]
