module Wire = Ag_ui_run_input_wire_t
module Wire_j = Ag_ui_run_input_wire_j

type part_kind =
  | Image
  | Audio
  | Video
  | Document
  | Unknown_part of string

type skipped_part = {
  index : int;
  kind : part_kind;
}

type protocol =
  | Exact
  | Unstated
  | Other_minor of string
  | Unreadable of string

type request =
  | Turn of {
      message_id : string;
      text : string;
      skipped : skipped_part list;
    }
  | No_user_message
  | No_text of {
      message_id : string;
      skipped : skipped_part list;
    }

type t = {
  run_id : string;
  protocol : protocol;
  request : request;
}

type rejection =
  | Not_run_agent_input of string
  | Thread_mismatch of {
      expected : string;
      received : string;
    }
  | Other_major of string
  | Resume_present

let ( let* ) = Result.bind
let refuse fmt = Printf.ksprintf (fun detail -> Error (Not_run_agent_input detail)) fmt

(* One JSON value and nothing after it: Yojson.Safe.from_string refuses
   trailing text, which atdgen's string readers do not check. *)
let parse_json body =
  match Yojson.Safe.from_string body with
  | `Assoc fields -> Ok fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    refuse "the body is not a JSON object"
  | exception Yojson.Json_error message -> Error (Not_run_agent_input message)
;;

(* The 1.0 shape, from a body parse_json already accepted. *)
let parse_shape body =
  match Wire_j.run_agent_input_of_string body with
  | input -> Ok input
  | exception Yojson.Json_error message -> Error (Not_run_agent_input message)
  | exception Atdgen_runtime.Oj_run.Error message -> Error (Not_run_agent_input message)
;;

(* A key's last value, as JSON.parse and atdgen's record readers keep it. *)
let field name fields =
  List.fold_left (fun found (key, value) -> if String.equal key name then Some value else found)
    None fields
;;

let is_digit = function
  | '0' .. '9' -> true
  | _ -> false
;;

let major_of version =
  match String.index_opt version '.' with
  | Some dot -> String.sub version 0 dot
  | None -> version
;;

(* "007" -> "7"; "0" stays "0". Compared as text, a major of any length
   cannot overflow an int. *)
let without_leading_zeros digits =
  let length = String.length digits in
  let rec first_nonzero i = if i < length - 1 && digits.[i] = '0' then first_nonzero (i + 1) else i in
  String.sub digits (first_nonzero 0) (length - first_nonzero 0)
;;

(* The major version this path speaks: that of the version RUN_STARTED
   declares. *)
let supported_major = without_leading_zeros (major_of Ag_ui.protocol_version)

(* versioning.md: only the major number decides. *)
let protocol_of = function
  | None | Some `Null -> Ok Unstated
  | Some (`String raw) when String.equal raw Ag_ui.protocol_version -> Ok Exact
  | Some (`String raw) ->
    let major = major_of raw in
    if String.length major = 0 || not (String.for_all is_digit major)
    then Ok (Unreadable raw)
    else if String.equal (without_leading_zeros major) supported_major
    then Ok (Other_minor raw)
    else Error (Other_major raw)
  | Some (`Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) ->
    refuse "protocolVersion is not a string"
;;

let check_resume = function
  | None | Some `Null | Some (`List []) -> Ok ()
  | Some (`List (_ :: _)) -> Error Resume_present
  | Some (`Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _) ->
    refuse "resume is not a list"
;;

let last_user_message messages =
  List.fold_left
    (fun found (message : Wire.message) ->
      match message.role with
      | User -> Some message
      | Developer | System | Assistant | Tool | Activity | Reasoning -> found)
    None
    messages
;;

let part_kind_of_type = function
  | "image" -> Image
  | "audio" -> Audio
  | "video" -> Video
  | "document" -> Document
  | other -> Unknown_part other
;;

(* A part is an object tagged by "type" (UserMessage.content). Only a text
   part must have its own shape; any other is skipped by its type. *)
let part_of_json index = function
  | `Assoc fields ->
    (match field "type" fields with
     | Some (`String "text") ->
       (match field "text" fields with
        | Some (`String text) -> Ok (`Text text)
        | Some _ | None -> refuse "content part %d is a text part without string text" index)
     | Some (`String part_type) -> Ok (`Skipped { index; kind = part_kind_of_type part_type })
     | Some _ | None -> refuse "content part %d has no string type" index)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    refuse "content part %d is not an object" index
;;

(* A user message's content is plain text or an ordered list of parts. *)
let request_of_user (message : Wire.message) =
  let turn texts skipped =
    let text = String.concat "" texts in
    if String.equal (String.trim text) ""
    then No_text { message_id = message.id; skipped }
    else Turn { message_id = message.id; text; skipped }
  in
  match message.content with
  | Some (`String text) -> Ok (turn [ text ] [])
  | Some (`List items) ->
    let* parts =
      List.mapi part_of_json items
      |> List.fold_left
           (fun acc part ->
             let* parts = acc in
             let* part = part in
             Ok (part :: parts))
           (Ok [])
      |> Result.map List.rev
    in
    let texts = List.filter_map (function `Text text -> Some text | `Skipped _ -> None) parts in
    let skipped = List.filter_map (function `Skipped part -> Some part | `Text _ -> None) parts in
    Ok (turn texts skipped)
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _) | None ->
    refuse "user message %s has no text or part-list content" message.id
;;

let interpret ~keeper_name body =
  let* fields = parse_json body in
  let* protocol = protocol_of (field "protocolVersion" fields) in
  let* (input : Wire.run_agent_input) = parse_shape body in
  let expected = Ag_ui.keeper_thread_id keeper_name in
  let* () =
    if String.equal input.thread_id expected
    then Ok ()
    else Error (Thread_mismatch { expected; received = input.thread_id })
  in
  let* () = check_resume (field "resume" fields) in
  let* request =
    match last_user_message input.messages with
    | None -> Ok No_user_message
    | Some message -> request_of_user message
  in
  Ok { run_id = input.run_id; protocol; request }
;;

let rejection_message = function
  | Not_run_agent_input detail -> "the body is not an AG-UI RunAgentInput: " ^ detail
  | Thread_mismatch { expected; received } ->
    Printf.sprintf
      "threadId %S is not this Keeper's conversation; set the client's threadId to %S"
      received
      expected
  | Other_major raw -> Printf.sprintf "protocolVersion %S is not major version 1" raw
  | Resume_present -> "resume is not supported: masc does not interrupt runs"
;;

let operation_id_prefix = "agui-"
let operation_id_digest_length = 32

let operation_id ~submitted_by ~keeper_name ~message_id =
  let key =
    Yojson.Safe.to_string (`List [ `String submitted_by; `String keeper_name; `String message_id ])
  in
  let hex = Agent_core_sha256.(digest_string key |> to_hex) in
  Keeper_operation_id.of_string (operation_id_prefix ^ String.sub hex 0 operation_id_digest_length)
;;
