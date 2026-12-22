(** Which MASC tools a Keeper's turn gets. A closed set: a tool added later is
    in [Full] only, until {!reads_the_board} names it. *)

type t =
  | Full
      (** Every model-visible tool the profile and the sandbox allow, with
          Skills, attached services and workspace memory. *)
  | Board_reads
      (** The Board reads of {!reads_the_board} and nothing else: no Skill, no
          attached service, no declared MCP server, no workspace memory. *)
  | No_tools

val reads_the_board : Tool_name.Board_name.t -> bool
(** The Board operations in [Board_reads]: list, one post, search. *)

val any : t -> bool
(** Whether the turn has a MASC tool at all. *)

val is_full : t -> bool

val covers : keeper:t -> surface:t -> bool
(** Whether a surface frozen for a turn is no wider than what the Keeper may
    have now. A wider surface runs nothing. *)
