(* Confidentiality SSOT (task-1734, shared by workspace routes & global search).
   A single path component is confidential when serving, listing, or indexing
   it leaks secrets (.env*, *.env, credentials, .ssh) or the agent's internal
   state (.git config URLs, .masc*/ stores).

   The [.masc] prefix rule covers the runtime root, including connector
   bindings, binding audit and cursors under [.masc/connectors/], and siblings
   such as the owner lease directory [.masc-owner]. *)
type confidential_rule =
  | Name_equals of string
  | Name_prefix of string
  | Name_suffix of string
  | Name_contains of string

let confidential_rules =
  [ Name_equals ".git"
  ; Name_prefix Common.masc_dirname (* ".masc" — SSOT #9571; also .masc-owner *)
  ; Name_prefix ".env"
  ; Name_suffix ".env" (* e.g. prod.env, staging.env *)
  ; Name_equals ".ssh"
    (* [Name_contains] over-blocks names such as [credentials_guide.md];
       for a secret denylist over-blocking is the safe direction, since a
       false negative would expose a real credentials file. *)
  ; Name_contains "credentials"
  ]
;;

(* Case-insensitive matching: a case-insensitive filesystem (APFS, default
   macOS) resolves [.ENV] to [.env] and [PROD.ENV] to [prod.env], so a
   case-sensitive denylist would be bypassable by varying case. Rule literals
   are already lowercase. *)
let component_is_confidential component =
  let lower = String.lowercase_ascii component in
  List.exists
    (function
      | Name_equals s -> String.equal lower s
      | Name_prefix s -> String_util.starts_with_ci ~prefix:s component
      | Name_suffix s -> String.ends_with ~suffix:s lower
      | Name_contains s -> String_util.contains_substring_ci component s)
    confidential_rules
;;

let path_has_confidential_component rel_path =
  rel_path
  |> String.split_on_char '/'
  |> List.concat_map (String.split_on_char '\\')
  |> List.exists component_is_confidential
;;

let tree_noise_dirs =
  [ "node_modules"
  ; "_build"
  ; ".obsidian"
  ; "__pycache__"
  ; ".worktrees"
  ; ".cache"
  ; ".tmp"
  ; "dist"
  ; "build"
  ]
;;

let is_noise_dir name = List.mem name tree_noise_dirs
