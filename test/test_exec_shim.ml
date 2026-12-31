open Alcotest

(* Tests for the masc-exec-shim library (Phase 1 SSH remote execution lane,
   spec §4.2).  The kill policy and status mapping are asserted as pure
   decisions, with no real signals.  Config and env file tests read real files
   in temporary directories; the FIFO case reads in a forked child under an
   alarm, so a read that blocks fails the test instead of hanging it. *)

let show_kill_action = function
  | Exec_shim.Sigterm_pgid -> "Sigterm_pgid"
  | Exec_shim.Wait_grace g -> Printf.sprintf "Wait_grace %g" g
  | Exec_shim.Sigkill_pgid -> "Sigkill_pgid"

let kill_action = testable (fun fmt a -> Format.pp_print_string fmt (show_kill_action a)) ( = )

let shim_env = [ ("HOME", "/home/dev")
               ; ("USER", "dev")
               ; ("TMPDIR", "/scratch")
               ; ("SSH_CONNECTION", "10.0.0.1 22 10.0.0.2 2222")
               ; ("SHELL", "/bin/bash") ]

(* {1 env synthesis} *)

let test_minimal_base_env () =
  let env = Exec_shim.synthesize_env ~endpoint_env:Exec_shim.no_endpoint_env ~path:Exec_shim.default_base_path ~base_env:shim_env ~allowlist:[] ~request_env:[] in
  check (option string) "PATH is the fixed minimal value"
    (Some Exec_shim.default_base_path) (List.assoc_opt "PATH" env);
  check (option string) "HOME from shim env" (Some "/home/dev") (List.assoc_opt "HOME" env);
  check (option string) "USER from shim env" (Some "dev") (List.assoc_opt "USER" env);
  check (option string) "TMPDIR from shim env" (Some "/scratch") (List.assoc_opt "TMPDIR" env);
  check int "base env is exactly PATH/HOME/USER/TMPDIR" 4 (List.length env)

let test_base_env_defaults () =
  let env = Exec_shim.synthesize_env ~endpoint_env:Exec_shim.no_endpoint_env ~path:Exec_shim.default_base_path ~base_env:[] ~allowlist:[] ~request_env:[] in
  check (option string) "HOME default" (Some "/tmp") (List.assoc_opt "HOME" env);
  check (option string) "USER default" (Some "masc") (List.assoc_opt "USER" env);
  check (option string) "TMPDIR default" (Some "/tmp") (List.assoc_opt "TMPDIR" env)

let test_allowlist_overlay_survives () =
  let env = Exec_shim.synthesize_env ~endpoint_env:Exec_shim.no_endpoint_env ~path:Exec_shim.default_base_path ~base_env:shim_env ~allowlist:[ "FOO" ]
      ~request_env:[ ("FOO", "ok"); ("BAR", "not-allowlisted") ] in
  check (option string) "allowlisted FOO kept" (Some "ok") (List.assoc_opt "FOO" env);
  check (option string) "non-allowlisted BAR dropped" None (List.assoc_opt "BAR" env)

let test_runtime_identity_env_survives_empty_allowlist () =
  let env =
    Exec_shim.synthesize_env ~endpoint_env:Exec_shim.no_endpoint_env ~path:Exec_shim.default_base_path ~base_env:shim_env ~allowlist:[]
      ~request_env:
        [ "GH_CONFIG_DIR", "/srv/masc/playground/keeper-a/.config/gh"
        ; "GIT_TERMINAL_PROMPT", "0"
        ; "GIT_AUTHOR_NAME", "keeper-a"
        ; "GIT_COMMITTER_NAME", "keeper-a"
        ; "LANG", "C"
        ]
  in
  check (option string) "runtime GitHub identity kept"
    (Some "/srv/masc/playground/keeper-a/.config/gh")
    (List.assoc_opt "GH_CONFIG_DIR" env);
  check (option string) "runtime prompt guard kept" (Some "0")
    (List.assoc_opt "GIT_TERMINAL_PROMPT" env);
  check (option string) "runtime commit author kept" (Some "keeper-a")
    (List.assoc_opt "GIT_AUTHOR_NAME" env);
  check (option string) "runtime commit committer kept" (Some "keeper-a")
    (List.assoc_opt "GIT_COMMITTER_NAME" env);
  check (option string) "ordinary caller env still needs allowlisting" None
    (List.assoc_opt "LANG" env)

let test_denylist_beats_allowlist () =
  let env = Exec_shim.synthesize_env ~endpoint_env:Exec_shim.no_endpoint_env ~path:Exec_shim.default_base_path ~base_env:[]
      ~allowlist:[ "PATH"; "FOO" ]
      ~request_env:[ ("PATH", "/evil/bin"); ("FOO", "ok") ] in
  check bool "wire PATH dropped" true (List.assoc_opt "PATH" env <> Some "/evil/bin");
  check (option string) "FOO kept" (Some "ok") (List.assoc_opt "FOO" env)

let test_denylist_names () =
  let wire = [ ("PATH", "/evil/bin")
             ; ("HOME", "/evil/home")
             ; ("LD_PRELOAD", "/evil.so")
             ; ("LD_LIBRARY_PATH", "/evil/lib")
             ; ("DYLD_INSERT_LIBRARIES", "/evil.dylib")
             ; ("DYLD_PRINT_LIBRARIES", "1")
             ; ("BASH_ENV", "/evil.sh")
             ; ("ENV", "/evil.sh") ] in
  let env = Exec_shim.synthesize_env ~endpoint_env:Exec_shim.no_endpoint_env ~path:Exec_shim.default_base_path ~base_env:shim_env ~allowlist:(List.map fst wire)
      ~request_env:wire in
  List.iter
    (fun (k, v) ->
       check bool (k ^ " dropped despite allowlist") true (List.assoc_opt k env <> Some v))
    wire;
  check (option string) "base HOME survives wire HOME" (Some "/home/dev")
    (List.assoc_opt "HOME" env)

let test_denylisted_predicate () =
  List.iter (fun n -> check bool n true (Exec_ssh_protocol.denylisted_env_name n))
    [ "PATH"; "HOME"; "LD_PRELOAD"; "LD_LIBRARY_PATH"; "BASH_ENV"; "ENV"; "DYLD_X" ];
  List.iter (fun n -> check bool n false (Exec_ssh_protocol.denylisted_env_name n))
    [ "FOO"; "DYLD"; "path"; "HOMEBREW_PREFIX"; "ENVIRONMENT" ]

(* {1 kill policy} *)

let test_kill_policy_on_eof () =
  check (list kill_action) "SIGTERM pgid -> grace -> SIGKILL pgid"
    Exec_shim.[ Sigterm_pgid; Wait_grace kill_grace_sec; Sigkill_pgid ]
    (Exec_shim.kill_policy Exec_shim.On_eof)

let test_kill_policy_on_timeout () =
  check (list kill_action) "timeout uses the same escalation"
    Exec_shim.[ Sigterm_pgid; Wait_grace kill_grace_sec; Sigkill_pgid ]
    (Exec_shim.kill_policy Exec_shim.On_timeout)

let test_kill_policy_on_child_exit () =
  check (list kill_action) "child exit only reaps leftover group members"
    Exec_shim.[ Sigkill_pgid ] (Exec_shim.kill_policy Exec_shim.On_child_exit)

(* {1 waitpid status -> trailer} *)

let trailer_exit t = t.Exec_ssh_protocol.exit
let trailer_signal t = t.Exec_ssh_protocol.signal
let trailer_timed_out t = t.Exec_ssh_protocol.timed_out
let trailer_shim_error t = t.Exec_ssh_protocol.shim_error

let test_trailer_of_status_exit () =
  let t = Exec_shim.trailer_of_status ~v:Exec_ssh_protocol.newest ~timed_out:false (Unix.WEXITED 7) in
  check (option int) "exit" (Some 7) (trailer_exit t);
  check (option int) "signal" None (trailer_signal t);
  check bool "timed_out" false (trailer_timed_out t);
  check (option string) "shim_error" None (trailer_shim_error t);
  (* must satisfy the codec's trailer invariants *)
  match Exec_ssh_protocol.parse_trailer (Exec_ssh_protocol.render_trailer t) with
  | Error e -> fail e
  | Ok t' -> check (option int) "roundtrip exit" (Some 7) t'.Exec_ssh_protocol.exit

let test_trailer_of_status_signal_timeout () =
  (* WSIGNALED carries OCaml's abstract signal code (Sys.sigterm = -11);
     the trailer must carry the host OS number (15 on Linux/macOS). *)
  let t = Exec_shim.trailer_of_status ~v:Exec_ssh_protocol.newest ~timed_out:true (Unix.WSIGNALED Sys.sigterm) in
  check (option int) "exit" None (trailer_exit t);
  check (option int) "signal" (Some 15) (trailer_signal t);
  check bool "timed_out" true (trailer_timed_out t);
  match Exec_ssh_protocol.parse_trailer (Exec_ssh_protocol.render_trailer t) with
  | Error e -> fail e
  | Ok t' ->
    check (option int) "roundtrip signal" (Some 15) t'.Exec_ssh_protocol.signal;
    check bool "roundtrip timed_out" true t'.Exec_ssh_protocol.timed_out

let test_host_signal_number () =
  check int "SIGKILL" 9 (Exec_shim.host_signal_number Sys.sigkill);
  check int "SIGTERM" 15 (Exec_shim.host_signal_number Sys.sigterm);
  check int "SIGINT" 2 (Exec_shim.host_signal_number Sys.sigint)

(* {1 config file} *)

let test_parse_config_ok () =
  let content = "# masc-exec-shim test config\n\nremote_root=/srv/masc/playground\nenv_allowlist=FOO, BAR ,BAZ\n" in
  match Exec_shim.parse_config content with
  | Error e -> fail (Exec_shim.Error.to_string e)
  | Ok c ->
    check string "remote_root" "/srv/masc/playground" c.Exec_shim.remote_root;
    check (list string) "env_allowlist" [ "FOO"; "BAR"; "BAZ" ] c.Exec_shim.env_allowlist;
    check (list string) "payload path defaults to the fixed base"
      Exec_shim.default_payload_path c.Exec_shim.payload_path

(* The box. *)
let show_error_kind = function
  | Exec_shim.Error.Jail_violation -> "Jail_violation"
  | Exec_shim.Error.Config_error -> "Config_error"
  | Exec_shim.Error.Effect_box_error -> "Effect_box_error"
  | Exec_shim.Error.Shim_error -> "Shim_error"

let error_kind =
  testable (fun fmt k -> Format.pp_print_string fmt (show_error_kind k)) ( = )

let test_error_codes_and_wire_format () =
  check string "jail_error_code SSOT"
    (Exec_shim.Error.code Exec_shim.Error.Jail_violation)
    Exec_shim.jail_error_code;
  check string "config_error_code SSOT"
    (Exec_shim.Error.code Exec_shim.Error.Config_error)
    Exec_shim.config_error_code;
  check string "effect_box_error_code SSOT"
    (Exec_shim.Error.code Exec_shim.Error.Effect_box_error)
    Exec_shim.effect_box_error_code;
  check string "Shim_error wire format"
    "remote_ssh_shim_error: empty argv"
    (Exec_shim.Error.to_string (Exec_shim.Error.make Exec_shim.Error.Shim_error "empty argv"))

let plan_label = function
  | Exec_shim.Run_boxed Exec_shim.Observe_box -> "boxed:observe"
  | Exec_shim.Run_boxed Exec_shim.Guest_local_box -> "boxed:guest_local"
  | Exec_shim.Run_boxed Exec_shim.Effect_box -> "boxed:effect"
  | Exec_shim.Run_boxed Exec_shim.Terminal_box -> "boxed:terminal"
  | Exec_shim.Refuse_observe_unsupported -> "refuse:observe_unsupported"
  | Exec_shim.Refuse_effect_unsupported -> "refuse:effect_unsupported"

(* There is no unboxed run: each mode gets its box or a refusal, and each box
   asks its own question of the kernel. *)
let test_plan_for_mode () =
  let plan ~supported ~effect_supported mode =
    plan_label (Exec_shim.plan_for_mode ~supported ~effect_supported mode) in
  check string "effect is boxed on a host that can build its box" "boxed:effect"
    (plan ~supported:true ~effect_supported:true Exec_ssh_protocol.Effect);
  check string "effect is boxed where the observe box cannot be built" "boxed:effect"
    (plan ~supported:false ~effect_supported:true Exec_ssh_protocol.Effect);
  check string "effect is refused, never unboxed, where its box cannot be built"
    "refuse:effect_unsupported"
    (plan ~supported:true ~effect_supported:false Exec_ssh_protocol.Effect);
  check string "a terminal is boxed" "boxed:terminal"
    (plan ~supported:true ~effect_supported:true Exec_ssh_protocol.Terminal);
  check string "a terminal is refused where its box cannot be built" "refuse:effect_unsupported"
    (plan ~supported:true ~effect_supported:false Exec_ssh_protocol.Terminal);
  check string "observe is boxed" "boxed:observe"
    (plan ~supported:true ~effect_supported:true Exec_ssh_protocol.Observe);
  check string "observe is refused where its box cannot be built" "refuse:observe_unsupported"
    (plan ~supported:false ~effect_supported:true Exec_ssh_protocol.Observe);
  check string "observe does not need the effect box" "boxed:observe"
    (plan ~supported:true ~effect_supported:false Exec_ssh_protocol.Observe);
  check string "guest_local is boxed" "boxed:guest_local"
    (plan ~supported:true ~effect_supported:true Exec_ssh_protocol.Guest_local);
  check string "guest_local is refused where its box cannot be built" "refuse:observe_unsupported"
    (plan ~supported:false ~effect_supported:true Exec_ssh_protocol.Guest_local);
  check string "guest_local does not need the effect box" "boxed:guest_local"
    (plan ~supported:true ~effect_supported:false Exec_ssh_protocol.Guest_local)

let test_scratch_env () =
  let env = Exec_shim.scratch_env ~scratch:"/tmp/masc-observe-1-abc"
      [ "HOME", "/home/keeper"; "PATH", "/usr/bin"; "TMPDIR", "/tmp" ] in
  check (option string) "HOME is the scratch" (Some "/tmp/masc-observe-1-abc") (List.assoc_opt "HOME" env);
  check (option string) "TMPDIR is the scratch" (Some "/tmp/masc-observe-1-abc") (List.assoc_opt "TMPDIR" env);
  check (option string) "PATH is untouched" (Some "/usr/bin") (List.assoc_opt "PATH" env);
  check int "no duplicate names" 3 (List.length env)

let test_parse_config_scratch_root () =
  (match Exec_shim.parse_config "remote_root=/srv/masc
scratch_root=/tmp/masc-scratch
" with
   | Ok c -> check string "scratch_root" "/tmp/masc-scratch" c.Exec_shim.scratch_root
   | Error e -> fail (Exec_shim.Error.to_string e));
  (match Exec_shim.parse_config "remote_root=/srv/masc
" with
   | Ok c -> check string "absent scratch_root is the shared default" Exec_ssh_protocol.default_scratch_root c.Exec_shim.scratch_root
   | Error e -> fail (Exec_shim.Error.to_string e));
  (match Exec_shim.parse_config "remote_root=/srv/masc
scratch_root=relative/dir
" with
   | Ok _ -> fail "relative scratch_root accepted"
   | Error e -> check error_kind "relative scratch_root is a config error"
                  Exec_shim.Error.Config_error e.Exec_shim.Error.kind);
  match Exec_shim.parse_config "remote_root=/srv/masc
scratch_root=
" with
  | Ok _ -> fail "empty scratch_root accepted"
  | Error e -> check error_kind "empty scratch_root is a config error"
                 Exec_shim.Error.Config_error e.Exec_shim.Error.kind

let test_observe_support_is_consistent () =
  (* The probe and the plan read the same kernel answer; off Linux it is no. *)
  let supported = Exec_shim.observe_supported () in
  if Sys.os_type <> "Unix" || not (Sys.file_exists "/proc/version")
  then check bool "no Landlock outside Linux" false supported

let test_user_notif_support_is_consistent () =
  (* Task-1568 (#36032 follow-up, review 5192723206): the capability probe
     for the listener that records what a payload tried. Same invariant as
     [test_observe_support_is_consistent] — false off Linux — plus the
     probe must never raise: it forks and waits on a throwaway child that
     runs no payload, so an exception here means the fork/wait bookkeeping
     itself is broken, not that the kernel lacks the feature (a kernel
     that lacks it, or a seccomp policy above this process that filters
     seccomp(2) itself — e.g. running inside masc's own Execute sandbox —
     is a plain [false], never a raised exception). *)
  match Exec_shim.user_notif_supported () with
  | supported ->
    if Sys.os_type <> "Unix" || not (Sys.file_exists "/proc/version")
    then check bool "no seccomp listener support outside Linux" false supported
  | exception exn ->
    fail ("user_notif_supported raised: " ^ Printexc.to_string exn)

let test_parse_config_path_ok () =
  (* The toolchain is outside the system read roots, so the endpoint grants
     it: the Effect box has to read and execute what [path] names. *)
  let content =
    "remote_root=/masc-work\nread_roots=/home/opam/.opam\npath=/home/opam/.opam/5.5/bin:/usr/local/bin:/usr/bin:/bin\n"
  in
  match Exec_shim.parse_config content with
  | Error e -> fail (Exec_shim.Error.to_string e)
  | Ok c ->
    check (list string) "payload path from config"
      [ "/home/opam/.opam/5.5/bin"; "/usr/local/bin"; "/usr/bin"; "/bin" ]
      c.Exec_shim.payload_path

(* A layout as the shipped catalog states one: only the catalog's readers
   make a layout. *)
let layout ~path ~read_roots =
  let list entries = "[" ^ String.concat ", " (List.map (Printf.sprintf "%S") entries) ^ "]" in
  let shipped =
    Printf.sprintf "[images.fixture]\npath = %s\nread_roots = %s\n" (list path) (list read_roots)
  in
  match Masc.Keeper_sandbox_image_catalog.shipped_layouts ~shipped with
  | Ok [ (_, layout) ] -> layout
  | Ok _ -> fail "the fixture catalog holds one image"
  | Error e -> fail (Masc.Keeper_sandbox_image_catalog.load_error_to_string e)

(* The host writes a microVM guest's config itself (RFC
   effect-mode-stays-inside-the-keeper-root, D6), one per image from the
   shipped catalog (RFC guest-shim-config-follows-its-image D2). A guest runs
   the shim built from the host's own source, so every key it writes is a key
   this shim reads, and the toolchain an image's [path] names has to lie in
   what it declares: a config refused here fails every request on every guest
   of that image. The catalog is read from the binary, the bytes the server
   reads, and each config goes through the real writer. The two images' read
   roots are spelt here, so a writer that gave every image one image's layout
   is seen. *)
let test_each_shipped_image_config_is_accepted () =
  let module Host = Masc.Keeper_sandbox_microvm_shim in
  let module Catalog = Masc.Keeper_sandbox_image_catalog in
  match Masc.Keeper_sandbox_image_resolver.shipped_layouts () with
  | Error e -> fail ("the shipped catalog: " ^ Catalog.load_error_to_string e)
  | Ok images ->
    check (list string) "the shipped images" [ "base"; "ocaml" ] (List.map fst images);
    List.iter
      (fun (image, (layout : Catalog.layout)) ->
         let content = Host.shim_config_content layout in
         match Exec_shim.parse_config content with
         | Error e ->
           fail (image ^ ": the shim refused its guest config: " ^ Exec_shim.Error.to_string e)
         | Ok c ->
           check (list string) (image ^ ": the PATH the shim runs with") layout.path
             c.Exec_shim.payload_path;
           check (list string) (image ^ ": the write roots") [ "/masc-build" ] c.Exec_shim.write_roots;
           check string (image ^ ": the jail root is the work volume") "/masc-work"
             c.Exec_shim.remote_root;
           check (list string) (image ^ ": the read roots")
             (match image with
              | "ocaml" -> [ "/home/opam/.opam" ]
              | _ -> [])
             c.Exec_shim.read_roots)
      images

(* The lines the writer writes, for three layouts, read both as text and by
   the shim: a line the writer adds or drops is seen here, not a line the test
   spells itself. A layout with no read root writes no [read_roots=] line,
   because the shim refuses an empty value. *)
let test_the_guest_config_follows_the_image_layout () =
  let module Host = Masc.Keeper_sandbox_microvm_shim in
  List.iter
    (fun (label, path, read_roots) ->
       let config = Host.shim_config_content (layout ~path ~read_roots) in
       let roots_line =
         match read_roots with
         | [] -> ""
         | _ -> "read_roots=" ^ String.concat ":" read_roots ^ "\n"
       in
       check string (label ^ ": the lines the writer writes")
         ("remote_root=/masc-work\npath=" ^ String.concat ":" path ^ "\n"
         ^ "env_allowlist=GIT_CONFIG_GLOBAL\n"
         ^ roots_line ^ "write_roots=/masc-build\n")
         config;
       match Exec_shim.parse_config config with
       | Error e ->
         fail (label ^ ": the shim refused what the writer wrote: " ^ Exec_shim.Error.to_string e)
       | Ok c ->
         check (list string) (label ^ ": the read roots the shim reads") read_roots
           c.Exec_shim.read_roots;
         check (list string) (label ^ ": the write roots the shim reads") [ "/masc-build" ]
           c.Exec_shim.write_roots)
    [ ("an opam image", [ "/home/opam/.opam/5.5/bin"; "/usr/local/bin"; "/usr/bin"; "/bin" ],
       [ "/home/opam/.opam" ])
    ; ("an image whose toolchain is all under the system roots: no read root, no line",
       [ "/usr/local/bin"; "/usr/bin"; "/bin" ], [])
    ; ("an image with its toolchain in two places", [ "/opt/sdk/bin"; "/opt/tools/bin"; "/usr/bin" ],
       [ "/opt/sdk"; "/opt/tools" ])
    ]
  ; (* Read roots that do not cover the PATH are a catalog mistake, and the
       shim names the entry it cannot run. *)
    let config =
      Host.shim_config_content
        (layout ~path:[ "/home/opam/.opam/5.5/bin"; "/usr/bin" ] ~read_roots:[ "/opt/sdk" ])
    in
    match Exec_shim.parse_config config with
    | Ok _ -> fail "read roots that do not cover the PATH were accepted"
    | Error e ->
      check error_kind "read roots that do not cover the PATH are a config error"
        Exec_shim.Error.Config_error e.Exec_shim.Error.kind;
      check string "read roots that do not cover the PATH are refused"
        "path entry 1 is not under a system read root or a read_roots entry"
        e.Exec_shim.Error.detail


let test_parse_config_rejects_bad_path () =
  List.iter
    (fun (label, content) ->
      match Exec_shim.parse_config content with
      | Ok _ -> fail (label ^ " must be rejected")
      | Error e ->
        check error_kind (label ^ " config error kind")
          Exec_shim.Error.Config_error e.Exec_shim.Error.kind)
    [ "relative entry", "remote_root=/masc-work\npath=/usr/bin:relative/bin\n"
    ; "empty entry", "remote_root=/masc-work\npath=/usr/bin::/bin\n"
    ; "empty path", "remote_root=/masc-work\npath=\n"
    ]

let test_synthesize_env_takes_config_path () =
  let env =
    Exec_shim.synthesize_env ~endpoint_env:Exec_shim.no_endpoint_env ~path:"/home/opam/.opam/5.5/bin:/usr/bin"
      ~base_env:shim_env ~allowlist:[] ~request_env:[ ("PATH", "/wire/bin") ]
  in
  check (option string) "config path replaces the fixed base"
    (Some "/home/opam/.opam/5.5/bin:/usr/bin") (List.assoc_opt "PATH" env)

let test_parse_config_requires_root () =
  match Exec_shim.parse_config "env_allowlist=FOO\n" with
  | Ok _ -> fail "missing remote_root must be rejected"
  | Error e ->
    check error_kind "config error kind" Exec_shim.Error.Config_error e.Exec_shim.Error.kind

let test_parse_config_rejects_relative_root () =
  match Exec_shim.parse_config "remote_root=relative/path\n" with
  | Ok _ -> fail "relative remote_root must be rejected"
  | Error e ->
    check error_kind "config error kind" Exec_shim.Error.Config_error e.Exec_shim.Error.kind

let test_parse_config_rejects_unknown_key () =
  match Exec_shim.parse_config "remote_root=/srv/masc\nbogus=1\n" with
  | Ok _ -> fail "unknown keys must be rejected (typo-safe config)"
  | Error e ->
    check error_kind "config error kind" Exec_shim.Error.Config_error e.Exec_shim.Error.kind

(* {1 endpoint env file} *)

let env_file_fixture_path = "/etc/masc-exec-shim.env"

let endpoint_env_of content =
  match Exec_shim.parse_env_file ~path:env_file_fixture_path content with
  | Ok env -> env
  | Error e -> fail ("env file fixture rejected: " ^ Exec_shim.Error.to_string e)

let declared (env : Exec_shim.endpoint_env) =
  List.sort compare (env :> (string * string) list)

let test_env_file_declares_values_verbatim () =
  let env =
    endpoint_env_of
      (String.concat "\n"
         [ "# written from the task image"
         ; ""
         ; "VIRTUAL_ENV=/opt/venv"
         ; "LD_LIBRARY_PATH=/usr/local/cuda/lib64"
         ; "PS1=\\u@\\h $ "
         ; "JAVA_OPTS=-Dkey=value"
         ; "EMPTY="
         ; "  # an indented comment"
         ; "" ])
  in
  check (list (pair string string)) "each name with the rest of its line"
    [ "EMPTY", ""
    ; "JAVA_OPTS", "-Dkey=value"
    ; "LD_LIBRARY_PATH", "/usr/local/cuda/lib64"
    ; "PS1", "\\u@\\h $ "
    ; "VIRTUAL_ENV", "/opt/venv" ]
    (declared env)

(* docker reads the file with bufio.ScanLines, which drops the '\r' of a CRLF
   ending; a file with CRLF line endings declares the same values. *)
let test_env_file_crlf_lines () =
  let env =
    endpoint_env_of
      "# written on Windows\r\n\r\nVIRTUAL_ENV=/opt/venv\r\n  # indented\r\nJAVA_OPTS=-Dkey=value\r\nLAST=x\r"
  in
  check (list (pair string string)) "values end before the '\\r'"
    [ "JAVA_OPTS", "-Dkey=value"; "LAST", "x"; "VIRTUAL_ENV", "/opt/venv" ]
    (declared env);
  check (list (pair string string)) "only one '\\r' is the line ending"
    [ "A", "x\r" ] (declared (endpoint_env_of "A=x\r\r\n"))

let test_env_file_rejects () =
  List.iter
    (fun (label, content) ->
      match Exec_shim.parse_env_file ~path:env_file_fixture_path content with
      | Ok _ -> fail (label ^ " must be rejected")
      | Error e ->
        check error_kind (label ^ " is a config error")
          Exec_shim.Error.Config_error e.Exec_shim.Error.kind)
    [ "PATH", "PATH=/opt/venv/bin:/usr/bin\n"
    ; "a name without a value", "VIRTUAL_ENV\n"
    ; "an indented name", "  VIRTUAL_ENV=/opt/venv\n"
    ; "a name starting with a digit", "1X=y\n"
    ; "a dash in the name", "MY-VAR=y\n"
    ; "an empty name", "=y\n"
    ; "a name declared twice", "A=1\nA=2\n"
    ; "a NUL byte in the value", "A=x\000y\n"
    ; "a GitHub token", "GH_TOKEN=ghp_x\n"
    ; "a GitHub Enterprise token", "GITHUB_ENTERPRISE_TOKEN=x\n"
    ; "the runner's GitHub config dir", "GH_CONFIG_DIR=/root/.config/gh\n"
    ; "the runner's prompt guard", "GIT_TERMINAL_PROMPT=1\n"
    ; "the runner's commit author", "GIT_AUTHOR_NAME=someone\n"
    ; "the runner's commit committer", "GIT_COMMITTER_NAME=someone\n"
    ]

let test_endpoint_env_overlays_the_base () =
  let endpoint_env =
    endpoint_env_of "VIRTUAL_ENV=/opt/venv\nLD_LIBRARY_PATH=/usr/local/cuda/lib64\nHOME=/root\n"
  in
  let env =
    Exec_shim.synthesize_env ~path:"/opt/venv/bin:/usr/bin" ~endpoint_env ~base_env:shim_env
      ~allowlist:[] ~request_env:[]
  in
  check (option string) "a declared name is added" (Some "/opt/venv")
    (List.assoc_opt "VIRTUAL_ENV" env);
  check (option string) "an operator may declare the loader path"
    (Some "/usr/local/cuda/lib64") (List.assoc_opt "LD_LIBRARY_PATH" env);
  check (option string) "a declared HOME replaces the session's" (Some "/root")
    (List.assoc_opt "HOME" env);
  check (option string) "PATH is still path=" (Some "/opt/venv/bin:/usr/bin")
    (List.assoc_opt "PATH" env);
  check int "names stay unique"
    (List.length (List.sort_uniq compare (List.map fst env))) (List.length env)

let test_wire_meets_the_endpoint_env () =
  let endpoint_env =
    endpoint_env_of "VIRTUAL_ENV=/opt/venv\nLD_LIBRARY_PATH=/usr/local/cuda/lib64\nLANG=C.UTF-8\n"
  in
  let env =
    Exec_shim.synthesize_env ~path:Exec_shim.default_base_path ~endpoint_env ~base_env:shim_env
      ~allowlist:[ "VIRTUAL_ENV"; "LD_LIBRARY_PATH" ]
      ~request_env:[ "VIRTUAL_ENV", "/work/venv"; "LD_LIBRARY_PATH", "/evil/lib"; "LANG", "fr_FR" ]
  in
  check (option string) "an allowlisted wire value replaces the declared one"
    (Some "/work/venv") (List.assoc_opt "VIRTUAL_ENV" env);
  check (option string) "the denylist still keeps the wire off the loader path"
    (Some "/usr/local/cuda/lib64") (List.assoc_opt "LD_LIBRARY_PATH" env);
  check (option string) "a wire value outside the allowlist leaves the declared one"
    (Some "C.UTF-8") (List.assoc_opt "LANG" env)

let test_parse_config_env_file () =
  (match Exec_shim.parse_config "remote_root=/srv/masc\nenv_file=/etc/masc-exec-shim.env\n" with
   | Ok c ->
     check (option string) "env_file" (Some "/etc/masc-exec-shim.env") c.Exec_shim.env_file
   | Error e -> fail (Exec_shim.Error.to_string e));
  (match Exec_shim.parse_config "remote_root=/srv/masc\n" with
   | Ok c -> check (option string) "no env_file declares nothing" None c.Exec_shim.env_file
   | Error e -> fail (Exec_shim.Error.to_string e));
  List.iter
    (fun (label, content) ->
      match Exec_shim.parse_config content with
      | Ok _ -> fail (label ^ " must be rejected")
      | Error e ->
        check error_kind (label ^ " is a config error")
          Exec_shim.Error.Config_error e.Exec_shim.Error.kind)
    [ "a relative env_file", "remote_root=/srv/masc\nenv_file=etc/masc-exec-shim.env\n"
    ; "an empty env_file", "remote_root=/srv/masc\nenv_file=\n"
    ]

(* {1 path jail} *)

let contains needle haystack =
  let n = String.length needle and h = String.length haystack in
  let rec scan i = i + n <= h && (String.sub haystack i n = needle || scan (i + 1)) in
  scan 0

(* A directory outside the shared tmp, under the account's home when its
   trees fall outside it, else under the working directory. The Effect box
   opens /tmp to every payload, so a config keeps no env file there, and the
   resolved-path rules name it: a tree under /tmp would be refused by those
   rules for being there. So a place whose trees fall under /tmp is passed
   over for the next one, and a host that has no other is an error, not a
   test result. The error names each place and why it was not used. *)
let with_home_root prefix f =
  let make parent = Filename.temp_dir ~temp_dir:parent prefix "" in
  let remove dir = ignore (Sys.command ("rm -rf " ^ Filename.quote dir)) in
  let resolved path = try Unix.realpath path with Unix.Unix_error _ -> path in
  let shared_tmp = resolved "/tmp" in
  let under_shared_tmp path =
    let path = resolved path in
    path = shared_tmp || String.starts_with ~prefix:(shared_tmp ^ "/") path
  in
  (* The working directory is read here, inside a [try]: a deleted one
     raises, and that must not end the search before the home is tried. *)
  let home =
    match Sys.getenv_opt "HOME" with
    | Some home when home <> "" -> Ok home
    | Some _ -> Error "is empty"
    | None -> Error "is not set"
  in
  let working =
    try Ok (Unix.getcwd ()) with Unix.Unix_error _ -> Error "cannot be read"
  in
  let set_aside = ref [] in
  let rec pick = function
    | [] ->
      fail
        (Printf.sprintf "these tests need a directory outside %s and found none: %s"
           shared_tmp (String.concat "; " (List.rev !set_aside)))
    | (name, Error why) :: rest ->
      set_aside := Printf.sprintf "%s %s" name why :: !set_aside;
      pick rest
    | (name, Ok place) :: rest -> (
        match make place with
        | exception (Sys_error _ | Unix.Unix_error _) ->
          set_aside := Printf.sprintf "%s cannot hold a directory" name :: !set_aside;
          pick rest
        | root when under_shared_tmp root ->
          remove root;
          set_aside := Printf.sprintf "%s has its trees under %s" name shared_tmp :: !set_aside;
          pick rest
        | root -> root)
  in
  let root = pick [ ("the home directory", home); ("the working directory", working) ] in
  Fun.protect
    ~finally:(fun () -> remove root)
    (fun () -> f root)

(* The jail tree has a subdirectory in it. Two of the tests below write an
   env file into it. *)
let with_tmp_tree f =
  with_home_root "exec_shim_jail" (fun root ->
      Unix.mkdir (Filename.concat root "sub") 0o755;
      f root)

(* Mode set, not left to the umask: a config or env file others may write is
   refused. *)
let write_endpoint_file path content =
  Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc content);
  Unix.chmod path 0o644

(* A malformed line may be a secret pasted in the wrong place. The error leads
   the operator to the line without printing it. *)
let test_env_file_error_names_the_line_not_its_text () =
  let secret = "ghp_0123456789abcdef" in
  let error_of content =
    match Exec_shim.parse_env_file ~path:env_file_fixture_path content with
    | Ok _ -> fail "the fixture must be rejected"
    | Error e ->
      check error_kind "env file error kind"
        Exec_shim.Error.Config_error e.Exec_shim.Error.kind;
      e.Exec_shim.Error.detail
  in
  List.iter
    (fun (label, content, line) ->
      let e = error_of content in
      check bool (label ^ ": names the file and the line") true
        (contains (Printf.sprintf "%s line %d: " env_file_fixture_path line) e);
      check bool (label ^ ": does not print the line") false (contains secret e))
    [ "a line without '='", "A=1\n" ^ secret ^ "\n", 2
    ; "an invalid name", "export " ^ secret ^ "=x\n", 1
    ; "a NUL byte in the value", "TOKEN=" ^ secret ^ "\000\n", 1
    ; "PATH", "\nPATH=/" ^ secret ^ "\n", 2
    ; "a name declared twice", "TOKEN=a\nTOKEN=" ^ secret ^ "\n", 2
    ];
  let e = error_of "TOKEN=a\nOTHER=b\nTOKEN=c\n" in
  check bool "a name declared twice reports both lines" true
    (contains "declared twice, on lines 1 and 3" e);
  check bool "a name declared twice is not printed" false (contains "TOKEN" e)

(* A secret pasted into the config in the wrong place stays out of the error:
   the error names the line or the key and says what is wrong. *)
let test_parse_config_errors_print_no_file_text () =
  let secret = "ghp_0123456789abcdef" in
  List.iter
    (fun (label, content, expected) ->
      match Exec_shim.parse_config content with
      | Ok _ -> fail (label ^ " must be rejected")
      | Error e ->
        check error_kind (label ^ ": config error kind")
          Exec_shim.Error.Config_error e.Exec_shim.Error.kind;
        check string (label ^ ": the error detail") expected e.Exec_shim.Error.detail;
        let wire = Exec_shim.Error.to_string e in
        check string (label ^ ": the whole error") (Exec_shim.config_error_code ^ ": " ^ expected) wire;
        check bool (label ^ ": does not print the file's text") false (contains secret wire))
    [ "a line without '='", "remote_root=/srv/masc\n" ^ secret ^ "\n",
      "line 2 is not key=value"
    ; "an unknown key", "remote_root=/srv/masc\n\n" ^ secret ^ "=1\n", "line 3 has an unknown key"
    ; "an unknown key before a malformed line", secret ^ "=1\nnot a pair\n",
      "line 1 has an unknown key"
    ; "a relative remote_root", "remote_root=" ^ secret ^ "\n",
      "remote_root must be an absolute path"
    ; "a relative env_file", "remote_root=/srv/masc\nenv_file=" ^ secret ^ "\n",
      "env_file must be an absolute path"
    ; "an empty path entry", "remote_root=/srv/masc\npath=/" ^ secret ^ "::/bin\n",
      "path has an empty entry"
    ; "a relative path entry", "remote_root=/srv/masc\npath=/usr/bin:" ^ secret ^ "\n",
      "path entries must be absolute"
    ]

(* {1 granted roots} *)

let test_parse_config_granted_roots () =
  (match
     Exec_shim.parse_config
       "remote_root=/masc-work\nread_roots=/home/opam/.opam:/opt/sdk\nwrite_roots=/masc-shared/team\n"
   with
   | Error e -> fail (Exec_shim.Error.to_string e)
   | Ok c ->
     check (list string) "read_roots" [ "/home/opam/.opam"; "/opt/sdk" ] c.Exec_shim.read_roots;
     check (list string) "write_roots" [ "/masc-shared/team" ] c.Exec_shim.write_roots);
  match Exec_shim.parse_config "remote_root=/masc-work\n" with
  | Error e -> fail (Exec_shim.Error.to_string e)
  | Ok c ->
    check (list string) "absent read_roots declares nothing" [] c.Exec_shim.read_roots;
    check (list string) "absent write_roots declares nothing" [] c.Exec_shim.write_roots

let test_parse_config_rejects_bad_granted_roots () =
  List.iter
    (fun (label, content) ->
      match Exec_shim.parse_config content with
      | Ok _ -> fail (label ^ " must be rejected")
      | Error e ->
        check error_kind (label ^ " is a config error")
          Exec_shim.Error.Config_error e.Exec_shim.Error.kind)
    [ "a relative read_roots entry", "remote_root=/masc-work\nread_roots=/usr/lib:opam\n"
    ; "an empty write_roots entry", "remote_root=/masc-work\nwrite_roots=/srv/scratch::\n"
    ; "an empty read_roots", "remote_root=/masc-work\nread_roots=\n"
    ]

(* A granted root cannot be narrower than the jail it overlaps, so every way
   of spelling the jail, its parent or its inside is refused: equal to it, a
   dot or a climbing segment that folds into it, a trailing slash, a doubled
   slash, and a parent, whether the filesystem root or one jail higher. Each
   spelling has its own row, so folding ".", folding ".." and the parent
   direction are each pinned. The error is the whole message, which names the
   key and never prints the path. *)
let test_parse_config_rejects_granted_roots_overlapping_the_jail () =
  let refused ~jail label key line =
    match Exec_shim.parse_config (jail ^ line ^ "\n") with
    | Ok _ -> fail (label ^ " must be rejected")
    | Error e ->
      check error_kind (label ^ ": config error kind")
        Exec_shim.Error.Config_error e.Exec_shim.Error.kind;
      check string (label ^ ": the error detail")
        (key ^ " must not name, contain or lie inside remote_root")
        e.Exec_shim.Error.detail;
      let wire = Exec_shim.Error.to_string e in
      check bool (label ^ ": prints no path") false
        (contains "/masc-work" wire || contains "/srv/" wire || contains "/opt/" wire)
  in
  let work = "remote_root=/masc-work\n" in
  let nested = "remote_root=/srv/masc/work\n" in
  List.iter
    (fun (label, key, line) -> refused ~jail:work label key line)
    [ "read_roots equal to remote_root", "read_roots", "read_roots=/masc-work"
    ; "write_roots equal to remote_root", "write_roots", "write_roots=/masc-work"
    ; "the filesystem root holds remote_root", "read_roots", "read_roots=/"
    ; "a climbing segment that folds to the filesystem root", "write_roots", "write_roots=/masc-work/.."
    ; "a climbing segment out of and back into the jail", "read_roots", "read_roots=/opt/../masc-work"
    ; "a dot segment in front of the jail", "write_roots", "write_roots=/./masc-work"
    ; "read_roots inside remote_root", "read_roots", "read_roots=/masc-work/keeper-a"
    ; "write_roots deep inside remote_root", "write_roots", "write_roots=/masc-work/keeper-a/.config/gh"
    ; "a dot segment inside the jail", "write_roots", "write_roots=/masc-work/./keeper-a"
    ; "a climbing segment inside the jail", "read_roots", "read_roots=/masc-work/../masc-work/keeper-a"
    ; "a trailing slash", "read_roots", "read_roots=/masc-work/"
    ; "a doubled leading slash", "write_roots", "write_roots=//masc-work/keeper-a"
    ];
  List.iter
    (fun (label, key, line) -> refused ~jail:nested label key line)
    [ "a parent one level up holds the jail", "write_roots", "write_roots=/srv/masc"
    ; "a grandparent holds the jail", "read_roots", "read_roots=/srv"
    ; "a climbing segment that folds to the jail", "write_roots", "write_roots=/srv/masc/tools/../work"
    ];
  (* A neighbour that merely shares the jail's spelling as a prefix is a
     root of its own. *)
  (match Exec_shim.parse_config (work ^ "read_roots=/masc-workbench\nwrite_roots=/masc-work2\n") with
   | Error e -> fail (Exec_shim.Error.to_string e)
   | Ok c ->
     check (list string) "a sibling root is granted" [ "/masc-workbench" ] c.Exec_shim.read_roots;
     check (list string) "another sibling root is granted" [ "/masc-work2" ] c.Exec_shim.write_roots;
     match Exec_shim.parse_config (nested ^ "read_roots=/srv/masc/workbench\nwrite_roots=/srv/masc-work\n") with
     | Error e -> fail (Exec_shim.Error.to_string e)
     | Ok c ->
       check (list string) "a sibling of a nested jail is granted" [ "/srv/masc/workbench" ] c.Exec_shim.read_roots;
       check (list string) "a sibling that shares the parent's spelling is granted" [ "/srv/masc-work" ]
         c.Exec_shim.write_roots);
  (* The jail spelled with a slash to drop is the same jail. *)
  (match Exec_shim.parse_config "remote_root=/masc-work/\nread_roots=/masc-work/keeper-a\n" with
   | Ok _ -> fail "a jail with a trailing slash must still refuse an inside root"
   | Error e ->
     check error_kind "an inside root under a slashed jail is a config error"
       Exec_shim.Error.Config_error e.Exec_shim.Error.kind)

let test_render_config_round_trips_granted_roots () =
  (match
     Exec_shim.parse_config
       "remote_root=/masc-work\nread_roots=/home/opam/.opam\nwrite_roots=/masc-shared/team:/srv/scratch\n"
   with
   | Error e -> fail (Exec_shim.Error.to_string e)
   | Ok c ->
     (match Exec_shim.parse_config (Exec_shim.render_config c) with
      | Error e -> fail (Exec_shim.Error.to_string e)
      | Ok c' ->
        check (list string) "read_roots survive a render" c.Exec_shim.read_roots
          c'.Exec_shim.read_roots;
        check (list string) "write_roots survive a render" c.Exec_shim.write_roots
          c'.Exec_shim.write_roots));
  match Exec_shim.parse_config "remote_root=/masc-work\n" with
  | Error e -> fail (Exec_shim.Error.to_string e)
  | Ok c ->
    let rendered = Exec_shim.render_config c in
    check bool "no read_roots line when none are declared" false
      (contains "read_roots=" rendered);
    check bool "no write_roots line when none are declared" false
      (contains "write_roots=" rendered)

(* RFC effect-mode-stays-inside-the-keeper-root D3. The Effect box grants only
   what is named: a program in [path] it cannot read and execute, and a jail
   under a root every payload can read, are refused when the config is read.
   The error names the entry's number, never the path. *)
let test_parse_config_rejects_paths_the_effect_box_cannot_exec () =
  List.iter
    (fun (label, content, expected) ->
      match Exec_shim.parse_config content with
      | Ok _ -> fail (label ^ " must be rejected")
      | Error e ->
        check error_kind (label ^ ": config error kind")
          Exec_shim.Error.Config_error e.Exec_shim.Error.kind;
        check string (label ^ ": the error detail") expected e.Exec_shim.Error.detail;
        let wire = Exec_shim.Error.to_string e in
        check bool (label ^ ": prints no path") false (contains "/home/opam" wire);
        check bool (label ^ ": prints no second path") false (contains "/srv/" wire))
    [ "a toolchain outside the granted roots",
      "remote_root=/masc-work\npath=/home/opam/.opam/5.5/bin\n",
      "path entry 1 is not under a system read root or a read_roots entry"
    ; "the second entry only",
      "remote_root=/masc-work\npath=/usr/bin:/srv/tools/bin\n",
      "path entry 2 is not under a system read root or a read_roots entry" ];
  (match
     Exec_shim.parse_config
       "remote_root=/masc-work\nread_roots=/home/opam/.opam\npath=/home/opam/.opam/5.5/bin\n"
   with
   | Error e -> fail (Exec_shim.Error.to_string e)
   | Ok c ->
     check (list string) "a read root grants the toolchain under it" [ "/home/opam/.opam/5.5/bin" ]
       c.Exec_shim.payload_path);
  (match Exec_shim.parse_config "remote_root=/masc-work\npath=/usr/bin:/tmp/tools\n" with
   | Ok _ -> fail "/tmp is writable but does not grant programs to execute"
   | Error e ->
     check error_kind "an entry under /tmp alone is a config error"
       Exec_shim.Error.Config_error e.Exec_shim.Error.kind;
     check bool "an entry under /tmp alone is refused" true
       (contains "path entry 2 is not under" e.Exec_shim.Error.detail));
  match Exec_shim.parse_config "remote_root=/masc-work\n" with
  | Error e -> fail (Exec_shim.Error.to_string e)
  | Ok c ->
    check (list string) "the default path is under system read roots"
      Exec_shim.default_payload_path c.Exec_shim.payload_path

(* RFC effect-mode-stays-inside-the-keeper-root D2. The Effect box opens the
   shared tmp to every payload, and a write root is every Keeper's on the
   account to change. A granted root or a program under either is one the next
   payload runs or reads with its own token, whoever wrote it. The check is on
   the spelled path as folded, not on the link that stands at its end: a
   writable directory above the leaf is as good for that. *)
let test_parse_config_rejects_roots_any_keeper_can_change () =
  let whole_error label content expected =
    match Exec_shim.parse_config content with
    | Ok _ -> fail (label ^ " must be rejected")
    | Error e ->
      check error_kind (label ^ ": config error kind")
        Exec_shim.Error.Config_error e.Exec_shim.Error.kind;
      check string (label ^ ": the error detail") expected e.Exec_shim.Error.detail
  in
  let shared = "read_roots and write_roots must not lie inside the shared tmp directory" in
  let under_write = "read_roots must not lie inside a write_roots entry" in
  let program_under_write = "path entry 1 lies under a write_roots entry" in
  let env_in_tmp = "env_file must not lie inside the shared tmp directory" in
  let env_under_write = "env_file must not lie inside a write_roots entry" in
  List.iter
    (fun (label, content, expected) -> whole_error label content expected)
    [ "a read root under the shared tmp", "remote_root=/masc-work\nread_roots=/tmp/team-tools\n", shared
    ; "a write root under the shared tmp", "remote_root=/masc-work\nwrite_roots=/tmp/team-scratch\n", shared
    ; "the shared tmp itself", "remote_root=/masc-work\nwrite_roots=/tmp\n", shared
    ; "spelled with a dot segment", "remote_root=/masc-work\nread_roots=/tmp/./team-tools\n", shared
    ; "spelled with a trailing slash", "remote_root=/masc-work\nread_roots=/tmp/team-tools/\n", shared
    ; "the second read root only", "remote_root=/masc-work\nread_roots=/opt/sdk:/tmp/team-tools\n", shared
    ; "a read root under a write root", "remote_root=/masc-work\nwrite_roots=/masc-shared/team\nread_roots=/masc-shared/team/sdk\n", under_write
    ; "a read root spelled past a write root and back", "remote_root=/masc-work\nwrite_roots=/masc-shared/team\nread_roots=/opt/../masc-shared/team/sdk\n", under_write
    ; "a program under a write root", "remote_root=/masc-work\nwrite_roots=/masc-shared/team\npath=/masc-shared/team/bin\n", program_under_write
    ; (* A system read root above the write root would take the program for
         granted. *)
      "a program under a write root that lies under a system read root",
      "remote_root=/masc-work\nwrite_roots=/opt/sdk\npath=/opt/sdk/bin\n", program_under_write
    ; "the second program only, under a write root",
      "remote_root=/masc-work\nwrite_roots=/masc-shared/team\npath=/usr/bin:/masc-shared/team/bin\n",
      "path entry 2 lies under a write_roots entry"
    ; "an env file under the shared tmp", "remote_root=/masc-work\nenv_file=/tmp/team.env\n", env_in_tmp
    ; "an env file under a write root",
      "remote_root=/masc-work\nwrite_roots=/masc-shared/team\nenv_file=/masc-shared/team/shim.env\n", env_under_write
    ];
  List.iter
    (fun (label, content) ->
       match Exec_shim.parse_config content with
       | Error e -> fail (label ^ " must be accepted: " ^ Exec_shim.Error.to_string e)
       | Ok _ -> ())
    [ "a read root beside the shared tmp", "remote_root=/masc-work\nread_roots=/tmpbench\n"
    ; "a write root beside it", "remote_root=/masc-work\nwrite_roots=/masc-shared/team\n"
    ; "a write root inside a read root",
      "remote_root=/masc-work\nread_roots=/srv\nwrite_roots=/srv/scratch\n"
    ; "a read root under a system read root", "remote_root=/masc-work\nread_roots=/opt/sdk\n"
    ; "an env file beside the write roots",
      "remote_root=/masc-work\nwrite_roots=/masc-shared/team\nenv_file=/etc/masc-exec-shim.env\n"
    ; (* Containment is by whole directories: a name that only starts like
         a write root is not under it. *)
      "a read root whose name starts like a write root's",
      "remote_root=/masc-work\nwrite_roots=/masc-shared/team\nread_roots=/masc-shared/team-sdk\n"
    ; "a program in a directory whose name starts like a write root's",
      "remote_root=/masc-work\nwrite_roots=/masc-shared/team\nread_roots=/masc-shared\npath=/masc-shared/team-sdk/bin\n"
    ; "an env file whose name starts like a write root's",
      "remote_root=/masc-work\nwrite_roots=/masc-shared/team\nenv_file=/masc-shared/team.env\n"
    ];
  (match
     Exec_shim.parse_config
       "remote_root=/masc-work\nwrite_roots=/masc-shared/team\nread_roots=/home/opam/.opam\npath=/home/opam/.opam/5.5/bin\n"
   with
   | Error e -> fail (Exec_shim.Error.to_string e)
   | Ok c ->
     check (list string) "a read root outside the write roots grants the toolchain"
       [ "/home/opam/.opam/5.5/bin" ] c.Exec_shim.payload_path)

(* A NUL byte ends a path where the kernel reads it, so a value holding one
   could pass every check on the spelled path and name another one there. *)
let test_parse_config_rejects_a_nul_byte () =
  List.iter
    (fun (label, content, expected) ->
       match Exec_shim.parse_config content with
       | Ok _ -> fail (label ^ " must be rejected")
       | Error e ->
         check error_kind (label ^ ": config error kind")
           Exec_shim.Error.Config_error e.Exec_shim.Error.kind;
         check string (label ^ ": the error detail") expected e.Exec_shim.Error.detail)
    [ "in remote_root", "remote_root=/masc\000-work\n", "remote_root must not hold a NUL byte"
    ; "in env_file", "remote_root=/masc-work\nenv_file=/etc/masc\000-exec-shim.env\n",
      "env_file must not hold a NUL byte"
    ; "in a path entry", "remote_root=/masc-work\npath=/usr/bin\000\n", "path has an entry with a NUL byte"
    ; "in a read root", "remote_root=/masc-work\nread_roots=/home/opam\000/.opam\n",
      "read_roots has an entry with a NUL byte"
    ; "in a write root", "remote_root=/masc-work\nwrite_roots=/masc-shared\000/team\n",
      "write_roots has an entry with a NUL byte"
    ]

(* A system read root is opened read-only to every payload on the endpoint, so
   a jail beneath one would let each Keeper read the others' tokens. *)
let test_parse_config_rejects_a_jail_under_a_system_read_root () =
  List.iter
    (fun (label, content) ->
      match Exec_shim.parse_config content with
      | Ok _ -> fail (label ^ " must be rejected")
      | Error e ->
        check error_kind (label ^ ": config error kind")
          Exec_shim.Error.Config_error e.Exec_shim.Error.kind;
        check string (label ^ ": the error detail")
          "remote_root must not be, contain or lie inside a system read root"
          e.Exec_shim.Error.detail)
    [ "under /opt", "remote_root=/opt/masc\n"
    ; "the filesystem root", "remote_root=/\n"
    ; "a system read root itself", "remote_root=/etc\n"
    ; "spelled with a dot segment", "remote_root=/usr/./masc\n"
    ; "spelled with a doubled slash", "remote_root=//opt/masc\n" ];
  List.iter
    (fun content ->
      match Exec_shim.parse_config content with
      | Error e -> fail ("an ordinary jail must be accepted: " ^ Exec_shim.Error.to_string e)
      | Ok _ -> ())
    [ "remote_root=/masc-work\n"; "remote_root=/usr2/masc\n"; "remote_root=/etc-masc\n" ];
  check (list string) "the system read roots are the ones the Effect box grants"
    [ "/usr"; "/bin"; "/sbin"; "/lib"; "/lib64"; "/etc"; "/opt"; "/proc"; "/sys" ]
    Exec_shim.effect_system_read_roots

(* {1 the Effect box} *)

let test_effect_env () =
  let base = List.map (fun name -> (name, "/" ^ name)) [ "HOME"; "USER"; "TMPDIR"; "PATH" ] in
  let open_env = Exec_shim.effect_env ~root:"/masc-work/keeper-a" base in
  check (option string) "HOME is the request root" (Some "/masc-work/keeper-a")
    (List.assoc_opt "HOME" open_env);
  check (option string) "TMPDIR stays what the request brought when none was made"
    (Some "/TMPDIR") (List.assoc_opt "TMPDIR" open_env);
  check int "no name is added or dropped" (List.length base) (List.length open_env);
  let boxed = Exec_shim.effect_env ~root:"/masc-work/keeper-a" ~tmpdir:"/masc-work/keeper-a/.tmp" base in
  check (option string) "TMPDIR is the directory under the root"
    (Some "/masc-work/keeper-a/.tmp") (List.assoc_opt "TMPDIR" boxed);
  check int "still no duplicate names" (List.length base) (List.length boxed)

let with_temp_root prefix f =
  (* Filename.temp_dir makes the directory itself. *)
  let root = Filename.temp_dir prefix "" in
  Fun.protect
    ~finally:(fun () -> ignore (Sys.command ("rm -rf " ^ Filename.quote root)))
    (fun () -> f root)

let test_effect_tmp_directory () =
  with_temp_root "exec_shim_effect_tmp" (fun root ->
      let tmp = Filename.concat root ".tmp" in
      check (option string) "the directory sits under the root" (Some tmp)
        (Exec_shim.effect_tmp_directory root);
      check int "made 0700: the account is shared and the directory is the Keeper's"
        0o700 ((Unix.stat tmp).Unix.st_perm land 0o777);
      check (option string) "an existing directory is reused" (Some tmp)
        (Exec_shim.effect_tmp_directory root);
      let file_root = Filename.concat root "file" in
      Unix.mkdir file_root 0o755;
      write_endpoint_file (Filename.concat file_root ".tmp") "not a directory";
      check (option string) "a file at the path is not used" None
        (Exec_shim.effect_tmp_directory file_root);
      let link_root = Filename.concat root "link" in
      Unix.mkdir link_root 0o755;
      Unix.symlink "/tmp" (Filename.concat link_root ".tmp");
      check (option string) "a symlink at the path is not used" None
        (Exec_shim.effect_tmp_directory link_root);
      (* A file where the parent should be: mkdir fails for every account,
         root included, so the check does not depend on who runs the test. *)
      let blocked = Filename.concat root "blocked" in
      write_endpoint_file blocked "a file, not a directory";
      check (option string) "a root the shim cannot make keeps its TMPDIR" None
        (Exec_shim.effect_tmp_directory blocked))

(* [f] with a temporary directory of its own, and with the directory in it in
   which the shim keeps its request trace. *)
let with_trace_directory f =
  with_temp_root "exec_shim_trace" (fun root ->
      let temporary = Filename.concat root "tmp" in
      Unix.mkdir temporary 0o755;
      let before = Filename.get_temp_dir_name () in
      Filename.set_temp_dir_name temporary;
      Fun.protect
        ~finally:(fun () -> Filename.set_temp_dir_name before)
        (fun () ->
          f ~root
            ~directory:
              (Filename.concat temporary (Printf.sprintf "masc-shim-%d" (Unix.geteuid ())))))

let trace argv0 =
  Exec_shim.trace_request ~mode:Exec_ssh_protocol.Effect ~plan:"effect_boxed" [ argv0 ]

let test_request_trace_has_a_line_per_request () =
  with_trace_directory (fun ~root:_ ~directory ->
      let cwd = Sys.getcwd () in
      trace "git";
      trace "two\nlines";
      let log = Filename.concat directory "requests.log" in
      check int "one line for each request" 2
        (List.length (In_channel.with_open_bin log In_channel.input_lines));
      let mode path = (Unix.stat path).Unix.st_perm land 0o777 in
      check int "the directory is the user's alone" 0o700 (mode directory);
      check int "and so is the file" 0o600 (mode log);
      check string "the shim is back in its own directory" cwd (Sys.getcwd ()))

(* A payload runs as the shim's user and may write where the trace lies. Here
   one keeps putting links there while requests are traced: one to a file of
   the user where the file stands, one to a directory where the directory
   stands. *)
let test_request_trace_follows_no_link_put_in_its_way () =
  let requests = 10_000 in
  let payload_lifetime_sec = 120 in
  with_trace_directory (fun ~root ~directory ->
      let outside = Filename.concat root "outside" in
      Unix.mkdir outside 0o755;
      let start_up = Filename.concat outside "start-up" in
      let own = "the user's own\n" in
      write_endpoint_file start_up own;
      let log = Filename.concat directory "requests.log" in
      match Unix.fork () with
      | 0 ->
        ignore (Unix.alarm payload_lifetime_sec);
        Fun.protect
          ~finally:(fun () -> Unix._exit 1)
          (fun () ->
            while true do
              List.iter
                (fun step -> try step () with Unix.Unix_error _ -> ())
                [ (fun () -> Unix.unlink log)
                ; (fun () -> Unix.symlink start_up log)
                ; (fun () -> Unix.unlink log)
                ; (fun () -> Unix.rmdir directory)
                ; (fun () -> Unix.symlink outside directory)
                ; (fun () -> Unix.unlink directory) ]
            done)
      | payload ->
        Fun.protect
          ~finally:(fun () ->
            Unix.kill payload Sys.sigkill;
            ignore (Unix.waitpid [] payload))
          (fun () ->
            for _ = 1 to requests do
              trace "chosen by the payload"
            done);
        check string "the file outside is as it was" own
          (In_channel.with_open_bin start_up In_channel.input_all);
        check (array string) "and nothing was made beside it" [| "start-up" |]
          (Sys.readdir outside))

(* Building the box touches the kernel, so this holds on every host: a box is
   built exactly where the host can build one, and what cannot be granted is
   an error that names the entry's number and never its path. *)
let test_effect_box_is_built_or_refused () =
  (* Roots no host has, between entries that every one does. *)
  let absent =
    [ "/masc-no-such-build-volume"; "/masc-another-no-such-volume" ]
  in
  with_temp_root "exec_shim_effect_box" (fun root ->
      let built =
        match Exec_shim.build_effect_box ~request_root:root ~read_roots:[] ~write_roots:[] with
        | Ok box ->
          Unix.close box.Exec_shim.ruleset;
          true
        | Error e ->
          check error_kind "an unbuilt box carries the Effect_box_error kind"
            Exec_shim.Error.Effect_box_error e.Exec_shim.Error.kind;
          false
      in
      check bool "a box is built exactly where the host supports it"
        (Exec_shim.effect_box_supported ()) built;
      check bool "the probe says so exactly then too"
        (List.mem Exec_ssh_protocol.effect_box_capability
           (Exec_shim.probe ()).Exec_ssh_protocol.capabilities)
        (Exec_shim.effect_box_supported ());
      match
        Exec_shim.build_effect_box ~request_root:root ~read_roots:[ root ^ "/no-such-root" ] ~write_roots:[]
      with
      | Ok box ->
        Unix.close box.Exec_shim.ruleset;
        fail "a granted root that is not there must refuse the box"
      | Error e ->
        check error_kind "the refusal carries the Effect_box_error kind"
          Exec_shim.Error.Effect_box_error e.Exec_shim.Error.kind;
        check bool "the refusal prints no path" false
          (contains "no-such-root" (Exec_shim.Error.to_string e));
      (* A write root that is not there grants nothing: a guest has its build
         volume on one backend and not on another. The box that is built says
         which entries it left out, by number and in the config's order, so
         the skip is read from the request trace and not guessed from a
         missing file. *)
      (match
         Exec_shim.build_effect_box ~request_root:root ~read_roots:[]
           ~write_roots:(root :: absent @ [ root ])
       with
       | Ok box ->
         Unix.close box.Exec_shim.ruleset;
         check (list int) "the box names the write roots it could not grant, by entry" [ 2; 3 ]
           box.Exec_shim.absent_write_roots
       | Error e ->
         check bool "an absent write root is an error only where no box can be built at all" true
           (not (Exec_shim.effect_box_supported ())
            && e.Exec_shim.Error.kind = Exec_shim.Error.Effect_box_error));
      (* A box that grants every entry names none. *)
      (match
         Exec_shim.build_effect_box ~request_root:root ~read_roots:[] ~write_roots:[ root ]
       with
       | Ok box ->
         Unix.close box.Exec_shim.ruleset;
         check (list int) "a box that grants every write root names none" []
           box.Exec_shim.absent_write_roots
       | Error e ->
         check bool "a write root that is there is an error only where no box can be built at all" true
           (not (Exec_shim.effect_box_supported ())
            && e.Exec_shim.Error.kind = Exec_shim.Error.Effect_box_error)))

(* A request root that resolves under a system read root would hand the
   payload every Keeper's tokens kept there. The box is refused before the
   kernel is asked anything, so this holds on any host and for any account:
   /usr/bin is a directory under a system read root that resolves to itself
   everywhere the shim builds. *)
let test_a_request_root_under_a_system_read_root_refuses_the_box () =
  match Exec_shim.build_effect_box ~request_root:"/usr/bin" ~read_roots:[] ~write_roots:[] with
  | Ok box ->
    Unix.close box.Exec_shim.ruleset;
    fail "a request root under a system read root must refuse the box"
  | Error e ->
    check error_kind "the refusal carries the Effect_box_error kind"
      Exec_shim.Error.Effect_box_error e.Exec_shim.Error.kind;
    check bool "it names the system read root" true
      (contains "resolves under the system read root /usr" e.Exec_shim.Error.detail);
    check bool "it came before the kernel was asked for a ruleset" false
      (contains "cannot be created" e.Exec_shim.Error.detail)

(* The rules on the resolved paths. A link in a parent directory hides a
   declared root, a program or the env file inside a write root, the shared
   tmp or the jail, or a declared root that holds the jail, where the spelled
   check cannot see it; the box is built only after the resolved paths have
   passed. Containment is by whole directories: a name that only starts like
   a root's is not under it. This is the rule alone, on the filesystem, so it
   holds on every host. *)
let test_resolved_targets_refuse_what_a_link_hides () =
  with_home_root "exec_shim_resolved" (fun base ->
      let jail = Filename.concat base "jail" in
      let write = Filename.concat base "team" in
      let tools = Filename.concat base "tools" in
      List.iter (fun dir -> Unix.mkdir dir 0o755) [ jail; write; tools ];
      (* Another Keeper's root inside the jail, and what the write root holds. *)
      Unix.mkdir (Filename.concat jail "keeper-b") 0o755;
      Unix.mkdir (Filename.concat write "bin") 0o755;
      write_endpoint_file (Filename.concat write "shim.env") "VIRTUAL_ENV=/opt/venv\n";
      Unix.mkdir (Filename.concat jail "keeper-b/bin") 0o755;
      (* A link in the middle of the spelling: the spelling names a directory
         of this tree, the place is the write root or the jail. *)
      Unix.mkdir (Filename.concat base "linked") 0o755;
      Unix.symlink write (Filename.concat base "linked/team");
      Unix.symlink (Filename.concat jail "keeper-b") (Filename.concat base "linked/inside-jail");
      Unix.symlink jail (Filename.concat base "linked/jail");
      Unix.symlink base (Filename.concat base "linked/above");
      Unix.symlink (Filename.concat write "bin") (Filename.concat tools "bin");
      Unix.symlink (Filename.concat write "shim.env") (Filename.concat tools "shim.env");
      (* Directories whose names only start like a write root's and like the
         jail's. *)
      List.iter (fun dir -> Unix.mkdir dir 0o755) [ base ^ "/team-sdk"; base ^ "/jail-share" ];
      let through_team = Filename.concat base "linked/team" in
      let inside_jail = Filename.concat base "linked/inside-jail" in
      let through_jail = Filename.concat base "linked/jail" in
      let through_above = Filename.concat base "linked/above" in
      let rule ~read_roots ~write_roots ~payload_path ~env_file () =
        Exec_shim.check_resolved_targets
          ~places:(Exec_shim.resolved_places ~jail ~write_roots)
          ~write_roots ~read_roots ~payload_path ~env_file
      in
      let refused label expected ~read_roots ~write_roots ~payload_path ~env_file () =
        match rule ~read_roots ~write_roots ~payload_path ~env_file () with
        | Error e ->
          check error_kind (label ^ ": effect box error kind")
            Exec_shim.Error.Effect_box_error e.Exec_shim.Error.kind;
          check string label expected e.Exec_shim.Error.detail
        | Ok () -> fail (label ^ ": the link was followed")
      in
      let accepted label ~read_roots ~write_roots ~payload_path ~env_file =
        match rule ~read_roots ~write_roots ~payload_path ~env_file () with
        | Ok () -> ()
        | Error e -> fail (label ^ ": " ^ Exec_shim.Error.to_string e)
      in
      (match
         rule ~read_roots:[ tools ] ~write_roots:[ write ] ~payload_path:[ "/usr/bin" ]
           ~env_file:(Some "/etc/masc-exec-shim.env") ()
       with
       | Ok () -> ()
       | Error e ->
         fail ("spellings outside the write roots, and no link in them: "
               ^ Exec_shim.Error.to_string e));
      accepted "a path that is not on the host takes no part"
        ~read_roots:[ tools ^ "/no-such-root"; write ^ "/no-such-root" ]
        ~write_roots:[ write ^ "/no-such-root" ]
        ~payload_path:[ "/no/such/dir" ]
        ~env_file:(Some "/no/such/file");
      accepted "a read root whose name only starts like a write root's"
        ~read_roots:[ base ^ "/team-sdk" ] ~write_roots:[ write ] ~payload_path:[ "/usr/bin" ]
        ~env_file:None;
      accepted "a write root whose name only starts like the jail's"
        ~read_roots:[] ~write_roots:[ base ^ "/jail-share" ] ~payload_path:[] ~env_file:None;
      refused "a program reached through a link into a write root"
        "path entry 1 resolves under a write_roots entry or the shared tmp directory"
        ~read_roots:[ tools ] ~write_roots:[ write ]
        ~payload_path:[ tools ^ "/bin"; "/usr/bin" ] ~env_file:None ();
      refused "the second program only"
        "path entry 2 resolves under a write_roots entry or the shared tmp directory"
        ~read_roots:[] ~write_roots:[ write ]
        ~payload_path:[ "/usr/bin"; tools ^ "/bin" ] ~env_file:None ();
      refused "an env file reached through a link into a write root"
        "env_file resolves under a write_roots entry or the shared tmp directory"
        ~read_roots:[] ~write_roots:[ write ] ~payload_path:[ "/usr/bin" ]
        ~env_file:(Some (tools ^ "/shim.env")) ();
      refused "a read root reached through a link into a write root"
        "read_roots entry 1 resolves under a write_roots entry or the shared tmp directory"
        ~read_roots:[ through_team ] ~write_roots:[ write ] ~payload_path:[ "/usr/bin" ] ~env_file:None ();
      refused "a program directory reached through a link into another Keeper's root"
        "path entry 1 resolves inside remote_root"
        ~read_roots:[ tools ] ~write_roots:[ write ]
        ~payload_path:[ inside_jail ^ "/bin"; "/usr/bin" ] ~env_file:None ();
      refused "a program directory reached through a link to the endpoint root itself"
        "path entry 1 resolves inside remote_root"
        ~read_roots:[ tools ] ~write_roots:[ write ] ~payload_path:[ through_jail ] ~env_file:None ();
      refused "a program directory reached through a link to the tree above the jail"
        "path entry 1 resolves to remote_root or to a directory above it"
        ~read_roots:[ tools ] ~write_roots:[ write ] ~payload_path:[ through_above ] ~env_file:None ();
      refused "a read root reached through a link to another Keeper's root"
        "read_roots entry 1 resolves inside remote_root"
        ~read_roots:[ inside_jail ] ~write_roots:[ write ] ~payload_path:[ "/usr/bin" ] ~env_file:None ();
      refused "a read root reached through a link to the endpoint root itself"
        "read_roots entry 1 resolves inside remote_root"
        ~read_roots:[ through_jail ] ~write_roots:[ write ] ~payload_path:[ "/usr/bin" ] ~env_file:None ();
      refused "a write root reached through a link to another Keeper's root"
        "write_roots entry 1 resolves inside remote_root"
        ~read_roots:[ tools ] ~write_roots:[ inside_jail ] ~payload_path:[ "/usr/bin" ] ~env_file:None ();
      refused "a write root reached through a link to the endpoint root itself"
        "write_roots entry 1 resolves inside remote_root"
        ~read_roots:[ tools ] ~write_roots:[ through_jail ] ~payload_path:[ "/usr/bin" ] ~env_file:None ();
      (* The tree that holds the jail holds every Keeper's root. *)
      refused "a write root reached through a link to the tree above the jail"
        "write_roots entry 1 resolves to remote_root or to a directory above it"
        ~read_roots:[ tools ] ~write_roots:[ through_above ] ~payload_path:[ "/usr/bin" ] ~env_file:None ();
      refused "a read root reached through a link to the tree above the jail"
        "read_roots entry 1 resolves to remote_root or to a directory above it"
        ~read_roots:[ through_above ] ~write_roots:[ write ] ~payload_path:[ "/usr/bin" ] ~env_file:None ());
  (* A read root reached through a link into the shared tmp. *)
  let tmp_dir = Filename.temp_dir ~temp_dir:"/tmp" "masc-exec-shim-resolved" "" in
  Fun.protect
    ~finally:(fun () -> ignore (Sys.command ("rm -rf " ^ Filename.quote tmp_dir)))
    (fun () ->
       with_home_root "exec_shim_resolved_tmp" (fun base ->
           Unix.symlink tmp_dir (Filename.concat base "shared");
           match
             Exec_shim.check_resolved_targets
               ~places:
                 (Exec_shim.resolved_places ~jail:(Filename.concat base "jail") ~write_roots:[])
               ~write_roots:[] ~read_roots:[ Filename.concat base "shared" ]
               ~payload_path:[] ~env_file:None
           with
           | Error e ->
             check error_kind "a read root reached through a link into the shared tmp kind"
               Exec_shim.Error.Effect_box_error e.Exec_shim.Error.kind;
             check string "a read root reached through a link into the shared tmp"
               "read_roots entry 1 resolves under a write_roots entry or the shared tmp directory"
               e.Exec_shim.Error.detail
           | Ok () -> fail "a read root reached through a link into the shared tmp was accepted"))

(* The program a lookup has found is read again where it really is. The
   entries of [path] can be clean while a link standing in one of them names
   a program in a place every Keeper can write, or in another Keeper's root.
   One Keeper would then hand the next one the program it runs with its own
   token. *)
let test_the_program_a_lookup_finds_is_read_where_it_is () =
  with_home_root "exec_shim_program" (fun base ->
      let jail = Filename.concat base "jail" in
      let write = Filename.concat base "team" in
      let bin = Filename.concat base "bin" in
      let neighbour = Filename.concat jail "keeper-b/bin" in
      List.iter (fun dir -> Unix.mkdir dir 0o755)
        [ jail; write; bin; Filename.concat jail "keeper-b"; Filename.concat write "bin"; neighbour ];
      write_endpoint_file (Filename.concat write "bin/planted") "#!/bin/sh\n";
      write_endpoint_file (Filename.concat neighbour "neighbour") "#!/bin/sh\n";
      write_endpoint_file (Filename.concat bin "clean") "#!/bin/sh\n";
      Unix.symlink (Filename.concat write "bin/planted") (Filename.concat bin "to-write-root");
      Unix.symlink (Filename.concat neighbour "neighbour") (Filename.concat bin "to-neighbour");
      let places = Exec_shim.resolved_places ~jail ~write_roots:[ write ] in
      let refused label expected program =
        match Exec_shim.check_resolved_program ~places program with
        | Error e ->
          check error_kind (label ^ ": effect box error kind")
            Exec_shim.Error.Effect_box_error e.Exec_shim.Error.kind;
          check string label expected e.Exec_shim.Error.detail
        | Ok () -> fail (label ^ ": the link was followed")
      in
      let accepted label program =
        match Exec_shim.check_resolved_program ~places program with
        | Ok () -> ()
        | Error e -> fail (label ^ ": " ^ Exec_shim.Error.to_string e)
      in
      refused "a program that is a link into a write root"
        "the program found through path= resolves under a write_roots entry or the shared tmp directory"
        (Filename.concat bin "to-write-root");
      refused "a program that is a link into another Keeper's root"
        "the program found through path= resolves inside remote_root"
        (Filename.concat bin "to-neighbour");
      accepted "a program in a clean directory" (Filename.concat bin "clean");
      refused "a program the lookup found and that does not resolve any more"
        "the program found through path= cannot be resolved"
        (Filename.concat bin "no-such-program"))

let test_read_env_file () =
  (match Exec_shim.read_env_file None with
   | Ok env -> check (list (pair string string)) "no env_file declares nothing" [] (declared env)
   | Error e -> fail (Exec_shim.Error.to_string e));
  with_tmp_tree (fun root ->
      let env_file = Filename.concat root "shim.env" in
      (match Exec_shim.read_env_file (Some env_file) with
       | Ok _ -> fail "a named env_file that is not there must refuse the request"
       | Error e ->
         check error_kind "an absent env_file is a config error"
           Exec_shim.Error.Config_error e.Exec_shim.Error.kind);
      write_endpoint_file env_file "VIRTUAL_ENV=/opt/venv\n";
      match Exec_shim.read_env_file (Some env_file) with
      | Ok env ->
        check (list (pair string string)) "the file's declarations"
          [ "VIRTUAL_ENV", "/opt/venv" ] (declared env)
      | Error e -> fail (Exec_shim.Error.to_string e))

(* The owner and mode rule the config file and an env file share, over
   synthetic uids and modes, so a file owned by another account needs no
   chown. The Terminal-Bench container runs the shim as root with root-owned
   0644 files. *)
let test_endpoint_file_owner_and_mode_rule () =
  let show = function
    | None -> "read"
    | Some (Exec_shim.Owned_by uid) -> Printf.sprintf "owned by uid %d" uid
    | Some (Exec_shim.Writable_by Exec_shim.Its_group) -> "writable by its group"
    | Some (Exec_shim.Writable_by Exec_shim.Every_user) -> "writable by every user"
    | Some (Exec_shim.Writable_by Exec_shim.Its_group_and_every_user) ->
      "writable by its group and every user"
  in
  let shim = 1000 and other = 1001 and root = 0 in
  List.iter
    (fun (label, euid, owner, perm, expected) ->
      check string label expected (show (Exec_shim.refuse_endpoint_file ~euid ~owner ~perm)))
    [ "root-owned 0644", shim, root, 0o644, "read"
    ; "owned by the shim's uid, 0644", shim, shim, 0o644, "read"
    ; "owned by another uid, 0644", shim, other, 0o644, "owned by uid 1001"
    ; "root-owned 0664", shim, root, 0o664, "writable by its group"
    ; "root-owned 0646", shim, root, 0o646, "writable by every user"
    ; "owned by the shim's uid, 0666", shim, shim, 0o666, "writable by its group and every user"
    ; "a root shim, root-owned 0644", root, root, 0o644, "read"
    ; "a root shim, a file another uid owns", root, other, 0o644, "owned by uid 1001"
    ; "another owner is reported before the mode", shim, other, 0o666, "owned by uid 1001"
    ]

(* Only a regular file is read. A plain open of a FIFO nobody writes to blocks
   forever, so that read runs in a child an alarm ends: a regression fails the
   test instead of hanging it. *)
let test_read_env_file_reads_only_a_regular_file () =
  let refused path =
    match Exec_shim.read_env_file (Some path) with
    | Ok _ -> `Read
    | Error { Exec_shim.Error.kind = Exec_shim.Error.Config_error; detail }
      when contains (path ^ " is not a regular file") detail -> `Refused
    | Error _ -> `Refused_for_another_reason
  in
  let alarm_sec = 5 in
  with_tmp_tree (fun root ->
      let fifo = Filename.concat root "shim.env" in
      Unix.mkfifo fifo 0o644;
      (match Unix.fork () with
       | 0 ->
         ignore (Unix.alarm alarm_sec);
         Unix._exit
           (match refused fifo with
            | `Refused -> 0
            | `Read -> 1
            | `Refused_for_another_reason -> 2)
       | child ->
         (match snd (Unix.waitpid [] child) with
          | Unix.WEXITED 0 -> ()
          | Unix.WEXITED 1 -> fail "a FIFO was read as an env file"
          | Unix.WEXITED _ -> fail "a FIFO was refused, but not as a file that is not regular"
          | Unix.WSIGNALED signal when signal = Sys.sigalrm ->
            fail "reading a FIFO without a writer blocked"
          | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> fail "the reading child was killed"));
      List.iter
        (fun (label, path) ->
          match refused path with
          | `Refused -> ()
          | `Read -> fail (label ^ " was read as an env file")
          | `Refused_for_another_reason ->
            fail (label ^ " was refused, but not as a file that is not regular"))
        [ "a directory", Filename.concat root "sub"; "a character device", "/dev/null" ])

(* Whoever can write the file sets every payload's environment. *)
let test_read_env_file_refuses_a_file_others_may_write () =
  with_tmp_tree (fun root ->
      let env_file = Filename.concat root "shim.env" in
      write_endpoint_file env_file "VIRTUAL_ENV=/opt/venv\n";
      List.iter
        (fun (mode, writers) ->
          Unix.chmod env_file mode;
          let label = Printf.sprintf "mode %04o" mode in
          match Exec_shim.read_env_file (Some env_file) with
          | Ok _ -> fail (label ^ " must refuse the request")
          | Error e ->
            check error_kind (label ^ " is a config error")
              Exec_shim.Error.Config_error e.Exec_shim.Error.kind;
            check bool (label ^ " names the file") true (contains env_file e.Exec_shim.Error.detail);
            check bool (label ^ " says who could write it") true
              (contains ("writable by " ^ writers ^ " (") e.Exec_shim.Error.detail))
        [ 0o666, "its group and every user"; 0o664, "its group"; 0o646, "every user" ];
      Unix.chmod env_file 0o644;
      match Exec_shim.read_env_file (Some env_file) with
      | Ok env ->
        check (list (pair string string)) "a file only its owner may write is read"
          [ "VIRTUAL_ENV", "/opt/venv" ] (declared env)
      | Error e -> fail (Exec_shim.Error.to_string e))

(* Whoever can write the config names the payload PATH and the env file. *)
let test_read_config_file_refuses_a_file_others_may_write () =
  with_tmp_tree (fun root ->
      let config_file = Filename.concat root "shim.conf" in
      write_endpoint_file config_file (Printf.sprintf "remote_root=%s\n" root);
      List.iter
        (fun (mode, writers) ->
          Unix.chmod config_file mode;
          let label = Printf.sprintf "mode %04o" mode in
          match Exec_shim.read_config_file config_file with
          | Ok _ -> fail (label ^ " must refuse the config")
          | Error e ->
            check error_kind (label ^ " is a config error")
              Exec_shim.Error.Config_error e.Exec_shim.Error.kind;
            check bool (label ^ " names the config file") true
              (contains ("config file " ^ config_file) e.Exec_shim.Error.detail);
            check bool (label ^ " says who could write it") true
              (contains ("writable by " ^ writers ^ " (") e.Exec_shim.Error.detail))
        [ 0o666, "its group and every user"; 0o664, "its group"; 0o646, "every user" ];
      Unix.chmod config_file 0o644;
      match Exec_shim.read_config_file config_file with
      | Ok config ->
        check string "a file only its owner may write is read" root config.Exec_shim.remote_root
      | Error e -> fail (Exec_shim.Error.to_string e))

let test_endpoint_file_io_errors_retain_the_os_cause () =
  with_tmp_tree (fun root ->
      let regular = Filename.concat root "regular" in
      write_endpoint_file regular "not a directory\n";
      let readers =
        [ "config file", (fun path -> Exec_shim.read_config_file path |> Result.map ignore)
        ; "env_file", (fun path -> Exec_shim.read_env_file (Some path) |> Result.map ignore)
        ]
      in
      List.iter
        (fun (path, cause) ->
           List.iter
             (fun (label, read) ->
                match read path with
                | Ok () -> fail (label ^ " unexpectedly loaded")
                | Error error ->
                  check error_kind (label ^ " retains error classification")
                    Exec_shim.Error.Config_error error.Exec_shim.Error.kind;
                  check bool (label ^ " names the inaccessible path") true
                    (contains path error.Exec_shim.Error.detail);
                  check bool (label ^ " identifies the failing operation") true
                    (contains ": open: " error.Exec_shim.Error.detail);
                  check bool (label ^ " preserves the OS cause") true
                    (contains (Unix.error_message cause) error.Exec_shim.Error.detail))
             readers)
        [ Filename.concat root "absent", Unix.ENOENT
        ; Filename.concat regular "child", Unix.ENOTDIR
        ])

(* Every way out of the reader closes the descriptor it opened: a refused mode,
   a path that is not a regular file, a missing file, and a read. Counted from
   the descriptor table, since a leak returns no error. *)
let test_endpoint_file_reads_leave_no_descriptor_open () =
  let open_descriptors () = Array.length (Sys.readdir "/dev/fd") in
  with_tmp_tree (fun root ->
      let env_file = Filename.concat root "shim.env" in
      write_endpoint_file env_file "VIRTUAL_ENV=/opt/venv\n";
      let before = open_descriptors () in
      let reads =
        [ "a read", (fun () -> Exec_shim.read_env_file (Some env_file))
        ; "a directory", (fun () -> Exec_shim.read_env_file (Some (Filename.concat root "sub")))
        ; "a missing file", (fun () -> Exec_shim.read_env_file (Some (Filename.concat root "absent")))
        ; ( "a refused mode"
          , fun () ->
              Unix.chmod env_file 0o664;
              Exec_shim.read_env_file (Some env_file) )
        ]
      in
      List.iter
        (fun (label, read) ->
          ignore (read ());
          check int (label ^ " leaves the descriptor count unchanged") before (open_descriptors ()))
        reads)

(* A boxed run (observe, guest_local) lays its scratch over the payload env the
   dispatcher built: HOME and TMPDIR are the scratch whatever the file says,
   and the file's other names still reach the payload. *)
let test_boxed_run_scratch_is_laid_over_the_endpoint_env () =
  with_tmp_tree (fun root ->
      let env_file = Filename.concat root "shim.env" in
      let config =
        match
          Exec_shim.parse_config (Printf.sprintf "remote_root=%s\nenv_file=%s\n" root env_file)
        with
        | Ok config -> config
        | Error e -> fail ("config fixture rejected: " ^ Exec_shim.Error.to_string e)
      in
      write_endpoint_file env_file "VIRTUAL_ENV=/opt/venv\nHOME=/root\nTMPDIR=/var/tmp\n";
      match Exec_shim.payload_env ~config ~base_env:shim_env ~request_env:[] with
      | Error e -> fail (Exec_shim.Error.to_string e)
      | Ok env ->
        let scratch = "/tmp/masc-observe-1-abc" in
        let boxed = Exec_shim.scratch_env ~scratch env in
        check (option string) "HOME is the scratch, not the file's" (Some scratch)
          (List.assoc_opt "HOME" boxed);
        check (option string) "TMPDIR is the scratch, not the file's" (Some scratch)
          (List.assoc_opt "TMPDIR" boxed);
        check (option string) "a name the file declares survives the box" (Some "/opt/venv")
          (List.assoc_opt "VIRTUAL_ENV" boxed);
        check int "names stay unique"
          (List.length (List.sort_uniq compare (List.map fst boxed))) (List.length boxed))

(* The composition the dispatcher runs: the config names the file, the file is
   read, and its declarations sit between the base and the wire. *)
let test_payload_env_reads_the_configured_file () =
  with_tmp_tree (fun root ->
      let env_file = Filename.concat root "shim.env" in
      let config =
        match
          Exec_shim.parse_config
            (Printf.sprintf
               "remote_root=%s\npath=/opt/venv/bin:/usr/bin\nenv_allowlist=LANG\nenv_file=%s\n"
               root env_file)
        with
        | Ok config -> config
        | Error e -> fail ("config fixture rejected: " ^ Exec_shim.Error.to_string e)
      in
      write_endpoint_file env_file "VIRTUAL_ENV=/opt/venv\nLANG=C.UTF-8\n";
      (match Exec_shim.payload_env ~config ~base_env:shim_env ~request_env:[ "LANG", "C" ] with
       | Error e -> fail (Exec_shim.Error.to_string e)
       | Ok env ->
         check (option string) "declared in the file" (Some "/opt/venv")
           (List.assoc_opt "VIRTUAL_ENV" env);
         check (option string) "path= is the PATH" (Some "/opt/venv/bin:/usr/bin")
           (List.assoc_opt "PATH" env);
         check (option string) "the allowlisted wire value is laid over the file" (Some "C")
           (List.assoc_opt "LANG" env));
      write_endpoint_file env_file "PATH=/opt/venv/bin\n";
      match Exec_shim.payload_env ~config ~base_env:shim_env ~request_env:[] with
      | Ok _ -> fail "a malformed env_file must refuse the request"
      | Error e ->
        check error_kind "a malformed env_file is a config error"
          Exec_shim.Error.Config_error e.Exec_shim.Error.kind)

let test_jail_allows_root_itself () =
  with_tmp_tree (fun root ->
      match Exec_shim.check_cwd_jail ~root ~cwd:root with
      | Ok () -> ()
      | Error e -> fail (Exec_shim.Error.to_string e))

let test_jail_allows_descendant () =
  with_tmp_tree (fun root ->
      let cwd = Filename.concat root "sub" in
      match Exec_shim.check_cwd_jail ~root ~cwd with
      | Ok () -> ()
      | Error e -> fail (Exec_shim.Error.to_string e))

let test_jail_rejects_escape () =
  with_tmp_tree (fun root ->
      match Exec_shim.check_cwd_jail ~root ~cwd:(Filename.dirname root) with
      | Ok () -> fail "parent of remote_root must be rejected"
      | Error e ->
        check error_kind "named jail violation"
          Exec_shim.Error.Jail_violation e.Exec_shim.Error.kind)

(* The shape #31554 hit: one sshd, two Keepers, two roots. Before the request
   carried its own root the shim checked every call against one global value,
   so the second endpoint's own directory read as an escape from the first. *)
let test_request_root_inside_host_root_is_allowed () =
  with_tmp_tree (fun root ->
      let request_root = Filename.concat root "sub" in
      match Exec_shim.check_request_root_jail ~config_root:root ~request_root with
      | Ok () -> ()
      | Error e -> fail (Exec_shim.Error.to_string e))

let test_sibling_endpoint_root_is_not_an_escape () =
  with_tmp_tree (fun root ->
      let a = Filename.concat root "playground" in
      let b = Filename.concat root "playground-alpha" in
      Unix.mkdir a 0o755;
      Unix.mkdir b 0o755;
      (* Each endpoint declares its own root; the host allows both. *)
      (match Exec_shim.check_request_root_jail ~config_root:root ~request_root:b with
       | Error e -> fail ("sibling endpoint root rejected: " ^ Exec_shim.Error.to_string e)
       | Ok () -> ());
      (* And a cwd is judged against the root that call asked for, not the
         other endpoint's. *)
      match Exec_shim.check_cwd_jail ~root:b ~cwd:b with
      | Ok () -> ()
      | Error e -> fail ("cwd in its own root rejected: " ^ Exec_shim.Error.to_string e))

(* A request must not be able to widen its own jail: the config stays the
   upper bound. *)
let test_request_root_outside_host_root_is_rejected () =
  with_tmp_tree (fun root ->
      let outside = Filename.dirname root in
      match
        Exec_shim.check_request_root_jail ~config_root:root ~request_root:outside
      with
      | Ok () -> fail "a request widened its own jail past the host's root"
      | Error e ->
        check error_kind "named jail violation"
          Exec_shim.Error.Jail_violation e.Exec_shim.Error.kind)

(* The composition, at the point the bug lived. Testing the two halves apart
   from each other is what let #31554 sit here: both passed while the
   dispatcher still judged the cwd against the host's single root. *)
let request_for ~remote_root ~cwd =
  { Exec_ssh_protocol.v = Exec_ssh_protocol.newest
  ; argv = [ "/bin/true" ]
  ; env = []
  ; cwd
  ; remote_root
  ; timeout_sec = 1.0
  ; stdin = Framed 0L
  ; mode = Exec_ssh_protocol.Effect
  ; acceptance_frame = false
  ; live_paths = false
  }

let config_for root =
  match
    Exec_shim.parse_config (Printf.sprintf "remote_root=%s\nenv_allowlist=\n" root)
  with
  | Ok config -> config
  | Error e -> fail ("config fixture rejected: " ^ Exec_shim.Error.to_string e)

let test_dispatch_uses_the_request_root_not_the_host_root () =
  with_tmp_tree (fun root ->
      let mine = Filename.concat root "playground-alpha" in
      Unix.mkdir mine 0o755;
      let config = config_for root in
      let request = request_for ~remote_root:mine ~cwd:mine in
      match Exec_shim.jail_for_request ~config ~request with
      | Ok () -> ()
      | Error e ->
        fail ("a second endpoint's own root read as an escape: "
              ^ Exec_shim.Error.to_string e))

let test_dispatch_rejects_a_cwd_outside_the_request_root () =
  with_tmp_tree (fun root ->
      let mine = Filename.concat root "playground-alpha" in
      let theirs = Filename.concat root "playground-delta" in
      Unix.mkdir mine 0o755;
      Unix.mkdir theirs 0o755;
      let config = config_for root in
      (* Both roots are inside the host's, so only the cwd check can refuse
         this: one endpoint must not reach into another's directory. *)
      let request = request_for ~remote_root:mine ~cwd:theirs in
      match Exec_shim.jail_for_request ~config ~request with
      | Ok () -> fail "one endpoint reached into another endpoint's root"
      | Error e ->
        check error_kind "named jail violation"
          Exec_shim.Error.Jail_violation e.Exec_shim.Error.kind)

let test_dispatch_rejects_a_request_root_outside_the_host_root () =
  with_tmp_tree (fun root ->
      let outside = Filename.dirname root in
      let config = config_for root in
      let request = request_for ~remote_root:outside ~cwd:outside in
      match Exec_shim.jail_for_request ~config ~request with
      | Ok () -> fail "a request widened its own jail past the host's root"
      | Error e ->
        check error_kind "named jail violation"
          Exec_shim.Error.Jail_violation e.Exec_shim.Error.kind)

let test_jail_rejects_dotdot_escape () =
  with_tmp_tree (fun root ->
      let cwd = Filename.concat root "sub/../.." in
      match Exec_shim.check_cwd_jail ~root ~cwd with
      | Ok () -> fail ".. escape must be rejected after normalization"
      | Error e ->
        check error_kind "named jail violation"
          Exec_shim.Error.Jail_violation e.Exec_shim.Error.kind)

let test_jail_rejects_missing_cwd () =
  with_tmp_tree (fun root ->
      let cwd = Filename.concat root "does-not-exist" in
      match Exec_shim.check_cwd_jail ~root ~cwd with
      | Ok () -> fail "nonexistent cwd must be rejected"
      | Error e ->
        check error_kind "named jail violation"
          Exec_shim.Error.Jail_violation e.Exec_shim.Error.kind)

(* {1 probe} *)

let test_probe_identity () =
  let p = Exec_shim.probe () in
  let protocol_version = string_of_int Exec_ssh_protocol.protocol_version in
  check string "name" "masc-exec-shim" p.Exec_ssh_protocol.name;
  check string "version" (protocol_version ^ ".0.0") p.Exec_ssh_protocol.version;
  check (list string)
    "capabilities say exactly whether this host can box a payload and \
     whether it accepts a seccomp listener (task-1568)"
    ((if Exec_shim.observe_supported () then [ Exec_ssh_protocol.observe_capability ] else [])
     @ (if Exec_shim.effect_box_supported ()
        then [ Exec_ssh_protocol.effect_box_capability ]
        else [])
     @ (if Exec_shim.user_notif_supported ()
        then [ Exec_ssh_protocol.user_notif_capability ]
        else [])
     @ [ Exec_ssh_protocol.request_acceptance_capability
       ; Exec_ssh_protocol.interactive_stdin_capability ])
    p.Exec_ssh_protocol.capabilities;
  check bool "the real shim advertises the interactive input contract" true
    (Exec_ssh_protocol.supports_interactive_stdin p);
  check (option string) "it names the source it was built from"
    (Option.map Source_identity.to_string Source_identity.current)
    (Option.map Source_identity.to_string p.Exec_ssh_protocol.source_identity);
  match Exec_ssh_protocol.parse_probe (Exec_ssh_protocol.render_probe p) with
  | Error e -> fail e
  | Ok p' ->
    check (result int string) "the probe names the wire protocol this build speaks"
      (Ok Exec_ssh_protocol.protocol_version)
      (Result.map Exec_ssh_protocol.int_of_major (Exec_ssh_protocol.major_of_probe p'))

let test_child_boundary_acknowledgements () =
  let open Exec_ssh_protocol in
  List.iter (fun (ack, expected) ->
    check bool ("child acknowledgement " ^ String.escaped ack) true
      (Exec_shim.child_boundary_of_ack ack = expected))
    ["A", Sandbox_applied; "AE", Exec_failed; "S", Setup_failed;
     "N", Refused_socket; "W", Refused_write;
     "", Child_ack_unavailable; "E", Child_ack_unavailable;
     "AA", Child_ack_unavailable; "AEX", Child_ack_unavailable]

(* {1 program lookup}

   Unix.execvpe searches the shim process's PATH, not the payload PATH it is
   handed, so a tool living only in a [path=] directory was never found (a
   Terminal-Bench task image with /opt/conda/bin in its PATH, reached over
   remote_ssh, whose sshd session PATH has no such entry). *)

let write_file path ~perm =
  let oc = open_out path in
  output_string oc "#!/bin/sh\nexit 0\n";
  close_out oc;
  Unix.chmod path perm

let test_program_with_a_slash_is_executed_as_named () =
  check (option string) "a path is not searched"
    (Some "/opt/conda/bin/python")
    (Exec_shim.resolve_program ~payload_path:[ "/usr/bin" ]
       ~is_executable:(fun _ -> false) "/opt/conda/bin/python")

let test_program_is_found_in_the_first_payload_directory_holding_it () =
  let present = [ "/opt/venv/bin/python"; "/usr/bin/python" ] in
  check (option string) "the payload path order decides"
    (Some "/opt/venv/bin/python")
    (Exec_shim.resolve_program
       ~payload_path:[ "/opt/conda/bin"; "/opt/venv/bin"; "/usr/bin" ]
       ~is_executable:(fun candidate -> List.mem candidate present) "python")

let test_program_absent_from_the_payload_path_is_not_found () =
  check (option string) "no fallback to any other PATH" None
    (Exec_shim.resolve_program ~payload_path:[ "/opt/conda/bin" ]
       ~is_executable:(fun _ -> false) "python")

let test_lookup_reads_the_filesystem_of_the_payload_path () =
  with_tmp_tree (fun root ->
      let tools = Filename.concat root "tools" in
      Unix.mkdir tools 0o755;
      write_file (Filename.concat tools "masc_probe_tool") ~perm:0o755;
      write_file (Filename.concat tools "not_executable") ~perm:0o644;
      Unix.mkdir (Filename.concat tools "a_directory") 0o755;
      let resolve = Exec_shim.resolve_program ~payload_path:[ root; tools ]
          ~is_executable:Exec_shim.is_executable_file in
      check (option string) "an executable file in a later directory"
        (Some (Filename.concat tools "masc_probe_tool")) (resolve "masc_probe_tool");
      check (option string) "a file without execute permission" None
        (resolve "not_executable");
      check (option string) "a directory" None (resolve "a_directory"))

let () =
  run "exec shim"
    [ "program lookup",
      [ test_case "a program with a slash is executed as named" `Quick
          test_program_with_a_slash_is_executed_as_named
      ; test_case "the first payload directory holding it wins" `Quick
          test_program_is_found_in_the_first_payload_directory_holding_it
      ; test_case "absent from the payload path is not found" `Quick
          test_program_absent_from_the_payload_path_is_not_found
      ; test_case "lookup reads the filesystem" `Quick
          test_lookup_reads_the_filesystem_of_the_payload_path ]
    ; "env", [ test_case "minimal base env" `Quick test_minimal_base_env
             ; test_case "base env defaults" `Quick test_base_env_defaults
             ; test_case "allowlist overlay survives" `Quick test_allowlist_overlay_survives
             ; test_case "runtime identity env survives an empty allowlist" `Quick
                 test_runtime_identity_env_survives_empty_allowlist
             ; test_case "denylist beats allowlist" `Quick test_denylist_beats_allowlist
             ; test_case "denylist names" `Quick test_denylist_names
             ; test_case "denylist predicate" `Quick test_denylisted_predicate
             ; test_case "endpoint env overlays the base" `Quick
                 test_endpoint_env_overlays_the_base
             ; test_case "wire meets the endpoint env" `Quick test_wire_meets_the_endpoint_env ]
    ; "env file", [ test_case "declares values verbatim" `Quick
                      test_env_file_declares_values_verbatim
                  ; test_case "CRLF lines" `Quick test_env_file_crlf_lines
                  ; test_case "rejects" `Quick test_env_file_rejects
                  ; test_case "errors name the line, not its text" `Quick
                      test_env_file_error_names_the_line_not_its_text
                  ; test_case "read" `Quick test_read_env_file
                  ; test_case "owner and mode rule" `Quick test_endpoint_file_owner_and_mode_rule
                  ; test_case "reads only a regular file" `Quick
                      test_read_env_file_reads_only_a_regular_file
                  ; test_case "refuses a file others may write" `Quick
                      test_read_env_file_refuses_a_file_others_may_write
                  ; test_case "a config file others may write is refused" `Quick
                      test_read_config_file_refuses_a_file_others_may_write
                  ; test_case "reads leave no descriptor open" `Quick
                      test_endpoint_file_reads_leave_no_descriptor_open
                  ; test_case "I/O errors retain the OS cause" `Quick
                      test_endpoint_file_io_errors_retain_the_os_cause
                  ; test_case "payload env reads the configured file" `Quick
                      test_payload_env_reads_the_configured_file
                  ; test_case "a boxed run's scratch is laid over it" `Quick
                      test_boxed_run_scratch_is_laid_over_the_endpoint_env ]
    ; "kill policy", [ test_case "on eof" `Quick test_kill_policy_on_eof
                     ; test_case "on timeout" `Quick test_kill_policy_on_timeout
                     ; test_case "on child exit" `Quick test_kill_policy_on_child_exit ]
    ; "trailer", [ test_case "exit status" `Quick test_trailer_of_status_exit
                 ; test_case "signal + timeout" `Quick test_trailer_of_status_signal_timeout
                 ; test_case "host signal numbers" `Quick test_host_signal_number ]
    ; "errors", [ test_case "codes and wire format" `Quick test_error_codes_and_wire_format ]
    ; "config", [ test_case "ok" `Quick test_parse_config_ok
                ; test_case "requires remote_root" `Quick test_parse_config_requires_root
                ; test_case "rejects relative root" `Quick test_parse_config_rejects_relative_root
                ; test_case "rejects unknown key" `Quick test_parse_config_rejects_unknown_key
                ; test_case "errors print no file text" `Quick
                    test_parse_config_errors_print_no_file_text
                ; test_case "path entries" `Quick test_parse_config_path_ok
                ; test_case "each shipped image's guest config is accepted" `Quick
                    test_each_shipped_image_config_is_accepted
                ; test_case "the guest's config follows the image's layout" `Quick
                    test_the_guest_config_follows_the_image_layout
                ; test_case "rejects a bad path" `Quick test_parse_config_rejects_bad_path
                ; test_case "env_file" `Quick test_parse_config_env_file
                ; test_case "granted roots" `Quick test_parse_config_granted_roots
                ; test_case "rejects a bad granted root" `Quick
                    test_parse_config_rejects_bad_granted_roots
                ; test_case "rejects granted roots overlapping the jail" `Quick
                    test_parse_config_rejects_granted_roots_overlapping_the_jail
                ; test_case "render_config round-trips granted roots" `Quick
                    test_render_config_round_trips_granted_roots
                ; test_case "rejects paths the Effect box cannot execute" `Quick
                    test_parse_config_rejects_paths_the_effect_box_cannot_exec
                ; test_case "rejects a jail under a system read root" `Quick
                    test_parse_config_rejects_a_jail_under_a_system_read_root
                ; test_case "rejects roots any Keeper can change" `Quick
                    test_parse_config_rejects_roots_any_keeper_can_change
                ; test_case "rejects a NUL byte in a path value" `Quick
                    test_parse_config_rejects_a_nul_byte
                ; test_case "synthesize_env takes the config path" `Quick
                    test_synthesize_env_takes_config_path ]
    ; "jail", [ test_case "allows root itself" `Quick test_jail_allows_root_itself
              ; test_case "allows descendant" `Quick test_jail_allows_descendant
              ; test_case "rejects escape" `Quick test_jail_rejects_escape
              ; test_case "rejects dotdot escape" `Quick test_jail_rejects_dotdot_escape
              ; test_case "request root inside the host root is allowed" `Quick
                  test_request_root_inside_host_root_is_allowed
              ; test_case "a sibling endpoint root is not an escape" `Quick
                  test_sibling_endpoint_root_is_not_an_escape
              ; test_case "request root outside the host root is rejected" `Quick
                  test_request_root_outside_host_root_is_rejected
              ; test_case "dispatch uses the request root" `Quick
                  test_dispatch_uses_the_request_root_not_the_host_root
              ; test_case "dispatch rejects a cwd outside the request root" `Quick
                  test_dispatch_rejects_a_cwd_outside_the_request_root
              ; test_case "dispatch rejects a request root outside the host root" `Quick
                  test_dispatch_rejects_a_request_root_outside_the_host_root
              ; test_case "rejects missing cwd" `Quick test_jail_rejects_missing_cwd ]
    ; "probe", [ test_case "identity" `Quick test_probe_identity ]
    ; "box", [ test_case "child-owned boundary acknowledgement" `Quick
                 test_child_boundary_acknowledgements
             ; test_case "plan for mode" `Quick test_plan_for_mode
             ; test_case "scratch env" `Quick test_scratch_env
             ; test_case "scratch_root config" `Quick test_parse_config_scratch_root
             ; test_case "support is consistent" `Quick test_observe_support_is_consistent
             ; test_case "user_notif support is consistent" `Quick
                 test_user_notif_support_is_consistent
             ; test_case "effect env" `Quick test_effect_env
             ; test_case "effect tmp directory" `Quick test_effect_tmp_directory
             ; test_case "the request trace has a line per request" `Quick
                 test_request_trace_has_a_line_per_request
             ; test_case "the request trace follows no link put in its way" `Quick
                 test_request_trace_follows_no_link_put_in_its_way
             ; test_case "effect box is built or refused" `Quick
                 test_effect_box_is_built_or_refused
             ; test_case "a request root under a system read root refuses the box" `Quick
                 test_a_request_root_under_a_system_read_root_refuses_the_box
             ; test_case "the program a lookup finds is read where it is" `Quick
                 test_the_program_a_lookup_finds_is_read_where_it_is
             ; test_case "the resolved paths are checked again when the request runs" `Quick
                 test_resolved_targets_refuse_what_a_link_hides ] ]
