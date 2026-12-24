(** Wire tags and bounds used by Discord document, message and question
    codecs. The presentation grammar is extracted from ConnectorLaws.

    @see <https://docs.discord.com/developers/components/reference> Components *)

val components_v2 : int
val max_components : int
val max_buttons : int
val max_actions : int
val button_limit : int
val text_limit : int
val description_limit : int

val row_type : int
val button_type : int
val select_type : int
val input_type : int
val display_type : int
val label_type : int
val overflow_type : int
val action_type : int

val kind : Yojson.Safe.t -> Connector_laws.component_kind
(** Identify the wire type and link style. This does not validate the
    fields or authorize a control. *)

val with_mentions : user_ids:string list -> string -> string
val display : string -> Yojson.Safe.t
val file : url:string -> Yojson.Safe.t
val fields_of : Yojson.Safe.t list -> (string * Yojson.Safe.t) list
(** [flags] and [components] for a message, without [content] or [embeds]. *)
