(** What was put before a person, and what came of it. The host asks the person
    and gives each question one answer. Here are the drafts, the order in which
    they lay there, the very pictures, and that answer. *)

module Aspect = Design_studio_aspect
module Decides = Design_studio_decides
module Protocol = Design_studio_protocol
module Store = Design_studio_store

(** A drawing at one frame. The two pictures lie among the kept bytes. *)
type shot = { frame : string; width : int; height : int; picture : string; glance : string }

val shot : Protocol.shown -> shot
val shot_json : shot -> Yojson.Safe.t

val shown_json : (int * shot list) list -> Yojson.Safe.t
(** An object with the numbers of the drafts for its keys. *)

(** What was measured to be the same in every two drafts of a round, and what to
    be much the same. *)
type common = { same : Aspect.t list; near : Aspect.t list }

type said =
  | This of int  (** A draft of the round. *)
  | Alike
  | None_of_them
  | In_words  (** No draft was picked, whatever the words say. *)

val said_text : said -> string

type answer = {
  said : said;
  because : Aspect.t list;
  words : string;  (** Perhaps empty. *)
  who : string option;  (** Their account. The host has no names of people. *)
  at : float;
}

type ending =
  | Answered of answer
  | Withdrawn of string  (** Why nobody answers it any more. *)
  | Reached_nobody of string  (** Why the host asked nobody. *)

type state =
  | Open
  | Taken_back of string  (** Why. The host has not closed the question yet, and an answer can still come. *)
  | Ended of ending

type t = {
  design : string;
  round : int;
  ask : string;  (** The name of the question for the host, which never comes again. *)
  question : string;
  decides : Decides.t option;  (** [None]: it was asked before a round had such a word. *)
  because : string option;  (** Why the Keeper asks, in its own words for the person. *)
  lot : int list;  (** Its drafts, in the order that was drawn by lot. *)
  differ : Aspect.t list;  (** In what two of them are not the same. *)
  common : common option;
      (** [None]: nobody measured it. It is one draft, the engine gave no answer, or it was asked before this was
          measured. *)
  shown : (int * shot list) list;
  who : string;  (** The Keeper that asked. *)
  at : float;
  state : state;
}

type fresh = {
  design : string;
  question : string;
  decides : Decides.t;
  because : string option;
  lot : int list;
  differ : Aspect.t list;
  common : common option;
  shown : (int * shot list) list;
  who : string;
}

type put =
  | Already of t  (** The same drafts wait for an answer to the same question, asked for the same reason. *)
  | Asked of { round : t; instead_of : t option }
      (** A design has one open question. The one before it is taken back. *)

val put : Store.t -> now:float -> request:(t -> Yojson.Safe.t) -> fresh -> (put, string) result
(** With what the host is to be asked. *)

val take_back :
  Store.t -> design:string -> round:int -> why:string -> who:string -> now:float -> (t option, string) result
(** The round as it was before. One that was open is taken back now. *)

val finish : Store.t -> t -> ending -> now:float -> (unit, string) result
(** The first ending stays. *)

(** {1 Reading them} *)

val open_of : Store.db -> string -> (t option, string) result
val asks_the_same : t -> question:string -> decides:Decides.t -> because:string option -> drafts:int list -> bool

val waiting : Store.db -> ((t * Yojson.Safe.t) list, string) result
(** All that have no ending, the oldest first, with what the host was asked. *)

val newest_of : Store.db -> string -> (int option, string) result
(** The number of the newest round of a design. *)

val of_design : Store.db -> string -> (t list, string) result
(** The newest first. *)

val newest : Store.db -> most:int -> (t list, string) result
(** Of all designs, the newest first. *)

(** {1 What people took} *)

val newest_taken : Store.db -> most:int -> (t list, string) result
(** The rounds in which a person took a draft, the last choice first. *)

val taken : t -> (int * answer) option
(** The draft that a person took, and what they said. *)

type choice = { round : int; who : string option; at : float }

val choice : Store.db -> design:string -> int -> (choice option, string) result
(** The last time that somebody took this draft. *)
