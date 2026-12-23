type body_injection_error =
  | Body_not_json
  | Body_not_object

(* No parser message here: Yojson quotes a fragment of the text it rejected,
   and this body is the prompt payload. *)
let body_injection_error_to_string = function
  | Body_not_json -> "request body is not valid JSON"
  | Body_not_object -> "request body is not a JSON object"
;;

(* A body that cannot take the fields is an error for the caller, never a
   silently unchanged request: the provider would otherwise answer a body that
   was not asked to stream. *)
let inject_into_object_body body_str inject =
  match Json_util.from_string_bounded_exn body_str with
  | `Assoc fields -> Ok (Yojson.Safe.to_string (`Assoc (inject fields)))
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error Body_not_object
  | exception Yojson.Json_error _ -> Error Body_not_json
;;

let inject_stream_param body_str =
  inject_into_object_body body_str (fun fields ->
    ("stream", `Bool true) :: List.filter (fun (k, _) -> k <> "stream") fields)
;;

(* OpenAI streaming omits the [usage] object on every chunk unless the
   request sets [stream_options.include_usage = true], at which point the
   provider sends a final SSE chunk carrying [usage] with an empty
   [choices] array. Without this flag, OpenAI-compatible streaming turns
   report zero token usage. Anthropic/Ollama/Gemini carry usage natively
   and must NOT receive this field. Any caller-supplied [stream] and
   [stream_options] are dropped first so neither key appears twice. *)

let inject_stream_and_options body_str =
  inject_into_object_body body_str (fun fields ->
    ("stream_options", `Assoc [ "include_usage", `Bool true ])
    :: ("stream", `Bool true)
    :: List.filter (fun (k, _) -> k <> "stream" && k <> "stream_options") fields)
;;

