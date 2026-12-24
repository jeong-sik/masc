open Masc_tui_core

open Json_decode_fields

let ( let* ) = Result.bind

type origin = {
  guild_id : string option;
  channel_id : string;
  original_message_id : string;
}

type target = { keeper : string; chat_id : string; origin : origin }

type refusal = Binding_changed | Discord_unconfigured | Local_request_refused | Discord_rejected
type state = Sending | Delivered of string | Refused of refusal | Outcome_unknown

let max_files = Discord_wire.max_files_per_message

type delivery = As_files | As_voice_message

type body =
  | Text of string
  | Files of {
      text : string;
      first : Wire_attachment.t;
      rest : Wire_attachment.t list;
    }
  | Voice_message of Wire_attachment.t

type body_error =
  | Empty_reply
  | Too_many_files
  | Repeated_file of Wire_attachment.t
  | Voice_needs_one_file
  | Voice_carries_no_text
  | Voice_needs_audio of Wire_attachment.t

(* The stored types the server turns into a voice message. *)
let voice_source_mime_types =
  [ "audio/mpeg"; "audio/wav"; "audio/ogg"; "audio/mp4"; "audio/webm" ]

let voice_source (file : Wire_attachment.t) =
  List.mem (Wire_attachment.normalize_mime file.mime_type) voice_source_mime_types

let rec repeated_file seen = function
  | [] -> None
  | (file : Wire_attachment.t) :: rest ->
      if List.mem file.attachment_id seen then Some file
      else repeated_file (file.attachment_id :: seen) rest

let make_body ~content ~delivery files =
  (* The server takes an empty string beside files, and no other blank text. *)
  let blank = String.equal (String.trim content) "" in
  match delivery, files with
  | As_voice_message, [ file ] ->
      if not blank then Error Voice_carries_no_text
      else if not (voice_source file) then Error (Voice_needs_audio file)
      else Ok (Voice_message file)
  | As_voice_message, ([] | _ :: _ :: _) -> Error Voice_needs_one_file
  | As_files, [] -> if blank then Error Empty_reply else Ok (Text content)
  | As_files, first :: rest -> (
      match repeated_file [] files with
      | Some file -> Error (Repeated_file file)
      | None ->
          if List.compare_length_with files max_files > 0 then Error Too_many_files
          else Ok (Files { text = (if blank then "" else content); first; rest }))

let body_content = function
  | Text content -> content
  | Files { text; _ } -> text
  | Voice_message _ -> ""

let body_files = function
  | Text _ -> []
  | Files { first; rest; _ } -> first :: rest
  | Voice_message file -> [ file ]

let body_delivery = function
  | Text _ | Files _ -> As_files
  | Voice_message _ -> As_voice_message

type request =
  | Send of { target : target; operation_id : string; body : body }
  | Status of { target : target; operation_id : string }

let snowflake = Discord_wire.Snowflake.is_valid

let decode_origin ~message ~surface =
  let parsed =
    let* authority = required_string_field message "speaker_authority" in
    let* channel_id = required_string_field surface "channel_id" in
    let* original_message_id = required_string_field message "external_message_id" in
    let* guild_id = optional_string_field surface "guild_id" in
    let* _server_name = optional_string_field surface "server_name" in
    let* _channel_name = optional_string_field surface "channel_name" in
    let* parent = optional_string_field surface "parent_channel_id" in
    let* thread = optional_string_field surface "thread_id" in
    let valid_thread =
      match parent with
      | None -> Option.is_none thread
      | Some p -> snowflake p && p <> channel_id && thread = Some channel_id
    in
    if authority = "external" && snowflake channel_id && snowflake original_message_id
       && Option.for_all snowflake guild_id && valid_thread
    then Ok { guild_id; channel_id; original_message_id }
    else Error "invalid recorded Discord origin"
  in
  Result.to_option parsed

let equal_target (a : target) b =
  a.keeper = b.keeper && a.chat_id = b.chat_id && a.origin = b.origin

let path = function
  | Send _ -> "/api/v1/keepers/discord/reply"
  | Status _ -> "/api/v1/keepers/discord/reply/status"

let identity = function
  | Send { target; operation_id; _ } | Status { target; operation_id } ->
      (target, operation_id)

let attachment_ids files =
  `List
    (List.map (fun (file : Wire_attachment.t) -> `String file.attachment_id) files)

(* A text reply names no file field. *)
let body_wire_fields = function
  | Text content -> [ "content", `String content ]
  | Files { text; first; rest } ->
      [ "content", `String text; "attachment_ids", attachment_ids (first :: rest) ]
  | Voice_message file ->
      [ "content", `String ""
      ; "attachment_ids", attachment_ids [ file ]
      ; "as_voice_message", `Bool true ]

let encode ~workspace request =
  let target, operation_id = identity request in
  let fields =
    [ "expected_workspace", Wire_common.encode_expected_workspace workspace
    ; "operation_id", `String operation_id ]
  in
  `Assoc
    (match request with
     | Status _ -> fields
     | Send { body; _ } ->
         fields
         @ [ "keeper_name", `String target.keeper; "chat_id", `String target.chat_id ]
         @ body_wire_fields body)

let decode request json =
  let target, operation_id = identity request in
  let expect field value =
    let* actual = required_string_field json field in
    if actual = value then Ok ()
    else Error (Printf.sprintf "Discord receipt %s differs from request" field)
  in
  let* () = expect "operation_id" operation_id in
  let* () = expect "keeper_name" target.keeper in
  let* () = expect "chat_id" target.chat_id in
  let* () = expect "channel_id" target.origin.channel_id in
  let* () = expect "original_message_id" target.origin.original_message_id in
  let* state = required_string_field json "state" in
  match state with
  | "sending" -> Ok Sending
  | "outcome_unknown" -> Ok Outcome_unknown
  | "delivered" ->
      let* id = required_string_field json "message_id" in
      if snowflake id then Ok (Delivered id) else Error "invalid delivered Discord message ID"
  | "refused" ->
      let* reason = required_string_field json "reason" in
      (match reason with
       | "binding_changed" -> Ok (Refused Binding_changed)
       | "discord_unconfigured" -> Ok (Refused Discord_unconfigured)
       | "local_request_refused" -> Ok (Refused Local_request_refused)
       | "discord_rejected" -> Ok (Refused Discord_rejected)
       | _ -> Error "unknown Discord reply refusal")
  | _ -> Error "unknown Discord reply state"
