type question =
  { session_id : string
  ; tool_use_id : string
  ; tool_name : string
  }

type reply =
  | Allow
  | Deny

let json_of_text text =
  match Yojson.Safe.from_string text with
  | json -> Some json
  | exception (Yojson.Json_error _ | Yojson.End_of_input) -> None
;;

let string_field name fields =
  match List.assoc_opt name fields with
  | Some (`String text) -> Some text
  | Some _ | None -> None
;;

let session_id_field = "session_id"
let tool_use_id_field = "tool_use_id"
let tool_name_field = "tool_name"

let question_of_text text =
  match json_of_text text with
  | Some (`Assoc fields) ->
    (match
       ( string_field session_id_field fields
       , string_field tool_use_id_field fields
       , string_field tool_name_field fields )
     with
     | Some session_id, Some tool_use_id, Some tool_name ->
       Some { session_id; tool_use_id; tool_name }
     | (Some _ | None), (Some _ | None), (Some _ | None) -> None)
  | Some _ | None -> None
;;

let question_to_line question =
  Yojson.Safe.to_string
    (`Assoc
        [ session_id_field, `String question.session_id
        ; tool_use_id_field, `String question.tool_use_id
        ; tool_name_field, `String question.tool_name
        ])
;;

let reply_field = "reply"

let reply_word = function
  | Allow -> "allow"
  | Deny -> "deny"
;;

let reply_of_word word =
  List.find_opt (fun reply -> String.equal (reply_word reply) word) [ Allow; Deny ]
;;

let reply_of_text text =
  match json_of_text text with
  | Some (`Assoc [ (field, `String word) ]) when String.equal field reply_field ->
    reply_of_word word
  | Some _ | None -> None
;;

let reply_to_line reply = Yojson.Safe.to_string (`Assoc [ reply_field, `String (reply_word reply) ])

let command ~program ~socket =
  String.concat " " (List.map Filename.quote [ program; socket ])
;;

(* Codex reads status 2 as a refusal, with the reason on standard error, and
   0 as leave to go on (RFC §3.3). *)
let allowed_status = 0
let refused_status = 2

(* The desk answers in one short line. More than this is not its answer. *)
let reply_bound_bytes = 4096

let write_all fd text =
  let bytes = Bytes.of_string text in
  let rec write offset =
    if offset < Bytes.length bytes
    then write (offset + Unix.write fd bytes offset (Bytes.length bytes - offset))
  in
  write 0
;;

(* Everything the desk sends before it closes, or [None] past the bound. *)
let read_reply fd =
  let chunk = Bytes.create reply_bound_bytes in
  let buffer = Buffer.create reply_bound_bytes in
  let rec read () =
    match Unix.read fd chunk 0 (Bytes.length chunk) with
    | 0 -> Some (Buffer.contents buffer)
    | count ->
      Buffer.add_subbytes buffer chunk 0 count;
      if Buffer.length buffer > reply_bound_bytes then None else read ()
  in
  read ()
;;

let unix_detail error call = Printf.sprintf "%s: %s" call (Unix.error_message error)

let ask ~socket question =
  match Unix.socket ~cloexec:true Unix.PF_UNIX Unix.SOCK_STREAM 0 with
  | exception Unix.Unix_error (error, call, _) -> Error (unix_detail error call)
  | fd ->
    (* The line end is the end of the question; the desk answers it and
       closes. The sending side is not shut down first: on macOS that call
       fails with ENOTCONN once the desk has closed, and an answer that
       already arrived would be thrown away. *)
    let answered =
      match
        Unix.connect fd (Unix.ADDR_UNIX socket);
        write_all fd (question_to_line question ^ "\n");
        read_reply fd
      with
      | Some text ->
        (match reply_of_text (String.trim text) with
         | Some reply -> Ok reply
         | None -> Error "the desk's answer could not be read")
      | None -> Error "the desk's answer is longer than an answer"
      | exception Unix.Unix_error (error, call, _) -> Error (unix_detail error call)
    in
    (* The answer is already read; a close that fails changes nothing. *)
    (match Unix.close fd with
     | () -> ()
     | exception Unix.Unix_error (_, _, _) -> ());
    answered
;;

let run ~socket =
  let refuse reason =
    prerr_endline reason;
    refused_status
  in
  (* A desk that closes first then shows as a write error, not as a signal
     that ends the hook with no reason given. *)
  Sys.set_signal Sys.sigpipe Sys.Signal_ignore;
  match question_of_text (In_channel.input_all stdin) with
  | None -> refuse "the walk hook could not read what it was asked"
  | Some question ->
    (match ask ~socket question with
     | Ok Allow -> allowed_status
     | Ok Deny -> refuse "refused by the walk hook"
     | Error detail -> refuse ("the walk hook could not ask MASC: " ^ detail))
;;
