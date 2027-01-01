(** What a call to a presenter says. *)

type t = private {
  output : string;  (** The line that names both the signing key and the expected receipt. *)
  body : string;
  event : string;  (** The name under which MASC keeps the call. *)
}

val reserved :
  installation:string -> output:string -> delivery_id:string ->
  Radio_signals_laws.kind -> Radio_store.Signal.payload -> (t, string) result
(** Write an already reserved signal on its actual output. A non-script call
    marked [kind_only] keeps the bytes that an earlier station signed.
    A script notice needs the full public reference to a single revision. *)

val write : installation:string -> Radio_store.Signal.kept -> (t, string) result
(** A signal always gives the same text, because MASC refuses another one under the
    same name. The text tells the kind of the signal and at most what
    [Radio_calls_laws.said] allows. *)
