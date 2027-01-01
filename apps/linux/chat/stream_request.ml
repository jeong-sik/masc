type t = Keeper_chat_wire_t.keeper_chat_stream_request

let make ~keeper ~request_id ~message : t =
  {
    request_id;
    name = keeper;
    message = Some message;
    user_blocks = None;
    turn_instructions = None;
    reply_mode = None;
    surface_context = None;
    channel = None;
    channel_user_id = None;
    channel_user_name = None;
    channel_workspace_id = None;
    attachments = None;
    since_seq = None;
    admission_intent = None;
  }

let body (request : t) ~since_seq =
  Keeper_chat_wire_j.string_of_keeper_chat_stream_request { request with since_seq }

(* atdgen's reader reads one value and ignores what follows it; Yojson's
   from_string takes exactly one. *)
let of_body body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error message -> Error message
  | _ -> (
    match Keeper_chat_wire_j.keeper_chat_stream_request_of_string body with
    | request -> Ok request
    | exception Atdgen_runtime.Oj_run.Error message -> Error message
    | exception Yojson.Json_error message -> Error message)
