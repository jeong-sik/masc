(** Hand the terminal to the alphaTab music viewer and take it back when the
    viewer exits.

    The viewer is the installed [masc-alphatex] executable. This module resolves
    what the viewer needs, builds its command line, and runs it on this
    process's stdin and stdout. The caller pauses and resumes the TUI around
    {!run} through {!Executor_state.editor_handoff}. *)

open Masc_tui_store

type launch =
  | Workbench of (int * int) option
  | Studio_file of string * (int * int) option
  | Import_midi of string
  | Score of { bundle : string; index : int; cell_pixels : int * int }
      (** [bundle] is the path of a JSON snapshot [{"sources": [...]}] of the
          alphaTex sources. [index] counts from 1. [cell_pixels] is the
          measured width and height of one terminal cell. *)

val executable : unit -> (string, string) result
(** The viewer's absolute path. [Error] says it is not installed. *)

val lane_executable :
  base_path:string -> executable:string -> selected:string option ->
  Masc_tui_protocol.Wire_music.capabilities -> (string, string) result
(** Resolve the immutable local executable only if the server admitted a live
    incarnation in this exact workspace and was built from the same revision.
    With [selected = None] the caller requested the workspace Lane via [/music]. *)

val args :
  base_path:(string, Workspace_root.error) result ->
  launch ->
  (string list, string) result
(** The viewer's command-line arguments. Projects and recorded takes live
    under the workspace's [.masc/music] directory, so one workspace always
    reopens the same library. Without a workspace only a {!Score}, which keeps
    nothing, can be opened. *)

val midi_audio_args : midi_path:string -> wav_path:string -> string list
(** Read-only MIDI synthesis arguments ([--midi-file] and [--audio]) with no
    workspace [--project-root] or [--session-root]. *)

val with_launch :
  cell_pixels:(int * int) option ->
  Cmd.terminal_program ->
  (launch -> (unit, string) result) ->
  (unit, string) result
(** [with_launch ~cell_pixels program k] resolves [program] and passes the
    result to [k]. [Error] says what is missing: the MIDI file to import is
    not a regular file, or a score is asked for without measured cell sizes.
    [k] is not called then. A score's bundle file exists only while [k] runs. *)

val run :
  ?theme:(Masc_tui_core.Theme.t * Masc_tui_term.Color.depth) ->
  executable:string -> string list -> (unit, string) result
(** Run the viewer on this process's stdin and stdout and wait for it to exit.
    [theme] supplies the current semantic colors projected to the host terminal
    depth in the child environment. Omitting it preserves the normal environment.
    Blocks until then, so call it from a system thread. [Error] is a failed
    spawn, a non-zero exit, or a signal.

    The TUI keeps its own stderr pointed at a log file, so the viewer's stderr
    goes to a temp file instead. When the viewer exits, that text is copied to
    this process's stderr, under a [masc-alphatex stderr:] line. After a
    non-zero exit or a signal the last non-blank line of it, at most 200 bytes,
    also ends the [Error] text. *)

val render_midi_wav :
  executable:string -> midi_path:string -> wav_path:string -> (unit, string) result
(** Synthesize [midi_path] to a new WAV file at [wav_path] headlessly
    (stdin/stdout on [/dev/null]) without opening the project editor or
    touching any workspace library. *)
