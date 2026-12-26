(** See [.mli] for design notes. *)

type t =
  | Path_outside_whitelist of
      { path : string
      ; for_keeper_command : bool
      }

(* The rejected path is whatever the caller asked for, and a tool argument can
   carry a newline. The logs are line-delimited JSON, so one such rejection
   became three lines: a counter read it as three events and the trailing two
   were dropped as unparseable. Seen on 2026-08-24 with
   "…/repos/masc\r slot\r storage" (#30338).

   Only the rendered message is folded. The path itself is untouched — a
   directory really can contain these bytes, and the check that rejected it
   compared the real string. *)
let one_line path =
  String.map
    (function '\n' | '\r' | '\t' -> ' ' | c -> c)
    path
;;

let to_message = function
  | Path_outside_whitelist { path; for_keeper_command = true } ->
    Printf.sprintf
      "Path blocked: %s (outside allowed directories for this keeper command)"
      (one_line path)
  | Path_outside_whitelist { path; for_keeper_command = false } ->
    Printf.sprintf "Path blocked: %s (outside allowed directories)" (one_line path)
;;

let message_prefix = function
  | Path_outside_whitelist _ -> "path blocked:"
;;

