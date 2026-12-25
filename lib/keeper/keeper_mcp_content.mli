(** Pure, audience-aware projection of an attached service's MCP result.

    The SDK owns the content variants. Its permissive annotation decoder is
    preceded by strict shape checks so an invalid audience cannot become an
    unrestricted one. Unknown or malformed items return a diagnostic naming
    only their position and a fixed reason, never their payload.

    This module performs no storage or URI fetch. The caller must retain the
    original result independently, including when this projection fails, and
    must preserve the call's effect disposition. A projection failure does
    not establish that the service performed no effect. *)

val private_result_mime : string
(** Audit envelope containing the received content, including non-model
    audiences. Retention owners keep its reference; model status projections
    must not expose that reference as an indirect way to read the envelope. *)

val external_blob_mime : string -> string
(** The blob store's label for bytes another program made, from the type it
    declared for them ({!Tool_blob_media_store.blob_mime}). MASC reads a blob
    labelled as one of its own records (a result manifest,
    {!private_result_mime}, {!Keeper_mcp_view.mime}) as that record, so a
    declared type that is one of these becomes [application/octet-stream]. *)

val decode_base64 : string -> (string, string) result
(** The bytes of canonical padded base64, or why the text is not that. *)

type block =
  | Native_block of Llm_provider.Types.content_block
  | Binary_resource of
      { uri : string
      ; mime_type : string option
      ; bytes : string
      }
(** A valid embedded blob need not have a native model representation. Its
    decoded bytes remain a resource; the consumer publishes a readable byte
    artifact without guessing a document or fetching its URI. *)

type shared_image = private
  { media_type : string
  ; encoded : string
  }
(** A validated native image addressed to both the user and the assistant.
    [encoded] is the existing canonical base64 payload. The binary type and
    size still need checking at the attachment storage boundary. *)

type schema_check = Keeper_mcp_view.schema_check = Undeclared | Validated | Unchecked

type projection = private
  { content : string
    (** Text fallback, including descriptions of visible media and resource
        references. Never includes base64 payloads or user-only content. *)
  ; content_blocks : block list option
    (** The complete assistant-visible sequence, with native media and the
        structuredContent value. The value follows the items as its own text
        unless a visible text item already is that value
        ({!restates_structured}), so it is read once. [None] means no visible
        blocks. *)
  ; shared_view : Keeper_mcp_view.t
  ; schema_check : schema_check
    (** [Unchecked] means this host could not validate every constraint. *)
  ; shared_images : shared_image list
    (** In item order. Empty for failed calls. Neither structured data nor
        text, attachment identifiers or resource links can add images. *)
  }

val restates_structured : structured:Yojson.Safe.t -> string -> bool
(** Whether a text is the JSON serialization of [structured]: the copy MCP
    asks a server to put in a text item beside [structuredContent]. The text
    is read as [Yojson.Safe] reads JSON and the values are compared, so
    spacing and key order do not matter. [false] for a text that does not
    parse, that holds a comment, or that nests deeper than [structured]; a
    text that nests deeper is not parsed. Does not raise. *)

val mcp_source : string
(** Where a resource block of an attached service's answer comes from, as
    the model reads beside the block and in the text fallback. *)

val project : ?source:string -> Mcp_client.tool_result -> (projection, string) result
(** Media uses canonical padded base64. Embedded resources must contain
    exactly one of text/blob. Recognized image, audio or PDF types use native
    blocks; other blobs, including absent MIME and empty files, use
    [Binary_resource]. Resource links remain text references
    and are never fetched. The original result is not mutated.

    [source] names where a resource block comes from, in the line that
    describes the resource and in the summary of bytes and of media kept as
    artifacts. It is {!mcp_source} unless a producer that carries bytes under
    this shape names itself. *)
