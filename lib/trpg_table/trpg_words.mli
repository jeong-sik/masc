(** The table's own words, in the language of its campaign. A campaign may be
    told in a language that has no words here: it is worded in English. *)

type t = {
  title : string;
  round : string;
  situation : string;
  choices : string;
  difficulty : string;
  goal : string;
  danger : string;
  party : string;
  down : string;
  operator : string;
  items : string;
  declarations : string;
  history : string;
  waiting : string;
  narrating : string;
  opening : string;
  closing : string;
  ended : string;
  success : string;
  failure : string;
  waiting_for : string;
  result : string;
  score : string;
  rounds : string;
  checks : string;
  standing : string;
  opens : string;  (** The next story is asked for. *)
  drawing : string;  (** It will be, once the picture that is waited for has come. *)
  stops : string;
  playing : string;
  untold : string;  (** The next story opened no campaign, and how to ask for another. *)
  refused : string;  (** Heads the question of a narration that was refused. *)
  retry : string;
  stop : string;
  which : string;  (** Asks the operator for a choice. *)
  ending : Trpg_ending.t -> string;  (** A broken one says why. *)
  ending_name : Trpg_ending.t -> string;
}

val english : t
val of_language : string -> t

val stakes : Trpg_ruleset.t -> string -> Trpg_event.choice -> string
(** What a choice rolls, wins and costs, in this language. The screen and the
    operator's question say it alike. *)
