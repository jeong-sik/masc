module Judge = Runtime_codex_asks_first
module Measure = Codex_asks_first_measure
module Desk = Runtime_codex_walk_hook_desk
module Limits = Env_config_keeper.KeeperCodexWalks
module Program = Runtime_codex_walk_program

let ( let* ) = Result.bind

type not_admitted =
  | No_model
  | Executable_not_found of string
  | Not_measured of string
  | No_recorded_exec_globals
  | Refused of Judge.refusal list

let not_admitted_to_string = function
  | No_model -> "the Codex runtime declares no model, so there is no candidate to measure"
  | Executable_not_found detail -> detail
  | Not_measured detail -> "the Codex candidate was not measured: " ^ detail
  | No_recorded_exec_globals ->
    "no runtime configuration is published, so there are no recorded global names of exec \
     to judge the measured Codex candidate with"
  | Refused refusals ->
    "the Codex candidate does not ask first: "
    ^ String.concat "; " (List.map Judge.refusal_to_string refusals)
;;

(* The file a command resolves to, as it is now. An update replaces the
   file, and a change of its mode or owner moves its status-change time, so
   one of these changes; the version the executable prints is not read. *)
type executable =
  { path : string
  ; device : int
  ; inode : int
  ; size : int
  ; modified : float
  ; status_changed : float
  }

type candidate =
  { executable : executable
  ; model : string
  }

let executable ~command =
  let not_found detail =
    Error (Executable_not_found (Printf.sprintf "the Codex command %S %s" command detail))
  in
  match
    Runtime_official_cli_install.spawn_path Runtime_official_cli_install.Codex ~command
  with
  | Error (Runtime_official_cli_install.Working_directory_unavailable error) ->
    not_found ("could not be resolved: " ^ Unix.error_message error)
  | Ok path when Filename.is_relative path ->
    (* [spawn_path] anchors every path it finds and returns a bare name it
       did not find unchanged. *)
    not_found "is not installed"
  | Ok path ->
    (match
       let path = Unix.realpath path in
       path, Unix.stat path
     with
     | path, { Unix.st_dev; st_ino; st_size; st_mtime; st_ctime; _ } ->
       Ok
         { path
         ; device = st_dev
         ; inode = st_ino
         ; size = st_size
         ; modified = st_mtime
         ; status_changed = st_ctime
         }
     | exception Unix.Unix_error (error, _, _) ->
       not_found ("could not be read: " ^ Unix.error_message error))
;;

(* A directory of the measurement's own, entered by this user alone and
   removed afterwards. *)
let in_private_directory prefix f =
  match
    let directory = Filename.temp_dir ~perms:0o700 prefix "" in
    (* The mode asked for is cut by the process's umask; the desk wants
       exactly this one. *)
    Unix.chmod directory 0o700;
    Unix.realpath directory
  with
  | exception Sys_error detail -> Error ("a directory could not be made: " ^ detail)
  | exception Unix.Unix_error (error, _, name) ->
    Error (Printf.sprintf "a directory could not be made: %s: %s" name (Unix.error_message error))
  | directory ->
    (* A removal that fails must not replace what the measurement found. The
       removal runs when the measurement was cancelled too: in a server it
       goes through a system thread, which a cancelled fiber may not enter
       unless it is shielded, as a switch's release is. *)
    let finally () =
      match Fs_compat.remove_tree directory with
      | () -> ()
      | exception ((Sys_error _ | Unix.Unix_error _) as failed) ->
        Log.Keeper.warn
          "the Codex walk measurement left %s behind: %s"
          directory
          (Printexc.to_string failed)
    in
    Eio_guard.protect ~finally (fun () -> f directory)
;;

let subdirectory parent name =
  let directory = Filename.concat parent name in
  match Unix.mkdir directory 0o700 with
  | () -> Ok directory
  | exception Unix.Unix_error (error, _, _) ->
    Error (Printf.sprintf "%s could not be made: %s" directory (Unix.error_message error))
;;

(* The account the measuring client starts on: a home nothing is in, so the
   client gets the environment a declared account gets and no login. *)
let made_up_account ~home =
  let* account =
    Runtime_official_account.capture
      ~client:Runtime_official_account.Codex
      ~declaration:(Some home)
    |> Result.map_error (fun detail -> "the made-up account was not captured: " ^ detail)
  in
  Runtime_account_access.authorize
    Runtime_account_access.Operator_call
    (Runtime_account_access.seal account)
  |> Result.map_error (fun refusal ->
    "the made-up account may not start a client: "
    ^ Runtime_account_access.refusal_to_string refusal)
;;

let limits () : Measure.limits =
  { turn_s = Limits.measure_turn_timeout_sec ()
  ; hook_s = Limits.hook_timeout_sec ()
  ; unanswered_hook_s = Limits.measure_unanswered_hook_timeout_sec ()
  }
;;

type seen = (Judge.observation, string) result

(* [Error]: this module could not set the measurement up, and the measuring
   run was never entered. That says nothing about the candidate. [Ok]: what
   the measuring run returned. *)
type run = (seen, string) result

(* The desk lives as long as this one measurement, on a switch and in a
   directory of its own: a walk's late question cannot reach it, a desk that
   fails ends this measurement only, and no socket of an earlier process is
   in its way. *)
let measure ~env ~locate candidate : run =
  let* hook_program = locate Program.Hook in
  let* probe_program = locate Program.Probe in
  in_private_directory "masc-codex-measure-" (fun parent ->
    let* directory = subdirectory parent "run" in
    let* home = subdirectory parent "account" in
    let* account = made_up_account ~home in
    (* The desk has a short directory of its own: a socket path holds about
       a hundred bytes. *)
    in_private_directory "masc-desk-" (fun desk_directory ->
      Eio.Switch.run (fun sw ->
        let* desk =
          Desk.start ~sw ~directory:desk_directory
          |> Result.map_error (fun detail -> "the walk hook desk did not start: " ^ detail)
        in
        let setting : Measure.setting =
          { probe_program; hook_program; desk; directory; account; limits = limits () }
        in
        let measured : Measure.candidate =
          { cli_path = candidate.executable.path; model = candidate.model }
        in
        Ok (Measure.measure ~env setting measured))))
;;

module Candidates = Hashtbl.Make (struct
    type t = candidate

    let equal a b =
      String.equal a.model b.model
      && String.equal a.executable.path b.executable.path
      && Int.equal a.executable.device b.executable.device
      && Int.equal a.executable.inode b.executable.inode
      && Int.equal a.executable.size b.executable.size
      && Float.equal a.executable.modified b.executable.modified
      && Float.equal a.executable.status_changed b.executable.status_changed
    ;;

    let hash candidate = Hashtbl.hash (candidate.executable.path, candidate.model)
  end)

(* What each candidate's measuring run returned, or will return. A
   measurement that was not set up, or was cancelled, is taken out again
   when it ends. Read and written on the domain that owns the server's root
   switch only. *)
let measurements : seen Eio.Promise.t Candidates.t = Candidates.create 4

(* The file a command resolved to before it changed is never asked about
   again. *)
let forget_earlier_files_of candidate =
  let earlier =
    Candidates.fold
      (fun (known : candidate) _ earlier ->
        if String.equal known.executable.path candidate.executable.path
           && String.equal known.model candidate.model
        then known :: earlier
        else earlier)
      measurements
      []
  in
  List.iter (Candidates.remove measurements) earlier
;;

let not_started detail =
  let seen, resolver = Eio.Promise.create () in
  Eio.Promise.resolve resolver (Error detail);
  seen
;;

let started ~sw ~env ~locate candidate =
  let seen, resolver = Eio.Promise.create () in
  forget_earlier_files_of candidate;
  Candidates.replace measurements candidate seen;
  let named = Printf.sprintf "Codex %s with %s" candidate.executable.path candidate.model in
  (* Those who wait are answered either way; a later question measures
     again. *)
  let not_kept detail =
    Candidates.remove measurements candidate;
    Eio.Promise.resolve resolver (Error detail)
  in
  Eio.Fiber.fork ~sw (fun () ->
    Log.Keeper.info "measuring %s for walks" named;
    match measure ~env ~locate candidate with
    | Error detail ->
      not_kept detail;
      Log.Keeper.warn "%s could not be measured, and nothing is kept: %s" named detail
    | Ok (Ok _ as found) ->
      Eio.Promise.resolve resolver found;
      Log.Keeper.info "measured %s" named
    | Ok (Error detail as found) ->
      Eio.Promise.resolve resolver found;
      Log.Keeper.warn
        "the measuring run of %s failed, so it carries no walk while this server lives: %s"
        named
        detail
    | exception (Eio.Cancel.Cancelled _ as cancelled) ->
      (* The root switch is ending. *)
      not_kept "the measurement was cancelled";
      raise cancelled
    (* A fiber of the root switch: what the measurement raises is its own
       failure, not the server's. It is kept like a run that failed. The
       failures of setting up this module's own part are all returned; the
       measuring run prepares each of its turns before it starts Codex in
       it, and what fails there reaches this module as a failed run. *)
    | exception failed ->
      let detail = "the measurement raised " ^ Printexc.to_string failed in
      Eio.Promise.resolve resolver (Error detail);
      Log.Keeper.warn
        "the measuring run of %s failed, so it carries no walk while this server lives: %s"
        named
        detail);
  seen
;;

(* A process that has no root switch or Eio environment yet measures
   nothing and keeps nothing, so a later call can still measure. *)
let measurement ~locate candidate =
  match Candidates.find_opt measurements candidate with
  | Some seen -> seen
  | None ->
    (match Eio_context.get_owner_root_switch_opt (), Eio_context.get_env_opt () with
     | None, (Some _ | None) -> not_started "the server's root switch is not installed"
     | Some _, None -> not_started "the server's Eio environment is not set"
     | Some sw, Some env -> started ~sw ~env ~locate candidate)
;;

type ground =
  { locate : Program.t -> (string, string) result
  ; recorded_exec_globals : unit -> string list option
  }

let server_ground =
  { locate = Program.locate; recorded_exec_globals = Runtime.codex_walk_exec_globals }
;;

let judge_on ground ~command ~model =
  match model with
  | None -> Error No_model
  | Some model ->
    let* executable = executable ~command in
    let candidate = { executable; model } in
    let seen =
      Eio_context.run_on_owner_domain (fun () -> measurement ~locate:ground.locate candidate)
    in
    (match Eio.Promise.await seen with
     | Error detail -> Error (Not_measured detail)
     | Ok observation ->
       (match ground.recorded_exec_globals () with
        | None -> Error No_recorded_exec_globals
        | Some recorded_exec_globals ->
          Judge.admit ~recorded_exec_globals observation
          |> Result.map_error (fun refusals -> Refused refusals)))
;;

let judge = judge_on server_ground
