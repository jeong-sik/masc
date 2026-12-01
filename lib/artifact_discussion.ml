open Result.Syntax

type anchor =
  { block : Draft_block.Block_id.t
  ; quote : string
  ; prefix : string
  ; suffix : string
  }

let equal_anchor a b =
  Draft_block.Block_id.equal a.block b.block
  && String.equal a.quote b.quote
  && String.equal a.prefix b.prefix
  && String.equal a.suffix b.suffix

type anchor_state =
  | Anchored of { start : int; stop : int }
  | Anchor_lost
  | Anchor_ambiguous of int
  | Block_gone

let equal_anchor_state a b =
  match a with
  | Anchored x ->
    (match b with
     | Anchored y -> x.start = y.start && x.stop = y.stop
     | Anchor_lost | Anchor_ambiguous _ | Block_gone -> false)
  | Anchor_lost ->
    (match b with
     | Anchor_lost -> true
     | Anchored _ | Anchor_ambiguous _ | Block_gone -> false)
  | Anchor_ambiguous x ->
    (match b with
     | Anchor_ambiguous y -> x = y
     | Anchored _ | Anchor_lost | Block_gone -> false)
  | Block_gone ->
    (match b with
     | Block_gone -> true
     | Anchored _ | Anchor_lost | Anchor_ambiguous _ -> false)

(* UTF-8 byte offset -> UTF-16 code unit index. *)
let utf16_offset_of_byte s byte_limit =
  let limit = min (String.length s) (max 0 byte_limit) in
  let rec loop i units =
    if i >= limit then units
    else
      let d = String.get_utf_8_uchar s i in
      let step = max 1 (Uchar.utf_decode_length d) in
      let u = Uchar.utf_decode_uchar d in
      let add = if Uchar.to_int u > 0xFFFF then 2 else 1 in
      loop (i + step) (units + add)
  in
  loop 0 0

let find_all_occurrences ~needle haystack =
  let nlen = String.length needle in
  let hlen = String.length haystack in
  if nlen = 0 || nlen > hlen then []
  else
    let rec loop idx acc =
      if idx + nlen > hlen then List.rev acc
      else if String.sub haystack idx nlen = needle then
        loop (idx + 1) (idx :: acc)
      else loop (idx + 1) acc
    in
    loop 0 []

let has_prefix_at ~src ~idx prefix =
  let plen = String.length prefix in
  plen = 0
  || (idx >= plen && String.equal (String.sub src (idx - plen) plen) prefix)

let has_suffix_at ~src ~after_idx suffix =
  let slen = String.length suffix in
  slen = 0
  || (after_idx + slen <= String.length src
      && String.equal (String.sub src after_idx slen) suffix)

let resolve_anchor_bytes ~block_source (anchor : anchor) =
  match block_source with
  | None -> Error Block_gone
  | Some src ->
    if anchor.quote = "" then Error Anchor_lost
    else
      let qlen = String.length anchor.quote in
      let all = find_all_occurrences ~needle:anchor.quote src in
      (match all with
       | [] -> Error Anchor_lost
       | [ idx ] -> Ok (idx, idx + qlen)
       | _ :: _ :: _ ->
         let both =
           List.filter
             (fun idx ->
                has_prefix_at ~src ~idx anchor.prefix
                && has_suffix_at ~src ~after_idx:(idx + qlen) anchor.suffix)
             all
         in
         (match both with
          | [ idx ] -> Ok (idx, idx + qlen)
          | _ :: _ :: _ -> Error (Anchor_ambiguous (List.length both))
          | [] ->
            let either =
              List.filter
                (fun idx ->
                   (anchor.prefix <> "" && has_prefix_at ~src ~idx anchor.prefix)
                   || (anchor.suffix <> ""
                       && has_suffix_at ~src ~after_idx:(idx + qlen) anchor.suffix))
                all
            in
            (match either with
             | [ idx ] -> Ok (idx, idx + qlen)
             | _ -> Error (Anchor_ambiguous (List.length all)))))

let resolve_anchor ~block_source anchor =
  match block_source with
  | None -> Block_gone
  | Some src ->
    (match resolve_anchor_bytes ~block_source:(Some src) anchor with
     | Ok (byte_start, byte_stop) ->
       Anchored
         { start = utf16_offset_of_byte src byte_start
         ; stop = utf16_offset_of_byte src byte_stop
         }
     | Error state -> state)

let apply_proposal_to_source ~block_source anchor ~proposal =
  match resolve_anchor_bytes ~block_source:(Some block_source) anchor with
  | Error state -> Error state
  | Ok (byte_start, byte_stop) ->
    let before = String.sub block_source 0 byte_start in
    let after =
      String.sub block_source byte_stop (String.length block_source - byte_stop)
    in
    Ok (before ^ proposal ^ after)

type mention_receipt =
  { keeper : Keeper_id.Keeper_name.t
  ; request_id : string
  }

let equal_mention_receipt a b =
  Keeper_id.Keeper_name.equal a.keeper b.keeper
  && String.equal a.request_id b.request_id

type command =
  | Comment of
      { anchor : anchor
      ; body : Draft_block.inline
      ; proposal : string option
      }
  | Reply of { thread_id : string; body : Draft_block.inline }
  | Resolve of string
  | Reopen of string
  | Accept of string
  | Reject of string

let equal_string_option a b =
  match a, b with
  | None, None -> true
  | Some x, Some y -> String.equal x y
  | None, Some _ | Some _, None -> false

let equal_command a b =
  match a with
  | Comment x ->
    (match b with
     | Comment y ->
       equal_anchor x.anchor y.anchor
       && Draft_block.equal_inline x.body y.body
       && equal_string_option x.proposal y.proposal
     | Reply _ | Resolve _ | Reopen _ | Accept _ | Reject _ -> false)
  | Reply x ->
    (match b with
     | Reply y ->
       String.equal x.thread_id y.thread_id
       && Draft_block.equal_inline x.body y.body
     | Comment _ | Resolve _ | Reopen _ | Accept _ | Reject _ -> false)
  | Resolve x ->
    (match b with
     | Resolve y -> String.equal x y
     | Comment _ | Reply _ | Reopen _ | Accept _ | Reject _ -> false)
  | Reopen x ->
    (match b with
     | Reopen y -> String.equal x y
     | Comment _ | Reply _ | Resolve _ | Accept _ | Reject _ -> false)
  | Accept x ->
    (match b with
     | Accept y -> String.equal x y
     | Comment _ | Reply _ | Resolve _ | Reopen _ | Reject _ -> false)
  | Reject x ->
    (match b with
     | Reject y -> String.equal x y
     | Comment _ | Reply _ | Resolve _ | Reopen _ | Accept _ -> false)

let mentions_of_command = function
  | Comment { body; _ } | Reply { body; _ } ->
    Draft_block.mentions_of_inline body
  | Resolve _ | Reopen _ | Accept _ | Reject _ -> []

type request =
  { id : string
  ; command : command
  }

type event =
  | Command of
      { request : request
      ; actor : string
      ; at : string
      ; mentions : mention_receipt list
      ; applied_revision : int option
      }
  | Answered of
      { thread_id : string
      ; draft_revision : int
      ; actor : string
      ; at : string
      }

type status = Open | Resolved
type proposal_status = No_proposal | Pending | Accepted | Rejected

type reply =
  { id : string
  ; actor : string
  ; at : string
  ; body : Draft_block.inline
  ; mentions : mention_receipt list
  }

type answer =
  { draft_revision : int
  ; actor : string
  ; at : string
  }

type thread =
  { id : string
  ; anchor : anchor
  ; author : string
  ; created_at : string
  ; body : Draft_block.inline
  ; mentions : mention_receipt list
  ; proposal : string option
  ; proposal_status : proposal_status
  ; applied_revision : int option
  ; status : status
  ; replies : reply list
  ; answers : answer list
  }

let valid_utf8 label value =
  if String.is_valid_utf_8 value then Ok ()
  else Error (label ^ " must be valid UTF-8")

let valid_nonblank label value =
  if String.trim value <> "" && String.is_valid_utf_8 value then Ok ()
  else Error (label ^ " must be nonblank UTF-8")

let valid_inline_nonblank label inline =
  let text = Draft_block.inline_to_string inline in
  valid_nonblank label text

let valid_request_id label value =
  if Result.is_ok (Draft_block.Draft_request_id.of_string value) then Ok ()
  else Error (label ^ " must be a canonical lowercase UUIDv7")

let validate_anchor (a : anchor) =
  let* () =
    if a.quote <> "" && String.is_valid_utf_8 a.quote then Ok ()
    else Error "comment anchor quote must be non-empty UTF-8"
  in
  let* () = valid_utf8 "comment anchor prefix" a.prefix in
  valid_utf8 "comment anchor suffix" a.suffix

let validate_request (request : request) =
  let* () = valid_request_id "discussion request id" request.id in
  match request.command with
  | Comment { anchor; body; proposal } ->
    let* () = validate_anchor anchor in
    let* () = valid_inline_nonblank "comment body" body in
    (match proposal with
     | None -> Ok ()
     | Some text -> valid_utf8 "comment proposal" text)
  | Reply { thread_id; body } ->
    let* () = valid_request_id "thread_id" thread_id in
    valid_inline_nonblank "reply body" body
  | Resolve thread_id | Reopen thread_id | Accept thread_id | Reject thread_id ->
    valid_request_id "thread_id" thread_id

let validate_mentions mentions =
  let rec loop seen = function
    | [] -> Ok ()
    | (m : mention_receipt) :: rest ->
      if List.exists (Keeper_id.Keeper_name.equal m.keeper) seen then
        Error "duplicate mention receipt for keeper"
      else if String.trim m.request_id = "" || not (String.is_valid_utf_8 m.request_id) then
        Error "mention receipt request_id must be nonblank UTF-8"
      else loop (m.keeper :: seen) rest
  in
  loop [] mentions

let replace_thread id update threads =
  let rec loop found acc = function
    | [] -> if found then Ok (List.rev acc) else Error "discussion thread not found"
    | (t : thread) :: rest when String.equal t.id id ->
      let* updated = update t in
      loop true (updated :: acc) rest
    | t :: rest -> loop found (t :: acc) rest
  in
  loop false [] threads

let apply_event (seen_ids, threads) = function
  | Answered { thread_id; draft_revision; actor; at } ->
    let* () = valid_request_id "thread_id" thread_id in
    let* () = valid_nonblank "actor" actor in
    let* () = valid_nonblank "at" at in
    let* () =
      if draft_revision >= 1 then Ok ()
      else Error "answered draft_revision must be positive"
    in
    let* threads =
      replace_thread thread_id
        (fun t ->
           Ok
             { t with
               answers = t.answers @ [ { draft_revision; actor; at } ]
             })
        threads
    in
    Ok (seen_ids, threads)
  | Command { request; actor; at; mentions; applied_revision } ->
    let* () = validate_request request in
    let* () = valid_nonblank "actor" actor in
    let* () = valid_nonblank "at" at in
    let* () = validate_mentions mentions in
    let* () =
      if List.mem request.id seen_ids then
        Error "duplicate discussion request id"
      else Ok ()
    in
    let* threads =
      match request.command with
      | Comment { anchor; body; proposal } ->
        let* () =
          match applied_revision with
          | None -> Ok ()
          | Some _ -> Error "comment cannot carry applied_revision"
        in
        let proposal_status =
          match proposal with None -> No_proposal | Some _ -> Pending
        in
        let thread =
          { id = request.id
          ; anchor
          ; author = actor
          ; created_at = at
          ; body
          ; mentions
          ; proposal
          ; proposal_status
          ; applied_revision = None
          ; status = Open
          ; replies = []
          ; answers = []
          }
        in
        Ok (threads @ [ thread ])
      | Reply { thread_id; body } ->
        let* () =
          match applied_revision with
          | None -> Ok ()
          | Some _ -> Error "reply cannot carry applied_revision"
        in
        replace_thread thread_id
          (fun t ->
             let reply = { id = request.id; actor; at; body; mentions } in
             Ok { t with replies = t.replies @ [ reply ] })
          threads
      | Resolve thread_id ->
        let* () =
          match applied_revision, mentions with
          | None, [] -> Ok ()
          | Some _, _ -> Error "resolve cannot carry applied_revision"
          | None, _ :: _ -> Error "resolve cannot carry mentions"
        in
        replace_thread thread_id
          (fun t ->
             match t.status with
             | Open -> Ok { t with status = Resolved }
             | Resolved -> Error "discussion thread is already resolved")
          threads
      | Reopen thread_id ->
        let* () =
          match applied_revision, mentions with
          | None, [] -> Ok ()
          | Some _, _ -> Error "reopen cannot carry applied_revision"
          | None, _ :: _ -> Error "reopen cannot carry mentions"
        in
        replace_thread thread_id
          (fun t ->
             match t.status with
             | Resolved -> Ok { t with status = Open }
             | Open -> Error "discussion thread is already open")
          threads
      | Accept thread_id ->
        let* rev =
          match applied_revision, mentions with
          | Some r, [] when r >= 1 -> Ok r
          | Some _, [] -> Error "accept requires positive applied_revision"
          | Some _, _ :: _ | None, _ :: _ -> Error "accept cannot carry mentions"
          | None, [] -> Error "accept requires positive applied_revision"
        in
        replace_thread thread_id
          (fun t ->
             match t.proposal, t.proposal_status with
             | Some _, Pending ->
               Ok
                 { t with
                   proposal_status = Accepted
                 ; applied_revision = Some rev
                 ; status = Resolved
                 }
             | None, _ -> Error "discussion thread has no proposal"
             | Some _, (No_proposal | Accepted | Rejected) ->
               Error "discussion proposal is no longer pending")
          threads
      | Reject thread_id ->
        let* () =
          match applied_revision, mentions with
          | None, [] -> Ok ()
          | Some _, _ -> Error "reject cannot carry applied_revision"
          | None, _ :: _ -> Error "reject cannot carry mentions"
        in
        replace_thread thread_id
          (fun t ->
             match t.proposal, t.proposal_status with
             | Some _, Pending -> Ok { t with proposal_status = Rejected }
             | None, _ -> Error "discussion thread has no proposal"
             | Some _, (No_proposal | Accepted | Rejected) ->
               Error "discussion proposal is no longer pending")
          threads
    in
    Ok (request.id :: seen_ids, threads)

let threads events =
  let rec loop state = function
    | [] -> Ok (snd state)
    | event :: rest ->
      let* next = apply_event state event in
      loop next rest
  in
  loop ([], []) events

let find_thread events thread_id =
  let* ts = threads events in
  Ok (List.find_opt (fun (t : thread) -> String.equal t.id thread_id) ts)

let check_thread_exists events thread_id =
  let* found = find_thread events thread_id in
  match found with
  | Some _ -> Ok ()
  | None -> Error ("unknown discussion thread: " ^ thread_id)

let check events ~actor (request : request) =
  let* () = validate_request request in
  let* () = valid_nonblank "actor" actor in
  let existing =
    List.find_opt
      (function
        | Command e -> String.equal e.request.id request.id
        | Answered _ -> false)
      events
  in
  match existing with
  | Some (Command e as ev) ->
    if equal_command e.request.command request.command
       && String.equal e.actor actor
    then Ok (Some ev)
    else Error "discussion request id already used for a different command"
  | Some (Answered _) -> Error "unexpected answered event"
  | None ->
    let synthetic_applied =
      match request.command with
      | Accept _ -> Some 1
      | Comment _ | Reply _ | Resolve _ | Reopen _ | Reject _ -> None
    in
    let* _ =
      threads
        (events
         @ [ Command
               { request
               ; actor
               ; at = "1970-01-01T00:00:00Z"
               ; mentions = []
               ; applied_revision = synthetic_applied
               }
           ])
    in
    Ok None

let append_command events ~actor ~at ~mentions ~applied_revision request =
  let event =
    Command { request; actor; at; mentions; applied_revision }
  in
  let next = events @ [ event ] in
  let* _ = threads next in
  Ok (next, event)

let append_answered events ~thread_id ~draft_revision ~actor ~at =
  let event = Answered { thread_id; draft_revision; actor; at } in
  let next = events @ [ event ] in
  let* _ = threads next in
  Ok (next, event)

(* Strict JSON helpers *)

let exact_object allowed = function
  | `Assoc fields ->
    let names = List.map fst fields in
    if List.length names <> List.length (List.sort_uniq String.compare names) then
      Error "duplicate JSON fields"
    else if List.exists (fun n -> not (List.mem n allowed)) names then
      Error "unknown JSON field"
    else Ok fields
  | _ -> Error "expected a JSON object"

let req_string key fields =
  match List.assoc_opt key fields with
  | Some (`String s) -> Ok s
  | _ -> Error (key ^ " must be a string")

let opt_string key fields =
  match List.assoc_opt key fields with
  | None | Some `Null -> Ok None
  | Some (`String s) -> Ok (Some s)
  | Some _ -> Error (key ^ " must be a string or null")

let req_int key fields =
  match List.assoc_opt key fields with
  | Some (`Int n) -> Ok n
  | _ -> Error (key ^ " must be an integer")

let opt_int key fields =
  match List.assoc_opt key fields with
  | None | Some `Null -> Ok None
  | Some (`Int n) -> Ok (Some n)
  | Some _ -> Error (key ^ " must be an integer or null")

let anchor_to_json (a : anchor) =
  `Assoc
    [ "block", `String (Draft_block.Block_id.to_string a.block)
    ; "quote", `String a.quote
    ; "prefix", `String a.prefix
    ; "suffix", `String a.suffix
    ]

let anchor_of_json json =
  let* fields = exact_object [ "block"; "quote"; "prefix"; "suffix" ] json in
  let* block_raw = req_string "block" fields in
  let* block = Draft_block.Block_id.of_string block_raw in
  let* quote = req_string "quote" fields in
  let* prefix =
    match List.assoc_opt "prefix" fields with
    | None -> Ok ""
    | Some (`String s) -> Ok s
    | Some _ -> Error "prefix must be a string"
  in
  let* suffix =
    match List.assoc_opt "suffix" fields with
    | None -> Ok ""
    | Some (`String s) -> Ok s
    | Some _ -> Error "suffix must be a string"
  in
  let a = { block; quote; prefix; suffix } in
  let* () = validate_anchor a in
  Ok a

let anchor_state_to_json = function
  | Anchored { start; stop } ->
    `Assoc
      [ "state", `String "anchored"
      ; "start", `Int start
      ; "stop", `Int stop
      ]
  | Anchor_lost -> `Assoc [ "state", `String "anchor_lost" ]
  | Anchor_ambiguous count ->
    `Assoc [ "state", `String "anchor_ambiguous"; "matches", `Int count ]
  | Block_gone -> `Assoc [ "state", `String "block_gone" ]

let mention_receipt_to_json (m : mention_receipt) =
  `Assoc
    [ "keeper", `String (Keeper_id.Keeper_name.to_string m.keeper)
    ; "request_id", `String m.request_id
    ]

let mention_receipt_of_json json =
  let* fields = exact_object [ "keeper"; "request_id" ] json in
  let* keeper_raw = req_string "keeper" fields in
  let* keeper = Keeper_id.Keeper_name.of_string keeper_raw in
  let* request_id = req_string "request_id" fields in
  let* () = valid_nonblank "request_id" request_id in
  Ok { keeper; request_id }

let command_to_json = function
  | Comment { anchor; body; proposal } ->
    `Assoc
      ([ "kind", `String "comment"
       ; "anchor", anchor_to_json anchor
       ; "body", Draft_block.inline_to_json body
       ]
       @ match proposal with
         | None -> []
         | Some text -> [ "proposal", `String text ])
  | Reply { thread_id; body } ->
    `Assoc
      [ "kind", `String "reply"
      ; "thread_id", `String thread_id
      ; "body", Draft_block.inline_to_json body
      ]
  | Resolve thread_id ->
    `Assoc [ "kind", `String "resolve"; "thread_id", `String thread_id ]
  | Reopen thread_id ->
    `Assoc [ "kind", `String "reopen"; "thread_id", `String thread_id ]
  | Accept thread_id ->
    `Assoc [ "kind", `String "accept"; "thread_id", `String thread_id ]
  | Reject thread_id ->
    `Assoc [ "kind", `String "reject"; "thread_id", `String thread_id ]

let decode_command ~decode_inline json =
  match json with
  | `Assoc fields ->
    let* kind = req_string "kind" fields in
    (match kind with
     | "comment" ->
       let* fields =
         exact_object [ "kind"; "anchor"; "body"; "proposal" ] json
       in
       let* anchor_json =
         match List.assoc_opt "anchor" fields with
         | Some j -> Ok j
         | None -> Error "comment requires anchor"
       in
       let* anchor = anchor_of_json anchor_json in
       let* body_json =
         match List.assoc_opt "body" fields with
         | Some j -> Ok j
         | None -> Error "comment requires body"
       in
       let* body = decode_inline body_json in
       let* proposal = opt_string "proposal" fields in
       Ok (Comment { anchor; body; proposal })
     | "reply" ->
       let* fields = exact_object [ "kind"; "thread_id"; "body" ] json in
       let* thread_id = req_string "thread_id" fields in
       let* body_json =
         match List.assoc_opt "body" fields with
         | Some j -> Ok j
         | None -> Error "reply requires body"
       in
       let* body = decode_inline body_json in
       Ok (Reply { thread_id; body })
     | "resolve" ->
       let* fields = exact_object [ "kind"; "thread_id" ] json in
       let* thread_id = req_string "thread_id" fields in
       Ok (Resolve thread_id)
     | "reopen" ->
       let* fields = exact_object [ "kind"; "thread_id" ] json in
       let* thread_id = req_string "thread_id" fields in
       Ok (Reopen thread_id)
     | "accept" ->
       let* fields = exact_object [ "kind"; "thread_id" ] json in
       let* thread_id = req_string "thread_id" fields in
       Ok (Accept thread_id)
     | "reject" ->
       let* fields = exact_object [ "kind"; "thread_id" ] json in
       let* thread_id = req_string "thread_id" fields in
       Ok (Reject thread_id)
     | _ -> Error ("unknown discussion command kind: " ^ kind))
  | _ -> Error "discussion command must be a JSON object"

let decode_request ~decode_inline json =
  let* fields = exact_object [ "id"; "command" ] json in
  let* id = req_string "id" fields in
  let* cmd_json =
    match List.assoc_opt "command" fields with
    | Some j -> Ok j
    | None -> Error "discussion request requires command"
  in
  let* command = decode_command ~decode_inline cmd_json in
  let request = { id; command } in
  let* () = validate_request request in
  Ok request

let request_to_json (r : request) =
  `Assoc [ "id", `String r.id; "command", command_to_json r.command ]

let request_of_json json =
  decode_request ~decode_inline:Draft_block.inline_of_json json

let request_of_author_json ~is_keeper json =
  let decode_inline = function
    | `String text ->
      if not (String.is_valid_utf_8 text) then
        Error "inline text must be valid UTF-8"
      else Ok (Draft_block.parse_inline ~is_keeper text)
    | other -> Draft_block.inline_of_json other
  in
  decode_request ~decode_inline json

let event_to_json = function
  | Command { request; actor; at; mentions; applied_revision } ->
    `Assoc
      ([ "event_kind", `String "command"
       ; "request", request_to_json request
       ; "actor", `String actor
       ; "at", `String at
       ; "mentions", `List (List.map mention_receipt_to_json mentions)
       ]
       @ match applied_revision with
         | None -> []
         | Some r -> [ "applied_revision", `Int r ])
  | Answered { thread_id; draft_revision; actor; at } ->
    `Assoc
      [ "event_kind", `String "answered"
      ; "thread_id", `String thread_id
      ; "draft_revision", `Int draft_revision
      ; "actor", `String actor
      ; "at", `String at
      ]

let list_map_result f xs =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | x :: rest ->
      let* y = f x in
      loop (y :: acc) rest
  in
  loop [] xs

let event_of_json json =
  match json with
  | `Assoc fields ->
    let* kind = req_string "event_kind" fields in
    (match kind with
     | "command" ->
       let* fields =
         exact_object
           [ "event_kind"; "request"; "actor"; "at"; "mentions"; "applied_revision" ]
           json
       in
       let* req_json =
         match List.assoc_opt "request" fields with
         | Some j -> Ok j
         | None -> Error "discussion event requires request"
       in
       let* request = request_of_json req_json in
       let* actor = req_string "actor" fields in
       let* at = req_string "at" fields in
       let* mentions =
         match List.assoc_opt "mentions" fields with
         | None -> Ok []
         | Some (`List items) -> list_map_result mention_receipt_of_json items
         | Some _ -> Error "mentions must be an array"
       in
       let* applied_revision = opt_int "applied_revision" fields in
       let* () = valid_nonblank "actor" actor in
       let* () = valid_nonblank "at" at in
       let* () = validate_mentions mentions in
       Ok (Command { request; actor; at; mentions; applied_revision })
     | "answered" ->
       let* fields =
         exact_object [ "event_kind"; "thread_id"; "draft_revision"; "actor"; "at" ] json
       in
       let* thread_id = req_string "thread_id" fields in
       let* draft_revision = req_int "draft_revision" fields in
       let* actor = req_string "actor" fields in
       let* at = req_string "at" fields in
       let* () = valid_request_id "thread_id" thread_id in
       let* () = valid_nonblank "actor" actor in
       let* () = valid_nonblank "at" at in
       if draft_revision < 1 then Error "answered draft_revision must be positive"
       else Ok (Answered { thread_id; draft_revision; actor; at })
     | _ -> Error ("unknown discussion event_kind: " ^ kind))
  | _ -> Error "discussion event must be a JSON object"

let events_to_json events = `List (List.map event_to_json events)

let events_of_json = function
  | `List items ->
    let* events = list_map_result event_of_json items in
    let* _ = threads events in
    Ok events
  | _ -> Error "discussion events must be an array"

let status_to_string = function Open -> "open" | Resolved -> "resolved"

let proposal_status_to_string = function
  | No_proposal -> "none"
  | Pending -> "pending"
  | Accepted -> "accepted"
  | Rejected -> "rejected"

let mention_with_status ~mention_statuses (m : mention_receipt) =
  let base =
    [ "keeper", `String (Keeper_id.Keeper_name.to_string m.keeper)
    ; "request_id", `String m.request_id
    ]
  in
  let extra =
    match List.assoc_opt m.request_id mention_statuses with
    | None -> []
    | Some delivery -> [ "delivery", delivery ]
  in
  `Assoc (base @ extra)

let reply_to_json ~mention_statuses (r : reply) =
  `Assoc
    [ "id", `String r.id
    ; "actor", `String r.actor
    ; "at", `String r.at
    ; "body", Draft_block.inline_to_json r.body
    ; "body_text", `String (Draft_block.inline_to_string r.body)
    ; "mentions", `List (List.map (mention_with_status ~mention_statuses) r.mentions)
    ]

let answer_to_json (a : answer) =
  `Assoc
    [ "draft_revision", `Int a.draft_revision
    ; "actor", `String a.actor
    ; "at", `String a.at
    ]

let thread_to_json ?anchor_state ?(mention_statuses = []) (t : thread) =
  `Assoc
    ([ "id", `String t.id
     ; "anchor", anchor_to_json t.anchor
     ; "author", `String t.author
     ; "created_at", `String t.created_at
     ; "body", Draft_block.inline_to_json t.body
     ; "body_text", `String (Draft_block.inline_to_string t.body)
     ; "mentions", `List (List.map (mention_with_status ~mention_statuses) t.mentions)
     ; "proposal", (match t.proposal with None -> `Null | Some p -> `String p)
     ; "proposal_status", `String (proposal_status_to_string t.proposal_status)
     ; "applied_revision",
       (match t.applied_revision with None -> `Null | Some r -> `Int r)
     ; "status", `String (status_to_string t.status)
     ; "replies", `List (List.map (reply_to_json ~mention_statuses) t.replies)
     ; "answers", `List (List.map answer_to_json t.answers)
     ]
     @ match anchor_state with
       | None -> []
       | Some state -> [ "anchor_state", anchor_state_to_json state ])
