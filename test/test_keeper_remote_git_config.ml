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
    ("email=\"$(git config --global --get user.email 2>/dev/null || true)\"; \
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
   account's profile might add. *)
let session_of ?(more = []) home =
  Array.of_list ([ "HOME=" ^ home; "PATH=" ^ Sys.getenv "PATH"; "LANG=C" ] @ more)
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

   The lines run in two sessions. In a plain one the account's global config
   is the file under its HOME. In the other the account's profile exports
   GIT_CONFIG_GLOBAL and names another file: the account's git writes there,
   while the Keeper's git, which gets no such variable, reads the file under
   its root. The lines name the file they write, so both sessions end with
   the helper and the email under the root and the other file as it was. *)
let the_root_gets_the_helper_and_the_account_email ~exported () =
  with_temp_dir "masc_remote_git" (fun base ->
      let account = Filename.concat base "account home's" in
      let keeper_root = Filename.concat base "keeper's work" in
      let gh_config = Filename.concat keeper_root ".config" in
      let gh_dir = Filename.concat gh_config "gh" in
      List.iter
        (fun dir -> Unix.mkdir dir 0o700)
        [ account; keeper_root; gh_config; gh_dir ];
      let under_home = Filename.concat account ".gitconfig" in
      let named = Filename.concat account "named-by-the-profile.gitconfig" in
      (* The file the account's git reads in this session, and the one it
         does not. *)
      let account_gitconfig, other_file =
        if exported then named, under_home else under_home, named
      in
      ignore
        (write account_gitconfig
           "[user]\n\tname = account\n\temail = account@example.invalid\n");
      ignore (write other_file "");
      let other_file_before = read other_file in
      let session =
        session_of account
          ~more:(if exported then [ "GIT_CONFIG_GLOBAL=" ^ account_gitconfig ] else [])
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
      check string "the file the lines were not meant to write is as it was" other_file_before
        (read other_file);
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
                 the_root_gets_the_helper_and_the_account_email ~exported:false ()))
        ; test_case "the same when the account's profile names another global config file" `Quick
            (with_gh_and_git (fun () ->
                 the_root_gets_the_helper_and_the_account_email ~exported:true ())) ] ) ]
;;
