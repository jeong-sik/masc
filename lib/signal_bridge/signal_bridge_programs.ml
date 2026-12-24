module Lines = Signal_bridge_lines

let longest_run = 10.
let longest_text = 16 * 1024 * 1024

let nothing () = Eio.Flow.string_source ""

(* [None] when this computer does not have the program. *)
let had act = match act () with
  | value -> Some value
  | exception Eio.Io (Eio.Process.E (Eio.Process.Executable_not_found _), _) -> None

(* What a program says about its trouble is in its exit status. *)
let start env ~sw ~into command =
  let nowhere = Eio.Path.open_out ~sw ~create:`Never Eio.Path.(Eio.Stdenv.fs env / "/dev/null") in
  Eio.Process.spawn ~sw (Eio.Stdenv.process_mgr env) ~stdin:(nothing ()) ~stdout:into ~stderr:nowhere command

let text env ?ends command =
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) longest_run (fun () ->
      Eio.Switch.run (fun sw ->
          let from, into = Eio.Process.pipe ~sw (Eio.Stdenv.process_mgr env) in
          Option.map (fun program ->
              Eio.Resource.close into;
              let said = Eio.Buf_read.take_all (Eio.Buf_read.of_flow ~max_size:longest_text from) in
              Eio.Process.await_exn ?is_success:ends program;
              Lines.clean said) (had (fun () -> start env ~sw ~into command))))

let rec one_of env missing = function
  | [] -> failwith missing
  | (command, read) :: others ->
    (match text env command with
     | Some said -> read said
     | None -> one_of env missing others)

let listen env ~sw missing commands =
  let from, into = Eio.Process.pipe ~sw (Eio.Stdenv.process_mgr env) in
  if not (List.exists (fun command -> Option.is_some (had (fun () -> start env ~sw ~into command))) commands) then
    failwith missing;
  Eio.Resource.close into;
  (from :> Eio.Flow.source_ty Eio.Resource.t)
