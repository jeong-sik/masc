open Masc_tui_store

type launch =
  | Workbench of (int * int) option
  | Studio_file of string * (int * int) option
  | Import_midi of string
  | Score of { bundle : string; index : int; cell_pixels : int * int }

let executable_name = "masc-alphatex"

(* Folder names inside [.masc/music] that the viewer's [--project-root] and
   [--session-root] flags take. *)
let projects_dirname = "projects"
let sessions_dirname = "sessions"

let score_needs_kitty =
  "/score requires Kitty graphics and measured terminal cell dimensions \
   (Ghostty, Kitty or WezTerm)"

let executable () =
  match Executable_path.absolute_on_path executable_name with
  | Some path -> Ok path
  | None ->
      Error
        (Printf.sprintf
           "%s is not installed; in a masc source checkout of the server's version, \
            run scripts/install-alphatex.sh"
           executable_name)

let lane_executable ~base_path ~executable ~selected
    (cap : Masc_tui_protocol.Wire_music.capabilities) =
  let admitted (id, incarnation) =
    (* Native Lane v1 uses the instance id as the guarded incarnation,
       as do the existing TUI operator actions. *)
    String.equal id incarnation
    && Option.fold ~none:true ~some:(String.equal id) selected in
  match cap.revision with
  | None -> Error "The MASC server cannot open Music Studio: its build has none, or it finds no Node.js"
  | Some _ when not (List.exists admitted cap.lanes) ->
      Error "Music Studio Lane is unavailable. Check Runtime → Add-ons"
  | Some revision ->
      (try
         if not (String.equal cap.base_path (Unix.realpath base_path)
                 && String.equal cap.masc_root (Unix.realpath (Common.masc_dir_from_base_path ~base_path)))
         then Error "The connected server and local Music Studio use different workspaces"
         else
           let path = Unix.realpath executable in
           if String.equal (Filename.basename path) "viewer.mjs"
              && String.equal (Filename.basename (Filename.dirname path)) revision
           then Ok path
           else Error "The local music programs are not of the server's revision; run scripts/install-alphatex.sh of its source"
       with Unix.Unix_error (err, fn, _) -> Error (fn ^ ": " ^ Unix.error_message err))

let args ~base_path launch =
  let with_roots arguments =
    match base_path with
    | Error why -> Error (Workspace_root.error_message why)
    | Ok base_path ->
        let music_dir =
          Filename.concat
            (Common.masc_dir_from_base_path ~base_path)
            Common.tui_music_dirname
        in
        Ok
          (arguments
             [
               "--project-root";
               Filename.concat music_dir projects_dirname;
               "--session-root";
               Filename.concat music_dir sessions_dirname;
             ])
  in
  let dimensions = function
    | None -> []
    | Some (width, height) -> ["--cell-width"; string_of_int width; "--cell-height"; string_of_int height]
  in
  match launch with
  | Workbench cell_pixels ->
      with_roots (fun roots -> "--music" :: (roots @ dimensions cell_pixels))
  | Studio_file (path, cell_pixels) ->
      with_roots (fun roots ->
          "--studio-file" :: path :: (roots @ dimensions cell_pixels))
  | Import_midi path -> with_roots (fun roots -> "--midi-file" :: path :: roots)
  | Score { bundle; index; cell_pixels = (width, height) } ->
      Ok
        [
          "--bundle";
          bundle;
          "--index";
          string_of_int index;
          "--cell-width";
          string_of_int width;
          "--cell-height";
          string_of_int height;
        ]

let midi_audio_args ~midi_path ~wav_path =
  [ "--midi-file"; midi_path; "--audio"; wav_path ]

let is_regular_file path =
  match Unix.stat path with
  | { Unix.st_kind = Unix.S_REG; _ } -> true
  | {
      Unix.st_kind =
        Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO
        | Unix.S_SOCK;
      _;
    } ->
      false
  | exception Unix.Unix_error _ -> false

let remove_quietly path =
  match Sys.remove path with
  | () -> ()
  | exception Sys_error _ -> ()

let write_bundle path sources =
  Out_channel.with_open_bin path (fun channel ->
      Yojson.Safe.to_channel channel
        (`Assoc
          [ ("sources", `List (List.map (fun source -> `String source) sources)) ]))

(* The file is created with owner-only permissions and removed when [k]
   returns or raises. *)
let with_score_bundle sources k =
  match
    Filename.temp_file ~temp_dir:(Runtime_process_folder.temp_dir ()) "score-" ".json"
  with
  | exception Sys_error detail -> Error detail
  | path ->
      Fun.protect
        ~finally:(fun () -> remove_quietly path)
        (fun () ->
          match write_bundle path sources with
          | () -> k path
          | exception Sys_error detail -> Error detail)

let with_launch ~cell_pixels program k =
  match program with
  | Cmd.Music_lane _ | Cmd.Music_workbench -> k (Workbench cell_pixels)
  | Cmd.Music_open_file path ->
      if is_regular_file path then k (Studio_file (path, cell_pixels))
      else Error (Printf.sprintf "Music file not found: %s" path)
  | Cmd.Music_import_midi path ->
      if is_regular_file path then k (Import_midi path)
      else Error (Printf.sprintf "MIDI file not found: %s" path)
  | Cmd.Score_view { sources; index } -> (
      match cell_pixels with
      | None -> Error score_needs_kitty
      | Some cell_pixels ->
          with_score_bundle sources (fun bundle ->
              k (Score { bundle; index; cell_pixels })))

(* The TUI points its own fd 2 at a log file for the whole run, so a viewer
   that inherits it writes its error where the operator never looks. The
   viewer's stderr goes to a temp file instead. When the viewer exits, the
   text is copied to this process's stderr, which is that log file, and the
   last line of it ends a failure message. *)
let stderr_detail_limit = 200

let unix_error_message error fn =
  Printf.sprintf "%s: %s" fn (Unix.error_message error)

let close_quietly fd =
  match Unix.close fd with
  | () -> ()
  | exception Unix.Unix_error _ -> ()

(* The last non-blank line, with control bytes blanked so a stray escape
   sequence cannot move the terminal's cursor, cut at a scalar boundary. *)
let last_line text =
  let blank_control c =
    if Char.code c < 0x20 || Char.code c = 0x7f then ' ' else c
  in
  let non_blank line = not (String.equal (String.trim line) "") in
  match List.rev (List.filter non_blank (String.split_on_char '\n' text)) with
  | [] -> None
  | line :: _ ->
      let cleaned =
        String_util.sanitize_utf8 (String.map blank_control (String.trim line))
      in
      let shown =
        String_util.utf8_prefix ~max_bytes:stderr_detail_limit cleaned
      in
      Some
        (if String.length shown < String.length cleaned then shown ^ "…"
         else shown)

let with_detail message text =
  match last_line text with
  | None -> message
  | Some line -> Printf.sprintf "%s: %s" message line

let read_stderr stderr_path =
  match In_channel.with_open_bin stderr_path In_channel.input_all with
  | text -> text
  | exception Sys_error _ -> ""

(* A clean exit raises no toast, so the log is the only place left for a
   notice such as the path where the viewer kept edits it could not save. *)
let replay_stderr text =
  if not (String.equal text "") then (
    let line_end = if String.ends_with ~suffix:"\n" text then "" else "\n" in
    match
      prerr_string (executable_name ^ " stderr:\n" ^ text ^ line_end);
      flush stderr
    with
    | () -> ()
    | exception Sys_error _ -> ())

(* A previous companion can ignore this environment entry. The active host
   resolves TOML overrides and projects colors exactly as its presenter does. *)
let viewer_environment ((theme : Masc_tui_core.Theme.t), depth) =
  let module Color = Masc_tui_term.Color in
  let level, color, raster = match (depth : Color.depth) with
    | Truecolor -> "rgb", Fun.id, Fun.id
    | Ansi256 -> "ansi256", Color.rgb_to_ansi256, Color.ansi256_to_rgb
    | Ansi16 ->
        let observed = Masc_tui_term.Palette.current () in
        let raster index =
          Option.bind observed (fun p -> Masc_tui_term.Palette.ansi p index)
          |> Option.map Masc_tui_term.Palette.to_packed_rgb
          |> Option.value ~default:(Color.ansi16_to_rgb index) in
        "ansi16", Color.rgb_to_ansi16, raster in
  let colors =
    ["surface", theme.surface_0; "text", theme.text_primary; "muted", theme.text_muted;
     "accent", theme.accent; "active", theme.status_active; "ok", theme.status_ok;
     "attention", theme.status_attention; "critical", theme.status_critical;
     "ai", theme.status_ai; "selection_bg", theme.selection_bg; "selection_fg", theme.selection_fg] in
  let score = ["paper", theme.surface_0; "ink", theme.text_primary;
               "staff", theme.text_muted; "accent", theme.accent]
      |> List.map (fun (key, rgb) -> key, `Int (raster (color rgb))) in
  let palette = `Assoc (("depth", `String level) :: ("score", `Assoc score) ::
      List.map (fun (key, rgb) -> key, `Int (color rgb)) colors) in
  let prefix = "MASC_TUI_MUSIC_PALETTE=" in
  let inherited = Unix.environment () |> Array.to_list
      |> List.filter (fun entry -> not (String.starts_with ~prefix entry)) in
  Array.of_list ((prefix ^ Yojson.Safe.to_string palette) :: inherited)

let spawn_with_stdio ~theme ~stdin_fd ~stdout_fd ~executable ~args ~stderr_path =
  let flags = [ Unix.O_WRONLY; Unix.O_TRUNC; Unix.O_CLOEXEC ] in
  match Unix.openfile stderr_path flags 0o600 with
  | exception Unix.Unix_error (error, fn, _) ->
      Error (unix_error_message error fn)
  | stderr_fd ->
      Fun.protect
        ~finally:(fun () -> close_quietly stderr_fd)
        (fun () ->
          let inherited =
            match theme with
            | None -> Unix.environment ()
            | Some theme -> viewer_environment theme
          in
          Result.bind (Runtime_process_folder.environment inherited) (fun environment ->
            match
              Unix.create_process_env executable (Array.of_list (executable :: args)) environment
                stdin_fd stdout_fd stderr_fd
            with
            | exception Unix.Unix_error (error, fn, _) ->
                Error (unix_error_message error fn)
            | child -> Ok child))

let rec wait child =
  match Unix.waitpid [] child with
  | _, status -> Ok status
  | exception Unix.Unix_error (Unix.EINTR, _, _) -> wait child
  | exception Unix.Unix_error (error, fn, _) ->
      Error (unix_error_message error fn)

let run_with_stdio ?theme ~stdin_fd ~stdout_fd ~executable args =
  match
    Filename.temp_file ~temp_dir:(Runtime_process_folder.temp_dir ()) "alphatex-" ".err"
  with
  | exception Sys_error detail -> Error detail
  | stderr_path ->
      Fun.protect
        ~finally:(fun () -> remove_quietly stderr_path)
        (fun () ->
          let outcome =
            Result.bind
              (spawn_with_stdio ~theme ~stdin_fd ~stdout_fd ~executable ~args
                 ~stderr_path)
              wait
          in
          let text = read_stderr stderr_path in
          replay_stderr text;
          match outcome with
          | Error detail -> Error detail
          | Ok (Unix.WEXITED 0) -> Ok ()
          | Ok (Unix.WEXITED code) ->
              Error
                (with_detail
                   (Printf.sprintf "%s exited with status %d" executable_name code)
                   text)
          | Ok (Unix.WSIGNALED signal | Unix.WSTOPPED signal) ->
              Error
                (with_detail
                   (Printf.sprintf "%s ended on signal %d" executable_name signal)
                   text))

let run ?theme ~executable args =
  run_with_stdio ?theme ~stdin_fd:Unix.stdin ~stdout_fd:Unix.stdout ~executable args

let render_midi_wav ~executable ~midi_path ~wav_path =
  if not (is_regular_file midi_path) then
    Error (Printf.sprintf "MIDI file not found: %s" midi_path)
  else
    match Unix.openfile "/dev/null" [ Unix.O_RDWR; Unix.O_CLOEXEC ] 0o600 with
    | exception Unix.Unix_error (error, fn, _) ->
        Error (unix_error_message error fn)
    | devnull ->
        Fun.protect
          ~finally:(fun () -> close_quietly devnull)
          (fun () ->
            run_with_stdio ~stdin_fd:devnull ~stdout_fd:devnull ~executable
              (midi_audio_args ~midi_path ~wav_path))
