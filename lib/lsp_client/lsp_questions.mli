(** The three questions a caller can ask a language server about a position,
    and the one it can ask about a whole file: what it holds.

    Not a protocol client. Completion, formatting and code actions belong to an
    editor; rename writes files. What is left is: where is this used, where
    does it come from, what is it, and what is in this file. *)

type question =
  | References
      (** Uses the language's external-index precondition where required.
          Python also waits for the opened version's diagnostic observation
          before asking, because cold Pyright can otherwise omit callers. *)
  | Definition
  | Hover

val question_of_string : string -> question option
val string_of_question : question -> string

val reference_index_answer
  :  question:question
  -> Lsp_reference_index.presence
  -> (unit, string) result
(** [Ok ()] unless [question] is {!References} and the presence the caller
    observed is [Missing]. The sandbox looks for the index on its own side
    and hands the result here, so the sentence is the same wherever the tree
    is: what to run, where it looked, and why a short list would have been
    worse than a refusal. In that order, because the sentence reaches a TUI
    pane title that truncates from the right -- at 200 columns it arrived as
    "Run: dun…", which is the half an operator cannot act on.

    Asked before the question rather than after the answer, because a server
    with no index does not say so -- it answers with the occurrences in the
    file it was given, which was one where the truth was three (#30504). *)

type location =
  { path : string
  ; line : int
  ; character : int
  }

(** The LSP [SymbolKind]s, 1 to 26, by name. A number outside them is
    kept as [Other]: a server may use a kind newer than this list. *)
module Symbol_kind : sig
  type t =
    | File
    | Module
    | Namespace
    | Package
    | Class
    | Method
    | Property
    | Field
    | Constructor
    | Enum
    | Interface
    | Function
    | Variable
    | Constant
    | String
    | Number
    | Boolean
    | Array
    | Object
    | Key
    | Null
    | Enum_member
    | Struct
    | Event
    | Operator
    | Type_parameter
    | Other of int

  val of_code : int -> t
  val code : t -> int

  (** The lowercase LSP name, [enum_member] and [type_parameter] with an
      underscore, and ["other"] for [Other]. *)
  val to_string : t -> string
end

(** One entry of a file's outline. Positions are 0-based, as the server
    spells them. *)
type symbol =
  { name : string
  ; kind : Symbol_kind.t
  ; detail : string option  (** A type or signature, where the server gives one. *)
  ; line : int
      (** Where a reader jumps to: the name's line in a tree answer, the
          declaration's first line in a flat one. *)
  ; character : int
  ; end_line : int  (** The last line of the whole symbol, body included. *)
  ; children : symbol list  (** Empty in a flat answer. *)
  }

type answer =
  | Locations of location list
      (** [[]] means the language server looked and found nothing. That is a
          different fact from "no server for this language" and from "the
          server is not installed", which is why neither of those is spelled
          this way. *)
  | Hover_text of string option
      (** [None] where the server has nothing to say at that position. *)
  | Symbols of symbol list
      (** A file's outline. [[]] means the server found no symbol in it. *)

type error =
  | Server of Lsp_workspace_pool.error
  | Unparsed_answer of
      { method_ : string
      ; reason : string
      }
      (** The server answered in a shape this module does not read. Reported
          rather than dropped: a silently skipped element would answer
          [Locations []] for a file that has references. *)

val pp_error : Format.formatter -> error -> unit

(** Read a server's answer to [question]. Separate from {!ask} because this is
    where servers differ: [textDocument/definition] may answer one [Location],
    a list of them, a list of [LocationLink], or [null], and hover contents may
    be markup, a bare string, or a list. *)
val answer_of_json : question -> Yojson.Safe.t -> (answer, string) result

(** Read a server's answer to [textDocument/documentSymbol]: a tree of
    [DocumentSymbol] or a flat list of [SymbolInformation], each read as it
    came, or [null]. One unreadable symbol fails the whole answer rather than
    leaving a hole in the outline. *)
val symbols_of_json : Yojson.Safe.t -> (symbol list, string) result

(** A file as a language server is shown it: the path the server knows it
    by, which its answers' locations are spelled against, and the bytes it is
    given. A host pool knows a host path; a sandbox session knows the
    endpoint's. The caller reads the file where the server runs, so this
    module never opens one. *)
type document =
  { path : string
  ; text : string
  }

(** The file at [path] on this host, for a server that runs on this host.
    The error names the path and why it could not be read. *)
val host_document : path:string -> (document, string) result

(** What is asked about [document]: a question at a position, or its outline.
    The outline takes no position, so it has none to get wrong. *)
type request =
  | At of
      { question : question
      ; line : int
      ; character : int
      }
  | Outline

(** [ask pool ~language ~workspace_root ~document ~request] opens
    [document], asks, and closes it again.

    Opening every time rather than tracking which documents a server holds:
    the file on disk is the truth here — nothing edits a buffer in memory —
    and a document left open would go stale the moment a tool wrote to it.
    The pool owns the physical process, fresh document version, serialization
    and close on cancellation. Python References waits for matching versioned
    diagnostics; other questions retain their direct query behavior. *)
val ask
  :  Lsp_workspace_pool.t
  -> language:Lsp_process_manager.language
  -> workspace_root:string
  -> document:document
  -> request:request
  -> (answer, error) result
