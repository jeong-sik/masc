(** Source adapters reuse existing lane owners. They acquire observations only;
    packages decide what those observations mean. Files are explicitly bound by
    the installer, never dereferenced from package output. *)
type browser_selection = Live of Browser_lane.client_id
type source =
  | Fusion_run of { id : string; run_id : string }
  | Snapshot_file of { id : string; path : string }
  | Msx_capture of { id : string }
  | Dos_capture of { id : string }
  | Lane_output of { id : string; installation_id : string; output_id : string option }
  | Browser_document of { id : string; installation_id : string; selection : browser_selection;
      tab_id : int; target_id : string; environment : string; request_id : string }
      (** [installation_id] is the declaration id of the browser Add-on
          installation the document is read from. [parse] refuses a
          [browser_document] source without it. *)
val parse : Yojson.Safe.t -> (source list, string) result
(** Typed source bindings shared by acquisition and read-only presentation. *)
val validate : Yojson.Safe.t -> (unit, string) result
type kind = Snapshot_file_kind | Msx_capture_kind | Dos_capture_kind
  | Lane_output_kind | Browser_document_kind | Fusion_run_kind
val kind_of_string : string -> kind option
val kind_to_string : kind -> string
(** The wire name of a source kind, as a binding's ["kind"] spells it. *)
val kind_of_machine : Machine_lane.t -> kind
(** The source kind that captures the machine's screen. *)
val machine_of_kind : kind -> Machine_lane.t option
(** [Some] for the machine kinds, which have a current screen; [None] for all
    other kinds. A new source kind must choose here. *)
type machine_screen = { width : int; height : int; png : Lane_addon_types.evidence }
(** A machine observation's screen: its size in the observation JSON, and
    the retained blob that holds only the PNG file (#49804). *)
val machine_screen_of_json : Yojson.Safe.t -> (machine_screen, string) result
(** Reads [machine_live.screen] as {!Machine_observation_packet.Screen_reference}
    writes it. A capture and the live route refuse any other shape rather
    than convert it. *)
val read_machine_screen :
  store:Lane_addon_store.t -> max_bytes:int -> machine_screen -> (string, string) result
(** The PNG bytes of the screen's [lane-png:] blob. Any other reference, or
    bytes that are not a complete PNG of the size the observation names, is an
    error. *)
val read_machine_sound :
  store:Lane_addon_store.t -> max_bytes:int ->
  Machine_observation_packet.Sound.range -> Machine_observation_packet.Sound_reference.wav ->
  (string, string) result
(** The WAV file of a clip's [lane-wav:] blob. Any other reference, or a file
    whose header does not name the clip's rate and sample count, is an
    error. *)
val offers : Lane_id.builtin -> kind list
(** The source kinds a built-in lane offers a binding. [parse] accepts a
    [browser_document] source only from a Browser Lane backend listed here. *)
type activity = Tool_completed | Machine_changed of Machine_lane.t | Browser_changed
  | Fusion_changed of string
type refresh_interest
val refresh_interest : Yojson.Safe.t -> (refresh_interest, string) result
val interested : refresh_interest -> activity -> bool
val reads_browser_installation : refresh_interest -> string -> bool
(** Whether a [browser_document] source of the binding names this browser
    Add-on declaration id. *)
val activity_of_misc_operation : Tool_schemas_misc.misc_operation -> activity
(** The activity a finished misc tool stands for. Exhaustive over the
    operation type, so a new MSX, DOS or browser tool cannot be read as a generic
    completion by omission. *)
val refresh_fingerprint : refresh_interest -> Yojson.Safe.t -> (string option, string) result
(** Identity of automatically refreshed file snapshots and completed Lane ports.
    Only the host's Lane-port acquisition timestamp is excluded; producer
    generation, selected output, status, coverage and all source bytes remain.
    [None] for an empty binding or one containing live capture sources. *)
(** Automatic Tool completions are capture hints for explicitly bound files.
    Native MSX, DOS and browser sources additionally follow their own typed
    activity.
    Lane outputs follow producer notifications, not unrelated tool calls. *)
type lane_output = {
  installation_id : string;
  instance_id : string;
  run_id : string;
  configuration_revision : string;
  package_revision : string;
  outputs : Lane_addon_types.output_ports;
  observation_seq : int;
  output : Lane_addon_types.output;
  status : Lane_addon_types.coverage;
}
type machine_output = {
  worker_instance : string;
  worker_seq : int;
  worker_max_bytes : int;
  worker_output : Lane_addon_types.output;
}
(** A completed observation from the attached shared machine worker. *)
val dependencies : Yojson.Safe.t -> (string list, string) result
type access = Operator_configuration | Keeper of string | Unauthenticated
(** Native Fusion reads require the installation's authenticated Keeper owner,
    or an operator-owned persistent configuration. This value is host-owned. *)
val access_to_json : access -> Yojson.Safe.t
val host_account_for
  :  access
  -> Runtime_account_access.host_client
  -> (Runtime_account_access.host_account, Runtime_account_access.refusal) result
(** Whether [access] may use the account of the host for [client]: the
    operator's configuration asks as an {!Runtime_account_access.Operator_call},
    a Keeper as its turn ({!Runtime_account_access.keeper_tool_request}), and a
    caller with neither is refused. *)
val access_of_json : Yojson.Safe.t -> (access, string) result
val fusion_owner : access:access -> run_id:string -> (string, string) result
(** Read the authoritative registry owner only after the same Fusion access
    check used for acquisition. Unknown and foreign runs share one denial. *)
val fusion_run_keeper : run_id:string -> (string, string) result
(** Read the authoritative Keeper owner of [run_id] from the global Fusion
    registry without the single-user [access] gate, for callers that immediately
    judge the returned Keeper via {!Keeper_access}. *)
val authorize : ?workspace:string -> access:access -> Yojson.Safe.t -> (unit, string) result
(** Reject unowned native Fusion bindings and non-operator [snapshot_file] paths
    outside [workspace] before attaching. Acquisition repeats the check before
    capturing any evidence. *)
val acquire : access:access -> store:Lane_addon_store.t -> package:Lane_addon_types.package ->
  resolve_machine_output:(Machine_lane.t -> (machine_output, string) result) ->
  resolve_lane_output:(installation_id:string -> (lane_output, string) result) ->
  read_browser_document:(installation_id:string -> route:Browser_lane.route -> tab_id:int -> (Browser_lane.answer, string) result) ->
  binding:Yojson.Safe.t -> (Yojson.Safe.t, string) result
(** The complete returned source array fits the package's ingress envelope.
    Unavailable sources retain explicit coverage entries. Bound file snapshots
    retain their exact bytes and hash in [store], independently of file rotation;
    evidence declared by a producer is never dereferenced by acquisition.

    A [lane_output] binding can select an [output_id] declared in the applied
    producer package. Absence selects the whole completed output. Unknown names
    remain unavailable. Selection retains whole-producer coverage; it does not
    claim completeness for one port independently of other producer inputs.

    A [browser_document] source asks [read_browser_document] for the document
    of one existing tab on the bound route, served by the bound browser Add-on
    installation. The host answers from the browser
    owner without queueing behind another browser command; [Error] says why no
    document was read and becomes the source's unavailable detail. The
    returned document must name the bound tab and, on the live lane, the bound
    client. *)
