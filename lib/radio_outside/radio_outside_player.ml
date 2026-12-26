module Laws = Radio_player_laws
module Track = Radio_station.Track

open Result.Syntax

type program = {
  key : string;
  song : string;
  attempt : string;
  child : Eio_unix.Process.ty Eio.Process.t;
  mutable exited : bool;
}

type t = {
  env : Eio_unix.Stdenv.base;
  sw : Eio.Switch.t;
  folder : string;
  name : string;
  turn : Eio.Mutex.t;
  mutable program : program option;
}

(* [lstat] observes the entry itself, including a dangling symlink. *)
let inspect path part =
  let seen, reason =
    match Unix.lstat path with
    | { st_kind; st_uid; st_perm; _ } ->
      let owner = Int.equal st_uid (Unix.geteuid ()) in
      let writable = st_perm land 0o022 <> 0 in
      let entry = match st_kind with
        | S_DIR -> Laws.Directory (owner, st_perm land 0o077 = 0, writable)
        | S_REG -> Laws.Regular (owner, st_perm land 0o100 <> 0, writable)
        | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK -> Laws.Other in
      entry, "not a private player entry"
    | exception Unix.Unix_error (ENOENT, _, _) -> Laws.Absent, "missing player entry"
    | exception Unix.Unix_error (e, _, _) -> Laws.Unreadable, Unix.error_message e in
  if Laws.allowed part seen then Ok () else Error (path ^ ": " ^ reason)

let check_folder folder =
  let part = Filename.concat folder in
  let* () = inspect folder Laws.Pairing in
  let* () = inspect (part "soloist") Laws.Executable in
  let* () = inspect (part "data") Laws.Data in
  inspect (part "cache") Laws.Cache

let create env ~sw ~folder ~name =
  let folder = if Filename.is_relative folder then Filename.concat (Sys.getcwd ()) folder else folder in
  let+ () = check_folder folder in
  { env; sw; folder; name; turn = Eio.Mutex.create (); program = None }

let observed t =
  Option.map (fun (p : program) ->
    { Laws.process = p; segment = p.key; recording = p.song; attempt = p.attempt; exited = p.exited })
    t.program

let await_exit p =
  ignore (Eio.Process.await p.child : Eio.Process.exit_status);
  p.exited <- true

(* Only the TERM grace period is bounded. Never forget a process or launch
   the next one on the strength of a signal that has merely been sent. *)
let stop_child t p =
  Eio.Process.signal p.child Sys.sigterm;
  match Eio.Time.with_timeout (Eio.Stdenv.clock t.env) 3. (fun () -> Ok (await_exit p)) with
  | Ok () -> ()
  | Error `Timeout ->
    Eio.Process.signal p.child Sys.sigkill;
    await_exit p

let spawn t song =
  let fs = Eio.Stdenv.fs t.env and part = Filename.concat t.folder in
  let nothing = Eio.Path.(fs / "/dev/null") in
  Eio.Switch.run (fun sw ->
    let stdin = Eio.Path.open_in ~sw nothing and unheard = Eio.Path.open_out ~sw ~create:`Never nothing in
    Eio.Process.spawn ~sw:t.sw (Eio.Stdenv.process_mgr t.env) ~cwd:Eio.Path.(fs / t.folder) ~stdin
      ~stdout:unheard ~stderr:unheard
      [ part "soloist"; "--device-name"; t.name; "--data-dir"; part "data"; "--cache-dir"; part "cache";
        "--single-track"; song ])

type playing = { attempt : string; goes_on : bool }

let start t key song =
  let* () = check_folder t.folder in
  let attempt = Random_id.hex ~bytes:16 in
  (* Closing the page cannot lose a started child. The station switch owns
     the process, the daemon only observes its exit for non-blocking polls. *)
  Eio.Cancel.protect (fun () ->
    match Eio.Switch.get_error t.sw with
    | Some error -> Error (Printexc.to_string error)
    | None ->
      match spawn t song with
      | child ->
        let program = { key; song; attempt; child; exited = false } in
        t.program <- Some program;
        Eio.Fiber.fork_daemon ~sw:t.sw (fun () -> await_exit program; `Stop_daemon);
        Ok { attempt; goes_on = false }
      | exception ((Eio.Io _ | Failure _ | Sys_error _ | Unix.Unix_error _) as error) ->
        Error ("Spotify's player did not start: " ^ Printexc.to_string error))

let play t ~key song ~again =
  let uri = Track.to_string song in
  let spotify = match (song : Track.t) with
    | Spotify_song _ -> Some uri
    | Video _ | Apple_song _ | Soundcloud_song _ | Vault_file _ | Local_file _ -> None in
  Eio.Mutex.use_ro t.turn (fun () ->
    match Eio.Switch.get_error t.sw with
    | Some error -> Error (Printexc.to_string error)
    | None ->
      match Laws.play (observed t) key spotify again with
      | Unsupported -> Error (uri ^ " is not on Spotify")
      | Keep attempt -> Ok { attempt; goes_on = true }
      | Start -> start t key uri
      | Replace old -> stop_child t old; start t key uri)

let stop t =
  Eio.Mutex.use_ro t.turn (fun () ->
    Option.iter (stop_child t) t.program;
    t.program <- None)

let ended t =
  if not (Eio.Mutex.try_lock t.turn) then None
  else Fun.protect ~finally:(fun () -> Eio.Mutex.unlock t.turn)
    (fun () -> Laws.ended (observed t))
