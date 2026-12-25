module S = Discord_gateway_state

let has_emit_ready ~session_id effects =
  List.exists
    (function
      | S.Emit_event (S.Ready { session_id = sid; _ }) ->
        String.equal sid session_id
      | _ -> false)
    effects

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

let dispatch_frame ~event_name ~payload ~seq : S.frame =
  { op = S.Op_dispatch
  ; s = Some seq
  ; t = Some event_name
  ; d = payload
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

let has_emit_threads_bulk_tracked effects =
  List.exists
    (function S.Emit_event (S.Threads_bulk_tracked _) -> true | _ -> false)
    effects
