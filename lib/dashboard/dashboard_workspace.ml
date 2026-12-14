let clamp_limit limit = Server_utils.clamp ~min_v:1 ~max_v:200 limit
let workspace_id = "workspace"
let workspace_name = "Workspace timeline"

let take = List.take

let unique_preserving_order xs =
  let rec loop seen acc = function
    | [] -> List.rev acc
    | x :: rest when List.mem x seen -> loop seen acc rest
    | x :: rest -> loop (x :: seen) (x :: acc) rest
  in
  loop [] [] xs
;;

(* Use the destinations committed by the producer. The text may include
   code spans, an overridden name or a quoted recipient, or it may have
   been rewritten by a task-cache signal. *)
let mentions_of_message (msg : Masc_domain.message) =
  match msg.workspace_only, String_util.option_trim msg.mention with
  | true, _ | false, None -> []
  | false, Some primary ->
    (match msg.routing with
     | Masc_domain.Resolve_mentions names -> unique_preserving_order (primary :: names)
     | Exact_keeper | Routing_unrecorded -> [ primary ])
;;

let message_id (msg : Masc_domain.message) = Printf.sprintf "msg-%09d" msg.seq

(* The session messages [Workspace_lifecycle] writes are hidden. Every other
   kind, and a type this build does not write, is shown. *)
let is_workspace_message (msg : Masc_domain.message) =
  match Masc_domain.message_kind_of_string msg.msg_type with
  | Some
      ( Masc_domain.Msg_session_bound
      | Masc_domain.Msg_session_rebound
      | Masc_domain.Msg_session_ended ) -> false
  | Some (Masc_domain.Msg_broadcast | Masc_domain.Msg_cache_invalidated) | None -> true
;;

(* A context recipient can see this message even if the primary mention
   was rejected. Keep the receipt with the address that owns it. *)
let mention_receipt (msg : Masc_domain.message) =
  [ "primary_mention", Json_util.string_opt_to_json msg.mention
  ; "mention_delivery", `String (Masc_domain.message_mention_delivery_to_string msg.mention_delivery)
  ]
;;

let message_json (msg : Masc_domain.message) =
  let body = msg.content in
  let mentions = mentions_of_message msg in
  let base =
    [ "id", `String (message_id msg)
    ; "request_id", `String msg.request_id
    ; "workspace_only", `Bool msg.workspace_only
    ; "workspace_id", `String workspace_id
    ; "ts", `String msg.timestamp
    ; "sender", `String msg.from_agent
    ; "type", `String msg.msg_type
    ; "body", `String body
    ; "mentions", `List (List.map (fun target -> `String target) mentions)
    ; ("expires_at", Json_util.float_opt_to_json msg.expires_at)
    ]
  in
  `Assoc (mention_receipt msg @ base)
;;

(* The cut moves back to a UTF-8 character boundary so a Korean message does
   not reach the mention inbox ending in U+FFFD. The full text stays in the
   message's [body]. *)
let snippet text =
  let text = String.trim text in
  let max_len = 160 in
  let suffix = "..." in
  if String.length text <= max_len
  then text
  else String_util.utf8_prefix ~max_bytes:(max_len - String.length suffix) text ^ suffix
;;

let mention_matches ?me mentions =
  match Option.map String.trim me with
  | Some target when target <> "" -> List.exists (String.equal target) mentions
  | _ -> mentions <> []
;;

let mention_inbox_json ?me (msg : Masc_domain.message) =
  let mentions = mentions_of_message msg in
  if not (mention_matches ?me mentions)
  then None
  else
    Some
      (`Assoc (mention_receipt msg @
          [ "message_id", `String (message_id msg)
          ; "request_id", `String msg.request_id
          ; "workspace_id", `String workspace_id
          ; "ts", `String msg.timestamp
          ; "sender", `String msg.from_agent
          ; "snippet", `String (snippet msg.content)
          ]))
;;

let active_agent_names config =
  if not (Workspace.is_initialized config)
  then []
  else (
    try
      (* Use [get_active_agents] (filtered to currently-active agents)
         instead of [get_agents_raw] which also returned tombstones /
         left agents. The function name and the workspace participants
         contract both expect "active only". *)
      Workspace.get_active_agents config
      |> List.map (fun (agent : Masc_domain.agent) -> agent.name)
    with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | _ -> [])
;;

let workspace_json ~config messages =
  let participants =
    let senders = List.map (fun (msg : Masc_domain.message) -> msg.from_agent) messages in
    let mentions = messages |> List.concat_map mentions_of_message in
    active_agent_names config @ senders @ mentions |> unique_preserving_order
  in
  let last_message_at =
    match messages with
    | latest :: _ -> `String latest.timestamp
    | [] -> `Null
  in
  `Assoc
    [ "id", `String workspace_id
    ; "name", `String workspace_name
    ; "participants", `List (List.map (fun name -> `String name) participants)
    ; "last_message_at", last_message_at
    ]
;;

let compute_json ~config ?me ~posted_only ~limit () =
  let recent_desc =
    (* [limit] workspace messages, not [limit] messages of which some are
       workspace ones. The old form asked for five times as many and hoped the
       filter left enough; it left none whenever direct messages dominated. *)
    Workspace.get_messages_matching config ~since_seq:0 ~limit
      ~keep:(fun message ->
        is_workspace_message message
        && (not posted_only || Workspace.is_posted_message message))
  in
  let timeline = List.rev recent_desc in
  let messages_json = List.map message_json timeline in
  let mentions_inbox =
    recent_desc |> List.filter_map (mention_inbox_json ?me) |> take limit
  in
  `Assoc
    [ "generated_at", `String (Masc_domain.now_iso ())
    ; "limit", `Int limit
    ; ( "me", Json_util.string_opt_to_json me )
    ; "workspace", workspace_json ~config recent_desc
    ; "messages", `List messages_json
    ; "mentions_inbox", `List mentions_inbox
    ]
;;

let cache_prefix config =
  let path = config.Workspace.base_path in
  Printf.sprintf "dashboard.workspace:%d:%s;" (String.length path) path
;;

let invalidate config =
  Dashboard_cache.invalidate_prefix (cache_prefix config)
;;

(* A second cache around the projection can refill the HTTP response from
   stale rows after a commit. Keep the scan and encoding on the same worker. *)
let payload ~config ?me ?(posted_only = false) ~limit ~ttl () =
  let limit = clamp_limit limit in
  let me_key =
    match me with
    | None -> "none"
    | Some actor -> Printf.sprintf "some:%d:%s" (String.length actor) actor
  in
  let key = Printf.sprintf "%s%b;%d;%s" (cache_prefix config) posted_only limit me_key in
  Dashboard_cache.get_or_compute_payload ~preparation:Http_encodings key ~ttl
    (Pool_work.cpu ~name:__FUNCTION__ (fun () -> compute_json ~config ?me ~posted_only ~limit ()))
;;

let json ~config ?me ?posted_only ~limit () =
  (payload ~config ?me ?posted_only ~limit ~ttl:5.0 ()).json
;;
