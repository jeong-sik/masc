(* This module reads what the boot judgment of the account
   mode decides on. Reading a file that is there as absent would boot a
   rolled-back installation as fresh. *)

module B = Authz_boot_mode
module H = Authz_high_water
module I = Authz_install_record
module L = Authz_log
module P = Authz_presence
module S = Authz_external_store

type login_clients =
  { google : Masc_domain.login_client option
  ; github : Masc_domain.login_client option
  ; slack : Masc_domain.login_client option
  ; slack_apps : (string * Masc_domain.login_client) list
  }

let login_clients_of (config : Masc_domain.auth_config) =
  { google = config.google
  ; github = config.github
  ; slack = config.slack
  ; slack_apps = config.slack_apps
  }
;;

let no_login_clients = login_clients_of Masc_domain.default_auth_config

type members =
  { login_clients : login_clients
  }

let no_members = { login_clients = no_login_clients }

let members_of (config : Masc_domain.auth_config) =
  { login_clients = login_clients_of config }
;;

(* The file is read once: whether it decodes and its login clients come from
   the same bytes. *)
let read_config_and_members ~base_path =
  let file = Auth_credential_base.auth_config_file base_path in
  let unreadable detail =
    Log.Auth.warn "%s cannot be read for the account mode: %s" file detail;
    B.Not_decoded detail, no_members
  in
  match P.of_path file with
  | P.Cannot_check detail -> unreadable detail
  | P.Not_there -> B.Decoded, no_members
  | P.There ->
    (match Auth_credential_base.read_regular_auth_file file with
     | Error error -> unreadable (Masc_domain.masc_error_to_string error)
     | Ok content ->
       (match Yojson.Safe.from_string content with
        | exception Yojson.Json_error detail -> unreadable ("not JSON: " ^ detail)
        | `Assoc _ as json ->
          (match Masc_domain.auth_config_of_yojson json with
           | Ok config -> B.Decoded, members_of config
           | Error detail -> B.Not_decoded detail, no_members)
        | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) as json ->
          unreadable ("not a JSON object: " ^ Yojson.Safe.to_string json)))
;;

let read_config ~base_path =
  let config, (_ : members) = read_config_and_members ~base_path in
  config
;;

let check_config ~base_path = B.check_config (read_config ~base_path)

let read_login_clients ~base_path =
  let config, members = read_config_and_members ~base_path in
  B.check_config config |> Result.map (fun () -> members.login_clients)
;;

type store_read =
  | Store_unreadable of string
  | No_store
  | Store_read of
      { path : I.Store_path.t
      ; state : S.State.t
      }

let read_store ~config_dir ~base_path =
  match I.locate ~config_dir ~base_path with
  | Error error -> Store_unreadable (I.locate_error_to_string error)
  | Ok located ->
    (match I.read located with
     | Error error -> Store_unreadable (I.read_error_to_string error)
     | Ok None -> No_store
     | Ok (Some store) ->
       let path = (store : I.Store_path.t :> string) in
       (match P.of_path path with
        | P.Not_there -> No_store
        | P.Cannot_check detail ->
          Store_unreadable (Printf.sprintf "the external store %s: %s" path detail)
        | P.There ->
          (match S.open_at_start ~path ~init:S.State.empty ~step:S.apply with
           | Error error -> Store_unreadable (S.open_error_to_string S.violation_to_string error)
           | Ok (_store, _state, { S.contents = S.Missing; _ }) -> No_store
           | Ok (_store, state, { S.contents = S.Empty | S.Lines _; _ }) ->
             Store_read { path = store; state })))
;;

type log_read =
  | Log_not_there
  | Log_cannot_check of string
  | Log_opened of (Authz_zone.Replay.t, string) result

let read_log ~base_path ~state =
  let path = L.path_of_base_path ~base_path in
  match P.of_path path with
  | P.Not_there -> Log_not_there
  | P.Cannot_check detail -> Log_cannot_check (Printf.sprintf "%s: %s" path detail)
  | P.There ->
    (match
       L.open_at_start ~path ~init:(Authz_zone.Replay.init ~changes:None state) ~step:Authz_zone.Replay.step
     with
     | Error error -> Log_opened (Error (L.open_error_to_string Authz_state.refusal_to_string error))
     | Ok (_log, replay, _recovered) -> Log_opened (Ok replay))
;;

type files =
  { store : store_read
  ; log_mode : B.log_mode
  ; high_water : B.high_water
  }

let read_files ~base_path ~config_dir =
  let store = read_store ~config_dir ~base_path in
  let state =
    match store with
    | Store_read { path = _; state } -> state
    | No_store | Store_unreadable _ -> S.State.empty
  in
  let log = read_log ~base_path ~state in
  let log_mode =
    match log with
    | Log_not_there -> B.No_mode_event
    | Log_cannot_check detail | Log_opened (Error detail) -> B.Log_unreadable detail
    | Log_opened (Ok replay) -> B.of_state replay.Authz_zone.Replay.state
  in
  let high_water =
    match store, log with
    | Store_unreadable detail, (Log_not_there | Log_cannot_check _ | Log_opened _) ->
      B.Store_unreadable detail
    | No_store, (Log_not_there | Log_cannot_check _ | Log_opened _) -> B.Judged H.Absent
    | Store_read _, Log_opened (Ok replay) -> B.Judged (H.judge replay.Authz_zone.Replay.probe)
    | Store_read { path = _; state }, Log_not_there -> B.Judged (H.judge (H.Probe.create state))
    | Store_read _, (Log_cannot_check _ | Log_opened (Error _)) ->
      B.Store_unreadable "it was not judged, because the authorization log cannot be read"
  in
  { store; log_mode; high_water }
;;

let input_and_members_of_files ~base_path { store = _; log_mode; high_water } =
  let config, members = read_config_and_members ~base_path in
  { B.config; log_mode; high_water }, members
;;

let input ~base_path ~config_dir =
  let input, (_ : members) =
    input_and_members_of_files ~base_path (read_files ~base_path ~config_dir)
  in
  input
;;

type stop =
  | Refuse of B.refusal * B.refusal list
  | Authorization_uncertain

type decision =
  | Boot_auto_bootstrap
  | Boot_multi_account
  | Stop of stop

let decide input =
  match B.judge input with
  | Ok B.Auto_bootstrap_ready -> Boot_auto_bootstrap
  | Ok B.Multi_account -> Boot_multi_account
  | Ok B.Multi_account_uncertain -> Stop Authorization_uncertain
  | Error (first, rest) -> Stop (Refuse (first, rest))
;;

let high_water_detail = function
  | B.Store_unreadable detail -> [ "the external store cannot be read: " ^ detail ]
  | B.Judged (H.Mismatch (first, rest)) ->
    List.map
      (fun reason ->
        "the external store does not match the authorization log: " ^ H.reason_to_string reason)
      (first :: rest)
  | B.Judged H.Absent ->
    [ "no external store answers for this base path: no install record of the masc config \
       directory names it, or the store that the record names is not there or holds no answer"
    ]
  | B.Judged H.Matches -> []
;;

let refused_line ~base_path refusal =
  Printf.sprintf
    "%s. No boot runs a server on this workspace until %s is corrected"
    (B.refusal_to_string refusal)
    (Auth_credential_base.auth_config_file base_path)
;;

(* The judgment knows no paths, and a rewound base path is put right by hand. *)
let rewound_files ~base_path ~config_dir =
  match I.locate ~config_dir ~base_path with
  | Error error -> [ I.locate_error_to_string error ]
  | Ok located ->
    (match I.read located with
     | Error error -> [ I.read_error_to_string error ]
     | Ok None -> []
     | Ok (Some store) ->
       [ Printf.sprintf
           "the external store is %s: restore it and the folders auth and accounts in %s from \
            backups of the same moment, or delete the store file to set up the accounts of this \
            workspace again"
           (store : I.Store_path.t :> string)
           (Common.masc_dir_from_base_path ~base_path)
       ])
;;

(* macOS shows its data volume under two names ([/Users/x] and
   [/System/Volumes/Data/Users/x]). A workspace bootstrapped under the long
   name before [Workspace_root] shortened it has its install record under that
   long name, so a boot on the short name sees [Absent]. Check whether the long
   name holds a valid install record for the same directory so the refusal can
   name that file and the two steps that update it instead of saying there is
   no recovery procedure. *)
let data_volume = "/System/Volumes/Data"

type data_volume_record =
  { old_file : string
  ; new_file : string
  ; old_base_path : string
  ; new_base_path : string
  }

let same_directory a b =
  match Unix.stat a, Unix.stat b with
  | st_a, st_b ->
    Int.equal st_a.Unix.st_dev st_b.Unix.st_dev
    && Int.equal st_a.Unix.st_ino st_b.Unix.st_ino
  | exception Unix.Unix_error _ -> false
;;

let data_volume_install_record ~base_path ~config_dir =
  match I.locate ~config_dir ~base_path with
  | Error (_ : I.locate_error) | Ok I.No_config_dir -> None
  | Ok (I.Located short_record) ->
    (match I.read (I.Located short_record) with
     | Ok (Some (_ : I.Store_path.t)) | Error (_ : I.read_error) -> None
     | Ok None ->
       (match Unix.realpath base_path with
        | exception Unix.Unix_error _ -> None
        | short_base_path ->
          if
            String.equal short_base_path data_volume
            || String.starts_with ~prefix:(data_volume ^ "/") short_base_path
          then None
          else (
            let long_base_path = data_volume ^ short_base_path in
            if not (same_directory short_base_path long_base_path)
            then None
            else (
              match Unix.realpath long_base_path with
              | exception Unix.Unix_error _ -> None
              | long_canonical when not (String.equal long_canonical long_base_path) -> None
              | long_canonical ->
                (match I.locate ~config_dir ~base_path:long_canonical with
                 | Error (_ : I.locate_error) | Ok I.No_config_dir -> None
                 | Ok (I.Located long_record) ->
                   let old_file = I.file_path long_record in
                   let new_file = I.file_path short_record in
                   if String.equal old_file new_file
                   then None
                   else (
                     match I.read (I.Located long_record) with
                     | Ok (Some (_ : I.Store_path.t)) ->
                       Some
                         { old_file
                         ; new_file
                         ; old_base_path = long_canonical
                         ; new_base_path = short_base_path
                         }
                     | Ok None | Error (_ : I.read_error) -> None))))))
;;

let authorization_uncertain_default =
  "the authorization log made Multi_account and the external store does not confirm it \
   (AuthorizationUncertain); no server serves the workspace until the two agree, and this \
   build has no recovery procedure that makes them agree"
;;

let messages ~base_path ~config_dir (input : B.input) = function
  | Refuse (first, rest) ->
    let files =
      match first with
      | B.Rewound_before_bootstrap -> rewound_files ~base_path ~config_dir
      | B.Authorization_log_unreadable _
      | B.Accounts_turned_off
      | B.External_store_unreadable _
      | B.Config_unreadable _ -> []
    in
    B.refusal_to_string first, List.map B.refusal_to_string rest @ files
  | Authorization_uncertain ->
    (match input.high_water with
     | B.Judged H.Absent ->
       (match data_volume_install_record ~base_path ~config_dir with
        | Some { old_file; new_file; old_base_path; new_base_path } ->
          ( "the authorization log made Multi_account and the install record for this workspace \
             still names its macOS /System/Volumes/Data path (AuthorizationUncertain); no server \
             serves the workspace until the install record is updated to the short path"
          , [ Printf.sprintf
                "found the install record %s for %s; set its \"base_path\" to %s and rename it \
                 to %s (keep \"external_store\" unchanged)"
                old_file
                old_base_path
                new_base_path
                new_file
            ] )
        | None -> authorization_uncertain_default, high_water_detail input.high_water)
     | B.Store_unreadable _ | B.Judged (H.Mismatch _ | H.Matches) ->
       authorization_uncertain_default, high_water_detail input.high_water)
;;

type multi_account =
  { base_path : string
  ; external_store : I.Store_path.t
  ; login_clients : login_clients
  }

let multi_account_base_path
      { base_path; external_store = _; login_clients = _ }
  =
  base_path
;;

let multi_account_external_store
      { base_path = _; external_store; login_clients = _ }
  =
  (external_store : I.Store_path.t :> string)
;;

let multi_account_login_clients
      { base_path = _; external_store = _; login_clients }
  =
  login_clients
;;

type boot_state =
  | Needs_auto_bootstrap of
      { base_path : string
      ; login_clients : login_clients
      }
  | Multi_account of multi_account

let boot ~base_path ~config_dir =
  let files = read_files ~base_path ~config_dir in
  let input, members = input_and_members_of_files ~base_path files in
  match decide input, files.store with
  | Boot_auto_bootstrap, (Store_unreadable _ | No_store | Store_read _) ->
    Ok (Needs_auto_bootstrap { base_path; login_clients = members.login_clients })
  | Boot_multi_account, Store_read { path; state = _ } ->
    Ok
      (Multi_account
         { base_path
         ; external_store = path
         ; login_clients = members.login_clients
         })
  | Boot_multi_account, (Store_unreadable _ | No_store) ->
    Error
      ( "the account mode was judged Multi_account, and the boot read no external store to \
         serve it over"
      , [] )
  | Stop stop, (Store_unreadable _ | No_store | Store_read _) ->
    Error (messages ~base_path ~config_dir input stop)
;;

let tool ~base_path ~config_dir =
  match I.locate ~config_dir ~base_path with
  | Error error -> Error (I.locate_error_to_string error, [])
  | Ok (_ : I.located) ->
    let input =
      { B.config = read_config ~base_path
      ; log_mode = B.No_mode_event
      ; high_water = B.Judged H.Absent
      }
    in
    (match decide input with
     | Boot_auto_bootstrap | Boot_multi_account -> Ok base_path
     | Stop stop -> Error (messages ~base_path ~config_dir input stop))
;;
