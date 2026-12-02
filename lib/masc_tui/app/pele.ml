module Clock = Masc_tui_core.Clock
module Palette = Masc_tui_term.Palette

type format =
  | Mermaid
  | Svg
  | Graph
  | Chart

type scene = {
  format : format;
  source : string;
  max_width : int;
  font_size : int;
  now_ms : int64;
  colors : (string * string) option;
}

type crop = {
  left : float;
  top : float;
  right : float;
  bottom : float;
}

type raster = {
  width : int;
  height : int;
  crop : crop option;
}

type phase = Preparing | Loading_fonts | Rasterizing

type ending =
  | Exited of Unix.process_status
  | Killed_at_deadline
  | Cancelled

type runner = input:string -> output:string -> errors:string -> ending

type response =
  | Confirmed of string
  | Unconfirmed
  | Malformed_progress

let protocol_version = 2
let protocol_receipt = Printf.sprintf "masc-pele-protocol:%d" protocol_version
let receipt_frame = protocol_receipt ^ "\n"
let default_timeout_s = 10.0

let phase_codes = [ '\001', Preparing; '\002', Loading_fonts; '\003', Rasterizing ]

type tail = Between_frames | Partial_frame | Pixels_at of int

type prefix =
  | Awaiting_receipt
  | Wrong_receipt
  | Invalid_frame
  | Frame_prefix of phase list * tail

let prefix_buffer ~progress =
  let control_width = if progress then 2 * List.length phase_codes + 1 else 0 in
  Bytes.create (String.length receipt_frame + control_width)

let read_prefix read bytes offset =
  let rec loop offset =
    let remaining = Bytes.length bytes - offset in
    if remaining = 0 then offset
    else match read bytes offset remaining with
      | 0 -> offset
      | n -> loop (offset + n)
  in
  loop offset

let parse_prefix ~progress bytes len =
  let width = String.length receipt_frame in
  if len < width then Awaiting_receipt
  else if not (String.equal (Bytes.sub_string bytes 0 width) receipt_frame) then Wrong_receipt
  else if not progress then Frame_prefix ([], Pixels_at width)
  else
    let rec frames offset left rev_phases =
      let finish tail = Frame_prefix (List.rev rev_phases, tail) in
      if offset = len then finish Between_frames
      else if Bytes.get bytes offset <> '\000' then finish (Pixels_at offset)
      else if left = 0 then Invalid_frame
      else if offset + 1 = len then finish Partial_frame
      else match List.assoc_opt (Bytes.get bytes (offset + 1)) phase_codes with
        | None -> Invalid_frame
        | Some phase -> frames (offset + 2) (left - 1) (phase :: rev_phases)
    in
    (* The receipt itself confirms the request was decoded. Older protocol-2
       helpers only reach this observable phase. *)
    frames width (List.length phase_codes) [Preparing]

let forward_progress report =
  let latest = ref None in
  fun phase ->
    (* Constructors are in stage order. A repeated or older frame is an
       observation we already made. *)
    if Option.fold ~none:true ~some:(fun seen -> compare phase seen > 0) !latest
    then begin
      latest := Some phase;
      report phase
    end

let hex_of_rgb rgb =
  Printf.sprintf "#%02x%02x%02x" (Palette.red rgb) (Palette.green rgb)
    (Palette.blue rgb)

let colors_of_palette palette =
  (hex_of_rgb (Palette.foreground palette), hex_of_rgb (Palette.background palette))

let read_response ~pixels ~on_progress path =
  let progress = Option.is_some on_progress in
  let bytes = prefix_buffer ~progress in
  In_channel.with_open_bin path (fun input ->
      let len = read_prefix (In_channel.input input) bytes 0 in
      match parse_prefix ~progress bytes len with
      | Awaiting_receipt | Wrong_receipt -> Unconfirmed
      | Invalid_frame -> Malformed_progress
      | Frame_prefix (phases, tail) ->
          Option.iter (fun report -> List.iter report phases) on_progress;
          match tail with
          | Partial_frame -> Malformed_progress
          | Between_frames -> Confirmed ""
          | Pixels_at offset ->
              if not pixels then Confirmed ""
              else begin
                In_channel.seek input (Int64.of_int offset);
                Confirmed (In_channel.input_all input)
              end)

let unconfirmed_error detail =
  let hint =
    "Pele helper did not confirm a compatible rendering protocol; install it from the TUI source with scripts/install-pele.sh"
  in
  if String.equal detail "" then hint else hint ^ ": " ^ detail

let scene ~format ~max_width ~font_size ~now_ms ~colors source =
  { format; source; max_width; font_size; now_ms; colors }

let resolve_executable ?(getenv = Sys.getenv_opt)
    ?(executable_name = Sys.executable_name) executable =
  if String.equal (String.trim executable) "" || String.contains executable '/'
  then executable
  else
    let from_path = Executable_path.absolute_on_path ~getenv executable in
    match from_path with
    | Some found -> found
    | None -> (
        let sibling =
          if
            String.equal (String.trim executable_name) ""
            || Filename.is_implicit executable_name
          then None
          else
            let candidate =
              Filename.concat (Filename.dirname executable_name) executable
            in
            if Executable_path.regular_file_is_executable candidate then
              Some candidate
            else None
        in
        match sibling with
        | Some found -> found
        | None -> (
            match getenv "HOME" with
            | Some home when not (String.equal (String.trim home) "") ->
                let candidate =
                  Filename.concat
                    (Filename.concat (Filename.concat home ".local") "bin")
                    executable
                in
                if Executable_path.regular_file_is_executable candidate then
                  candidate
                else executable
            | Some _ | None -> executable))

let command_runner ?(executable = "masc-pele") ~run ~input ~output ~errors =
  run
    (Printf.sprintf "%s < %s > %s 2> %s" (Filename.quote executable)
       (Filename.quote input) (Filename.quote output) (Filename.quote errors))

let kill_and_reap pid =
  (match Unix.kill pid Sys.sigkill with
   | () -> ()
   | exception Unix.Unix_error _ -> ());
  let rec reap () =
    match Unix.waitpid [] pid with
    | _, _ -> ()
    | exception Unix.Unix_error (Unix.EINTR, _, _) -> reap ()
    | exception Unix.Unix_error _ -> ()
  in
  reap ()

let safe_close_fd fd =
  match Unix.close fd with
  | () -> ()
  | exception Unix.Unix_error _ -> ()

let effective_timeout timeout_s =
  if timeout_s = 0. then None
  else Some (if Float.is_finite timeout_s && timeout_s > 0. then timeout_s
             else default_timeout_s)

let process_runner ?(executable = "masc-pele") ?(timeout_s = default_timeout_s)
    ?clock ?(cancelled = fun () -> false) ?on_progress () ~input ~output ~errors =
  if cancelled () then Cancelled
  else
    let resolved = resolve_executable executable in
    let with_file path flags fn =
      let descriptor = Unix.openfile path flags 0o600 in
      Fun.protect ~finally:(fun () -> safe_close_fd descriptor) (fun () -> fn descriptor)
    in
    let pid =
      with_file input [ Unix.O_RDONLY; Unix.O_CLOEXEC ] (fun stdin_fd ->
          with_file output [ Unix.O_WRONLY; Unix.O_TRUNC; Unix.O_CLOEXEC ]
            (fun stdout_fd ->
              with_file errors [ Unix.O_WRONLY; Unix.O_TRUNC; Unix.O_CLOEXEC ]
                (fun stderr_fd ->
                  Unix.create_process resolved [| resolved |] stdin_fd
                    stdout_fd stderr_fd)))
    in
    let started_at = Clock.Mono.now () in
    let timeout = effective_timeout timeout_s in
    let sleep_step step_s =
      match clock with
      | Some clk -> Eio.Time.sleep clk step_s
      | None -> Unix.sleepf step_s
    in
    let rec wait observe poll_s =
      if cancelled () then begin
        kill_and_reap pid;
        Cancelled
      end
      else begin
        let now = Clock.Mono.now () in
        observe now;
        match Unix.waitpid [ Unix.WNOHANG ] pid with
        | 0, _ ->
            (* Comparing elapsed seconds avoids converting a large finite
               preference to an overflowing absolute nanosecond deadline. *)
            let remaining = Option.fold ~none:poll_s
                ~some:(fun seconds -> seconds -. Clock.Mono.seconds_since now ~since:started_at)
                timeout in
            if remaining <= 0. then begin
              kill_and_reap pid;
              Killed_at_deadline
            end else begin
              sleep_step (Float.min poll_s remaining);
              wait observe (Float.min 0.025 (poll_s *. 1.5))
            end
        | _, (Unix.WSTOPPED _ as status) ->
            kill_and_reap pid;
            Exited status
        | _, ((Unix.WEXITED _ | Unix.WSIGNALED _) as status) -> Exited status
        | exception Unix.Unix_error (Unix.EINTR, _, _) -> wait observe poll_s
      end
    in
    let with_progress report =
      with_file output [ Unix.O_RDONLY; Unix.O_CLOEXEC ] (fun fd ->
          let report = forward_progress report in
          let bytes = prefix_buffer ~progress:true in
          let used = ref 0 in
          let next_sample = ref started_at in
          let done_reading = ref false in
          let rec read bytes pos length =
            match Unix.read fd bytes pos length with
            | count -> count
            | exception Unix.Unix_error (Unix.EINTR, _, _) -> read bytes pos length
          in
          let observe now =
            if not !done_reading && Clock.Mono.compare now !next_sample >= 0 then begin
              next_sample := Clock.Mono.after_ms now 150;
              used := read_prefix read bytes !used;
              match parse_prefix ~progress:true bytes !used with
              | Awaiting_receipt -> ()
              | Wrong_receipt | Invalid_frame -> done_reading := true
              | Frame_prefix (phases, tail) ->
                  List.iter report phases;
                  done_reading := List.mem Rasterizing phases ||
                    (match tail with Pixels_at _ -> true | Partial_frame | Between_frames -> false)
            end
          in
          wait observe 0.005)
    in
    try (match on_progress with
      | Some report -> with_progress report
      | None -> wait (fun _ -> ()) 0.005)
    with
    | Eio.Cancel.Cancelled _ as ex ->
        Eio.Cancel.protect (fun () -> kill_and_reap pid);
        raise ex
    | ex ->
        kill_and_reap pid;
        raise ex

let cache_dir ~base_path =
  let dir =
    Filename.concat
      (Filename.concat (Common.masc_dir_from_base_path ~base_path) "cache")
      "pele"
  in
  try
    Fs_compat.mkdir_p dir;
    dir
  with Sys_error _ | Unix.Unix_error _ -> Filename.get_temp_dir_name ()

let render ~cache_dir ?timeout_s ?clock ?(cancelled = fun () -> false) ?on_progress ?raster
    ?runner { format; source; max_width; font_size; now_ms; colors } =
  if cancelled () then Error "Pele was cancelled"
  else
  let on_progress = Option.map forward_progress on_progress in
  let run_helper =
    match runner with
    | Some r -> r
    | None -> process_runner ?timeout_s ?clock ~cancelled ?on_progress ()
  in
  let paths = ref [] in
  let temporary suffix =
    let path = Filename.temp_file ~temp_dir:cache_dir "pele-" suffix in
    paths := path :: !paths;
    path
  in
  let cleanup () =
    List.iter
      (fun path -> try Sys.remove path with Sys_error _ -> ())
      !paths
  in
  let max_stderr_bytes = 2048 in
  let read_diagnostic path =
    let raw, truncated =
      In_channel.with_open_bin path (fun ch ->
          let buf = Bytes.create (max_stderr_bytes + 1) in
          let rec fill off =
            if off >= Bytes.length buf then (off, true)
            else
              match In_channel.input ch buf off (Bytes.length buf - off) with
              | 0 -> (off, false)
              | n -> fill (off + n)
          in
          let len, trunc = fill 0 in
          let keep = Int.min len max_stderr_bytes in
          (Bytes.sub_string buf 0 keep, trunc || len > max_stderr_bytes))
    in
    let collapsed = Buffer.create (String.length raw) in
    String.iter
      (function
        | '\n' | '\r' | '\t' -> Buffer.add_char collapsed ' '
        | ch -> Buffer.add_char collapsed ch)
      raw;
    let clean =
      String.trim
        (Masc_tui_term.Grapheme.sanitize_controls (Buffer.contents collapsed))
    in
    if truncated then if String.equal clean "" then "…" else clean ^ "…"
    else clean
  in
  Fun.protect ~finally:cleanup (fun () ->
      try
        let input = temporary ".json" in
        let output = temporary ".png" in
        let errors = temporary ".err" in
        let format_str =
          match format with
          | Mermaid -> "mermaid"
          | Svg -> "svg"
          | Graph -> "graph"
          | Chart -> "chart"
        in
        let fields =
          [
            ("protocol", `Int protocol_version);
            ("format", `String format_str);
            ("source", `String source);
            ("maxWidth", `Int max_width);
            ("fontSize", `Int font_size);
            ("now", `Intlit (Int64.to_string now_ms));
          ]
        in
        let fields = if Option.is_some on_progress then ("progress", `Bool true) :: fields else fields in
        let fields =
          match raster with
          | None -> fields
          | Some { width; height; crop } ->
              let geometry =
                [ ("width", `Int width); ("height", `Int height) ]
              in
              let geometry =
                match crop with
                | None -> geometry
                | Some { left; top; right; bottom } ->
                    ( "crop",
                      `Assoc
                        [
                          ("left", `Float left);
                          ("top", `Float top);
                          ("right", `Float right);
                          ("bottom", `Float bottom);
                        ] )
                    :: geometry
              in
              ("raster", `Assoc geometry) :: fields
        in
        let fields =
          match colors with
          | None -> fields
          | Some (foreground, background) ->
              ( "colors",
                `Assoc
                  [
                    ("foreground", `String foreground);
                    ("background", `String background);
                  ] )
              :: fields
        in
        Out_channel.with_open_bin input (fun channel ->
            Yojson.Safe.to_channel channel (`Assoc fields));
        match run_helper ~input ~output ~errors with
        | Exited (Unix.WEXITED code) -> (
            match code, read_response ~pixels:(code = 0) ~on_progress output with
            | 0, Confirmed png ->
                if String.length png = 0 then Error "Pele produced no image"
                else Ok png
            | 0, Unconfirmed -> Error (unconfirmed_error "")
            | _, Malformed_progress -> Error "Pele returned a malformed progress frame"
            | code, Confirmed _ ->
                let detail = read_diagnostic errors in
                if String.equal detail "" then
                  Error (Printf.sprintf "Pele exited %d" code)
                else Error (Printf.sprintf "Pele exited %d: %s" code detail)
            | code, Unconfirmed ->
                let detail = read_diagnostic errors in
                let detail =
                  if String.equal detail "" then Printf.sprintf "exit %d" code
                  else Printf.sprintf "exit %d: %s" code detail
                in
                Error (unconfirmed_error detail))
        | Exited (Unix.WSIGNALED signal | Unix.WSTOPPED signal) ->
            Error (Printf.sprintf "Pele ended on signal %d" signal)
        | Killed_at_deadline ->
            let message = "Pele was killed at its deadline" in
            let limit = match runner with
              | Some _ -> None
              | None -> effective_timeout (Option.value ~default:default_timeout_s timeout_s)
            in
            Error (match limit with
              | None -> message
              | Some seconds -> Printf.sprintf "%s (%g s)" message seconds)
        | Cancelled -> Error "Pele was cancelled"
      with
      | Eio.Cancel.Cancelled _ as ex -> raise ex
      | Unix.Unix_error (Unix.ENOENT, "create_process", _) ->
          Error "masc-pele is not installed; run scripts/install-pele.sh"
      | Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)
      | Sys_error detail -> Error detail)
