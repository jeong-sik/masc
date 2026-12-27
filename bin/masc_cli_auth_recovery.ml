(* See the interface. *)

module C = Authz_external_store.Change
module Files = Authz_recovery_files
module I = Authz_install_record
module R = Authz_record
module Read = Authz_boot_mode_read
module Recovery = Authz_recovery

open Result.Syntax

let survey ~base_path =
  Files.survey ~base_path ~config_dir:(Env_config_core.masc_config_dir_opt ())
;;

let ended ~command = function
  | Ok code -> code
  | Error reason ->
    Printf.eprintf "masc auth %s: %s\n" command reason;
    1
;;

let print = List.iter print_endline

(* ---- words ---- *)

let invocation ~base_path command options =
  "  "
  ^ String.concat
      " "
      ([ "masc"; "auth"; command; "--base-path"; Filename.quote base_path ] @ options)
;;

let indented = List.map (fun line -> "  " ^ line)
let counted count ~one ~many = Printf.sprintf "%d %s" count (if count = 1 then one else many)
let path_of (store : I.Store_path.t) = (store :> string)
let head_of (recovery : Recovery.t) = R.Hash.to_hex (R.head_hash recovery.head)

(* The names stand in one column and what they name in another. *)
let name_width = 19

let named name lines =
  List.mapi
    (fun index line ->
      Printf.sprintf "%-*s%s" name_width (if index = 0 then name else "") line)
    lines
;;

(* ---- what the files hold ---- *)

let log_lines (found : Files.t) =
  match found.log with
  | Error detail -> [ detail ]
  | Ok (recovery, tail) ->
    let held =
      match recovery.Recovery.state.Authz_state.latest_at_ms with
      | None -> [ "no record" ]
      | Some at_ms ->
        [ Printf.sprintf
            "%s, the last at %s"
            (counted (R.next_seq recovery.head - 1) ~one:"record" ~many:"records")
            (Time_codec.rfc3339_of_unix (float_of_int at_ms /. 1000.))
        ; "ends at " ^ head_of recovery
        ]
    in
    let torn =
      match tail with
      | Authz_log.Complete -> []
      | Authz_log.Cut { kept_bytes = _; discarded_bytes = _ } ->
        [ "one more line never ended; the next start cuts it" ]
    in
    (found.log_path :: held) @ torn
;;

let people (state : Authz_state.t) =
  Authz_principal_state.bindings state.principals
  |> List.map fst
  |> List.filter (Authz_state.acts state)
  |> List.partition (Authz_state.acts_as_admin state)
;;

let people_lines (found : Files.t) =
  match found.log with
  | Error (_ : string) -> []
  | Ok (recovery, (_ : Authz_log.tail)) ->
    (match recovery.Recovery.state.Authz_state.latest_at_ms with
     | None -> []
     | Some (_ : int) ->
       let admins, others = people recovery.state in
       [ Printf.sprintf
           "%s and %s"
           (counted (List.length admins) ~one:"Admin" ~many:"Admins")
           (counted (List.length others) ~one:"other person" ~many:"other people")
       ])
;;

let record_lines (found : Files.t) =
  match found.named with
  | Ok (Some (_ : I.Store_path.t)) -> [ I.file_path found.record ]
  | Ok None -> [ "none for this path" ]
  | Error detail -> [ detail ]
;;

let store_lines (found : Files.t) =
  match found.named with
  | Ok (Some store) ->
    let path = path_of store in
    if Sys.file_exists path then [ path ] else [ path; "is not there" ]
  | Ok None -> [ "none" ]
  | Error (_ : string) -> [ "not known" ]
;;

let facts ~base_path found =
  List.concat
    [ named "Workspace" [ base_path ]
    ; named "Authorization log" (log_lines found)
    ; named "People who can act" (people_lines found)
    ; named "Install record" (record_lines found)
    ; named "External store" (store_lines found)
    ]
;;

(* ---- why no server starts, and what to do ---- *)

(* A wrong mode or owner stops a read too, and nothing else is wrong then. *)
let correct_first = "If you can correct that, do it and ask again."

let why_they_disagree (found : Files.t) =
  match found.named with
  | Error (_ : string) ->
    "The install record does not say which external store belongs to the log."
  | Ok None ->
    "No install record names an external store for this path, as after a move or a copy."
  | Ok (Some store) ->
    if Sys.file_exists (path_of store)
    then "The log and the external store do not agree."
    else "The external store of this log is not there."
;;

let difference ((store : Recovery.store), verdict) =
  let path = path_of store.path in
  match verdict with
  | Recovery.Agrees -> [ path ^ " agrees with the log." ]
  | Recovery.Disagrees { lost = []; unanswered = 0; reasons = first, rest } ->
    (path ^ " does not agree with the log:")
    :: indented (List.map Authz_high_water.reason_to_string (first :: rest))
  | Recovery.Disagrees { lost; unanswered; reasons = first, rest } ->
    let changes count = counted count ~one:"change" ~many:"changes" in
    let went_back =
      match lost with
      | _ :: _ ->
        [ Printf.sprintf
            "%s answered %s that the log does not hold, so the log went back."
            path
            (changes (List.length lost))
        ]
      | [] ->
        (* The counts do not show that the store saw a longer log. Its reasons
           do, and they are why the owner is asked. *)
        (match List.filter Recovery.saw_a_longer_log (first :: rest) with
         | [] -> []
         | _ :: _ as reasons ->
           (path ^ " saw a longer log than this one:")
           :: indented (List.map Authz_high_water.reason_to_string reasons))
    in
    went_back
    @
    if unanswered = 0
    then []
    else [ Printf.sprintf "%s did not answer %s of the log." path (changes unanswered) ]
;;

(* What a store made from this log does with the revocations that only the old
   stores know. *)
let carried (recovery : Recovery.t) =
  let listed head = function
    | [] -> []
    | _ :: _ as changes -> head :: indented (List.map C.to_string changes)
  in
  listed "Stays blocked until it is made again:" recovery.kept
  @
  match recovery.dropped with
  | [] -> []
  | _ :: _ as dropped ->
    listed "Was about something that this log does not have:" dropped
    @ [ "An invitation or an allow list entry that is open in this log can let a person in again."
      ; "Look at both once you are signed in."
      ]
;;

let disagreement ~base_path (found : Files.t) (between : Files.disagreement) =
  let recovery = between.recovery in
  let compared =
    match recovery.Recovery.compared with
    | [] ->
      [ "No store of this workspace was found on this computer. A revocation that never reached"
      ; "the log is not known then: look through the people and their tokens once you are signed in."
      ]
    | _ :: _ as compared -> List.concat_map difference compared
  in
  let unread =
    match found.unread with
    | [] -> []
    | _ :: _ as unread ->
      ("Could not be read, and may be of this workspace:" :: indented unread) @ [ correct_first ]
  in
  let next =
    match between.newest with
    | Some store ->
      [ path_of store.Recovery.path ^ " shows that this log is the newest one. Next:"
      ; invocation ~base_path "recover" []
      ]
    | None ->
      [ "Nothing on this computer shows that this log is the newest one. If there is a newer copy"
      ; "of .masc, put it back first. If this log is the one to go on with:"
      ; invocation ~base_path "recover" [ "--accept-head"; head_of recovery ]
      ]
  in
  ((why_they_disagree found :: compared) @ unread @ carried recovery)
  @ [ "" ]
  @ next
;;

let finding ~base_path (found : Files.t) =
  match found.situation with
  | Files.Agree -> [ "The log and the external store agree." ]
  | Files.Nothing_yet -> [ "There are no accounts yet. The first start makes them." ]
  | Files.Disagree between -> disagreement ~base_path found between
  | Files.Log_gone ->
    (match found.input.Authz_boot_mode.high_water with
     | Authz_boot_mode.Judged (_ : Authz_high_water.t) ->
       [ "The log holds no record, and the external store answered some." ]
     | Authz_boot_mode.Store_unreadable detail ->
       [ "The log holds no record, and whether it held some before cannot be told:"
       ; "  " ^ detail
       ; correct_first
       ])
    @ [ "If .masc was deleted, moved or restored, put it back. To begin an empty workspace here:"
      ; invocation ~base_path "forget" []
      ]
  | Files.Log_broken detail ->
    [ "The log cannot be read, and no external store changes that:"
    ; "  " ^ detail
    ; "If the file is damaged, put .masc back from a backup made before that. Then ask again:"
    ; invocation ~base_path "status" []
    ]
  | Files.Turned_off ->
    [ "An earlier version turned the accounts of this workspace off. This version cannot turn them"
    ; "on again. To begin an empty workspace here, move .masc away first:"
    ; invocation ~base_path "forget" []
    ]
;;

(* [config.json] stops a start as well, whatever the two files say. *)
let config_lines ~base_path (found : Files.t) =
  match Authz_boot_mode.check_config found.input.Authz_boot_mode.config with
  | Ok () -> []
  | Error refusal -> [ Read.refused_line ~base_path refusal ]
;;

let starts (found : Files.t) =
  match Read.decide found.input with
  | Read.Boot_multi_account | Read.Boot_auto_bootstrap -> true
  | Read.Stop (_ : Read.stop) -> false
;;

let report ~base_path found =
  facts ~base_path found
  @ [ ""
    ; (if starts found
       then "A server starts on this workspace."
       else "No server starts on this workspace.")
    ]
  @ finding ~base_path found
  @ config_lines ~base_path found
;;

(* ---- the commands ---- *)

(** What the authorization log and the external store of [base_path] hold,
    whether a server starts on them, and the next command when none does. It
    takes no lease and writes nothing, so it also answers while a server runs.
    [0] when a server starts, [1] otherwise. *)
let status ~base_path =
  ended ~command:"status"
  @@
  let* found = Eio_main.run (fun _env -> survey ~base_path) in
  print (report ~base_path found);
  Ok (if starts found then 0 else 1)
;;

(* No server may write the two files between the survey and the change. *)
let change ~base_path f =
  Masc_cli_login.with_lease ~base_path (fun () ->
    Eio_main.run (fun _env ->
      let* found = survey ~base_path in
      f found))
;;

let accepted_head = function
  | None -> Ok None
  | Some text ->
    (match R.Hash.of_hex text with
     | Some hash -> Ok (Some hash)
     | None ->
       Error
         (Printf.sprintf
            "--accept-head takes the hash that masc auth status shows, 64 characters of 0-9 and \
             a-f, and not %S"
            text))
;;

let recovered ~base_path (found : Files.t) (recovery : Recovery.t) store =
  let admins, (_ : Authz_types.User_id.t list) = people recovery.state in
  (("The external store is made again from the log: " ^ path_of store) :: carried recovery)
  @ config_lines ~base_path found
  @
  match admins with
  | _ :: _ -> [ "Start the server." ]
  | [] ->
    [ "No Admin of this workspace can act. Invite one before you start the server:"
    ; invocation ~base_path "invite" []
    ]
;;

(** Makes the external store of [base_path] again from its log, while no server
    runs on it. [accept_head] is the hash of the last record of the log, which
    [status] shows: a person gives it when no store on this computer shows that
    the log is the newest one. [0] when the two files agree after it, and [1]
    with the reason when nothing was written, or when the disk did not confirm
    what was. *)
let recover ~base_path ~accept_head =
  ended ~command:"recover"
  @@
  let* accepted = accepted_head accept_head in
  change ~base_path (fun (found : Files.t) ->
    match found.situation with
    | Files.Agree | Files.Nothing_yet ->
      print (finding ~base_path found @ [ "There is nothing to recover." ]);
      Ok 0
    | Files.Log_gone | Files.Log_broken (_ : string) | Files.Turned_off ->
      print (finding ~base_path found);
      Ok 1
    | Files.Disagree between ->
      (match Files.recover between ~accepted with
       | Ok store ->
         print (recovered ~base_path found between.recovery store);
         Ok 0
       | Error Files.Not_confirmed ->
         print (report ~base_path found);
         Ok 1
       | Error (Files.Another_head head) ->
         Error
           (Printf.sprintf
              "nothing was written: the log ends at %s, and --accept-head names another record. \
               Look at the log again with masc auth status"
              (R.Hash.to_hex head))
       | Error (Files.Not_made detail) ->
         Error ("the workspace is as it was, and no server starts on it: " ^ detail)
       | Error (Files.Not_synced detail) ->
         Error
           ("the store is made and a server starts on it, and a power cut can still undo that: "
            ^ detail)))
;;

(** Makes [base_path] free for a new workspace once its log is gone, while no
    server runs on it: the install record is removed, and with [with_store] the
    external store that it names. [0] when nothing is left to forget. *)
let forget ~base_path ~with_store =
  ended ~command:"forget"
  @@
  change ~base_path (fun (found : Files.t) ->
    match Files.forget found ~with_store with
    | Error Files.Log_is_there ->
      Error
        (Printf.sprintf
           "this workspace has an authorization log, %s, so there is nothing to forget. masc auth \
            status says what it holds"
           found.log_path)
    | Error (Files.Not_forgotten detail) -> Error detail
    | Ok () ->
      print
        (match found.named with
         | Ok None -> [ "No install record names this path. There is nothing to forget." ]
         | Ok (Some store) when with_store ->
           [ "Removed: " ^ I.file_path found.record; "Removed: " ^ path_of store ]
         | Ok (Some store) when not (Sys.file_exists (path_of store)) ->
           [ "Removed: " ^ I.file_path found.record ]
         | Ok (Some store) ->
           [ "Removed: " ^ I.file_path found.record
           ; "The external store stays: " ^ path_of store
           ; "Keep it if .masc may come back. masc auth recover looks for it in the authz-stores"
           ; "folder beside the install record."
           ]
         | Error detail ->
           [ "Removed: " ^ I.file_path found.record
           ; "It could not be read, so the external store that it named is not known: " ^ detail
           ]);
      Ok 0)
;;

(* ---- the command line ---- *)

open Cmdliner

let status_cmd =
  let doc =
    "Say whether a server starts on the accounts of the workspace, and what to \
     do when none does."
  in
  let man =
    [ `S Manpage.s_description
    ; `P
        "The accounts of a workspace are in two files: the authorization log \
         inside .masc, and the external store outside it. A server starts only \
         when the two agree. They stop agreeing when .masc is moved, copied, or \
         restored from a backup."
    ; `P
        "The command reads both, says what they hold and where they differ, and \
         prints the next command. It takes no lease and writes nothing, so it \
         also answers while a server runs. It exits 0 when a server starts on \
         the workspace, and 1 when none does."
    ]
  in
  Cmd.v
    (Cmd.info "status" ~doc ~man)
    Term.(const (fun base_path -> status ~base_path) $ Masc_cli_workspace.base_path)
;;

let recover_cmd =
  let accept_head =
    let doc =
      "The hash of the last record of the log, as masc auth status shows it. \
       With it you say that this log is the one to go on with, although nothing \
       on this computer shows that it is the newest one."
    in
    Arg.(value & opt (some string) None & info [ "accept-head" ] ~docv:"HASH" ~doc)
  in
  let doc =
    "Make the external store again from the authorization log, so a server \
     starts on a workspace that was moved, copied or restored."
  in
  let man =
    [ `S Manpage.s_description
    ; `P
        "Stop the server first: the command takes the workspace lease. It \
         changes nothing in .masc and keeps the earlier stores. What an \
         earlier store knows to be revoked, and the log does not, stays blocked \
         until it is revoked again."
    ; `P
        "When an earlier store shows that the log is the newest one, nothing \
         else is needed. Otherwise the log may be an older copy, in which a \
         person or a token that was ended later still works. The command then \
         writes nothing, says what it found, and goes on only with \
         --accept-head."
    ]
  in
  Cmd.v
    (Cmd.info "recover" ~doc ~man)
    Term.(
      const (fun base_path accept_head -> recover ~base_path ~accept_head)
      $ Masc_cli_workspace.base_path
      $ accept_head)
;;

let forget_cmd =
  let with_store =
    let doc = "Remove the external store of the deleted workspace too." in
    Arg.(value & flag & info [ "with-store" ] ~doc)
  in
  let doc = "Let a new workspace begin on a path whose .masc was deleted." in
  let man =
    [ `S Manpage.s_description
    ; `P
        "An install record outside .masc remembers which external store belongs \
         to a path. While it is there, no server starts on the path without its \
         log, because .masc may only have been moved away. This command removes \
         the record."
    ; `P
        "Name the path with --base-path: without .masc a folder is not found as \
         a workspace. The command refuses while the path still has an \
         authorization log, and while a server runs on it. Keep the external \
         store when .masc may come back: masc auth recover reads it then."
    ]
  in
  Cmd.v
    (Cmd.info "forget" ~doc ~man)
    Term.(
      const (fun base_path with_store -> forget ~base_path ~with_store)
      $ Masc_cli_workspace.base_path
      $ with_store)
;;
