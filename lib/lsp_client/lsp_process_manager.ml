(** LSP Process Manager — spawn and manage language server processes.

    Handles the lifecycle of LSP server child processes:
    - Spawn via [Eio.Process] with stdin/stdout pipes
    - LSP JSON-RPC framing: [Content-Length] header parsing on stdout
    - Structured cleanup via [Eio.Switch]
    - Per-language command resolution *)

type transport_state = Open | Closed
exception Closed_transport

type reader_stop =
  | Output_ended
  | Reader_failed of string

type reader_state =
  | Reading
  | Stopped of reader_stop

type borrowed =
  { released : unit Eio.Promise.t
  ; release : unit Eio.Promise.u
  }

type session =
  | Host_process of
      { proc : Eio_unix.Process.ty Eio.Std.r
      ; stdin_w : [ Eio.Flow.sink_ty | Eio.Resource.close_ty ] Eio.Std.r
      ; stdout_r : [ Eio.Flow.source_ty | Eio.Resource.close_ty ] Eio.Std.r
      ; stderr_r : [ Eio.Flow.source_ty | Eio.Resource.close_ty ] Eio.Std.r
      }
  | Borrowed of borrowed

type lsp_process =
  { lang_id : string
  ; session : session
  ; to_server : Eio.Flow.sink_ty Eio.Std.r
  ; from_server : Eio.Flow.source_ty Eio.Std.r
  ; write_mutex : Eio.Mutex.t
  ; transport_state : transport_state Atomic.t
  ; reader_state : reader_state Atomic.t
  }

exception Session_released

let borrowed ~lang_id ~to_server ~from_server =
  let released, release = Eio.Promise.create () in
  { lang_id
  ; session = Borrowed { released; release }
  ; to_server
  ; from_server
  ; write_mutex = Eio.Mutex.create ()
  ; transport_state = Atomic.make Open
  ; reader_state = Atomic.make Reading
  }
;;

let read_until_released (proc : lsp_process) read_loop =
  match proc.session with
  | Host_process _ -> read_loop ()
  | Borrowed { released; release = _ } ->
    Eio.Fiber.first read_loop (fun () ->
      Eio.Promise.await released;
      raise Session_released)
;;

type spawn_error =
  | Command_not_found of string
  | Process_error of string

let pp_spawn_error fmt = function
  | Command_not_found cmd -> Fmt.pf fmt "LSP server not found: %s" cmd
  | Process_error msg -> Fmt.pf fmt "LSP process error: %s" msg
;;

(* One row per language the client knows. A variant rather than string
   matches: adding a language fails to compile until its wire id, its
   command, its extensions and its root rule are all given, where a table
   keyed by string left the others silently answering "unknown". The
   commands are each server's documented stdio invocation; on the host this
   was written on, ocamllsp, rust-analyzer, clangd and sourcekit-lsp were
   present and answered, the rest were not installed.
   An operator who runs a different server for a language points at it in
   runtime.toml; this table is what stands when nothing is said. *)
type reference_index =
  { artifact_suffix : string
  ; search_root : string
  ; build_command : string
  }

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

(* Every variant once, in the order the wire and the error texts list them.
   The compiler cannot check a list against a sum; the language test walks
   this list against the exhaustive functions below and fails when a
   variant is missing here. *)
let all_languages =
  [ Ocaml; Typescript; Javascript; Python; Rust; Go; C; Cpp; Swift; Java; Kotlin
  ; Ruby; Php; Lua; Bash; Json; Yaml; Zig; Haskell; Elixir; Dart; Scala; Csharp
  ; Markdown ]
;;

(* The LSP languageId each server is initialised with. Bash is
   "shellscript" on the wire, the name the protocol registers for it. *)
let lang_id_of_language = function
  | Ocaml -> "ocaml"
  | Typescript -> "typescript"
  | Javascript -> "javascript"
  | Python -> "python"
  | Rust -> "rust"
  | Go -> "go"
  | C -> "c"
  | Cpp -> "cpp"
  | Swift -> "swift"
  | Java -> "java"
  | Kotlin -> "kotlin"
  | Ruby -> "ruby"
  | Php -> "php"
  | Lua -> "lua"
  | Bash -> "shellscript"
  | Json -> "json"
  | Yaml -> "yaml"
  | Zig -> "zig"
  | Haskell -> "haskell"
  | Elixir -> "elixir"
  | Dart -> "dart"
  | Scala -> "scala"
  | Csharp -> "csharp"
  | Markdown -> "markdown"
;;

let language_of_lang_id id =
  List.find_opt (fun language -> String.equal (lang_id_of_language language) id) all_languages
;;

let command_of_language = function
  | Ocaml -> "ocamllsp", [ "ocamllsp" ]
  | Typescript | Javascript ->
    "typescript-language-server", [ "typescript-language-server"; "--stdio" ]
  | Python -> "pyright-langserver", [ "pyright-langserver"; "--stdio" ]
  | Rust -> "rust-analyzer", [ "rust-analyzer" ]
  | Go -> "gopls", [ "gopls" ]
  | C | Cpp -> "clangd", [ "clangd" ]
  | Swift -> "sourcekit-lsp", [ "sourcekit-lsp" ]
  | Java -> "jdtls", [ "jdtls" ]
  | Kotlin -> "kotlin-language-server", [ "kotlin-language-server" ]
  | Ruby -> "ruby-lsp", [ "ruby-lsp" ]
  | Php -> "intelephense", [ "intelephense"; "--stdio" ]
  | Lua -> "lua-language-server", [ "lua-language-server" ]
  | Bash -> "bash-language-server", [ "bash-language-server"; "start" ]
  | Json -> "vscode-json-language-server", [ "vscode-json-language-server"; "--stdio" ]
  | Yaml -> "yaml-language-server", [ "yaml-language-server"; "--stdio" ]
  | Zig -> "zls", [ "zls" ]
  | Haskell -> "haskell-language-server-wrapper", [ "haskell-language-server-wrapper"; "--lsp" ]
  | Elixir -> "elixir-ls", [ "elixir-ls" ]
  | Dart -> "dart", [ "dart"; "language-server" ]
  | Scala -> "metals", [ "metals" ]
  | Csharp -> "csharp-ls", [ "csharp-ls" ]
  | Markdown -> "marksman", [ "marksman"; "server" ]
;;

(* [.git] marks a checkout. It is a directory in a clone and a file in a git
   worktree; the root finder only asks whether it exists. *)
let checkout_marker = ".git"

(* The files that make a directory a root for this language's server. A
   language with no project file of its own -- a shell script, a JSON or YAML
   document, a C# solution named by a pattern rather than a fixed file, a
   Markdown page -- is rooted at its checkout, so its server reads that one
   project and not every clone under the Keeper root. Python is rooted at its
   own project file where one is nearer, and at its checkout otherwise
   (RFC keeper-lsp-runs-inside-the-sandbox D8). [dune-workspace] sits above
   [dune-project] in a multi-project tree, so it only wins where no
   [dune-project] is nearer. *)
let root_markers_of_language = function
  | Ocaml -> [ "dune-project"; "dune-workspace" ]
  | Typescript -> [ "tsconfig.json"; "package.json" ]
  | Javascript -> [ "jsconfig.json"; "package.json" ]
  | Python -> [ "pyproject.toml"; "setup.py"; "setup.cfg"; checkout_marker ]
  | Rust -> [ "Cargo.toml" ]
  | Go -> [ "go.mod" ]
  | C | Cpp -> [ "compile_commands.json"; "CMakeLists.txt"; "Makefile" ]
  | Swift -> [ "Package.swift" ]
  | Java -> [ "pom.xml"; "build.gradle"; "build.gradle.kts" ]
  | Kotlin -> [ "build.gradle.kts"; "settings.gradle.kts"; "build.gradle" ]
  | Ruby -> [ "Gemfile" ]
  | Php -> [ "composer.json" ]
  | Lua -> [ ".luarc.json" ]
  | Bash | Json | Yaml | Csharp | Markdown -> [ checkout_marker ]
  | Zig -> [ "build.zig" ]
  | Haskell -> [ "stack.yaml"; "cabal.project" ]
  | Elixir -> [ "mix.exs" ]
  | Dart -> [ "pubspec.yaml" ]
  | Scala -> [ "build.sbt" ]
;;

(* What a language server needs on disk before it can answer about references
   in files other than the one it was given. Measured for OCaml: with no
   .ocaml-index, references on a two-file project answered 1 occurrence where
   the truth was 3; after `dune build @ocaml-index` (0.33 s on that project) it
   answered all 3, across both files.

   Every other language is [None]: their servers hold the index themselves,
   or nobody has measured them here. [None] means "no precondition this
   client checks", not "measured as needing nothing". *)
let reference_index_of_language = function
  | Ocaml ->
    Some
      { artifact_suffix = ".ocaml-index"
      ; search_root = "_build"
      ; build_command = "dune build @ocaml-index"
      }
  | Typescript | Javascript | Python | Rust | Go | C | Cpp | Swift | Java | Kotlin | Ruby
  | Php | Lua | Bash | Json | Yaml | Zig | Haskell | Elixir | Dart | Scala | Csharp
  | Markdown ->
    None
;;

(* Variables that redirect this language's toolchain to a build directory other
   than the one under [~workspace_root]. Inherited from masc they override the
   root the caller asked for, and the symptom is not an error: measured on a
   two-file project with its index built, references answered 3 occurrences
   with a clean environment and 1 with DUNE_BUILD_DIR pointing at another
   tree's build. Same project, same index, same position.

   The working directory was checked the same way and does not do this:
   ocamllsp resolves merlin config from rootUri, and a server started in an
   unrelated directory still answered 3. So the cwd is left alone. *)
let redirecting_variables_of_language = function
  | Ocaml -> [ "DUNE_BUILD_DIR"; "DUNE_WORKSPACE" ]
  | Typescript | Javascript | Python | Rust | Go | C | Cpp | Swift | Java | Kotlin | Ruby
  | Php | Lua | Bash | Json | Yaml | Zig | Haskell | Elixir | Dart | Scala | Csharp
  | Markdown ->
    []
;;

(* The extensions a language owns, lower-case with the dot. One table, read
   both ways: {!language_of_extension} searches it, and the error text that
   names what is covered is built from it. *)
let extensions_of_language = function
  | Ocaml -> [ ".ml"; ".mli" ]
  | Typescript -> [ ".ts"; ".tsx" ]
  | Javascript -> [ ".js"; ".jsx"; ".mjs"; ".cjs" ]
  | Python -> [ ".py"; ".pyi" ]
  | Rust -> [ ".rs" ]
  | Go -> [ ".go" ]
  | C -> [ ".c"; ".h" ]
  | Cpp -> [ ".cc"; ".cpp"; ".cxx"; ".hpp"; ".hh"; ".hxx" ]
  | Swift -> [ ".swift" ]
  | Java -> [ ".java" ]
  | Kotlin -> [ ".kt"; ".kts" ]
  | Ruby -> [ ".rb" ]
  | Php -> [ ".php" ]
  | Lua -> [ ".lua" ]
  | Bash -> [ ".sh"; ".bash"; ".zsh" ]
  | Json -> [ ".json" ]
  | Yaml -> [ ".yml"; ".yaml" ]
  | Zig -> [ ".zig" ]
  | Haskell -> [ ".hs" ]
  | Elixir -> [ ".ex"; ".exs" ]
  | Dart -> [ ".dart" ]
  | Scala -> [ ".scala"; ".sc" ]
  | Csharp -> [ ".cs" ]
  | Markdown -> [ ".md"; ".markdown" ]
;;

let language_of_extension ext =
  List.find_opt (fun language -> List.mem ext (extensions_of_language language)) all_languages
;;

(* How a memo (Ide_memo) is spelled in each language's comment syntax.
   [None] is the one language with no comment syntax at all: a memo cannot
   stand in JSON. *)
let memo_markers_of_language = function
  | Ocaml -> Some (Ide_memo.Block { opens = "(*"; closes = "*)" })
  | Typescript | Javascript | Rust | Go | C | Cpp | Swift | Java | Kotlin | Php | Zig | Dart
  | Scala | Csharp -> Some (Ide_memo.Line "//")
  | Python | Ruby | Bash | Yaml | Elixir -> Some (Ide_memo.Line "#")
  | Lua | Haskell -> Some (Ide_memo.Line "--")
  | Markdown -> Some (Ide_memo.Block { opens = "<!--"; closes = "-->" })
  | Json -> None
;;

type memo_line_refusal =
  | Extension_unknown of string
  | No_comment_syntax of language

let memo_line_refusal_to_string = function
  | Extension_unknown "" -> "the file has no extension, so no language here owns it"
  | Extension_unknown ext -> Printf.sprintf "no language here owns the extension %s" ext
  | No_comment_syntax language ->
    Printf.sprintf "%s has no comment syntax, so a memo cannot stand in it"
      (lang_id_of_language language)
;;

(* The language and comment markers of the file at [path]: what the writer
   spells a memo with and the reader looks for. *)
let memo_language_of_path path =
  let extension = String.lowercase_ascii (Filename.extension path) in
  match language_of_extension extension with
  | None -> Error (Extension_unknown extension)
  | Some language ->
    (match memo_markers_of_language language with
     | None -> Error (No_comment_syntax language)
     | Some markers -> Ok (language, markers))
;;

let memo_markers_of_path path = Result.map snd (memo_language_of_path path)

type memo_line_error =
  | Unwritable of memo_line_refusal
  | Breaks_comment of string

let memo_line_error_to_string = function
  | Unwritable refusal -> memo_line_refusal_to_string refusal
  | Breaks_comment why -> "the memo would not stay inside its comment: " ^ why
;;

(* OCaml lexes string literals inside comments, so a double quote, or a
   quoted-string opener (a left brace, an optional lower-case id or a
   percent-sign extension, then a bar), in the text starts a string the
   comment's closer cannot end, and the rest of the file is read as that
   string. The same rule is why this comment names those characters instead
   of writing them. *)
let ocaml_string_opener_in text =
  let n = String.length text in
  let rec quoted_id_then_bar i =
    i < n
    &&
    match text.[i] with
    | '|' -> true
    | 'a' .. 'z' | '_' -> quoted_id_then_bar (i + 1)
    | _ -> false
  in
  let rec from i =
    i < n
    &&
    match text.[i] with
    | '"' -> true
    | '{' -> (i + 1 < n && Char.equal text.[i + 1] '%') || quoted_id_then_bar (i + 1) || from (i + 1)
    | _ -> from (i + 1)
  in
  from 0
;;

(* Java turns a [\uXXXX] escape into its character before it lexes, so
   [\u000a] (any number of [u]s, either case of hex) in a [//] comment is a
   real line break and the rest of the memo is code. *)
let java_line_break_escape_in text =
  let n = String.length text in
  let lower = String.lowercase_ascii text in
  let rec after_us i = if i < n && Char.equal lower.[i] 'u' then after_us (i + 1) else i in
  let rec from i =
    i < n
    &&
    ((Char.equal text.[i] '\\'
      && i + 1 < n
      && Char.equal lower.[i + 1] 'u'
      &&
      let hex = after_us (i + 1) in
      hex + 4 <= n
      && (String.equal (String.sub lower hex 4) "000a" || String.equal (String.sub lower hex 4) "000d"))
     || from (i + 1))
  in
  from 0
;;

let language_breaks_comment language (memo : Ide_memo.t) =
  match language with
  | Ocaml ->
    if ocaml_string_opener_in memo.text
    then Some "the text has \" or {|, which OCaml reads as a string inside the comment"
    else None
  | C | Cpp ->
    (* A backslash at the end of a line splices the next source line into
       the [//] comment, and the memo sits above a line of code. *)
    if String.ends_with ~suffix:"\\" memo.text
    then Some "the text ends in \\, which joins the next line into the comment"
    else None
  | Java ->
    if java_line_break_escape_in memo.text
    then Some "the text has \\u000a or \\u000d, which Java reads as a line break"
    else None
  | Php ->
    if Ide_memo.contains ~sub:"?>" memo.text
    then Some "the text has ?>, which ends the PHP block and the comment with it"
    else None
  | Typescript | Javascript | Rust | Go | Swift | Kotlin | Zig | Dart | Scala | Csharp | Python
  | Ruby | Bash | Yaml | Elixir | Lua | Haskell | Markdown | Json ->
    None
;;

let memo_line ~path (memo : Ide_memo.t) =
  match memo_language_of_path path with
  | Error refusal -> Error (Unwritable refusal)
  | Ok (language, markers) ->
    (match Ide_memo.breaks_comment markers memo, language_breaks_comment language memo with
     | Some why, _ | None, Some why -> Error (Breaks_comment why)
     | None, None -> Ok (Ide_memo.to_line markers memo))
;;

let covered_extensions () = List.concat_map extensions_of_language all_languages

(* Who answers "which command starts this language's server": the table
   above when nothing is said, the operator's [lsp.servers] entry for a
   language when there is one. Threaded in by the caller rather than read
   here, because this library sits below the module that reads
   runtime.toml. *)
type servers = language -> string * string list

(** Language → command mapping. Returns [(executable, argv)] or [None]. *)
let command_for_lang lang_id =
  Option.map command_of_language (language_of_lang_id lang_id)
;;

(** Detect the language of a file from its extension. [Filename.extension] and
    [String.lowercase_ascii] are total (no extension yields [""]), so no guard
    is needed around them. *)
let language_of_path file_path =
  Filename.extension file_path |> String.lowercase_ascii |> language_of_extension
;;

(** Detect language from file extension, as the wire id the IDE proxy speaks.
    ["unknown"] where {!language_of_path} answers [None]. *)
let lang_of_path file_path =
  match language_of_path file_path with
  | Some language -> lang_id_of_language language
  | None -> "unknown"
;;

(** Check that an executable exists on [PATH]. *)
let command_exists cmd =
  Executable_path.path_has_executable cmd
;;

(** Write a JSON-RPC message to the process stdin with Content-Length framing.

    LSP spec: messages are framed as
    {[ Content-Length: <N>\r\n\r\n<payload> ]} *)
let write_message (proc : lsp_process) (json : string) =
  let payload = Bytes.unsafe_of_string json in
  let header = Printf.sprintf "Content-Length: %d\r\n\r\n" (Bytes.length payload) in
  Eio.Mutex.use_ro proc.write_mutex (fun () ->
    match Atomic.get proc.transport_state with
    | Closed -> raise Closed_transport
    | Open ->
      try
        Eio.Flow.copy_string header proc.to_server;
        Eio.Flow.copy_string json proc.to_server
      with
      | Invalid_argument _ as exn ->
        (* A concurrent owned shutdown can close the FD after the check.
           Preserve unrelated programming errors; never inspect error text. *)
        let state=Atomic.get proc.transport_state in
        Atomic.set proc.transport_state Closed;
        (match state with
        | Closed -> raise Closed_transport
        | Open -> raise exn)
      | exn -> (* cancel-guard-ok: close ownership before unlocking a partial frame *)
        Atomic.set proc.transport_state Closed;
        raise exn)
;;

let max_lsp_header_line_bytes = 8 * 1024
let max_lsp_header_count = 64
let max_lsp_message_bytes = 64 * 1024 * 1024
let max_stderr_log_bytes = 4096

let close_quiet flow =
  try Eio.Flow.close flow with
  | Eio.Io _ | Unix.Unix_error _ | Sys_error _ -> ()
;;

(** Read exactly [n] bytes from a flow into a string. *)
let read_exact (flow : _ Eio.Flow.source) n =
  if n < 0 || n > max_lsp_message_bytes
  then
    failwith
      (Printf.sprintf
         "LSP message size %d out of bounds (0..%d)"
         n
         max_lsp_message_bytes);
  let buf = Cstruct.create n in
  Eio.Flow.read_exact flow buf;
  Cstruct.to_string buf
;;

(** Read a single header line (terminated by [\r\n]) from the flow.
    Returns the line content without the trailing [\r\n]. *)
let read_header_line (flow : _ Eio.Flow.source) =
  let buf = Buffer.create 64 in
  let ch = Cstruct.create 1 in
  let rec loop prev =
    Eio.Flow.read_exact flow ch;
    let c = Cstruct.get ch 0 in
    if c = '\n' && prev = '\r'
    then (
      let s = Buffer.contents buf in
      let len = String.length s in
      if len > 0 && String.get s (len - 1) = '\r' then String.sub s 0 (len - 1) else s)
    else if Buffer.length buf >= max_lsp_header_line_bytes
    then failwith "LSP header line exceeds maximum length"
    else (
      Buffer.add_char buf c;
      loop c)
  in
  loop '\000'
;;

type content_length_header =
  | Not_content_length
  | Valid_content_length of int
  | Invalid_content_length of string

(** Parse [Content-Length] value from a header line. *)
let parse_content_length line =
  let prefix = "Content-Length:" in
  if String.starts_with ~prefix line
  then (
    let raw =
      String.sub
        line
        (String.length prefix)
        (String.length line - String.length prefix)
      |> String.trim
    in
    match int_of_string_opt raw with
    | Some n when n >= 0 && n <= max_lsp_message_bytes -> Valid_content_length n
    | Some n ->
      Invalid_content_length
        (Printf.sprintf
           "LSP Content-Length %d out of bounds (0..%d)"
           n
           max_lsp_message_bytes)
    | None ->
      Invalid_content_length
        (Printf.sprintf "LSP Content-Length is not an integer: %S" raw))
  else Not_content_length
;;

(** Read one complete LSP message from stdout.

    Reads headers until empty line, then reads [Content-Length] bytes.
    Returns the JSON payload string. *)
let read_message (flow : _ Eio.Flow.source) =
  let rec read_headers header_count content_length =
    if header_count > max_lsp_header_count
    then failwith "LSP response exceeded maximum header count";
    let line = read_header_line flow in
    if String.length line = 0
    then (
      (* Empty line signals end of headers *)
      match content_length with
      | Some n -> read_exact flow n
      | None ->
        (* No Content-Length found; protocol violation.
              Return empty string so caller can detect and handle. *)
        "")
    else (
      match parse_content_length line with
      | Valid_content_length n -> read_headers (header_count + 1) (Some n)
      | Invalid_content_length reason -> failwith reason
      | Not_content_length -> read_headers (header_count + 1) content_length)
  in
  read_headers 0 None
;;

let drain_stderr ~lang_id stderr_r =
  let acc = Buffer.create 256 in
  let chunk = Cstruct.create 4096 in
  let flush_acc () =
    if Buffer.length acc > 0
    then (
      Log.Server.debug "LSP %s stderr: %s" lang_id (Buffer.contents acc);
      Buffer.clear acc)
  in
  try
    while true do
      let n = Eio.Flow.single_read stderr_r chunk in
      for i = 0 to n - 1 do
        let c = Cstruct.get chunk i in
        if Char.equal c '\n'
        then flush_acc ()
        else if not (Char.equal c '\r')
        then (
          Buffer.add_char acc c;
          if Buffer.length acc >= max_stderr_log_bytes then flush_acc ())
      done
    done
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | End_of_file -> flush_acc ()
  | exn ->
    flush_acc ();
    Log.Server.debug
      "LSP %s stderr reader ended: %s"
      lang_id
      (Printexc.to_string exn)
;;

(** Spawn an LSP server process for the given language.

    The process is bound to [sw] — when the switch is turned off,
    the process is terminated automatically via [on_release]. *)
let spawn
    ~sw
    ~(servers : servers)
    ~lang_id
    ~workspace_root
    (proc_mgr : Eio_unix.Process.mgr_ty Eio.Resource.t)
  : (lsp_process, spawn_error) result
  =
  match language_of_lang_id lang_id with
  | None -> Error (Command_not_found lang_id)
  | Some language ->
    let cmd, argv = servers language in
    if not (command_exists cmd)
    then Error (Command_not_found cmd)
    else (
      try
        let stdin_r, stdin_w = Eio.Process.pipe ~sw proc_mgr in
        let stdout_r, stdout_w =
          try Eio.Process.pipe ~sw proc_mgr with
          | exn ->
            let bt = Printexc.get_raw_backtrace () in
            close_quiet stdin_r;
            close_quiet stdin_w;
            Printexc.raise_with_backtrace exn bt
        in
        let stderr_r, stderr_w =
          try Eio.Process.pipe ~sw proc_mgr with
          | exn ->
            let bt = Printexc.get_raw_backtrace () in
            close_quiet stdin_r;
            close_quiet stdin_w;
            close_quiet stdout_r;
            close_quiet stdout_w;
            Printexc.raise_with_backtrace exn bt
        in
        let child_env =
          match language_of_lang_id lang_id with
          | None -> Unix.environment ()
          | Some language ->
            (match redirecting_variables_of_language language with
             | [] -> Unix.environment ()
             | redirecting ->
               Array.of_list
                 (List.filter
                    (fun binding ->
                      match String.index_opt binding '=' with
                      | None -> true
                      | Some at ->
                        let name = String.sub binding 0 at in
                        not (List.exists (String.equal name) redirecting))
                    (Array.to_list (Unix.environment ()))))
        in
        let proc =
          try
            Eio.Process.spawn
              ~sw
              proc_mgr
              ~stdin:stdin_r
              ~stdout:stdout_w
              ~stderr:stderr_w
              ~env:child_env
              argv
          with
          | exn ->
            let bt = Printexc.get_raw_backtrace () in
            close_quiet stdin_r;
            close_quiet stdin_w;
            close_quiet stdout_r;
            close_quiet stdout_w;
            close_quiet stderr_r;
            close_quiet stderr_w;
            Printexc.raise_with_backtrace exn bt
        in
        close_quiet stdin_r;
        close_quiet stdout_w;
        close_quiet stderr_w;
        (try
           Eio.Switch.on_release sw (fun () ->
             try Eio.Process.signal proc Sys.sigterm with
             | exn -> (* cancel-guard-ok: Eio 1.3 invokes Switch.on_release handlers under Cancel.protect from Switch.await_idle and the already-finished arm of Switch.on_release_full, so ambient cancellation cannot fire inside this one. *)
               Log.Server.debug
                 "LSP process signal failed for %s: %s"
                 lang_id
                 (Printexc.to_string exn));
           (* Drain stderr with bounded chunked reads — prevents pipe stall and OOM *)
           Eio.Fiber.fork ~sw (fun () -> drain_stderr ~lang_id stderr_r)
         with
         | exn ->
           let bt = Printexc.get_raw_backtrace () in
           close_quiet stdin_w;
           close_quiet stdout_r;
           close_quiet stderr_r;
           (try Eio.Process.signal proc Sys.sigterm with
            | Unix.Unix_error _ | Eio.Io _ | Sys_error _ -> ());
           Printexc.raise_with_backtrace exn bt);
        Ok { lang_id; session = Host_process { proc; stdin_w; stdout_r; stderr_r };
          to_server = (stdin_w :> Eio.Flow.sink_ty Eio.Std.r);
          from_server = (stdout_r :> Eio.Flow.source_ty Eio.Std.r);
          write_mutex=Eio.Mutex.create (); transport_state=Atomic.make Open;
          reader_state=Atomic.make Reading }
      with
      | Eio.Cancel.Cancelled _ as e -> raise e
      | exn -> Error (Process_error (Printexc.to_string exn)))
;;

(** Tear down a spawned LSP process whose initialization failed or that is
    being evicted. [spawn] binds the child, its 3 pipe FDs ([stdin_w],
    [stdout_r], [stderr_r], all held by the [Host_process] session), the
    stderr-drain fiber, and (via
    [Lsp_message_router.start_response_reader]) the response-reader fiber to the
    caller's [~sw] — which [Lsp_workspace_pool] scopes to the SERVER lifetime. Without
    this teardown a failed [initialize] orphans the proc + 3 pipe FDs + 2 reader
    fibers on that switch until server shutdown, and the next request re-spawns
    (issue #21546).

    Mechanism: closing [stdin_w], [stdout_r], and [stderr_r] releases all three
    FDs the record holds — every pipe FD bound to the switch. (Fiber exit on EOF
    is NOT FD release: signalling the child makes the drain fiber reach EOF and
    exit, but its [stderr_r] FD stays bound to the switch until explicitly
    closed.) Closing [stdout_r] also makes [Lsp_message_router.read_message]
    raise so the response-reader fiber exits; closing [stderr_r] ends the
    stderr-drain fiber's read. [Eio.Process.signal ... sigterm] stops the child.
    All operations are non-blocking, so this is safe to call while holding the
    spawn mutex. Each is best-effort and logs at debug on failure;
    [Eio.Cancel.Cancelled] is re-raised so cancellation still propagates. *)
let shutdown (proc : lsp_process) =
  Atomic.set proc.transport_state Closed;
  let quietly what f =
    try f () with
    | Eio.Cancel.Cancelled _ as e -> raise e
    | exn ->
      Log.Server.debug
        "LSP shutdown for %s: %s failed: %s"
        proc.lang_id
        what
        (Printexc.to_string exn)
  in
  match proc.session with
  | Host_process { proc = child; stdin_w; stdout_r; stderr_r } ->
    quietly "signal" (fun () -> Eio.Process.signal child Sys.sigterm);
    quietly "stdin_w close" (fun () -> Eio.Flow.close stdin_w);
    quietly "stdout_r close" (fun () -> Eio.Flow.close stdout_r);
    quietly "stderr_r close" (fun () -> Eio.Flow.close stderr_r)
  | Borrowed { released = _; release } ->
    (* The lender closes the flows when its callback returns; ending here
       only stops this side's reader. A second shutdown finds it resolved. *)
    ignore (Eio.Promise.try_resolve release () : bool)
;;
