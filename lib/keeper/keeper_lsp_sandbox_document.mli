(** The file a Keeper's language-server question is about, read on the
    sandbox side (RFC keeper-lsp-runs-inside-the-sandbox D3).

    One command on the endpoint opens the file the way Read does
    ({!Keeper_sandbox_read_backend.confined_open_prelude}: a regular file,
    reached under the Keeper root, the root still spelled as configured),
    walks up from the opened file for the language's root markers the way
    {!Lsp_project_root.resolve} walks a host tree, looks for the reference
    index when the question needs one, and prints the file.

    The read runs before the question's session opens. It takes the same
    endpoint lease as the session, so inside the session an endpoint with
    [max_concurrent_sessions = 1] would wait for itself. *)

type project =
  | Project of
      { root : string
      ; reference_index : Lsp_reference_index.presence
            (** [Present] when the question or the language needs no
                index. *)
      }
  | No_project of { markers : string list }
      (** No directory from the file up to the Keeper root holds a marker. *)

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
  | Read_failed of string
      (** The command did not run, ended with a status this module does not
          give, or printed what it does not print. The text says which. *)

val read :
  runner:Masc_exec.Sandbox_target.runner ->
  keeper_root:string ->
  path:string ->
  language:Lsp_process_manager.language ->
  question:Lsp_questions.question ->
  (t, error) result
(** [keeper_root] and [path] are the endpoint's. The runner must stream
    exact stdout chunks with bounded transport capture. The command reads
    at most one byte beyond the document limit and the capture is bounded
    on the caller as well. Success always contains the complete document. *)

val realpaths :
  runner:Masc_exec.Sandbox_target.runner ->
  string list ->
  ((string * string option) list, string) result
(** Each path with what the endpoint resolves it to, [None] where it does not
    open. One command for all of them. *)
