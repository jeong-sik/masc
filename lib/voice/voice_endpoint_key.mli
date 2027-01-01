(** The key a voice endpoint sends (multi-account plan D4d).

    An endpoint whose adapter names a key variable, such as ElevenLabs, sends
    the value the operator set for the host, an account of the host. The
    caller says who asks: a Keeper of the operator during its turn, or the
    operator. {!resolve} reads the variable only when
    {!Runtime_account_access.authorize_host_for} shares the accounts of the
    host with that request, so a person's Keeper is refused before the read.
    A [google_tts] endpoint sends the Google login of the host under the same
    rule. An endpoint that names no key sends the empty key for every caller.
    {!Voice_bridge_transport} reads no credential: its HTTP calls take what
    {!resolve} returns. *)

val resolve
  :  account_request:Runtime_account_access.request
  -> Voice_config.endpoint
  -> (string, string) result
(** The trimmed value of the variable the endpoint names, the access token of
    the Google login, or the empty key for an endpoint that names none. [Error]
    names the variable when it is unset or blank, says that the Google login
    gave no token, or is the refusal of the access for [account_request]. *)

val refused_by_service : Voice_config.endpoint -> unit
(** The service answered 401 to the key {!resolve} gave. A Google token is kept
    between requests, so the kept one is dropped and the next request signs in
    again. A key variable is read for every request and keeps nothing. *)
