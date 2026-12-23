(** Adds the fields that ask for a stream to a JSON request body. *)

(** Why a request body could not take an injected field. The body is the
    caller's own serialization, so either case is a defect on their side and
    the request must not be dispatched. *)
type body_injection_error =
  | Body_not_json
  | Body_not_object

val body_injection_error_to_string : body_injection_error -> string

(** Inject ["stream": true] into a JSON body string.
    Any caller-supplied [stream] is replaced to avoid duplicate object keys.
    A body that is not a JSON object is an [Error]. *)
val inject_stream_param : string -> (string, body_injection_error) result


(** Inject both ["stream": true] and [{"stream_options": {"include_usage": true}}]
    into a JSON body string, parsing and serializing it once. OpenAI-compatible
    providers (GLM, Kimi, OpenAI_compat) omit token usage from streaming
    responses without [stream_options]. Native-usage providers (Anthropic,
    Ollama, Gemini) must not receive it and use {!inject_stream_param}. Any
    caller-supplied [stream] and [stream_options] are replaced. A body that is
    not a JSON object is an [Error]. *)
val inject_stream_and_options : string -> (string, body_injection_error) result
