(** What a web page says.

    A body is read in the encoding that the server or the page names
    ({!Page_encoding}). An HTML page is parsed once ({!Markup_document}) and read
    into headings, links, list items, table rows and code, or into plain words.
    Of a page with an [article] or a [main] only that part is read, and never
    its scripts, menus and forms. A link to another page has its whole address,
    however the page writes it. *)

type mode =
  | Markdown
  | Text  (** All words on one line, without marks. *)

val mode_to_string : mode -> string
val mode_of_string : string -> mode option

(** What an answer holds, by its content type. *)
type kind =
  | Html
  | Plain_text
  | Json_text
  | Xml_text

val kind_to_string : kind -> string

val kind_of_content_type : string option -> (kind, string) result
(** A body without a content type is read as HTML. [Error] is a content type
    that is no text. *)

(** The part of the page that the words are from. *)
type source =
  | Article
  | Main
  | Body
  | Document
  | Raw_text  (** Anything but HTML, as it was sent. *)

val source_to_string : source -> string

type page =
  { title : string option
  ; description : string option
  ; text : string
  ; source : source
  }

val of_body :
  mode:mode -> kind:kind -> content_type:string option -> url:string -> string -> (page, string) result
(** [url] is where the body came from in the end. [Error name] is a page in an
    encoding that is not read here. *)

val shortest_fence : int
(** So many backticks at least open and close code in [Markdown]. *)

val valid_url : string -> bool
(** Whether a link of a page or a hit of a search is shown as a link: one whose
    scheme is [http] or [https], in any letter case. This does not say that the
    address may be fetched. *)
