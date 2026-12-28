module Fields = Radio_store.Fields
module Json = Addon_records.Json
module Services = Radio_search_services

type issue = Unanswered of string | Malformed of string

(* The station transport supplies its own User-Agent. Do not carry
   headers from a catalogue login into the public metadata reader. *)
let request url fields = Services.get url fields

let decode result = Result.map_error (fun message -> Malformed message) result

let read (send : Services.send) request =
  match send request with
  | Error _ -> Error (Unanswered "No response from the metadata service")
  | Ok { status = 404; _ } -> Ok None
  | Ok { status = 200; body } ->
    if String.length body > Services.max_reply_bytes then Error (Malformed "The metadata reply is too large")
    else (
      match Json.of_string body with
      | Error _ -> Error (Malformed "The metadata reply is not JSON")
      | Ok value ->
        match Json.writable value with
        | Error _ -> Error (Malformed "Ambiguous or invalid metadata")
        | Ok () -> decode (Fields.as_object (fun fields -> Ok (Some fields)) "metadata" value))
  | Ok { status; _ } ->
    Error (Unanswered (Printf.sprintf "The metadata service returned status %d" status))
