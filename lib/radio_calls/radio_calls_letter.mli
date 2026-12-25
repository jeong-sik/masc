(** What a call to a presenter says. *)

type t = private {
  body : string;
  event : string;  (** The name under which MASC keeps the call. *)
}

val write : installation:string -> Radio_store.Signal.kept -> (t, string) result
(** A signal always gives the same text, because MASC refuses another one under the
    same name. The text tells the kind of the signal and at most what
    [Radio_calls_laws.said] allows. *)
