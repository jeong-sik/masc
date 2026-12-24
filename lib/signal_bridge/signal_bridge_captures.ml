module Cron = Signal_triggers.Cron
module Cron_pulse = Signal_triggers.Cron_pulse
module Delivery = Signal_bridge_delivery
module Kind = Signal_triggers.Kind
module Lines = Signal_bridge_lines
module Programs = Signal_bridge_programs
module Source = Signal_bridge_source
module Text = Signal_triggers.Text
module Tone = Signal_triggers.Tone

let clock t = Eio.Stdenv.clock (Delivery.env t)
let longest_line = 65_536
let chunk = 4096

(* -- Sound. -- *)

let recorders env rate =
  let rate = string_of_int rate in
  let microphone = match Programs.text env [ "uname"; "-s" ] with
    | Some "Darwin" -> [ "-f"; "avfoundation"; "-i"; ":0" ]
    | Some _ | None -> [ "-f"; "alsa"; "-i"; "default" ] in
  [ [ "rec"; "-q"; "-t"; "raw"; "-r"; rate; "-e"; "signed"; "-b"; "16"; "-c"; "1"; "-" ];
    [ "arecord"; "-q"; "-t"; "raw"; "-r"; rate; "-f"; "S16_LE"; "-c"; "1" ];
    [ "ffmpeg"; "-loglevel"; "quiet" ] @ microphone @ [ "-ac"; "1"; "-ar"; rate; "-f"; "s16le"; "pipe:1" ] ]

let audio t ~rate detector =
  Eio.Switch.run (fun sw ->
      let env = Delivery.env t in
      let sound = Programs.listen env ~sw "sound needs rec (sox), arecord or ffmpeg" (recorders env rate) in
      let bytes = Tone.frame_bytes detector in
      let reader = Eio.Buf_read.of_flow ~max_size:(max chunk bytes) sound in
      let rec next told =
        match Tone.analyze detector (Eio.Buf_read.take bytes reader) with
        | None -> next told
        | Some hit ->
          let rings, told = Tone.tell told ~now:(Delivery.now t) in
          if rings then Delivery.tell t (Tone.signal hit);
          next told in
      try next Tone.none_told with End_of_file -> failwith "the recording ended")

(* -- A serial device. -- *)

let raw baud (terminal : Unix.terminal_io) =
  { terminal with
    c_ignbrk = false; c_brkint = false; c_ignpar = false; c_parmrk = false; c_inpck = false; c_istrip = false;
    c_inlcr = false; c_igncr = false; c_icrnl = false; c_ixon = false; c_ixoff = false; c_opost = false;
    c_obaud = baud; c_ibaud = baud; c_csize = 8; c_cstopb = 1; c_cread = true; c_parenb = false; c_clocal = true;
    c_isig = false; c_icanon = false; c_echo = false; c_echoe = false; c_echok = false; c_echonl = false;
    c_vmin = 1; c_vtime = 0 }

let set_up baud device =
  if not (Unix.isatty device) then failwith "this is not a serial device";
  match Unix.tcsetattr device Unix.TCSANOW (raw baud (Unix.tcgetattr device)) with
  | () -> ()
  | exception Unix.Unix_error (Unix.EINVAL, _, _) -> failwith (Printf.sprintf "it does not run at %d baud" baud)

(* Without O_NONBLOCK the call waits for the other side of the line, in a
   thread that nothing can stop. Without O_NOCTTY the device may become the
   terminal of the bridge, which then dies with it. *)
let open_device ~sw path =
  Eio_unix.Fd.of_unix ~sw ~blocking:false ~close_unix:true
    (Unix.openfile path [ Unix.O_RDONLY; Unix.O_NOCTTY; Unix.O_NONBLOCK; Unix.O_CLOEXEC ] 0)

let rec read_device input space =
  match Eio_unix.Fd.use_exn "read" input (fun device -> Unix.read device space 0 (Bytes.length space)) with
  | length -> length
  | exception Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK), _, _) ->
    Eio_unix.Fd.use_exn "wait" input Eio_unix.await_readable;
    read_device input space
  | exception Unix.Unix_error (Unix.EINTR, _, _) -> read_device input space

let serial t { Source.device; baud } =
  Eio.Switch.run (fun sw ->
      let input = open_device ~sw device in
      Eio_unix.Fd.use_exn "serial" input (set_up baud);
      let lines = Lines.create longest_line in
      let space = Bytes.create chunk in
      let tell (line : Lines.line) =
        let text = Lines.clean line.text in
        if not (line.cut || String.equal text "") && Delivery.admit t then
          Delivery.tell t (Kind.Serial_uart,
                           [ "device", `String device; "baudrate", `Int baud ] @ Lines.said text) in
      let rec next () = match read_device input space with
        | 0 -> failwith "the device was unplugged"
        | length -> List.iter tell (Lines.feed lines (Bytes.sub_string space 0 length)); next () in
      next ())

(* -- The standard input. -- *)

let without_return text =
  if String.ends_with ~suffix:"\r" text then String.sub text 0 (String.length text - 1) else text

let standard_input t ~pattern matches =
  let input = Eio.Stdenv.stdin (Delivery.env t) in
  let lines = Lines.create longest_line in
  let space = Cstruct.create chunk in
  let number = ref 0 in
  let tell (line : Lines.line) =
    incr number;
    let text = without_return (Text.decode_replace line.text) in
    if matches text then
      Delivery.must t (Kind.Stdin_pipe,
                       [ "transport", `String "stdin_pipe"; "event", `String "line_matched";
                         "line_number", `Int !number; "line", `String text; "truncated", `Bool line.cut;
                         "pattern", `String pattern ]) in
  let rec next () = match Eio.Flow.single_read input space with
    | length -> List.iter tell (Lines.feed lines (Cstruct.to_string space ~len:length)); next ()
    | exception End_of_file -> Option.iter tell (Lines.last lines) in
  next ()

(* -- Pulses. -- *)

let nanoseconds = 1e9

let pulses t schedule =
  Cron_pulse.run schedule
    { Cron_pulse.stopped = (fun () -> false);
      monotonic = (fun () -> Delivery.now t);
      local_time = (fun () -> Cron.Local_time.at (Eio.Time.now (clock t)));
      emit = (fun fields -> Delivery.send t (Kind.Cron_pulse, fields));
      delivery_failed = (fun (_ : string) -> ());
      wait = (fun ns -> Eio.Time.sleep (clock t) (float_of_int ns /. nanoseconds)) }
