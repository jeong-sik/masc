let longest_answer = 16 * 1024 * 1024
let longest_complaint = 500

type complaints = Unheard | Kept of Buffer.t

(* The program ends with the switch at the latest. *)
let answer env command ~stdin ~complaints read =
  Eio.Switch.run (fun sw ->
    let programs = Eio.Stdenv.process_mgr env in
    let stderr = match complaints with
      | Unheard ->
        (Eio.Path.open_out ~sw ~create:`Never Eio.Path.(Eio.Stdenv.fs env / "/dev/null")
         :> Eio.Flow.sink_ty Eio.Resource.t)
      | Kept said -> (Eio.Flow.buffer_sink said :> Eio.Flow.sink_ty Eio.Resource.t) in
    let from, into = Eio.Process.pipe ~sw programs in
    let program = Eio.Process.spawn ~sw programs command ~stdout:into ~stdin ~stderr in
    Eio.Resource.close into;
    let said = read (Eio.Buf_read.of_flow from ~max_size:longest_answer) in
    Eio.Process.await program, said)

let within env path ~seconds ~complaint act =
  let failed why = Error (Filename.basename path ^ " " ^ why) in
  match Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) seconds act with
  | `Exited 0, said -> Ok said
  | (`Exited _ | `Signaled _), _ -> failed ("failed" ^ complaint ())
  | exception Eio.Time.Timeout -> failed "took too long"
  | exception Eio.Buf_read.Buffer_limit_exceeded -> failed "wrote too much"
  (* Eio says [Failure] when the file is there but does not execute, and passes on
     the [Unix_error] of a pipe or a fork that the system refused. *)
  | exception ((Eio.Io _ | Failure _ | Sys_error _ | Unix.Unix_error _) as error) ->
    failed ("did not run: " ^ Printexc.to_string error)

let run env path arguments ~seconds =
  within env path ~seconds ~complaint:(fun () -> "") (fun () ->
    Eio.Path.with_open_in Eio.Path.(Eio.Stdenv.fs env / "/dev/null") (fun stdin ->
      answer env (path :: arguments) ~stdin ~complaints:Unheard Eio.Buf_read.take_all))

(* The words are in a file and not in a pipe, which a program that ends early
   would break. The file has no name any more when the program starts. *)
let with_words env words act =
  let name = Filename.temp_file "masc-words-" "" in
  let forget () = try Sys.remove name with Sys_error _ -> () in
  Eio.Switch.run (fun sw ->
    let stdin =
      Fun.protect ~finally:forget (fun () ->
        let file = Eio.Path.(Eio.Stdenv.fs env / name) in
        Eio.Path.save ~create:(`Or_truncate 0o600) file words;
        Eio.Path.open_in ~sw file) in
    act stdin)

let fed env ~words path arguments ~seconds read =
  let said = Buffer.create longest_complaint in
  let complaint () =
    let text = String.trim (Buffer.contents said) in
    let length = String.length text in
    let kept = min length longest_complaint in
    if text = "" then "" else ": " ^ String.sub text (length - kept) kept in
  within env path ~seconds ~complaint (fun () ->
    with_words env words (fun stdin -> answer env (path :: arguments) ~stdin ~complaints:(Kept said) read))

let feed env ~words path arguments ~seconds = fed env ~words path arguments ~seconds Eio.Buf_read.take_all

let feed_with_status env ~words path arguments ~seconds =
  let run () =
    with_words env words (fun stdin ->
      match Eio_unix.Resource.fd_opt stdin with
      | None -> Error `Unavailable
      | Some input ->
        Eio.Switch.run (fun sw ->
          let audio, send_audio = Eio_unix.pipe sw and status, send_status = Eio_unix.pipe sw in
          let silent = Eio_unix.Fd.of_unix ~sw ~close_unix:true
              (Unix.openfile "/dev/null" [ Unix.O_WRONLY; Unix.O_CLOEXEC ] 0) in
          let channel = 3 in
          let fds =
            [ 0, input, `Blocking;
              1, Eio_unix.Resource.fd send_audio, `Blocking;
              2, silent, `Blocking;
              channel, Eio_unix.Resource.fd send_status, `Blocking ] in
          let program = Eio_unix.Process.spawn_unix ~sw (Eio.Stdenv.process_mgr env) ~fds
              (path :: arguments channel) in
          Eio.Resource.close send_audio;
          Eio.Resource.close send_status;
          let all max_size flow = Eio.Buf_read.take_all (Eio.Buf_read.of_flow flow ~max_size) in
          let bytes, code = Eio.Fiber.pair (fun () -> all longest_answer audio) (fun () -> all 64 status) in
          match Eio.Process.await program with
          | `Exited 0 -> Ok bytes
          | `Exited 1 -> Error (`Refused code)
          | `Exited _ | `Signaled _ -> Error `Unavailable)) in
  match Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) seconds run with
  | result -> result
  | exception Eio.Time.Timeout -> Error `Timeout
  | exception (Eio.Io _ | Eio.Buf_read.Buffer_limit_exceeded | Failure _ | Sys_error _ | Unix.Unix_error _) ->
    Error `Unavailable

let follow env ~words path arguments ~seconds line =
  fed env ~words path arguments ~seconds (fun said -> Seq.iter line (Eio.Buf_read.lines said))
