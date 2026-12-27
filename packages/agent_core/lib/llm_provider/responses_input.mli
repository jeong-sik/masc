(** The input items of an OpenAI Responses request.

    A history is read into items once. Which item can carry a cache breakpoint
    is part of its type, so nothing looks for a [type] or a [role] in JSON that
    this request wrote itself. *)

type t

val developer_prompt : string -> t
(** The system prompt as the first input message, for models that take it
    there. *)

val of_history : Types.message list -> t list
(** The items of a history that {!Backend_openai_responses.project_history}
    already projected. Raises [Invalid_argument] when an opaque reasoning block
    does not hold a reasoning item, or when the recorded output items of a
    response do not match its content. *)

val to_json : t -> Yojson.Safe.t

val mark_last : t list -> Yojson.Safe.t list option
(** The items as JSON with the explicit prompt-cache breakpoint on the last part
    that can carry it: text, an image or a file from a person, a tool or the
    host. OpenAI answers a breakpoint on what the model wrote with HTTP 400, and
    a sound takes none. [None] when no part can carry it. *)
