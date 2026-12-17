(** The server's VAPID key file. The server makes the key the first time it
    is needed and keeps it: a new key makes every browser subscription made
    with the old one useless. *)

val file_name : string
(** [vapid_key.json] *)

type error =
  | Malformed of { path : string; detail : string }
      (** The file is there but holds no key. It is left as it is: the operator
          removes it to make a new key. *)
  | Store_failed of { path : string; detail : string }
      (** The file or its directory could not be read or written. *)

val error_to_string : error -> string

val load_or_create : dir:string -> (Web_push_vapid.key, error) result
(** The key in [dir]/{!file_name}. When the file is absent or empty, a new key
    is written to it, mode 0600, under the file's lock: two callers that both
    find no key get the same new key. Each call makes a key pair, kept only
    when the file has none, and takes the file's lock. Callers read the key
    for each use and do not keep it: when the file is replaced, the next
    push and the next saved subscription both use the new key. *)
