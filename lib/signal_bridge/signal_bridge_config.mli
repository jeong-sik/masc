(** The routes that one bridge runs. *)

type route = {
  id : string;
  kind : Signal_triggers.Kind.t;
  source : Signal_bridge_source.t;
  url : Signal_bridge_web.url;  (** The webhook of masc. *)
  secret : Signal_triggers.Secret.t;
}

val reads_input : route -> bool
(** Whether it needs the standard input of the program. *)

val of_text : env:(string -> string option) -> string -> (route list, string) result
(** A JSON array of routes, or an object with [routes]: 1 to 64, each with its
    own id, and one at most on the standard input. A route names its [id],
    [kind], [url] and [secret_env], and may name [protocol], [arg],
    [inbound_token_env], [interval_sec], [allow_remote_bind],
    [allow_unauthenticated_local], [user_env], [password_env] and [tls]. A
    secret stands in the environment variable that the route names, never in
    the route. *)
