(** Layer 1 of RFC the-registry-knows-who-reads-each-field (§3.2): after the
    server is ready, one fiber publishes [Graphql_api.sdl ()] to the Hive
    target and then ends.

    - {b Same schema.} The pair (target, SHA-256 of the SDL) of the last
      publish Hive answered with success is kept in a file. When it equals
      this start's pair, nothing is sent. The pair is written only after a
      success.
    - {b Retry.} No response, 5xx, 429 and a busy registry wait and publish
      again ({!Graphql_hive_schema_publish.step}).
    - {b Stop.} Any other answer stops. Every period the [hive_registry]
      record is read again; publishing resumes when the record is not the
      one the stopped attempt used. A record that no longer reads replaces
      the stop with {!Waiting_for_token}, and the next readable one
      publishes.
    - The token is never logged and never put in a status. *)

(** One read of the [hive_registry] record. ['stamp] tells one record from
    another: a file's snapshot, or a 1Password reference. *)
type 'stamp token =
  | Token of
      { value : string
      ; stamp : 'stamp
      }
  | No_token of string
      (** Not configured or not readable; names the place or the reason,
          never a value. *)

type pair =
  { target : string
  ; sdl_sha256 : string
  }

type status =
  | Waiting_for_token of
      { at : float
      ; reason : string
      }
  | Skipped of pair  (** the same pair was published before this start *)
  | Published of
      { at : float
      ; initial : bool
      ; valid : bool
            (** [false]: Hive stored the version but judged it invalid. The
                pair is written anyway; the same SDL gets the same answer. *)
      ; link : string option
      ; pair_write_error : string option
            (** the pair file did not save; the next start publishes again *)
      }
  | Retrying of
      { at : float
      ; reason : Graphql_hive_schema_publish.retry_reason
      ; next_in_seconds : float
      }
  | Stopped of
      { at : float
      ; reason : Graphql_hive_schema_publish.result Graphql_hive_schema_publish.stop_reason
      }

val status_to_string : status -> string

type 'stamp t

val create :
  pair_path:string ->
  target:Graphql_hive_settings.Target.t ->
  retry_seconds:int ->
  sdl:string ->
  commit:string ->
  author:string ->
  read_token:(unit -> 'stamp token) ->
  same_stamp:('stamp -> 'stamp -> bool) ->
  post:
    (headers:(string * string) list ->
     body:string ->
     (Masc_http_client.response, Masc_http_client.failure) result) ->
  now:(unit -> float) ->
  'stamp t
(** Reads the pair file once. *)

type tick =
  | Wait of float  (** seconds until the next {!tick} *)
  | Finished

val tick : 'stamp t -> tick
(** Reads the record and sends at most one request. *)

val status : 'stamp t -> status option
(** [None] before the first {!tick}. *)

val drive :
  sleep:(float -> unit) ->
  on_status:('status -> unit) ->
  status:(unit -> 'status option) ->
  tick:(unit -> tick) ->
  unit
(** The loop of {!run}, which the app deployment runs in too. *)

val run : sleep:(float -> unit) -> on_status:(status -> unit) -> 'stamp t -> unit
(** {!tick} until [Finished], sleeping between. [on_status] sees each new
    status once; a stopped publisher that keeps its status calls it no
    more. *)

(** Where the server's publish stands, for the operator's Hive status read
    (RFC §5 stage 1c). The server installs it once; the status itself stays
    in the publisher. *)
type running =
  | Not_started  (** the engine is not ready yet, or publish is off *)
  | No_stamped_commit  (** the binary carries no commit, so layer 1 is off *)
  | Started of (unit -> status option)
  | Ended of Graphql_hive_fiber.ended
      (** the publish fiber died by an exception; nothing publishes until a
          restart *)

val install_running : running -> unit
val running : unit -> running

val dirname : string
(** ["graphql-hive"]: the folder under [<base-path>/.masc] for the pair. *)

val pair_file_name : string
(** ["schema-publish.json"], under the Hive folder the caller picks. *)

val sdl_sha256 : string -> string
(** Lowercase hex. *)
