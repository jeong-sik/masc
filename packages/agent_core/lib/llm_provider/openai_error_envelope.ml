type t =
  { message : string
  ; error_type : string option
  ; provider_status : Types.provider_status option
  ; report : Types.provider_report
  }

(* RFC 6585 section 4. *)
let too_many_requests = 429

(* RFC 9110 section 15.6: the server error class. *)
let server_error_min = 500
let server_error_max = 599

(* Only a status that states the provider's condition is used. The request was
   already accepted when the response's [200] went out, so a 4xx the provider
   reports after it does not say this request is invalid -- and OpenRouter
   tells readers not to tell its error categories apart by the status alone.
   429 (rate limited) and 5xx (the provider failing) mean the same before the
   stream started and after, so classifying them as the status line they
   would have been reads the same condition. See the .mli for the sources. *)
let states_provider_condition code =
  code = too_many_requests || (code >= server_error_min && code <= server_error_max)
;;

let string_member name json =
  match Json_util.assoc_member_opt name json with
  | Some (`String value) -> Some value
  | None | Some (`Assoc _ | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null) ->
    None
;;

(* OpenAI names the category in [type]; OpenRouter in [metadata.error_type]. *)
let error_type_of_object error =
  match string_member "type" error with
  | Some _ as error_type -> error_type
  | None ->
    Option.bind (Json_util.assoc_member_opt "metadata" error) (string_member "error_type")
;;

(* The error object alone, at the top level where [Retry.classify_error] reads
   [error.message] and [error.retry_after]. Whatever else the response or chunk
   carried -- a choice's content, tool arguments, usage -- is not part of the
   refusal. *)
let error_body error = Yojson.Safe.to_string (`Assoc [ "error", error ])

let provider_status_of_object error =
  match Json_util.assoc_member_opt "code" error with
  | Some (`Int code) when states_provider_condition code ->
    Some { Types.status = code; error_body = error_body error }
  | None
  | Some (`Int _ | `Assoc _ | `List _ | `String _ | `Intlit _ | `Float _ | `Bool _ | `Null)
    -> None
;;

let missing_message = "Unknown API error"

let of_error_value = function
  | `Assoc _ as error ->
    Some
      { message = Option.value (string_member "message" error) ~default:missing_message
      ; error_type = error_type_of_object error
      ; provider_status = provider_status_of_object error
      ; report = Types.Provider_stated
      }
  | `String message ->
    Some
      { message
      ; error_type = None
      ; provider_status = None
      ; report = Types.Provider_stated
      }
  | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> None
;;

let without_error_object =
  { message = "the provider ended the choice with finish_reason error and no error object"
  ; error_type = None
  ; provider_status = None
  ; report = Types.Unstated_errored_choice
  }
;;

let of_errored_choice choice =
  match Option.bind (Json_util.assoc_member_opt "error" choice) of_error_value with
  | Some envelope -> envelope
  | None -> without_error_object
;;
