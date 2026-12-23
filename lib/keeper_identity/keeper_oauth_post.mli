(** How a client registration or a token request reaches the provider. *)

type t =
  url:string -> headers:(string * string) list -> body:string ->
  (int * string, string) result
(** The answer's status and body, or why there was none. Injected so the
    endpoint's contract can be exercised against recorded answers: a test that
    needs network is a test that does not run. *)

val over_http :
  ?user_agent:string ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  timeout_sec:float ->
  unit ->
  t
(** The production transport: one request bounded by [timeout_sec] on
    [clock]. When [user_agent] is supplied and non-blank, it sets [User-Agent]
    unless the caller already supplied one; otherwise {!Masc_http_client}'s
    default [User-Agent] applies. The only way to reach a provider outside a
    test; it cannot be built without a clock. *)
