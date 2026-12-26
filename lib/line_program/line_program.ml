type t = {
  send : string -> (unit, string) result;
  next_line : unit -> (string, string) result;
  stop : unit -> unit;
}

type place = { node : string; program : string }

let with_node ~built_without program =
  let is_there = try Sys.is_regular_file program with Sys_error _ -> false in
  match Executable_path.absolute_on_path "node" with
  | _ when not is_there -> Error (program ^ " is missing: this masc was built without " ^ built_without)
  | None -> Error "node is not on PATH"
  | Some node -> Ok { node; program }

let seconds_to_end = 3.

let caught act = match act () with
  | value -> Ok value
  | exception (Eio.Io _ as problem) -> Error (Printexc.to_string problem)
  | exception End_of_file -> Error "it ended"
  (* How Eio says that the system cannot run the file. *)
  | exception Failure why -> Error why
  | exception Eio.Buf_read.Buffer_limit_exceeded -> Error "it sent a line that is too long"

let start ~sw env ~longest_line command =
  let manager = Eio.Stdenv.process_mgr env in
  let its_input, questions = Eio.Process.pipe ~sw manager in
  let answers, its_output = Eio.Process.pipe ~sw manager in
  let ours () = Eio.Resource.close questions; Eio.Resource.close answers in
  let started = caught (fun () ->
      Eio.Process.spawn ~sw manager ~stdin:its_input ~stdout:its_output command) in
  Eio.Resource.close its_input;
  Eio.Resource.close its_output;
  match started with
  | Error problem -> ours (); Error problem
  | Ok child ->
    let lines = Eio.Buf_read.of_flow ~max_size:longest_line answers in
    Ok {
      send = (fun line -> caught (fun () -> Eio.Flow.copy_string (line ^ "\n") questions));
      next_line = (fun () -> caught (fun () ->
          let line = Eio.Buf_read.take_while (fun letter -> letter <> '\n') lines in
          Eio.Buf_read.char '\n' lines;
          line));
      stop = (fun () ->
          ours ();
          match Eio.Time.with_timeout (Eio.Stdenv.clock env) seconds_to_end
                  (fun () -> Ok (Eio.Process.await child)) with
          | Ok (_ : Eio.Process.exit_status) -> ()
          | Error `Timeout ->
            Eio.Process.signal child Sys.sigkill;
            ignore (Eio.Process.await child : Eio.Process.exit_status)) }
