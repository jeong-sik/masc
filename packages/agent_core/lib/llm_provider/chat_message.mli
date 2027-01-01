(** One message of a Chat Completions request or an Ollama [/api/chat] request.

    The codecs build these from the history, put the system prompt and the
    template's delimiters in, choose where the prompt cache may stop, and only
    then write JSON. No step reads back JSON that an earlier step wrote.

    @stability Internal *)

type part =
  | Text of string
  | Other of Yojson.Safe.t
      (** An image, a file, a sound or a thinking chunk, already as its wire
          object. *)

type content =
  | Scalar of string
  | Parts of part list

(** What a tool message answers. *)
type answered =
  | Tool_call_id of string (** Chat Completions *)
  | Tool_name of string (** Ollama *)

type t =
  | System of string
  | User of
      { content : content
      ; images : string list
        (** Base64 images beside the text. Only Ollama has this field. *)
      }
  | Assistant of
      { content : content option (** [None] is written as [null]. *)
      ; reasoning : (string * Yojson.Safe.t) list
        (** The fields that give the model its own reasoning back. *)
      ; tool_calls : Yojson.Safe.t list
      }
  | Tool of
      { answers : answered
      ; text : string
      ; images : string list (** Only Ollama has this field. *)
      }

(** {1 Chat templates that own the first system message} *)

val within_template
  :  Message_origin_lowering.policy
  -> origin:Types.message_origin
  -> content
  -> content
(** The content of a user message as its template may read it. The two
    [Initial_system_*] policies quote a caller's text and outside context as a
    JSON string, so neither can imitate the template's [tool_response]
    delimiters, and put those delimiters around the media of a tool result.
    Every other policy keeps the content. *)

type system_placement = No_prompt | Separate | Combined

val place_system_prompt
  :  Message_origin_lowering.policy -> string option -> t list -> t list * system_placement
(** Add the prompt and report its placement in the resulting rows. *)

val with_system_prompt : Message_origin_lowering.policy -> string option -> t list -> t list
(** Put the configured system prompt first. An [Initial_system_*] template takes
    one system message, so there the prompt joins the one the history starts
    with. A blank prompt adds nothing. *)

(** {1 Prompt cache} *)

(** Where the cached part of a prompt ends. *)
type cache_mark =
  | Cache_control of Yojson.Safe.t
      (** Anthropic models behind OpenRouter: on any message. *)
  | Explicit_breakpoint
      (** OpenAI: on any message but an assistant's, which it answers with
          HTTP 400. *)

val mark_last : cache_mark -> t list -> Yojson.Safe.t list option
(** The messages as JSON with the mark on the last text that can carry it.
    Blank text and media cannot. [None] when no message can. *)

(** {1 JSON} *)

val part_to_json : part -> Yojson.Safe.t
val to_json : t -> Yojson.Safe.t
