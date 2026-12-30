(** One server log line about the server's own memory, written at a fixed
    interval (#30673).

    The server's resident memory has grown to tens of GB while its log said
    nothing about it. The line puts side by side the numbers that tell the
    growth apart: the resident memory the OS counts, the memory macOS charges
    to the server, the OCaml major heap, and the Keeper turns running at that
    moment. A resident size well above the charged one is memory the system may
    take back, such as pages the server has freed. The charged size can also be
    the larger one: it counts pages macOS has compressed, which are no longer
    resident. A charged size that grows while the heap stays flat is memory
    outside the OCaml heap; a growth that only shows while turns run points at
    the turns. *)

type keeper_turns =
  | Turn_ages of float list
      (** The age in seconds of each Keeper turn running now. Empty when none
          runs. *)
  | Turns_unknown
      (** No Keeper owner inventory is installed for the base path yet. *)

val line
  :  resident:(Process_memory.sample, string) result
  -> footprint:(Process_memory.footprint option, string) result
  -> gc:Gc.stat
  -> keeper_turns:keeper_turns
  -> string
(** The log line, one line of [key=value] fields in a fixed order:
    [rss_mib], [footprint_mib], [footprint_peak_mib], [heap_mib], [live_mib],
    [top_heap_mib], [major_collections], [compactions], [keeper_turns] and
    [oldest_turn_s]. Sizes are whole MiB, rounded down. A size a probe could
    not read is written [unknown], never 0, and the probe's reason follows at
    the end as [rss_error] or [footprint_error]. A system that keeps no
    footprint leaves both footprint fields out. Unknown turns are written
    [keeper_turns=unknown]. *)

val keeper_turns : base_path:string -> now:float -> keeper_turns
(** The running turns of the Keeper owner inventory for [base_path], aged
    against [now]. *)

val run
  :  sw:Eio.Switch.t
  -> clock:_ Eio.Time.clock
  -> base_path:string
  -> interval_sec:float
  -> unit
(** [run ~sw ~clock ~base_path ~interval_sec] forks a fiber on [sw] that
    writes {!line} to the server log at INFO at once and then every
    [interval_sec] seconds, until [sw] ends. A failed sample is logged at
    WARN and the loop goes on. *)
