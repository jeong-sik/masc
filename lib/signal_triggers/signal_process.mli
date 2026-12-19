(** The processes a [process_watch] watch follows, read from
    [ps -eww -o pid=,args=] ([parse_ps_output] and [diff_process_sets] of
    [watchers.py]). Only each process's command name is kept, never its
    arguments, so secrets on other command lines never reach a signal.
    The output is taken as it came and read as the bridge read it
    ({!Signal_text.decode_text_mode}). Running [ps] and polling stay with the caller. *)

type filter
(** What to look for: text, stripped and not empty. *)

val filter : string -> filter option
(** [None] when the text is empty once stripped. *)

val target : filter -> string
(** The text stripped, as the signal names it. *)

type processes
(** Process ids with their command names. *)

val of_ps : filter -> exclude:int list -> string -> processes
(** The lines of [ps] output whose process matches. A line is a pid, then
    the command line; the pid is read as [int()] read it
    ({!Signal_text.int_of_text}). The command name is the first word of
    the command line: without its leading dashes when it has them (a
    login shell), else the last part of its path, else the word itself.
    A process matches when the filter, lowercased ({!Signal_text.lower}),
    is in its lowercased name or command line. Never matched: the pids in
    [exclude], lines that name [addons/signal-triggers/hub.py] or
    [addons/signal-triggers/bridge.py] (the Python bridge's own
    processes), and lines that are not a pid and a command. A pid seen
    twice keeps its last line.

    Differs from Python on purpose: a pid past an OCaml [int] makes the
    line not a process. Python kept it; [ps] never writes one. *)

type event =
  | Started of { pids : int list; commands : string list; active : int }
  | Exited of { pids : int list; commands : string list; active : int }
      (** The pids in order, the command names sorted by code point with
          no repeats, and how many processes match now. *)

val diff : previous:processes -> processes -> event list
(** The processes that started, then those that exited. *)

val signal : filter -> event -> Signal_kind.t * (string * Yojson.Safe.t) list
(** The [process_watch] signal, without [trigger_kind] and
    [observed_at]: [transport] ([process_watch]), [event]
    ([process_started] or [process_exited]), [target], the first 50 pids,
    the first 20 command names, [active_count], and for an exit
    [all_exited]. *)
