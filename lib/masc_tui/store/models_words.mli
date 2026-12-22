(** The names the Models screen gives to things. The dashboard's Models
    screen says the same (dashboard/src/workspaces/models/words.ts).

    What a service calls its models by is shown as it is. *)

open Masc_tui_core
open Masc_tui_protocol
open Wire_models

val quoted : Say.t -> Say.t

val effort : effort option -> Say.t
(** [None] leaves the effort to the service. *)

val manner : effort:effort option -> thinking:bool option -> Say.t option
(** What is said after a model's name: its effort when one is set, or that its
    thinking is off. Thinking that is on goes without saying. *)

val model : spec -> Say.t

val values : (string * Yojson.Safe.t) list -> string
(** What a step sends along: [temperature 0.2, top_p 0.9]. *)

type named = {
  name : Say.t;
  about : Say.t option;
}

val job : string -> named
(** An internal job by its id. An Add-on's job is shown by its own name. *)

val seat : media_seat -> named

val billing : billing -> Say.t

val owner : Wire_models_write.owner -> Say.t
(** A list of steps, as a sentence names it. *)

val step_of : Wire_models_write.owner -> int -> Say.t
(** The step at this place of the list, from 0: [「deep」 순서 2번]. *)

val service : Wire_models.t -> string -> string
val account : Wire_models.t -> string -> string
(** The label a person knows a service or an account by. The id when the
    settings no longer hold it. *)

val account_named : Wire_models.t -> string -> (service * account) option
(** An account by its id, and the service it is of. *)

val account_of : Wire_models.t -> string -> Say.t
(** An account with its service, as it is said where neither stands beside it.
    A label that names the service already says enough. *)

val joined : string list -> string
(** Quoted and next to each other. *)

val matches : query:string -> string list -> bool
(** Whether every typed word is somewhere in one of the texts, whatever the
    case. *)

val without_last : string -> string
(** The text without its last letter. *)

val tokens : int -> string
(** [272k], [1M], [1.05M]. *)

val read_tokens : string -> int option
(** What a person types for a number of tokens: [200k], [1M], [262,144]. *)

type clock = {
  now : float;
  tz_offset_sec : int;
}

val at : clock -> float -> Say.t
(** A time as it is said now: [14:20], tomorrow with the time, and the date
    with the time for a later day. *)

val ago : clock -> float -> Say.t
(** When something happened, as it stands before a verb in Korean and after one
    in English: [6분 전에], [6 minutes ago]. *)
