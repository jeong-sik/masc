(** The [tui] table of runtime.toml: what a terminal reader picked on its
    screen. While the server runs it is the one writer of this table
    (RFC-0482 §3.1). A change names one key and carries the value already
    parsed, so the server takes a change only in a shape it can write. *)

type language =
  | Lang_ko
  | Lang_en

val language_to_string : language -> string

type change =
  | Theme_chosen of string option  (** [None] goes back to the terminal's colours. *)
  | Language_chosen of language
  | Board_sort_chosen of Board_dispatch.sort_order

val edit : change -> string -> (string, Toml_line_editor.refusal) result
(** runtime.toml text with [change] written into the [tui] table. The table
    is made when absent; comments and every other line are kept. A text the
    line editor refuses ({!Toml_line_editor.refusal}) is [Error] and nothing is
    changed. Pure; the commit is the caller's. *)

val change_to_yojson : change -> Yojson.Safe.t

val change_of_yojson : Yojson.Safe.t -> (change, string) result
(** One change, as [{"change": <kind>, <value field>: ...}] with exactly the
    field its kind names. An unknown kind, a missing or extra field, a repeated
    field, a value that does not parse, or a theme name that is blank or has
    blanks around it is [Error]. *)

val change_kind : change -> string
(** The [change] field's value for this change; audit records it. *)

(** What the table says to the terminal and to the Keeper's MIDI renderer. A
    key the file does not hold is [None]. *)
type settings =
  { theme : string option
  ; language : string option
      (** As stored; the reader reports a value it does not know. *)
  ; board_sort : string option
  ; reduce_motion : bool option
  ; hints_visible : bool option
  ; coalesce_queued_input : bool option
  ; send_on_stop : bool option
      (** [voice.stt].send_on_stop, through {!Voice_config}; a [voice]
          section that does not parse reads as [None]. *)
  ; midi_soundfont : string option
  ; audio_input_device : string option
      (** A blank value reads as [None]; a stored one is trimmed. *)
  ; pele_timeout_s : float option
      (** A finite, nonnegative Memory-diagram timeout in seconds. Zero
          lets the render run until cancelled. Missing or invalid is [None]. *)
  }

val settings_of_text : string -> (settings, string) result
(** The settings in a runtime.toml text; [Error] when it does not parse. *)

val read_settings : path:string -> settings
(** {!settings_of_text} over the file at [path]. A file that is absent stores
    nothing. One that cannot be read or parsed is taken the same way, and the
    server log says why. *)
