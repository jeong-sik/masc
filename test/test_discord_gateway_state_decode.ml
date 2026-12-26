open Alcotest
open Test_discord_gateway_state_fixture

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

let suites =
  [ ( "primitives"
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
  ]
