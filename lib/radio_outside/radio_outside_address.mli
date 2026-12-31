(** What stands at an address that somebody else gave: a feed, a recording in
    it, the source of a script, or where a server sends us on to. *)

type arrived = {
  address : string;  (** Where the last server sent us. *)
  reply : Masc_http_client.response;
}

val follow :
  admit:(Uri.t -> ('admitted, string) result) ->
  send:('admitted -> string -> (Masc_http_client.response, string) result) ->
  string ->
  (arrived, string) result
(** The answer at an [https] address, after at most ten redirections. Every address
    on the way must be [https] too, names a server that is read as it is written
    ({!Url_text.read_as_written}), and is admitted on its own. [send] asks where
    [admit] said, so that nobody can answer differently in between. *)

val whole :
  net:Eio_context.eio_net -> clock:_ Eio.Time.clock -> seconds:float -> most:int -> string ->
  (arrived, string) result
(** {!follow} without reaching this computer or a private network. [seconds] is
    for each request, of which there are at most eleven, and does not count the
    lookup of its host. Refused when the body has more than [most] bytes, also
    after it was unpacked. *)

val beginning :
  net:Eio_context.eio_net -> clock:_ Eio.Time.clock -> seconds:float -> bytes:int -> string -> (string, string) result
(** The first [bytes] of a file, or all of a shorter one. Refused when the
    server only gives a longer file whole. *)
