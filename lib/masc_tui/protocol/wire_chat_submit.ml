open Wire_common

let keeper_chat_stream_path = "/api/v1/keepers/chat/stream"

type chat_origin =
  | Origin_bare
  | Origin_connector of string

type submit_mode =
  | Follow_up
  | Steer of {
      control_token : string;
      operation_id : string;
    }
  | Steer_autonomous_turn of {
      control_token : string;
      interrupt_token : string;
    }

type chat_attachment = Wire_attachment.t

type chat_submit_request = {
  request_id : string;
  keeper_name : string;
  message : string;
  origin : chat_origin;
  mode : submit_mode;
  turn_instructions : string option;
  since_seq : int option;
  attachments : chat_attachment list;
}

let encode_chat_submit_request req =
  (* Strict allowlist in [server_keeper_chat_request.ml]:
     [request_id; name; message; turn_instructions; channel; attachments;
     since_seq; admission_intent]. *)
  let channel_field =
    match req.origin with
    | Origin_bare -> []
    | Origin_connector ch -> [ ("channel", `String ch) ]
  in
  let admission_field =
    match req.mode with
    | Follow_up -> []
    | Steer { control_token; operation_id } ->
        [
          ( "admission_intent"
          , `Assoc
              [
                ("kind", `String "interactive");
                ("control_token", `String control_token);
                ("interrupt_token", `Null);
                ("operation_id", `String operation_id);
              ] );
        ]
    | Steer_autonomous_turn { control_token; interrupt_token } ->
        [
          ( "admission_intent"
          , `Assoc
              [
                ("kind", `String "interactive");
                ("control_token", `String control_token);
                ("interrupt_token", `String interrupt_token);
                ("operation_id", `Null);
              ] );
        ]
  in
  let instructions_field =
    match req.turn_instructions with
    | None -> []
    | Some instr -> [ ("turn_instructions", `String instr) ]
  in
  let since_seq_field =
    match req.since_seq with
    | None -> []
    | Some s -> [ ("since_seq", `Int s) ]
  in
  let attachments_field =
    match req.attachments with
    | [] -> []
    | items ->
        let text_blocks =
          if String.equal (String.trim req.message) "" then []
          else [ `Assoc [ ("type", `String "text"); ("text", `String req.message) ] ]
        in
        let att_blocks = List.map Wire_attachment.encode_user_block items in
        [
          ("user_blocks", `List (text_blocks @ att_blocks));
          ("attachments", `List (List.map Wire_attachment.encode_attachment_ref items));
        ]
  in
  `Assoc
    ([
       ("request_id", `String req.request_id);
       ("name", `String req.keeper_name);
       ("message", `String req.message);
     ]
    @ channel_field @ instructions_field @ since_seq_field @ admission_field
    @ attachments_field)
