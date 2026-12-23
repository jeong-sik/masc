(** What a server offers besides tools -- resources and prompts -- as read
    from its answers.

    Only the members masc uses are read. Any other member, such as [size]
    or [_meta], is left alone: the specification lets a server add them, and
    a reader that refused them would refuse a correct server. A member masc
    does read and finds in the wrong shape is an error, never a default. *)

type features = { resources : bool; prompts : bool }
(** Whether the server declared the [resources] and [prompts] capabilities.
    A client asks for neither when its server did not declare it. *)

val no_features : features

val features_of_result : Yojson.Safe.t -> features
(** From an [initialize] or [server/discover] result: a capability counts
    when its member under [capabilities] is an object, whatever it holds. *)

type resource = {
  uri : string;
  name : string;
  title : string option;
  description : string option;
  mime_type : string option;
}

type contents =
  | Text of { uri : string; mime_type : string option; text : string; annotations : Yojson.Safe.t option }
  | Blob of { uri : string; mime_type : string option; base64 : string; annotations : Yojson.Safe.t option }
      (** [base64] as the server sent it, not decoded. [annotations] as the
          server sent it too, an object or absent: this library does not read
          one, and the reader of a document reads it the way it reads the
          annotations of a tool answer. *)

type prompt_argument = { name : string; description : string option; required : bool }
(** [required] is [false] when the server leaves it out, as the
    specification reads an absent [required]. *)

type prompt = {
  name : string;
  title : string option;
  description : string option;
  arguments : prompt_argument list;
}

type role = User | Assistant

type prompt_message = { role : role; content : Yojson.Safe.t }
(** [content] is the message's content block as sent: text, image, audio, a
    resource link or an embedded resource. *)

type prompt_result = { description : string option; messages : prompt_message list }

module Prompt_arguments : Map.S with type key = string
(** A [prompts/get] request's arguments: one value per name. *)

val read_rows_rev :
  read:(Yojson.Safe.t -> ('a, string) result) ->
  'a list -> Yojson.Safe.t list -> ('a list, string) result
(** Validate every row in wire order. Prepend to the reversed rows of
    earlier pages and stop at the first invalid value. *)

val resource_of_json : Yojson.Safe.t -> (resource, string) result
val contents_of_json : Yojson.Safe.t -> (contents, string) result
(** Exactly one of [text] and [blob]. *)

val prompt_of_json : Yojson.Safe.t -> (prompt, string) result
val prompt_result_of_json : Yojson.Safe.t -> (prompt_result, string) result
