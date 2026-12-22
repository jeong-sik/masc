(** Layer 4's upload (RFC the-registry-knows-who-reads-each-field §3.5
    「올리기」): the Dashboard bundle's persisted documents become an active app
    deployment of the Hive target. It runs in layer 1's fiber once that
    layer has published this server's schema or found it published, since
    Hive validates the documents against the target's latest schema.

    - One {!tick} creates the deployment, adds its documents and activates
      it. A failure on the way starts again from the creation, which answers
      with the deployment that is already there.
    - The pair (target, version) is kept in a file once the deployment is
      active; the same pair is not sent again.
    - Retry, stop and the token follow {!Graphql_hive_publisher}. *)

type pair =
  { target : string
  ; app_version : string
  }

type bundle =
  { app_version : string
  ; documents : Graphql_hive_app_deployment.document list
  }

type status =
  | No_documents of string  (** the bundle has no usable document file: why *)
  | Waiting_for_token of
      { at : float
      ; reason : string
      }
  | Skipped of pair  (** the same pair was active before this start *)
  | Deployed of
      { at : float
      ; app_version : string
      ; documents : int
      ; pair_write_error : string option
      }
  | Retired of
      { at : float
      ; app_version : string
      }  (** someone retired this version in Hive; it cannot be activated again *)
  | Retrying of
      { at : float
      ; reason : Graphql_hive_schema_publish.retry_reason
      ; next_in_seconds : float
      }
  | Stopped of
      { at : float
      ; reason :
          Graphql_hive_app_deployment.rejection Graphql_hive_schema_publish.stop_reason
      }

val status_to_string : status -> string

type 'stamp t

val create :
  pair_path:string ->
  target:Graphql_hive_settings.Target.t ->
  app_name:string ->
  retry_seconds:int ->
  bundle:(bundle, string) result ->
  read_token:(unit -> 'stamp Graphql_hive_publisher.token) ->
  same_stamp:('stamp -> 'stamp -> bool) ->
  post:
    (headers:(string * string) list ->
     body:string ->
     (Masc_http_client.response, Masc_http_client.failure) result) ->
  now:(unit -> float) ->
  'stamp t
(** Reads the pair file once. *)

val tick : 'stamp t -> Graphql_hive_publisher.tick
val status : 'stamp t -> status option
val run : sleep:(float -> unit) -> on_status:(status -> unit) -> 'stamp t -> unit

val install : (unit -> status option) -> unit
(** For the operator's Hive status read, as
    {!Graphql_hive_publisher.install_running}. *)

val current : unit -> status option
(** [None] until the upload begins, which layer 1 comes before. *)

val pair_file_name : string
(** ["app-deployment.json"], under {!Graphql_hive_publisher.dirname}. *)
