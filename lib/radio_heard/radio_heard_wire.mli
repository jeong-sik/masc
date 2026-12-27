(** The lines that [masc-addon-worker radio-heard] reads and writes: one JSON
    object each.

    A question has an [id], a number that its answer repeats, and an [op].
    Answers come in the order in which they are ready.
    - [listen]: hear the newest episodes that are not known yet.
      [{"heard":[episode],"not_heard":[{"programme","why"}]}]
    - [episodes], with [since]: what became of the episodes noted since then.
      [{"episodes":[...]}], the latest first. Neither a transcript nor a passage
      is in it.
    - [words], with [programme] and [episode]: [{"words":text}], or [null] when
      there are none (any more).
    - [write], with [programme], [episode], [by], [piece] and [passage], and
      [pass], with [programme], [episode], [by] and [why]: what the newsroom
      made of it. [{"decided":true}], or [{"decided":false,"because":reason}].

    What cannot be done is [{"error":sentence}]. *)

type question =
  | Listen
  | Episodes of { since : int }
  | Words of Radio_heard_records.key
  | Decide of { key : Radio_heard_records.key; by : string; verdict : Radio_heard_records.verdict }

type asked = { id : int option; question : (question, string) result }
(** [id] is [None] when the line does not say it. *)

val asked : string -> asked

type answer =
  | Listened of { heard : Radio_heard_records.key list; not_heard : (string * string) list }
      (** The programmes that were not heard, each with the reason. *)
  | Noted of Radio_heard_records.entry list
  | Words_were of string option
  | Decided of (unit, Radio_heard_records.refusal) result
  | Failed of string

val line : id:int option -> answer -> string
(** Without the line break. *)
