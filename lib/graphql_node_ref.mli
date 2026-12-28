(** Relay global ids of the object types that implement [Node].

    A global id is the padded standard-alphabet Base64 text of
    ["<TypeName>:<field>"]. [<TypeName>] is the GraphQL type name of the object
    [node(id:)] returns for the id. [<field>] is that object's domain id,
    written as it is. A domain id of two columns is ["<column>/<column>"], each
    column percent-encoded as one RFC 3986 path segment. *)

(** The object types that implement [Node]: {!node_ref} without its value.
    Tests walk every Node type with it, and {!type_name} names each one. *)
type node_type =
  | Goal_node
  | Mcp_client_node
  | Task_node
  | Verification_run_node
  | Keeper_group_node
  | Goal_verification_review_run_node
  | Keeper_tool_approval_node
  | Wiki_page_node
  | Board_post_node
  | Board_comment_node
  | Board_sub_board_node
  | Keeper_ask_node
  | Lane_addon_ask_node
  | Attachment_node
  | Repository_node
  | Published_artifact_node
  | Keeper_node
  | Keeper_turn_node
  | Prompt_item_node
  | Prompt_override_node
[@@deriving enumerate]

val type_name : node_type -> string
(** The GraphQL type name. It is also the text before the first [':'] inside
    the type's global ids. *)

(** The group of Keepers one [KeeperGroup] object stands for. *)
module Keeper_group_ref : sig
  type t =
    | Named of string
        (** The Keepers that declare this group name. The name is not empty;
            {!decode} gives no [Named ""]. *)
    | Ungrouped  (** The Keepers that declare no group. *)

  val of_group_name : string option -> t
  (** [Some name] is [Named name]. [None] is [Ungrouped]. *)
end

(** One Board object that implements [Node]. *)
type board =
  | Post of Board_types.Post_id.t
  | Comment of Board_types.Comment_id.t
  | Sub_board of Board_types.Sub_board_id.t

(** A question a Keeper asked. [ask_id] names it among that Keeper's questions.
    Both columns are what the Keeper's question log records. *)
type keeper_ask = { keeper_name : string; ask_id : string }

(** A question an installed Lane Add-on asked. [ask_id] is the request id the
    package gave, unique within its declaration. *)
type lane_addon_ask = { declaration_id : string; ask_id : string }

(** One Lane Add-on object that implements [Node]. *)
type lane_addon = Ask of lane_addon_ask

(** One turn of a Keeper. [turn_ref] names it among that Keeper's turns, as the
    Keeper's turn log does. *)
type keeper_turn = { keeper_name : string; turn_ref : Ids.Turn_ref.t }

(** A prompt, or the text an operator saved for one, each by the prompt's key.
    A saved text can outlive the prompt. *)
type prompt =
  | Item of string
  | Override of string

(** One object that implements [Node]: its type and its domain id.
    [node(id:)] matches on this type, so a new constructor needs its refetch
    branch before it compiles. *)
type node_ref =
  | Goal of string
  | Mcp_client of string
  | Task of string
  | Verification_run of string
  | Keeper_group of Keeper_group_ref.t
  | Goal_verification_review_run of string
  | Keeper_tool_approval of string
  | Wiki_page of string
  | Board of board
  | Keeper_ask of keeper_ask
  | Lane_addon of lane_addon
  | Attachment of Agent_core_sha256.t
      (** The bytes the attachment store keeps. The field of the global id is
          the store's id, ["att_<sha256>"]. *)
  | Repository of string  (** The key of a [repositories.toml] entry. *)
  | Published_artifact of string
      (** An id {!Published_artifact.valid_id} accepts. *)
  | Keeper of Keeper_id.Keeper_name.t
      (** A Keeper is named by its name (RFC every-entity-is-a-node §3.5). *)
  | Keeper_turn of keeper_turn
  | Prompt of prompt

val type_of_ref : node_ref -> node_type

val encode : node_ref -> string
(** The object's global id. An empty domain id, an empty column or [Named ""]
    gives an id that {!decode} refuses. *)

val decode : string -> node_ref option
(** [decode id] is [Some r] only when [encode r] is [id] byte for byte.

    The text decodes as Base64 to ["<TypeName>:<field>"]. [<TypeName>] is the
    text before the first [':'] and must be one {!type_name} gives. [<field>]
    is everything after that [':']: it may hold [':'] and ['/'], and nothing in
    it is unescaped but the columns of a [KeeperAsk], a [LaneAddonAsk] or a
    [KeeperTurn]. An
    empty field is refused. A [KeeperGroup] field is
    ["ungrouped"] or ["named:<name>"] with a non-empty name; any other field
    is refused. The field of a Board object is an id the parser of its type
    accepts ({!Board_types.Post_id}, {!Board_types.Comment_id},
    {!Board_types.Sub_board_id}). The field of an [Attachment] is an id
    {!Attachment_store.parse_id} accepts. The field of a [Keeper] is a name
    {!Keeper_id.Keeper_name.of_string} accepts. The field of a [KeeperAsk] or a
    [LaneAddonAsk] is two columns that are not empty: the Keeper name or the
    declaration id, then the question's id. The field of a [KeeperTurn] is two
    such columns: the Keeper name, then a reference {!Ids.Turn_ref.of_string}
    accepts. An id {!encode} does not write is
    refused, such as one with unused Base64 padding bits set, or one that
    escapes a character a column holds as it is. *)

val decode_goal : string -> string option
(** The Goal's domain id. {!decode} for an input that names a Goal and nothing
    else. *)

val decode_board : string -> board option
(** {!decode} for an input that names a Board object and nothing else. *)

val decode_prompt : string -> prompt option
(** {!decode} for an input that names a prompt or a saved text and nothing
    else. *)

(** What a Node type's [load] answers for one domain id, after the type's
    [authorize] admitted the caller. [node(id:)] answers [Found] with the
    object, [Hidden] with [null], and [Forbidden] and [Failed] with a field
    error.

    The root field whose check [authorize] makes can answer the same id
    differently, because it reads another store:
    - A Task in the archive is [Found]. [tasks] reads only the backlog and
      leaves it out; [taskInspection] finds it.
    - A WikiPage whose file cannot be read is [Failed]. [wikiPages] reads the
      wiki index, which holds only readable pages, and answers [null].
    - A BoardPost whose comments cannot be read is [Found]. [boardPost] gives
      the thread with the post, so it answers [BoardPostUnavailable].
    - A PublishedArtifact whose latest body or share record cannot be read is
      [Found]. [publishedArtifact] gives the body and the sharing state too, so
      it answers [PublishedArtifactUnavailable]. *)
type 'a loaded =
  | Found of 'a  (** The object the id names. *)
  | Hidden
      (** There is no such object, or the root leaves it out for this
          reader. *)
  | Forbidden of string
      (** The root refuses this object with a [Forbidden] error carrying the
          message. *)
  | Failed of Gql_field_error.t
      (** The store could not be read. The error is the one the root gives
          for the same failure, so its message and [extensions.code] are the
          root's. A root that answers the failure as a value instead, such as
          [tasks] with [TasksBacklogUnavailable] or [mcpClients] with
          [readFailures], gives no error to repeat: the error here carries the
          reason as its message and no code. *)

(** What [node(id:)] or an edge that points at one object answers: [Found] is
    the object, [Hidden] is [None], [Forbidden] is a [Forbidden] field error
    with its message, and [Failed] is its own field error. *)
val answer_one : 'a loaded -> ('a option, Gql_field_error.t) result

(** What a list or connection edge answers: [load] runs on each item in
    order. [Found] objects stay in that order. [Hidden] and [Forbidden] items
    are left out, as the root's list leaves them out. The first [Failed] item
    fails the field with its error, and [load] runs on no later item: an
    object the store could not read is not dropped without a word. *)
val answer_each :
  ('item -> 'a loaded) -> 'item list -> ('a list, Gql_field_error.t) result

(** An object of another Node type that a value points at: its GraphQL type,
    and how the object of one id is read for this request. *)
type ('ctx, 'value) pointed =
  { typ : ('ctx, 'value option) Gql_field_error.Schema.typ
  ; read : 'ctx -> string -> ('value option, Gql_field_error.t) result
  }

val keeper_field :
  ('ctx, 'keeper) pointed ->
  ('source -> string option) ->
  ('ctx, 'source) Gql_field_error.Schema.field
(** The nullable [keeper] field beside a [keeperName]. The function gives the
    name; [None] answers null without a read. *)
