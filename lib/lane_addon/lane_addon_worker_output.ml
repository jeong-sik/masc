type worker =
  | Container of Lane_addon_types.runtime
  | Host_process

let worker_to_string = function
  | Container runtime -> Lane_addon_types.runtime_to_string runtime
  | Host_process -> "host_process"

type origin = {
  installation_id : string;
  instance_id : string;
  worker : worker;
}

let max_line_bytes = 4096

let details origin ~dropped_bytes =
  `Assoc [
    "installation_id", `String origin.installation_id;
    "instance_id", `String origin.instance_id;
    "worker", `String (worker_to_string origin.worker);
    "stream", `String "stderr";
    "dropped_bytes", `Int dropped_bytes;
  ]

(* The priority a line names for itself, as sd-daemon(3) writes one: the line
   begins with "<N>", N a syslog priority from 0 to 7. The wording of a line
   never sets its level, so any other line is information. *)
let split_priority line =
  if String.length line >= 3 && Char.equal line.[0] '<' && Char.equal line.[2] '>' then
    let rest = String.sub line 3 (String.length line - 3) in
    match line.[1] with
    | '0' .. '3' -> Log.Error, rest
    | '4' -> Log.Warn, rest
    | '5' | '6' -> Log.Info, rest
    | '7' -> Log.Debug, rest
    | _ -> Log.Info, line
  else Log.Info, line

(* The line is the message, after the installation so the console line
   names its worker too. Redaction and UTF-8 repair of a line cut inside a
   character happen where every entry is published (Log.Ring.push). *)
let emit origin ~dropped_bytes line =
  let level, line = split_priority line in
  Log.LaneAddon.emit level ~details:(details origin ~dropped_bytes)
    (Printf.sprintf "%s: %s" origin.installation_id line)

type pending = { kept : Buffer.t; mutable dropped : int }

let add pending text ~pos ~len =
  let room = max_line_bytes - Buffer.length pending.kept in
  let taken = Int.min room len in
  Buffer.add_substring pending.kept text pos taken;
  pending.dropped <- pending.dropped + (len - taken)

let flush origin pending =
  let length = Buffer.length pending.kept in
  let line =
    if length > 0 && Char.equal (Buffer.nth pending.kept (length - 1)) '\r'
    then Buffer.sub pending.kept 0 (length - 1)
    else Buffer.contents pending.kept in
  if not (String.equal line "" && pending.dropped = 0) then
    emit origin ~dropped_bytes:pending.dropped line;
  Buffer.clear pending.kept;
  pending.dropped <- 0

let rec split origin pending text ~pos =
  let total = String.length text in
  if pos < total then
    match String.index_from_opt text pos '\n' with
    | None -> add pending text ~pos ~len:(total - pos)
    | Some newline ->
        add pending text ~pos ~len:(newline - pos);
        flush origin pending;
        split origin pending text ~pos:(newline + 1)

let drain origin source =
  let pending = { kept = Buffer.create 256; dropped = 0 } in
  let chunk = Cstruct.create 4096 in
  let rec loop () =
    match Eio.Flow.single_read source chunk with
    | 0 -> ()
    | count ->
        split origin pending (Cstruct.to_string ~len:count chunk) ~pos:0;
        loop ()
    | exception (End_of_file | Eio.Io _ | Unix.Unix_error _ | Invalid_argument _) -> ()
  in
  loop ();
  flush origin pending
