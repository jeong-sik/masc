(** The file a Keeper's language-server question is about, read on the
    sandbox side (RFC keeper-lsp-runs-inside-the-sandbox D3).

    One command on the endpoint opens the file the way Read does
    ({!Keeper_sandbox_read_backend.confined_open_prelude}: a regular file,
    reached under the Keeper root, the root still spelled as configured),
    walks up from the opened file for the language's root markers the way
    {!Lsp_project_root.resolve} walks a host tree, looks for the reference
    index when the question needs one, checks that the session could start
    the server, and prints the file.

    The read runs before the question's session opens. It takes the same
    endpoint lease as the session, so inside the session an endpoint with
    [max_concurrent_sessions = 1] would wait for itself. *)

type server =
  | Found
      (** The program is there, and so is the interpreter its [#!] line
          names, if it has one. *)
  | Interpreter_unchecked of { first_line : string }
      (** The program is there, and its [#!] line is one this module does
          not read: an [env] option or assignment, a blank inside [env]'s
          argument, or a relative interpreter. The session opens; a server
          that then ends with 127 is a server that exited. *)
  | Interpreter_header_incomplete
      (** The server's interpreter line could not be read in a bounded prefix.
          The session can still try the program. *)

type project =
  | Project of
      { root : string
      ; reference_index : Lsp_reference_index.presence
            (** [Present] when the question or the language needs no
                index. *)
      ; server : server
            (** The session runs in [root], so the server is looked up only
                once there is one. *)
      }
  | No_project of { markers : string list }
      (** No directory from the file up to the Keeper root holds a marker. *)

type missing =
  | Program of { program : string }
      (** Not on the payload's [PATH], or, named with a slash, not a regular
          executable file; a relative name is read from the project root. *)
  | Interpreter of
      { executable : string  (** where the program was found *)
      ; interpreter : string  (** as the [#!] line names it *)
      }

type t = private
  { document : Lsp_questions.document
        (** The opened file, named by what the endpoint resolved it to, with
            its bytes. A link inside the tree is followed here, so the
            document and its project root are named the same way. *)
  ; project : project
  }

type error =
  | Refused of Keeper_sandbox_read_backend.confined_open_refusal
      (** What Read would refuse for the same path, for the same reason. *)
  | Document_too_large of { limit_bytes : int }
      (** A document larger than the LSP source admission limit. *)
  | Server_missing of missing
      (** The session would end with 127 before the server read a byte,
          which inside the session looks the same as a server that exited
          (D2). Checked once the file opens and its project root is found,
          before the reference index. *)
  | Read_failed of string
      (** The command did not run, ended with a status this module does not
          give, or printed what it does not print. The text says which. *)

val read :
  runner:Masc_exec.Sandbox_target.runner ->
  keeper_root:string ->
  path:string ->
  language:Lsp_process_manager.language ->
  question:Lsp_questions.question option ->
  program:string ->
  (t, error) result
(** [keeper_root] and [path] are the endpoint's. [question] is the question
    asked at a position, [None] for the file's outline; only references
    looks for the reference index. [program] is the server
    argv's first word, looked up as the shim looks it up: as named when it
    holds a slash (from the project root when relative), else in the
    payload's [PATH], the empty environment the session runs in. The runner
    must stream exact stdout chunks with bounded transport capture. The
    command reads at most one byte beyond the document limit and the capture
    is bounded on the caller as well. Success always contains the complete
    document. *)

val realpaths :
  runner:Masc_exec.Sandbox_target.runner ->
  string list ->
  ((string * string option) list, string) result
(** Each path with what the endpoint resolves it to, [None] where it does not
    open. One command for all of them. *)
