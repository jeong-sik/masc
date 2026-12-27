(** The engine that runs beside the worker. It is started with the first
    question, and again when it has ended. Questions are answered in any order,
    except for those that need the browser: one of them is asked at a time. A
    question that is open already is not asked a second time.

    When the engine ends under an open question, the question is asked once more.
    One that stays open too long ends the engine, and so does nobody asking
    anything, or waking it, for 15 minutes or more. *)

module Protocol = Design_studio_protocol

type t

val create :
  sw:Eio.Switch.t -> sleep:(float -> unit) -> start:(unit -> (Line_program.t, string) result) ->
  hello:Protocol.hello Protocol.question -> t
(** Its fibers end with the switch. *)

(** Why there is no answer. *)
type trouble =
  | Not_here of string  (** Node or the engine is missing, or does not start. *)
  | Refused of Protocol.no
  | Starting  (** Whoever asked did not wait until it was there. *)
  | Not_yet  (** Whoever asked did not wait until it had answered. *)
  | Took_too_long of float  (** The engine was ended after so many seconds. *)
  | Broke_off of string  (** The engine ended twice under it. *)
  | Maker_changed  (** The drawings must be chosen again before comparing them. *)
  | Another_build of string  (** It answers in a way that this worker does not know. *)

val words_of : trouble -> string
(** A clause that goes on after a colon, for a Keeper. It names no program and no
    folder of this machine: the log does. *)

val is_final : ('a, trouble) result -> bool
(** The page needs more than a drawing may take, and would need it again. *)

(** Two drawings are held against each other only when the same ones made both. *)
type maker = { engine : string; browser : string }

val wake : t -> unit
(** Somebody is about to ask. It is started when it does not run, and one that
    runs stays for another 15 minutes at least. This waits for nothing: the first
    start takes a while. *)

val after : t -> float -> unit Eio.Promise.t Lazy.t
(** So many seconds from when somebody first waits for it. *)

val ask : ?drawn_by:maker -> t -> until:unit Eio.Promise.t Lazy.t -> 'a Protocol.question -> ('a, trouble) result
(** The answer is waited for until then, whatever the engine is busy with, its
    start included. The question goes on after that. [drawn_by] binds a
    comparison to the engine that produced its measurements, including retries. *)

val name : t -> until:unit Eio.Promise.t Lazy.t -> (string, trouble) result
(** Of the engine that answers now. It is started when it does not run. *)

val answered : t -> 'a Protocol.question -> ('a, trouble) result
(** The answer is waited for until it is there. *)

val drawn_by : t -> 'a Protocol.question -> ('a * maker, trouble) result
(** The same for a question that needs the browser, with who answered it. Without
    a browser the engine is started again: somebody may have installed one. *)

val stop : t -> unit
(** Ends the engine, which takes its browser with it. *)
