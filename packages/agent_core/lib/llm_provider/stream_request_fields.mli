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

(** Inject [{"stream_options": {"include_usage": true}}] into a JSON body
    string. OpenAI-compatible providers omit token usage from streaming
    responses unless this flag is set. Use only for OpenAI-compatible
    kinds; native-usage providers (Anthropic, Ollama, Gemini) must not
    receive it. Any caller-supplied [stream_options] is replaced to avoid
    double-injection; a body that is not a JSON object is an [Error]. *)
val inject_stream_options_include_usage : string -> (string, body_injection_error) result

(** Inject both ["stream": true] and [{"stream_options": {"include_usage": true}}]
    in a single parse/serialize pass. Gives the same result as
    [Result.bind (inject_stream_param body) inject_stream_options_include_usage]
    (proven by a parity test), but parses and serializes the body once instead
    of twice.
    For the OpenAI-compatible streaming path that needs both fields (GLM, Kimi,
    OpenAI_compat) this removes one full Yojson parse and one full
    [Yojson.Safe.to_string] of the request body per turn. Native-usage
    providers (Anthropic, Ollama, Gemini) should keep using
    [inject_stream_param] (stream only). *)
val inject_stream_and_options : string -> (string, body_injection_error) result
