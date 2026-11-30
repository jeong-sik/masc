(* The git setup of a Keeper's root on a remote_ssh endpoint (RFC
   effect-mode-stays-inside-the-keeper-root D4).

   An Effect command's HOME is the Keeper's root, so git there reads the root's
   own ~/.gitconfig and no longer the account's. Two things the account's file
   carried have to be under the root.

   The credential helper lets gh answer git. gh writes it itself: it replaces
   a stale helper and leaves the other sections of the file alone (measured
   with gh 2.101.0 on 2026-11-29), and it needs the login [gh_dir] already
   holds.

   The author's email is copied from the account's config when the account has
   one, so a commit keeps saying where it came from. The author's name is the
   Keeper's on every lane ({!Exec_ssh_protocol.keeper_git_author_env}).

   Each command is one line for the endpoint's shell, as Bootstrap sends it
   over ssh. That session runs with the account's HOME; [keeper_root] is the
   HOME each command writes under. The file written is named as well: a
   session whose profile exports GIT_CONFIG_GLOBAL names another file for
   every "global" write of git, and gh's too, while the Keeper's git, which
   gets no such variable, reads the file under its root. Measured on
   2026-11-29: with the variable set the lines ended well and left the root
   without the helper. *)

let hostname = "github.com"

(* One shell word: a quote inside the value cannot end it. *)
let quote value = "'" ^ String.concat "'\\''" (String.split_on_char '\'' value) ^ "'"

let setup_git_command ~keeper_root ~gh_dir =
  String.concat " "
    [ "env"
    ; "HOME=" ^ quote keeper_root
    ; "GIT_CONFIG_GLOBAL=" ^ quote (Filename.concat keeper_root ".gitconfig")
    ; "GH_CONFIG_DIR=" ^ quote gh_dir
    ; "gh auth setup-git --hostname " ^ hostname ]
;;

(* The account's email is read from the file the Keeper's git read before
   this: the one under the account's HOME. A profile's GIT_CONFIG_GLOBAL is
   left out of the read, as the shim leaves it out of the payload's
   environment: an email that only the file it names holds was never the
   Keeper's. The write names the file the Keeper's git reads from now on. *)
let copy_email_command ~keeper_root =
  String.concat " "
    [ "email=\"$(env -u GIT_CONFIG_GLOBAL git config --global --get user.email \
       2>/dev/null || true)\";"
    ; "test -z \"$email\" || env HOME=" ^ quote keeper_root
    ; "GIT_CONFIG_GLOBAL=" ^ quote (Filename.concat keeper_root ".gitconfig")
    ; "git config --global user.email \"$email\"" ]
;;

(* The helper first: a root can push as soon as the first line has run. *)
let commands ~keeper_root ~gh_dir =
  [ setup_git_command ~keeper_root ~gh_dir; copy_email_command ~keeper_root ]
;;
