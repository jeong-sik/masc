type t =
  { keeper_name : string
  ; task_id : string option
  ; id : int
  ; mutable ended : bool
  }

(* Process-local observation identity. It is not a durable tool-call ID. *)
let next_id = Atomic.make 0

let show stream what callback =
  try callback () with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Log.Dashboard.warn
      "execute stream %s callback failed keeper=%s: %s"
      what
      stream.keeper_name
      (Printexc.to_string exn)
;;

let finish stream status =
  if not stream.ended
  then (
    let record () =
      stream.ended <- true;
      show stream "end" (fun () ->
        Keeper_keepalive_signal.record_execute_stream_end
          ~keeper_name:stream.keeper_name
          ~stream_id:stream.id
          ~task_id:stream.task_id
          ~status)
    in
    match Fs_compat.execution_context () with
    | Fs_compat.Eio_fiber -> Eio.Cancel.protect record
    | Fs_compat.Non_eio -> record ())
;;

let during ~keeper_name ~task_id ~command ~unsettled run =
  let stream =
    { keeper_name; task_id; id = Atomic.fetch_and_add next_id 1; ended = false }
  in
  Fun.protect
    ~finally:(fun () -> finish stream unsettled)
    (fun () ->
       show stream "start" (fun () ->
         Keeper_keepalive_signal.record_execute_stream_start
           ~keeper_name
           ~stream_id:stream.id
           ~task_id
           ~command);
       run stream)
;;

type printer =
  { stream : t
  ; stdout : Keeper_secret_redaction.stream_state
  ; stderr : Keeper_secret_redaction.stream_state
  }

let printer stream redaction =
  { stream
  ; stdout = Keeper_secret_redaction.create_stream_state redaction
  ; stderr = Keeper_secret_redaction.create_stream_state redaction
  }
;;

let show_chunk { stream; _ } source data =
  if not (String.equal data "")
  then
    show stream "chunk" (fun () ->
      Keeper_keepalive_signal.record_execute_stream_chunk
        ~keeper_name:stream.keeper_name
        ~stream_id:stream.id
        ~stream:source
        data)
;;

let print printer = function
  | `Stdout data ->
    show_chunk printer `Stdout (Keeper_secret_redaction.redact_stream_chunk printer.stdout data)
  | `Stderr data ->
    show_chunk printer `Stderr (Keeper_secret_redaction.redact_stream_chunk printer.stderr data)
;;

let settle printer ~stdout ~stderr status =
  show_chunk printer `Stdout (Keeper_secret_redaction.redact_stream_finish printer.stdout);
  show_chunk printer `Stderr (Keeper_secret_redaction.redact_stream_finish printer.stderr);
  let { stream; _ } = printer in
  finish stream status;
  show stream "output" (fun () ->
    Keeper_keepalive_signal.record_execute_output
      ~keeper_name:stream.keeper_name
      ~task_id:stream.task_id
      ~stdout
      ~stderr
      ~status
      ~streamed:true)
;;
