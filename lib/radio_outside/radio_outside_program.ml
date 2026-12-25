let longest_answer = 16 * 1024 * 1024

(* The program ends with the switch at the latest. *)
let answer env command =
  Eio.Switch.run (fun sw ->
    let programs = Eio.Stdenv.process_mgr env and nowhere = Eio.Path.(Eio.Stdenv.fs env / "/dev/null") in
    let from, into = Eio.Process.pipe ~sw programs in
    let program =
      Eio.Process.spawn ~sw programs command ~stdout:into ~stdin:(Eio.Path.open_in ~sw nowhere)
        ~stderr:(Eio.Path.open_out ~sw ~create:`Never nowhere) in
    Eio.Resource.close into;
    let said = Eio.Buf_read.take_all (Eio.Buf_read.of_flow from ~max_size:longest_answer) in
    Eio.Process.await program, said)

let run env path arguments ~seconds =
  let failed why = Error (Filename.basename path ^ " " ^ why) in
  match Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) seconds (fun () -> answer env (path :: arguments)) with
  | `Exited 0, said -> Ok said
  | (`Exited _ | `Signaled _), _ -> failed "failed"
  | exception Eio.Time.Timeout -> failed "took too long"
  | exception Eio.Buf_read.Buffer_limit_exceeded -> failed "wrote too much"
  (* Eio says [Failure] when the file is there but does not execute, and passes on
     the [Unix_error] of a pipe or a fork that the system refused. *)
  | exception ((Eio.Io _ | Failure _ | Unix.Unix_error _) as error) ->
    failed ("did not run: " ^ Printexc.to_string error)
