type turn = Ping | Skill

type action = Echo | List_skills | Read of string | Invalid
type delivery = No_delivery | Delivered | Late
type receipt =
  { turn : turn option
  ; action : action
  ; call_id : string
  ; success : bool
  ; expected : string option
  ; delivery : delivery Atomic.t
  }

type t =
  { skills_root : string
  ; skill : string
  ; nonce : string
  ; current : turn option Atomic.t
  ; lock : Stdlib.Mutex.t
  ; mutable calls : receipt list
  }

let create ~skills_root ~skill =
  { skills_root; skill; nonce=Random_id.uuid_v7 (); current=Atomic.make None
  ; lock=Stdlib.Mutex.create (); calls=[] }

let skills_root t = t.skills_root
let nonce t = t.nonce

let model = function
  | None -> Runtime_acp_driver.keep_cli_default
  | Some id -> Runtime_acp_driver.model_selection_of_string id

let same_session ~opened ~first ~second =
  String.trim opened <> "" && String.equal opened first && String.equal opened second

let prompt t ~server = function
  | Ping ->
    Printf.sprintf
      "Call masc_probe_ping on the %s MCP server with {\"nonce\":%S}. Reply only with its exact result."
      server t.nonce
  | Skill ->
    Printf.sprintf
      "In this session call keeper_skill on the %s MCP server with {\"action\":\"read\",\"skill_name\":%s}. Reply only with the exact MASC_READ receipt on the last line of the successful result."
      server (Yojson.Safe.to_string (`String t.skill))

let with_turn t turn f =
  if not (Atomic.compare_and_set t.current None (Some turn)) then
    invalid_arg "a probe turn is already in progress";
  Fun.protect ~finally:(fun () -> Atomic.set t.current None) f

let max_skill_read_chars = 2400
let max_preview_chars = 180

let utf8_prefix_bytes ~max_bytes text =
  let len = String.length text in
  if len <= max_bytes then text
  else
    let rec advance pos =
      if pos >= len then len
      else
        let dec = String.get_utf_8_uchar text pos in
        let step = Uchar.utf_decode_length dec in
        if step <= 0 || pos + step > max_bytes then pos
        else advance (pos + step)
    in
    String.sub text 0 (advance 0)
;;

let truncate_preview text =
  let trimmed = String.trim text in
  let single_line =
    String.map (function '\n' | '\r' | '\t' -> ' ' | c -> c) trimmed
  in
  if String.length single_line <= max_preview_chars
  then single_line
  else utf8_prefix_bytes ~max_bytes:max_preview_chars single_line ^ "..."
;;

let read_file_prefix ~max_chars path =
  try
    let fd = Unix.openfile path [ Unix.O_RDONLY; Unix.O_NONBLOCK; Unix.O_CLOEXEC ] 0 in
    Fun.protect
      ~finally:(fun () -> try Unix.close fd with Unix.Unix_error _ -> ())
      (fun () ->
         let st = Unix.fstat fd in
         if st.Unix.st_kind <> Unix.S_REG
         then Error "not a regular file"
         else (
           let limit = Int.max 0 max_chars + 1 in
           let buf = Buffer.create (Int.min limit 4096) in
           let chunk = Bytes.create (Int.min limit 4096) in
           let rec read_loop remaining =
             if remaining <= 0 then ()
             else
               match Unix.read fd chunk 0 (Int.min remaining (Bytes.length chunk)) with
               | 0 -> ()
               | n ->
                 Buffer.add_subbytes buf chunk 0 n;
                 read_loop (remaining - n)
               | exception Unix.Unix_error (Unix.EINTR, _, _) -> read_loop remaining
           in
           read_loop limit;
           let content = Buffer.contents buf in
           let prefix = utf8_prefix_bytes ~max_bytes:max_chars content in
           if String.trim prefix = "" || not (String.is_valid_utf_8 prefix)
           then Error "No readable skill text"
           else if String.length content <= max_chars then Ok content
           else Ok (prefix ^ "\n...[truncated]")))
  with
  | Sys_error msg -> Error msg
  | Unix.Unix_error (err, fn, _) -> Error (Printf.sprintf "%s: %s" fn (Unix.error_message err))
;;

let list_skills ~skills_root =
  try
    Sys.readdir skills_root
    |> Array.to_list
    |> List.filter (fun entry ->
         let skill_md = Filename.concat (Filename.concat skills_root entry) "SKILL.md" in
         Sys.file_exists skill_md)
    |> List.sort String.compare |> fun names -> Ok names
  with Sys_error _ -> Error "Skill catalog could not be read"
;;

let field key = function
  | `Assoc fields ->
    (match List.filter (fun (name, _) -> String.equal key name) fields with
     | [_, `String value] -> Some value
     | _ -> None)
  | _ -> None

let read_skill ~skills_root skill =
  if skill = "" || skill = "." || skill = ".."
     || String.exists (fun c -> c = '/' || c = '\\' || c = '\x00') skill
  then Error "Invalid or unknown skill"
  else
    Result.bind (list_skills ~skills_root) (fun available ->
      if not (List.mem skill available) then Error "Unknown skill"
      else
        let path = Filename.concat (Filename.concat skills_root skill) "SKILL.md" in
        read_file_prefix ~max_chars:max_skill_read_chars path
        |> Result.map_error (fun _ -> "Skill could not be read"))

let dispatch t ~turn ~name ~arguments =
  let received prefix = prefix ^ Random_id.uuid_v7 () in
  match name with
  | "masc_probe_ping" ->
    if field "nonce" arguments = Some t.nonce then
      let reply = received ("MASC_PONG:" ^ t.nonce ^ ":") in
      Some (Echo, Ok reply, if turn = Some Ping then Some reply else None)
    else Some (Echo, Error "Nonce does not match", None)
  | "keeper_skill" ->
    (match field "action" arguments, field "skill_name" arguments with
     | Some "list", _ ->
       let names = list_skills ~skills_root:t.skills_root in
       Some (List_skills, Result.map (String.concat ", ") names, None)
     | Some "read", Some skill ->
       let result = read_skill ~skills_root:t.skills_root skill in
       (match turn, result with
        | Some Skill, Ok body when String.equal skill t.skill ->
          let receipt = received "MASC_READ:" in
          Some (Read skill, Ok (body ^ "\n" ^ receipt), Some receipt)
        | (Some Ping | Some Skill | None), (Ok _ | Error _) -> Some (Read skill, result, None))
     | _ -> Some (Invalid, Error "Supply an action and a skill name when reading", None))
  | _ -> None

let all t = Stdlib.Mutex.protect t.lock (fun () -> t.calls)

let call_tool t ~name ~call_id ~arguments =
  let turn = Atomic.get t.current in
  match dispatch t ~turn ~name ~arguments with
  | None -> None
  | Some (action, result, expected) ->
    let success = Result.is_ok result in
    let delivery = Atomic.make No_delivery in
    let row = { turn; action; call_id; success; expected; delivery } in
    Stdlib.Mutex.protect t.lock (fun () -> t.calls <- row :: t.calls);
    let delivery_observer () () =
      let state = if turn <> None && Atomic.get t.current = turn then Delivered else Late in
      ignore (Atomic.compare_and_set delivery No_delivery state)
    in
    Some
      { Runtime_official_client_mcp_http.outcome =
          { Runtime_official_client_mcp.success
          ; content = (match result with Ok text | Error text -> text)
          ; content_blocks = None }
      ; delivery_observer
      ; stop=None }

let called t turn =
  List.exists (fun row ->
    row.turn = Some turn &&
    match turn, row.action with
    | Ping, Echo | Skill, (Read _ | List_skills | Invalid) -> true
    | Ping, (Read _ | List_skills | Invalid) | Skill, Echo -> false)
    (all t)

let verified t turn ~stop_reason ~final_message =
  stop_reason = Runtime_acp_protocol.End_turn
  && List.exists (fun row ->
       row.turn = Some turn && row.success && Atomic.get row.delivery = Delivered
       && Option.exists (String.equal (String.trim final_message)) row.expected)
       (all t)

let receipts t =
  let to_json row =
    let tool, action, skill = match row.action with
      | Echo -> "masc_probe_ping", "ping", `Null
      | List_skills -> "keeper_skill", "list", `Null
      | Read skill -> "keeper_skill", "read", `String skill
      | Invalid -> "keeper_skill", "invalid", `Null in
    let delivery = match Atomic.get row.delivery with
      | Delivered -> "delivered" | Late -> "late" | No_delivery -> "unconfirmed" in
    `Assoc
      [ "turn", (match row.turn with None -> `Null | Some Ping -> `Int 1 | Some Skill -> `Int 2)
      ; "call_id", `String row.call_id
      ; "tool", `String tool
      ; "action", `String action
      ; "skill_name", skill
      ; "success", `Bool row.success
      ; "eligible", `Bool (Option.is_some row.expected)
      ; "response", `String delivery ]
  in
  `List (List.rev_map to_json (all t))
