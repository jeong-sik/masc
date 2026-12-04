(** Invites to the shared machine.

    An invite is a [Player] credential in the authorization log
    ({!Authz_player_credential}), issued under a name and handed on as a link.
    This module holds what an invite needs before it is issued: its name, the
    page its link opens, and the Keeper names it cannot take. *)

(** An invite's name: the [who] its presses are recorded under.

    A lowercase ASCII letter, then up to {!max_name_length} - 1 lowercase
    letters or digits. No hyphen: a hyphenated credential name is read as a
    generated nickname or a keeper transport alias ([Auth_nickname]), which
    can resolve it to a different name. *)
module Name : sig
  type t = private string

  val of_string : string -> (t, string) result
  val to_string : t -> string
end

val max_name_length : int

(** Why no invite link can be built: without a public http(s) base URL there
    is no link to hand on. *)
type readiness_gap =
  | No_public_base_url
  | Public_base_url_not_http

val readiness_gap_to_string : readiness_gap -> string

val is_http_public_base_url : string -> bool
(** Whether a configured [MASC_HTTP_BASE_URL] is a plain [http://] or
    [https://] origin of printable ASCII with a host, an optional valid port,
    and no userinfo, path, query, or fragment. *)

val play_path : string
(** [/play]: the page a person opens the link in. *)

val agent_guide_path : string
(** [/play/agent.md]: how an agent that was handed the link joins, read
    without a credential. The link's token is not in it. *)

val is_keeper_name : keepers:string list -> Name.t -> bool
(** Whether a keeper among [keepers] would own [name]'s credential file:
    [Common.safe_filename] lowercases, so the keeper "Minsu" owns "minsu". *)

val is_keeper_name_string : keepers:string list -> string -> bool
(** The same file-name membership over a raw string, for callers whose names
    are not invite names. *)

val resolve_keeper_name : keepers:string list -> string -> string option
(** The roster name for a gift target: the roster name equal to the input
    in lower case, which is the wallet key the Candle balance fold reads. A
    Keeper name holds no capital letter, so at most one roster name matches.
    [None] when no roster name matches (an unknown target).
    Unlike {!is_keeper_name_string}, which compares credential file names,
    this compares wallet names: exact apart from case. *)
