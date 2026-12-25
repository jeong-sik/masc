module Track = Radio_station.Track

open Result.Syntax

type program = {
  key : string;
  song : Track.t;
  attempt : string;
  signal : int -> unit;
  over : unit Eio.Promise.t;
}

type t = {
  env : Eio_unix.Stdenv.base;
  sw : Eio.Switch.t;
  folder : string;
  name : string;
  turn : Eio.Mutex.t;  (** Held while a song starts or stops. *)
  mutable program : program option;  (** The last one that started, unless it was stopped. *)
}

(* -- The folder. -- *)

let others_can_look = 0o077
let others_can_write = 0o022
let can_run = 0o100

let kept path (kind : Unix.file_kind) ~closed =
  match Unix.lstat path with
  | { st_kind; st_uid; st_perm; _ } ->
    if st_kind = kind && Int.equal st_uid (Unix.geteuid ()) && Int.equal (st_perm land closed) 0 then Ok (Some st_perm)
    else Error (path ^ " is not only the station's own")
  | exception Unix.Unix_error (ENOENT, _, _) -> Ok None
  | exception Unix.Unix_error (reason, _, _) -> Error (path ^ ": " ^ Unix.error_message reason)

let there path kind ~closed =
  let* mode = kept path kind ~closed in
  Option.to_result ~none:(path ^ " is not there") mode

let create env ~sw ~folder ~name =
  let part = Filename.concat folder in
  let* (_ : Unix.file_perm) = there folder S_DIR ~closed:others_can_look in
  let* mode = there (part "soloist") S_REG ~closed:others_can_write in
  let* () = if Int.equal (mode land can_run) 0 then Error (part "soloist" ^ " cannot run") else Ok () in
  let* (_ : Unix.file_perm) = there (part "data") S_DIR ~closed:others_can_write in
  let+ (_ : Unix.file_perm option) = kept (part "cache") S_DIR ~closed:others_can_write in
  { env; sw; folder; name; turn = Eio.Mutex.create (); program = None }

(* -- One song. -- *)

let spawn t ~sw song =
  let fs = Eio.Stdenv.fs t.env and part = Filename.concat t.folder in
  let nothing = Eio.Path.(fs / "/dev/null") in
  let stdin = Eio.Path.open_in ~sw nothing and unheard = Eio.Path.open_out ~sw ~create:`Never nothing in
  Eio.Process.spawn ~sw (Eio.Stdenv.process_mgr t.env) ~cwd:Eio.Path.(fs / t.folder) ~stdin ~stdout:unheard
    ~stderr:unheard
    [ part "soloist"; "--device-name"; t.name; "--data-dir"; part "data"; "--cache-dir"; part "cache"; "--single-track";
      Track.to_string song ]

(* The program outlives the request that starts it. *)
let start t key song =
  let started, tell = Eio.Promise.create () in
  Eio.Switch.check t.sw;
  Eio.Fiber.fork_daemon ~sw:t.sw (fun () ->
    Eio.Switch.run (fun sw ->
      match spawn t ~sw song with
      | process ->
        let over, is_over = Eio.Promise.create () in
        let program = { key; song; attempt = Random_id.hex ~bytes:16; signal = Eio.Process.signal process; over } in
        t.program <- Some program;
        Eio.Promise.resolve_ok tell program;
        ignore (Eio.Process.await process : Eio.Process.exit_status);
        Eio.Promise.resolve is_over ()
      | exception error ->
        Eio.Promise.resolve_error tell ("Spotify's player did not start: " ^ Printexc.to_string error);
        (match error with
         | Eio.Io _ | Failure _ | Sys_error _ | Unix.Unix_error _ -> ()
         | _ -> raise error));
    `Stop_daemon);
  (* Whoever asked cannot give up now: a program that nobody knows would play on
     beside the next one. *)
  Eio.Cancel.protect (fun () -> Eio.Promise.await started)

let patience = 3.
let last_patience = 2.

let ends { signal; over; _ } clock =
  let within seconds =
    Result.is_ok (Eio.Time.with_timeout clock seconds (fun () -> Ok (Eio.Promise.await over))) in
  if not (Eio.Promise.is_resolved over) then begin
    signal Sys.sigterm;
    if not (within patience) then begin
      signal Sys.sigkill;
      ignore (within last_patience : bool)
    end
  end

let end_last t = Option.iter (fun program -> ends program (Eio.Stdenv.clock t.env)) t.program

(* -- What a listener's page asks for. -- *)

type playing = { attempt : string; goes_on : bool }

let plays { key; song; over; _ } ~key:wanted_key wanted =
  String.equal key wanted_key && song = wanted && not (Eio.Promise.is_resolved over)

let play t ~key song ~again =
  match (song : Track.t) with
  | Video _ | Apple_song _ | Soundcloud_song _ | Vault_file _ | Local_file _ ->
    Error (Track.to_string song ^ " is not on Spotify")
  | Spotify_song _ ->
    Eio.Mutex.use_ro t.turn (fun () ->
      match t.program with
      | Some program when not again && plays program ~key song -> Ok { attempt = program.attempt; goes_on = true }
      | Some _ | None ->
        end_last t;
        (* The last one stays the last one when this one does not start. *)
        let+ program = start t key song in
        { attempt = program.attempt; goes_on = false })

let stop t =
  Eio.Mutex.use_ro t.turn (fun () ->
    end_last t;
    t.program <- None)

let ended t =
  if not (Eio.Mutex.try_lock t.turn) then None
  else begin
    let over = Option.bind t.program (fun (program : program) ->
      if Eio.Promise.is_resolved program.over then Some program.attempt else None) in
    Eio.Mutex.unlock t.turn;
    over
  end
