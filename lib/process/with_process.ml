(** Exception-safe subprocess stdout capture.

    SSOT for the argv subprocess + drain + close pattern.  Extracted
    in the post-#8543 hardening (#8538) so every call site uses the same
    error-path close semantics.

    Why not [Fun.protect]?  Its finally-callback gets its exception wrapped
    in [Fun.Finally_raised], which masks the original exception that matters
    to callers.  Manual [try/with] lets [Eio.Cancel.Cancelled] and other
    in-flight exceptions propagate unchanged.

    Why swallow close errors?  Per ocaml/ocaml#2447, [close_process_*] may
    raise [Failure "equal: abstract value"] when called on already-closed
    channels.  The close is best-effort; the primary contract is fd reclaim. *)

type process_guard = { run : 'a. (unit -> 'a) -> 'a }

let default_process_guard = { run = (fun f -> f ()) }
let process_guard : process_guard Atomic.t = Atomic.make default_process_guard
let set_process_guard guard = Atomic.set process_guard guard
let reset_process_guard_for_testing () = Atomic.set process_guard default_process_guard
let with_process_guard f = (Atomic.get process_guard).run f

let status_to_string = function
  | Unix.WEXITED code -> Printf.sprintf "exited(%d)" code
  | Unix.WSIGNALED signal -> Printf.sprintf "signaled(%d)" signal
  | Unix.WSTOPPED signal -> Printf.sprintf "stopped(%d)" signal

let status_phrase = function
  | Unix.WEXITED code -> Printf.sprintf "exited with %d" code
  | Unix.WSIGNALED signal -> Printf.sprintf "was killed by signal %d" signal
  | Unix.WSTOPPED signal -> Printf.sprintf "was stopped by signal %d" signal

let close_best_effort ic =
  try let _ = (Unix.close_process_in ic : Unix.process_status) in ()
  with Unix.Unix_error _ | Sys_error _ | Failure _ -> ()

let with_process_args_in prog argv f =
  with_process_guard (fun () ->
      let ic = Unix.open_process_args_in prog argv in
      match f ic with
      | result ->
          let status = Unix.close_process_in ic in
          (result, status)
      | exception exn ->
          close_best_effort ic;
          raise exn)

let drain_lines ic =
  let rec loop acc =
    match input_line ic with
    | line -> loop (line :: acc)
    | exception End_of_file -> List.rev acc
  in
  loop []
