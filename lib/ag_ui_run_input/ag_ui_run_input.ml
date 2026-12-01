module Wire = Ag_ui_run_input_wire_t
module Wire_j = Ag_ui_run_input_wire_j

type part_kind =
  | Image
  | Audio
  | Video
  | Document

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

(* atdgen's readers report a malformed or mistyped body with these two. *)
let parse read text =
  match read text with
  | value -> Ok value
  | exception Yojson.Json_error message -> Error (Not_run_agent_input message)
  | exception Atdgen_runtime.Oj_run.Error message -> Error (Not_run_agent_input message)
;;

let is_digit = function
  | '0' .. '9' -> true
  | _ -> false
;;

(* versioning.md: only the major number decides. A major that is not all
   digits is unreadable, so "0x1" or "+1" never reads as 1. *)
let protocol_of = function
  | None -> Ok Unstated
  | Some raw when String.equal raw Ag_ui.protocol_version -> Ok Exact
  | Some raw ->
    let major = List.hd (String.split_on_char '.' raw) in
    if String.length major = 0 || not (String.for_all is_digit major)
    then Ok (Unreadable raw)
    else if int_of_string major = 1
    then Ok (Other_minor raw)
    else Error (Other_major raw)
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

let part_of_json index json =
  parse Wire_j.content_part_of_string (Yojson.Safe.to_string json)
  |> Result.map (fun (part : Wire.content_part) ->
    match part with
    | Text { text } -> `Text text
    | Image _ -> `Skipped { index; kind = Image }
    | Audio _ -> `Skipped { index; kind = Audio }
    | Video _ -> `Skipped { index; kind = Video }
    | Document _ -> `Skipped { index; kind = Document })
;;

(* A user message's content is plain text or an ordered list of parts
   (UserMessage.content). *)
let request_of_user (message : Wire.message) =
  let turn texts skipped =
    match texts with
    | [] -> No_text { message_id = message.id; skipped }
    | _ :: _ -> Turn { message_id = message.id; text = String.concat "" texts; skipped }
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
  | Some _ | None ->
    Error
      (Not_run_agent_input
         (Printf.sprintf "user message %s has no text or part-list content" message.id))
;;

let interpret ~keeper_name body =
  let* (input : Wire.run_agent_input) = parse Wire_j.run_agent_input_of_string body in
  let expected = Ag_ui.keeper_thread_id keeper_name in
  let* () =
    if String.equal input.thread_id expected
    then Ok ()
    else Error (Thread_mismatch { expected; received = input.thread_id })
  in
  let* () =
    match input.resume with
    | None | Some [] -> Ok ()
    | Some (_ :: _) -> Error Resume_present
  in
  let* protocol = protocol_of input.protocol_version in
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
