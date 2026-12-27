(** What an account, and a step of accounts, can do right now, said in a
    sentence. The server decides it and this says it, in the words of the
    dashboard's Models screen
    (dashboard/src/workspaces/models/standing-words.ts). *)

open Masc_tui_core
open Masc_tui_protocol
open Wire_models

type tone =
  | Ready
  | Resting
      (** Called again without anybody's help: when its rest is over, or before
          that, after the accounts beside it. *)
  | Needs_person
  | Off  (** Switched off, or the server says nothing of it. *)

val tone : enabled:bool -> Wire_runtime_standing.t option -> tone

type help =
  | New_login
  | New_key
  | Its_environment
      (** An official client that goes by a key, a token or a switch it was given
          outside MASC. The server does not say which, and nothing here replaces
          it. *)

val credential : service -> account -> help
(** What an account goes by. *)

val wants : service -> account -> help option
(** What an account has to get from a person before anything answers on it. [None]
    when it answers, rests, or is refused for something else. *)

val has_no_program : account -> bool
(** The program of its client is not on the computer the server runs on. *)

val not_here : service -> Say.t
(** Says so of the client itself. *)

val is_unsure : step option -> runtime_id:string -> bool
(** Of the call the server says is next: its account did not answer last time.
    Whether it answers now, nobody knows, so it is only tried again. *)

val account : clock:Models_words.clock -> Wire_models.t -> account -> Say.t

val refused : clock:Models_words.clock -> account -> Say.t option
(** When it last refused, of an account that needs a person. It tells whether
    that was before the person helped or after. *)

val named :
  clock:Models_words.clock -> Wire_models.t -> string * Wire_runtime_standing.t -> Say.t
(** An account that is on, by its name, with the one thing that matters most
    of it. *)

val back : clock:Models_words.clock -> float -> Say.t
(** When somebody can answer what nobody can answer now. *)

val step : clock:Models_words.clock -> Wire_models.t -> step -> tone * Say.t list
(** What there is to say of it, and after that shorter ways to say it. Nothing
    when an account is ready. A step with no call says which of three it is: no
    account is on, the accounts have no order yet, or an earlier step already
    calls the same accounts for the same model. One the server goes past waits
    for a person to change it. *)

val away : clock:Models_words.clock -> Wire_models.t -> service -> (tone * Say.t list) option
(** Why no account of the service answers right now, and after that a shorter way to
    say it. [None] when one does, when nobody knows, and when none is on. *)

val roomiest : clock:Models_words.clock -> service -> (account * Say.t * float) option
(** Of its accounts that can answer right now, the one with the most left, with the
    limit it comes to first and how much of that is used. [None] while no provider says. *)

val returns : Wire_models.t -> float list
(** Every time at which something can be called again or an allowance is filled
    again: the settings say something else from then on. *)
