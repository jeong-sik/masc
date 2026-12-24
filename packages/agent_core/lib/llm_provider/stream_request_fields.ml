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
   and must NOT receive this field. Mirrors [inject_stream_param]'s
   JSON-manipulation style: drop any caller-supplied [stream_options]
   before re-adding so the flag cannot be double-injected. *)
let inject_stream_options_include_usage body_str =
  inject_into_object_body body_str (fun fields ->
    ("stream_options", `Assoc [ "include_usage", `Bool true ])
    :: List.filter (fun (k, _) -> k <> "stream_options") fields)
;;

let inject_stream_and_options body_str =
  inject_into_object_body body_str (fun fields ->
    ("stream_options", `Assoc [ "include_usage", `Bool true ])
    :: ("stream", `Bool true)
    :: List.filter (fun (k, _) -> k <> "stream" && k <> "stream_options") fields)
;;

let%test "inject_stream_and_options matches chained param >> options" =
  (* Parity proof: the combined single-pass injector must be byte-identical to
     [inject_stream_param body |> inject_stream_options_include_usage] across
     Assoc variants, pre-existing stream/stream_options, non-json, array, empty. *)
  List.for_all
    (fun body ->
       inject_stream_and_options body
       = Result.bind (inject_stream_param body) inject_stream_options_include_usage)
    [ {|{"model":"glm-4"}|}
    ; {|{"model":"gpt-4","stream":false}|}
    ; {|{"messages":[],"stream_options":{"include_usage":false}}|}
    ; {|{"a":1,"stream":true,"stream_options":{"x":1}}|}
    ; "not json"
    ; {|[1,2,3]|}
    ; ""
    ]
;;
