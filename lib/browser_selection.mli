(** Browser choice before dispatch. Selection performs no browser command and
    grants no authority: the selected route is rechecked at normal admission. *)
type preference = Automatic | Exact of Browser_lane.route
type reason = Explicit_browser | Existing_login
  | Own_space  (** The request named no browser, so it went to its Keeper's own Space. *)
type selected = { route : Browser_lane.route; reason : reason }
type error = Binding_required | No_available_browser | Observations_incomplete
  | Ambiguous_browsers of Browser_lane.route list
  | Required_actions_unavailable of { required : Browser_capabilities.operation list;
      candidates : (Browser_lane.route * Browser_capabilities.operation list) list }
  | Unsupported_required_actions of { route : Browser_lane.route;
      missing : Browser_capabilities.operation list }
(** Why the connections that were read may not be all that a browser has. *)
type doubt =
  | Settling
      (** An installation of it is starting or leaving, or one of its Spaces
          has more than one controller. *)
  | Unread  (** An installation of it failed, or did not answer. *)
val doubt_of_unready : Lane_addon_unready.reason -> doubt
type turn =
  | Nobody  (** No browser has a client, and none is in doubt. *)
  | Unsettled
      (** The browser whose turn it is may have clients that were not read, or
          none has a client and some browser is in doubt. *)
  | Theirs of Browser_lane.client_info * Browser_lane.client_info list
val turn : doubts:(Browser_lane.browser * doubt) list -> Browser_lane.client_info list -> turn
(** The browser that a request without a client goes to, in
    [Browser_lane.Backend.all]'s order. *)
type snapshot =
  { live_activity : Browser_lane.activity; live_clients : Browser_lane.client_info list
  ; live_space_presence : (Browser_lane.client_id * Browser_ego_space_observation.presence) list
  ; doubts : (Browser_lane.browser * doubt) list }
(** What one browser worker reported in its [Snapshot] reply, read by the host
    when it chooses. *)
val choose : ?required_actions:Browser_capabilities.operation list ->
  bound:bool -> snapshot:snapshot -> preference ->
  (selected, error) result
(** Pure selection. Automatic requests containing a tab/document binding must
    first provide its exact browser identity. Explicit routes never fall back.
    The browsers take turns in [Browser_lane.Backend.all]'s order, so masc's
    own browser is chosen only while ego lite has no ready client. A browser
    that is [Settling], or has a ready client and a doubt, keeps its turn and
    the answer is [Observations_incomplete]. The live lane without a client ID
    follows the same turns among the connected clients. *)
val bound : Browser_lane.verb -> bool
(** The verb addresses a tab or document a browser already showed, so an
    automatic choice could land on another browser. *)
val target : verb:Browser_lane.verb -> snapshot:snapshot -> Browser_lane.route ->
  (Browser_lane.client_info, Browser_lane.selection_error) result
(** The browser the route names, with the refusals a worker gives for the
    same route: a lane that is off, a client that is not connected, and a live
    lane without a client ID while none or several are connected. The worker
    checks the route again before it dispatches. *)
val require : Browser_capabilities.operation list -> Browser_lane.client_info -> (unit, error) result
(** Check the chosen browser's implemented operations. Explicit routes remain
    explicit even if unsupported. *)
val bind : selected -> Browser_lane.client_info -> selected
(** Carry the chosen browser's concrete identity into receipts. An explicit
    live lane without a client ID becomes the client the snapshot named. *)
val reason_to_wire : reason -> string
val to_json : selected -> Yojson.Safe.t
val error_to_json : error -> Yojson.Safe.t
val error_message : error -> string
