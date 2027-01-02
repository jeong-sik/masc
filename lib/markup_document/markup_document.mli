(** Standards-parsed HTML/XML document tree shared by web surfaces. *)

type t =
  | Text of string
  | Element of {
      namespace : string;
      name : string;
      attributes : ((string * string) * string) list;
      children : t list;
    }

type html_context = Document | Body_fragment

val parse_html : context:html_context -> string -> t list
(** Parse a full HTML5 document or a fragment in the context of [body]. *)

val parse_html_text : context:html_context -> string -> t list
(** {!parse_html} of text that is UTF-8 already. An encoding that the document
    names is the one its bytes came in, and [parse_html] would read the text as
    that encoding once more. *)

type html_limits = {
  recoveries : int;  (** Number of errors the parser may recover from. *)
  cpu_seconds : int;  (** Process CPU budget for this parse. *)
  allocated_mib : int;  (** Cumulative allocations in this domain during this parse. *)
}
(** Cooperative limits for an isolated reader. CPU and allocation are
    checked at every input KiB, recovery and output signal, even during
    buffering, and before returning the result. Emitted elements may be at
    most a hundred levels deep. *)

type html_refusal = Allocation | Cpu | Recoveries | Depth | Unclosed

val parse_html_text_with_closed_element :
  limits:html_limits -> name:string -> id:string -> string -> (t list, html_refusal) result
(** Parse a UTF-8 document, refusing an unmatched start tag reported by the
    HTML parser for an element with this name and ID. The caller checks its
    presence and uniqueness. *)

val root_html_attribute : string -> string -> string option
(** [root_html_attribute key html] is the unqualified attribute [key] on the
    [<html>] start tag the parser opens first, read without building the rest of
    the tree. [None] when the first element is not [html]. Markup does not merge
    the attributes of an [<html>] tag that comes after other content into the
    root, as browsers do, so such attributes are not seen. *)

val html_head : string -> t list
(** What is directly inside the [<head>] of a document, read without building
    the rest of the tree. *)

val html_head_meta_text :
  limits:html_limits -> string -> ((t * string list) list, html_refusal) result
(** Direct [meta] elements of an explicit HTML head in UTF-8 text, in order.
    Each element is paired with the attribute names for which the parser
    reported a bad token on that start tag, including discarded duplicates.
    Metadata after a broken template or noscript boundary is excluded.
    Parsing stops at the end of the head. Exceeding any limit refuses the
    whole result, including metadata already encountered. *)

val parse_xml : string -> (t list, string) result
(** Strict XML parsing: any parser recovery is an error, never authoritative
    document metadata. So is a character number that is not an XML character.
    External entities are not resolved. The source is read as UTF-8, whatever
    encoding its declaration names. An element with more than a hundred
    attributes or inside more than a hundred others is an error too: the parser
    would take minutes over a document made of them. *)

val text_content : t -> string
val attribute : string -> t -> string option
(** Lookup an unqualified attribute, never an attribute in another namespace. *)
val to_xml : t -> (string, string) result
(** Serialize a parsed subtree with expanded element/attribute namespaces and
    escaped values. Namespace declarations are reconstructed for the detached
    subtree. This is a DOM serialization, not the original source bytes;
    namespace prefixes and declaration placement may change. *)
val elements_named : string -> t list -> t list
val first_element_named : string -> t list -> t option
val html_space_tokens : string -> string list
(** Split an HTML token-list attribute on the five ASCII whitespace bytes. *)
