(** The address of one REST read: the service's declared [base_url] and the
    read's declared [path], with the call's arguments in their places
    (docs/rfc/RFC-a-keeper-reads-a-services-rest-api-with-a-key-of-its-own.md,
    section 2.4).

    The model that calls the read chooses no part of the address. An
    argument only fills the {name} or the query parameter declared for it,
    and its value is percent-encoded first, so that only the unreserved
    characters [A-Z a-z 0-9 - . _ ~] stay as written. The value of a path
    argument is one segment of the path: it is refused when it is empty, is
    [.] or [..], or holds [/] or [\]. The arguments are read strictly: each
    declared parameter at most once, no other, and every required one. This
    builds a string. It sends nothing and reads no secret. *)

type error =
  | Not_an_object
      (** [arguments] is not a JSON object. *)
  | Given_twice of string
      (** The call gave the argument twice. *)
  | Unknown of { read : string; argument : string }
      (** The call gave an argument the read does not declare. *)
  | Not_a_string of string
      (** The call gave the argument a value that is not a string. *)
  | Missing of string
      (** The call gave no value for a required argument. *)
  | Empty_path_value of string
      (** The call gave a path argument an empty value, which would leave an
          empty segment. *)
  | Dot_path_value of string
      (** The encoded value of a path argument is [.] or [..], which would
          name another place in the path than the one declared. *)
  | Not_one_segment of string
      (** The call gave a path argument a value holding [/] or [\]. It is
          sent escaped, and a service that decodes the path before it routes
          would read it as a boundary between segments, so the argument would
          choose the address. *)

val percent_encode : string -> string
(** Only the unreserved characters stay as written; every other byte becomes
    [%XX]. *)

val error_to_string : read:Keeper_rest_surface.read -> error -> string
(** Why the arguments were refused, in words that name the argument and
    say which the read takes. *)

val address :
  rest:Keeper_rest_surface.t ->
  read:Keeper_rest_surface.read ->
  arguments:Yojson.Safe.t ->
  (string, error) result
(** [address ~rest ~read ~arguments] is the address one GET of the read goes
    to. It starts with the declared [base_url], so it is [https] and names
    the host the declaration names. The query string carries the query
    arguments the call gave, in declaration order, and is absent when the
    call gave none. *)
