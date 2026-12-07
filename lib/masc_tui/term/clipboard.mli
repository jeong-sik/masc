(** Desktop clipboard reader (images) and writer (local tools + OSC 52). *)

type error =
  | No_reader of { tried : string list }
  | No_image of { reader : string }
  | Unreadable of { reader : string; detail : string }

val read_image :
  ?timeout_s:float ->
  ?cancelled:(unit -> bool) ->
  unit ->
  (string, error) result
val error_to_string : error -> string

type copy_session =
  | Local
  | Multiplexed
  | Remote

val copy_session : (string -> string option) -> copy_session

type terminal_reason =
  | Not_tried
  | Tools_failed of string * string list
  | Not_staged of string

type copy_outcome =
  | Copied_by of string
  | Copied_by_and_sent_to_terminal of string
  | Sent_to_terminal of terminal_reason

val osc52_sequence : ?in_tmux:bool -> string -> string
(** Encode [text] as an OSC 52 clipboard escape sequence using Base64 (wrapped
    in tmux DCS passthrough when [~in_tmux:true]). *)

val copy_text :
  ?timeout_s:float ->
  ?cancelled:(unit -> bool) ->
  copy_session ->
  write_osc52:(string -> unit) ->
  string ->
  copy_outcome

val copy_outcome_say : copy_outcome -> Masc_tui_core.Say.t
