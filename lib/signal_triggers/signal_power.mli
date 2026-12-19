(** A computer's power source and battery as a [power_battery] watch reads
    them ([parse_macos_pmset_batt], [parse_linux_power_supply],
    [diff_power_state] and the loop of [run_power_battery_watcher] in
    [watchers.py]). Running [pmset], reading [/sys/class/power_supply]
    and polling stay with the caller. *)

type source = Ac | Battery | Unknown
type charging = Charging | Discharging | Charged | Not_charging

type t = private { source : source; percent : int option  (** 0 to 100 *); charging : charging option }

val unknown : t
(** No source, percent or charging state: what Python's probe answered
    when [pmset] was missing, failed or ran out of time. *)

val of_pmset : string -> t
(** [pmset -g batt] output as it came. The bridge decoded it as text
    first, which changes nothing read here. The source is [Ac] when the text holds
    ['AC Power'], else [Battery] when it holds ['Battery Power']. The
    percent is the first run of one to three decimal digits (of any
    script) before a [%], held to 0..100. The charging state comes from
    the lowercased text: [discharging], else [not charging], else
    [charged] when [charging] is not there once every [charged] is taken
    out, else [charging]. *)

type supply = {
  name : string;  (** The entry's name, which orders the entries. *)
  kind : string option;  (** The [type] file. *)
  scope : string option;
  online : string option;
  capacity : string option;
  status : string option;
}
(** One directory of [/sys/class/power_supply]: each file's bytes, or
    [None] when it could not be read or is not a regular file. Only the
    first 256 bytes of a file count, as the bridge read no more, read as
    UTF-8 with each invalid run replaced by U+FFFD and stripped. *)

val of_supplies : supply list -> t
(** The entries in the byte order of their names. Entries whose [scope] is
    [device] (peripherals) are skipped. A mains, USB or wireless supply
    online ([1]) makes the source [Ac]; one offline ([0]) with none online
    makes it [Battery]. A battery sets the percent from an ASCII-digit
    [capacity] (as [int()] reads it), held to 0..100, and the charging state from [status]; a
    later battery wins. A charging battery makes the source [Ac], a
    discharging one [Battery], when no supply decided. Text is compared
    lowercased. *)

type threshold
(** A low-battery threshold, 1 to 99 percent. *)

val threshold : int -> threshold option

type event = private
  | Source_changed of { previous : source; now : t }
  | Battery_low of { now : t; threshold : threshold }

type watch
(** The loop's memory: the last state, and whether the low battery was
    reported. *)

val watch : threshold option -> watch
(** Before the first probe that answered. *)

val observe : watch -> t -> watch * event list
(** One probe's state. The first one only sets the memory: the low
    battery counts as reported when the state is already at or below the
    threshold on battery. A state of unknown source after a known one is
    skipped, so one failed probe makes no event. Otherwise:
    - a source changing between [Ac] and [Battery] is an event, and
      returning to [Ac] clears the report;
    - on battery at or below the threshold, an unreported low battery is
      an event and is then reported;
    - at 5 points or more above the threshold the report clears, so a
      level that wavers around the threshold reports once. *)

val signal : event -> Signal_kind.t * (string * Yojson.Safe.t) list
(** The [power_battery] signal, without [trigger_kind] and
    [observed_at]: [transport] ([power_battery]), [event]
    ([power_source_changed] or [battery_low]), then [previous_source],
    [source], [percent] and [charging_status] for a source change, or
    [source], [percent], [threshold] and [charging_status] for a low
    battery. *)
