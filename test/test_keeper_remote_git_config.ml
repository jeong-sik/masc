(* The git setup Bootstrap plants under a Keeper's root on a remote_ssh
   endpoint (RFC effect-mode-stays-inside-the-keeper-root D4).

   The lines are run here by the endpoint's shell, /bin/sh, as the pinned ssh
   session would run them: from the account's HOME, against a root of their
   own. The second group needs gh and git themselves; a host without either
   skips it. *)

open Alcotest

module Git_config = Masc.Keeper_remote_git_config

let with_temp_dir prefix f =
  (* Filename.temp_dir makes the directory itself. *)
  let dir = Filename.temp_dir prefix "" in
  Fun.protect
    ~finally:(fun () -> ignore (Sys.command ("rm -rf " ^ Filename.quote dir)))
    (fun () -> f dir)
;;

let write path content =
  let parent = Filename.dirname path in
  if not (Sys.file_exists parent) then Unix.mkdir parent 0o700;
  Out_channel.with_open_bin path (fun channel -> output_string channel content);
  path
;;

let read path = In_channel.with_open_bin path In_channel.input_all

(* What each line says. A root with a quote and a space in its name is what
   the quoting is for. *)
let test_the_lines_say_what_they_do () =
  let root = "/masc-work/keeper's work" in
  let gh_dir = "/masc-work/keeper's work/.config/gh" in
  check string "the helper line names the root as HOME, its config file and the login's directory"
    ("env HOME='/masc-work/keeper'\\''s work' \
      GIT_CONFIG_GLOBAL='/masc-work/keeper'\\''s work/.gitconfig' \
      GH_CONFIG_DIR='/masc-work/keeper'\\''s work/.config/gh' \
      gh auth setup-git --hostname github.com")
    (Git_config.setup_git_command ~keeper_root:root ~gh_dir);
  check string "the email line reads the account and writes the root's config file"
    ("email=\"$(env -u GIT_CONFIG_GLOBAL git config --global --get user.email 2>/dev/null \
       || true)\"; \
      test -z \"$email\" || env HOME='/masc-work/keeper'\\''s work' \
      GIT_CONFIG_GLOBAL='/masc-work/keeper'\\''s work/.gitconfig' \
      git config --global user.email \"$email\"")
    (Git_config.copy_email_command ~keeper_root:root);
  check (list string) "both lines, the helper first"
    [ Git_config.setup_git_command ~keeper_root:root ~gh_dir
    ; Git_config.copy_email_command ~keeper_root:root ]
    (Git_config.commands ~keeper_root:root ~gh_dir)
;;

(* How a line ended: an exit code, a signal as its negative, a stop further
   from zero. *)
let exit_of = function
  | Unix.WEXITED code -> code
  | Unix.WSIGNALED signal -> -signal
  | Unix.WSTOPPED signal -> -1000 - signal
;;

(* One line through /bin/sh with [env], as the ssh session would run it.
   Returns its exit and what it wrote to stdout. *)
let run_line ~env line =
  let (stdout_r, stdout_w) = Unix.pipe () in
  let (stderr_r, stderr_w) = Unix.pipe () in
  let null = Unix.openfile "/dev/null" [ Unix.O_RDONLY ] 0 in
  let pid =
    Unix.create_process_env "/bin/sh" [| "/bin/sh"; "-c"; line |] env null stdout_w stderr_w
  in
  Unix.close stdout_w;
  Unix.close stderr_w;
  Unix.close null;
  let drain fd =
    let buffer = Buffer.create 256 in
    let chunk = Bytes.create 4096 in
    let rec loop () =
      match Unix.read fd chunk 0 (Bytes.length chunk) with
      | 0 -> ()
      | count ->
        Buffer.add_subbytes buffer chunk 0 count;
        loop ()
      | exception Unix.Unix_error (Unix.EINTR, _, _) -> loop ()
    in
    loop ();
    Unix.close fd;
    Buffer.contents buffer
  in
  let out = drain stdout_r in
  (* The lines write nothing to stdout, so this cannot fill while stdout is
     drained. What a failed line said is part of its result. *)
  let err = drain stderr_r in
  let _, status = Unix.waitpid [] pid in
  (exit_of status, out, err)
;;

(* The environment of the ssh session: the account's HOME and little else, so
   nothing of the host running the test reaches the lines. [more] is what an
   account's profile might add.

   The lines run in this test's working directory, which dune puts under
   _build/.sandbox/<name>/default/test. dune's sandbox leaves a zero-byte
   .git at _build/.sandbox/.git to stand for the VCS metadata a sandboxed
   action must not see (Dune_vcs), and git walks up from the working
   directory, finds that file, and refuses every command with "fatal: invalid
   gitfile format". No account profile has such a file above its working
   directory, so the session stops the walk at the working directory's
   parent. A ceiling equal to the working directory does not stop it -- git
   still reads the parent -- which is why it is the parent, not the
   directory. Every path the lines touch is under a fresh temporary
   directory, so the boundaries git could look for are their own. *)
let session_of ?(more = []) home =
  Array.of_list
    ([ "HOME=" ^ home
     ; "PATH=" ^ Sys.getenv "PATH"
     ; "LANG=C"
     ; "GIT_CEILING_DIRECTORIES=" ^ Filename.dirname (Sys.getcwd ())
     ]
    @ more)
;;

let has command =
  let exit, _, _ = run_line ~env:(session_of "/nonexistent") ("command -v " ^ command) in
  exit = 0
;;

(* What git answers with [env], or [None] when it answers nothing. *)
let git_output ~env args =
  let exit, out, _ = run_line ~env ("git config --global " ^ args) in
  if exit = 0 then Some (String.trim out) else None
;;

(* What the lines do. The account has a git identity and no helper. The
   Keeper's root has gh's login, as Bootstrap has just written it, and nothing
   else. gh needs no network to write its helper.

   The account's identity is the file under its HOME: that is what the
   Keeper's git read before, since the shim passes no profile variable on. In
   a plain session it is the account's global config too. In the other
   sessions the profile exports GIT_CONFIG_GLOBAL and names another file,
   which holds another email or none: the account's git would read and write
   there, while the Keeper's git reads the file under its root. The lines
   write the file they name and read the one under HOME, so every session
   ends with the helper and the account's email under the root and the named
   file as it was. [named_email] is what the named file holds. *)
let the_root_gets_the_helper_and_the_account_email ~exported ~named_email () =
  with_temp_dir "masc_remote_git" (fun base ->
      let account = Filename.concat base "account home's" in
      let keeper_root = Filename.concat base "keeper's work" in
      let gh_config = Filename.concat keeper_root ".config" in
      let gh_dir = Filename.concat gh_config "gh" in
      List.iter
        (fun dir -> Unix.mkdir dir 0o700)
        [ account; keeper_root; gh_config; gh_dir ];
      let account_gitconfig = Filename.concat account ".gitconfig" in
      let named = Filename.concat account "named-by-the-profile.gitconfig" in
      ignore
        (write account_gitconfig
           "[user]\n\tname = account\n\temail = account@example.invalid\n");
      ignore
        (write named
           (match named_email with
           | Some email -> "[user]\n\temail = " ^ email ^ "\n"
           | None -> ""));
      let named_before = read named in
      let session =
        session_of account
          ~more:(if exported then [ "GIT_CONFIG_GLOBAL=" ^ named ] else [])
      in
      (* The Keeper's git: the root as its HOME and nothing of the session. *)
      let keeper_git = session_of keeper_root in
      let root_gitconfig = Filename.concat keeper_root ".gitconfig" in
      let ran label (exit, _, err) =
        check bool
          (label ^ ": the line ran under the endpoint's shell: " ^ String.escaped err)
          true (exit = 0)
      in
      ignore
        (write (Filename.concat gh_dir "hosts.yml")
           "github.com:\n    oauth_token: not-a-real-token-for-a-local-probe\n    \
              user: probe\n    git_protocol: https\n");
      List.iter
        (fun line -> ran "the first run" (run_line ~env:session line))
        (Git_config.commands ~keeper_root ~gh_dir);
      (* gh writes the helper as the path of its own executable, so only the
         command it runs is compared. *)
      check bool "gh's credential helper is under the Keeper's root" true
        (Option.value ~default:false
           (Option.map
              (String.ends_with ~suffix:"gh auth git-credential")
              (git_output ~env:keeper_git "--get-all credential.https://github.com.helper")));
      check (option string) "the account's email is under the Keeper's root"
        (Some "account@example.invalid")
        (git_output ~env:keeper_git "--get user.email");
      check (option string) "the account's own config has no helper" None
        (git_output ~env:session "--get-all credential.https://github.com.helper");
      check string "the file the profile names is as it was" named_before (read named);
      (* Bootstrap runs again, for a new token. Its email line puts the
         account's email in place of one the root already had, and an account
         without an email leaves the root's file as it is. *)
      ignore (git_output ~env:keeper_git "user.email own-choice@example.invalid");
      ran "the email line run again"
        (run_line ~env:session (Git_config.copy_email_command ~keeper_root));
      check (option string) "a run again puts the account's email in place of the root's own"
        (Some "account@example.invalid")
        (git_output ~env:keeper_git "--get user.email");
      let without_email = "[user]\n\tname = account\n" in
      ignore (write account_gitconfig without_email);
      ignore (git_output ~env:keeper_git "user.email own-choice@example.invalid");
      let root_gitconfig_before = read root_gitconfig in
      ran "the email line for an account without an email"
        (run_line ~env:session (Git_config.copy_email_command ~keeper_root));
      check string "an account without an email leaves the root's file as it was"
        root_gitconfig_before (read root_gitconfig);
      check string "the account's file is as the test left it" without_email
        (read account_gitconfig))
;;

(* A case that needs gh and git, skipped where either is absent. *)
let with_gh_and_git f () =
  if not (has "gh" && has "git") then (
    prerr_endline "remote git config: skipped, this host has no gh or no git";
    skip ())
  else f ()
;;

let () =
  run "keeper remote git config"
    [ ( "lines",
        [ test_case "each line says what it does" `Quick test_the_lines_say_what_they_do ] )
    ; ( "with gh and git",
        [ test_case "the root gets the helper and the account's email" `Quick
            (with_gh_and_git (fun () ->
                 the_root_gets_the_helper_and_the_account_email ~exported:false ~named_email:None ()))
        ; test_case "the same when the account's profile names a file with another email" `Quick
            (with_gh_and_git (fun () ->
                 the_root_gets_the_helper_and_the_account_email ~exported:true
                   ~named_email:(Some "named-by-the-profile@example.invalid") ()))
        ; test_case "the same when the account's profile names a file without an email" `Quick
            (with_gh_and_git (fun () ->
                 the_root_gets_the_helper_and_the_account_email ~exported:true ~named_email:None ())) ] ) ]
;;
