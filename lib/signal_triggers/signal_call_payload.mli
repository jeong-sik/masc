(** What one inbound call or poke becomes, and its [call_poke] signal.

    The content type, the path and the query are the bytes of the request, one
    character per byte (ISO-8859-1). The caller cuts the fragment at [#] before
    the path and the query come here. A raw [é] sent as UTF-8 in a query thus
    becomes [Ã©]; [%C3%A9] becomes [é]. *)

type value =
  | One of string  (** A name given once. *)
  | Many of string list  (** A name given two times or more, in order. *)

type t =
  | Twilio_call of (string * value) list
      (** A form that names [CallSid] or [SmsSid]. *)
  | Form_call of (string * value) list  (** Any other form, the empty one included. *)
  | Json of Yojson.Safe.t
  | Text of string
  | Query_poke of (string * value) list  (** No body, a query; its fields may be none. *)
  | Poke  (** No body and no query. *)

val decode : content_type:string -> query:string -> string -> t
(** The body, read as:
    - a form ({!Twilio_call} or {!Form_call}) when the content type, up to its
      first [;], is [application/x-www-form-urlencoded] once whitespace is
      stripped and ASCII letters are lowercased;
    - otherwise, when the body has text left after stripping whitespace (UTF-8,
      each invalid run replaced by U+FFFD), {!Json} when
      {!Signal_json.of_string} reads it and {!Text} when it does not;
    - otherwise {!Query_poke} for a non-empty query, and {!Poke}.

    A form and a query are read alike: fields split at [&], a field without [=]
    or with an empty value dropped, [+] read as a space, and each [%XX] decoded
    as UTF-8 with U+FFFD for invalid bytes. Names keep the order they first
    appear in. *)

val fields : t -> (string * Yojson.Safe.t) list
(** [format] ([twilio_call], [form_call], [json], [text], [query_poke] or
    [poke]), then [fields], [data], [text], [params], or [trigger: "manual"]. *)

val signal : path:string -> t -> Signal_kind.t * (string * Yojson.Safe.t) list
(** The [call_poke] signal for a POST to [path], without [trigger_kind]
    and [observed_at]: [method] ([POST]), [path], then {!fields}. *)
