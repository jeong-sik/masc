(** Write and Edit for a tree the endpoint owns.

    The host handler ([Keeper_tool_filesystem_runtime]) writes through Eio
    capabilities on a directory it can open; a tree on an OpenSSH host or in
    a guest's work volume is not a directory this host can open. So the
    bytes go where every command of such a keeper already goes: through
    [masc-exec-shim] over the remote lane, as a [sh] payload with the content
    on stdin, at the path {!Keeper_remote_path} translates the keeper's host
    bookkeeping path to.

    What stays the same as the host handler: the path is resolved and jailed
    in the keeper's host namespace first (the same
    [resolve_keeper_confined_write_path]), the same modes, the same patch, the
    same evidence, the same per-path lease (a path under a declared root is
    leased with the machine it is on). A write in the keeper's own tree is
    internal and takes no Gate decision, as on the host; the endpoint, where
    the links are, checks that the name is a place in that tree. A path the
    tree refuses may be under one of the endpoint's declared roots; the caller
    says through [declared_root_writes] which Gate decides it, as the host
    handler decides a write outside the playground. There is no
    publication-recovery journal, because the replace is [mktemp] + [mv] on
    the endpoint's own filesystem.

    Failures are typed by the payload's exit code, which the scripts choose,
    never by reading its stderr. *)

open Keeper_meta_contract
open Keeper_tool_shared_runtime

(* A write is judged on this host by how its path is spelled; for a path under
   an endpoint's declared roots (#38593) that is before the Gate is asked. The
   endpoint's filesystem can disagree, because a symbolic link on the way may
   lead elsewhere. So the script that writes checks, on the endpoint and
   against the directory it writes in, that it is physically under a root: the
   Keeper's own folder, or one of the declared roots. [$t] is the target and
   ["$@"] the roots:
   - the script [cd]s into the deepest existing ancestor and checks where it
     is; each missing directory is then made as [./part] of the checked
     directory, entered, and checked again, so a link swapped in after a
     check cannot make a directory outside the roots; [mkdir -p] makes nothing
     through a link either, and passes when another write made [./part] first;
     [cd -P] enters [./part] from the directory the shell is in, where a
     logical [cd] would look [$PWD/part] up again from [/];
   - the file is named only as [./name] from the last checked directory, so
     every later step acts on the directory the check saw;
   - a captured path carries a marker through [$(...)], which would otherwise
     drop a trailing newline from a name, and the target's directory and
     name are split by parameter expansion, which keeps it;
   - a target that is there and is no plain file is refused: a link, a
     directory, or a named pipe, whose open would wait for a writer. A link in
     the Keeper's own folder is the exception, see [keeper_folder_prelude].
     [mv -T] never moves into a directory that a racing link could put there;
   - the bytes and the mode go to the temporary file by the descriptor that
     holds it ([/proc/self/fd/3]) and not by its name, and only when the kernel
     says the descriptor is the file made here. In /tmp another keeper of the
     account can put a link in the file's place. It is opened for reading,
     because an open for writing would create what such a link names. The
     kernel is asked again right before the rename, so a file that lost its
     name while the bytes were arriving is not reported as written. A name
     taken between that answer and the rename is not seen: a shell renames by
     name, so what took it becomes the target and the write counts as done;
   - before its last look at the target the script takes a lock on the
     directory it is in, by descriptor 6, and holds it to its end. Every write
     of masc on that machine takes the same one, whichever name or server it
     came by, so none of them changes a file between the check of an edit and
     its rename. The kernel frees the lock when the script ends, however that
     ends. A command that is no write of masc takes no lock: what it puts there
     between the check and the rename is lost, because a shell has no rename
     that compares.
   A refusal of the path exits {!declared_root_escape_exit}. No declared root,
   or a directory on the way, that cannot be resolved exits
   {!declared_root_unresolved_exit}. A file here that lost its name to
   something else while the script ran exits {!declared_root_changed_exit}. Each
   names its reason on stderr; any other step that fails exits as its command
   did. The rename is the last step, so after every one of them the target keeps
   what it held, except when a command of the script was killed: that can be the
   rename, after it was done. The new file is taken away again, unless its name
   is no longer its own. An append in place has no rename, so it has an exit of
   its own, {!append_in_place_failed_exit}. *)
let declared_root_escape_exit = 6
let declared_root_unresolved_exit = 7
let declared_root_changed_exit = 8
let append_in_place_failed_exit = 9

(* [sh] exits with 128 and the signal's number for a command that was killed. *)
let killed_command_exit_base = 128

(* The functions the steps below call. [under_root] says whether a place is
   under one of the roots; each prelude defines its own, and [outside] is what
   it says of a place that is not. *)
let step_functions ~outside =
  let escape = string_of_int declared_root_escape_exit in
  let unresolved = string_of_int declared_root_unresolved_exit in
  let changed = string_of_int declared_root_changed_exit in
  [ "refuse() { printf '%s\\n' \"$1\" >&2; exit " ^ escape ^ "; }"
  ; "unresolved() { printf '%s\\n' \"$1\" >&2; exit " ^ unresolved ^ "; }"
  ; "changed() { printf '%s\\n' \"$1\" >&2; exit " ^ changed ^ "; }"
  ; "drop() { code=${1:-$?}; if is_here 3 \"${w#./}\"; then rm -f \"$w\"; fi; exit \"$code\"; }"
  ; "check_here() {"
  ; "  p=$(pwd -P && echo .); p=${p%??}"
  ; "  under_root \"$p\" \"$@\" || refuse \"" ^ outside ^ "\""
  ; "}"
  ; "is_here() {"
  ; "  fd_out=$(readlink \"/proc/self/fd/$1\" && echo .); [ \"${fd_out%??}\" = \"${p%/}/$2\" ]"
  ; "}"
  ; "held() { is_here 3 \"${w#./}\" || changed new_file_replaced; }"
  ; "hold() { command exec 3< \"$w\" || changed new_file_replaced; held; }"
  ]
;;

let enter_target_directory =
  [ "d=${t%/*}; [ -n \"$d\" ] || d=/; b=${t##*/}"
  ; "a=$d; while [ ! -d \"$a\" ]; do a=${a%/*}; [ -n \"$a\" ] || a=/; done"
  ; "cd -P \"$a\" || unresolved directory_unavailable"
  ; "check_here \"$@\""
  ; "rest=${d#\"$a\"}; rest=${rest#/}"
  ; "while [ -n \"$rest\" ]; do"
  ; "  case \"$rest\" in */*) part=${rest%%/*}; rest=${rest#*/};; *) part=$rest; rest=;; esac"
  ; "  case \"$part\" in ''|.|..) refuse invalid_directory_component;; esac"
  ; "  mkdir -p \"./$part\""
  ; "  cd -P \"./$part\""
  ; "  check_here \"$@\""
  ; "done"
  ; "exec 6< ."
  ]
;;

let refuse_a_link = [ "if [ -L \"./$b\" ]; then refuse target_is_symbolic_link; fi" ]

let refuse_what_is_no_file =
  [ "if [ -d \"./$b\" ]; then refuse target_is_directory; fi"
  ; "if [ -e \"./$b\" ] && [ ! -f \"./$b\" ]; then refuse target_is_not_a_regular_file; fi"
  ]
;;

(* [$1] the target, then the declared roots. They are resolved when the write
   runs. A root that is itself a link is followed, because the operator declared
   it. A root below /tmp is not: anyone there can put a link in the folder's
   place, so it counts only while it is the folder of that name in /tmp. A
   target that is a link is refused: the Gate was shown the name, not the file
   it leads to. *)
let declared_root_prelude =
  let tmp = Exec_ssh_protocol.effect_shared_tmp in
  String.concat "\n"
    ([ "set -e"
     ; "t=$1; shift"
     ; "phys() { phys_out=$(cd \"$1\" 2>/dev/null && pwd -P && echo .) || return 1; phys_out=${phys_out%??}; }"
     ; "under_root() {"
     ; "  q=$1; shift"
     ; "  for r in \"$@\"; do"
     ; "    phys \"$r\" || continue; at=${phys_out%/}"
     ; "    case \"$r\" in " ^ tmp ^ "/*) phys " ^ tmp
       ^ "; [ \"$at\" = \"${phys_out%/}${r#" ^ tmp ^ "}\" ] || continue;; esac"
     ; "    case \"$q/\" in \"$at\"/*) return 0;; esac"
     ; "  done"
     ; "  return 1"
     ; "}"
     ]
     @ step_functions ~outside:"resolves_outside_declared_roots"
     @ [ "any=0; for r in \"$@\"; do if phys \"$r\"; then any=1; fi; done"
       ; "[ \"$any\" = 1 ] || unresolved declared_root_unavailable"
       ]
     @ enter_target_directory
     @ refuse_a_link
     @ refuse_what_is_no_file)
;;

(* [$1] the Keeper's folder, [$2] the target. The folder is compared as it is
   configured, as for Read ([Keeper_sandbox_read_backend]): the endpoint's
   set-up makes it a real directory, and one that leads elsewhere admits
   nothing. A link at the target means what it means to the host handler:
   Overwrite replaces the link, whatever it leads to, and [follow_link] writes
   the file it leads to, which has to be in the folder too. *)
let keeper_folder_prelude ~follow_link =
  let follow, refuse_at_the_name =
    if follow_link
    then
      ( [ "if [ -L \"$t\" ]; then"
        ; "  t=$(readlink -f \"$t\" && echo .) || unresolved target_link_unavailable; t=${t%??}"
        ; "fi"
        ]
      , refuse_a_link @ refuse_what_is_no_file )
    else [], ("if [ ! -L \"./$b\" ]; then" :: refuse_what_is_no_file) @ [ "fi" ]
  in
  String.concat "\n"
    ([ "set -e"
     ; "t=$2; set -- \"$1\""
     ; "under_root() { case \"$1/\" in \"${2%/}\"/*) return 0;; *) return 1;; esac; }"
     ]
     @ step_functions ~outside:"resolves_outside_keeper_folder: $p"
     @ follow
     @ enter_target_directory
     @ refuse_at_the_name)
;;

(* The temporary file is made beside the target so [mv] is a rename on one
   filesystem; a replaced file keeps its mode, and a new one, or one put in
   place of a link, gets 0644 regardless of umask. A payload killed between
   [mktemp] and [mv] leaves [.masc-write.*] beside the target; it is named so
   a person can tell whose it is. The bytes are all there before the lock is
   asked for, so a slow connection keeps no other write waiting. [check] is the
   last look at the target before the rename. *)
let replace_target ~check =
  "\nw=$(mktemp ./.masc-write.XXXXXX); hold; cat > /proc/self/fd/3 || drop; flock 6 || drop; \
   if [ -e \"./$b\" ] && [ ! -L \"./$b\" ]; then m=$(stat -L -c %a \"./$b\") || drop; \
   else m=0644; fi; \
   chmod \"$m\" /proc/self/fd/3 || drop; "
  ^ check
  ^ "held; mv -f -T \"$w\" \"./$b\" || drop"
;;

(* Append never opens the target by name for writing: [>>] would follow a
   link put at [./name] after the prelude's check, and would write into an
   inode that a hard link shares with a file outside the roots. It opens the
   target for reading and goes on only when the kernel says the descriptor is
   the file of that name here. It has the lock before that, so no edit puts
   another file in the place of the one the text goes to. *)
let open_target =
  "\nflock 6; m=0644; exec 4< /dev/null; \
   if [ -e \"./$b\" ]; then exec 4< \"./$b\"; \
   if ! is_here 4 \"$b\"; then \
   [ ! -L \"./$b\" ] || refuse target_is_symbolic_link; changed target_replaced; fi; \
   m=$(stat -L -c %a /proc/self/fd/4); fi"
;;

(* The bytes of the opened target and then the tail go to the temporary file by
   its descriptor, and [mv -T] renames it over the name, as Overwrite does. The
   appended file is a new inode with the old mode; a writer holding the old file
   open keeps writing to the old inode. *)
let append_to_a_copy =
  "\nw=$(mktemp ./.masc-write.XXXXXX); hold; \
   { cat <&4 && cat; } > /proc/self/fd/3 || drop; \
   chmod \"$m\" /proc/self/fd/3 || drop; held; mv -f -T \"$w\" \"./$b\" || drop"
;;

(* In the Keeper's folder Append stays in place, as on the host: a process that
   has the file open goes on writing to it. The descriptor that was judged is
   opened again for appending, so the text goes to that very file. A file with a
   second hard link is appended to as under a declared root: the other name may
   be outside the folder, and no Gate was asked about that file. So is one that
   is not there yet, for which the descriptor holds [/dev/null].

   The count says how many names a file has, and not which. The name here can go
   away before the count, and a single name is then the one outside. So the
   kernel is asked for the name again after the count, and a file that lost it
   gets no text. *)
let append_in_place =
  "\nif [ -f /proc/self/fd/4 ]; then n=$(stat -L -c %h /proc/self/fd/4); \
   is_here 4 \"$b\" || changed target_replaced; \
   if [ \"$n\" = 1 ]; then exec 5>> /proc/self/fd/4; cat >&5 || exit "
  ^ string_of_int append_in_place_failed_exit
  ^ "; exit 0; fi; fi"
;;

(* A patch writes back a whole file made from the bytes this host received, so
   the endpoint replaces the file only while it holds those bytes. The name is
   opened a second time here: since the read, another write may have put other
   bytes or another file there, or a command may have deleted it. The read's
   exit code does not say that all of its bytes arrived, only that [cat] ended
   there; a read that lost its end fails this check too. *)
let patch_source_changed_exit = 4

let patch_source_check ~source =
  Printf.sprintf
    "[ -e \"./$b\" ] || drop %d; s=$(sha256sum < \"./$b\") || drop; \
     [ \"${s%%%% *}\" = %s ] || drop %d; "
    patch_source_changed_exit (Agent_core_sha256.to_hex source) patch_source_changed_exit
;;

let script_name = "masc-remote-write"

type content_mode =
  | Replace_whole
  | Replace_source of { source : Agent_core_sha256.t }
  | Append_tail

let write_argv ~mode ~root ~remote_path =
  let script =
    match mode with
    | Replace_whole -> keeper_folder_prelude ~follow_link:false ^ replace_target ~check:""
    | Replace_source { source } ->
      keeper_folder_prelude ~follow_link:true
      ^ replace_target ~check:(patch_source_check ~source)
    | Append_tail ->
      keeper_folder_prelude ~follow_link:true ^ open_target ^ append_in_place ^ append_to_a_copy
  in
  [ "sh"; "-c"; script; script_name; root; remote_path ]
;;

let declared_root_write_argv ~mode ~endpoint_path ~roots =
  let script =
    match mode with
    | Replace_whole -> declared_root_prelude ^ replace_target ~check:""
    | Replace_source { source } ->
      declared_root_prelude ^ replace_target ~check:(patch_source_check ~source)
    | Append_tail -> declared_root_prelude ^ open_target ^ append_to_a_copy
  in
  [ "sh"; "-c"; script; script_name; endpoint_path ] @ roots
;;

let timeout_sec () = Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Io ()

(* The jail root is the keeper's own playground; a confined path under any
   other root cannot be represented on the endpoint. The host handler sends
   such a path to the Gate; here it is refused, because the remote lane has
   no target for it. *)
let confined_is_keeper_playground ~(config : Workspace.config) ~(meta : keeper_meta) confined =
  let normalized path = Keeper_alerting_path.normalize_path_for_check_stripped path in
  String.equal
    (normalized (Keeper_alerting_path.confined_root confined))
    (normalized (Keeper_sandbox.host_root_abs_of_meta ~config meta))
;;

(* Each command names its capture. [Text_capture] is a preview: it drops the
   middle of a long output, and a patch source is written back as the file. *)
let run ~stdout_mode ~endpoint ~cwd ~argv ~stdin =
  let runner =
    Keeper_sandbox_remote.runner ~stdout_mode ~timeout_sec:(timeout_sec ()) endpoint
  in
  runner ~on_stdout_chunk:None ~on_stderr_chunk:None ~stdin_content:(Some stdin)
    ~argv ~env:[||] ~cwd:(Some cwd)
;;

(* What a caller is told when the script ran and failed. The path being refused
   is the caller's to correct; everything else is the state of that machine, and
   stderr names it. [declared_roots] is [None] for the Keeper's own folder. *)
let write_failure ~endpoint ~target ~declared_roots ~code stderr =
  let name = Keeper_sandbox_remote.name endpoint in
  let reason = String.trim (Exec_policy.truncate_for_log stderr) in
  if code = declared_root_escape_exit
  then
    ( Tool_result.Policy_rejection
    , match declared_roots with
      | Some roots ->
        Printf.sprintf
          "path_outside_declared_root: on endpoint %s, %s was refused (%s). The target has to be \
           a plain file or a new name, in a folder that really is inside %s. No file was written"
          name target reason (String.concat " or " roots)
      | None ->
        Printf.sprintf
          "write_target_refused: on endpoint %s, %s was refused (%s). A write without approval \
           stays in the Keeper's folder there. Nothing was written"
          name target reason )
  else if code = declared_root_changed_exit
  then
    ( Tool_result.Dependency_unavailable
    , Printf.sprintf
        "changed_while_writing: on endpoint %s, something else took the name of a file this \
         write to %s was using (%s). No file was written. The path is right, and the same call \
         can be made again"
        name target reason )
  else (
    match declared_roots with
    | Some _ ->
      ( Tool_result.Dependency_unavailable
      , Printf.sprintf
          "declared_root_write_failed: on endpoint %s, %s could not be written (exit %d: %s). \
           No file was written"
          name target code reason )
    | None ->
      ( Tool_result.Runtime_failure
      , Printf.sprintf
          "remote_write_failed: on endpoint %s, %s could not be written (exit %d: %s). No file \
           was written"
          name target code reason ))
;;

let success_payload ~target ~(meta : keeper_meta) ~named fields : Yojson.Safe.t =
  `Assoc
      ([ "ok", `Bool true; "path", `String target ]
       @ fields
       @ [ "via", `String (Keeper_types_profile_sandbox.sandbox_profile_to_string meta.sandbox_profile) ]
       @ Keeper_tool_call_endpoint.named_result_fields named)
;;

type authorize_declared_root =
  endpoint:Exec_ssh_endpoint.t
  -> requested_target:string
  -> mode:Keeper_tool_write_mode.t
  -> content_source:Keeper_write_content.t
  -> content:string
  -> patch:Keeper_tool_patch.operation option
  -> (Keeper_gate.decision, unit) result

type declared_root_writes =
  | Authorize_declared_roots of authorize_declared_root
  | Replay_declared_root of
      { endpoint_matches : Exec_ssh_endpoint.t -> bool
      ; patch_source_matches :
          endpoint:Exec_ssh_endpoint.t
          -> requested_target:string
          -> patch:Keeper_tool_patch.operation
          -> bool
      ; authorize : authorize_declared_root
      }

(* Where a remote write lands. A name in the keeper's tree is internal and
   needs no decision; an endpoint path under a declared root is outside the
   tree, so the caller's Gate decides it the way it decides a host write
   outside the playground. *)
type remote_target =
  | Keeper_tree_target of
      { target : string
      ; remote_path : string
      ; root : string
      ; confined : Keeper_alerting_path.confined_path
      }
  | Declared_root_target of
      { endpoint_path : string
      ; admitting_root : string
      ; endpoint_config : Exec_ssh_endpoint.t
      ; authorize : authorize_declared_root
      }

let approval_input_drifted ~target =
  Keeper_tool_execution.failure ~class_:Tool_result.Policy_rejection
    ~effect_disposition:Tool_result.Proven_pre_effect
    (error_json ~fields:[ "path", `String target; "code", `String "approval_input_drifted" ]
       "The current write no longer matches the approved endpoint effect.")
;;

let withdrawn ~path =
  Keeper_tool_execution.failure ~class_:Tool_result.Dependency_unavailable
    ~effect_disposition:Tool_result.Proven_pre_effect
    (error_json ~fields:[ "path", `String path ]
       (Keeper_tool_filesystem_guidance.text
          Keeper_tool_filesystem_guidance.Withdrawn_before_write))
;;

let or_withdrawn ~target = function
  | Some execution -> execution
  | None -> withdrawn ~path:target
;;

let handle_content_with_endpoint
      ~declared_root_writes
      ~content_source
      ~content
      ~named
      ~(endpoint : Keeper_sandbox_remote.t)
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ~(args : Yojson.Safe.t)
  =
  let content () = match content with Some bytes -> bytes | None -> invalid_arg "Patch has no replacement content" in
  let path = Safe_ops.json_string ~default:"" "path" args in
  let failure ~class_ ?effect_disposition ~target message =
    Keeper_tool_execution.failure ~class_ ?effect_disposition
      (error_json ~fields:[ "path", `String target ] message)
  in
  (* A failure that follows a command run on the endpoint names that endpoint,
     as a result does. A refusal before anything ran keeps its old shape. *)
  let ran_failure ~class_ ?effect_disposition ~target message =
    Keeper_tool_execution.failure ~class_ ?effect_disposition
      (error_json
         ~fields:([ "path", `String target ] @ Keeper_tool_call_endpoint.named_result_fields named)
         message)
  in
  if String.trim path = ""
  then
    Keeper_tool_execution.failure
      ~class_:Tool_result.Policy_rejection
      (error_json "path is required. Good: path='lib/foo.ml'. Bad: path=''.")
  else
    match Keeper_tool_write_mode.of_args args with
    | Error mode_raw ->
      Keeper_tool_execution.failure
        ~class_:Tool_result.Policy_rejection
        (error_json (Keeper_tool_write_mode.rejection_message mode_raw))
    | Ok mode ->
      let confined_endpoint =
        match mode with
        | Keeper_tool_write_mode.Overwrite -> Keeper_alerting_path.Lexical_entry
        | Append | Patch -> Keeper_alerting_path.Follow_referent
      in
      let keeper_tree =
        let projected_path = Keeper_workspace_namespace.project_input
          ~remote_workspace_root:(Keeper_sandbox_remote.workspace_root endpoint)
          ~config ~meta path in
        match
          resolve_keeper_confined_write_path ~config ~meta ~endpoint:confined_endpoint ~raw_path:projected_path
        with
        | Error (refusal : Keeper_alerting_path.path_refusal) ->
          Error
            (Keeper_tool_execution.failure
               ~class_:refusal.failure_class
               (error_json refusal.message))
        | Ok confined ->
          let target = Keeper_alerting_path.confined_host_path confined in
          if not (confined_is_keeper_playground ~config ~meta confined)
          then
            Error
              (failure ~class_:Tool_result.Policy_rejection ~target
                 (Printf.sprintf
                    "remote lane writes stay inside the keeper playground; %s resolves under %s"
                    target
                    (Keeper_alerting_path.confined_root confined)))
          else
            (match Keeper_sandbox_remote_lane.path_lane meta with
             | Error message ->
               Error (failure ~class_:Tool_result.Dependency_unavailable ~target message)
             | Ok lane ->
               (match
                  Keeper_remote_path.host_to_remote
                    ~lane
                    ~base_path:config.base_path
                    ~remote_workspace_root:(Keeper_sandbox_remote.workspace_root endpoint)
                    ~keeper:meta.name
                    target
                with
                | Error refusal ->
                  Error
                    (failure ~class_:Tool_result.Policy_rejection ~target
                       (Keeper_remote_path.jail_refusal_to_string refusal))
                | Ok remote_path ->
                  let root =
                    Keeper_remote_path.normalize_remote
                      (Keeper_sandbox_remote.workspace_root endpoint)
                  in
                  Ok (Keeper_tree_target { target; remote_path; root; confined })))
      in
      (* Only what the keeper's own tree refused may be a path under the
         endpoint's declared roots (#38593), as for Read: a name the tree
         accepts keeps meaning the keeper's own file. *)
      let resolved =
        match keeper_tree, declared_root_writes with
        | (Ok _ as tree_target), (Authorize_declared_roots _ | Replay_declared_root _) ->
          tree_target
        | (Error _ as refused),
          (Authorize_declared_roots authorize | Replay_declared_root { authorize; _ }) ->
          (* The endpoint this write runs on is the one whose roots decide it
             and whose configuration the Gate is shown, so the decision cannot
             name one host while the bytes go to another. *)
          (match Keeper_sandbox_remote.transport endpoint with
           | Keeper_sandbox_remote.Openssh { endpoint = endpoint_config; _ } ->
             (match Keeper_sandbox_remote_lane.declared_match_of_endpoint endpoint_config path with
              | Some { Exec_policy_paths.path = endpoint_path; root = admitting_root } ->
                Ok (Declared_root_target { endpoint_path; admitting_root; endpoint_config; authorize })
              | None -> refused)
           | Keeper_sandbox_remote.Microvm _ | Keeper_sandbox_remote.Docker_exec _ ->
             refused)
      in
      (match resolved, declared_root_writes with
       | Error refused, (Authorize_declared_roots _ | Replay_declared_root _) ->
         refused
       | Ok (Keeper_tree_target { target; _ }), Replay_declared_root _ ->
         approval_input_drifted ~target
       | Ok (Keeper_tree_target _ as remote_target), Authorize_declared_roots _
       | Ok (Declared_root_target _ as remote_target),
         (Authorize_declared_roots _ | Replay_declared_root _) ->
         let target, remote_path =
           match remote_target with
           | Keeper_tree_target { target; remote_path; _ } -> target, remote_path
           | Declared_root_target { endpoint_path; _ } -> endpoint_path, endpoint_path
         in
         (* The Keeper on an endpoint lane is told the name its own
            commands use for the file. *)
         let response_target =
           match Keeper_sandbox_remote.transport endpoint with
           | Keeper_sandbox_remote.Openssh _ | Keeper_sandbox_remote.Microvm _ -> remote_path
           | Keeper_sandbox_remote.Docker_exec _ -> target
         in
         let keeper_root = Keeper_sandbox.host_root_abs_of_meta ~config meta in
         (* A declared endpoint root lies outside the Keeper's tree, and an
            endpoint the call named holds its own copy of that tree, so
            neither write names a file in the Keeper workspace. *)
         let with_file_target evidence execution =
           match remote_target, named with
           | Keeper_tree_target { confined; _ }, None ->
             Keeper_tool_execution.with_file_target
               (Keeper_file_target.changed confined evidence)
               execution
           | Keeper_tree_target _, Some (_ : string)
           | Declared_root_target _, (Some _ | None) -> execution
         in
         (* [extra_fields] carries the patch operation fields the Edit output
            schema advertises — the endpoint lane emits them from the same
            apply_patch application the evidence comes from, so an
            [/occurrences] reference is answered on both lanes, not only on the
            host one. *)
         let write ~content_mode ~mode_label ~body ~extra_fields ~evidence ~patch
               ~while_unchanged
           =
           let run_write () =
             let argv, declared_roots =
               match remote_target with
               | Keeper_tree_target { root; _ } ->
                 write_argv ~mode:content_mode ~root ~remote_path, None
               | Declared_root_target { admitting_root; endpoint_config; _ } ->
                 (* A link may lead the write from one root the operator
                    declared to another. Anyone on that machine can leave a
                    link in /tmp, so a write approved for a declared root in
                    /tmp ends in that root alone. *)
                 let roots =
                   if Keeper_sandbox_remote_lane.in_shared_tmp admitting_root
                   then [ admitting_root ]
                   else endpoint_config.Exec_ssh_endpoint.allowed_paths
                 in
                 ( declared_root_write_argv ~mode:content_mode ~endpoint_path:remote_path ~roots
                 , Some roots )
             in
             let outcome =
               run ~stdout_mode:Keeper_sandbox_remote.Text_capture ~endpoint
                 ~cwd:keeper_root ~argv ~stdin:body
             in
             match outcome, declared_roots with
             | Masc_exec.Sandbox_target.Ran { status = Unix.WEXITED code; _ }, (None | Some _)
               when code = patch_source_changed_exit ->
               ran_failure ~class_:Tool_result.Workflow_rejection
                 ~effect_disposition:Tool_result.Proven_pre_effect ~target
                 (Printf.sprintf
                    "patch_source_changed: on endpoint %s, %s does not hold the text this edit \
                     read. %s"
                    (Keeper_sandbox_remote.name endpoint)
                    target
                    (Keeper_tool_filesystem_guidance.patch_source_changed_text ()))
             | Masc_exec.Sandbox_target.Ran { status = Unix.WEXITED code; stderr; _ }, None
               when code = append_in_place_failed_exit ->
               (* Nothing is known of the effect: the text goes straight into
                  the file, so the end of it may be missing there. *)
               ran_failure ~class_:Tool_result.Runtime_failure ~target
                 (Printf.sprintf
                    "append_unfinished: on endpoint %s, the text could not be added to %s as a \
                     whole (%s). The file may hold the first part of it. Read its end before \
                     the same call is made again"
                    (Keeper_sandbox_remote.name endpoint)
                    response_target
                    (String.trim (Exec_policy.truncate_for_log stderr)))
             | Masc_exec.Sandbox_target.Ran { status = Unix.WEXITED code; stderr; _ }, (None | Some _)
               when code <> 0 && code <= killed_command_exit_base ->
               (* The script ran to its own end without the rename, which is
                  its last step. A write that ends here is not one whose outcome
                  nobody knows, and the type says so. A killed script, a killed
                  command of it and a lost connection prove nothing. *)
               let class_, message =
                 write_failure ~endpoint ~target:response_target ~declared_roots ~code stderr
               in
               ran_failure ~class_ ~effect_disposition:Tool_result.Proven_pre_effect ~target
                 message
             | ( Masc_exec.Sandbox_target.Ran
                   { status = Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _; _ }
               | Masc_exec.Sandbox_target.Transport_failed _ ), (None | Some _) ->
               (match Masc_exec.Sandbox_target.status_tuple outcome with
                | Unix.WEXITED 0, _stdout, _stderr ->
                  Log.Keeper.info
                    "WRITE_AUDIT: keeper=%s fs_edit path=%s mode=%s bytes=%d via=remote endpoint=%s"
                    meta.name target mode_label (String.length body)
                    (Keeper_sandbox_remote.name endpoint);
                  let execution =
                    Keeper_tool_execution.success_data
                      (success_payload ~target:response_target ~meta ~named
                         ([ "mode", `String mode_label
                          ; "bytes_written", `Int (String.length body)
                          ]
                          @ extra_fields))
                  in
                  let execution = with_file_target evidence execution in
                  (match evidence with
                   | Some evidence ->
                     Keeper_tool_execution.with_file_change_evidence evidence execution
                   | None -> execution)
                | ((Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) as status), _stdout, stderr
                  ->
                  ran_failure ~class_:Tool_result.Runtime_failure ~target
                    (Printf.sprintf
                       "remote write failed (%s) on endpoint %s: %s"
                       (Process_exit_text.short status)
                       (Keeper_sandbox_remote.name endpoint)
                       (Exec_policy.truncate_for_log stderr)))
           in
           match remote_target with
           | Keeper_tree_target _ -> run_write ()
           | Declared_root_target { authorize; endpoint_config; _ } ->
             (match
                authorize
                  ~endpoint:endpoint_config
                  ~requested_target:target
                  ~mode
                  ~content_source
                  ~content:body
                  ~patch
              with
              | Error () -> approval_input_drifted ~target
              | Ok (Keeper_gate.Allow authorization) ->
                (* As on the host: an edit is written only while the file still
                   holds what the edit was made from. *)
                while_unchanged run_write
                |> Keeper_tool_execution.with_gate_authorization authorization
              | Ok (Keeper_gate.Deferred { operation; approval_id; reason; audit_receipts }) ->
                Keeper_gate_deferred_payload.create
                  ~operation
                  ~approval_id
                  ~reason
                  ~audit_receipts
                  ~context:(`Assoc [ "path", `String target ])
                  ()
                |> Keeper_gate_deferred_payload.to_execution
              | Ok (Keeper_gate.Refused refusal) ->
                Keeper_tool_execution.failure
                  ~class_:(Keeper_gate_refusal.failure_class refusal)
                  ~effect_disposition:Tool_result.Proven_pre_effect
                  (error_json
                     ~fields:(("path", `String target) :: Keeper_gate_refusal.fields refusal)
                     (Keeper_gate_refusal.message refusal))
              | Ok (Keeper_gate.Unavailable reason) ->
                Keeper_tool_execution.failure
                  ~class_:Tool_result.Dependency_unavailable
                  ~effect_disposition:Tool_result.Proven_pre_effect
                  (error_json
                     ~fields:
                       [ "path", `String target
                       ; "error", `String "gate_unavailable"
                       ; "gate_reason", `String (Keeper_gate.unavailable_reason_to_string reason)
                       ]
                     (Keeper_tool_filesystem_guidance.text
                        Keeper_tool_filesystem_guidance.Gate_record_unavailable)))
         in
         let resource =
           match remote_target with
           | Keeper_tree_target _ -> Keeper_external_resource_lease.File_path target
           | Declared_root_target { endpoint_config = { Exec_ssh_endpoint.host; port; _ }; _ } ->
             Keeper_external_resource_lease.Endpoint_path { host; port; path = target }
         in
         or_withdrawn ~target
         @@ Keeper_external_resource_lease.with_lease resource
           (fun () ->
             match mode, Keeper_tool_patch.operation_of_args args with
             | Overwrite, (Some _ | None) ->
               write ~content_mode:Replace_whole ~mode_label:"overwrite" ~body:(content ())
                 ~extra_fields:[]
                 ~evidence:(Some (Keeper_file_change_evidence.written (content ())))
                 ~patch:None ~while_unchanged:(fun write -> write ())
             | Append, (Some _ | None) ->
               write ~content_mode:Append_tail ~mode_label:"append" ~body:(content ())
                 ~extra_fields:[] ~evidence:None ~patch:None
                 ~while_unchanged:(fun write -> write ())
             | Patch, None ->
               Keeper_tool_execution.failure
                 ~class_:Tool_result.Policy_rejection
                 ~effect_disposition:Tool_result.Proven_pre_effect
                 (error_json
                    (Keeper_tool_filesystem_guidance.patch_requires_old_string_text ()))
             | Patch, Some patch ->
               let source_matches =
                 match declared_root_writes, remote_target with
                 | Replay_declared_root { patch_source_matches; _ },
                   Declared_root_target { endpoint_config; _ } ->
                   patch_source_matches ~endpoint:endpoint_config ~requested_target:target ~patch
                 | Replay_declared_root _, Keeper_tree_target _ -> false
                 | Authorize_declared_roots _,
                   (Keeper_tree_target _ | Declared_root_target _) -> true
               in
               if not source_matches then approval_input_drifted ~target
               else
                 let root =
                   match remote_target with
                   | Keeper_tree_target { root; _ } -> root
                   | Declared_root_target { admitting_root; _ } -> admitting_root
                 in
                 let argv =
                   Keeper_sandbox_read_backend.confined_read_argv
                     ~confined:{ path = remote_path; root } Whole_file
                 in
                 let failure =
                   ran_failure ~target ~effect_disposition:Tool_result.Proven_pre_effect
                 in
                 let read_failure status stderr =
                   failure ~class_:Tool_result.Runtime_failure
                     (Printf.sprintf "remote read of the patch source failed (%s) on endpoint %s: %s"
                        (Process_exit_text.short status) (Keeper_sandbox_remote.name endpoint)
                        (Exec_policy.truncate_for_log stderr))
                 in
                 (* Before the edit is made, and again before it is written. *)
                 let read_source () =
                   let status, text, stderr =
                     Masc_exec.Sandbox_target.status_tuple
                       (run ~stdout_mode:Keeper_sandbox_remote.Binary_bytes ~endpoint
                          ~cwd:keeper_root ~argv ~stdin:"")
                   in
                   match status with
                   | Unix.WEXITED 0 -> Ok text
                   | Unix.WEXITED code ->
                     let module Read = Keeper_sandbox_read_backend in
                     Error
                       (match Read.confined_open_refusal_of_exit code with
                        | Some (Read.Path_missing | Read.Not_a_regular_file) ->
                          failure ~class_:Tool_result.Workflow_rejection
                            (Keeper_tool_filesystem_guidance.patch_target_missing_text ())
                        | Some (Read.Outside_root | Read.Root_moved as reason) ->
                          failure ~class_:Tool_result.Policy_rejection
                            (Read.read_error_of_refusal
                               ~profile_label:
                                 (Keeper_types_profile_sandbox.sandbox_profile_to_string
                                    meta.sandbox_profile)
                               ~visible_path:response_target reason
                             |> Read.read_error_to_string)
                        | Some (Read.Open_failed | Read.Opened_file_unresolved) | None ->
                          read_failure status stderr)
                   | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> Error (read_failure status stderr)
                 in
                 (match read_source () with
                  | Error unread -> unread
                  | Ok current ->
                    let while_unchanged write =
                      match read_source () with
                      | Ok now when String.equal now current ->
                        (* The client can take its call back during this read. *)
                        or_withdrawn ~target (Runtime_tool_withdrawal.start write)
                      | Ok (_ : string) ->
                        failure ~class_:Tool_result.Workflow_rejection
                          (Keeper_tool_filesystem_guidance.patch_source_changed_text ())
                      | Error unread -> unread
                    in
                    (match
                       Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
                         Keeper_tool_patch.apply patch current
                         |> Result.map (fun application ->
                           application, Agent_core_sha256.digest_string current))
                     with
                     | Error message ->
                       failure ~class_:Tool_result.Workflow_rejection message
                     | Ok (application, (_ : Agent_core_sha256.t))
                       when String.equal current application.updated ->
                       Keeper_tool_execution.success_data
                         (success_payload ~target:response_target ~meta ~named
                            ([ "mode", `String "patch"; "changed", `Bool false
                             ; "occurrences", `Int application.occurrence_count
                             ; "bytes_written", `Int 0 ]
                             @ Keeper_tool_patch.result_fields patch))
                       |> with_file_target None
                     | Ok (application, source) ->
                       write
                         ~content_mode:(Replace_source { source })
                         ~mode_label:"patch"
                         ~body:application.updated
                         ~extra_fields:
                           ([ "changed", `Bool true
                            ; "occurrences", `Int application.occurrence_count
                            ]
                            @ Keeper_tool_patch.result_fields patch)
                         ~evidence:(Some (Keeper_tool_patch.file_change_evidence application))
                         ~patch:(Some patch) ~while_unchanged))))
;;

let handle_with_endpoint ~declared_root_writes ~named ~endpoint ~config ~meta ~args =
  match Keeper_write_content.of_args args with
  | Error error -> Keeper_write_content.failure error
  | Ok source ->
    (match Keeper_write_content.bytes ~config source with
     | Error error -> Keeper_write_content.failure error
     | Ok content ->
       handle_content_with_endpoint ~declared_root_writes ~content_source:source ~content
         ~named ~endpoint ~config ~meta ~args)
;;

let handle ~declared_root_writes ~turn_sandbox_factory ~(config : Workspace.config) ~(meta : keeper_meta) ~args =
  let approved_endpoint_matches =
    match declared_root_writes with
    | Replay_declared_root { endpoint_matches; _ } -> Some endpoint_matches
    | Authorize_declared_roots _ -> None
  in
  match Keeper_tool_call_endpoint.write_route ?turn_sandbox_factory ?approved_endpoint_matches
          ~config ~meta ~args () with
  | Error { Keeper_tool_call_endpoint.class_; detail } ->
    Keeper_tool_execution.failure
      ~class_
      ~effect_disposition:Tool_result.Proven_pre_effect
      (error_json ~fields:[ "path", `String (Safe_ops.json_string ~default:"" "path" args) ] detail)
  | Ok { Keeper_tool_call_endpoint.endpoint; named } ->
    handle_with_endpoint ~declared_root_writes ~named ~endpoint ~config ~meta ~args
;;
