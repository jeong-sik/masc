(** The Slack templates this masc build offers
    ([RFC-a-keeper-answers-slack-with-rich-blocks-and-files] §3.3).

    A template ships in the binary as [config/slack-templates/<id>.toml]. It
    is read in place and never copied into a workspace
    ({!Common.seeds_into_fresh_config_root}). A broken file is reported with
    its reason, never dropped, so a seed that stops parsing shows up instead
    of silently disappearing from the list a Keeper sees. *)

(** Why a file under [slack-templates/] is not offered. *)
type refusal =
  | Stray_file of string
      (** Not [<id>.toml] directly in the directory. The path is relative to
          the embedded [config/] tree, such as [slack-templates/notes.md]. *)
  | Unreadable of string  (** Listed, but [read] returns nothing for it. *)
  | Refused of { id : string; refusal : Slack_template.refusal }

type t =
  { templates : Slack_template.t list  (** Sorted by id. *)
  ; refused : refusal list  (** In path order. *)
  }

val scan : files:string list -> read:(string -> string option) -> t
(** [scan ~files ~read] reads every file under [slack-templates/] among
    [files], paths relative to the embedded [config/] tree, through [read].
    Files elsewhere are not looked at. *)

val shipped : unit -> t
(** {!scan} over this build's embedded [config/] tree. *)

val refusal_to_string : refusal -> string
