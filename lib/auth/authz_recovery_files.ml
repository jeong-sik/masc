(* See authz_recovery_files.mli. *)

module B = Authz_boot_mode
module I = Authz_install_record
module L = Authz_log
module M = Authz_mode_state
module P = Authz_presence
module R = Authz_record
module Read = Authz_boot_mode_read
module S = Authz_external_store

open Result.Syntax

type disagreement =
  { base_path : string
  ; record : I.t
  ; recovery : Authz_recovery.t
  ; newest : Authz_recovery.store option
  }

type situation =
  | Agree
  | Nothing_yet
  | Disagree of disagreement
  | Log_gone
  | Log_broken of string
  | Turned_off

type t =
  { input : B.input
  ; log_path : string
  ; log : (Authz_recovery.t * L.tail, string) result
  ; record : I.t
  ; named : (I.Store_path.t option, string) result
  ; unread : string list
  ; situation : situation
  }

(* ---- reading ---- *)

(* A server writes the store and the log within a moment of each other, so a
   look that fell between the two is followed by one that did not. *)
let rec look ~base_path ~config_dir =
  match Read.look ~base_path ~config_dir with
  | Ok input -> input
  | Error Read.Changed_while_read -> look ~base_path ~config_dir
;;

(* A store that is not there counts as one that does not read: an install record
   names it, and nobody can say any more what it knew. *)
let read_store store =
  let path = (store : I.Store_path.t :> string) in
  match P.of_path path with
  | P.Not_there -> Error (Printf.sprintf "the external store %s is not there" path)
  | P.Cannot_check detail -> Error (Printf.sprintf "the external store %s: %s" path detail)
  | P.There ->
    (match S.look ~path ~init:[] ~step:(fun entries entry -> Ok (entry :: entries)) with
     | Ok (entries, state, (_ : S.recovered)) ->
       Ok { Authz_recovery.path = store; state; entries = List.rev entries }
     | Error error -> Error (S.open_error_to_string S.violation_to_string error))
;;

let read_stores record =
  match I.known_stores record with
  | Error error -> [], [ I.read_error_to_string error ]
  | Ok { I.stores; unread } ->
    let found, broken =
      List.partition_map
        (fun store ->
          match read_store store with
          | Ok found -> Either.Left found
          | Error detail -> Either.Right detail)
        stores
    in
    found, List.map I.read_error_to_string unread @ broken
;;

let read_log ~path stores =
  let init = Authz_recovery.init stores in
  match P.of_path path with
  | P.Not_there -> Ok (Authz_recovery.finish init, L.Complete)
  | P.Cannot_check detail -> Error (Printf.sprintf "%s: %s" path detail)
  | P.There ->
    (match L.look ~path ~init ~step:Authz_recovery.step with
     | Ok (reading, (_ : R.head), { L.contents = _; tail }) ->
       Ok (Authz_recovery.finish reading, tail)
     | Error error -> Error (L.open_error_to_string Authz_state.refusal_to_string error))
;;

(* Why no server starts, from the log itself. A start reads the log with the
   blocks of the store it has, and gives up on a log that names a block this
   store does not know. {!Authz_recovery} reads such a log. *)
let trouble ~base_path ~record ~unread = function
  | Error detail -> Log_broken detail
  | Ok ((recovery : Authz_recovery.t), (_ : L.tail)) ->
    (match recovery.state.Authz_state.mode with
     | M.Not_bootstrapped -> Log_gone
     | M.Off (_ : Authz_types.Workspace_id.t) -> Turned_off
     | M.Multi_account (_ : Authz_types.Workspace_id.t) ->
       let newest =
         match unread with
         | [] -> Authz_recovery.newest recovery
         | _ :: _ -> None
       in
       Disagree { base_path; record; recovery; newest })
;;

let survey ~base_path ~config_dir =
  match I.locate ~config_dir ~base_path with
  | Error error -> Error (I.locate_error_to_string error)
  | Ok I.No_config_dir -> Error (I.write_error_to_string I.No_config_dir_to_write)
  | Ok (I.Located record) ->
    let input = look ~base_path ~config_dir in
    let starts =
      match B.judge { input with B.config = B.Decoded } with
      | Ok B.Multi_account -> Some Agree
      | Ok B.Auto_bootstrap_ready -> Some Nothing_yet
      | Ok B.Multi_account_uncertain | Error (_ : B.refusal * B.refusal list) -> None
    in
    let named = Result.map_error I.read_error_to_string (I.read (I.Located record)) in
    let stores, unread =
      match starts, named with
      | None, (Ok (_ : I.Store_path.t option) | Error (_ : string)) -> read_stores record
      (* A server starts, and its store can hold a block that the log does not
         tell of: whoever is blocked does not act. The store read a moment ago,
         so one that does not now is gone in between. *)
      | Some (_ : situation), Ok (Some store) ->
        (match read_store store with
         | Ok found -> [ found ], []
         | Error (_ : string) -> [], [])
      | Some (_ : situation), (Ok None | Error (_ : string)) -> [], []
    in
    let log_path = L.path_of_base_path ~base_path in
    let log = read_log ~path:log_path stores in
    Ok
      { input
      ; log_path
      ; log
      ; record
      ; named
      ; unread
      ; situation =
          (match starts with
           | Some situation -> situation
           | None -> trouble ~base_path ~record ~unread log)
      }
;;

(* ---- writing ---- *)

type recover_error =
  | Not_confirmed
  | Another_head of R.Hash.t
  | Not_made of string
  | Not_synced of string

let remove path =
  match Unix.unlink path with
  | () | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
  | exception Unix.Unix_error (error, _, _) ->
    Error (Printf.sprintf "%s was not removed: %s" path (Unix.error_message error))
;;

(* The file, and the lock that a writer keeps beside it. *)
let remove_store store =
  let path = (store : I.Store_path.t :> string) in
  let* () = remove (Fs_compat.private_jsonl_lock_path path) in
  remove path
;;

let confirmed { recovery; newest; base_path = _; record = _ } ~accepted =
  let head = R.head_hash recovery.Authz_recovery.head in
  match accepted, newest with
  | Some accepted, (Some (_ : Authz_recovery.store) | None) ->
    if R.Hash.equal accepted head then Ok () else Error (Another_head head)
  | None, Some (_ : Authz_recovery.store) -> Ok ()
  | None, None -> Error Not_confirmed
;;

(* Writes the lines, and reads the two files as a start does. The second read
   is what says that a server starts on them: the lines come from this program,
   and a start does not take its word for them. *)
let fill ~base_path store entries =
  let path = (store : I.Store_path.t :> string) in
  let* file =
    match S.open_at_start ~path ~init:() ~step:(fun () (_ : S.entry) -> Ok ()) with
    | Ok (file, (), (_ : S.recovered)) -> Ok file
    | Error error -> Error (S.open_error_to_string S.violation_to_string error)
  in
  let* () =
    match S.with_writer file (fun writer (_ : S.State.t) -> S.append writer entries) with
    | Ok (Ok (_ : S.State.t)) -> Ok ()
    | Ok (Error error) -> Error (S.append_error_to_string error)
    | Error { S.path; reason } -> Error (Printf.sprintf "%s: %s" path reason)
  in
  let input = { (Read.look_over ~base_path store) with B.config = B.Decoded } in
  match Read.decide input with
  | Read.Boot_multi_account -> Ok ()
  | Read.Boot_auto_bootstrap ->
    Error (Printf.sprintf "the log and the new store %s read as an empty workspace" path)
  | Read.Stop stop ->
    let first, rest = Read.reasons input stop in
    Error
      (Printf.sprintf
         "a server would not start on the new store %s: %s"
         path
         (String.concat "; " (first :: rest)))
;;

(* No install record names the store yet, so nothing is lost with it. *)
let undo store detail =
  match remove_store store with
  | Ok () -> Not_made detail
  | Error left -> Not_made (detail ^ "; " ^ left)
;;

let recover ({ base_path; record; recovery; newest = _ } as disagreement) ~accepted =
  let* () = confirmed disagreement ~accepted in
  let* store =
    Result.map_error
      (fun problem -> Not_made (I.Store_path.problem_to_string problem))
      (I.new_external_store_path record)
  in
  (* The new store goes into the config directory. A workspace that holds that
     directory, such as the home directory, has no place for it. *)
  let* () =
    Result.map_error
      (fun error ->
        Not_made
          (Printf.sprintf
             "%s. Set XDG_CONFIG_HOME to a directory outside the base path that holds a copy of \
              %s, for this command and for the server"
             (Authz_bootstrap.error_to_string error)
             (Filename.dirname (I.file_path record))))
      (Authz_bootstrap.outside_installation
         ~base_path
         ~store
         ~record_file:(I.file_path record))
  in
  let* () =
    Result.map_error
      (fun error -> Not_made (Authz_bootstrap.error_to_string error))
      (Authz_bootstrap.create_store store)
  in
  let* () =
    Result.map_error (undo store) (fill ~base_path store recovery.Authz_recovery.entries)
  in
  match I.write (I.Located record) ~external_store:store with
  | Ok () -> Ok store
  | Error (I.Replaced_but_not_durable _ as error) ->
    Error (Not_synced (I.write_error_to_string error))
  | Error ((I.No_config_dir_to_write | I.Config_dir_unusable _ | I.Not_replaced _) as error) ->
    Error (undo store (I.write_error_to_string error))
;;

type forget_error =
  | Log_is_there
  | Not_forgotten of string

(* A workspace at another path can keep its accounts in the same store, and its
   server does not start without it. *)
let remove_own_store record store =
  let kept reason =
    Error
      (Printf.sprintf
         "nothing was removed, because %s. Ask again without --with-store to forget this path and \
          keep the external store %s"
         reason
         (store : I.Store_path.t :> string))
  in
  match I.other_record record store with
  | Ok None -> remove_store store
  | Ok (Some other) -> kept (Printf.sprintf "the install record %s names the same store" other)
  | Error error -> kept (I.read_error_to_string error ^ ", and it may name the same store")
;;

let forget t ~with_store =
  match t.situation with
  | Agree | Disagree (_ : disagreement) | Log_broken (_ : string) | Turned_off ->
    Error Log_is_there
  | Nothing_yet | Log_gone ->
    let* () =
      match t.named with
      | Ok (Some store) when with_store ->
        Result.map_error (fun detail -> Not_forgotten detail) (remove_own_store t.record store)
      | Ok (Some (_ : I.Store_path.t) | None) | Error (_ : string) -> Ok ()
    in
    Result.map_error
      (fun error -> Not_forgotten (I.forget_error_to_string error))
      (I.forget t.record)
;;
