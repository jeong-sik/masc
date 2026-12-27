(** One run of the engine's program: the questions that it has open, and its
    end. It ends when its output does, when a question stays open for too long,
    and when somebody ends it. It also ends when nobody asked it anything, or was
    about to, for 15 minutes or more, so that its browser does not stay in memory
    for days. *)

module Protocol = Design_studio_protocol

type t

val start : sw:Eio.Switch.t -> sleep:(float -> unit) -> Line_program.t -> forget:(unit -> unit) -> t
(** [forget] is called once it has ended, before {!wait_until_over} returns. Its
    fibers end with the switch. *)

(** What became of a question. *)
type outcome =
  | Answered of Yojson.Safe.t
  | Said_no of Protocol.no
  | Not_understood of string  (** It refuses in a way that this worker does not know. *)
  | It_ended of string  (** The program, under this question or before it. *)
  | Open_too_long of float  (** After so many seconds the program is ended. *)

val put : t -> 'a Protocol.question -> outcome

val is_busy : t -> bool
(** It has questions open. *)

val rest_later : t -> unit
(** Somebody is about to ask it something. It stays for another 15 minutes at least. *)

val end_now : t -> string -> unit
(** Open questions hear why. When it is ending already, that reason stays. *)

val is_ending : t -> bool
(** No question goes to it any more. *)

val wait_until_over : t -> unit

val complain : string -> unit
(** Something about the engine for the log. *)
