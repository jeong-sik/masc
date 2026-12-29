(** Slack message text as Slack writes it on the wire.

    Plain runs carry [&amp;], [&lt;] and [&gt;] for [&], [<] and [>]; nothing
    else is encoded. Escapes in angle brackets carry mentions, dates and
    links: [<@U…>], [<#C…>], [<!subteam^S…>], [<!here>], [<!channel>],
    [<!everyone>], [<!date^…|fallback>], [<url>], each with an optional
    [|label].

    Wire format: https://docs.slack.dev/messaging/formatting-message-text *)

type broadcast =
  | Here  (** [<!here>] *)
  | Channel_members  (** [<!channel>] *)
  | Everyone  (** [<!everyone>] *)

type piece =
  | Text of string  (** A plain run, its entities decoded. *)
  | User_mention of
      { user_id : string  (** Starts with [U] or [W]. *)
      ; label : string option
          (** The label Slack wrote after [|], decoded and untrimmed; [None]
              for [<@U…>]. *)
      ; raw : string  (** The escape exactly as written. *)
      }
  | Channel_mention of
      { channel_id : string
      ; label : string option  (** [None] when absent or blank, as in [<#C…|>]. *)
      ; raw : string
      }
  | Usergroup_mention of
      { usergroup_id : string
      ; label : string option
      ; raw : string
      }
  | Broadcast of broadcast
  | Date of { fallback : string }
      (** Slack's own text for the date, the part after [|]. *)
  | Link of
      { url : string
      ; label : string option
      }
  | Unknown_special of string
      (** A [<!…>] escape this module does not name, or a date without its
          fallback, exactly as written. *)

val valid_user_id : string -> bool
val valid_subteam_id : string -> bool
val valid_channel_id : string -> bool
(** Exact IDs for structured mentions and channel destinations. *)

val fold_direct_mentions :
  ('a -> start:int -> stop:int -> string -> 'a) -> 'a -> string -> 'a
(** In order, the bare [<@U…>] or [<@W…>] and strict [<!subteam^S…|label>]
    tokens a Keeper may preserve in prose. A group label is optional. Byte
    offsets delimit the original token, [stop] excluded. No entity decoding. *)

val escape : string -> string
(** Plain text as Slack writes it: [&], [<] and [>] as entities, nothing else
    changed, so it holds no escape. [render ~user (escape s) = s] for every
    [s]. *)

val decode_entities : string -> string
(** The inverse: [decode_entities (escape s) = s]. The address of a link in a
    block carries entities as [text] does; the words of a block do not. *)

val without_mentions : string -> string
(** Markdown a Keeper wrote, with every [<@] and [<!] opened as [&lt;]: no
    person, group or channel is called by it. The rest of the text, links and
    channel names included, is as written. *)

val pieces : string -> piece list
(** The text cut into pieces, in order. A [<] that does not open a
    well-formed escape is plain text: a user mention needs an id of at least
    two upper-case letters or digits starting with [U] or [W] and a non-blank
    label if it has one; a link needs a non-empty target without whitespace.
    Linear in the length of the text. *)

val iter_escapes : (piece -> unit) -> string -> unit
(** Visit the wire escapes in order without copying or decoding plain runs.
    Equivalent to iterating {!pieces} with [Text] runs omitted. *)

val mentioned_ids : string -> string list * string list
(** User IDs and well-formed group IDs in one pass. Each list keeps the
    first occurrence of each ID. This does not look up any names. *)

val user_ids : string -> string list
(** The user ids the text mentions, in first-mention order, each once. *)

val web_link : ?https_only:bool -> string -> string option
(** An HTTP(S) address suitable for display, without a userinfo field.
    Does not initiate or authorize any request. *)

val markdown_link : url:string -> label:string option -> string
(** A link as {!render} writes it. *)

val render :
  user:(user_id:string -> label:string option -> string option) ->
  channel:(channel_id:string -> string option) ->
  usergroup:(usergroup_id:string -> string option) ->
  string ->
  string
(** The text as a person reads it in Slack, for a Keeper's prompt and
    transcript:
    - a user mention is ["@" ^ name] when [user] names it, else its wire form;
    - a channel mention is ["#" ^ label] when Slack wrote a label, else
      ["#" ^ name] when [channel] names the id, else its wire form, so the id
      stays readable;
    - a user group is its label when Slack wrote one, else ["@" ^ handle]
      when [usergroup] names the id, else its wire form;
    - [<!here>], [<!channel>], [<!everyone>] are [@here], [@channel],
      [@everyone];
    - a date is Slack's fallback text;
    - a link is [[label](url)], or the url alone when there is no label or the
      label is the url;
    - an unknown special keeps its wire form;
    - a plain run has its entities decoded.

    A [<@U…>] the sender typed as text arrives as [&lt;@U…&gt;], stays a
    plain run, and renders as text: it is never read as a mention. *)
