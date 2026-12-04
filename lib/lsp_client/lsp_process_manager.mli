(** LSP Process Manager — spawn and manage language server processes.

    Public interface for [Lsp_process_manager]. Internal helpers
    ([read_exact], [read_header_line], [parse_content_length]) are
    intentionally not exposed. *)

type transport_state = Open | Closed
exception Closed_transport

(** Why a process's response reader stopped. *)
type reader_stop =
  | Output_ended
      (** The server's stdout reached end of file: the server exited, or
          closed it. *)
  | Reader_failed of string
      (** Anything else: output it could not read, a released session,
          cancellation. The text is the exception's. *)

(** Whether a response reader still reads this process's output. The router
    sets [Stopped] once, under its pending-table lock, before it rejects the
    requests it held: a request registered after that would wait for an
    answer nothing reads. *)
type reader_state =
  | Reading
  | Stopped of reader_stop

(** A lent session's release handle. Only {!shutdown} resolves it. *)
type borrowed

(** What runs the language server, and what {!shutdown} must end. The router
    and the pool only read and write {!lsp_process.to_server} and
    {!lsp_process.from_server}, and never close them. *)
type session =
  | Host_process of
      { proc : Eio_unix.Process.ty Eio.Std.r
      ; stdin_w : [ Eio.Flow.sink_ty | Eio.Resource.close_ty ] Eio.Std.r
      ; stdout_r : [ Eio.Flow.source_ty | Eio.Resource.close_ty ] Eio.Std.r
      ; stderr_r : [ Eio.Flow.source_ty | Eio.Resource.close_ty ] Eio.Std.r
      }
      (** A child on this host whose three pipes this module opened. Ending
          it signals the child and closes them. *)
  | Borrowed of borrowed
      (** A server that runs elsewhere, whose stdin and stdout someone else
          lends for a while (a sandbox stdio session). Nothing here may close
          them. Ending it stops the reader that {!read_until_released} runs;
          the lender then closes the flows. *)

type lsp_process = {
  lang_id : string;
  session : session;
  to_server : Eio.Flow.sink_ty Eio.Std.r;  (** the server's stdin *)
  from_server : Eio.Flow.source_ty Eio.Std.r;  (** the server's stdout *)
  write_mutex : Eio.Mutex.t;
  transport_state : transport_state Atomic.t;
  reader_state : reader_state Atomic.t;
}

type spawn_error =
  | Command_not_found of string
  | Process_error of string

val pp_spawn_error : Format.formatter -> spawn_error -> unit

(** The languages this client knows. One variant rather than one string match
    per question, so a language cannot have a command and no root rule: every
    per-language function below is an exhaustive match. *)
type language =
  | Ocaml
  | Typescript
  | Javascript
  | Python
  | Rust
  | Go
  | C
  | Cpp
  | Swift
  | Java
  | Kotlin
  | Ruby
  | Php
  | Lua
  | Bash
  | Json
  | Yaml
  | Zig
  | Haskell
  | Elixir
  | Dart
  | Scala
  | Csharp
  | Markdown

(** Every variant once. The language test walks it against the exhaustive
    functions and fails when a variant is missing. *)
val all_languages : language list

(** The LSP languageId the server is initialised with; Bash is
    ["shellscript"] on the wire. *)
val lang_id_of_language : language -> string

val language_of_lang_id : string -> language option

(** The executable and argv that start this language's server: each
    server's documented stdio invocation, standing where the operator has
    not named another. *)
val command_of_language : language -> string * string list

(** Who answers "which command starts this language's server". The caller
    passes {!command_of_language} where nothing is configured, or the
    runtime's resolver where an operator named a server for a language. *)
type servers = language -> string * string list

(** What has to exist on disk before a language server answers about
    references outside the file it was given. *)
type reference_index =
  { artifact_suffix : string  (** e.g. [".ocaml-index"] *)
  ; search_root : string  (** directory under the project root to look in *)
  ; build_command : string  (** what a caller runs to produce it *)
  }

(** [None] where the server holds its own index and needs nothing on disk.

    Measured for OCaml: with no [.ocaml-index], [textDocument/references] on a
    two-file project answered one occurrence where the truth was three; after
    [dune build @ocaml-index] it answered all three, in both files. Every other
    language answers [None] because nobody has measured it here -- a statement
    about what this client checks, not a measurement. *)
val reference_index_of_language : language -> reference_index option

(** The files that make a directory a root for this language's server: the
    nearest ancestor holding any one of them is the root, so their order
    decides nothing. A language with no project file of its own is rooted at
    its checkout ([.git], a directory in a clone and a file in a git
    worktree). Never empty. The Keeper's sandbox read walks up from the
    opened file to the Keeper root with them. *)
val root_markers_of_language : language -> string list

(** The extensions a language owns, lower-case with the dot. *)
val extensions_of_language : language -> string list

(** Every extension a server here covers, in language order. *)
val covered_extensions : unit -> string list

(** The language of a file, by extension. [None] for a file no server here
    covers. *)
val language_of_path : string -> language option

(** How a memo ({!Ide_memo}) is spelled in a language's comment syntax.
    [None] for JSON, which has none. *)
val memo_markers_of_language : language -> Ide_memo.markers option

type memo_line_refusal =
  | Extension_unknown of string  (** the extension, lower-case with the dot, or [""] *)
  | No_comment_syntax of language

val memo_line_refusal_to_string : memo_line_refusal -> string

(** The comment markers a memo takes in the file at [path], or why it can
    take none there: the extension names no language here, or the language
    (JSON) has no comment. The writer spells the memo with them and the
    reader looks for them, so the two agree on every file by construction. *)
val memo_markers_of_path : string -> (Ide_memo.markers, memo_line_refusal) result

type memo_line_error =
  | Unwritable of memo_line_refusal  (** the file takes no memo at all *)
  | Breaks_comment of string
      (** the text would leave the comment it is written in: a block
          comment's closer or opener ({!Ide_memo.breaks_comment}), or in
          OCaml a double quote or a quoted-string opener, which the lexer
          reads as a string inside the comment. The reason names which. *)

val memo_line_error_to_string : memo_line_error -> string

(** The one comment line a memo becomes in the file at [path], or why it
    cannot become one there. The tool that writes it and the projection that
    records the call both spell it here, so neither writes a line that turns
    the rest of the file into comment, string or code. *)
val memo_line : path:string -> Ide_memo.t -> (string, memo_line_error) result

(** Language → command mapping. Returns [(executable, argv)] or [None]. *)
val command_for_lang : string -> (string * string list) option

(** Detect language from file extension, as the wire id the IDE proxy speaks.
    ["unknown"] for a file no server here covers. *)
val lang_of_path : string -> string

(** A process over lent flows: [to_server] is the server's stdin and
    [from_server] its stdout. Its session is a fresh {!Borrowed}. *)
val borrowed :
  lang_id:string ->
  to_server:Eio.Flow.sink_ty Eio.Std.r ->
  from_server:Eio.Flow.source_ty Eio.Std.r ->
  lsp_process

(** Raised by {!read_until_released} when a [Borrowed] session is ended. *)
exception Session_released

(** [read_until_released proc read_loop] runs [read_loop]. For a [Borrowed]
    session it also waits for {!shutdown}; when that comes first, [read_loop]
    is cancelled and {!Session_released} is raised. A [Host_process] reader
    ends instead when {!shutdown} closes its pipe. *)
val read_until_released : lsp_process -> (unit -> unit) -> unit

(** Write a complete Content-Length frame under this process's write mutex.
    No router table lock or other process's write lock is held. *)
val write_message : lsp_process -> string -> unit

val max_lsp_message_bytes : int
(** Maximum incoming LSP message body, in bytes. Keeper sandbox document
    reads also use this as the upper bound for raw source bytes. *)

(** Read one complete LSP message from stdout. Returns the JSON payload string. *)
val read_message : _ Eio.Flow.source -> string

(** Spawn an LSP server process for the given language.

    The process is bound to [sw] — when the switch is turned off,
    the process is terminated automatically via [on_release]. *)
val spawn :
  sw:Eio.Switch.t ->
  servers:servers ->
  lang_id:string ->
  workspace_root:string ->
  Eio_unix.Process.mgr_ty Eio.Resource.t ->
  (lsp_process, spawn_error) result

(** Tear down a spawned LSP process whose [initialize] failed or that is being
    evicted: ends the session. A [Host_process] child is signalled and its
    three pipes ([stdin_w], [stdout_r], [stderr_r]) are closed. A [Borrowed]
    session's [release] is resolved, and no flow is closed. The stderr-drain and response-reader fibers exit on
    the resulting close. Non-blocking — safe to call while holding the spawn
    mutex. Without it, a proc bound to the server-lifetime switch leaks until
    shutdown (#21546). *)
val shutdown : lsp_process -> unit
