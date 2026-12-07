(** One Keeper chat operation's event journal, read a page at a time from
    [GET /api/v1/keepers/<keeper>/chat/events?operation_id=<id>]
    (Server_dashboard_http_keeper_chat_operations, [Chat_events]).

    Only the events the reply text is rebuilt from are told apart. Every other
    event type the server journals decodes to [Other]. A type the server does
    not journal fails the page, so a new event type cannot pass by unread. *)

type cursor = {
  last_seq : int;  (** The page's [next_since_seq]: the last seq read. *)
  next_offset : int;  (** The page's [next_since_offset]: where the next row starts. *)
}
(** Where the next page starts. Both halves come from one page and go back
    together, as [since_seq] and [since_offset]; the server refuses a pair
    that did not. *)

type from =
  | From_start  (** Neither cursor: the journal's first row. *)
  | After of cursor

val equal_from : from -> from -> bool

type response_owner = {
  content_generation : int;
  stream_scope : int;
}
(** The response a streamed text belongs to
    ([Keeper_chat_events.response_identity]). *)

val compare_response_owner : response_owner -> response_owner -> int
val decode_response_owner :
  owner_field:string -> Yojson.Safe.t -> (response_owner, string) result

type text_owner =
  | Server_text  (** Text the server wrote itself: no provider response. *)
  | Observed_response of response_owner

val decode_text_owner_fields :
  owner_field:string ->
  (string * Yojson.Safe.t) list ->
  (text_owner, string) result
(** Decode text ownership from a JSON object's field list, naming the
    observed-response object key ([owner_field], e.g. ["textResponse"]). No
    [owner_field] is server text. A field named twice or an invalid value
    rejects. *)

val decode_journal_text_owner :
  (string * Yojson.Safe.t) list -> (text_owner, string) result
(** A journal row's text ownership: its ["response"], or server text without
    one. A bare ["stream_scope"] is the older journal format and rejects, so
    model text of that format is not read as server text
    (Keeper_chat_events.text_response_of_fields). *)

type event =
  | Run_started
  | Runtime_attempt_started  (** [agent_core_runtime_attempt_started] *)
  | Text_delta of { text : string; owner : text_owner }
  | Attachment_emitted of Wire_attachment.t  (** [attachment_emitted] *)
  | Media_delta of {
      mime_type : string option;
      url : string option;
      attachment_id : string option;
    }  (** [agent_core_media_delta] *)
  | Image_block of {
      url : string option;
      mime_type : string option;
      attachment_id : string option;
      caption : string option;
    }  (** [image_block] *)
  | Audio_block of {
      url : string option;
      mime_type : string option;
      attachment_id : string option;
      caption : string option;
    }  (** [audio_block] *)
  | Run_finished
  | Event_error
  | Other  (** Every other event type the server journals. *)

type page = {
  events : event list;  (** In journal order. *)
  next : cursor option;  (** [Some] exactly when the server reports [has_more]. *)
}

val page_limit : int
(** The most events one page asks for: the server's
    [Keeper_chat_event_log.page_max_limit]. *)

val path : keeper:string -> operation_id:string -> from:from -> string

val decode_page : operation_id:string -> Yojson.Safe.t -> (page, string) result
(** Fails when [schema] is not ["masc.keeper_chat_events.v2"], the page names
    another operation, an event type is not one the server journals, a text
    event names its owner twice or names a bare [stream_scope], or
    [has_more] comes with a [null] [next_since_seq]. *)
