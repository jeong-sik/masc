
(** MASC Dashboard — operator-first status visualization.

    Renders a text dashboard for MASC operators showing agents, tasks,
    messages, keepers, and attention items.

    @since 0.4.0 *)

(** {1 Tunable Parameters} *)

val max_message_length : unit -> int
val max_pending_tasks : unit -> int
val max_recent_messages : unit -> int
val min_border_length : unit -> int

(** {1 Types} *)

type section = {
  title : string;
  content : string list;
  empty_msg : string;
}

type view =
  | Full
  | Compact
(** Which rendering a [masc_dashboard] call asks for. *)

(** {1 Formatting} *)

val format_section : section -> string

(** {1 Section Builders} *)

val messages_section : Masc_domain.message list -> section

(** {1 Generation} *)

val generate : ?max_bytes:int -> Workspace_utils.config -> string
(** With [max_bytes] fit the longest prefix of whole task rows. The other
    sections and the omission count stay even when they alone exceed it. *)

val generate_compact : Workspace_utils.config -> string

val force_link : unit
