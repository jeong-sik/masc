(* Docker itself can exit 1 when it never ran the command. A command such
   as rg also returns 1 as an answer. Where that distinction matters the
   shell reports the guest code after waiting, then exits with printf's
   status. Even a well-formed suffix cannot override a failed transport. *)
type t = Direct of string list | Framed of string list

let prefix = "\x1emasc-read-v1:"
let suffix = "\x1e"

let wrapper =
  {|if (exec "$@"); then code=0; else code=$?; fi; printf '|}
  ^ prefix ^ "%d" ^ suffix ^ {|' "$code" >&2|}

let prepare ~exits argv =
  (* The CLI sends a JSON argv. A replacement character can name another
     file. This constraint applies to the arguments only, never the output. *)
  if not (List.for_all (fun arg ->
      String.is_valid_utf_8 arg && not (String.contains arg '\000')) argv)
  then Error "docker_read_failed: arguments must be UTF-8 without NUL"
  (* POSIX sh also reports 126/127 on exec failure and statuses above
     128 on signal termination. Such values cannot prove an answer. *)
  else if List.exists (fun (code, _) -> code = 126 || code = 127 || code > 128) exits then
    Error "docker_read_failed: guest exit overlaps shell failure or signal status"
  else if List.exists (fun (code, _) -> code <> 0) exits then
    (* Quoting does not stop a shell builtin from treating the program as
       an option to exec. POSIX shells disagree about [exec --]. *)
    (match argv with
     | program :: _ when program <> "" && not (String.starts_with ~prefix:"-" program) ->
       Ok (Framed ("sh" :: "-c" :: wrapper :: "masc-read" :: argv))
     | [] | _ :: _ -> Error "docker_read_failed: framed read requires an executable name or path")
  else Ok (Direct argv)

let argv = function Direct args | Framed args -> args

let parse_status frame =
  let length = String.length frame - String.length prefix - String.length suffix in
  if length <= 0 || not (String.starts_with ~prefix frame) then None
  else
    let digits = String.sub frame (String.length prefix) length in
    match int_of_string_opt digits with
    | Some n when n >= 0 && n <= 255 && String.equal (string_of_int n) digits -> Some n
    | Some _ | None -> None

let observe delivery ~status ~stderr =
  match delivery with
  | Direct _ -> Ok (status, stderr)
  | Framed _ ->
    match status with
    | Unix.WEXITED 0 ->
      (match Keeper_sandbox_remote_stderr.split_final_trailer stderr with
       | Error detail -> Error detail
       | Ok (payload, frame) ->
         match parse_status frame with
         | None -> Error "invalid guest read status"
         | Some code -> Ok (Unix.WEXITED code, payload))
    | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ ->
      Error ("Docker did not confirm guest execution: " ^ Process_exit_text.label status)
