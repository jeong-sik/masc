let member = Yojson.Safe.Util.member
let string key json = Yojson.Safe.Util.to_string_option (member key json)

let nonblank key json =
  match string key json with
  | Some text when not (Api_common.string_is_blank text) -> Some text
  | Some _ | None -> None
;;

let index key json =
  match Json_util.assoc_member_opt key json with
  | Some (`Int index) -> Json_util.clamp_non_negative index
  | Some (`Intlit digits) ->
    Json_util.clamp_non_negative (Option.value (int_of_string_opt digits) ~default:0)
  | Some (`Null | `Bool _ | `Float _ | `String _ | `Assoc _ | `List _) | None -> 0
;;

(* [None] when the field is no object. *)
let object_field key json =
  match member key json with
  | `Assoc _ as fields -> Some fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
;;

let incomplete_reason response =
  Option.bind (object_field "incomplete_details" response) (string "reason")
;;

let has_custom_tool_call response =
  match member "output" response with
  | `List items ->
    List.exists (fun item -> string "type" item = Some "custom_tool_call") items
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ -> false
;;

let stop_reason ~refusal_seen ~output_items response =
  (* A terminal echo may omit an item's status or the entire output array.
     The assembled items have already seen output_item.done. *)
  let has_function_call =
    List.exists
      (function
        | Types.Replay_item (Types.Response_replay.Function_call, indices) ->
          not (List.is_empty indices)
        | Types.Replay_item ((Message _ | Reasoning | Image_generation), _)
        | Types.Incomplete_function_call _ -> false)
      output_items
  in
  Responses_stop_reason.of_status
    ~status:(string "status" response)
    ~incomplete_reason:(incomplete_reason response)
    ~failed_message:(Option.bind (object_field "error" response) (string "message"))
    ~has_tool_calls:(has_function_call || has_custom_tool_call response)
  |> Option.map
       (Stop_reason_wire.with_refusal
          ~has_refusal:(refusal_seen || Responses_stop_reason.has_refusal response))
;;

(* An error is an object, or a bare message, or fields of the event itself. *)
let error_message json =
  let message =
    match member "error" json with
    | `Assoc _ as error -> string "message" error
    | `String message -> Some message
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ -> string "message" json
  in
  Option.value message ~default:"Responses error"
;;

let error_type json =
  match object_field "error" json with
  | None -> string "code" json
  | Some error ->
    (match string "type" error with
     | Some _ as error_type -> error_type
     | None -> string "code" error)
;;
