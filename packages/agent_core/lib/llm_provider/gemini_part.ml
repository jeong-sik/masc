(* See gemini_part.mli for module rationale. *)

open Result.Syntax
module Json = Gemini_json

type media =
  | Image
  | Audio
  | Document

type payload =
  | Text of
      { thought : bool
      ; text : string
      }
  | Function_call of
      { id : string option
      ; name : string
      ; args : Yojson.Safe.t
      }
  | Inline_data of
      { media : media
      ; media_type : string
      ; data : string
      }

type t =
  { payload : payload
  ; signature : string option
  }

type unsupported =
  | Executable_code
  | Code_execution_result
  | Tool_call
  | Tool_response
  | Function_response
  | File_data
  | Audio_transcription
  | Streaming_call_arguments
  | Streaming_call_continuation

type read =
  | Part of t
  | Unsupported of unsupported

let unsupported_wire_name = function
  | Executable_code -> "executableCode"
  | Code_execution_result -> "codeExecutionResult"
  | Tool_call -> "toolCall"
  | Tool_response -> "toolResponse"
  | Function_response -> "functionResponse"
  | File_data -> "fileData"
  | Audio_transcription -> "audioTranscription"
  | Streaming_call_arguments -> "functionCall.partialArgs"
  | Streaming_call_continuation -> "functionCall.willContinue"
;;

(* {1 Objects whose members are checked and not kept} *)

type check = path:string -> string -> Json.fields -> (unit, string) result

let check read ~path key fields = Result.map ignore (read ~path key fields)
let some_text : check = fun ~path -> check (Json.optional Json.text) ~path
let filled_text : check = fun ~path -> check (Json.required Json.filled_text) ~path
let some_object : check = fun ~path -> check (Json.optional Json.object_) ~path
let some_list : check = fun ~path -> check (Json.optional Json.list) ~path
let some_boolean : check = fun ~path -> check (Json.optional Json.boolean) ~path

let check_all (members : (string * check) list) ~path fields =
  List.fold_left
    (fun checked (key, check) ->
       let* () = checked in
       check ~path key fields)
    (Ok ())
    members
;;

let check_exactly members ~path fields =
  let* () = Json.only (List.map fst members) ~path fields in
  check_all members ~path fields
;;

(* {1 Payloads} *)

(* What an unsupported payload must look like. *)
type shape =
  | Any_object
  | Exactly of (string * check) list

type kind =
  | Text_payload
  | Function_call_payload
  | Inline_data_payload
  | Unsupported_payload of unsupported * shape

let kinds =
  let unsupported kind shape =
    unsupported_wire_name kind, Unsupported_payload (kind, shape)
  in
  [ "text", Text_payload
  ; "functionCall", Function_call_payload
  ; "inlineData", Inline_data_payload
  ; unsupported
      Executable_code
      (Exactly [ "id", some_text; "language", filled_text; "code", filled_text ])
  ; unsupported
      Code_execution_result
      (Exactly [ "id", some_text; "outcome", filled_text; "output", some_text ])
  ; unsupported
      Tool_call
      (Exactly [ "id", filled_text; "toolType", filled_text; "args", some_object ])
  ; unsupported
      Tool_response
      (Exactly [ "id", filled_text; "toolType", filled_text; "response", some_object ])
  ; unsupported Function_response Any_object
  ; unsupported File_data Any_object
  ; unsupported Audio_transcription Any_object
  ]
;;

(* A call that arrives in pieces: [partialArgs] holds a piece of the arguments,
   and [willContinue] says that more will come. *)
let piece_of_a_call fields =
  if List.mem_assoc "partialArgs" fields
  then Some Streaming_call_arguments
  else (
    match List.assoc_opt "willContinue" fields with
    | Some (`Bool true) -> Some Streaming_call_continuation
    | Some _ | None -> None)
;;

let read_piece_of_a_call ~path fields =
  check_exactly
    [ "id", some_text
    ; "name", some_text
    ; "args", some_object
    ; "partialArgs", some_list
    ; "willContinue", some_boolean
    ]
    ~path
    fields
;;

let read_function_call ~path fields =
  let* () = Json.only [ "id"; "name"; "args"; "willContinue" ] ~path fields in
  let* id = Json.(optional text) ~path "id" fields in
  let* name = Json.(required filled_text) ~path "name" fields in
  let* args = Json.(optional object_) ~path "args" fields in
  let+ () = some_boolean ~path "willContinue" fields in
  let id =
    match id with
    | Some id when not (Api_common.string_is_blank id) -> Some id
    | Some _ | None -> None
  in
  Function_call { id; name; args = `Assoc (Option.value args ~default:[]) }
;;

let media_of_type media_type =
  match String.split_on_char '/' media_type with
  | top_level :: (_ :: _ as subtype)
    when not (List.exists Api_common.string_is_blank (top_level :: subtype)) ->
    (match String.lowercase_ascii top_level with
     | "image" -> Some Image
     | "audio" -> Some Audio
     | _ -> Some Document)
  | [] | _ :: _ -> None
;;

let read_inline_data ~path fields =
  let* media_type = Json.(required filled_text) ~path "mimeType" fields in
  let* data = Json.(required filled_text) ~path "data" fields in
  let+ media =
    Option.to_result
      (media_of_type media_type)
      ~none:(Printf.sprintf "%s.mimeType:not_a_media_type(%S)" path media_type)
  in
  Inline_data { media; media_type; data }
;;

(* {1 The part} *)

let metadata =
  [ "partMetadata", some_object
  ; "mediaResolution", some_object
  ; "videoMetadata", some_object
  ]
;;

let known_members =
  List.map fst kinds @ [ "thought"; "thoughtSignature" ] @ List.map fst metadata
;;

let read ~position json =
  let path = Printf.sprintf "gemini.candidates[0].content.parts[%d]" position in
  let* fields = Json.object_ ~path json in
  let* () = Json.only known_members ~path fields in
  let* thought = Json.(optional boolean) ~path "thought" fields in
  let* signature = Json.(optional filled_text) ~path "thoughtSignature" fields in
  let* () = check_all metadata ~path fields in
  let part payload = Part { payload; signature } in
  let payloads =
    List.filter_map
      (fun (key, value) ->
         List.assoc_opt key kinds |> Option.map (fun kind -> kind, path ^ "." ^ key, value))
      fields
  in
  match payloads with
  | [] -> Error (path ^ ":missing_supported_payload")
  | _ :: _ :: _ -> Error (path ^ ":multiple_payloads")
  | [ (Text_payload, path, value) ] ->
    let+ text = Json.text ~path value in
    part (Text { thought = Option.value thought ~default:false; text })
  | [ (Function_call_payload, path, value) ] ->
    let* call = Json.object_ ~path value in
    (match piece_of_a_call call with
     | Some piece ->
       let+ () = read_piece_of_a_call ~path call in
       Unsupported piece
     | None ->
       let+ payload = read_function_call ~path call in
       part payload)
  | [ (Inline_data_payload, path, value) ] ->
    let* inline_data = Json.object_ ~path value in
    let+ payload = read_inline_data ~path inline_data in
    part payload
  | [ (Unsupported_payload (kind, shape), path, value) ] ->
    let* unread = Json.object_ ~path value in
    let+ () =
      match shape with
      | Any_object -> Ok ()
      | Exactly members -> check_exactly members ~path unread
    in
    Unsupported kind
;;
