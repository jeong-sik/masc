(** The station's logins for music services, each in a file that only its owner
    can read. An error names the file and never tells a password or a token. *)

(** Apple Music takes a token from the web pages of one [origin]. *)
type apple = private { token : string; origin : string }

val apple_token : file:string -> (string option, string) result
(** Reads the same private token for search and the listener's player. *)

val apple : file:string -> origin:string -> (apple option, string) result
(** [None] when there is no such file. *)

(** An application of Spotify's. *)
type spotify = private { client : string; secret : string }

val spotify : file:string -> (spotify option, string) result
(** From a TOML file with a table [spotify] that has [client_id] and
    [client_secret], and nothing else. *)

val same : spotify -> spotify -> bool

val is_visible : string -> bool
(** Letters, digits and signs of ASCII without blanks, so that the text can stand
    in the header of a request. *)
