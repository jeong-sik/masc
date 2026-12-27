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

(* A start opens the two files: it holds the lease, cuts a last line that never
   ended and keeps a lock file next to each. A person asks beside a running
   server too, so a look leaves the files as they are. *)
type reading =
  | Open
  | Look

type store_read =
  | Store_unreadable of string
  | No_store
  | Store_read of
      { path : I.Store_path.t
      ; state : S.State.t
      ; recovered : S.recovered
      }

let read_store_at reading store =
  let path = (store : I.Store_path.t :> string) in
  match P.of_path path with
  | P.Not_there -> No_store
  | P.Cannot_check detail ->
    Store_unreadable (Printf.sprintf "the external store %s: %s" path detail)
  | P.There ->
    let init = S.State.empty in
    let read =
      match reading with
      | Open ->
        S.open_at_start ~path ~init ~step:S.apply
        |> Result.map (fun ((_ : S.t), state, recovered) -> state, recovered)
      | Look ->
        S.look ~path ~init ~step:S.apply
        |> Result.map (fun (state, (_ : S.State.t), recovered) -> state, recovered)
    in
    (match read with
     | Error error -> Store_unreadable (S.open_error_to_string S.violation_to_string error)
     | Ok ((_ : S.State.t), { S.contents = S.Missing; _ }) -> No_store
     | Ok (state, ({ S.contents = S.Empty | S.Lines _; _ } as recovered)) ->
       Store_read { path = store; state; recovered })
;;

let read_store reading ~config_dir ~base_path =
  match I.locate ~config_dir ~base_path with
  | Error error -> Store_unreadable (I.locate_error_to_string error)
  | Ok located ->
    (match I.read located with
     | Error error -> Store_unreadable (I.read_error_to_string error)
     | Ok None -> No_store
     | Ok (Some store) -> read_store_at reading store)
;;

type log_read =
  | Log_not_there
  | Log_cannot_check of string
  | Log_opened of (Authz_zone.Replay.t, string) result

let read_log reading ~base_path ~state =
  let path = L.path_of_base_path ~base_path in
  match P.of_path path with
  | P.Not_there -> Log_not_there
  | P.Cannot_check detail -> Log_cannot_check (Printf.sprintf "%s: %s" path detail)
  | P.There ->
    let init = Authz_zone.Replay.init ~changes:None state in
    let read =
      match reading with
      | Open ->
        L.open_at_start ~path ~init ~step:Authz_zone.Replay.step
        |> Result.map (fun ((_ : L.t), replay, (_ : L.recovered)) -> replay)
      | Look ->
        L.look ~path ~init ~step:Authz_zone.Replay.step
        |> Result.map (fun (replay, (_ : Authz_record.head), (_ : L.recovered)) -> replay)
    in
    Log_opened (Result.map_error (L.open_error_to_string Authz_state.refusal_to_string) read)
;;

type files =
  { store : store_read
  ; log_mode : B.log_mode
  ; high_water : B.high_water
  }

let read_files_over reading ~base_path store =
  let state =
    match store with
    | Store_read { path = _; state; recovered = _ } -> state
    | No_store | Store_unreadable _ -> S.State.empty
  in
  let log = read_log reading ~base_path ~state in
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
    | Store_read { path = _; state; recovered = _ }, Log_not_there ->
      B.Judged (H.judge (H.Probe.create state))
    | Store_read _, (Log_cannot_check _ | Log_opened (Error _)) ->
      B.Store_unreadable "it was not judged, because the authorization log cannot be read"
  in
  { store; log_mode; high_water }
;;

let read_files ~base_path ~config_dir =
  read_files_over Open ~base_path (read_store Open ~config_dir ~base_path)
;;

let input_and_members_of_files ~base_path { store = _; log_mode; high_water } =
  let config, members = read_config_and_members ~base_path in
  { B.config; log_mode; high_water }, members
;;

let input_of_files ~base_path files =
  let input, (_ : members) = input_and_members_of_files ~base_path files in
  input
;;

let input ~base_path ~config_dir =
  input_of_files ~base_path (read_files ~base_path ~config_dir)
;;

type changed = Changed_while_read

(* The store only grows, so one that has as many lines as before has the same
   lines. *)
let same_store before after =
  match before, after with
  | Store_read before, Store_read after ->
    I.Store_path.equal before.path after.path && before.recovered = after.recovered
  | No_store, No_store | Store_unreadable _, Store_unreadable _ -> true
  | Store_read _, (No_store | Store_unreadable _)
  | No_store, (Store_read _ | Store_unreadable _)
  | Store_unreadable _, (Store_read _ | No_store) -> false
;;

(* A server writes the store before the log and after it. When the store did
   not move while the log was read, the two are of one moment. *)
let look ~base_path ~config_dir =
  let read_store () = read_store Look ~config_dir ~base_path in
  let store = read_store () in
  let input = input_of_files ~base_path (read_files_over Look ~base_path store) in
  if same_store store (read_store ()) then Ok input else Error Changed_while_read
;;

let look_over ~base_path store =
  input_of_files ~base_path (read_files_over Look ~base_path (read_store_at Look store))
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

let reasons (input : B.input) = function
  | Refuse (first, rest) -> B.refusal_to_string first, List.map B.refusal_to_string rest
  | Authorization_uncertain ->
    let first =
      match input.high_water with
      | B.Store_unreadable (_ : string) ->
        "the authorization log made Multi_account and the external store that has to confirm it \
         cannot be read (AuthorizationUncertain); no server serves the workspace until it can be"
      | B.Judged (_ : H.t) ->
        "the authorization log made Multi_account and the external store does not confirm it \
         (AuthorizationUncertain); no server serves the workspace until the two agree"
    in
    first, high_water_detail input.high_water
;;

(* Whether [masc auth status] has a next step for the stop. A config.json that
   does not decode is a file that a person corrects, and the reason names it. *)
let is_about_the_files = function
  | Authorization_uncertain -> true
  | Refuse (first, rest) ->
    List.exists
      (function
        | B.Authorization_log_unreadable _
        | B.Rewound_before_bootstrap
        | B.Accounts_turned_off
        | B.External_store_unreadable _ -> true
        | B.Config_unreadable _ -> false)
      (first :: rest)
;;

(* The judgment knows no paths, and somebody who began again over a deleted
   [.masc] does not know that this file is there. *)
let store_that_is_left ~base_path ~config_dir =
  match I.locate ~config_dir ~base_path with
  | Error error -> [ I.locate_error_to_string error ]
  | Ok located ->
    (match I.read located with
     | Error error -> [ I.read_error_to_string error ]
     | Ok None -> []
     | Ok (Some store) ->
       [ "the external store is " ^ (store : I.Store_path.t :> string) ])
;;

let messages ~base_path ~config_dir input stop =
  let first, rest = reasons input stop in
  let files =
    match stop with
    | Refuse (B.Rewound_before_bootstrap, (_ : B.refusal list)) ->
      store_that_is_left ~base_path ~config_dir
    | Refuse
        ( ( B.Authorization_log_unreadable _
          | B.Accounts_turned_off
          | B.External_store_unreadable _
          | B.Config_unreadable _ )
        , (_ : B.refusal list) )
    | Authorization_uncertain -> []
  in
  let next =
    if is_about_the_files stop
    then
      [ Printf.sprintf
          "`masc auth status --base-path %s` says what the files hold and what to do next"
          (Filename.quote base_path)
      ]
    else []
  in
  first, rest @ files @ next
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
  | Boot_multi_account, Store_read { path; state = _; recovered = _ } ->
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
